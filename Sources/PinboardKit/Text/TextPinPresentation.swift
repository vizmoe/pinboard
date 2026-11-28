import AppKit
import UniformTypeIdentifiers

/// `PinContentDisplaying` presentation, chrome actions, context menus, and
/// clipboard/file export for `TextPinView`.
extension TextPinView {
    func configureScrollView(_ scrollView: NSScrollView, textView: PinTextView) {
        textView.pinView = self
        textView.delegate = self
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.contentView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay
        scrollView.allowsMagnification = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    var previewTitle: String {
        TextLayoutMetrics.menuSummary(of: editableTextView.string, attachmentText: "Image") ?? "Empty Text"
    }

    var menuPreviewText: String? {
        TextLayoutMetrics.menuSummary(of: editableTextView.string, attachmentText: "")
    }

    func menuPreview(fitting maxSize: CGSize) -> NSImage? {
        guard let live = editableTextView.textStorage else { return nil }
        return TextLayoutMetrics.menuPreview(from: live, paper: preferredPaperColor, fitting: maxSize)
    }

    func idealSize(fitting maxSize: CGSize) -> CGSize {
        let padding = CGFloat(Preferences.shared.textPadding)
        let text = displayAttributedString
        let maxTextWidth = TextLayoutMetrics.idealWrapWidth(for: text, maxSize: maxSize, padding: padding)
        let measured = TextLayoutMetrics.measure(text, maxWidth: maxTextWidth)
        let width = min(max(measured.width + padding * 2 + 2, minimumPinSize.width), maxSize.width)
        let height = min(max(measured.height + padding * 2 + 2, minimumPinSize.height), maxSize.height)
        return CGSize(width: ceil(width), height: ceil(height))
    }

    func currentContent() -> PinContent { .text(attributedString) }
    func captureState() -> PinContentState { PinContentState(content: currentContent(), textMode: textMode) }
    func cursor(at point: NSPoint) -> NSCursor { isEditing ? .iBeam : .openHand }

    @discardableResult
    func copy(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        switch textMode {
        case .richText: return pasteboard.writeObjects([attributedString])
        case .plainText, .markdown: return pasteboard.setString(attributedString.string, forType: .string)
        }
    }

    private var editActionTitle: String {
        switch (textMode, isEditing) {
        case (.markdown, false): return "Edit Markdown Source"
        case (_, true): return "Done Editing"
        case (.richText, false), (.plainText, false): return "Edit Text"
        }
    }

    func editChromeItem() -> ChromeItem? {
        ChromeItem(symbol: isEditing ? "checkmark" : "pencil", tooltip: editActionTitle, action: { [weak self] in
            self?.toggleEditing()
            self?.pinController?.refreshChrome()
        }, isToggled: isEditing)
    }

    func saveChromeItem() -> ChromeItem? {
        ChromeItem(symbol: "square.and.arrow.down", tooltip: "Save as Markdown") { [weak self] in self?.saveToFile() }
    }

    func chromeItems() -> [ChromeItem] { [] }

    func contextMenuItems() -> [NSMenuItem] {
        [
            .pinAction(editActionTitle, symbol: isEditing ? "checkmark.circle" : "pencil") { [weak self] in
                self?.toggleEditing()
                self?.pinController?.refreshChrome()
            }
        ]
    }

    func saveContextMenuItem() -> NSMenuItem? {
        .pinAction("Save as Markdown…", symbol: "square.and.arrow.down") { [weak self] in self?.saveToFile() }
    }

    func viewContextMenuItems() -> [NSMenuItem] {
        let item = NSMenuItem(title: "Text Mode", action: nil, keyEquivalent: "")
        item.image = NSMenuItem.pinMenuSymbol("textformat")
        let submenu = NSMenu()
        for mode in TextContentMode.allCases {
            let entry = NSMenuItem.pinAction(mode.menuTitle, symbol: mode.symbol) { [weak self] in
                guard let self else { return }
                self.setTextMode(mode, explicit: true)
                self.pinController?.contentDidChange()
            }
            entry.state = textMode == mode ? .on : .off
            submenu.addItem(entry)
        }
        item.submenu = submenu
        return [item]
    }

    func saveToFile() {
        let markdownType = UTType(filenameExtension: "md") ?? .plainText
        PinFileExporter.save(
            data: markdownData(),
            fileExtension: "md",
            allowedContentTypes: [markdownType],
            failureTitle: "Could Not Save Markdown"
        )
    }

    func applyEditorColors(for mode: TextContentMode) {
        let themed = mode == .markdown
        editableTextView.insertionPointColor = themed ? markdownTheme.text : .textColor
        editableTextView.selectedTextAttributes = [
            .backgroundColor: (themed ? markdownTheme.selection : nil) ?? .selectedTextBackgroundColor
        ]
        var linkAttributes = defaultLinkTextAttributes
        linkAttributes[.foregroundColor] = themed ? markdownTheme.link : NSColor.linkColor
        editableTextView.linkTextAttributes = linkAttributes
    }

    func applyPadding() {
        let padding = CGFloat(Preferences.shared.textPadding)
        editableTextView.textContainerInset = NSSize(width: padding, height: padding)
    }

    func applyMarkdownThemeIfNeeded() {
        guard textMode == .markdown, appliedTheme != markdownTheme else { return }
        if isEditing {
            let selection = editableTextView.selectedRange()
            editableTextView.textStorage?.setAttributedString(
                NSAttributedString(string: editableTextView.string, attributes: sourceAttributes)
            )
            editableTextView.setSelectedRange(selection)
            editableTextView.typingAttributes = sourceAttributes
            applyEditorColors(for: .markdown)
            appliedTheme = markdownTheme
            editableTextView.needsDisplay = true
        } else {
            applyCanonical(NSAttributedString(string: documentState.sourceText), mode: .markdown)
            resolveDeferredImages()
        }
    }

    static func markdownSource(from attributed: NSAttributedString) -> String {
        MarkdownLinkSerializer.markdownSource(from: attributed)
    }

    static func idealWrapWidth(for text: NSAttributedString, maxSize: CGSize, padding: CGFloat) -> CGFloat {
        TextLayoutMetrics.idealWrapWidth(for: text, maxSize: maxSize, padding: padding)
    }

    static func measure(_ text: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        TextLayoutMetrics.measure(text, maxWidth: maxWidth)
    }
}
