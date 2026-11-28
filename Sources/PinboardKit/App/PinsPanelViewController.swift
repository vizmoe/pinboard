import AppKit

/// Scrollable pin list with fixed bulk controls and utility actions. Rows are
/// reused by UUID so updates preserve scroll offset and keyboard focus.
final class PinsPanelViewController: NSViewController {
    typealias UtilityAction = MenuBarUtilityAction
    enum PinAction { case show, toggleVisibility, close }

    private let manager: PinWindowManager
    var onUtilityAction: ((MenuBarUtilityAction) -> Void)?
    var onDismiss: (() -> Void)?
    private(set) var rows: [PinRowView] = []
    let scrollView = NSScrollView()
    let toolbar = MenuBarPanelToolbar(showingHistory: false)
    let footer = MenuBarPanelFooter()
    let emptyStateView = PanelEmptyStateView()
    private let document = FlippedView()
    private var listHeight: CGFloat = 0
    private(set) var toggleVisibilityButton: PanelIconButton!
    private(set) var closeAllButton: PanelIconButton!
    private var scrollBoundsObserver: NSObjectProtocol?
    private static let width: CGFloat = PanelLayoutMetrics.panelWidth
    private static let rowHeight: CGFloat = 52
    private static let rowSpacing: CGFloat = 2
    static let headerHeight: CGFloat = PanelLayoutMetrics.headerHeight
    private static let listTop: CGFloat = 52

    init(manager: PinWindowManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
    }

    deinit {
        if let scrollBoundsObserver {
            NotificationCenter.default.removeObserver(scrollBoundsObserver)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        let root = MenuBarPanelRootView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 48))
        root.wantsLayer = true
        root.onLayout = { [weak self] in self?.layoutContent() }
        root.onDismiss = { [weak self] in self?.onDismiss?() }
        root.onPointerExit = { [weak self] in self?.clearHoverState() }
        view = root

        toolbar.onPins = { [weak self] in self?.reloadPins() }
        toolbar.onHistory = { [weak self] in self?.onUtilityAction?(.history) }
        toolbar.onPaste = { [weak self] in self?.onUtilityAction?(.paste) }
        toolbar.onSettings = { [weak self] in self?.onUtilityAction?(.settings) }
        toolbar.onQuit = { [weak self] in self?.onUtilityAction?(.quit) }

