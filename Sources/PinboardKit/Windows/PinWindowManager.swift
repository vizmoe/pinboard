import AppKit

/// Injection seam letting `PinWindowManager` build pin content views and read
/// the clipboard without depending on concrete content or clipboard domains.
struct PinContentFactory {
    var makeView: (PinContent, Data?, TextContentMode?, Preferences) throws -> PinContentDisplaying
    var readClipboard: () -> PinContent?
}

/// Single source of truth for every pin window. Delegates trackpad gesture
/// routing to `PinGestureRouter` and persistence sync to `PinHistoryCoordinator`.
final class PinWindowManager {
    typealias GestureTapBackend = PinGestureRouter.GestureTapBackend

    enum SaveFailureResolution: Equatable {
        case retry
        case discard
        case keepOpen
    }

    private(set) var pins: [PinWindowController] = []
    var onChange: (() -> Void)?
    /// Optional handler invoked when closing a pin fails to persist unsaved
    /// history edits. Defaults to keeping the pin open so edits are never lost.
    var onCloseSaveFailure: ((PinWindowController, Error) -> SaveFailureResolution)?

    /// Loads images referenced by pasted HTML or Markdown. Tests inject a stub.
    var remoteImageLoader: RemoteImageFetching

    private let contentFactory: PinContentFactory
    private let preferences: Preferences
    private var cascadeStep = 0
    private lazy var historyCoordinator = PinHistoryCoordinator(
        pins: { [weak self] in self?.pins ?? [] },
        preferences: preferences
    )
    private lazy var gestureRouter = PinGestureRouter(
        pins: { [weak self] in self?.pins ?? [] },
        pinForWindow: { [weak self] window in self?.pinController(for: window) },
        installSystemMonitors: installSystemMonitors
    )
    private let installSystemMonitors: Bool

    var historyStore: HistoryStore? {
        get { historyCoordinator.historyStore }
        set { historyCoordinator.historyStore = newValue }
    }
    var onHistoryError: ((Error) -> Void)? {
        get { historyCoordinator.onHistoryError }
        set { historyCoordinator.onHistoryError = newValue }
    }
    var historyWriteDelay: TimeInterval {
        get { historyCoordinator.writeDelay }
        set { historyCoordinator.writeDelay = newValue }
    }
    var historyClock: () -> Date {
        get { historyCoordinator.now }
        set { historyCoordinator.now = newValue }
    }
    var historyPruneInterval: TimeInterval {
        get { historyCoordinator.pruneInterval }
        set { historyCoordinator.pruneInterval = newValue }
    }
    var liveHistoryRecordIDs: Set<UUID> { historyCoordinator.liveRecordIDs }

    var externalOcclusionTester: (NSWindow, CGPoint) -> Bool {
        get { gestureRouter.externalOcclusionTester }
        set { gestureRouter.externalOcclusionTester = newValue }
    }
    var gestureTapBackend: GestureTapBackend {
        get { gestureRouter.gestureTapBackend }
        set { gestureRouter.gestureTapBackend = newValue }
    }
    var count: Int { pins.count }
    var visibleCount: Int { pins.filter(\.isPinVisible).count }
    var hasVisibleZoomablePin: Bool { gestureRouter.hasVisibleZoomablePin }
    var hasBackgroundGestureAccess: Bool { gestureRouter.hasBackgroundGestureAccess }
    var isBackgroundGestureTapEnabled: Bool { gestureRouter.isBackgroundGestureTapEnabled }

    init(
        contentFactory: PinContentFactory,
        preferences: Preferences = .shared,
        remoteImageLoader: RemoteImageFetching = RemoteImageLoader.shared,
        installSystemMonitors: Bool = true
    ) {
        self.contentFactory = contentFactory
        self.preferences = preferences
        self.remoteImageLoader = remoteImageLoader
        self.installSystemMonitors = installSystemMonitors
        if installSystemMonitors {
            _ = gestureRouter
        }
    }

    // MARK: - Creation

    @discardableResult
    func createPin(
        content: PinContent,
        annotationData: Data? = nil,
        textMode: TextContentMode? = nil,
        at pointer: CGPoint = NSEvent.mouseLocation
    ) -> PinWindowController {
        let view: PinContentDisplaying
        do {
            view = try contentFactory.makeView(content, annotationData, textMode, preferences)
        } catch {
            guard let fallback = try? contentFactory.makeView(content, nil, textMode, preferences) else {
                preconditionFailure("PinContentFactory failed without annotationData: \(error)")
            }
            view = fallback
        }
        return installPin(view: view, kind: content.kind, at: pointer)
    }

    @discardableResult
    func createPinThrowing(
        content: PinContent,
        annotationData: Data? = nil,
        textMode: TextContentMode? = nil,
        at pointer: CGPoint = NSEvent.mouseLocation
    ) throws -> PinWindowController {
        let view = try contentFactory.makeView(content, annotationData, textMode, preferences)
        return installPin(view: view, kind: content.kind, at: pointer)
    }

    private func installPin(
        view: PinContentDisplaying,
        kind: PinKind,
        at pointer: CGPoint
    ) -> PinWindowController {
        let controller = PinWindowController(contentView: view, kind: kind, preferences: preferences)
        controller.manager = self
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        let frame = controller.idealFrame(anchoredAt: nextAnchor(on: screen, pointer: pointer), on: screen)
        controller.setFrame(frame)
        pins.append(controller)
        controller.present()
        controller.contentView.didInstallInWindow(imageLoader: remoteImageLoader)
        historyCoordinator.register(controller)
        notifyChange()
        return controller
    }

