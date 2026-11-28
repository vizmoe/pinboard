import AppKit

private final class GlassSearchFieldCell: NSSearchFieldCell {
    private func centeredTextRect(for rect: NSRect) -> NSRect {
        let searchRect = searchButtonRect(forBounds: rect)
        let cancelRect = cancelButtonRect(forBounds: rect)
        let leftX = searchRect.maxX + 6
        let rightX = stringValue.isEmpty ? (rect.maxX - 8) : (cancelRect.minX - 4)
        let lineHeight: CGFloat = 16
        let y = rect.minY + ((rect.height - lineHeight) / 2).rounded()
        return NSRect(x: leftX, y: y, width: max(0, rightX - leftX), height: lineHeight)
    }

    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        centeredTextRect(for: rect)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        centeredTextRect(for: rect)
    }

    override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        let base = super.searchButtonRect(forBounds: rect)
        let width = min(base.width, 20)
        return NSRect(
            x: rect.minX + 8,
            y: rect.minY + ((rect.height - base.height) / 2).rounded(),
            width: width,
            height: base.height
        )
    }

    override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        let base = super.cancelButtonRect(forBounds: rect)
        return NSRect(
            x: rect.maxX - base.width - 6,
            y: rect.minY + ((rect.height - base.height) / 2).rounded(),
            width: base.width,
            height: base.height
        )
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let dark = controlView.isDarkAppearance
        let isFocused = (controlView.window?.firstResponder as? NSTextView)?.delegate === controlView
        let rect = cellFrame.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)

        let fill = dark
            ? NSColor.white.withAlphaComponent(isFocused ? 0.10 : 0.07)
            : NSColor.black.withAlphaComponent(isFocused ? 0.07 : 0.05)
        fill.setFill()
        path.fill()

        drawInterior(withFrame: cellFrame, in: controlView)
    }
}

final class MenuBarSearchField: NSSearchField {
    override class var cellClass: AnyClass? {
        get { GlassSearchFieldCell.self }
        set {}
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        placeholderString = ""
        focusRingType = .none
        drawsBackground = false
        isBezeled = true
        controlSize = .regular
        font = .systemFont(ofSize: 12.5)
        sendsSearchStringImmediately = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        needsDisplay = true
        return became
    }
}
