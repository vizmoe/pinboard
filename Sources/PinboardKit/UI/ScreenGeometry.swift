import AppKit

extension NSScreen {
    static var underMouse: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
    }
}

/// Pure screen-clamping helpers shared by pin windows and floating feedback HUDs.
enum ScreenGeometry {
    static let fallbackVisibleFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)

    static func clampedOrigin(
        _ origin: NSPoint,
        size: NSSize,
        in visibleFrame: NSRect,
        margin: CGFloat = 8
    ) -> NSPoint {
        NSPoint(
            x: min(max(origin.x, visibleFrame.minX + margin), visibleFrame.maxX - size.width - margin),
            y: min(max(origin.y, visibleFrame.minY + margin), visibleFrame.maxY - size.height - margin)
        )
    }

    static func clampedFrame(
        _ frame: NSRect,
        in visibleFrame: NSRect,
        margin: CGFloat = 8
    ) -> NSRect {
        NSRect(
            origin: clampedOrigin(frame.origin, size: frame.size, in: visibleFrame, margin: margin),
            size: frame.size
        )
    }
}
