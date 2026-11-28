import AppKit

/// Trailing container for hover-revealed row actions.
final class HoverActionPillView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard alphaValue >= 0.05, !isHidden else { return nil }
        return super.hitTest(point)
    }
}

/// Rounded thumbnail that aspect-fills its frame (top-anchored, so screenshots
/// and documents show their header) instead of letterboxing a tiny image.
final class PanelThumbnailView: NSImageView {
    var cornerRadius: CGFloat = 6 { didSet { needsDisplay = true } }
    var drawsBorder = true { didSet { needsDisplay = true } }

    override var image: NSImage? { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        imageScaling = .scaleProportionallyUpOrDown
        imageFrameStyle = .none
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    static func fittedWidth(for image: NSImage?, height: CGFloat, maxWidth: CGFloat) -> CGFloat {
        guard let image, image.size.width > 0, image.size.height > 0 else { return height }
        let natural = height * image.size.width / image.size.height
        return min(max(natural, height), maxWidth).rounded()
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = isDarkAppearance
        let path = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        PanelRowStyle.tileFill(dark: dark).setFill()
        bounds.fill()
        if let image, image.size.width > 0, image.size.height > 0 {
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let x = bounds.midX - size.width / 2
            let y = isFlipped ? bounds.minY : bounds.maxY - size.height
            image.draw(in: NSRect(x: x, y: y, width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }
        NSGraphicsContext.restoreGraphicsState()
        if drawsBorder {
            let stroke = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25),
                                      xRadius: cornerRadius, yRadius: cornerRadius)
            stroke.lineWidth = 0.5
            PanelRowStyle.hairline(dark: dark).setStroke()
            stroke.stroke()
        }
    }
}
