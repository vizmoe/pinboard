import AppKit

/// Single source of truth for annotation geometry: quadratic Bézier curves,
/// bounding boxes, hit-testing, selection handles, Shift constraints, and
/// minimum meaningful dimensions.
enum AnnotationGeometry {
    static func arrowMidpoint(points: [CGPoint]) -> CGPoint {
        guard points.count >= 2 else { return points.first ?? .zero }
        if points.count >= 3 { return points[2] }
        return CGPoint(
            x: (points[0].x + points[1].x) / 2,
            y: (points[0].y + points[1].y) / 2
        )
    }

    static func quadraticBezierControlPoint(
        start: CGPoint,
        passThrough mid: CGPoint,
        end: CGPoint
    ) -> CGPoint {
        CGPoint(
            x: 2 * mid.x - 0.5 * (start.x + end.x),
            y: 2 * mid.y - 0.5 * (start.y + end.y)
        )
    }

    static func quadraticBezierPoint(
        start: CGPoint,
        control: CGPoint,
        end: CGPoint,
        t: CGFloat
    ) -> CGPoint {
        let u = 1 - t
        return CGPoint(
            x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
            y: u * u * start.y + 2 * u * t * control.y + t * t * end.y
        )
    }

    static func quadraticBezierPoint(
        start: CGPoint,
        passThrough mid: CGPoint,
        end: CGPoint,
        t: CGFloat
    ) -> CGPoint {
        let control = quadraticBezierControlPoint(start: start, passThrough: mid, end: end)
        return quadraticBezierPoint(start: start, control: control, end: end, t: t)
    }

    static func quadraticBezierSample(
        start: CGPoint,
        control: CGPoint,
        end: CGPoint,
        t: CGFloat
    ) -> (point: CGPoint, tangent: CGPoint, normal: CGPoint) {
        let u = 1 - t
        let point = quadraticBezierPoint(start: start, control: control, end: end, t: t)
        var dx = 2 * u * (control.x - start.x) + 2 * t * (end.x - control.x)
        var dy = 2 * u * (control.y - start.y) + 2 * t * (end.y - control.y)
        let len = hypot(dx, dy)
        if len > 0.0001 {
            dx /= len
            dy /= len
        } else {
            let fallbackLen = max(hypot(end.x - start.x, end.y - start.y), 0.0001)
            dx = (end.x - start.x) / fallbackLen
            dy = (end.y - start.y) / fallbackLen
        }
        return (point, CGPoint(x: dx, y: dy), CGPoint(x: -dy, y: dx))
    }

    static func arrowCurveSamples(points: [CGPoint], steps: Int = 16) -> [CGPoint] {
        guard points.count >= 2 else { return points }
        let start = points[0]
        let end = points[1]
        guard points.count >= 3 else { return [start, end] }
        let control = quadraticBezierControlPoint(start: start, passThrough: points[2], end: end)
        let count = max(steps, 2)
        return (0...count).map { step in
            let t = CGFloat(step) / CGFloat(count)
            return quadraticBezierPoint(start: start, control: control, end: end, t: t)
        }
    }

