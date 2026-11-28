import AppKit

/// Icon actions keep a stable identifier, spoken name, tooltip and keyboard focus
/// even though the visible label is omitted.
final class PanelIconButton: FirstMouseButton {
    let actionName: String
    var isDestructive = false { didSet { needsDisplay = true } }
    var highlightsDestructiveOnHover = false { didSet { needsDisplay = true } }
    private var hovered = false
    private var hoverTracking: NSTrackingArea?
    private(set) var symbolName: String

    init(_ name: String, symbol: String, target: AnyObject? = nil, action: Selector? = nil) {
        actionName = name
        symbolName = symbol
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        title = ""
        identifier = NSUserInterfaceItemIdentifier(name)
        toolTip = name
        setAccessibilityLabel(name)
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        focusRingType = .exterior
        self.target = target
        self.action = action
        updateSymbolConfiguration()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var intrinsicContentSize: NSSize { NSSize(width: 26, height: 26) }
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override var isEnabled: Bool { didSet { needsDisplay = true } }

    func setSymbol(_ symbol: String, toolTip: String? = nil, accessibilityLabel: String? = nil) {
        if symbolName != symbol {
            symbolName = symbol
            updateSymbolConfiguration()
        }
        if let toolTip { self.toolTip = toolTip }
        if let accessibilityLabel { setAccessibilityLabel(accessibilityLabel) }
        needsDisplay = true
    }

    func clearHover() {
        guard hovered else { return }
        hovered = false
        needsDisplay = true
    }

    private func updateSymbolConfiguration() {
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        let sent = super.sendAction(action, to: target)
        state = .off
        return sent
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hoverTracking = installHoverTrackingArea(replacing: hoverTracking)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = isDarkAppearance
        let activeHover = hovered && isEnabled
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)

        if activeHover || isHighlighted {
            let destructiveTint = isDestructive || highlightsDestructiveOnHover
            let fill: NSColor
            if destructiveTint {
                fill = NSColor.systemRed.withAlphaComponent(isHighlighted ? 0.24 : 0.14)
            } else {
                fill = (dark ? NSColor.white : NSColor.black)
                    .withAlphaComponent(isHighlighted ? (dark ? 0.18 : 0.12) : (dark ? 0.11 : 0.07))
            }
            fill.setFill()
            path.fill()
            contentTintColor = destructiveTint ? .systemRed : .labelColor
        } else if isDestructive {
            contentTintColor = isEnabled ? .systemRed : .systemRed.withAlphaComponent(0.38)
        } else {
            contentTintColor = isEnabled
                ? .secondaryLabelColor
                : NSColor.labelColor.withAlphaComponent(dark ? 0.24 : 0.22)
        }

        super.draw(dirtyRect)
    }
}

/// Recessed track capsule visually grouping navigation tab buttons.
final class PanelCapsuleView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let fill = isDarkAppearance
            ? NSColor.white.withAlphaComponent(0.07)
            : NSColor.black.withAlphaComponent(0.085)
        fill.setFill()
        bounds.fill()
    }
}

/// Text segment for the page switcher with an optional live count badge.
final class PanelTabButton: FirstMouseButton {
    let actionName: String
    var badge: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    private var hovered = false
    private var hoverTracking: NSTrackingArea?

    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    private static let selectedFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    private static let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)

    init(_ name: String) {
        actionName = name
        super.init(frame: NSRect(x: 0, y: 0, width: 60, height: 24))
        title = name
        identifier = NSUserInterfaceItemIdentifier(name)
        toolTip = name
        setAccessibilityLabel(name)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.pushOnPushOff)
        focusRingType = .exterior
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var allowsVibrancy: Bool { false }
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize {
        let text = (actionName as NSString).size(withAttributes: [.font: Self.selectedFont]).width
        var width = ceil(text) + 24
        if let badge { width += badgeSize(badge).width + 5 }
        return NSSize(width: width, height: 24)
    }

    private func badgeSize(_ badge: String) -> NSSize {
        let text = (badge as NSString).size(withAttributes: [.font: Self.badgeFont])
        return NSSize(width: max(16, ceil(text.width) + 9), height: 15)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hoverTracking = installHoverTrackingArea(replacing: hoverTracking)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    func clearHover() { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let dark = isDarkAppearance
        let selected = state == .on
        let path = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        if selected {
            if !dark {
                NSColor.black.withAlphaComponent(0.10).setFill()
                NSBezierPath(roundedRect: bounds.offsetBy(dx: 0, dy: -0.5), xRadius: 6, yRadius: 6).fill()
            }
            (dark ? NSColor.white.withAlphaComponent(isHighlighted ? 0.26 : 0.19)
                  : NSColor.white.withAlphaComponent(isHighlighted ? 0.9 : 1)).setFill()
            path.fill()
            if !dark {
                let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 6, yRadius: 6)
                edge.lineWidth = 0.5
                NSColor.black.withAlphaComponent(0.12).setStroke()
                edge.stroke()
            }
        } else if hovered || isHighlighted {
            (dark ? NSColor.white : NSColor.black).withAlphaComponent(isHighlighted ? 0.10 : 0.05).setFill()
            path.fill()
        }

        let font = selected ? Self.selectedFont : Self.font
        let color: NSColor = selected ? .labelColor : .secondaryLabelColor
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let textSize = (actionName as NSString).size(withAttributes: attributes)
        let badgeWidth = badge.map { badgeSize($0).width + 5 } ?? 0
        var x = ((bounds.width - textSize.width - badgeWidth) / 2).rounded()
        let textY = ((bounds.height - textSize.height) / 2).rounded()
        (actionName as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: attributes)
        x += ceil(textSize.width) + 5

        if let badge {
            let size = badgeSize(badge)
            let rect = NSRect(x: x, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            let fill: NSColor = selected ? .controlAccentColor : NSColor.labelColor.withAlphaComponent(dark ? 0.16 : 0.10)
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: size.height / 2, yRadius: size.height / 2).fill()
            let badgeAttributes: [NSAttributedString.Key: Any] = [
                .font: Self.badgeFont,
                .foregroundColor: selected ? NSColor.white : NSColor.secondaryLabelColor
            ]
            let badgeText = (badge as NSString).size(withAttributes: badgeAttributes)
            (badge as NSString).draw(
                at: NSPoint(x: rect.midX - badgeText.width / 2, y: rect.midY - badgeText.height / 2),
                withAttributes: badgeAttributes
            )
        }
    }
}

