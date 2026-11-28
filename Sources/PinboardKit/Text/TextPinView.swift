import AppKit
import UniformTypeIdentifiers

/// Text pin. Rich text pins keep an `NSAttributedString` end to end so RTF
/// attributes survive import, editing and copy-out untouched. Markdown pins
/// keep the raw source as canonical content: while idle they show the rendered
/// document; the Edit action opens the source.
final class TextPinView: NSView, PinContentDisplaying, NSTextViewDelegate {
    weak var pinController: PinWindowController?

    /// Loads images referenced by the text — pasted HTML the importer left as
    /// an empty attachment, and Markdown `![alt](url)`. `PinWindowManager`
    /// injects its loader when the pin is created so tests never hit the
    /// network, and the view re-resolves after every re-render.
    var imageLoader: RemoteImageFetching = RemoteImageLoader.shared

    /// Explicit provenance of this pin's `TextContentMode` so following the
    /// global default vs. an explicit per-pin choice is a single value.
    enum ModeBinding: Equatable {
        case followingDefault(TextContentMode)
        case explicit(TextContentMode)

        var mode: TextContentMode {
            switch self {
            case .followingDefault(let mode), .explicit(let mode): return mode
            }
        }

        var isExplicit: Bool {
            if case .explicit = self { return true }
            return false
        }
    }

    /// Explicit interaction state of a text pin.
    enum EditingState: Equatable {
        case idle
        case editing
    }

    private let scrollView = NSScrollView()
    private let textView: PinTextView
    private let textUndoManager = UndoManager()
    private(set) var editingState: EditingState = .idle
    var isEditing: Bool { editingState == .editing }
    private(set) var formatToolbar: TextFormatToolbar?
    var pinUndoManager: UndoManager? { isEditing ? textUndoManager : nil }

    private(set) var modeBinding: ModeBinding
    /// How this pin currently interprets its text.
    var textMode: TextContentMode { modeBinding.mode }
    /// False while the pin follows `Preferences.textMode`. A per-window switch
    /// pins the mode so later global changes leave this pin alone.
    var hasExplicitTextMode: Bool { modeBinding.isExplicit }

    /// Raw source for the non-rich modes. A Markdown pin renders it for
    /// display; a Plain Text pin shows it as-is. Rich pins never use it.
    private var sourceText: String
    /// The representation this pin had before the last mode switch. Kept until
    /// the next content edit, so a switch made by accident — or by the global
    /// default — can be flipped back without losing formatting.
    private var modeBackup: (mode: TextContentMode, attributed: NSAttributedString)?
    /// Tracks attachments currently awaiting an async remote fetch so repeated
    /// `resolveDeferredImages()` passes never attach duplicate callbacks.
    private var inFlightAttachments: Set<ObjectIdentifier> = []