    /// Shift constrains squares/circles and snaps lines/arrows to 45° angles.
    static func constrainedEndpoint(
        for tool: AnnotationTool,
        from start: CGPoint,
        to end: CGPoint
    ) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        switch tool {
        case .rectangle, .ellipse, .spotlight:
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
        case .arrow, .line:
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            let length = hypot(dx, dy)
            return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
        default:
            return end
        }
    }

    static func boundingRect(for annotation: Annotation) -> CGRect {
        let samples = (annotation.tool == .arrow && annotation.points.count >= 3)
            ? arrowCurveSamples(points: annotation.points)
            : annotation.points
        guard let first = samples.first else { return .zero }
        return samples.dropFirst().reduce(CGRect(origin: first, size: .zero)) { partial, point in
            partial.union(CGRect(origin: point, size: .zero))
        }
    }

    static func redactionBrushWidth(for lineWidth: CGFloat) -> CGFloat {
        max(lineWidth * 5, 16)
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

    static func strokedSmoothCGPath(through points: [CGPoint], width: CGFloat) -> CGPath {
        smoothCGPath(through: points).copy(
            strokingWithWidth: max(width, 0.5),
            lineCap: .round,
            lineJoin: .round,
            miterLimit: 4
        )
    }

    static func boundingBox(
        for annotation: Annotation,
        textSizer: (Annotation) -> CGSize
    ) -> CGRect {
        switch annotation.tool {
        case .counter:
            let origin = annotation.points.first ?? .zero
            let diameter = max(annotation.style.fontSize * 1.8, 24)
            return CGRect(
                x: origin.x - diameter / 2,
                y: origin.y - diameter / 2,
                width: diameter,
                height: diameter
            )
        case .text:
            let origin = annotation.points.first ?? .zero
            let size = textSizer(annotation)
            return CGRect(x: origin.x, y: origin.y - size.height, width: size.width, height: size.height)
        case .highlight where annotation.effectiveHighlightMode == .freehand:
            let pad = max(annotation.style.lineWidth * 2, 8)
            return boundingRect(for: annotation).insetBy(dx: -pad, dy: -pad)
        case .blur where annotation.effectiveRedactionShape == .freehand,
             .mosaic where annotation.effectiveRedactionShape == .freehand:
            let pad = redactionBrushWidth(for: annotation.style.lineWidth) / 2
            return boundingRect(for: annotation).insetBy(dx: -pad, dy: -pad)
        case .blur, .mosaic:
            return boundingRect(for: annotation)
        default:
            return boundingRect(for: annotation).insetBy(dx: -annotation.style.lineWidth, dy: -annotation.style.lineWidth)
        }
    }

    static func hitTest(
        _ annotation: Annotation,
        point: CGPoint,
        textSizer: (Annotation) -> CGSize
    ) -> Bool {
        switch annotation.tool {
        case .freehand:
            guard annotation.points.count >= 2 else { return false }
            let tolerance = max(annotation.style.lineWidth, 6)
            return strokedSmoothCGPath(through: annotation.points, width: tolerance * 3).contains(point)
        case .highlight where annotation.effectiveHighlightMode == .freehand:
            guard annotation.points.count >= 2 else { return false }
            let tolerance = max(annotation.style.lineWidth * 2, 10)
            return strokedSmoothCGPath(through: annotation.points, width: tolerance * 2).contains(point)
        case .blur where annotation.effectiveRedactionShape == .freehand,
             .mosaic where annotation.effectiveRedactionShape == .freehand:
            guard annotation.points.count >= 2 else { return false }
            let tolerance = max(redactionBrushWidth(for: annotation.style.lineWidth) / 2, 10)
            return strokedSmoothCGPath(through: annotation.points, width: tolerance * 2).contains(point)
        case .arrow:
            guard annotation.points.count >= 2 else { return false }
            let samples = annotation.points.count >= 3
                ? arrowCurveSamples(points: annotation.points)
                : Array(annotation.points.prefix(2))
            let tolerance = max(annotation.style.lineWidth * 1.2, 8)
            return zip(samples, samples.dropFirst()).contains {
                distance(from: point, toSegment: $0, $1) <= tolerance
            }
        case .line:
            guard annotation.points.count >= 2 else { return false }
            return distance(from: point, toSegment: annotation.points[0], annotation.points[1])
                <= max(annotation.style.lineWidth, 8)
        default:
            return boundingBox(for: annotation, textSizer: textSizer).contains(point)
        }
    }

    static func selectionHandles(for annotation: Annotation) -> [CGPoint] {
        switch annotation.tool {
        case .line:
            return Array(annotation.points.prefix(2))
        case .arrow:
            guard annotation.points.count >= 2 else { return [] }
            return [annotation.points[0], annotation.points[1], arrowMidpoint(points: annotation.points)]
        case .highlight where annotation.effectiveHighlightMode == .freehand:
            return []
        case .blur where annotation.effectiveRedactionShape == .freehand,
             .mosaic where annotation.effectiveRedactionShape == .freehand:
            return []
        case .rectangle, .ellipse, .highlight, .blur, .mosaic, .spotlight:
            let rect = annotation.rect
            return [
                CGPoint(x: rect.minX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.maxY),
                CGPoint(x: rect.midX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.midY),
                CGPoint(x: rect.midX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.midY)
            ]
        default:
            return []
        }
    }

    static func resizedRectPoints(
        for rect: CGRect,
        handle: Int,
        to point: CGPoint,
        tool: AnnotationTool,
        constrain: Bool
    ) -> [CGPoint] {
        switch handle {
        case 0:
            let fixed = CGPoint(x: rect.maxX, y: rect.maxY)
            let target = constrain ? constrainedEndpoint(for: tool, from: fixed, to: point) : point
            return [fixed, target]
        case 1:
            let fixed = CGPoint(x: rect.minX, y: rect.maxY)
            let target = constrain ? constrainedEndpoint(for: tool, from: fixed, to: point) : point
            return [fixed, target]
        case 2:
            let fixed = CGPoint(x: rect.minX, y: rect.minY)
            let target = constrain ? constrainedEndpoint(for: tool, from: fixed, to: point) : point
            return [fixed, target]
        case 3:
            let fixed = CGPoint(x: rect.maxX, y: rect.minY)
            let target = constrain ? constrainedEndpoint(for: tool, from: fixed, to: point) : point
            return [fixed, target]
        case 4:
            return [CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: point.y)]
        case 5:
            return [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: point.x, y: rect.maxY)]
        case 6:
            return [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: point.y)]
        case 7:
            return [CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: point.x, y: rect.maxY)]
        default:
            return [rect.origin, CGPoint(x: rect.maxX, y: rect.maxY)]
        }
    }

    static func isMeaningful(_ annotation: Annotation) -> Bool {
        switch annotation.tool {
        case .freehand:
            return annotation.points.count >= 2
        case .highlight where annotation.effectiveHighlightMode == .freehand:
            return annotation.points.count >= 2
        case .blur where annotation.effectiveRedactionShape == .freehand,
             .mosaic where annotation.effectiveRedactionShape == .freehand:
            return annotation.points.count >= 2
        case .line, .arrow:
            guard annotation.points.count >= 2 else { return false }
            return hypot(
                annotation.points[1].x - annotation.points[0].x,
                annotation.points[1].y - annotation.points[0].y
            ) > 4
        default:
            let rect = annotation.rect
            return rect.width > 3 && rect.height > 3
        }
    }

    static func distance(from point: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(point.x - a.x, point.y - a.y) }
        var t = ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared
        t = min(max(t, 0), 1)
        return hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy))
    }
}
