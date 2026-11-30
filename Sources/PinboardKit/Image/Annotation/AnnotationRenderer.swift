import AppKit

/// Draws annotations in image pixel coordinates. The canvas applies a scale
/// transform before calling in; the exporter draws 1:1.
enum AnnotationRenderer {
    static func relativeLuminance(of color: NSColor) -> CGFloat {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
    }

    static func textPadding(for annotation: Annotation) -> CGSize {
        switch annotation.effectiveTextStyle {
        case .standard:
            return .zero
        case .box, .outline:
            let fontSize = annotation.style.fontSize
            return CGSize(width: max(round(fontSize * 0.45), 6), height: max(round(fontSize * 0.22), 3))
        }
    }

    static func contrastingTextColor(for background: NSColor) -> NSColor {
        relativeLuminance(of: background) > 0.65
            ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            : .white
    }

    static func attributedText(for annotation: Annotation) -> NSAttributedString {
        let foreground: NSColor = annotation.effectiveTextStyle == .box
            ? contrastingTextColor(for: annotation.style.color)
            : annotation.style.color
        return NSAttributedString(string: annotation.text ?? "", attributes: [
            .font: annotation.style.font(pointSize: annotation.style.fontSize),
            .foregroundColor: foreground
        ])
    }

    static func textSize(for annotation: Annotation) -> CGSize {
        let text = attributedText(for: annotation)
        let padding = textPadding(for: annotation)
        guard text.length > 0 else {
            return CGSize(
                width: annotation.style.fontSize + padding.width * 2,
                height: annotation.style.fontSize * 1.3 + padding.height * 2
            )
        }
        var size = text.size()
        size.width = ceil(size.width) + 4 + padding.width * 2
        size.height = ceil(size.height) + 2 + padding.height * 2
        return size
    }

    static func draw(
        _ annotations: [Annotation],
        imageSize: CGSize,
        effects: ImageEffects?,
        in context: NSGraphicsContext
    ) {
        let spotlights = annotations.filter {
            $0.tool == .spotlight && $0.rect.width > 1 && $0.rect.height > 1
        }
        if !spotlights.isEmpty {
            drawSpotlights(spotlights, imageSize: imageSize, in: context)
        }
        for annotation in annotations where annotation.tool != .spotlight {
            context.saveGraphicsState()
            draw(annotation, imageSize: imageSize, effects: effects, in: context)
            context.restoreGraphicsState()
        }
    }

    static func drawSpotlights(
        _ spotlights: [Annotation],
        imageSize: CGSize,
        in context: NSGraphicsContext
    ) {
        guard !spotlights.isEmpty else { return }
        let lineWidth = spotlights.last?.style.lineWidth ?? 3
        let alpha = min(max(0.35 + (lineWidth - 1) / 15 * 0.50, 0.20), 0.88)
        let fullRect = CGRect(origin: .zero, size: imageSize)

        context.saveGraphicsState()
        for spotlight in spotlights {
            let maskPath = CGMutablePath()
            maskPath.addRect(fullRect)
            addSpotlightHole(for: spotlight, to: maskPath)
            context.cgContext.addPath(maskPath)
            context.cgContext.clip(using: .evenOdd)
        }
        NSColor.black.withAlphaComponent(alpha).setFill()
        NSBezierPath(rect: fullRect).fill()
        context.restoreGraphicsState()

        context.saveGraphicsState()
        NSColor.white.withAlphaComponent(0.3).setStroke()
        for spotlight in spotlights {
            let border = spotlightBorderPath(for: spotlight)
            border.lineWidth = 1.5
            border.stroke()
        }
        context.restoreGraphicsState()
    }

    private static func addSpotlightHole(for spotlight: Annotation, to path: CGMutablePath) {
        let hole = spotlight.rect
        if spotlight.effectiveSpotlightShape == .ellipse {
            path.addEllipse(in: hole)
        } else {
            let corner = min(6, hole.width / 4, hole.height / 4)
            path.addRoundedRect(in: hole, cornerWidth: corner, cornerHeight: corner)
        }
    }

