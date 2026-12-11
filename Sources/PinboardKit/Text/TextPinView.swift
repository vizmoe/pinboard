import AppKit

/// Text pin view coordinating a TextKit 1 stack, editing lifecycle,
/// mode transitions, and deferred image resolution.
final class TextPinView: NSView, PinContentDisplaying, NSTextViewDelegate, DeferredImageHost {
    typealias ModeBinding = TextDocumentState.ModeBinding

    enum EditingState: Equatable {
        case idle
        case editing
    }

    weak var pinController: PinWindowController?

    var imageLoader: RemoteImageFetching {
        get { deferredImages.imageLoader }
        set { deferredImages.imageLoader = newValue }
    }
    var readHTMLPaste: ((NSPasteboard) -> NSAttributedString?)?

    private let scrollView = NSScrollView()
    private let textView: PinTextView
    private let textUndoManager = UndoManager()
    var documentState: TextDocumentState
    private let deferredImages = DeferredImageResolver()
    let defaultLinkTextAttributes: [NSAttributedString.Key: Any]
    var appliedTheme: MarkdownTheme?
    private weak var observedWindow: NSWindow?

    private(set) var editingState: EditingState = .idle
    var isEditing: Bool { editingState == .editing }
    private(set) var formatToolbar: TextFormatToolbar?
    var pinUndoManager: UndoManager? { isEditing ? textUndoManager : nil }

    var modeBinding: ModeBinding { documentState.modeBinding }
    var textMode: TextContentMode { documentState.textMode }
    var hasExplicitTextMode: Bool { documentState.hasExplicitTextMode }

    var minimumPinSize: CGSize { CGSize(width: 140, height: 56) }
    var preferredPaperColor: NSColor? {
        textMode == .markdown ? markdownTheme.background : nil
    }

    var editableTextView: NSTextView { textView }
    var laidOutTextFrame: NSRect { textView.frame }
    var textWrapWidth: CGFloat { textView.textContainer?.size.width ?? 0 }
    var isFullyTransparent: Bool {
        !textView.drawsBackground && !scrollView.drawsBackground && !scrollView.contentView.drawsBackground
    }

    static let sourceFont = TextDefaults.font

    var markdownTheme: MarkdownTheme { Preferences.shared.markdownTheme }
    var sourceAttributes: [NSAttributedString.Key: Any] {
        [
            .font: Self.sourceFont,
            .foregroundColor: markdownTheme.text,
            .paragraphStyle: TextDefaults.paragraphStyle
        ]
    }

