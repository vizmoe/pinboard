import AppKit

/// Pure state machine governing a text pin's canonical representation, mode
/// provenance (`followingDefault` vs `explicit`), and reversible one-step mode
/// switch backup.
struct TextDocumentState {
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

    private(set) var modeBinding: ModeBinding
    /// Raw source for `.plainText` and `.markdown`. Rich pins keep their
    /// canonical representation in the text storage instead.
    private(set) var sourceText: String
    /// Representation held before the last mode switch until the next edit.
    private(set) var modeBackup: (mode: TextContentMode, attributed: NSAttributedString)?

    var textMode: TextContentMode { modeBinding.mode }
    var hasExplicitTextMode: Bool { modeBinding.isExplicit }

    init(attributedString: NSAttributedString, mode: TextContentMode, hasExplicitMode: Bool) {
        modeBinding = hasExplicitMode ? .explicit(mode) : .followingDefault(mode)
        sourceText = mode == .markdown
            ? MarkdownLinkSerializer.markdownSource(from: attributedString)
            : attributedString.string
    }

    mutating func syncSource(from attributed: NSAttributedString, for mode: TextContentMode) {
        switch mode {
        case .richText:
            break
        case .plainText:
            sourceText = attributed.string
        case .markdown:
            sourceText = MarkdownLinkSerializer.markdownSource(from: attributed)
        }
    }

    mutating func setSourceText(_ text: String) {
        sourceText = text
    }

    mutating func noteUserEdit(liveText: String?) {
        modeBackup = nil
        if textMode != .richText, let liveText {
            sourceText = liveText
        }
    }

    func canonicalAttributedString(
        liveRichText: NSAttributedString?,
        liveEditorText: String?,
        isEditing: Bool
    ) -> NSAttributedString {
        switch textMode {
        case .richText:
            return liveRichText ?? NSAttributedString()
        case .plainText, .markdown:
            let source = isEditing ? (liveEditorText ?? sourceText) : sourceText
            return NSAttributedString(string: source, attributes: TextDefaults.attributes)
        }
    }

    func renderedAttributedString(
        theme: MarkdownTheme,
        liveRichText: NSAttributedString?,
        liveEditorText: String?,
        isEditing: Bool
    ) -> NSAttributedString {
        textMode == .markdown
            ? MarkdownRenderer.render(sourceText, style: .init(theme: theme))
            : canonicalAttributedString(liveRichText: liveRichText, liveEditorText: liveEditorText, isEditing: isEditing)
    }

    func markdownData(
        liveRichText: NSAttributedString?,
        liveEditorText: String?,
        isEditing: Bool
    ) -> Data {
        let canonical = canonicalAttributedString(
            liveRichText: liveRichText,
            liveEditorText: liveEditorText,
            isEditing: isEditing
        )
        let source = textMode == .richText
            ? MarkdownLinkSerializer.markdownSource(from: canonical)
            : canonical.string
        return Data(source.utf8)
    }

    /// Transitions to `mode`, returning the canonical attributed string to
    /// install or `nil` when the mode did not change.
    mutating func switchMode(
        to mode: TextContentMode,
        explicit: Bool,
        currentCanonical: NSAttributedString
    ) -> NSAttributedString? {
        let isExplicit = explicit || hasExplicitTextMode
        guard mode != textMode else {
            modeBinding = isExplicit ? .explicit(mode) : .followingDefault(mode)
            return nil
        }

        let previousMode = textMode
        let next: NSAttributedString
        if let backup = modeBackup, backup.mode == mode {
            next = backup.attributed
            modeBackup = nil
        } else {
            let sourceForConversion: (mode: TextContentMode, attributed: NSAttributedString)
            if let backup = modeBackup, backup.mode == .richText {
                sourceForConversion = backup
            } else {
                sourceForConversion = (previousMode, currentCanonical)
                if modeBackup == nil || previousMode == .richText {
                    modeBackup = (previousMode, currentCanonical)
                }
            }
            next = Self.convert(sourceForConversion.attributed, from: sourceForConversion.mode, to: mode)
        }
        modeBinding = isExplicit ? .explicit(mode) : .followingDefault(mode)
        syncSource(from: next, for: mode)
        return next
    }

    static func convert(
        _ content: NSAttributedString,
        from oldMode: TextContentMode,
        to newMode: TextContentMode
    ) -> NSAttributedString {
        switch newMode {
        case .richText:
            return oldMode == .markdown
                ? MarkdownRenderer.render(content.string)
                : NSAttributedString(string: content.string, attributes: TextDefaults.attributes)
        case .plainText:
            return NSAttributedString(string: content.string, attributes: TextDefaults.attributes)
        case .markdown:
            return NSAttributedString(
                string: MarkdownLinkSerializer.markdownSource(from: content),
                attributes: TextDefaults.attributes
            )
        }
    }
}
