import AppKit

/// Owns one floating pin: its panel, root view, and content-agnostic window lifecycle.
final class PinWindowController: NSObject, NSWindowDelegate {
    enum LifecycleState: Equatable {
        case visible
        case hidden
        case closed
    }

    enum HistoryState: Equatable {
        case unregistered
        case tracked(id: UUID, isDirty: Bool)
        case detached
    }

    enum BackgroundPolicy: Equatable {
        case automatic
        case explicit(visible: Bool)
    }

    let id: UUID
    let kind: PinKind
    let panel: PinPanel
    let rootView = PinRootView()
    let contentView: PinContentDisplaying

    private let preferences: Preferences
    private(set) var lifecycleState: LifecycleState = .visible
    var isPinHidden: Bool { lifecycleState == .hidden }
    weak var manager: PinWindowManager?

    private(set) var historyState: HistoryState = .unregistered
    private(set) var historyRevision: UInt64 = 0

    var historyRecordID: UUID? {
        if case .tracked(let id, _) = historyState { return id }
        return nil
    }

    var isHistoryDirty: Bool {
        if case .tracked(_, let isDirty) = historyState { return isDirty }
        return false
    }

    var historyWasDeleted: Bool {
        historyState == .detached
    }

    func markHistoryTracked(id: UUID, isDirty: Bool = true) {
        historyRevision &+= 1
        historyState = .tracked(id: id, isDirty: isDirty)
    }

    func markHistoryDirty(_ isDirty: Bool) {
        guard case .tracked(let id, _) = historyState else { return }
        historyState = .tracked(id: id, isDirty: isDirty)
    }

    @discardableResult
    func bumpHistoryRevision() -> UInt64 {
        historyRevision &+= 1
        return historyRevision
    }

    func detachHistory() {
        historyRevision &+= 1
        historyState = .detached
    }

    var opacity: Double = 1.0 {
        didSet { panel.alphaValue = CGFloat(opacity) }
    }

    var isAspectLocked = false
    var supportsZoom: Bool { contentView.supportsZoom }
    var baseSize: CGSize { geometry.baseSize }
    private var geometry = PinGeometry()
    private(set) var backgroundPolicy: BackgroundPolicy = .automatic