    private static func spotlightBorderPath(for spotlight: Annotation) -> NSBezierPath {
        let hole = spotlight.rect
        if spotlight.effectiveSpotlightShape == .ellipse {
            return NSBezierPath(ovalIn: hole)
        }
        let corner = min(6, hole.width / 4, hole.height / 4)
        return NSBezierPath(roundedRect: hole, xRadius: corner, yRadius: corner)
    }

    static func draw(
        _ annotation: Annotation,
        imageSize: CGSize,
        effects: ImageEffects?,
        in context: NSGraphicsContext
    ) {
        let style = annotation.style
        let color = style.color
        let width = max(style.lineWidth, 0.5)
        let rect = annotation.rect

        switch annotation.tool {
        case .rectangle:
            color.setStroke()
            let path = NSBezierPath(rect: rect.insetBy(dx: width / 2, dy: width / 2))
            path.lineWidth = width
            path.lineJoinStyle = .round
            path.stroke()

        case .ellipse:
            color.setStroke()
            let path = NSBezierPath(ovalIn: rect.insetBy(dx: width / 2, dy: width / 2))
            path.lineWidth = width
            path.stroke()

        case .line:
            guard annotation.points.count >= 2 else { return }
            color.setStroke()
            let path = NSBezierPath()
            path.move(to: annotation.points[0])
            path.line(to: annotation.points[1])
            path.lineWidth = width
            path.lineCapStyle = .round
            path.stroke()

        case .arrow:
            guard annotation.points.count >= 2 else { return }
            color.setFill()
            AnnotationArrowPath.path(points: annotation.points, width: width).fill()

        case .freehand:
            guard annotation.points.count >= 2 else { return }
            color.setStroke()
            let path = smoothPath(through: annotation.points)
            path.lineWidth = width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()

        case .highlight:
            drawHighlight(annotation, color: color, width: width, rect: rect, in: context)

        case .text:
            drawText(annotation, color: color)

        case .counter:
            drawCounter(annotation, color: color, in: context)

        case .blur, .mosaic:
            drawRedaction(annotation, color: color, rect: rect, imageSize: imageSize, effects: effects, in: context)

        case .spotlight:
            drawSpotlights([annotation], imageSize: imageSize, in: context)

        case .select, .crop:
            break
        }
    }

    private static func drawHighlight(
        _ annotation: Annotation,
        color: NSColor,
        width: CGFloat,
        rect: CGRect,
        in context: NSGraphicsContext
    ) {
        context.compositingOperation = .multiply
        if annotation.effectiveHighlightMode == .freehand {
            guard annotation.points.count >= 2 else { return }
            color.withAlphaComponent(0.35).setStroke()
            let path = smoothPath(through: annotation.points)
            path.lineWidth = max(width * 4, 14)
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
        } else {
            color.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
        }
    }

