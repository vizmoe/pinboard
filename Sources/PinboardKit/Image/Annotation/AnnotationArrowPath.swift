import AppKit

/// Builds the tapered, optionally curved fancy-arrow `NSBezierPath` using
/// `AnnotationGeometry` for all quadratic Bézier math.
enum AnnotationArrowPath {
    static func path(points: [CGPoint], width: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        guard points.count >= 2 else { return path }
        let start = points[0]
        let end = points[1]
        let mid = AnnotationGeometry.arrowMidpoint(points: points)
        let control = AnnotationGeometry.quadraticBezierControlPoint(start: start, passThrough: mid, end: end)

        let totalSteps = 24
        var previous: CGPoint?
        var totalLength: CGFloat = 0
        for index in 0...totalSteps {
            let t = CGFloat(index) / CGFloat(totalSteps)
            let point = AnnotationGeometry.quadraticBezierPoint(start: start, control: control, end: end, t: t)
            if let prev = previous {
                totalLength += hypot(point.x - prev.x, point.y - prev.y)
            }
            previous = point
        }
        guard totalLength > 0.5 else { return path }

        let headLength = min(max(width * 4.8, 14), max(totalLength * 0.45, 2))
        let headWidth = headLength * 0.9
        let neckDistFromTip = headLength * 0.78
        let tailHalfWidth = max(width * 0.22, 0.8)
        let neckHalfWidth = max(width * 0.92, 2.2)

        let neckTargetArc = max(totalLength - neckDistFromTip, 0)
        let tNeck = min(max(neckTargetArc / totalLength, 0.05), 0.95)

        let shaftSteps = points.count >= 3 ? 16 : 2
        var leftEdge: [CGPoint] = []
        var rightEdge: [CGPoint] = []
        leftEdge.reserveCapacity(shaftSteps + 1)
        rightEdge.reserveCapacity(shaftSteps + 1)

        for step in 0...shaftSteps {
            let progress = CGFloat(step) / CGFloat(shaftSteps)
            let t = progress * tNeck
            let sample = AnnotationGeometry.quadraticBezierSample(start: start, control: control, end: end, t: t)
            let halfWidth = tailHalfWidth + (neckHalfWidth - tailHalfWidth) * progress
            leftEdge.append(CGPoint(
                x: sample.point.x + sample.normal.x * halfWidth,
                y: sample.point.y + sample.normal.y * halfWidth
            ))
            rightEdge.append(CGPoint(
                x: sample.point.x - sample.normal.x * halfWidth,
                y: sample.point.y - sample.normal.y * halfWidth
            ))
        }

        let neckSample = AnnotationGeometry.quadraticBezierSample(start: start, control: control, end: end, t: tNeck)
        var headDir = CGPoint(x: end.x - neckSample.point.x, y: end.y - neckSample.point.y)
        let headDirLen = hypot(headDir.x, headDir.y)
        if headDirLen > 0.0001 {
            headDir.x /= headDirLen
            headDir.y /= headDirLen
        } else {
            headDir = neckSample.tangent
        }
        let headNormal = CGPoint(x: -headDir.y, y: headDir.x)
        let barbBase = CGPoint(x: end.x - headDir.x * headLength, y: end.y - headDir.y * headLength)
        let leftBarb = CGPoint(
            x: barbBase.x + headNormal.x * headWidth / 2,
            y: barbBase.y + headNormal.y * headWidth / 2
        )
        let rightBarb = CGPoint(
            x: barbBase.x - headNormal.x * headWidth / 2,
            y: barbBase.y - headNormal.y * headWidth / 2
        )

        guard let firstLeft = leftEdge.first else { return path }
        path.move(to: firstLeft)
        for point in leftEdge.dropFirst() {
            path.line(to: point)
        }
        path.line(to: leftBarb)
        path.line(to: end)
        path.line(to: rightBarb)
        for point in rightEdge.reversed() {
            path.line(to: point)
        }
        path.close()
        return path
    }
}