    init(
        contentView: PinContentDisplaying,
        kind: PinKind,
        id: UUID = UUID(),
        preferences: Preferences = .shared
    ) {
        self.id = id
        self.kind = kind
        self.contentView = contentView
        self.preferences = preferences
        panel = PinPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200))
        super.init()

        contentView.pinController = self
        rootView.pinController = self
        rootView.supportsZoom = supportsZoom
        rootView.cornerRadius = 12
        rootView.closeChrome.onAction = { [weak self] in self?.closePin() }
        rootView.hideChrome.onAction = { [weak self] in self?.hidePin() }
        rootView.zoomBadge.onResetZoom = { [weak self] in self?.resetZoom() }
        rootView.install(contentView: contentView)
        panel.contentView = rootView
        panel.pinController = self
        panel.delegate = self
        panel.minSize = contentView.minimumPinSize

        refreshChrome()
        applyPreferences()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(applyPreferences), name: Preferences.didChange, object: preferences)
        center.addObserver(self, selector: #selector(applicationDidResignActive), name: NSApplication.didResignActiveNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Geometry

    func idealFrame(anchoredAt topLeft: CGPoint, on screen: NSScreen?) -> NSRect {
        let size = contentView.idealSize(fitting: PinGeometry.maxPinSize(on: screen))
        return PinGeometry.idealFrame(size: size, anchoredAt: topLeft, on: screen)
    }

    func setFrame(_ frame: NSRect) {
        geometry.setBaseFrame(frame)
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
        rootView.updateZoomPercentage(zoomPercentage)
    }

    func syncBaseSizeToCurrentFrame() {
        geometry.setBaseFrame(panel.frame)
        rootView.updateZoomPercentage(100)
    }

    func noteFrameMoved() {
        geometry.sync(to: panel.frame)
    }

    func growToFitContent() {
        guard lifecycleState != .closed, !rootView.isEditingContent else { return }
        let ideal = contentView.idealSize(fitting: PinGeometry.maxPinSize(on: panel.screen))
        guard let grown = PinGeometry.grownFrame(from: panel.frame, idealSize: ideal, on: panel.screen) else { return }
        setFrame(grown)
    }

    func beginResize(edge: ResizeEdge) {
        WindowInteraction.resize(
            window: panel,
            edge: edge,
            minSize: contentView.minimumPinSize,
            aspectRatio: isAspectLocked ? contentView.contentAspectRatio : nil
        )
        guard lifecycleState != .closed else { return }
        geometry.sync(to: panel.frame)
        rootView.updateZoomPercentage(zoomPercentage, animated: true)
        rootView.refreshCursorAtCurrentMouseLocation()
    }

    var zoomPercentage: Int {
        geometry.zoomPercentage(frameWidth: panel.frame.width)
    }

    func resetZoom() {
        guard supportsZoom, let frame = geometry.resetZoomFrame(from: panel.frame) else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
        rootView.showZoomFeedback(percent: 100)
    }

    func handleMagnify(with event: NSEvent) {
        guard supportsZoom else { return }
        if event.phase.contains(.began) {
            geometry.sync(to: panel.frame)
        }
        if event.magnification != 0 {
            zoom(by: max(0.05, 1 + event.magnification), isContinuousGesture: event.phase != [])
        }
        if !event.phase.intersection([.ended, .cancelled]).isEmpty {
            geometry.flushShadowInvalidation(for: panel)
        }
    }

    func finishMagnifyGesture() {
        guard supportsZoom else { return }
        geometry.flushShadowInvalidation(for: panel)
    }

    func zoom(by factor: CGFloat, isContinuousGesture: Bool = false) {
        guard supportsZoom else { return }
        let visibleSize = (panel.screen ?? NSScreen.underMouse)?.visibleFrame.size ?? CGSize(width: 4000, height: 3000)
        guard let frame = geometry.zoomedFrame(
            for: panel.frame,
            by: factor,
            minSize: contentView.minimumPinSize,
            visibleSize: visibleSize,
            isContinuousGesture: isContinuousGesture
        ) else { return }
        panel.setFrame(frame, display: true)
        rootView.showZoomFeedback(percent: zoomPercentage)
        if isContinuousGesture {
            geometry.scheduleShadowInvalidation(for: panel)
        } else {
            geometry.flushShadowInvalidation(for: panel)
        }
    }

    // MARK: - Visibility

    func present() {
        guard lifecycleState != .closed else { return }
        let wasHidden = lifecycleState == .hidden
        lifecycleState = .visible
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        if wasHidden { manager?.notifyChange() }
    }

    func showPin() {
        guard lifecycleState == .hidden else { return }
        lifecycleState = .visible
        panel.orderFrontRegardless()
        manager?.notifyChange()
    }

    func hidePin() {
        guard lifecycleState == .visible else { return }
        endEditing()
        rootView.resetPointerState()
        lifecycleState = .hidden
        panel.orderOut(nil)
        manager?.notifyChange()
    }

    var isPinVisible: Bool { lifecycleState == .visible && panel.isVisible }

    @discardableResult
    func copyAndClose(to pasteboard: NSPasteboard = .general) -> Bool {
        endEditing()
        guard contentView.copy(to: pasteboard) else {
            Toast.show("Couldn't copy pin; it remains open", duration: 3)
            return false
        }
        return closePin()
    }

    @discardableResult
    func closePin(force: Bool = false) -> Bool {
        guard lifecycleState != .closed else { return true }
        endEditing()
        if let manager, !manager.prepareToClose(self, force: force) {
            return false
        }
        rootView.resetPointerState()
        geometry.cancelShadowInvalidation()
        lifecycleState = .closed
        panel.delegate = nil
        panel.orderOut(nil)
        manager?.finishRemoving(self)
        panel.contentView = nil
        return true
    }

    // MARK: - Focus

    func requestKeyboardFocus() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func endEditing() {
        contentView.endEditing()
    }

    func contentDidChange() {
        manager?.pinContentDidChange(self)
    }

    func windowDidResignKey(_ notification: Notification) {
        contentView.handleResignKey()
    }

    @objc private func applicationDidResignActive() {
        if rootView.isEditingContent {
            endEditing()
        }
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        contentView.pinUndoManager
    }

    // MARK: - Chrome & menus

    func refreshChrome() {
        rootView.setEditChromeItem(contentView.editChromeItem())
        rootView.setSaveChromeItem(contentView.saveChromeItem())
        var items = [
            ChromeItem(symbol: "doc.on.doc", tooltip: "Copy") { [weak self] in
                self?.contentView.copyToPasteboard()
            }
        ]
        items.append(contentsOf: contentView.chromeItems())
        rootView.setChromeItems(items)
        rootView.updateZoomPercentage(zoomPercentage)
    }

    func makeContextMenu() -> NSMenu {
        PinContextMenuBuilder.makeMenu(for: self)
    }

    func appendPinItems(to menu: NSMenu, includingContentItems: Bool) {
        PinContextMenuBuilder.appendPinItems(to: menu, for: self, includingContentItems: includingContentItems)
    }

    // MARK: - Preferences

    func setBackgroundVisible(_ visible: Bool) {
        backgroundPolicy = .explicit(visible: visible)
        applyBackground(visible: visible)
    }

    func applyThemeBackground() {
        switch backgroundPolicy {
        case .automatic:
            applyBackground(visible: true)
        case .explicit(let visible):
            applyBackground(visible: visible)
        }
    }

    private func applyBackground(visible: Bool) {
        rootView.themedBackground = contentView.preferredPaperColor
        rootView.drawsBackground = visible
        rootView.drawsBorder = visible || contentView.hasOpaqueIntrinsicContent
        panel.hasShadow = preferences.showShadow && rendersOpaqueContent
        panel.invalidateShadow()
    }

    private var rendersOpaqueContent: Bool {
        rootView.drawsBackground || contentView.hasOpaqueIntrinsicContent
    }

    @objc func applyPreferences() {
        panel.alphaValue = CGFloat(opacity)
        panel.hasShadow = preferences.showShadow && rendersOpaqueContent
        panel.level = preferences.topLevel.windowLevel
        var behavior: NSWindow.CollectionBehavior = [.fullScreenAuxiliary]
        if preferences.showOnAllSpaces { behavior.insert(.canJoinAllSpaces) }
        panel.collectionBehavior = behavior
        panel.invalidateShadow()

        if contentView.applyPreferences(preferences) {
            contentDidChange()
        }
        applyThemeBackground()
    }

    // MARK: - Persistence

    func snapshot() -> PinSnapshot {
        let state = contentView.captureState()
        return PinSnapshot(
            id: id,
            content: state.content,
            frame: panel.frame,
            isHidden: isPinHidden,
            annotationData: state.annotationData,
            opacity: opacity,
            textMode: state.textMode
        )
    }
}
