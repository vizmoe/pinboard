import AppKit

/// Pure headless compositing of a base image, optional crop rectangle, and
/// annotations into a flattened `NSImage` or bounded preview image.
///
/// Requires zero `NSView` or `NSWindow` instances, so history panels and export
/// flows can render annotated images without instantiating `ImagePinView`.
enum ImageCompositor {
    static func renderFullImage(
        baseImage: NSImage,
        baseCGImage: CGImage?,
        annotations: [Annotation],
        cropRect: CGRect?,
        effects: ImageEffects?
    ) -> NSImage {
        let pixelSize = baseImage.pixelSize
        let source = cropRect ?? CGRect(origin: .zero, size: pixelSize)
        guard let baseCGImage, source.width >= 1, source.height >= 1 else { return baseImage }
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(source.width.rounded()),
            pixelsHigh: Int(source.height.rounded()),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return baseImage }
        rep.size = source.size

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.translateBy(x: -source.minX, y: -source.minY)
        context.cgContext.draw(baseCGImage, in: CGRect(origin: .zero, size: pixelSize))
        AnnotationRenderer.draw(annotations, imageSize: pixelSize, effects: effects, in: context)
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: source.size)
        image.addRepresentation(rep)
        return image
    }

    static func renderPreview(
        baseCGImage: CGImage?,
        pixelSize: CGSize,
        annotations: [Annotation],
        cropRect: CGRect?,
        effects: ImageEffects?,
        fitting maxSize: CGSize
    ) -> NSImage? {
        let source = cropRect ?? CGRect(origin: .zero, size: pixelSize)
        guard let baseCGImage,
              source.width > 0, source.height > 0,
              maxSize.width > 0, maxSize.height > 0 else { return nil }
        let scale = min(maxSize.width / source.width, maxSize.height / source.height, 1)
        let size = CGSize(width: max(source.width * scale, 1), height: max(source.height * scale, 1))
        return PinMenuPreview.image(size: size) { context, rect in
            NSColor.textBackgroundColor.setFill()
            rect.fill()
            context.cgContext.scaleBy(x: scale, y: scale)
            context.cgContext.translateBy(x: -source.minX, y: -source.minY)
            context.cgContext.draw(baseCGImage, in: CGRect(origin: .zero, size: pixelSize))
            AnnotationRenderer.draw(annotations, imageSize: pixelSize, effects: effects, in: context)
        }
    }

    /// Headless convenience entry point for callers holding a base image and an
    /// optional decoded `AnnotationStore.Payload`.
    static func renderImage(
        _ baseImage: NSImage,
        payload: AnnotationStore.Payload?,
        fitting maxSize: CGSize? = nil
    ) -> NSImage {
        let annotations = payload?.annotations ?? []
        let cropRect = payload?.cropRect
        let baseCGImage = baseImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let needsEffects = annotations.contains { $0.tool.isRedaction }
        let effects = needsEffects ? baseCGImage.map(ImageEffects.init(base:)) : nil

        if let maxSize,
           let preview = renderPreview(
               baseCGImage: baseCGImage,
               pixelSize: baseImage.pixelSize,
               annotations: annotations,
               cropRect: cropRect,
               effects: effects,
               fitting: maxSize
           ) {
            return preview
        }
        return renderFullImage(
            baseImage: baseImage,
            baseCGImage: baseCGImage,
            annotations: annotations,
            cropRect: cropRect,
            effects: effects
        )
    }
}
