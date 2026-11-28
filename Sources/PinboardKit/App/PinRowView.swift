import AppKit

/// One pin in the status panel list: a flat row with a real thumbnail, the
/// pin's text summary, and per-pin actions shown on hover or keyboard focus.
final class PinRowView: NSView {
    let pinID: UUID
    let previewView = PanelThumbnailView()
    let titleLabel = NSTextField(wrappingLabelWithString: "")
    let visibilityButton = PanelIconButton("Toggle Pin Visibility", symbol: "eye.slash")
    let closeButton = PanelIconButton("Close", symbol: "xmark")
    var onHoverEntered: ((PinRowView) -> Void)?

    private let emptyNoteGlyph = NSImageView()
    private let hiddenGlyph = NSImageView()
    private let actionPill = HoverActionPillView()
    private let onAction: (PinsPanelViewController.PinAction, UUID) -> Void

    private var isImagePin = false
    private var isPinVisibleState = true
    private var hovered = false
    private var hoverTracking: NSTrackingArea?
    private var presentedMouseDownEventNumber: Int?

    private static let thumbHeight: CGFloat = 40
    private static let inset: CGFloat = 6
    private static let actionsWidth: CGFloat = 56

    var isHovered: Bool {
        get { hovered }
        set {
            guard hovered != newValue else { return }
            hovered = newValue
            if !newValue {
                visibilityButton.clearHover()
                closeButton.clearHover()
            }
            syncHoverPresentation(animated: false)
            needsLayout = true
            needsDisplay = true
        }
    }

    init(pinID: UUID, onAction: @escaping (PinsPanelViewController.PinAction, UUID) -> Void) {
        self.pinID = pinID
        self.onAction = onAction
        super.init(frame: NSRect(x: 0, y: 0, width: 308, height: 52))
        wantsLayer = true
        layer?.cornerRadius = PanelRowStyle.cornerRadius
        layer?.cornerCurve = .continuous

        previewView.cornerRadius = 6

        emptyNoteGlyph.image = NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        emptyNoteGlyph.contentTintColor = .tertiaryLabelColor
        emptyNoteGlyph.isHidden = true

        titleLabel.font = PanelRowStyle.titleFont
        titleLabel.textColor = .labelColor
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.cell?.truncatesLastVisibleLine = true

        hiddenGlyph.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        hiddenGlyph.contentTintColor = .tertiaryLabelColor
        hiddenGlyph.isHidden = true

        closeButton.highlightsDestructiveOnHover = true
        for (button, selector) in [
            (visibilityButton, #selector(toggleVisibility)),
            (closeButton, #selector(close))
        ] {
            button.target = self
            button.action = selector
            actionPill.addSubview(button)
        }
        actionPill.alphaValue = 0

        [previewView, emptyNoteGlyph, titleLabel, hiddenGlyph, actionPill].forEach { addSubview($0) }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hoverTracking = installHoverTrackingArea(replacing: hoverTracking)
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverEntered?(self)
        guard !hovered else { return }
        hovered = true
        syncHoverPresentation(animated: true)
        needsLayout = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard hovered else { return }
        hovered = false
        visibilityButton.clearHover()
        closeButton.clearHover()
        syncHoverPresentation(animated: true)
        needsLayout = true
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hitActionPill = actionPill.alphaValue >= 0.05 && actionPill.frame.contains(point)
        if !hitActionPill {
            presentedMouseDownEventNumber = event.eventNumber
            onAction(.show, pinID)
        } else {
            presentedMouseDownEventNumber = nil
            super.mouseDown(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if presentedMouseDownEventNumber == event.eventNumber {
            presentedMouseDownEventNumber = nil
            return
        }
        presentedMouseDownEventNumber = nil
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        if actionPill.alphaValue >= 0.05, actionPill.frame.contains(point) { return }
        onAction(.show, pinID)
    }

    private var hasKeyboardFocusInside: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: actionPill)
    }

    private var controlsVisible: Bool {
        hovered || hasKeyboardFocusInside
    }

    private func syncHoverPresentation(animated: Bool) {
        let targetAlpha: CGFloat = controlsVisible ? 1 : 0
        hiddenGlyph.isHidden = isPinVisibleState || controlsVisible
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                actionPill.animator().alphaValue = targetAlpha
            }
        } else {
            actionPill.alphaValue = targetAlpha
        }
    }