        toggleVisibilityButton = button("Toggle Visibility", symbol: "eye.slash", action: #selector(toggleAllVisibility))
        closeAllButton = button("Close All", symbol: "xmark", action: #selector(closeAll))
        closeAllButton.highlightsDestructiveOnHover = true
        footer.setActions([toggleVisibilityButton, closeAllButton])

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.documentView = document
        scrollView.setAccessibilityLabel("Current pins")
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollBoundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.syncHoveredRowWithPointer()
        }

        [toolbar, scrollView, emptyStateView, footer].forEach { root.addSubview($0) }
        root.onAppearanceChange = { [weak self] in self?.reloadPins() }
        root.onKeyEquivalent = { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
                self?.onUtilityAction?(.history)
                return true
            }
            return false
        }
    }

    private func layoutContent() {
        let width = view.bounds.width
        let height = view.bounds.height
        let hasPins = !rows.isEmpty
        toolbar.showsBottomSeparator = true
        toolbar.frame = NSRect(x: 10, y: 10, width: width - 20, height: Self.headerHeight)
        scrollView.frame = NSRect(x: 6, y: Self.listTop, width: width - 12, height: listHeight)
        emptyStateView.frame = NSRect(x: 0, y: 48, width: width, height: PanelEmptyStateView.preferredHeight)
        footer.frame = NSRect(
            x: 0,
            y: height - MenuBarPanelFooter.barHeight,
            width: width,
            height: MenuBarPanelFooter.barHeight
        )

        let contentHeight = CGFloat(rows.count) * (Self.rowHeight + Self.rowSpacing) - (hasPins ? Self.rowSpacing : 0)
        document.setFrameSize(NSSize(width: scrollView.contentSize.width, height: max(contentHeight, listHeight)))
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(
                x: 0,
                y: CGFloat(index) * (Self.rowHeight + Self.rowSpacing),
                width: document.bounds.width,
                height: Self.rowHeight
            )
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reloadPins()
    }

    func clearHoverState() {
        for row in rows { row.isHovered = false }
        toolbar.clearHoverStates()
        footer.clearHoverStates()
    }

    private func clearHoverExcept(_ activeRow: PinRowView) {
        for row in rows where row !== activeRow { row.isHovered = false }
    }

    private func syncHoveredRowWithPointer() {
        guard let window = view.window, window.isVisible else { return }
        let pointInWindow = window.mouseLocationOutsideOfEventStream
        let pointInScroll = scrollView.convert(pointInWindow, from: nil)
        guard scrollView.bounds.contains(pointInScroll) else {
            for row in rows { row.isHovered = false }
            return
        }
        for row in rows {
            let pointInRow = row.convert(pointInWindow, from: nil)
            row.isHovered = row.bounds.contains(pointInRow)
        }
    }

    func reloadPins() {
        _ = view
        let previousOrigin = scrollView.contentView.bounds.origin
        let previous = Dictionary(uniqueKeysWithValues: rows.map { ($0.pinID, $0) })
        let ids = Set(manager.pins.map(\.id))
        let focused = view.window?.firstResponder as? NSView
        let removedFocusedRow = rows.contains { row in
            !ids.contains(row.pinID) && focused.map { $0.isDescendant(of: row) } == true
        }
        for row in rows where !ids.contains(row.pinID) { row.removeFromSuperview() }
        rows = manager.pins.map { pin in
            let row = previous[pin.id] ?? PinRowView(pinID: pin.id) { [weak self] action, id in
                self?.perform(action, for: id)
            }
            row.onHoverEntered = { [weak self] entered in self?.clearHoverExcept(entered) }
            if row.superview == nil { document.addSubview(row) }
            view.effectiveAppearance.performAsCurrentDrawingAppearance { row.update(from: pin) }
            return row
        }
        let count = manager.count
        let visibleCount = manager.visibleCount
        view.setAccessibilityLabel("Pins: \(count) total, \(visibleCount) visible")
        if visibleCount > 0 {
            toggleVisibilityButton.setSymbol("eye.slash", toolTip: "Hide All", accessibilityLabel: "Hide All")
        } else {
            toggleVisibilityButton.setSymbol("eye", toolTip: "Show All", accessibilityLabel: "Show All")
        }
        toggleVisibilityButton.isEnabled = count > 0
        closeAllButton.isEnabled = count > 0
        toolbar.pinCount = count
        toolbar.refreshShortcutHint()
        let hidden = count - visibleCount
        footer.setStatus(count == 0 ? nil
            : "\(count) \(count == 1 ? "pin" : "pins")" + (hidden > 0 ? " · \(hidden) hidden" : ""))
        scrollView.isHidden = count == 0
        footer.isHidden = count == 0
        emptyStateView.isHidden = count > 0
        if count == 0 {
            let shortcut = MenuBarPanelToolbar.shortcutDisplay.map { " or press \($0)" } ?? ""
            emptyStateView.configure(
                symbol: "pin",
                title: "No Pins",
                message: "Copy something, then click Pin\(shortcut)."
            )
        }

        let contentHeight = CGFloat(count) * (Self.rowHeight + Self.rowSpacing) - (count > 0 ? Self.rowSpacing : 0)
        listHeight = min(contentHeight, 324)
        let totalHeight: CGFloat = count > 0
            ? (Self.listTop + listHeight + 6 + MenuBarPanelFooter.barHeight)
            : 48 + PanelEmptyStateView.preferredHeight
        let size = NSSize(width: Self.width, height: totalHeight)
        preferredContentSize = size
        if view.superview == nil { view.setFrameSize(size) }
        layoutContent()
        view.layoutSubtreeIfNeeded()
        let y = min(previousOrigin.y, max(0, document.bounds.height - scrollView.contentSize.height))
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, y)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        if removedFocusedRow || (focused != nil && (focused?.window == nil || focused?.isHiddenOrHasHiddenAncestor == true)) {
            view.window?.makeFirstResponder(rows.first?.visibilityButton ?? view)
        }
    }

    private func perform(_ action: PinAction, for id: UUID) {
        guard let pin = manager.pin(with: id) else { return }
        switch action {
        case .show:
            pin.present()
        case .toggleVisibility:
            if pin.isPinVisible { pin.hidePin() } else { pin.present() }
        case .close:
            pin.closePin()
        }
        reloadPins()
    }

    private func button(_ title: String, symbol: String, action: Selector) -> PanelIconButton {
        PanelIconButton(title, symbol: symbol, target: self, action: action)
    }

    @objc private func toggleAllVisibility() { manager.toggleAll(); reloadPins() }
    @objc private func closeAll() { manager.closeAll(); reloadPins() }
}