    private static func drawText(_ annotation: Annotation, color: NSColor) {
        let text = attributedText(for: annotation)
        let size = textSize(for: annotation)
        let padding = textPadding(for: annotation)
        let origin = annotation.points.first ?? .zero
        let boxRect = CGRect(x: origin.x, y: origin.y - size.height, width: size.width, height: size.height)
        let corner = max(annotation.style.fontSize * 0.28, 5)

        switch annotation.effectiveTextStyle {
        case .standard:
            break
        case .box:
            color.withAlphaComponent(1).setFill()
            NSBezierPath(roundedRect: boxRect, xRadius: corner, yRadius: corner).fill()
        case .outline:
            let backing = relativeLuminance(of: color) > 0.75
                ? NSColor(srgbRed: 0.12, green: 0.13, blue: 0.15, alpha: 0.92)
                : NSColor.white.withAlphaComponent(0.92)
            let strokeWidth = max(annotation.style.fontSize * 0.08, 1.5)
            let path = NSBezierPath(
                roundedRect: boxRect.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2),
                xRadius: corner,
                yRadius: corner
            )
            backing.setFill()
            path.fill()
            color.withAlphaComponent(1).setStroke()
            path.lineWidth = strokeWidth
            path.stroke()
        }
        text.draw(in: boxRect.insetBy(dx: padding.width, dy: padding.height))
    }

    private static func drawCounter(_ annotation: Annotation, color: NSColor, in context: NSGraphicsContext) {
        let badge = annotation.boundingBox(textSizer: textSize)
        let borderWidth = max(badge.width * 0.08, 2)
        let oval = NSBezierPath(ovalIn: badge.insetBy(dx: borderWidth / 2, dy: borderWidth / 2))
        context.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 3
        shadow.set()
        color.withAlphaComponent(1).setFill()
        oval.fill()
        context.restoreGraphicsState()
        NSColor.white.setStroke()
        oval.lineWidth = borderWidth
        oval.stroke()
        let label = NSAttributedString(string: annotation.text ?? "1", attributes: [
            .font: NSFont.systemFont(ofSize: annotation.style.fontSize, weight: .bold),
            .foregroundColor: NSColor.white
        ])
        let size = label.size()
        label.draw(at: CGPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2))
    }

    private static func drawRedaction(
        _ annotation: Annotation,
        color: NSColor,
        rect: CGRect,
        imageSize: CGSize,
        effects: ImageEffects?,
        in context: NSGraphicsContext
    ) {
        let baseBlock = max(12, Int(min(imageSize.width, imageSize.height) / 32))
        if annotation.effectiveRedactionShape == .freehand {
            guard annotation.points.count >= 2 else { return }
            let brushWidth = AnnotationGeometry.redactionBrushWidth(for: annotation.style.lineWidth)
            let path = smoothCGPath(through: annotation.points)
            let scale = max(10, min(48, baseBlock))
            let filtered: CGImage?
            switch annotation.effectiveRedactionStyle {
            case .solid:
                filtered = nil
            case .mosaic:
                filtered = effects?.mosaic(blockSize: scale)
            case .blur:
                filtered = effects?.secureBlur(radius: scale)
            }
            guard let filtered else {
                color.withAlphaComponent(1).setStroke()
                let strokePath = smoothPath(through: annotation.points)
                strokePath.lineWidth = brushWidth
                strokePath.lineCapStyle = .round
                strokePath.lineJoinStyle = .round
                strokePath.stroke()
                return
            }
            let cg = context.cgContext
            let stroked = path.copy(
                strokingWithWidth: brushWidth,
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 4
            )
            cg.addPath(stroked)
            cg.clip()
            cg.draw(filtered, in: CGRect(origin: .zero, size: imageSize))
            return
        }

        let scale = max(10, min(64, Int((CGFloat(baseBlock) * max(annotation.style.lineWidth, 1) / 3).rounded())))
        let filtered: CGImage?
        switch annotation.effectiveRedactionStyle {
        case .solid:
            filtered = nil
        case .mosaic:
            filtered = effects?.mosaic(blockSize: scale)
        case .blur:
            filtered = effects?.secureBlur(radius: scale)
        }
        guard let filtered else {
            color.withAlphaComponent(1).setFill()
            NSBezierPath(rect: rect).fill()
            return
        }
        let clip = NSBezierPath(rect: rect)
        clip.addClip()
        context.cgContext.draw(filtered, in: CGRect(origin: .zero, size: imageSize))
    }

    static func smoothCGPath(through points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            points.dropFirst().forEach { path.addLine(to: $0) }
            return path
        }
        for index in 1..<(points.count - 1) {
            let current = points[index]
            let next = points[index + 1]
            let mid = CGPoint(x: (current.x + next.x) / 2, y: (current.y + next.y) / 2)
            path.addQuadCurve(to: mid, control: current)
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    static func arrowPath(from start: CGPoint, to end: CGPoint, width: CGFloat) -> NSBezierPath {
        AnnotationArrowPath.path(points: [start, end], width: width)
    }

    static func arrowPath(points: [CGPoint], width: CGFloat) -> NSBezierPath {
        AnnotationArrowPath.path(points: points, width: width)
    }

    static func smoothPath(through points: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            points.dropFirst().forEach { path.line(to: $0) }
            return path
        }
        for index in 1..<(points.count - 1) {
            let current = points[index]
            let next = points[index + 1]
            let mid = CGPoint(x: (current.x + next.x) / 2, y: (current.y + next.y) / 2)
            path.curve(to: mid, controlPoint1: current, controlPoint2: current)
        }
        path.line(to: points[points.count - 1])
        return path
    }
}