    init(
        attributedString: NSAttributedString,
        mode: TextContentMode = .richText,
        hasExplicitMode: Bool = false,
        readHTMLPaste: ((NSPasteboard) -> NSAttributedString?)? = nil
    ) {
        self.readHTMLPaste = readHTMLPaste
        documentState = TextDocumentState(
            attributedString: attributedString,
            mode: mode,
            hasExplicitMode: hasExplicitMode
        )
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        textView = PinTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 200), textContainer: container)
        defaultLinkTextAttributes = textView.linkTextAttributes ?? [:]
        super.init(frame: .zero)

        configureScrollView(scrollView, textView: textView)
        applyPadding()
        applyCanonical(attributedString, mode: mode)
        textView.setReadOnlyMode()
        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesChanged),
            name: Preferences.didChange, object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let observedWindow {
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.didResizeNotification, object: observedWindow
            )
            self.observedWindow = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        observedWindow = window
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowGeometryChanged),
            name: NSWindow.didResizeNotification, object: window
        )
        syncWrapWidth()
    }

    @objc private func windowGeometryChanged() {
        formatToolbar?.reposition()
        syncWrapWidth()
    }

    override func layout() {
        super.layout()
        syncWrapWidth()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncWrapWidth()
    }

    private func syncWrapWidth() {
        let contentSize = scrollView.contentSize
        guard contentSize.width > 1, let container = textView.textContainer else { return }

        let wrapWidth = max(contentSize.width - textView.textContainerInset.width * 2, 1)
        if abs(container.size.width - wrapWidth) > 0.5 {
            container.size = NSSize(width: wrapWidth, height: .greatestFiniteMagnitude)
        }
        if let storage = textView.textStorage {
            TextLayoutMetrics.fitAttachmentBounds(
                in: storage,
                layoutManager: textView.layoutManager,
                wrapWidth: wrapWidth
            )
        }
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        if abs(textView.frame.width - contentSize.width) > 0.5 {
            textView.setFrameSize(NSSize(width: contentSize.width, height: textView.frame.height))
        }
        textView.layoutManager?.ensureLayout(for: container)
        textView.sizeToFit()
        textView.needsDisplay = true
    }

    // MARK: - Canonical & display content

    var attributedString: NSAttributedString {
        documentState.canonicalAttributedString(
            liveRichText: textView.textStorage.map(NSAttributedString.init(attributedString:)),
            liveEditorText: textView.string,
            isEditing: isEditing
        )
    }

    var renderedAttributedString: NSAttributedString {
        documentState.renderedAttributedString(
            theme: markdownTheme,
            liveRichText: textView.textStorage.map(NSAttributedString.init(attributedString:)),
            liveEditorText: textView.string,
            isEditing: isEditing
        )
    }

    var displayAttributedString: NSAttributedString {
        if isEditing {
            return textMode == .markdown
                ? NSAttributedString(string: documentState.sourceText, attributes: sourceAttributes)
                : attributedString
        }
        return textView.textStorage.map(NSAttributedString.init(attributedString:)) ?? NSAttributedString()
    }

    func markdownData() -> Data {
        documentState.markdownData(
            liveRichText: textView.textStorage.map(NSAttributedString.init(attributedString:)),
            liveEditorText: textView.string,
            isEditing: isEditing
        )
    }

    // MARK: - Modes & editing

    func setTextMode(_ mode: TextContentMode, explicit: Bool) {
        let currentCanonical = attributedString
        if isEditing, mode != textMode { endEditing() }
        guard let next = documentState.switchMode(to: mode, explicit: explicit, currentCanonical: currentCanonical) else {
            return
        }
        applyCanonical(next, mode: mode)
        if !isEditing { textView.setReadOnlyMode() }
        resolveDeferredImages()
        pinController?.applyThemeBackground()
        pinController?.refreshChrome()
    }

    func applyCanonical(_ attributed: NSAttributedString, mode: TextContentMode) {
        deferredImages.reset()
        textView.isRichText = mode == .richText
        documentState.syncSource(from: attributed, for: mode)
        switch mode {
        case .richText:
            let styled = TextDefaults.applyingDefaults(to: attributed)
            textView.textStorage?.setAttributedString(styled)
            textView.typingAttributes = styled.length > 0
                ? styled.attributes(at: styled.length - 1, effectiveRange: nil)
                : TextDefaults.attributes
        case .plainText:
            textView.textStorage?.setAttributedString(
                NSAttributedString(string: documentState.sourceText, attributes: TextDefaults.attributes)
            )
            textView.typingAttributes = TextDefaults.attributes
        case .markdown:
            textView.textStorage?.setAttributedString(
                MarkdownRenderer.render(documentState.sourceText, style: .init(theme: markdownTheme))
            )
            textView.typingAttributes = sourceAttributes
            appliedTheme = markdownTheme
        }
        textUndoManager.removeAllActions()
        applyEditorColors(for: mode)
        syncWrapWidth()
    }

    func beginEditing(at pointInTextView: NSPoint?) {
        pinController?.requestKeyboardFocus()
        if editingState == .idle {
            editingState = .editing
            if textMode == .markdown {
                deferredImages.reset()
                textView.isRichText = false
                textView.typingAttributes = sourceAttributes
                textView.textStorage?.setAttributedString(
                    NSAttributedString(string: documentState.sourceText, attributes: sourceAttributes)
                )
                textUndoManager.removeAllActions()
            }
            textView.setEditableMode()
            pinController?.rootView.isEditingContent = true
            showFormatToolbar()
        }
        window?.makeFirstResponder(textView)
        if let pointInTextView, textMode != .markdown {
            let index = textView.characterIndexForInsertion(at: pointInTextView)
            textView.setSelectedRange(NSRange(location: index, length: 0))
        }
        formatToolbar?.syncFromSelection()
        textView.needsDisplay = true
        syncWrapWidth()
    }

    func endEditing() {
        guard editingState == .editing else { return }
        editingState = .idle
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        if textMode == .markdown {
            deferredImages.reset()
            documentState.setSourceText(textView.string)
            textView.isRichText = false
            textView.textStorage?.setAttributedString(
                MarkdownRenderer.render(documentState.sourceText, style: .init(theme: markdownTheme))
            )
            textView.typingAttributes = sourceAttributes
            textUndoManager.removeAllActions()
        }
        textView.setReadOnlyMode()
        pinController?.rootView.isEditingContent = false
        formatToolbar?.hide()
        if window?.firstResponder === textView { window?.makeFirstResponder(nil) }
        textView.needsDisplay = true
        syncWrapWidth()
        deferredImages.flushPending(host: self)
        resolveDeferredImages()
        pinController?.refreshChrome()
    }

    func resumeEditingFocus() {
        guard isEditing else { return }
        pinController?.requestKeyboardFocus()
        window?.makeFirstResponder(textView)
    }

    func handleResignKey() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditing else { return }
            guard NSApp.isActive else { return self.endEditing() }
            if let key = NSApp.keyWindow, key is PinPanel, key !== self.window { self.endEditing() }
        }
    }

    func toggleEditing() {
        if isEditing {
            endEditing()
        } else {
            beginEditing(at: nil)
            textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        }
    }

    private func showFormatToolbar() {
        guard textMode == .richText, let window else { return }
        if formatToolbar == nil { formatToolbar = TextFormatToolbar(pin: self) }
        formatToolbar?.show(attachedTo: window)
    }

    // MARK: - DeferredImageHost & NSTextViewDelegate

    func resolveDeferredImages() { deferredImages.resolve(host: self) }
    var textStorageForDeferredImages: NSTextStorage? { textView.textStorage }
    var wrapWidthForDeferredImages: CGFloat { textWrapWidth }
    var shouldDeferImageMutation: Bool { textMode == .richText && isEditing }

    func deferredImageDidInstall(in range: NSRange) {
        textView.layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        textView.layoutManager?.invalidateDisplay(forCharacterRange: range)
        syncWrapWidth()
        pinController?.growToFitContent()
        notifyDeferredImageUpdate()
    }

    func deferredImageDidFallbackToAltText() {
        syncWrapWidth()
        notifyDeferredImageUpdate()
    }

    private func notifyDeferredImageUpdate() {
        if textMode == .richText { pinController?.contentDidChange() }
        else { pinController?.manager?.notifyChange() }
    }

    func textViewDidChangeSelection(_ notification: Notification) { formatToolbar?.syncFromSelection() }

    func textDidChange(_ notification: Notification) {
        documentState.noteUserEdit(liveText: textView.string)
        if textMode == .richText { formatToolbar?.syncFromSelection() }
        pinController?.contentDidChange()
    }

    func didInstallInWindow(imageLoader: RemoteImageFetching) {
        self.imageLoader = imageLoader
        resolveDeferredImages()
    }

    func applyPreferences(_ preferences: Preferences) -> Bool {
        guard !hasExplicitTextMode, textMode != preferences.textMode else { return false }
        setTextMode(preferences.textMode, explicit: false)
        return true
    }

    @objc private func preferencesChanged() {
        applyPadding()
        applyMarkdownThemeIfNeeded()
    }
}
