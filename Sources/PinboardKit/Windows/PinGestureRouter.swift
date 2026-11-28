import AppKit
import Carbon

/// Routes trackpad pinch-to-zoom (`NSEvent.EventType.magnify`) to hovered or
/// latched zoomable pin windows across Carbon, local `NSEvent` monitors, the
/// responder chain, and a listen-only `CGEvent` HID/session tap while inactive.
final class PinGestureRouter {
    private enum MagnifyGestureState {
        case idle
        case passthrough
        case latched(WeakPin)
    }

    private struct WeakPin {
        weak var controller: PinWindowController?
    }

    typealias GestureTapBackend = PinGestureTapBackend

    private static let cgEventTypeGesture: UInt32 = 29
    private static let cgEventTypeMagnify: UInt32 = 30
    private static let magnifyTimestampTolerance: TimeInterval = 1e-5
    private static let maxRecentMagnifyTimestamps = 8

    private let pinsProvider: () -> [PinWindowController]
    private let pinForWindow: (NSWindow) -> PinWindowController?
    private var magnifyMonitor: Any?
    private var carbonGestureHandler: EventHandlerRef?
    private var appActivityObservers: [NSObjectProtocol] = []
    private var magnifyState: MagnifyGestureState = .idle
    private var recentHandledMagnifyTimestamps: [TimeInterval] = []
    private var backgroundGestureMonitoringEnabled = false
    private var didAttemptUnprivilegedTap = false
    private var backgroundGestureTap: AnyObject?

    var externalOcclusionTester: (NSWindow, CGPoint) -> Bool = PinGestureRouter.isWindowOccludedInWindowServer

    var gestureTapBackend: GestureTapBackend = .live {
        willSet { tearDownBackgroundGestureTap() }
        didSet {
            didAttemptUnprivilegedTap = false
            syncBackgroundGestureTap()
        }
    }

    var hasVisibleZoomablePin: Bool {
        pinsProvider().contains { $0.isPinVisible && $0.supportsZoom }
    }

    var hasBackgroundGestureAccess: Bool {
        gestureTapBackend.hasListenAccess() || isBackgroundGestureTapEnabled
    }

    var isBackgroundGestureTapEnabled: Bool {
        backgroundGestureTap.map { gestureTapBackend.isEnabled($0) } ?? false
    }

