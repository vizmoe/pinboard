import AppKit

/// Text view that doubles as the window's drag surface while not editing.
final class PinTextView: NSTextView {
    weak var pinView: TextPinView?

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        configure()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configure() {
        isRichText = true
        allowsUndo = true
        importsGraphics = true
        usesFontPanel = true
        usesRuler = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isContinuousSpellCheckingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        drawsBackground = false
        backgroundColor = .clear
        isVerticallyResizable = true
        isHorizontallyResizable = false
        minSize = NSSize(width: 0, height: 0)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        autoresizingMask = [.width]
        textContainer?.widthTracksTextView = true
        textContainer?.lineFragmentPadding = 0
    }

    func setReadOnlyMode() {
        isEditable = false
        isSelectable = false
    }

    func setEditableMode() {
        isEditable = true
        isSelectable = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var acceptsFirstResponder: Bool { isEditable }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return super.mouseDown(with: event) }
        if event.clickCount == 2, !isEditable {
            pinView?.pinController?.copyAndClose()
            return
        }
        if event.modifierFlags.contains(.command) || !isEditable {
            WindowInteraction.move(window: window, dragCursor: .closedHand, endCursor: .openHand)
            pinView?.pinController?.noteFrameMoved()
            return
        }
        super.mouseDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        pinView?.endEditing()
        pinView?.pinController?.refreshChrome()
    }

    override func paste(_ sender: Any?) {
        if !pasteHTMLFromPasteboard(.general) {
            super.paste(sender)
            concretizeFontsAfterPaste()
            pinView?.formatToolbar?.syncFromSelection()
        }
    }

    @discardableResult
    func pasteHTMLFromPasteboard(_ pasteboard: NSPasteboard) -> Bool {
        guard isRichText,
              let imported = pinView?.readHTMLPaste?(pasteboard),
              let storage = textStorage else {
            return false
        }
        let targetRange = selectedRange()
        guard shouldChangeText(in: targetRange, replacementString: imported.string) else {
            return true
        }
        storage.beginEditing()
        storage.replaceCharacters(in: targetRange, with: imported)
        storage.endEditing()
        didChangeText()
        let caret = NSRange(location: targetRange.location + imported.length, length: 0)
        setSelectedRange(caret)
        concretizeFontsAfterPaste()
        pinView?.resolveDeferredImages()
        pinView?.formatToolbar?.syncFromSelection()
        return true
    }

    private func concretizeFontsAfterPaste() {
        guard isRichText, let storage = textStorage, storage.length > 0 else { return }
        let fullRange = NSRange(location: 0, length: storage.length)
        var replacements: [(NSRange, NSFont)] = []
        storage.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
            if let font = value as? NSFont {
                let concrete = TextDefaults.concreteFont(for: font)
                if concrete !== font {
                    replacements.append((range, concrete))
                }
            }
        }
        if !replacements.isEmpty, shouldChangeText(in: fullRange, replacementString: nil) {
            storage.beginEditing()
            for (range, concrete) in replacements {
                storage.addAttribute(.font, value: concrete, range: range)
            }
            storage.endEditing()
            didChangeText()
        }
        if let font = typingAttributes[.font] as? NSFont {
            typingAttributes[.font] = TextDefaults.concreteFont(for: font)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let controller = pinView?.pinController else { return super.menu(for: event) }
        guard isEditable else { return controller.makeContextMenu() }
        let menu = super.menu(for: event) ?? NSMenu()
        menu.addItem(.separator())
        if let pinView {
            pinView.contextMenuItems().forEach { menu.addItem($0) }
            if let saveItem = pinView.saveContextMenuItem() {
                menu.addItem(saveItem)
            }
            menu.addItem(.separator())
        }
        controller.appendPinItems(to: menu, includingContentItems: false)
        return menu
    }
}
