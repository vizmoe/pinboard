import AppKit

/// Rich text controls shown under a text pin while it is being edited.
/// Hidden otherwise, so an idle pin is just its glyphs.
final class TextFormatToolbar: AttachedToolbar {
    private weak var pin: TextPinView?

    private let fontControls = FontControlsView(
        familyWidth: 150,
        sizeWidth: 58,
        presetSizes: TextFormatter.commonFontSizes.map { Int($0) },
        minSize: 4,
        maxSize: 400
    )
    private let textColorSwatch = ColorSwatchButton(tooltip: "Text Color")
    private let backgroundColorSwatch = ColorSwatchButton(tooltip: "Background Color")
    private var styleButtons: [(trait: NSFontDescriptor.SymbolicTraits, button: NSButton)] = []
    private var attributeButtons: [(key: NSAttributedString.Key, button: NSButton)] = []

    private var formatter: TextFormatter? {
        pin.map { TextFormatter(textView: $0.editableTextView) }
    }

    init(pin: TextPinView) {
        self.pin = pin
        super.init()
        buildItems()
        finalizeLayout()
    }

    override func show(attachedTo parent: NSWindow) {
        super.show(attachedTo: parent)
        syncFromSelection()
    }

    override func hide() {
        textColorSwatch.stopPicking()
        backgroundColorSwatch.stopPicking()
        super.hide()
    }

    private func buildItems() {
        fontControls.onFamilyChange = { [weak self] family in
            self?.formatter?.setFontFamily(family)
            self?.restoreFocus()
        }
        fontControls.onSizeChange = { [weak self] value in
            guard let self else { return }
            guard value >= 4, value <= 400 else {
                self.syncFromSelection()
                return
            }
            self.formatter?.setFontSize(value)
            self.restoreFocus()
        }
        stack.addArrangedSubview(fontControls)
        stack.addArrangedSubview(makeSeparator())

        addStyleButton(symbol: "bold", tooltip: "Bold", trait: .bold, action: #selector(toggleBold))
        addStyleButton(symbol: "italic", tooltip: "Italic", trait: .italic, action: #selector(toggleItalic))
        addAttributeButton(
            symbol: "underline", tooltip: "Underline",
            key: .underlineStyle, action: #selector(toggleUnderline)
        )
        addAttributeButton(
            symbol: "strikethrough", tooltip: "Strikethrough",
            key: .strikethroughStyle, action: #selector(toggleStrikethrough)
        )

        stack.addArrangedSubview(makeSeparator())

        textColorSwatch.clearTitle = "Default"
        textColorSwatch.onColorChange = { [weak self] color in
            self?.formatter?.setAttribute(.foregroundColor, value: color)
        }
        textColorSwatch.onClear = { [weak self] in
            self?.formatter?.setAttribute(.foregroundColor, value: NSColor.labelColor)
            self?.textColorSwatch.color = .labelColor
        }
        stack.addArrangedSubview(textColorSwatch)

        backgroundColorSwatch.clearTitle = "None"
        backgroundColorSwatch.onColorChange = { [weak self] color in
            self?.formatter?.setAttribute(.backgroundColor, value: color.alphaComponent < 0.01 ? nil : color)
        }
        backgroundColorSwatch.onClear = { [weak self] in
            self?.formatter?.setAttribute(.backgroundColor, value: nil)
            self?.backgroundColorSwatch.color = .clear
        }
        stack.addArrangedSubview(backgroundColorSwatch)
        stack.addArrangedSubview(makeButton(
            symbol: "xmark.circle", tooltip: "Remove Background", action: #selector(removeBackground)
        ))

        stack.addArrangedSubview(makeSeparator())
        stack.addArrangedSubview(makeButton(
            symbol: "eraser", tooltip: "Clear Formatting", action: #selector(clearFormatting)
        ))
    }

    private func addStyleButton(
        symbol: String,
        tooltip: String,
        trait: NSFontDescriptor.SymbolicTraits,
        action: Selector
    ) {
        let button = makeButton(symbol: symbol, tooltip: tooltip, action: action)
        styleButtons.append((trait, button))
        stack.addArrangedSubview(button)
    }

    private func addAttributeButton(
        symbol: String,
        tooltip: String,
        key: NSAttributedString.Key,
        action: Selector
    ) {
        let button = makeButton(symbol: symbol, tooltip: tooltip, action: action)
        attributeButtons.append((key, button))
        stack.addArrangedSubview(button)
    }

    var selectedFontFamilyTitle: String? { fontControls.selectedFamilyTitle }

    func syncFromSelection() {
        guard let formatter, panel.isVisible else { return }

        let font = formatter.currentFont
        fontControls.sync(family: TextDefaults.displayFontFamily(for: font), size: font.pointSize)

        for entry in styleButtons {
            entry.button.contentTintColor = formatter.isTraitActive(entry.trait) ? .controlAccentColor : .labelColor
        }
        for entry in attributeButtons {
            entry.button.contentTintColor = formatter.isAttributeActive(entry.key) ? .controlAccentColor : .labelColor
        }

        textColorSwatch.setColorSilently(formatter.currentColor(.foregroundColor) ?? .labelColor)
        backgroundColorSwatch.setColorSilently(formatter.currentColor(.backgroundColor) ?? .clear)
    }

    private func restoreFocus() {
        pin?.resumeEditingFocus()
        syncFromSelection()
    }

    @objc private func toggleBold() {
        formatter?.toggleTrait(.bold)
        restoreFocus()
    }

    @objc private func toggleItalic() {
        formatter?.toggleTrait(.italic)
        restoreFocus()
    }

    @objc private func toggleUnderline() {
        formatter?.toggleAttribute(.underlineStyle)
        restoreFocus()
    }

    @objc private func toggleStrikethrough() {
        formatter?.toggleAttribute(.strikethroughStyle)
        restoreFocus()
    }

    @objc private func removeBackground() {
        formatter?.setAttribute(.backgroundColor, value: nil)
        backgroundColorSwatch.setColorSilently(.clear)
        restoreFocus()
    }

    @objc private func clearFormatting() {
        formatter?.clearFormatting()
        restoreFocus()
    }
}
