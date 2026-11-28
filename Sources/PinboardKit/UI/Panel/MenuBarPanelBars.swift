import AppKit

/// Shared actions in the menu bar panel's fixed top strip.
enum MenuBarUtilityAction {
    case paste, history, settings, quit
}

/// Narrow window seam allowing the panel toolbar to mark an attached popup menu
/// without referencing concrete floating-panel window types in `App/`.
protocol MenuBarAttachedMenuHosting: AnyObject {
    var isPresentingAttachedMenu: Bool { get set }
}

/// Header: `[Pins 3 | History]  ·····  [＋ Pin] [⚙︎]`.
final class MenuBarPanelToolbar: NSView {
    static let barHeight: CGFloat = 28

    let pinsButton = PanelTabButton("Pins")
    let historyButton = PanelTabButton("History")
    let pasteButton = PanelPrimaryButton("Pin Clipboard", label: "Pin", symbol: "plus")
    let menuButton = PanelIconButton("App Menu", symbol: "gearshape")
    let appMenu = NSMenu(title: "Pinboard")
    let navCapsule = PanelCapsuleView()

    private let bottomHairline = NSView()
    private let showingHistory: Bool

    var showsBottomSeparator = false {
        didSet { bottomHairline.isHidden = !showsBottomSeparator }
    }

    var pinCount = 0 {
        didSet {
            guard pinCount != oldValue else { return }
            pinsButton.badge = pinCount > 0 ? "\(pinCount)" : nil
            pinsButton.setAccessibilityLabel(pinCount > 0 ? "Pins, \(pinCount) open" : "Pins")
            needsLayout = true
        }
    }

    var onPins: (() -> Void)?
    var onHistory: (() -> Void)?
    var onPaste: (() -> Void)?
    var onSettings: (() -> Void)?
    var onQuit: (() -> Void)?

    init(showingHistory: Bool) {
        self.showingHistory = showingHistory
        super.init(frame: .zero)
        syncNavigationState()

        menuButton.toolTip = "Settings & Quit"
        menuButton.setAccessibilityLabel("Settings and Quit")
        refreshShortcutHint()

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(settings), keyEquivalent: ",")
        settingsItem.identifier = NSUserInterfaceItemIdentifier("Settings")
        settingsItem.target = self
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Pinboard", action: #selector(quit), keyEquivalent: "q")
        quitItem.identifier = NSUserInterfaceItemIdentifier("Quit")
        quitItem.target = self
        quitItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        appMenu.addItem(quitItem)

        bottomHairline.wantsLayer = true
        bottomHairline.isHidden = true

        [navCapsule, pasteButton, menuButton, bottomHairline].forEach { addSubview($0) }
        for (button, action) in [(pinsButton, #selector(pins)), (historyButton, #selector(history))] {
            button.target = self
            button.action = action
            navCapsule.addSubview(button)
        }
        pasteButton.target = self
        pasteButton.action = #selector(paste)
        menuButton.target = self
        menuButton.action = #selector(openAppMenu(_:))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var isFlipped: Bool { true }

    func refreshShortcutHint() {
        let hint = MenuBarPanelToolbar.shortcutDisplay.map { "Pin Clipboard (\($0))" } ?? "Pin Clipboard"
        pasteButton.toolTip = hint
    }

    static var shortcutDisplay: String? {
        Preferences.shared.hotkeyShortcut?.displayString
    }

    private func syncNavigationState() {
        pinsButton.state = showingHistory ? .off : .on
        historyButton.state = showingHistory ? .on : .off
    }

    func clearHoverStates() {
        pinsButton.clearHover()
        historyButton.clearHover()
        pasteButton.clearHover()
        menuButton.clearHover()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
        navCapsule.needsDisplay = true
    }

    override func layout() {
        super.layout()
        bottomHairline.layer?.backgroundColor = NSColor.labelColor
            .withAlphaComponent(isDarkAppearance ? 0.12 : 0.09).cgColor

        let height = Self.barHeight
        let pinsWidth = pinsButton.intrinsicContentSize.width
        let historyWidth = historyButton.intrinsicContentSize.width
        navCapsule.frame = NSRect(x: 0, y: 0, width: pinsWidth + historyWidth + 4, height: height)
        pinsButton.frame = NSRect(x: 2, y: 2, width: pinsWidth, height: height - 4)
        historyButton.frame = NSRect(x: 2 + pinsWidth, y: 2, width: historyWidth, height: height - 4)

        menuButton.frame = NSRect(x: bounds.width - 26, y: 1, width: 26, height: 26)
        let primaryWidth = pasteButton.intrinsicContentSize.width
        pasteButton.frame = NSRect(x: menuButton.frame.minX - 6 - primaryWidth, y: 1, width: primaryWidth, height: 26)
        bottomHairline.frame = NSRect(x: -10, y: bounds.height - 0.5, width: bounds.width + 20, height: 0.5)
    }

    @objc private func pins() { syncNavigationState(); onPins?() }
    @objc private func history() { syncNavigationState(); onHistory?() }
    @objc private func paste() { onPaste?() }
    @objc private func settings() { onSettings?() }
    @objc private func quit() { onQuit?() }

    @objc private func openAppMenu(_ sender: NSButton) {
        let host = window as? MenuBarAttachedMenuHosting
        host?.isPresentingAttachedMenu = true
        defer {
            host?.isPresentingAttachedMenu = false
            menuButton.clearHover()
        }
        appMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }
}

/// Bottom action bar: a plain-language status on the left, contextual actions on the right.
final class MenuBarPanelFooter: NSView {
    static let barHeight: CGFloat = 38