    var minimumPinSize: CGSize { CGSize(width: 140, height: 56) }
    var preferredPaperColor: NSColor? {
        textMode == .markdown ? markdownTheme.background : nil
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

    var previewTitle: String { menuSummary(attachmentText: "Image") ?? "Empty Text" }
    var menuPreviewText: String? { menuSummary(attachmentText: "") }

    private func menuSummary(attachmentText: String) -> String? {
        let text = textView.string
        let prefix = text.prefix(240)
        let summary = prefix.replacingOccurrences(of: "\u{FFFC}", with: attachmentText)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !summary.isEmpty else { return nil }
        let truncated = summary.count > 60 || prefix.endIndex != text.endIndex
        return String(summary.prefix(60)) + (truncated ? "…" : "")
    }

    func menuPreview(fitting maxSize: CGSize) -> NSImage? {
        // Use the live display (including resolved attachments or unsaved source)
        // in an independent TextKit stack; never relayout the user's editor.
        guard let live = textView.textStorage, maxSize.width > 24, maxSize.height > 24 else { return nil }
        let length = min(live.length, 4096)
        let range = (live.string as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: 0, length: length))
        let storage = NSTextStorage(attributedString: live.attributedSubstring(from: range))
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: maxSize.width - 24, height: maxSize.height - 24))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byTruncatingTail
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(for: container)
        let paper = textMode == .markdown ? markdownTheme.background : nil
        return PinMenuPreview.image(size: maxSize) { graphics, rect in
            (paper ?? NSColor.textBackgroundColor).setFill()
            rect.fill()
            let context = graphics.cgContext
            context.translateBy(x: 12, y: rect.height - 12)
            context.scaleBy(x: 1, y: -1)
            context.clip(to: CGRect(origin: .zero, size: container.size))
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            layout.drawBackground(forGlyphRange: glyphs, at: .zero)
            layout.drawGlyphs(forGlyphRange: glyphs, at: .zero)
        }
    }

    /// Exposed for `TextFormatter`, which applies attributes to this view.
    var editableTextView: NSTextView { textView }

    /// Uses the app-wide default font and paragraph style while editing raw
    /// Markdown source so typography and line layout stay unified across modes.
    static let sourceFont = TextDefaults.font

    private static func sourceAttributes(for theme: MarkdownTheme) -> [NSAttributedString.Key: Any] {
        [
            .font: sourceFont,
            .foregroundColor: theme.text,
            .paragraphStyle: TextDefaults.paragraphStyle
        ]
    }

    private var sourceAttributes: [NSAttributedString.Key: Any] {
        Self.sourceAttributes(for: markdownTheme)
    }

    /// The palette a Markdown pin renders and edits with.
    private var markdownTheme: MarkdownTheme { Preferences.shared.markdownTheme }

    /// The theme the visible document was last built with; every preference
    /// change lands in `preferencesChanged`, and this keeps the re-render a
    /// no-op for unrelated ones.
    private var appliedTheme: MarkdownTheme?

    /// How AppKit is about to paint `.link` runs (underline, pointing hand),
    /// captured before any theme touches it. A themed pin swaps only the
    /// colour: run attributes are ignored for links.
    private let defaultLinkTextAttributes: [NSAttributedString.Key: Any]

    init(attributedString: NSAttributedString, mode: TextContentMode = .richText, hasExplicitMode: Bool = false) {
        modeBinding = hasExplicitMode ? .explicit(mode) : .followingDefault(mode)
        sourceText = mode == .markdown
            ? Self.markdownSource(from: attributedString)
            : attributedString.string
        // Explicit TextKit 1 stack: TextKit 2 lays out through the display
        // cycle, which is skipped while the run loop sits in event-tracking
        // mode — exactly when a live window resize needs to re-wrap.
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

        textView.pinView = self
        textView.delegate = self
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        // Every layer of the stack must be clear or a grey plate shows through.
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

        applyPadding()
        apply(canonical: attributedString, mode: mode)
        textView.setReadOnlyMode()
        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesChanged),
            name: Preferences.didChange, object: nil
        )
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowGeometryChanged),
            name: NSWindow.didResizeNotification, object: window
        )
        syncWrapWidth()
    }

    /// Posted synchronously from `setFrame(_:display:)`, including inside the
    /// modal loop that drives edge resizing.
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

    /// Re-wraps the text for the current window width, synchronously.
    private func syncWrapWidth() {
        let contentSize = scrollView.contentSize
        guard contentSize.width > 1, let container = textView.textContainer else { return }

        let wrapWidth = max(contentSize.width - textView.textContainerInset.width * 2, 1)
        if abs(container.size.width - wrapWidth) > 0.5 {
            container.size = NSSize(width: wrapWidth, height: .greatestFiniteMagnitude)
        }
        fitAttachmentBounds(to: wrapWidth)
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        if abs(textView.frame.width - contentSize.width) > 0.5 {
            textView.setFrameSize(NSSize(width: contentSize.width, height: textView.frame.height))
        }
        textView.layoutManager?.ensureLayout(for: container)
        textView.sizeToFit()
        textView.needsDisplay = true
    }

    private func fitAttachmentBounds(to wrapWidth: CGFloat) {
        guard wrapWidth > 1, let storage = textView.textStorage, storage.length > 0 else { return }
        storage.enumerateAttribute(.attachment, in: storage.fullRange, options: []) { value, range, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            if attachment.image == nil,
               storage.attribute(DeferredImages.sourceAttribute, at: range.location, effectiveRange: nil) == nil,
               let data = attachment.fileWrapper?.regularFileContents,
               let image = NSImage(data: data), image.isValid {
                attachment.image = image
            }
            guard let image = attachment.image else { return }
            let fitted = Self.imageBounds(for: image, fitting: wrapWidth)
            if attachment.bounds != fitted {
                attachment.bounds = fitted
                textView.layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// Frame of the text view inside the scroll view; its width is the wrap
    /// width and its height grows as lines wrap.
    var laidOutTextFrame: NSRect { textView.frame }

    /// Width the text container wraps at.
    var textWrapWidth: CGFloat { textView.textContainer?.size.width ?? 0 }

    /// True when nothing in the text stack paints a backdrop.
    var isFullyTransparent: Bool {
        !textView.drawsBackground && !scrollView.drawsBackground && !scrollView.contentView.drawsBackground
    }

    /// The pin's canonical content: the live rich text, or the raw source for
    /// Plain Text and Markdown pins. Never a rendered document.
    var attributedString: NSAttributedString {
        switch textMode {
        case .richText:
            return textView.textStorage.map { NSAttributedString(attributedString: $0) } ?? NSAttributedString()
        case .plainText, .markdown:
            let source = isEditing ? textView.string : sourceText
            return NSAttributedString(string: source,
                                      attributes: TextDefaults.attributes)
        }
    }

    /// The rendered Markdown document, regardless of editing state. In the
    /// other modes this is simply the canonical text.
    var renderedAttributedString: NSAttributedString {
        textMode == .markdown
            ? MarkdownRenderer.render(sourceText, style: .init(theme: markdownTheme))
            : attributedString
    }

    /// What the text stack currently draws (or edits).
    private var displayAttributedString: NSAttributedString {
        if isEditing {
            return textMode == .markdown
                ? NSAttributedString(string: sourceText, attributes: sourceAttributes)
                : attributedString
        }
        // Idle: the storage is exactly what is shown — for Markdown that is
        // the rendered document, with any images already resolved. Rendering
        // again here would measure placeholders the pin no longer shows.
        return textView.textStorage.map { NSAttributedString(attributedString: $0) } ?? NSAttributedString()
    }

    // MARK: - Modes

    /// Switches between rich text, plain text and Markdown. `explicit` marks a
    /// user choice, which makes the pin stop following the global default.
    ///
    /// Conversions are symmetrical: the characters always survive, formatting
    /// is kept only when the target is rich text, and Markdown renders into
    /// rich text. The pre-switch representation is remembered until the next
    /// edit, so an immediate switch back restores it exactly.
    func setTextMode(_ mode: TextContentMode, explicit: Bool) {
        let isExplicit = explicit || hasExplicitTextMode
        guard mode != textMode else {
            modeBinding = isExplicit ? .explicit(mode) : .followingDefault(mode)
            return
        }
        if isEditing { endEditing() }

        let previousMode = textMode
        let previous = attributedString
        let next: NSAttributedString
        if let backup = modeBackup, backup.mode == mode {
            next = backup.attributed
            modeBackup = nil
        } else {
            let sourceForConversion: (mode: TextContentMode, attributed: NSAttributedString)
            if let backup = modeBackup, backup.mode == .richText {
                sourceForConversion = backup
            } else {
                sourceForConversion = (previousMode, previous)
                if modeBackup == nil || previousMode == .richText {
                    modeBackup = (previousMode, previous)
                }
            }
            next = Self.convert(sourceForConversion.attributed, from: sourceForConversion.mode, to: mode)
        }
        modeBinding = isExplicit ? .explicit(mode) : .followingDefault(mode)
        apply(canonical: next, mode: mode)
        if !isEditing { textView.setReadOnlyMode() }
        // A Markdown document can carry images, and a switch into rich text
        // keeps them; anything still unresolved is picked up here.
        resolveDeferredImages()
        pinController?.applyThemeBackground()
        pinController?.refreshChrome()
    }

    /// Canonical representation of `content` after switching from `oldMode` to
    /// `newMode`. Only a rich target converts: Markdown renders into real rich
    /// text; everything else carries the characters and lets the target mode
    /// decide how to display them.
    private static func convert(_ content: NSAttributedString,
                                from oldMode: TextContentMode,
                                to newMode: TextContentMode) -> NSAttributedString {
        switch newMode {
        case .richText:
            return oldMode == .markdown
                ? MarkdownRenderer.render(content.string)
                : NSAttributedString(string: content.string,
                                     attributes: TextDefaults.attributes)
        case .plainText:
            return NSAttributedString(string: content.string,
                                      attributes: TextDefaults.attributes)
        case .markdown:
            return NSAttributedString(string: markdownSource(from: content),
                                      attributes: TextDefaults.attributes)
        }
    }

    /// Extracts a Markdown source string from `attributed`, converting rich
    /// `.link` attribute runs into `[label](url)` syntax so hyperlinks from
    /// pasted RTF/HTML survive when pins are created in or switched to Markdown.
    static func markdownSource(from attributed: NSAttributedString) -> String {
        guard attributed.length > 0 else { return "" }
        let fullRange = NSRange(location: 0, length: attributed.length)
        var hasLinks = false
        attributed.enumerateAttribute(.link, in: fullRange, options: []) { value, _, stop in
            if linkDestination(from: value) != nil {
                hasLinks = true
                stop.pointee = true
            }
        }
        guard hasLinks else { return attributed.string }

        let nsString = attributed.string as NSString
        var output = ""
        attributed.enumerateAttribute(.link, in: fullRange, options: []) { value, range, _ in
            let segment = nsString.substring(with: range)
            guard let destination = linkDestination(from: value) else {
                output.append(segment)
                return
            }
            let trimmed = splitSurroundingWhitespace(segment)
            let core = trimmed.core
            guard !core.isEmpty, core != "\u{FFFC}" else {
                output.append(segment)
                return
            }
            if core == destination || destination == "mailto:\(core)" {
                output.append(segment)
                return
            }
            let formattedDestination = formatMarkdownDestination(destination)
            output.append("\(trimmed.leading)[\(core)](\(formattedDestination))\(trimmed.trailing)")
        }
        return output
    }

    private static func linkDestination(from value: Any?) -> String? {
        if let url = value as? URL, !url.absoluteString.isEmpty {
            return url.absoluteString
        }
        if let str = value as? String, !str.isEmpty {
            return str
        }
        return nil
    }

    private static func splitSurroundingWhitespace(_ text: String) -> (leading: String, core: String, trailing: String) {
        let scalars = text.unicodeScalars
        let ws = CharacterSet.whitespacesAndNewlines
        var start = scalars.startIndex
        while start < scalars.endIndex, ws.contains(scalars[start]) {
            start = scalars.index(after: start)
        }
        var end = scalars.endIndex
        while end > start {
            let prev = scalars.index(before: end)
            if ws.contains(scalars[prev]) {
                end = prev
            } else {
                break
            }
        }
        return (
            leading: String(scalars[scalars.startIndex..<start]),
            core: String(scalars[start..<end]),
            trailing: String(scalars[end..<scalars.endIndex])
        )
    }

    private static func formatMarkdownDestination(_ urlString: String) -> String {
        let hasWhitespace = urlString.unicodeScalars.contains {
            CharacterSet.whitespacesAndNewlines.contains($0)
        }
        var depth = 0
        var balancedParens = true
        for ch in urlString {
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                depth -= 1
                if depth < 0 {
                    balancedParens = false
                    break
                }
            }
        }
        if depth != 0 { balancedParens = false }
        return (hasWhitespace || !balancedParens) ? "<\(urlString)>" : urlString
    }

    /// Applies the global default; a pin the user switched individually keeps
    /// its own mode.
    func applyGlobalTextMode(_ mode: TextContentMode) {
        guard !hasExplicitTextMode else { return }
        setTextMode(mode, explicit: false)
    }

    /// Installs a canonical representation for `mode` and shows it.
    private func apply(canonical attributed: NSAttributedString, mode: TextContentMode) {
        inFlightAttachments.removeAll()
        textView.isRichText = mode == .richText
        switch mode {
        case .richText:
            let styled = TextDefaults.applyingDefaults(to: attributed)
            textView.textStorage?.setAttributedString(styled)
            textView.typingAttributes = styled.length > 0
                ? styled.attributes(at: styled.length - 1, effectiveRange: nil)
                : TextDefaults.attributes
        case .plainText:
            sourceText = attributed.string
            textView.textStorage?.setAttributedString(
                NSAttributedString(string: sourceText,
                                   attributes: TextDefaults.attributes)
            )
            textView.typingAttributes = TextDefaults.attributes
        case .markdown:
            sourceText = Self.markdownSource(from: attributed)
            textView.textStorage?.setAttributedString(
                MarkdownRenderer.render(sourceText, style: .init(theme: markdownTheme))
            )
            textView.typingAttributes = sourceAttributes
            appliedTheme = markdownTheme
        }
        textUndoManager.removeAllActions()
        applyEditorColors(for: mode)
        syncWrapWidth()
    }

    /// Caret and selection colours that stay readable on the pin's paper: the
    /// Markdown source editor sits on the theme's background.
    private func applyEditorColors(for mode: TextContentMode) {
        let themed = mode == .markdown
        textView.insertionPointColor = themed ? markdownTheme.text : .textColor
        textView.selectedTextAttributes = [
            .backgroundColor: (themed ? markdownTheme.selection : nil) ?? .selectedTextBackgroundColor
        ]
        // AppKit draws `.link` runs with `linkTextAttributes`, not their own
        // colour, so links keep the theme's blue instead of the system accent.
        var linkAttributes = defaultLinkTextAttributes
        linkAttributes[.foregroundColor] = themed ? markdownTheme.link : NSColor.linkColor
        textView.linkTextAttributes = linkAttributes
    }

    // MARK: - Editing

    func beginEditing(at pointInTextView: NSPoint?) {
        pinController?.requestKeyboardFocus()
        if editingState == .idle {
            editingState = .editing
            if textMode == .markdown {
                // Swap the rendered document for the source the user edits.
                inFlightAttachments.removeAll()
                textView.isRichText = false
                textView.typingAttributes = sourceAttributes
                textView.textStorage?.setAttributedString(
                    NSAttributedString(string: sourceText, attributes: sourceAttributes)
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
            inFlightAttachments.removeAll()
            sourceText = textView.string
            textView.isRichText = false
            textView.textStorage?.setAttributedString(
                MarkdownRenderer.render(sourceText, style: .init(theme: markdownTheme))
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
        // The edited source may reference images the display has not shown yet.
        resolveDeferredImages()
        pinController?.refreshChrome()
    }

    /// Keyboard focus goes back to the text after a toolbar interaction, which
    /// may have made the toolbar panel (e.g. the size field) the key window.
    func resumeEditingFocus() {
        guard isEditing else { return }
        pinController?.requestKeyboardFocus()
        window?.makeFirstResponder(textView)
    }

    /// Editing continues while focus sits in our own toolbar, the colour panel
    /// or the font panel — including when nothing is key, which happens while a
    /// colour popover is open. It ends when another pin or another app takes over.
    func handleResignKey() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditing else { return }
            guard NSApp.isActive else { return self.endEditing() }
            if let key = NSApp.keyWindow, key is PinPanel, key !== self.window { self.endEditing() }
        }
    }

    private func showFormatToolbar() {
        // Markdown source editing has no rich formatting controls.
        guard textMode == .richText, let window else { return }
        if formatToolbar == nil { formatToolbar = TextFormatToolbar(pin: self) }
        formatToolbar?.show(attachedTo: window)
    }

    // MARK: - Deferred images

    /// An attachment that still shows a placeholder because its image has not
    /// been resolved yet.
    private struct DeferredImage {
        let source: String
        let alt: String?
        let attachment: NSTextAttachment
    }

    /// Fills in the images the text references.
    ///
    /// `ClipboardReader` tags the attachments of pasted HTML (AppKit's
    /// importer never resolves `<img>` content) and `MarkdownRenderer` tags
    /// `![alt](url)`; both carry `DeferredImages.sourceAttribute`. Local
    /// sources (`data:`, `file:`) are read here, remote ones are fetched, and
    /// a source that cannot be loaded falls back to its alt text.
    func resolveDeferredImages() {
        for image in deferredImages() {
            if let data = DeferredImages.localData(from: image.source) {
                install(data, for: image)
            } else if let url = URL(string: image.source),
                      url.scheme == "http" || url.scheme == "https" {
                let attachmentID = ObjectIdentifier(image.attachment)
                guard inFlightAttachments.insert(attachmentID).inserted else { continue }
                imageLoader.fetch(url) { [weak self] data in
                    guard let self else { return }
                    self.inFlightAttachments.remove(attachmentID)
                    if let data {
                        self.install(data, for: image)
                    } else {
                        self.showAltText(for: image)
                    }
                }
            } else {
                // Relative or unsupported URL: nothing to load.
                showAltText(for: image)
            }
        }
    }

    private func deferredImages() -> [DeferredImage] {
        guard let storage = textView.textStorage else { return [] }
        var images: [DeferredImage] = []
        storage.enumerateAttribute(DeferredImages.sourceAttribute,
                                   in: storage.fullRange, options: []) { value, range, _ in
            guard let source = value as? String,
                  let attachment = storage.attribute(.attachment, at: range.location,
                                                     effectiveRange: nil) as? NSTextAttachment else { return }
            images.append(DeferredImage(
                source: source,
                alt: storage.attribute(DeferredImages.altAttribute, at: range.location,
                                       effectiveRange: nil) as? String,
                attachment: attachment
            ))
        }
        return images
    }

    private func install(_ data: Data, for image: DeferredImage) {
        guard let nsImage = NSImage(data: data), nsImage.isValid else {
            showAltText(for: image)
            return
        }
        guard let range = currentRange(of: image) else { return }

        // The attachment may be painted any time after the read; setting the
        // image and fitting it to the current wrap width is all that is
        // needed — RTFD (copy-out and history) encodes the attachment from the
        // image, so the placeholder bytes never travel with the pin.
        image.attachment.image = nsImage
        image.attachment.bounds = Self.imageBounds(for: nsImage, fitting: textWrapWidth)
        textView.textStorage?.removeAttribute(DeferredImages.sourceAttribute, range: range)

        textView.layoutManager?.invalidateLayout(forCharacterRange: range,
                                                 actualCharacterRange: nil)
        textView.layoutManager?.invalidateDisplay(forCharacterRange: range)
        syncWrapWidth()
        pinController?.growToFitContent()
        if textMode == .richText {
            pinController?.contentDidChange()
        } else {
            pinController?.manager?.notifyChange()
        }
    }

    /// The image could not be loaded: its alt text takes the placeholder's
    /// place, so a broken, relative or closed-off URL still reads as
    /// something. Producers without alt text (pasted HTML) keep their
    /// placeholder instead.
    private func showAltText(for image: DeferredImage) {
        guard let alt = image.alt, !alt.isEmpty,
              let range = currentRange(of: image),
              let storage = textView.textStorage else { return }

        var attributes = storage.attributes(at: range.location, effectiveRange: nil)
        attributes.removeValue(forKey: .attachment)
        attributes.removeValue(forKey: DeferredImages.sourceAttribute)
        attributes.removeValue(forKey: DeferredImages.altAttribute)
        storage.replaceCharacters(in: range, with: NSAttributedString(string: alt, attributes: attributes))

        syncWrapWidth()
        if textMode == .richText {
            pinController?.contentDidChange()
        } else {
            pinController?.manager?.notifyChange()
        }
    }

    /// The attachment's current range — found by identity, because text typed
    /// while the image was loading may have shifted it.
    private func currentRange(of image: DeferredImage) -> NSRange? {
        guard let storage = textView.textStorage else { return nil }
        var found: NSRange?
        storage.enumerateAttribute(DeferredImages.sourceAttribute,
                                   in: storage.fullRange, options: []) { value, range, stop in
            guard (value as? String) == image.source,
                  (storage.attribute(.attachment, at: range.location,
                                     effectiveRange: nil) as? NSTextAttachment) === image.attachment else { return }
            found = range
            stop.pointee = true
        }
        return found
    }

    /// Scales the image to the current wrap width; small images keep their
    /// natural size.
    private static func imageBounds(for image: NSImage, fitting width: CGFloat) -> NSRect {
        let size = image.size
        guard size.width > 1, size.height > 1 else { return .zero }
        let scale = width > 1 ? min(1, width / size.width) : 1
        return NSRect(x: 0, y: 0,
                      width: (size.width * scale).rounded(.down),
                      height: (size.height * scale).rounded(.down))
    }

    // MARK: - NSTextViewDelegate

    func textViewDidChangeSelection(_ notification: Notification) {
        formatToolbar?.syncFromSelection()
    }

    func textDidChange(_ notification: Notification) {
        // Any real edit makes the pre-switch representation stale.
        modeBackup = nil
        if textMode == .richText {
            formatToolbar?.syncFromSelection()
        } else {
            sourceText = textView.string
        }
        pinController?.contentDidChange()
    }

    func toggleEditing() {
        if isEditing {
            endEditing()
        } else {
            beginEditing(at: nil)
            textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        }
    }

    // MARK: - PinContentDisplaying

    func idealSize(fitting maxSize: CGSize) -> CGSize {
        let padding = CGFloat(Preferences.shared.textPadding)
        let text = displayAttributedString
        let maxTextWidth = Self.idealWrapWidth(for: text, maxSize: maxSize, padding: padding)
        let measured = TextPinView.measure(text, maxWidth: maxTextWidth)
        let width = min(max(measured.width + padding * 2 + 2, minimumPinSize.width), maxSize.width)
        let height = min(max(measured.height + padding * 2 + 2, minimumPinSize.height), maxSize.height)
        return CGSize(width: ceil(width), height: ceil(height))
    }

    /// Computes a wrap width tailored to the text volume so short snippets open
    /// in compact cards while multi-paragraph notes scale up smoothly instead of
    /// using a fixed width.
    static func idealWrapWidth(for text: NSAttributedString, maxSize: CGSize, padding: CGFloat) -> CGFloat {
        let maxAllowed = max(120, min(maxSize.width, 680) - padding * 2)
        guard text.length > 0 else { return min(160, maxAllowed) }

        let fullRange = NSRange(location: 0, length: text.length)
        var hasAttachment = false
        text.enumerateAttribute(.attachment, in: fullRange, options: []) { value, _, stop in
            if value != nil {
                hasAttachment = true
                stop.pointee = true
            }
        }
        if !hasAttachment {
            text.enumerateAttribute(DeferredImages.sourceAttribute, in: fullRange, options: []) { value, _, stop in
                if value != nil {
                    hasAttachment = true
                    stop.pointee = true
                }
            }
        }

        let minMultiLineWidth = min(240, maxAllowed)
        let unwrapped = measure(text, maxWidth: 10_000)
        if !hasAttachment {
            if unwrapped.width <= minMultiLineWidth {
                return max(120, unwrapped.width)
            }
            if !text.string.contains("\n"), unwrapped.width <= min(maxAllowed, 360) {
                return unwrapped.width
            }
        }

        let referenceWidth = min(460, maxAllowed)
        let ref = measure(text, maxWidth: referenceWidth)
        let area = max(ref.width, minMultiLineWidth) * max(ref.height, 24)
        var target = ceil(sqrt(1.8 * area))
        if hasAttachment {
            target = max(target, min(maxAllowed, 520 - padding * 2))
        }
        return min(max(target, minMultiLineWidth), maxAllowed)
    }

    func currentContent() -> PinContent { .text(attributedString) }

    func captureState() -> PinContentState {
        PinContentState(content: currentContent(), textMode: textMode)
    }

    func cursor(at point: NSPoint) -> NSCursor { isEditing ? .iBeam : .openHand }

    /// Rich text writes RTFD/RTF plus a plain text fallback, so formatting
    /// survives the round trip. Plain Text and Markdown pins carry no
    /// formatting, so they copy their source verbatim.
    /// Writes to a specific pasteboard; tests use a private one so they never
    /// disturb the user's clipboard.
    @discardableResult
    func copy(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        switch textMode {
        case .richText:
            return pasteboard.writeObjects([attributedString])
        case .plainText, .markdown:
            return pasteboard.setString(attributedString.string, forType: .string)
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
        ChromeItem(symbol: isEditing ? "checkmark" : "pencil",
                   tooltip: editActionTitle,
                   action: { [weak self] in
                       self?.toggleEditing()
                       self?.pinController?.refreshChrome()
                   },
                   isToggled: isEditing)
    }

    func saveChromeItem() -> ChromeItem? {
        ChromeItem(symbol: "square.and.arrow.down", tooltip: "Save as Markdown") { [weak self] in
            self?.saveToFile()
        }
    }

    func chromeItems() -> [ChromeItem] { [] }

    func contextMenuItems() -> [NSMenuItem] {
        [
            .pinAction(
                editActionTitle,
                symbol: isEditing ? "checkmark.circle" : "pencil"
            ) { [weak self] in
                self?.toggleEditing()
                self?.pinController?.refreshChrome()
            }
        ]
    }

    func saveContextMenuItem() -> NSMenuItem? {
        .pinAction("Save as Markdown…", symbol: "square.and.arrow.down") { [weak self] in
            self?.saveToFile()
        }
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

    // MARK: - Export

    /// Markdown export: the source of a Markdown pin, the characters of a plain
    /// pin, and a rich pin's text with its hyperlinks as `[label](url)`.
    func markdownData() -> Data {
        let source = textMode == .richText ? Self.markdownSource(from: attributedString) : attributedString.string
        return Data(source.utf8)
    }

    func saveToFile() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let markdownType = UTType(filenameExtension: "md") ?? .plainText
        let panel = NSSavePanel()
        panel.allowedContentTypes = [markdownType]
        panel.nameFieldStringValue = "Pinboard-\(formatter.string(from: Date())).md"
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                try self.markdownData().write(to: url, options: .atomic)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    // MARK: - Helpers

    private func applyPadding() {
        let padding = CGFloat(Preferences.shared.textPadding)
        textView.textContainerInset = NSSize(width: padding, height: padding)
    }

    @objc private func preferencesChanged() {
        applyPadding()
        applyMarkdownThemeIfNeeded()
    }

    /// Repaints an open Markdown pin when Settings switches the theme. Images
    /// the document references are resolved again, since the render recreates
    /// their placeholders.
    private func applyMarkdownThemeIfNeeded() {
        guard textMode == .markdown, appliedTheme != markdownTheme else { return }
        if isEditing {
            // Keep the live source and selection; only its colours change.
            let selection = textView.selectedRange()
            textView.textStorage?.setAttributedString(
                NSAttributedString(string: textView.string, attributes: sourceAttributes)
            )
            textView.setSelectedRange(selection)
            textView.typingAttributes = sourceAttributes
            applyEditorColors(for: .markdown)
            appliedTheme = markdownTheme
            textView.needsDisplay = true
        } else {
            apply(canonical: NSAttributedString(string: sourceText), mode: .markdown)
            resolveDeferredImages()
        }
    }

    static func measure(_ text: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        guard text.length > 0 else { return CGSize(width: 160, height: 24) }
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        return CGSize(width: min(ceil(used.width), maxWidth), height: ceil(used.height))
    }
}

/// Text view that doubles as the window's drag surface while not editing.
final class PinTextView: NSTextView {
    weak var pinView: TextPinView?

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        configure()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configure() {
        isRichText = true
        allowsUndo = true
        importsGraphics = true
        usesFontPanel = true
        usesRuler = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isContinuousSpellCheckingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        drawsBackground = false
        backgroundColor = .clear
        isVerticallyResizable = true
        isHorizontallyResizable = false
        minSize = NSSize(width: 0, height: 0)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        autoresizingMask = [.width]
        textContainer?.widthTracksTextView = true
        textContainer?.lineFragmentPadding = 0
    }

    func setReadOnlyMode() {
        isEditable = false
        isSelectable = false
    }

    func setEditableMode() {
        isEditable = true
        isSelectable = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var acceptsFirstResponder: Bool { isEditable }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return super.mouseDown(with: event) }
        if event.clickCount == 2, !isEditable {
            pinView?.pinController?.copyAndClose()
            return
        }
        if event.modifierFlags.contains(.command) || !isEditable {
            WindowInteraction.move(window: window, dragCursor: .closedHand, endCursor: .openHand)
            return
        }
        super.mouseDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        pinView?.endEditing()
        pinView?.pinController?.refreshChrome()
    }

    override func paste(_ sender: Any?) {
        super.paste(sender)
        guard isRichText, let storage = textStorage, storage.length > 0 else { return }
        let fullRange = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
            if let font = value as? NSFont {
                let concrete = TextDefaults.concreteFont(for: font)
                if concrete !== font {
                    storage.addAttribute(.font, value: concrete, range: range)
                }
            }
        }
        storage.endEditing()
        if let font = typingAttributes[.font] as? NSFont {
            typingAttributes[.font] = TextDefaults.concreteFont(for: font)
        }
        pinView?.formatToolbar?.syncFromSelection()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let controller = pinView?.pinController else { return super.menu(for: event) }
        guard isEditable else { return controller.makeContextMenu() }
        let menu = super.menu(for: event) ?? NSMenu()
        menu.addItem(.separator())
        if let pinView {
            pinView.contextMenuItems().forEach { menu.addItem($0) }
            if let saveItem = pinView.saveContextMenuItem() {
                menu.addItem(saveItem)
            }
            menu.addItem(.separator())
        }
        controller.appendPinItems(to: menu, includingContentItems: false)
        return menu
    }
}
