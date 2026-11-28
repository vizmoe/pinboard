import AppKit

/// Finite, zero-size-safe coordinate transform between an annotation canvas's
/// view points and image pixel coordinates.
struct CanvasTransform: Equatable {
    let sourceRect: CGRect
    let bounds: CGRect

    var scaleX: CGFloat {
        guard sourceRect.width.isFinite, bounds.width.isFinite,
              sourceRect.width > 0, bounds.width > 0 else { return 1 }
        return bounds.width / sourceRect.width
    }

    var scaleY: CGFloat {
        guard sourceRect.height.isFinite, bounds.height.isFinite,
              sourceRect.height > 0, bounds.height > 0 else { return 1 }
        return bounds.height / sourceRect.height
    }

    func imagePoint(from viewPoint: NSPoint) -> CGPoint {
        let sx = scaleX
        let sy = scaleY
        let originX = sourceRect.minX.isFinite ? sourceRect.minX : 0
        let originY = sourceRect.minY.isFinite ? sourceRect.minY : 0
        let x = viewPoint.x.isFinite ? originX + viewPoint.x / sx : originX
        let y = viewPoint.y.isFinite ? originY + viewPoint.y / sy : originY
        return CGPoint(x: x, y: y)
    }

    func viewPoint(from imagePoint: CGPoint) -> NSPoint {
        let originX = sourceRect.minX.isFinite ? sourceRect.minX : 0
        let originY = sourceRect.minY.isFinite ? sourceRect.minY : 0
        return NSPoint(
            x: (imagePoint.x - originX) * scaleX,
            y: (imagePoint.y - originY) * scaleY
        )
    }

    func viewRect(from imageRect: CGRect) -> NSRect {
        let origin = viewPoint(from: imageRect.origin)
        return NSRect(
            x: origin.x,
            y: origin.y,
            width: imageRect.width * scaleX,
            height: imageRect.height * scaleY
        )
    }

    func imageOffset(fromViewOffset offset: CGVector) -> CGVector {
        CGVector(dx: offset.dx / scaleX, dy: offset.dy / scaleY)
    }
}