    init(
        pins: @escaping () -> [PinWindowController],
        pinForWindow: @escaping (NSWindow) -> PinWindowController?,
        installSystemMonitors: Bool = true
    ) {
        self.pinsProvider = pins
        self.pinForWindow = pinForWindow
        guard installSystemMonitors else { return }
        _ = NSApplication.shared
        magnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .endGesture]) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalGestureEvent(event)
        }
        installCarbonGestureHandler()
        let center = NotificationCenter.default
        let becomeActive = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.didAttemptUnprivilegedTap = false
            self.syncBackgroundGestureTap()
        }
        let resignActive = center.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.syncBackgroundGestureTap()
        }
        appActivityObservers = [becomeActive, resignActive]
    }

    deinit {
        if let magnifyMonitor { NSEvent.removeMonitor(magnifyMonitor) }
        if let carbonGestureHandler { RemoveEventHandler(carbonGestureHandler) }
        for token in appActivityObservers { NotificationCenter.default.removeObserver(token) }
        tearDownBackgroundGestureTap()
    }

    func reset() {
        magnifyState = .idle
        recentHandledMagnifyTimestamps.removeAll()
    }

    func reconcilePinsChanged() {
        if case .latched(let weakPin) = magnifyState, weakPin.controller?.isPinVisible != true {
            magnifyState = .idle
        }
        syncBackgroundGestureTap()
    }

    func startBackgroundMonitoring() {
        backgroundGestureMonitoringEnabled = true
        syncBackgroundGestureTap()
    }

    func stopBackgroundMonitoring() {
        backgroundGestureMonitoringEnabled = false
        didAttemptUnprivilegedTap = false
        recentHandledMagnifyTimestamps.removeAll()
        tearDownBackgroundGestureTap()
    }

    @discardableResult
    func requestBackgroundAccess() -> Bool {
        let granted = gestureTapBackend.requestListenAccess()
        didAttemptUnprivilegedTap = false
        syncBackgroundGestureTap()
        return granted || gestureTapBackend.hasListenAccess()
    }

    func handleResponderMagnify(_ event: NSEvent, for controller: PinWindowController?) {
        guard event.type == .magnify,
              let controller,
              controller.isPinVisible,
              !hasAlreadyHandledMagnify(timestamp: event.timestamp) else { return }
        let isTerminal = !event.phase.intersection([.ended, .cancelled]).isEmpty
        magnifyState = isTerminal ? .idle : .latched(WeakPin(controller: controller))
        recordHandledMagnifyTimestamp(event.timestamp)
        controller.handleMagnify(with: event)
    }

    func routeBackgroundGestureEvent(_ event: NSEvent, pointerLocation: CGPoint) {
        switch event.type {
        case .magnify:
            guard !hasAlreadyHandledMagnify(timestamp: event.timestamp) else { return }
            _ = routeMagnifyEvent(event, pointerLocation: pointerLocation, ignoreEventWindow: true)
        case .endGesture:
            finishLatchedMagnifyIfNeeded()
        default:
            break
        }
    }

    @discardableResult
    func routeMagnifyEvent(
        _ event: NSEvent,
        pointerLocation: CGPoint = NSEvent.mouseLocation,
        ignoreEventWindow: Bool = false
    ) -> NSEvent? {
        guard event.type == .magnify else { return event }
        let phase = event.phase
        let isTerminal = !phase.intersection([.ended, .cancelled]).isEmpty

        if phase == .mayBegin || phase.contains(.began) {
            guard let target = candidateMagnifyPin(
                for: event, pointerLocation: pointerLocation, ignoreEventWindow: ignoreEventWindow
            ) else {
                magnifyState = phase.contains(.began) && !isTerminal ? .passthrough : .idle
                return event
            }
            magnifyState = isTerminal ? .idle : .latched(WeakPin(controller: target))
            recordHandledMagnifyTimestamp(event.timestamp)
            if phase.contains(.began) || event.magnification != 0 || isTerminal {
                target.handleMagnify(with: event)
            }
            return nil
        }

        if phase.isEmpty {
            magnifyState = .idle
            guard let target = candidateMagnifyPin(
                for: event, pointerLocation: pointerLocation, ignoreEventWindow: ignoreEventWindow
            ) else { return event }
            recordHandledMagnifyTimestamp(event.timestamp)
            target.handleMagnify(with: event)
            return nil
        }

        switch magnifyState {
        case .latched(let weakPin):
            if isTerminal { magnifyState = .idle }
            recordHandledMagnifyTimestamp(event.timestamp)
            if let target = weakPin.controller, target.isPinVisible {
                target.handleMagnify(with: event)
            }
            return nil
        case .passthrough:
            if isTerminal { magnifyState = .idle }
            return event
        case .idle:
            guard let target = candidateMagnifyPin(
                for: event, pointerLocation: pointerLocation, ignoreEventWindow: ignoreEventWindow
            ) else { return event }
            if !isTerminal {
                magnifyState = .latched(WeakPin(controller: target))
            }
            recordHandledMagnifyTimestamp(event.timestamp)
            target.handleMagnify(with: event)
            return nil
        }
    }

    static func isWindowOccludedInWindowServer(_ window: NSWindow, at screenPoint: CGPoint) -> Bool {
        let hitWindowNumber = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        guard hitWindowNumber > 0, hitWindowNumber != window.windowNumber else { return false }
        guard let allNumbers = NSWindow.windowNumbers(options: [.allApplications])?.map(\.intValue),
              let hitIndex = allNumbers.firstIndex(of: hitWindowNumber),
              let candidateIndex = allNumbers.firstIndex(of: window.windowNumber) else {
            return false
        }
        return hitIndex < candidateIndex
    }

    // MARK: - Private monitoring

    private func syncBackgroundGestureTap() {
        let shouldListen = backgroundGestureMonitoringEnabled && hasVisibleZoomablePin
        if shouldListen {
            if let tap = backgroundGestureTap {
                if !gestureTapBackend.isEnabled(tap) {
                    gestureTapBackend.setEnabled(tap, true)
                    if !gestureTapBackend.isEnabled(tap) { tearDownBackgroundGestureTap() }
                }
            } else if gestureTapBackend.hasListenAccess() || !didAttemptUnprivilegedTap {
                if !gestureTapBackend.hasListenAccess() { didAttemptUnprivilegedTap = true }
                installBackgroundGestureTap()
            }
        } else if let tap = backgroundGestureTap, gestureTapBackend.isEnabled(tap) {
            gestureTapBackend.setEnabled(tap, false)
        }
    }

    private func installBackgroundGestureTap() {
        guard backgroundGestureTap == nil else { return }
        backgroundGestureTap = gestureTapBackend.createTap { [weak self] type, cgEvent in
            self?.handleBackgroundTapCallback(type: type, cgEvent: cgEvent)
        }
    }

    private func tearDownBackgroundGestureTap() {
        if let tap = backgroundGestureTap {
            gestureTapBackend.invalidate(tap)
            backgroundGestureTap = nil
        }
    }

    private func installCarbonGestureHandler() {
        guard carbonGestureHandler == nil else { return }
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassGesture), eventKind: UInt32(kEventGestureMagnify)),
            EventTypeSpec(eventClass: OSType(kEventClassGesture), eventKind: UInt32(kEventGestureEnded))
        ]
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { nextHandler, eventRef, userData -> OSStatus in
                guard let eventRef, let userData else {
                    return CallNextEventHandler(nextHandler, eventRef)
                }
                let router = Unmanaged<PinGestureRouter>.fromOpaque(userData).takeUnretainedValue()
                return router.handleCarbonGestureEvent(nextHandler: nextHandler, eventRef: eventRef)
            },
            specs.count,
            &specs,
            userData,
            &carbonGestureHandler
        )
    }

    private func handleCarbonGestureEvent(nextHandler: EventHandlerCallRef?, eventRef: EventRef) -> OSStatus {
        guard NSApp.modalWindow == nil else { return CallNextEventHandler(nextHandler, eventRef) }
        switch Int(GetEventKind(eventRef)) {
        case kEventGestureMagnify:
            guard let event = NSEvent(eventRef: UnsafeRawPointer(eventRef)) else {
                return CallNextEventHandler(nextHandler, eventRef)
            }
            if handleForegroundMagnifyEvent(event) == nil { return noErr }
            return CallNextEventHandler(nextHandler, eventRef)
        case kEventGestureEnded:
            finishLatchedMagnifyIfNeeded()
            return CallNextEventHandler(nextHandler, eventRef)
        default:
            return CallNextEventHandler(nextHandler, eventRef)
        }
    }

    private func handleBackgroundTapCallback(type: CGEventType, cgEvent: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = backgroundGestureTap,
               backgroundGestureMonitoringEnabled && hasVisibleZoomablePin {
                gestureTapBackend.setEnabled(tap, true)
            }
            return
        }
        guard type.rawValue == Self.cgEventTypeGesture || type.rawValue == Self.cgEventTypeMagnify else { return }
        guard NSApp.modalWindow == nil else { return }
        guard let event = NSEvent(cgEvent: cgEvent),
              event.type == .magnify || event.type == .endGesture else { return }
        routeBackgroundGestureEvent(event, pointerLocation: NSEvent.mouseLocation)
    }

    private func handleLocalGestureEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .magnify: return handleForegroundMagnifyEvent(event)
        case .endGesture:
            finishLatchedMagnifyIfNeeded()
            return event
        default: return event
        }
    }

    private func handleForegroundMagnifyEvent(_ event: NSEvent) -> NSEvent? {
        if hasAlreadyHandledMagnify(timestamp: event.timestamp) { return nil }
        return routeMagnifyEvent(event, pointerLocation: NSEvent.mouseLocation, ignoreEventWindow: false)
    }

    private func hasAlreadyHandledMagnify(timestamp: TimeInterval) -> Bool {
        guard timestamp > 0 else { return false }
        return recentHandledMagnifyTimestamps.contains { abs($0 - timestamp) < Self.magnifyTimestampTolerance }
    }

    private func recordHandledMagnifyTimestamp(_ timestamp: TimeInterval) {
        guard timestamp > 0, !hasAlreadyHandledMagnify(timestamp: timestamp) else { return }
        if recentHandledMagnifyTimestamps.count >= Self.maxRecentMagnifyTimestamps {
            recentHandledMagnifyTimestamps.removeFirst()
        }
        recentHandledMagnifyTimestamps.append(timestamp)
    }

    private func finishLatchedMagnifyIfNeeded() {
        if case .latched(let weakPin) = magnifyState,
           let target = weakPin.controller,
           target.isPinVisible {
            target.finishMagnifyGesture()
        }
        magnifyState = .idle
    }

    private func candidateMagnifyPin(
        for event: NSEvent,
        pointerLocation: CGPoint,
        ignoreEventWindow: Bool
    ) -> PinWindowController? {
        if !ignoreEventWindow, let window = event.window, let pin = pinForWindow(window) {
            return pin.isPinVisible ? pin : nil
        }
        return topmostVisiblePin(at: pointerLocation)
    }

    private func topmostVisiblePin(at screenPoint: CGPoint) -> PinWindowController? {
        guard let (candidatePin, candidateWindow) = frontmostLocalPinWindow(at: screenPoint) else { return nil }
        guard !externalOcclusionTester(candidateWindow, screenPoint) else { return nil }
        return candidatePin
    }

    private func frontmostLocalPinWindow(at screenPoint: CGPoint) -> (PinWindowController, NSWindow)? {
        if let numbers = NSWindow.windowNumbers(options: []), !numbers.isEmpty {
            for number in numbers {
                guard let window = NSApp.window(withWindowNumber: number.intValue),
                      window.isVisible,
                      !window.ignoresMouseEvents,
                      window.frame.contains(screenPoint) else { continue }
                guard let pin = pinForWindow(window), pin.isPinVisible else { return nil }
                return (pin, window)
            }
            return nil
        }
        if let pin = pinsProvider().last(where: { $0.isPinVisible && $0.panel.frame.contains(screenPoint) }) {
            return (pin, pin.panel)
        }
        return nil
    }
}
