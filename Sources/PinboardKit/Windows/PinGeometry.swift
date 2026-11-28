import AppKit

/// Pure frame-clamping helpers and continuous pinch-to-zoom session state for a pin window.
struct PinGeometry {
    private(set) var baseSize: CGSize = .zero
    private(set) var currentSize: CGSize = .zero
    private var anchorCenter: CGPoint = .zero
    private var lastTimestamp: TimeInterval = 0
    private var shadowInvalidateWorkItem: DispatchWorkItem?

    static func visibleFrame(for screen: NSScreen?) -> NSRect {
        (screen ?? NSScreen.main)?.visibleFrame ?? ScreenGeometry.fallbackVisibleFrame
    }

    static func maxPinSize(on screen: NSScreen?) -> CGSize {
        let visible = visibleFrame(for: screen)
        return CGSize(width: visible.width * 0.8, height: visible.height * 0.8)
    }

    static func idealFrame(size: CGSize, anchoredAt topLeft: CGPoint, on screen: NSScreen?) -> NSRect {
        let visible = visibleFrame(for: screen)
        let candidate = NSRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
        return ScreenGeometry.clampedFrame(candidate, in: visible, margin: 8)
    }

    static func grownFrame(from current: NSRect, idealSize: CGSize, on screen: NSScreen?) -> NSRect? {
        let size = CGSize(width: max(current.width, idealSize.width), height: max(current.height, idealSize.height))
        guard size.width > current.width + 1 || size.height > current.height + 1 else { return nil }
        let visible = visibleFrame(for: screen)
        let candidate = NSRect(x: current.origin.x, y: current.maxY - size.height, width: size.width, height: size.height)
        return ScreenGeometry.clampedFrame(candidate, in: visible, margin: 8)
    }

    mutating func setBaseFrame(_ frame: NSRect) {
        baseSize = frame.size
        sync(to: frame)
    }

    mutating func sync(to frame: NSRect) {
        currentSize = frame.size
        anchorCenter = CGPoint(x: frame.midX, y: frame.midY)
    }

    func zoomPercentage(frameWidth: CGFloat) -> Int {
        let referenceWidth = baseSize.width > 1 ? baseSize.width : frameWidth
        let activeWidth = currentSize.width > 1 ? currentSize.width : frameWidth
        guard referenceWidth > 1 else { return 100 }
        return max(1, Int(((activeWidth / referenceWidth) * 100).rounded()))
    }

    mutating func resetZoomFrame(from currentFrame: NSRect) -> NSRect? {
        guard baseSize.width > 1, baseSize.height > 1 else { return nil }
        currentSize = baseSize
        anchorCenter = CGPoint(x: currentFrame.midX, y: currentFrame.midY)
        let origin = CGPoint(
            x: (currentFrame.midX - baseSize.width / 2).rounded(),
            y: (currentFrame.midY - baseSize.height / 2).rounded()
        )
        return NSRect(origin: origin, size: baseSize)
    }

    mutating func zoomedFrame(
        for frame: NSRect,
        by factor: CGFloat,
        minSize: CGSize,
        visibleSize: CGSize,
        isContinuousGesture: Bool,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> NSRect? {
        guard factor > 0 else { return nil }
        if baseSize.width <= 0 || baseSize.height <= 0 {
            baseSize = frame.size
        }
        if now - lastTimestamp > 0.25 || currentSize.width <= 0 || currentSize.height <= 0 {
            sync(to: frame)
        }
        lastTimestamp = now

        let lower = max(minSize.width / currentSize.width, minSize.height / currentSize.height)
        let upper = max(lower, min(visibleSize.width / currentSize.width, visibleSize.height / currentSize.height))
        let clamped = min(max(factor, lower), upper)
        guard abs(clamped - 1) > 0.0001 else { return nil }

        currentSize = CGSize(width: currentSize.width * clamped, height: currentSize.height * clamped)
        let size = isContinuousGesture
            ? currentSize
            : CGSize(width: currentSize.width.rounded(), height: currentSize.height.rounded())
        let origin = isContinuousGesture
            ? CGPoint(x: anchorCenter.x - size.width / 2, y: anchorCenter.y - size.height / 2)
            : CGPoint(x: (anchorCenter.x - size.width / 2).rounded(), y: (anchorCenter.y - size.height / 2).rounded())
        return NSRect(origin: origin, size: size)
    }

    mutating func scheduleShadowInvalidation(for panel: NSPanel) {
        shadowInvalidateWorkItem?.cancel()
        let work = DispatchWorkItem { [weak panel] in
            panel?.invalidateShadow()
        }
        shadowInvalidateWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    mutating func flushShadowInvalidation(for panel: NSPanel) {
        shadowInvalidateWorkItem?.cancel()
        shadowInvalidateWorkItem = nil
        panel.invalidateShadow()
    }

    mutating func cancelShadowInvalidation() {
        shadowInvalidateWorkItem?.cancel()
        shadowInvalidateWorkItem = nil
    }
}
