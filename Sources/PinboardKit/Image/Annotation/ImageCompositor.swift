import AppKit

/// Pure headless compositing of a base image, optional crop rectangle, and
/// annotations into a flattened `NSImage` or bounded preview image.
///
/// Requires zero `NSView` or `NSWindow` instances, so history panels and export
/// flows can render annotated images without instantiating `ImagePinView`.
/// Compositing is strictly fail-closed: failures throw instead of returning
/// unredacted or uncropped base pixels.
enum ImageCompositor {
    enum CompositingError: LocalizedError, Equatable {
        case missingBaseImage
        case invalidSourceRect
        case invalidPreviewSize
        case bitmapAllocationFailed
        case graphicsContextFailed

        var errorDescription: String? {
            switch self {
            case .missingBaseImage: return "Image pixel data is unavailable."
            case .invalidSourceRect: return "The image crop region is empty."
            case .invalidPreviewSize: return "The preview size is invalid."
            case .bitmapAllocationFailed: return "Could not allocate an image buffer."
            case .graphicsContextFailed: return "Could not create a graphics context for compositing."
            }
        }
    }

    struct RenderBackend {
        var makeBitmap: (Int, Int) -> NSBitmapImageRep?
        var makeContext: (NSBitmapImageRep) -> NSGraphicsContext?
        var makePreview: (CGSize, (NSGraphicsContext, CGRect) -> Void) -> NSImage?

        static let live = RenderBackend(
            makeBitmap: { width, height in
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: width,
                    pixelsHigh: height,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            },
            makeContext: { rep in
                NSGraphicsContext(bitmapImageRep: rep)
            },
            makePreview: { size, draw in
                PinMenuPreview.image(size: size, draw: draw)
            }
        )
    }

    static let maxOutputDimension: CGFloat = 32_768
    static let maxOutputPixelCount: Int64 = 100_000_000
    static var backend: RenderBackend = .live

    private static func validatedPixelDimensions(for source: CGRect) throws -> (width: Int, height: Int) {
        guard source.minX.isFinite, source.minY.isFinite,
              source.width.isFinite, source.height.isFinite,
              source.width >= 1, source.height >= 1,
              source.width <= maxOutputDimension, source.height <= maxOutputDimension else {
            throw CompositingError.invalidSourceRect
        }
        let pixelsWide = Int(source.width.rounded())
        let pixelsHigh = Int(source.height.rounded())
        guard pixelsWide >= 1, pixelsHigh >= 1,
              Int64(pixelsWide) * Int64(pixelsHigh) <= maxOutputPixelCount else {
            throw CompositingError.invalidSourceRect
        }
        return (pixelsWide, pixelsHigh)
    }

    static func renderFullImage(
        baseImage: NSImage,
        baseCGImage: CGImage?,
        annotations: [Annotation],
        cropRect: CGRect?,
        effects: ImageEffects?,
        backend: RenderBackend? = nil
    ) throws -> NSImage {
        let activeBackend = backend ?? Self.backend
        let pixelSize = baseImage.pixelSize
        let source = cropRect ?? CGRect(origin: .zero, size: pixelSize)
        guard let baseCGImage else { throw CompositingError.missingBaseImage }
        let (pixelsWide, pixelsHigh) = try validatedPixelDimensions(for: source)
        guard let rep = activeBackend.makeBitmap(pixelsWide, pixelsHigh) else {
            throw CompositingError.bitmapAllocationFailed
        }
        guard let context = activeBackend.makeContext(rep) else {
            throw CompositingError.graphicsContextFailed
        }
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
        fitting maxSize: CGSize,
        backend: RenderBackend? = nil
    ) throws -> NSImage {
        let activeBackend = backend ?? Self.backend
        let source = cropRect ?? CGRect(origin: .zero, size: pixelSize)
        guard let baseCGImage else { throw CompositingError.missingBaseImage }
        guard source.minX.isFinite, source.minY.isFinite,
              source.width.isFinite, source.height.isFinite,
              source.width > 0, source.height > 0,
              source.width <= maxOutputDimension, source.height <= maxOutputDimension else {
            throw CompositingError.invalidSourceRect
        }
        guard maxSize.width.isFinite, maxSize.height.isFinite,
              maxSize.width > 0, maxSize.height > 0 else {
            throw CompositingError.invalidPreviewSize
        }
        let scale = min(maxSize.width / source.width, maxSize.height / source.height, 1)
        let size = CGSize(width: max(source.width * scale, 1), height: max(source.height * scale, 1))
        guard let preview = activeBackend.makePreview(size, { context, rect in
            NSColor.textBackgroundColor.setFill()
            rect.fill()
            context.cgContext.scaleBy(x: scale, y: scale)
            context.cgContext.translateBy(x: -source.minX, y: -source.minY)
            context.cgContext.draw(baseCGImage, in: CGRect(origin: .zero, size: pixelSize))
            AnnotationRenderer.draw(annotations, imageSize: pixelSize, effects: effects, in: context)
        }) else {
            throw CompositingError.bitmapAllocationFailed
        }
        return preview
    }

    /// Headless convenience entry point for callers holding a base image and an
    /// optional decoded `AnnotationStore.Payload`.
    static func renderImage(
        _ baseImage: NSImage,
        payload: AnnotationStore.Payload?,
        fitting maxSize: CGSize? = nil,
        backend: RenderBackend? = nil
    ) throws -> NSImage {
        let annotations = payload?.annotations ?? []
        let cropRect = payload?.cropRect
        let baseCGImage = baseImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let needsEffects = annotations.contains { $0.tool.isRedaction }
        let effects = needsEffects ? baseCGImage.map(ImageEffects.init(base:)) : nil

        if let maxSize {
            return try renderPreview(
                baseCGImage: baseCGImage,
                pixelSize: baseImage.pixelSize,
                annotations: annotations,
                cropRect: cropRect,
                effects: effects,
                fitting: maxSize,
                backend: backend
            )
        }
        if annotations.isEmpty, cropRect == nil {
            guard baseCGImage != nil else { throw CompositingError.missingBaseImage }
            return baseImage
        }
        return try renderFullImage(
            baseImage: baseImage,
            baseCGImage: baseCGImage,
            annotations: annotations,
            cropRect: cropRect,
            effects: effects,
            backend: backend
        )
    }
}
