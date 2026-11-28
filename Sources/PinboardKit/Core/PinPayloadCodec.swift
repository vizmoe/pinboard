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
    static func encodeText(_ attributed: NSAttributedString) -> EncodedText? {
        if attributed.containsAttachments {
            guard let data = attributed.rtfd(
                from: attributed.fullRange,
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]
            ) else { return nil }
            return .rtfd(data)
        }
        guard let data = attributed.rtfRepresentation() else { return nil }
        return .rtf(data)
    }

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
