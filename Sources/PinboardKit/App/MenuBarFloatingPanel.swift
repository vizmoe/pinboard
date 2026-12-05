import AppKit

private final class FloatingMenuBarWindow: NSPanel, MenuBarAttachedMenuHosting {
    var onCancel: (() -> Void)?
    var isPresentingAttachedMenu = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

private final class GlassSheenView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let tint = isDarkAppearance
            ? NSColor(srgbRed: 0.11, green: 0.115, blue: 0.125, alpha: 0.52)
            : NSColor(calibratedWhite: 0.985, alpha: 0.50)
        tint.setFill()
        bounds.fill()
    }
}

private final class GlassRimView: NSView {
    static let cornerRadius: CGFloat = 12

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.borderWidth = 0.5
        layer?.borderColor = (isDarkAppearance
            ? NSColor.white.withAlphaComponent(0.20)
            : NSColor.black.withAlphaComponent(0.16)).cgColor
    }
}

private final class GlassPanelSurfaceView: NSVisualEffectView {
    let sheenView = GlassSheenView()
    let pageContainer = NSView()
    let rimView = GlassRimView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        maskImage = Self.makeRoundedMask(radius: GlassRimView.cornerRadius)
        wantsLayer = true
        layer?.cornerRadius = GlassRimView.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        addSubview(sheenView)
        addSubview(pageContainer)
        addSubview(rimView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        sheenView.frame = bounds
        pageContainer.frame = bounds
        rimView.frame = bounds
    }

    private static func makeRoundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 2
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillPath()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

private final class GlassWindowHostView: NSView {
    let surfaceView: GlassPanelSurfaceView