    private var actions: [NSButton] = []
    let statusLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        return label
    }()

    var leadingView: NSView? {
        didSet {
            guard leadingView !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let view = leadingView { addSubview(view) }
            needsLayout = true
        }
    }

    var isDangerConfirmation = false {
        didSet {
            guard isDangerConfirmation != oldValue else { return }
            statusLabel.textColor = isDangerConfirmation ? .systemRed : .secondaryLabelColor
            needsDisplay = true
        }
    }

    func setStatus(_ text: String?) {
        if let text {
            statusLabel.stringValue = text
            statusLabel.setAccessibilityLabel(text)
            leadingView = statusLabel
        } else if leadingView === statusLabel {
            leadingView = nil
        }
        needsLayout = true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var isFlipped: Bool { true }

    func setActions(_ buttons: [NSButton]) {
        if actions != buttons {
            actions.forEach { $0.removeFromSuperview() }
            actions = buttons
            buttons.forEach { addSubview($0) }
        }
        needsLayout = true
        needsDisplay = true
    }

    func clearHoverStates() {
        actions.compactMap { $0 as? PanelIconButton }.forEach { $0.clearHover() }
        (leadingView as? PanelIconButton)?.clearHover()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = isDarkAppearance
        if isDangerConfirmation {
            NSColor.systemRed.withAlphaComponent(dark ? 0.16 : 0.09).setFill()
            bounds.fill()
            NSColor.systemRed.withAlphaComponent(dark ? 0.36 : 0.24).setFill()
        } else {
            NSColor.labelColor.withAlphaComponent(dark ? 0.035 : 0.025).setFill()
            bounds.fill()
            NSColor.labelColor.withAlphaComponent(dark ? 0.12 : 0.09).setFill()
        }
        NSRect(x: 0, y: 0, width: bounds.width, height: 0.5).fill()
    }

    override func layout() {
        super.layout()
        let verticalY = ((bounds.height - 26) / 2).rounded()

        var rightX = bounds.width - 8
        for (index, button) in actions.enumerated().reversed() {
            rightX -= 26
            button.frame = NSRect(x: rightX, y: verticalY, width: 26, height: 26)
            if index > 0 { rightX -= 2 }
        }

        if let leading = leadingView {
            if let label = leading as? NSTextField {
                let size = label.cell?.cellSize ?? label.intrinsicContentSize
                let maxWidth = max(0, rightX - 14 - 8)
                label.frame = NSRect(x: 14, y: ((bounds.height - size.height) / 2).rounded(),
                                     width: min(ceil(size.width) + 2, maxWidth), height: ceil(size.height))
            } else {
                leading.frame = NSRect(x: 8, y: verticalY, width: 26, height: 26)
            }
        }
    }
}

/// Transparent vibrancy-aware page root view for menu bar panel pages.
final class MenuBarPanelRootView: NSView {
    var onLayout: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onAppearanceChange: (() -> Void)?
    var onKeyEquivalent: ((NSEvent) -> Bool)?
    var onPointerExit: (() -> Void)?
    private var rootTracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rootTracking = installHoverTrackingArea(replacing: rootTracking)
    }

    override func mouseExited(with event: NSEvent) {
        onPointerExit?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard window == nil else { return }
        let fill = isDarkAppearance
            ? NSColor(srgbRed: 0.12, green: 0.125, blue: 0.138, alpha: 1.0)
            : NSColor(calibratedWhite: 0.96, alpha: 1.0)
        fill.setFill()
        dirtyRect.fill()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyEquivalent?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if onKeyEquivalent?(event) == true { return }
        interpretKeyEvents([event])
    }

    override func cancelOperation(_ sender: Any?) { onDismiss?() }
    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(sender) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(sender) }
    override func layout() { super.layout(); onLayout?() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        onAppearanceChange?()
    }
}