    /// Returns false when the pasteboard holds nothing Pinboard can show.
    @discardableResult
    func pasteFromClipboard() -> Bool {
        guard let content = contentFactory.readClipboard() else { return false }
        createPin(content: content)
        return true
    }

    func prepareToClose(_ controller: PinWindowController, force: Bool = false) -> Bool {
        if force {
            historyCoordinator.discardPendingWrites(for: controller)
            return true
        }
        while true {
            switch historyCoordinator.finishClosing(controller) {
            case .success:
                return true
            case .failure(let error):
                let resolution = onCloseSaveFailure?(controller, error) ?? .keepOpen
                switch resolution {
                case .retry:
                    continue
                case .discard:
                    historyCoordinator.discardPendingWrites(for: controller)
                    return true
                case .keepOpen:
                    return false
                }
            }
        }
    }

    func finishRemoving(_ controller: PinWindowController) {
        let closedRecordID = controller.historyRecordID
        pins.removeAll { $0 === controller }
        controller.manager = nil
        historyCoordinator.didRemovePin(recordID: closedRecordID)
        notifyChange()
    }

    func remove(_ controller: PinWindowController) {
        _ = historyCoordinator.finishClosing(controller)
        finishRemoving(controller)
    }

    // MARK: - Bulk visibility & lookup

    func showAll() {
        pins.forEach { $0.showPin() }
        notifyChange()
    }

    func hideAll() {
        pins.forEach { $0.hidePin() }
        notifyChange()
    }

    func toggleAll() {
        guard !pins.isEmpty else { return }
        if visibleCount > 0 { hideAll() } else { showAll() }
    }

    @discardableResult
    func closeAll(force: Bool = false) -> Bool {
        let snapshot = pins
        var allClosed = true
        for pin in snapshot {
            if !pin.closePin(force: force) {
                allClosed = false
            }
        }
        if pins.isEmpty {
            gestureRouter.reset()
        }
        notifyChange()
        return allClosed
    }

    func pin(with id: UUID) -> PinWindowController? {
        pins.first { $0.id == id }
    }

    func pinController(for window: NSWindow?) -> PinWindowController? {
        guard let window else { return nil }
        return ((window as? PinPanel) ?? (window.parent as? PinPanel))?.pinController
    }

    func notifyChange() {
        gestureRouter.reconcilePinsChanged()
        onChange?()
    }

    func snapshots() -> [PinSnapshot] {
        pins.map { $0.snapshot() }
    }

    // MARK: - History forwarding

    func detachHistoryRecord(_ id: UUID) {
        historyCoordinator.detachRecord(id)
    }

    func pinContentDidChange(_ controller: PinWindowController) {
        notifyChange()
        historyCoordinator.scheduleWrite(for: controller)
    }

    @discardableResult
    func flushHistorySync(for controller: PinWindowController) -> Result<Void, Error> {
        historyCoordinator.flush(for: controller)
    }

    @discardableResult
    func flushAllHistorySyncs() -> [(controller: PinWindowController, error: Error)] {
        historyCoordinator.flushAll()
    }

    func discardPendingHistoryWrites(for controller: PinWindowController) {
        historyCoordinator.discardPendingWrites(for: controller)
    }

    @discardableResult
    func repin(recordID: UUID) -> PinWindowController? {
        historyCoordinator.repin(recordID: recordID) { content, annotationData, textMode in
            try createPinThrowing(content: content, annotationData: annotationData, textMode: textMode)
        }
    }

    func pruneHistoryIfDue(force: Bool = false) {
        historyCoordinator.pruneIfDue(force: force)
    }

    func startHistoryRetentionTimer(interval: TimeInterval? = nil) {
        historyCoordinator.startRetentionTimer(interval: interval)
    }

    func stopHistoryRetentionTimer() {
        historyCoordinator.stopRetentionTimer()
    }

    func handleSystemWake() {
        historyCoordinator.handleSystemWake()
    }

    // MARK: - Trackpad gesture routing forwarding

    func startBackgroundGestureMonitoring() {
        gestureRouter.startBackgroundMonitoring()
    }

    func stopBackgroundGestureMonitoring() {
        gestureRouter.stopBackgroundMonitoring()
    }

    @discardableResult
    func requestBackgroundGestureAccess() -> Bool {
        gestureRouter.requestBackgroundAccess()
    }

    func handleResponderMagnify(_ event: NSEvent, for controller: PinWindowController?) {
        gestureRouter.handleResponderMagnify(event, for: controller)
    }

    func routeBackgroundGestureEvent(
        _ event: NSEvent,
        pointerLocation: CGPoint,
        isAppActive: Bool = NSApp.isActive
    ) {
        gestureRouter.routeBackgroundGestureEvent(event, pointerLocation: pointerLocation)
    }

    @discardableResult
    func routeMagnifyEvent(
        _ event: NSEvent,
        pointerLocation: CGPoint = NSEvent.mouseLocation,
        ignoreEventWindow: Bool = false
    ) -> NSEvent? {
        gestureRouter.routeMagnifyEvent(event, pointerLocation: pointerLocation, ignoreEventWindow: ignoreEventWindow)
    }

    static func isWindowOccludedInWindowServer(_ window: NSWindow, at screenPoint: CGPoint) -> Bool {
        PinGestureRouter.isWindowOccludedInWindowServer(window, at: screenPoint)
    }

    // MARK: - Placement

    private func nextAnchor(on screen: NSScreen?, pointer: CGPoint) -> CGPoint {
        if preferences.placeNewWindowAtMouse { return pointer }
        let offset = CGFloat(cascadeStep % 8) * 22
        cascadeStep += 1
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? .zero
        return CGPoint(x: visible.midX - 160 + offset, y: visible.midY + 120 - offset)
    }
}