    init(frame: NSRect, surfaceView: GlassPanelSurfaceView) {
        self.surfaceView = surfaceView
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        surfaceView.frame = bounds
        surfaceView.autoresizingMask = [.width, .height]
        addSubview(surfaceView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var isOpaque: Bool { false }
}

/// Arrowless floating glass panel anchored below the status bar item.
final class MenuBarFloatingPanel: NSObject {
    let window: NSPanel
    private let surfaceView: GlassPanelSurfaceView
    private weak var anchorView: NSView?
    private var anchorRect: NSRect = .zero
    private var localMouseMonitor: Any?
    typealias ObserveDesktop = (@escaping (NSPoint) -> Void, @escaping () -> Void) -> () -> Void
    private let observeDesktop: ObserveDesktop
    private var stopObservingDesktop: (() -> Void)?

    var onDidShow: (() -> Void)?
    var onDidClose: (() -> Void)?

    var contentViewController: NSViewController? {
        didSet {
            guard contentViewController !== oldValue else { return }
            oldValue?.view.removeFromSuperview()
            guard let page = contentViewController else { return }
            let targetSize = page.preferredContentSize.width > 0
                ? page.preferredContentSize
                : page.view.frame.size
            if targetSize.width > 0, targetSize.height > 0 {
                setContentSize(targetSize)
            }
            page.view.frame = surfaceView.pageContainer.bounds
            page.view.autoresizingMask = [.width, .height]
            surfaceView.pageContainer.addSubview(page.view)
            surfaceView.layoutSubtreeIfNeeded()
        }
    }

    var contentSize: NSSize {
        get { surfaceView.frame.size }
        set { setContentSize(newValue) }
    }

    var isShown: Bool { window.isVisible }

    init(observeDesktop: @escaping ObserveDesktop = MenuBarFloatingPanel.observeSystemDesktop) {
        self.observeDesktop = observeDesktop
        let initial = NSRect(x: 0, y: 0, width: PanelLayoutMetrics.panelWidth, height: PanelLayoutMetrics.contentTop)
        let panel = FloatingMenuBarWindow(
            contentRect: initial,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false

        let surface = GlassPanelSurfaceView(frame: initial)
        surfaceView = surface
        panel.contentView = GlassWindowHostView(frame: initial, surfaceView: surface)
        window = panel
        super.init()

        panel.onCancel = { [weak self] in self?.performClose(nil) }
    }

    deinit {
        removeTransientMonitors()
        window.orderOut(nil)
    }

    func show(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge = .minY) {
        anchorView = positioningView
        anchorRect = positioningRect

        if let page = contentViewController {
            let size = page.preferredContentSize.width > 0 ? page.preferredContentSize : page.view.frame.size
            updateWindowFrame(size: size, repositionToAnchor: true)
            page.view.frame = surfaceView.pageContainer.bounds
            page.view.layoutSubtreeIfNeeded()
        }

        window.orderFrontRegardless()
        window.invalidateShadow()
        installTransientMonitors()
        onDidShow?()
    }

    func performClose(_ sender: Any?) {
        close()
    }

    func close() {
        let wasShown = window.isVisible
        removeTransientMonitors()
        window.orderOut(nil)
        if wasShown {
            onDidClose?()
        }
    }

    private func setContentSize(_ size: NSSize) {
        guard size.width > 0, size.height > 0 else { return }
        updateWindowFrame(size: size, repositionToAnchor: window.isVisible && anchorView?.window != nil)
        contentViewController?.view.frame = surfaceView.pageContainer.bounds
        surfaceView.layoutSubtreeIfNeeded()
        if window.isVisible {
            window.invalidateShadow()
        }
    }

    private func updateWindowFrame(size: NSSize, repositionToAnchor: Bool) {
        if repositionToAnchor,
           let anchorView,
           let anchorWindow = anchorView.window {
            let rectInWindow = anchorView.convert(anchorRect, to: nil)
            let screenRect = anchorWindow.convertToScreen(rectInWindow)
            let screen = anchorWindow.screen ?? NSScreen.main
            let bounds = screen?.visibleFrame ?? screen?.frame ?? ScreenGeometry.fallbackVisibleFrame
            let fullFrame = screen?.frame ?? bounds

            var x = (screenRect.midX - size.width / 2).rounded()
            x = min(max(x, fullFrame.minX + 8), fullFrame.maxX - size.width - 8)

            let gap: CGFloat = 6
            var y = (screenRect.minY - gap - size.height).rounded()
            y = max(bounds.minY + 8, y)

            window.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: window.isVisible)
        } else {
            let current = window.frame
            let origin = NSPoint(x: current.origin.x, y: current.maxY - size.height)
            window.setFrame(NSRect(origin: origin, size: size), display: window.isVisible)
        }
    }

    private func handleGlobalMouseDown(at screenPoint: NSPoint) {
        guard (window as? MenuBarAttachedMenuHosting)?.isPresentingAttachedMenu != true else { return }
        if let anchorView, let anchorWindow = anchorView.window {
            let screenRect = anchorWindow.convertToScreen(anchorView.convert(anchorRect, to: nil))
            if screenRect.contains(screenPoint) { return }
        }
        close()
    }

    private func installTransientMonitors() {
        removeTransientMonitors()

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self, self.isShown else { return event }
            if (self.window as? MenuBarAttachedMenuHosting)?.isPresentingAttachedMenu == true {
                return event
            }
            if let eventWindow = event.window {
                if eventWindow === self.window || eventWindow.parent === self.window {
                    return event
                }
                if let anchorWindow = self.anchorView?.window, eventWindow === anchorWindow {
                    return event
                }
            }
            self.close()
            return event
        }

        stopObservingDesktop = observeDesktop({ [weak self] point in
            self?.handleGlobalMouseDown(at: point)
        }, { [weak self] in
            guard (self?.window as? MenuBarAttachedMenuHosting)?.isPresentingAttachedMenu != true else { return }
            self?.close()
        })
    }

    private static func observeSystemDesktop(mouseDown: @escaping (NSPoint) -> Void,
                                             resignActive: @escaping () -> Void) -> () -> Void {
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            mouseDown($0.locationInWindow)
        }
        let observer = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                              object: NSApp, queue: .main) { _ in resignActive() }
        return {
            if let monitor { NSEvent.removeMonitor(monitor) }
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func removeTransientMonitors() {
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        stopObservingDesktop?()
        stopObservingDesktop = nil
    }
}
