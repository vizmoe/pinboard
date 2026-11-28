import AppKit

/// Serializable description of a pin. Not restored on launch yet, but every
/// field needed for that lives here so persistence can be switched on later.
struct PinSnapshot: Codable {
    struct Rect: Codable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double

        init(_ rect: NSRect) {
            x = rect.origin.x
            y = rect.origin.y
            width = rect.width
            height = rect.height
        }

        var nsRect: NSRect { NSRect(x: x, y: y, width: width, height: height) }
    }

    var id: UUID
    var kind: PinKind
    var rtfData: Data?
    var plainText: String?
    var imageData: Data?
    var annotationData: Data?
    var frame: Rect
    var isHidden: Bool
    var opacity: Double
    /// How `rtfData`/`plainText` are interpreted for text pins.
    var textMode: TextContentMode = .richText

    private enum CodingKeys: String, CodingKey {
        case id, kind, rtfData, plainText, imageData, annotationData, frame, isHidden, opacity, textMode
    }

    init(id: UUID, content: PinContent, frame: NSRect, isHidden: Bool, annotationData: Data? = nil,
         opacity: Double = 1.0, textMode: TextContentMode = .richText) {
        self.id = id
        self.kind = content.kind
        self.frame = Rect(frame)
        self.isHidden = isHidden
        self.annotationData = annotationData
        self.opacity = opacity
        self.textMode = textMode
        switch content {
        case .text(let attributed):
            rtfData = PinPayloadCodec.encodeText(attributed)?.data
            plainText = attributed.string
        case .image(let image):
            imageData = PinPayloadCodec.encodeImage(image)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decode(PinKind.self, forKey: .kind)
        rtfData = try container.decodeIfPresent(Data.self, forKey: .rtfData)
        plainText = try container.decodeIfPresent(String.self, forKey: .plainText)
        imageData = try container.decodeIfPresent(Data.self, forKey: .imageData)
        annotationData = try container.decodeIfPresent(Data.self, forKey: .annotationData)
        frame = try container.decode(Rect.self, forKey: .frame)
        isHidden = try container.decode(Bool.self, forKey: .isHidden)
        opacity = try container.decode(Double.self, forKey: .opacity)
        textMode = try container.decodeIfPresent(TextContentMode.self, forKey: .textMode) ?? .richText
    }

    func makeContent() -> PinContent? {
        switch kind {
        case .text:
            guard let text = PinPayloadCodec.decodeText(rtfd: rtfData, rtf: rtfData, plainText: plainText) else {
                return nil
            }
            return .text(text)
        case .image:
            guard let imageData, let image = PinPayloadCodec.decodeImage(imageData) else { return nil }
            return .image(image)
        }
    }
}
