import AppKit

/// Application composition root bridging `Windows/` to concrete content views
/// (`TextPinView`, `ImagePinView`), annotation decoding, and clipboard reading.
extension PinContentFactory {
    static let live = PinContentFactory(
        makeView: { content, annotationData, textMode, preferences in
            switch content {
            case .text(let attributed):
                return TextPinView(
                    attributedString: attributed,
                    mode: textMode ?? preferences.textMode,
                    hasExplicitMode: textMode != nil,
                    readHTMLPaste: { ClipboardReader.readHTMLPaste(from: $0) }
                )
            case .image(let image):
                let payload = try annotationData.map(AnnotationStore.decode)
                return ImagePinView(image: image, annotations: payload)
            }
        },
        readClipboard: { ClipboardReader.read() }
    )
}

extension PinWindowManager {
    static let shared = PinWindowManager(contentFactory: .live)

    /// Convenience overload for callers holding an already-decoded annotation payload.
    @discardableResult
    func createPin(
        content: PinContent,
        annotations: AnnotationStore.Payload?,
        textMode: TextContentMode? = nil,
        at pointer: CGPoint = NSEvent.mouseLocation
    ) -> PinWindowController {
        let data = annotations.flatMap { try? JSONEncoder().encode($0) }
        return createPin(content: content, annotationData: data, textMode: textMode, at: pointer)
    }
}