    override func updateLayer() {
        layer?.backgroundColor = hovered
            ? PanelRowStyle.hoverFill(dark: isDarkAppearance).cgColor
            : NSColor.clear.cgColor
    }

    override func layout() {
        super.layout()
        let inset = Self.inset
        let thumbHeight = Self.thumbHeight
        let thumbY = ((bounds.height - thumbHeight) / 2).rounded()

        actionPill.frame = NSRect(
            x: bounds.width - Self.actionsWidth - inset,
            y: ((bounds.height - 26) / 2).rounded(),
            width: Self.actionsWidth,
            height: 26
        )
        visibilityButton.frame = NSRect(x: 0, y: 0, width: 26, height: 26)
        closeButton.frame = NSRect(x: 30, y: 0, width: 26, height: 26)
        hiddenGlyph.frame = NSRect(x: bounds.width - 30, y: ((bounds.height - 16) / 2).rounded(), width: 18, height: 16)

        if isImagePin {
            let maxWidth = bounds.width - inset * 2 - Self.actionsWidth - 8
            let width = PanelThumbnailView.fittedWidth(for: previewView.image, height: thumbHeight, maxWidth: maxWidth)
            previewView.frame = NSRect(x: inset + 2, y: thumbY, width: width, height: thumbHeight)
        } else {
            let thumb = NSRect(x: inset + 2, y: thumbY, width: thumbHeight, height: thumbHeight)
            previewView.frame = thumb
            emptyNoteGlyph.frame = NSRect(x: thumb.midX - 8, y: thumb.midY - 8, width: 16, height: 16)

            let labelX = thumb.maxX + 10
            let trailing: CGFloat = controlsVisible ? Self.actionsWidth + inset + 6 : (isPinVisibleState ? 10 : 34)
            let labelWidth = max(40, bounds.width - labelX - trailing)
            let measured = titleLabel.cell?.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: labelWidth, height: 36)
            ).height ?? 16
            let height = min(36, ceil(measured))
            titleLabel.frame = NSRect(
                x: labelX, y: ((bounds.height - height) / 2).rounded(), width: labelWidth, height: height
            )
        }
    }

    func update(from pin: PinWindowController) {
        let title = pin.contentView.previewTitle
        let text = pin.contentView.menuPreviewText
        isImagePin = pin.kind == .image
        isPinVisibleState = pin.isPinVisible

        titleLabel.stringValue = text ?? ""
        titleLabel.toolTip = text
        titleLabel.isHidden = isImagePin || text == nil
        emptyNoteGlyph.isHidden = isImagePin || text != nil

        let visibility = pin.isPinVisible ? "Visible" : "Hidden"
        setAccessibilityLabel("\(title), \(visibility)")
        toolTip = "\(title) · \(visibility)"

        previewView.alphaValue = pin.isPinVisible ? 1.0 : 0.45
        emptyNoteGlyph.alphaValue = previewView.alphaValue
        titleLabel.textColor = pin.isPinVisible ? .labelColor : .secondaryLabelColor

        let previewFitting = isImagePin
            ? CGSize(width: 280, height: 176)
            : CGSize(width: 144, height: 132)
        previewView.image = pin.contentView.menuPreview(fitting: previewFitting)
        previewView.setAccessibilityLabel("Preview of \(title)")

        if pin.isPinVisible {
            visibilityButton.setSymbol("eye.slash", toolTip: "Hide Pin", accessibilityLabel: "Hide Pin: \(title)")
        } else {
            visibilityButton.setSymbol("eye", toolTip: "Show Pin", accessibilityLabel: "Show Pin: \(title)")
        }
        closeButton.setAccessibilityLabel("Close Pin: \(title)")
        closeButton.toolTip = "Close Pin"

        syncHoverPresentation(animated: false)
        needsLayout = true
        needsDisplay = true
    }

    @objc private func toggleVisibility() { onAction(.toggleVisibility, pinID) }
    @objc private func close() { onAction(.close, pinID) }
}
