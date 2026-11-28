import AppKit

/// Panoramic media frame rendering a fast downsampled ambient color wash
/// behind an aspect-accurate image preview in History detail view.
final class AmbientImageWellView: NSView {
    private var ambientImage: CGImage?
    var cornerRadius: CGFloat = 8 {
        didSet { layer?.cornerRadius = cornerRadius }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var isFlipped: Bool { true }

    func setAmbientSource(_ image: NSImage?) {
        ambientImage = Self.makeTinyAmbientSample(from: image)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = isDarkAppearance
        let baseFill = dark
            ? NSColor.black.withAlphaComponent(0.24)
            : NSColor.black.withAlphaComponent(0.035)
        baseFill.setFill()
        bounds.fill()

        if let ambientImage, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            ctx.interpolationQuality = .high
            ctx.setAlpha(dark ? 0.34 : 0.22)

            let imgW = CGFloat(ambientImage.width)
            let imgH = CGFloat(ambientImage.height)
            if imgW > 0, imgH > 0, bounds.width > 0, bounds.height > 0 {
                let scale = max(bounds.width / imgW, bounds.height / imgH) * 1.12
                let drawW = imgW * scale
                let drawH = imgH * scale
                let drawRect = CGRect(
                    x: (bounds.width - drawW) / 2,
                    y: (bounds.height - drawH) / 2,
                    width: drawW,
                    height: drawH
                )
                ctx.translateBy(x: 0, y: bounds.height)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(ambientImage, in: drawRect)
            }
            ctx.restoreGState()

            let scrim = dark
                ? NSColor.black.withAlphaComponent(0.22)
                : NSColor.white.withAlphaComponent(0.24)
            scrim.setFill()
            bounds.fill(using: .sourceOver)
        }

        let border = dark
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.black.withAlphaComponent(0.065)
        border.setStroke()
        let strokePath = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25),
            xRadius: cornerRadius,
            yRadius: cornerRadius
        )
        strokePath.lineWidth = 0.5
        strokePath.stroke()
    }

    private static func makeTinyAmbientSample(from image: NSImage?) -> CGImage? {
        guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
        let sampleW = 20
        let sampleH = 14
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: sampleW,
            pixelsHigh: sampleH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .medium
        image.draw(
            in: NSRect(x: 0, y: 0, width: sampleW, height: sampleH),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}
