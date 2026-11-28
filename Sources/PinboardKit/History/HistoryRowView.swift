import AppKit

final class HistoryTableRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { false }
        set {}
    }
}

/// One saved record row in the history list, supporting `NSTableView` cell
/// reuse and hover/focus quick actions (Pin Again, Copy).
final class HistoryRowView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("HistoryRowView")

    let previewView = PanelThumbnailView()
    let titleLabel = NSTextField(wrappingLabelWithString: "")
    let quickPinButton = PanelIconButton("Quick Pin", symbol: "pin")
    let quickCopyButton = PanelIconButton("Quick Copy", symbol: "doc.on.doc")
    var onHoverEntered: ((HistoryRowView) -> Void)?

    private let iconTile = NSView()
    private let iconView = NSImageView()
    private let hoverPill = HoverActionPillView()

    private var recordID: UUID?
    private var hasValidImage = false
    private var hovered = false
    private var hoverTracking: NSTrackingArea?
    private var onQuickPin: ((UUID) -> Void)?
    private var onQuickCopy: ((UUID) -> Void)?

    private static let inset: CGFloat = 6
    private static let thumbHeight: CGFloat = 38
    private static let actionsWidth: CGFloat = 56

    var isHovered: Bool {
        get { hovered }
        set {
            guard hovered != newValue else { return }
            hovered = newValue
            if !newValue {
                quickPinButton.clearHover()
                quickCopyButton.clearHover()
            }
            hoverPill.isHidden = !controlsVisible
            needsLayout = true
            needsDisplay = true
        }
    }

    private var hasKeyboardFocusInside: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: hoverPill)
    }

    private var controlsVisible: Bool {
        hovered || hasKeyboardFocusInside
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        wantsLayer = true
        layer?.cornerRadius = PanelRowStyle.cornerRadius
        layer?.cornerCurve = .continuous

        previewView.cornerRadius = 6

        iconTile.wantsLayer = true
        iconTile.layer?.cornerRadius = 8
        iconTile.layer?.cornerCurve = .continuous
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .secondaryLabelColor
        iconTile.addSubview(iconView)

        titleLabel.font = PanelRowStyle.titleFont
        titleLabel.textColor = .labelColor
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.cell?.truncatesLastVisibleLine = true

        quickPinButton.toolTip = "Pin Again"
        quickPinButton.setAccessibilityLabel("Pin Again")
        quickPinButton.target = self
        quickPinButton.action = #selector(quickPin)

        quickCopyButton.toolTip = "Copy"
        quickCopyButton.setAccessibilityLabel("Copy")
        quickCopyButton.target = self
        quickCopyButton.action = #selector(quickCopy)

        hoverPill.addSubview(quickPinButton)
        hoverPill.addSubview(quickCopyButton)
        hoverPill.isHidden = true

        [previewView, iconTile, titleLabel, hoverPill].forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        recordID = nil
        hasValidImage = false
        previewView.image = nil
        titleLabel.stringValue = ""
        onHoverEntered = nil
        onQuickPin = nil
        onQuickCopy = nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hoverTracking = installHoverTrackingArea(replacing: hoverTracking)
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverEntered?(self)
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func updateLayer() {
        let dark = isDarkAppearance
        layer?.backgroundColor = hovered ? PanelRowStyle.hoverFill(dark: dark).cgColor : NSColor.clear.cgColor
        iconTile.layer?.backgroundColor = PanelRowStyle.tileFill(dark: dark).cgColor
    }

    func configure(
        recordID: UUID,
        isImage: Bool,
        text: String,
        image: NSImage?,
        symbol: String,
        accessibilityDescription: String,
        onQuickPin: @escaping (UUID) -> Void,
        onQuickCopy: @escaping (UUID) -> Void
    ) {
        self.recordID = recordID
        self.hasValidImage = isImage && image != nil
        self.onQuickPin = onQuickPin
        self.onQuickCopy = onQuickCopy

        titleLabel.stringValue = text
        titleLabel.isHidden = isImage || text.isEmpty
        toolTip = accessibilityDescription
        setAccessibilityLabel(accessibilityDescription)

        previewView.isHidden = !hasValidImage
        previewView.image = hasValidImage ? image : nil
        iconTile.isHidden = hasValidImage
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))

        quickPinButton.setAccessibilityLabel("Pin Again: \(accessibilityDescription)")
        quickCopyButton.setAccessibilityLabel("Copy: \(accessibilityDescription)")
        hoverPill.isHidden = !controlsVisible
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let inset = Self.inset
        let thumbHeight = Self.thumbHeight
        let thumbY = ((bounds.height - thumbHeight) / 2).rounded()

        hoverPill.frame = NSRect(
            x: bounds.width - Self.actionsWidth - inset,
            y: ((bounds.height - 26) / 2).rounded(),
            width: Self.actionsWidth,
            height: 26
        )
        quickPinButton.frame = NSRect(x: 0, y: 0, width: 26, height: 26)
        quickCopyButton.frame = NSRect(x: 30, y: 0, width: 26, height: 26)

        if hasValidImage {
            let maxWidth = bounds.width - inset * 2 - Self.actionsWidth - 8
            let width = PanelThumbnailView.fittedWidth(for: previewView.image, height: thumbHeight, maxWidth: maxWidth)
            previewView.frame = NSRect(x: inset + 2, y: thumbY, width: width, height: thumbHeight)
        } else {
            let tile = NSRect(x: inset + 2, y: ((bounds.height - 32) / 2).rounded(), width: 32, height: 32)
            iconTile.frame = tile
            iconView.frame = iconTile.bounds.insetBy(dx: 8, dy: 8)

            let labelX = tile.maxX + 10
            let trailing: CGFloat = controlsVisible ? Self.actionsWidth + inset + 6 : 10
            let labelWidth = max(0, bounds.width - labelX - trailing)
            let measured = titleLabel.cell?.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: labelWidth, height: 36)
            ).height ?? 16
            let height = min(36, ceil(measured))
            titleLabel.frame = NSRect(
                x: labelX, y: ((bounds.height - height) / 2).rounded(), width: labelWidth, height: height
            )
        }
    }

    @objc private func quickPin() {
        if let recordID { onQuickPin?(recordID) }
    }

    @objc private func quickCopy() {
        if let recordID { onQuickCopy?(recordID) }
    }
}
