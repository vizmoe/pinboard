import AppKit

/// Unified encoding/decoding for pin payloads shared by `HistoryStore` and `PinSnapshot`.
enum PinPayloadCodec {
    enum EncodedText {
        case rtfd(Data)
        case rtf(Data)

        var data: Data {
            switch self {
            case .rtfd(let data), .rtf(let data): return data
            }
        }
    }

    /// Encodes rich text without downgrading attachments to plain RTF.
    /// Ensures unresolved deferred attachments without a backing image or file
    /// wrapper receive a minimal placeholder wrapper so RTFD preserves their slot.
    static func encodeText(_ attributed: NSAttributedString) -> EncodedText? {
        if attributed.containsAttachments {
            let serializable = preservingBareDeferredAttachments(in: attributed)
            guard let data = serializable.rtfd(
                from: serializable.fullRange,
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]
            ) else { return nil }
            return .rtfd(data)
        }
        guard let data = attributed.rtfRepresentation() else { return nil }
        return .rtf(data)
    }

    private static func preservingBareDeferredAttachments(in attributed: NSAttributedString) -> NSAttributedString {
        var needsCopy = false
        attributed.enumerateAttribute(
            .attachment,
            in: attributed.fullRange,
            options: .longestEffectiveRangeNotRequired
        ) { value, range, stop in
            guard let attachment = value as? NSTextAttachment,
                  attachment.fileWrapper == nil,
                  attachment.image == nil else { return }
            for offset in 0..<range.length {
                if attributed.attribute(DeferredImages.sourceAttribute, at: range.location + offset, effectiveRange: nil) != nil {
                    needsCopy = true
                    stop.pointee = true
                    return
                }
            }
        }
        guard needsCopy else { return attributed }

        let placeholderData = transparentPixelPNG
        let copy = NSMutableAttributedString(attributedString: attributed)
        copy.enumerateAttribute(
            .attachment,
            in: copy.fullRange,
            options: .longestEffectiveRangeNotRequired
        ) { value, range, _ in
            guard let attachment = value as? NSTextAttachment,
                  attachment.fileWrapper == nil,
                  attachment.image == nil else { return }
            for offset in 0..<range.length {
                let location = range.location + offset
                guard copy.attribute(DeferredImages.sourceAttribute, at: location, effectiveRange: nil) != nil else {
                    continue
                }
                let wrapper = FileWrapper(regularFileWithContents: placeholderData)
                wrapper.preferredFilename = "deferred-placeholder.png"
                let placeholder = NSTextAttachment(fileWrapper: wrapper)
                copy.addAttribute(.attachment, value: placeholder, range: NSRange(location: location, length: 1))
            }
        }
        return copy
    }

    private static let transparentPixelPNG: Data = {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1,
            pixelsHigh: 1,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        return rep?.representation(using: .png, properties: [:]) ?? Data()
    }()

    static func decodeText(rtfd: Data? = nil, rtf: Data? = nil, plainText: String? = nil) -> NSAttributedString? {
        if let rtfd, let text = NSAttributedString(rtfd: rtfd, documentAttributes: nil) {
            return text
        }
        if let rtf, let text = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            return text
        }
        if let plainText {
            return NSAttributedString(string: plainText, attributes: TextDefaults.attributes)
        }
        return nil
    }

    static func encodeImage(_ image: NSImage) -> Data? {
        image.pngData()
    }

    static func decodeImage(_ data: Data) -> NSImage? {
        guard let image = NSImage(data: data), image.isValid else { return nil }
        return image
    }
}
