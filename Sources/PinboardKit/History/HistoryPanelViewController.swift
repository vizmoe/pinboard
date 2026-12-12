import AppKit

/// History navigation inside the floating status panel. The store remains the
/// source of truth, including when a selected record disappears during an edit.
final class HistoryPanelViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    enum ViewState: Equatable {
        case list
        case detail(HistoryRecord, isReadable: Bool)
        case confirmingClear
    }

    let model: HistoryViewModel?
    var onBack: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onUtilityAction: ((MenuBarUtilityAction) -> Void)?
    var isPageActive = true
    let searchField: NSSearchField = MenuBarSearchField()
    let tableView = NSTableView()
    let scrollView = NSScrollView()
    let detailView = HistoryDetailView()
    var detailScrollView: NSScrollView { detailView.scrollView }
    var detailTextView: NSTextView { detailView.textView }
    var detailImageView: NSImageView { detailView.imageView }
    private(set) var records: [HistoryRecord] = []
    private(set) var viewState: ViewState = .list
    var isConfirmingClear: Bool { viewState == .confirmingClear }
    let toolbar = MenuBarPanelToolbar(showingHistory: true)
    let footer = MenuBarPanelFooter()
    let emptyStateView = PanelEmptyStateView()

    private var backButton: PanelIconButton!
    private var detailButtons: [NSButton] = []
    private var confirmationButtons: [NSButton] = []
    private var clearButton: PanelIconButton!
    private var scrollBoundsObserver: NSObjectProtocol?
    private var updating = false
    private var listOrigin = NSPoint.zero
    private var listHeight: CGFloat = 0
    private static let width: CGFloat = PanelLayoutMetrics.panelWidth
    private static let listTop: CGFloat = 90
    private static let noResultsHeight: CGFloat = 104

    init(model: HistoryViewModel?) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        model?.onChange = { [weak self] in
            guard let self, self.isPageActive else { return }
            self.reloadHistory()
        }
    }

    deinit {
        if let scrollBoundsObserver {
            NotificationCenter.default.removeObserver(scrollBoundsObserver)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func loadView() {
        let root = MenuBarPanelRootView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 84))
        root.wantsLayer = true
        root.onLayout = { [weak self] in self?.layoutContent() }
        root.onDismiss = { [weak self] in self?.handleCancelOperation() }
        root.onPointerExit = { [weak self] in self?.clearHoverState() }
        view = root
        preferredContentSize = root.frame.size

        toolbar.onPins = { [weak self] in self?.onBack?() }
        toolbar.onHistory = { [weak self] in
            self?.model?.selection = nil
            self?.viewState = .list
            self?.reloadHistory()
            self?.focusSearch()
        }
        toolbar.onPaste = { [weak self] in self?.onUtilityAction?(.paste) }
        toolbar.onSettings = { [weak self] in self?.onUtilityAction?(.settings) }
        toolbar.onQuit = { [weak self] in self?.onUtilityAction?(.quit) }

        clearButton = button("Clear History", symbol: "trash", action: #selector(requestClear))
        clearButton.highlightsDestructiveOnHover = true

        searchField.placeholderString = "Search History"
        searchField.toolTip = "Search history"
        searchField.setAccessibilityLabel("Search history")
        searchField.delegate = self

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 48
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.style = .plain
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityLabel("Saved history")

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.documentView = tableView
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollBoundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.syncHoveredRowWithPointer()
        }

        backButton = button("Back", symbol: "chevron.left", action: #selector(back))
        backButton.toolTip = "Back to History"
        backButton.setAccessibilityLabel("Back to History")

        for (title, symbol, action) in [
            ("Pin Again", "pin", #selector(pinAgain)),
            ("Copy", "doc.on.doc", #selector(copyRecord)),
            ("Delete", "trash", #selector(deleteRecord))
        ] {
            detailButtons.append(button(title, symbol: symbol, action: action))
        }

        let cancel = button("Cancel", symbol: "xmark", action: #selector(cancelClear))
        let confirm = button("Confirm Clear", symbol: "trash.fill", action: #selector(confirmClear))
        let explanation = "Confirm Clear: permanently delete saved history except records for open pins."
        confirm.toolTip = explanation
        confirm.setAccessibilityLabel(explanation)
        confirmationButtons = [cancel, confirm]

        [toolbar, searchField, scrollView, emptyStateView, detailView, footer].forEach { root.addSubview($0) }
        root.onAppearanceChange = { [weak self] in self?.reloadHistory() }
        root.onKeyEquivalent = { [weak self] event in self?.handleKeyEquivalent(event) ?? false }
    }

    private func layoutContent() {
        let width = view.bounds.width
        let height = view.bounds.height
        toolbar.frame = NSRect(x: 10, y: 10, width: width - 20, height: PanelLayoutMetrics.headerHeight)
        searchField.frame = NSRect(x: 10, y: 56, width: width - 20, height: 28)
        scrollView.frame = NSRect(x: 6, y: Self.listTop, width: width - 12, height: listHeight)
        tableView.tableColumns.first?.width = scrollView.contentSize.width
        emptyStateView.frame = searchField.isHidden
            ? NSRect(x: 0, y: 48, width: width, height: PanelEmptyStateView.preferredHeight)
            : NSRect(x: 0, y: 86, width: width, height: Self.noResultsHeight)

        detailView.frame = NSRect(x: 10, y: 56, width: width - 20, height: detailView.cardHeight)
        detailView.layoutContent()

        footer.frame = NSRect(
            x: 0,
            y: height - MenuBarPanelFooter.barHeight,
            width: width,
            height: MenuBarPanelFooter.barHeight
        )
    }

    override func viewWillAppear() { super.viewWillAppear(); reloadHistory() }

    func clearHoverState() {
        for row in 0..<tableView.numberOfRows {
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? HistoryRowView {
                cell.isHovered = false
            }
        }
        toolbar.clearHoverStates()
        footer.clearHoverStates()
    }

    private func clearHoverExcept(_ activeCell: HistoryRowView) {
        for row in 0..<tableView.numberOfRows {
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? HistoryRowView,
               cell !== activeCell {
                cell.isHovered = false
            }
        }
    }

    private func syncHoveredRowWithPointer() {
        guard let window = view.window, window.isVisible else { return }
        let pointInWindow = window.mouseLocationOutsideOfEventStream
        let pointInScroll = scrollView.convert(pointInWindow, from: nil)
        let insideScroll = !scrollView.isHidden && scrollView.bounds.contains(pointInScroll)
        for row in 0..<tableView.numberOfRows {
            guard let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? HistoryRowView else {
                continue
            }
            if insideScroll {
                let pointInCell = cell.convert(pointInWindow, from: nil)
                cell.isHovered = cell.bounds.contains(pointInCell)
            } else {
                cell.isHovered = false
            }
        }
    }

    func focusSearch() {
        view.window?.makeFirstResponder(viewState == .list && !searchField.isHidden ? searchField : view)
    }

    func reloadHistory() {
        guard !updating else { return }
        _ = view
        updating = true
        defer { updating = false }
        if !scrollView.isHidden { listOrigin = scrollView.contentView.bounds.origin }
        if let id = model?.selection, model?.store.record(id: id) == nil { model?.selection = nil }
        records = model?.filtered ?? []
        if searchField.stringValue != (model?.searchText ?? "") {
            searchField.stringValue = model?.searchText ?? ""
        }
        tableView.reloadData()
        tableView.deselectAll(nil)

        let hasAnyRecords = !(model?.records.isEmpty ?? true)
        let hasClearable = model?.hasClearableHistory ?? false
        if isConfirmingClear && !hasClearable { viewState = .list }
        let detail = isConfirmingClear ? nil : model?.record(for: model?.selection)
        let showingDetail = detail != nil
        let showingList = !showingDetail

        detailView.prepareForReload(visible: showingDetail)
        if isConfirmingClear {
            viewState = .confirmingClear
        } else if let detail {
            var readable = false
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                readable = detailView.display(
                    state: model?.detail(for: detail),
                    model: model,
                    cardWidth: view.bounds.width - 20
                )
            }
            viewState = .detail(detail, isReadable: readable)
        } else {
            viewState = .list
        }

        view.setAccessibilityLabel(
            isConfirmingClear ? "Confirm clearing history" : "History: \(records.count) saved items"
        )

        toolbar.showsBottomSeparator = true
        toolbar.pinCount = model?.manager.count ?? 0
        toolbar.refreshShortcutHint()
        clearButton.isEnabled = hasClearable

        let showsFooter = configureFooter(hasAnyRecords: hasAnyRecords, hasClearable: hasClearable)
        footer.isHidden = !showsFooter

        searchField.isHidden = !showingList || !hasAnyRecords
        searchField.isEnabled = !isConfirmingClear
        searchField.alphaValue = isConfirmingClear ? 0.42 : 1.0

        scrollView.isHidden = !showingList || records.isEmpty
        scrollView.alphaValue = isConfirmingClear ? 0.40 : 1.0
        tableView.isEnabled = !isConfirmingClear

        let showsEmptyState = showingList && records.isEmpty
        emptyStateView.isHidden = !showsEmptyState
        if showsEmptyState {
            if hasAnyRecords {
                emptyStateView.configure(
                    symbol: "magnifyingglass",
                    title: "No Results",
                    message: "Nothing in history matches “\(model?.searchText ?? "")”."
                )
            } else {
                emptyStateView.configure(
                    symbol: "clock.arrow.circlepath",
                    title: "No History",
                    message: "Every pin you create is saved here, with its latest edits."
                )
            }
        }

        listHeight = min(CGFloat(records.count) * 50 - (records.isEmpty ? 0 : 2), 298)
        let height = panelHeight(hasAnyRecords: hasAnyRecords, showsFooter: showsFooter)
        let size = NSSize(width: Self.width, height: height)
        preferredContentSize = size
        if view.superview == nil { view.setFrameSize(size) }
        layoutContent()
        view.layoutSubtreeIfNeeded()
        scrollView.contentView.scroll(to: NSPoint(
            x: 0,
            y: min(listOrigin.y, max(0, tableView.bounds.height - scrollView.contentSize.height))
        ))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func configureFooter(hasAnyRecords: Bool, hasClearable: Bool) -> Bool {
        switch viewState {
        case .confirmingClear:
            footer.isDangerConfirmation = true
            footer.setStatus("Clear all history?")
            footer.setActions(confirmationButtons)
            return true
        case .detail:
            footer.isDangerConfirmation = false
            footer.leadingView = backButton
            footer.setActions(detailButtons)
            return true
        case .list:
            footer.isDangerConfirmation = false
            if hasAnyRecords && !records.isEmpty {
                footer.setStatus("\(records.count) \(records.count == 1 ? "item" : "items")")
                footer.setActions([clearButton])
                return true
            }
            if hasClearable {
                let corrupt = model?.corruptRecordCount ?? 0
                footer.setStatus(corrupt == 1 ? "1 unreadable item" : "\(corrupt) unreadable items")
                footer.setActions([clearButton])
                return true
            }
            footer.setStatus(nil)
            footer.leadingView = nil
            footer.setActions([])
            return false
        }
    }

    private func panelHeight(hasAnyRecords: Bool, showsFooter: Bool) -> CGFloat {
        let footerReserve: CGFloat = showsFooter ? (6 + MenuBarPanelFooter.barHeight) : 8
        switch viewState {
        case .detail(_, let isReadable):
            let cardHeight = isReadable ? detailView.preferredHeight : 44
            return 56 + cardHeight + 8 + MenuBarPanelFooter.barHeight
        case .list, .confirmingClear:
            if !hasAnyRecords {
                return 48 + PanelEmptyStateView.preferredHeight
            }
            if records.isEmpty {
                return 86 + Self.noResultsHeight + (showsFooter ? MenuBarPanelFooter.barHeight : 0)
            }
            return Self.listTop + listHeight + footerReserve
        }
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    private static func kindLabel(_ record: HistoryRecord) -> String {
        guard record.kind == .text else { return record.preview }
        switch record.textMode ?? .richText {
        case .richText: return "Rich Text"
        case .plainText: return "Plain Text"
        case .markdown: return "Markdown"
        }
    }

    private static func textModeSymbol(_ record: HistoryRecord) -> String {
        switch record.textMode ?? .richText {
        case .markdown: return "number"
        case .richText: return "textformat"
        case .plainText: return "text.alignleft"
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { records.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        HistoryTableRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard records.indices.contains(row) else { return nil }
        let record = records[row]
        let cell = (tableView.makeView(withIdentifier: HistoryRowView.reuseIdentifier, owner: self) as? HistoryRowView)
            ?? HistoryRowView()
        let text = record.kind == .text
            ? (record.text ?? "")
                .replacingOccurrences(of: "\u{FFFC}", with: "")
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            : ""
        let description = "\(record.preview), \(Self.kindLabel(record)), \(record.updatedAt.formatted(date: .abbreviated, time: .shortened))"
        var image: NSImage?
        if record.kind == .image {
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                image = model?.rowThumbnail(for: record.id)
            }
        }
        let symbol = record.kind == .image ? "exclamationmark.triangle" : Self.textModeSymbol(record)
        cell.onHoverEntered = { [weak self] entered in self?.clearHoverExcept(entered) }
        cell.configure(
            recordID: record.id,
            isImage: record.kind == .image,
            text: String(text.prefix(120)),
            image: image,
            symbol: symbol,
            accessibilityDescription: description,
            onQuickPin: { [weak self] id in self?.model?.pinAgain(id) },
            onQuickCopy: { [weak self] id in self?.model?.copy(id) }
        )
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating, records.indices.contains(tableView.selectedRow) else { return }
        model?.selection = records[tableView.selectedRow].id
        reloadHistory()
        view.window?.makeFirstResponder(view)
    }

    // MARK: - Search & keyboard

    func controlTextDidChange(_ notification: Notification) {
        model?.searchText = searchField.stringValue
        model?.selection = nil
        listOrigin = .zero
        reloadHistory()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if searchField.stringValue.isEmpty {
                handleCancelOperation()
            } else {
                searchField.stringValue = ""
                controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: searchField))
            }
            return true
        }
        return false
    }

    private func button(_ title: String, symbol: String, action: Selector) -> PanelIconButton {
        let button = PanelIconButton(title, symbol: symbol, target: self, action: action)
        button.isDestructive = title == "Confirm Clear"
        button.highlightsDestructiveOnHover = title == "Delete"
        return button
    }

    func handleCancelOperation() {
        switch viewState {
        case .confirmingClear: cancelClear()
        case .detail: back()
        case .list: onDismiss?()
        }
    }

    func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
            switch viewState {
            case .confirmingClear: cancelClear()
            case .detail: back()
            case .list: focusSearch()
            }
            return true
        }
        guard case .detail = viewState else { return false }
        if flags.isEmpty, event.keyCode == 36 || event.keyCode == 76 {
            pinAgain()
            return true
        }
        if (flags == .command && event.keyCode == 51)
            || (flags.isEmpty && (event.keyCode == 51 || event.keyCode == 117)) {
            deleteRecord()
            return true
        }
        return false
    }

    @objc private func back() { model?.selection = nil; viewState = .list; reloadHistory(); focusSearch() }
    @objc func requestClear() {
        guard model?.hasClearableHistory == true else { return }
        model?.selection = nil
        clearHoverState()
        viewState = .confirmingClear
        reloadHistory()
        view.window?.makeFirstResponder(view)
    }
    @objc private func cancelClear() { viewState = .list; reloadHistory(); focusSearch() }
    @objc private func confirmClear() { viewState = .list; model?.clearAll(); reloadHistory(); focusSearch() }
    @objc private func pinAgain() { if let id = model?.selection { model?.pinAgain(id) } }
    @objc private func copyRecord() { if let id = model?.selection { model?.copy(id) } }
    @objc private func deleteRecord() { if let id = model?.selection { model?.delete(id); reloadHistory(); focusSearch() } }
}
