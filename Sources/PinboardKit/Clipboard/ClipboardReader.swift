import AppKit
import UniformTypeIdentifiers

/// Reads the system pasteboard and resolves it to a single `PinContent`.
///
/// Resolution order is fixed so the result stays predictable when a pasteboard
/// carries several unrelated representations:
///   RTFD -> RTF -> image data -> image file URL -> HTML -> plain text
/// Rich text wins over image data because apps such as Word or Pages attach a
/// TIFF/PDF preview of the copied selection alongside the real RTF payload.
enum ClipboardReader {
    static func read(from pasteboard: NSPasteboard = .general) -> PinContent? {
        if let text = nonEmpty(readRTF(from: pasteboard)) { return .text(text) }
        if let image = readImage(from: pasteboard) { return .image(image) }
        if let text = nonEmpty(readHTML(from: pasteboard)) { return .text(text) }
        if let text = nonEmpty(readPlainText(from: pasteboard)) { return .text(text) }
        return nil
    }

    /// Reads HTML rich-text content (with deferred `<img>` sources tagged) only
    /// when HTML is the pasteboard's selected representation (no RTFD/RTF/image).
    static func readHTMLPaste(from pasteboard: NSPasteboard = .general) -> NSAttributedString? {
        if nonEmpty(readRTF(from: pasteboard)) != nil { return nil }
        if readImage(from: pasteboard) != nil { return nil }
        return nonEmpty(readHTML(from: pasteboard))
    }

    private static func nonEmpty(_ text: NSAttributedString?) -> NSAttributedString? {
        guard let text, text.length > 0 else { return nil }
        return text
    }

    private static func readRTF(from pasteboard: NSPasteboard) -> NSAttributedString? {
        if let data = pasteboard.data(forType: .rtfd),
           let text = NSAttributedString(rtfd: data, documentAttributes: nil) {
            return RichTextNormalizer.normalize(text, isFromHTML: false)
        }
        if let data = pasteboard.data(forType: .rtf),
           let text = NSAttributedString(rtf: data, documentAttributes: nil) {
            return RichTextNormalizer.normalize(text, isFromHTML: false)
        }
        return nil
    }

    private static func readHTML(from pasteboard: NSPasteboard) -> NSAttributedString? {
        guard let rawData = pasteboard.data(forType: .html) else { return nil }
        let preparedData = HTMLImportCleaner.preprocessHTML(rawData)
        guard let rich = try? NSAttributedString(
                  data: preparedData,
                  options: [.documentType: NSAttributedString.DocumentType.html,
                            .characterEncoding: String.Encoding.utf8.rawValue],
                  documentAttributes: nil
              ) else { return nil }
        let plain = pasteboard.string(forType: .string)
        let text: NSAttributedString
        if let plain, let restored = HTMLImportCleaner.restoreWhitespace(of: plain, into: rich) {
            text = restored
        } else {
            text = HTMLImportCleaner.cleanBlockLineSeparators(in: rich, plainCounterpart: plain)
        }
        let tagged = taggingHTMLImages(in: text, html: rawData)
        return RichTextNormalizer.normalize(tagged, isFromHTML: true)
    }

    /// Tags the attachment of every `<img>` with its source in document order
    /// and removes placeholders for images hidden via inline styles.
    private static func taggingHTMLImages(in text: NSAttributedString, html: Data) -> NSAttributedString {
        let sources = HTMLImages.sources(in: html)
        guard !sources.isEmpty else { return text }

        let result = NSMutableAttributedString(attributedString: text)
        var attachmentRanges: [NSRange] = []
        result.enumerateAttribute(
            .attachment,
            in: result.fullRange,
            options: .longestEffectiveRangeNotRequired
        ) { value, range, _ in
            guard value is NSTextAttachment else { return }
            for offset in 0..<range.length {
                attachmentRanges.append(NSRange(location: range.location + offset, length: 1))
            }
        }
        guard attachmentRanges.count == sources.count else { return text }

        for (index, range) in attachmentRanges.enumerated().reversed() {
            guard let source = sources[index], !source.isEmpty else {
                result.deleteCharacters(in: range)
                continue
            }
            result.addAttribute(DeferredImages.sourceAttribute, value: source, range: range)
        }
        return result
    }

    private static func readPlainText(from pasteboard: NSPasteboard) -> NSAttributedString? {
        guard let plain = pasteboard.string(forType: .string), !plain.isEmpty else { return nil }
        return NSAttributedString(string: plain, attributes: TextDefaults.attributes)
    }

    private static func readImage(from pasteboard: NSPasteboard) -> NSImage? {
        for type in imageDataTypes {
            guard let data = pasteboard.data(forType: type),
                  let image = NSImage(data: data),
                  image.isValid, image.size.width > 0, image.size.height > 0 else { continue }
            return image
        }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
           let url = urls.first, let image = NSImage(contentsOf: url), image.isValid {
            return image
        }
        return nil
    }

    private static var imageDataTypes: [NSPasteboard.PasteboardType] {
        [.png, NSPasteboard.PasteboardType(UTType.jpeg.identifier), .tiff, .pdf]
    }
}