/// Primary accent CTA button in the panel header ("Pin").
final class PanelPrimaryButton: FirstMouseButton {
    let actionName: String
    private let label: String
    private let symbol: String
    private var hovered = false
    private var hoverTracking: NSTrackingArea?

    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)

    init(_ name: String, label: String, symbol: String) {
        actionName = name
        self.label = label
        self.symbol = symbol
        super.init(frame: NSRect(x: 0, y: 0, width: 60, height: 26))
        title = label
        identifier = NSUserInterfaceItemIdentifier(name)
        toolTip = name
        setAccessibilityLabel(name)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        focusRingType = .exterior
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var allowsVibrancy: Bool { false }

    override var intrinsicContentSize: NSSize {
        let text = (label as NSString).size(withAttributes: [.font: Self.font]).width
        return NSSize(width: ceil(text) + 39, height: 26)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hoverTracking = installHoverTrackingArea(replacing: hoverTracking)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    func clearHover() { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let base = NSColor.controlAccentColor
        let fill = isHighlighted
            ? (base.blended(withFraction: 0.18, of: .black) ?? base)
            : hovered ? (base.blended(withFraction: 0.12, of: .white) ?? base) : base
        fill.withAlphaComponent(isEnabled ? 1 : 0.45).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()

        let white = NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.7)
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: white]
        let textSize = (label as NSString).size(withAttributes: attributes)
        let iconSize: CGFloat = 11
        let gap: CGFloat = 5
        var x = ((bounds.width - iconSize - gap - textSize.width) / 2).rounded()
        if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .bold)
                .applying(.init(paletteColors: [white]))) {
            let size = icon.size
            icon.draw(in: NSRect(x: x + (iconSize - size.width) / 2, y: (bounds.height - size.height) / 2,
                                 width: size.width, height: size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        x += iconSize + gap
        (label as NSString).draw(at: NSPoint(x: x, y: ((bounds.height - textSize.height) / 2).rounded()),
                                 withAttributes: attributes)
    }
}

/// Centered glyph + title + one line of guidance for empty states.
final class PanelEmptyStateView: NSView {
    static let preferredHeight: CGFloat = 116

    private let iconView = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let messageLabel = NSTextField(wrappingLabelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.contentTintColor = .tertiaryLabelColor
        iconView.imageScaling = .scaleProportionallyDown
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center
        messageLabel.font = .systemFont(ofSize: 11.5)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.alignment = .center
        messageLabel.maximumNumberOfLines = 2
        [iconView, titleLabel, messageLabel].forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var isFlipped: Bool { true }

    func configure(symbol: String, title: String, message: String) {
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .light))
        titleLabel.stringValue = title
        messageLabel.stringValue = message
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(title). \(message)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let top = ((bounds.height - Self.preferredHeight) / 2).rounded() + 14
        iconView.frame = NSRect(x: bounds.midX - 16, y: top, width: 32, height: 28)
        titleLabel.frame = NSRect(x: 16, y: top + 36, width: bounds.width - 32, height: 18)
        messageLabel.frame = NSRect(x: 24, y: top + 58, width: bounds.width - 48, height: 32)
    }
}
