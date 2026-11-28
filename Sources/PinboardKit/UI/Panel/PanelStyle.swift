import AppKit

extension NSView {
    var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// Installs a full-bounds enter/exit tracking area, replacing `existing`.
    @discardableResult
    func installHoverTrackingArea(replacing existing: NSTrackingArea?) -> NSTrackingArea {
        if let existing { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        return area
    }
}

/// Top-left flipped container view shared by panel scroll documents and detail cards.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Canonical geometry tokens shared by the floating menu bar panel pages.
enum PanelLayoutMetrics {
    static let panelWidth: CGFloat = 320
    static let headerHeight: CGFloat = 38
    static let contentTop: CGFloat = 48
    static let horizontalInset: CGFloat = 10
}

/// Flat list-row styling shared by Pins and History: rows sit directly on the
/// glass and only gain a soft rounded highlight while hovered.
enum PanelRowStyle {
    static let cornerRadius: CGFloat = 8

    static func hoverFill(dark: Bool) -> NSColor {
        dark ? NSColor.white.withAlphaComponent(0.085) : NSColor.black.withAlphaComponent(0.055)
    }

    static func tileFill(dark: Bool) -> NSColor {
        dark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.05)
    }

    static func hairline(dark: Bool) -> NSColor {
        dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10)
    }

    static let titleFont = NSFont.systemFont(ofSize: 12.5)
}
