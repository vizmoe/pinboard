import AppKit

/// Floating two-row tool strip attached to an image pin while editing.
final class AnnotationToolbar: AttachedToolbar {
    private var toolButtons: [AnnotationTool: NSButton] = [:]
    private let colorSwatch = ColorSwatchButton(tooltip: "Color")
    private let widthSlider = AnnotationWidthSlider()
    private var undoButton: NSButton?
    private var redoButton: NSButton?
    private var deleteButton: NSButton?

    private let properties = NSStackView()
    private let redactionModeControl = FirstMouseSegmentedControl()
    private let redactionShapeControl = FirstMouseSegmentedControl()
    let autoRedactButton = FirstMouseButton()
    private let spotlightShapeControl = FirstMouseSegmentedControl()
    private let highlightModeControl = FirstMouseSegmentedControl()
    private let textStyleControl = FirstMouseSegmentedControl()
    private let fontControls = FontControlsView(
        familyWidth: 120,
        sizeWidth: 54,
        presetSizes: AnnotationToolbar.presetFontSizes,
        minSize: 6,
        maxSize: 400,
        showsStepper: true,
        familyToolTip: "Text Font",
        sizeToolTip: "Text Size"
    )

    private var preferredRedactionTool: AnnotationTool = .mosaic
    private var preferredRedactionStyle: AnnotationRedactionStyle = .mosaic

    private static let presetFontSizes: [Int] = [10, 12, 14, 16, 18, 20, 24, 28, 32, 36, 48, 64, 72, 96]
    private static let tools: [AnnotationTool] = [
        .select, .rectangle, .ellipse, .arrow, .line, .freehand,
        .text, .counter, .highlight, .mosaic, .spotlight, .crop
    ]

    private weak var canvas: AnnotationCanvasView?
    private weak var pin: ImagePinView?
    private var autoRedactController: AutoRedactPopoverController?

    init(canvas: AnnotationCanvasView, pin: ImagePinView) {
        self.canvas = canvas
        self.pin = pin
        super.init(orientation: .vertical)
        self.autoRedactController = AutoRedactPopoverController(canvas: canvas, pin: pin, toolbar: self)
        canvas.onSelectionChange = { [weak self] in self?.syncSelection() }
        buildItems()
        finalizeLayout()
        NotificationCenter.default.addObserver(
            self, selector: #selector(undoGroupClosed),
            name: .NSUndoManagerDidCloseUndoGroup, object: canvas.store.undoManager
        )
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func configureSegmented(
        _ control: NSSegmentedControl,
        segments: [(symbol: String, label: String, tooltip: String)],
        action: Selector
    ) {
        control.segmentCount = segments.count
        control.trackingMode = .selectOne
        control.controlSize = .small
        control.segmentStyle = .rounded
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        for (index, item) in segments.enumerated() {
            control.setImage(
                NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.label)?
                    .withSymbolConfiguration(iconConfig),
                forSegment: index
            )
            control.setToolTip(item.tooltip, forSegment: index)
            control.setWidth(28, forSegment: index)
        }
        control.selectedSegment = 0
        control.target = self
        control.action = action
        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.widthAnchor.constraint(equalToConstant: control.fittingSize.width).isActive = true
        control.isHidden = true
    }

    private func buildItems() {
        let toolsRow = NSStackView()
        toolsRow.orientation = .horizontal
        toolsRow.alignment = .centerY
        toolsRow.spacing = 3

        for (index, tool) in Self.tools.enumerated() {
            let tooltip = tool == .mosaic
                ? "Redact / Mosaic (M / B)"
                : "\(tool.localizedName) (\(tool.shortcut.uppercased()))"
            let button = makeButton(symbol: tool.symbol, tooltip: tooltip, action: #selector(selectTool(_:)))
            button.tag = index
            toolButtons[tool] = button
            toolsRow.addArrangedSubview(button)
        }
        toolsRow.addArrangedSubview(makeSeparator())

        let undo = makeButton(symbol: "arrow.uturn.backward", tooltip: "Undo (⌘Z)", action: #selector(undo))
        let redo = makeButton(symbol: "arrow.uturn.forward", tooltip: "Redo (⇧⌘Z)", action: #selector(redo))
        let delete = makeButton(symbol: "trash", tooltip: "Delete Selection", action: #selector(deleteSelection))
        undoButton = undo
        redoButton = redo
        deleteButton = delete
        [undo, redo, delete].forEach { toolsRow.addArrangedSubview($0) }
        toolsRow.addArrangedSubview(makeButton(
            symbol: "plus.square.on.square", tooltip: "Duplicate Selection (⌘D)", action: #selector(duplicate)
        ))
        toolsRow.addArrangedSubview(makeButton(
            symbol: "arrow.counterclockwise", tooltip: "Restore Original Image", action: #selector(resetAll)
        ))
        toolsRow.addArrangedSubview(makeSeparator())
        toolsRow.addArrangedSubview(makeButton(
            symbol: "checkmark.circle", tooltip: "Done Editing", action: #selector(finish)
        ))

        buildPropertiesRow()
        stack.addArrangedSubview(toolsRow)
        stack.addArrangedSubview(properties)
    }

    private func buildPropertiesRow() {
        configureSegmented(redactionModeControl, segments: [
            (AnnotationTool.mosaic.symbol, "Mosaic", "Mosaic (M)"),
            ("aqi.medium", "Secure Blur", "Secure Blur"),
            (AnnotationTool.blur.symbol, "Solid Fill", "Solid Fill (B)")
        ], action: #selector(redactionModeChanged))
        configureSegmented(redactionShapeControl, segments: [
            ("rectangle", "Rectangle", "Rectangle Redact"),
            ("scribble.variable", "Freehand", "Freehand Brush Redact")
        ], action: #selector(redactionShapeChanged))
        configureSegmented(spotlightShapeControl, segments: [
            ("rectangle", "Rectangle", "Rectangle Spotlight"),
            ("oval", "Ellipse", "Ellipse Spotlight")
        ], action: #selector(spotlightShapeChanged))
        configureSegmented(highlightModeControl, segments: [
            ("rectangle", "Rectangle", "Rectangle Highlight"),
            ("scribble.variable", "Freehand", "Freehand Highlight")
        ], action: #selector(highlightModeChanged))
        configureSegmented(textStyleControl, segments: [
            ("textformat", "Plain Text", "Plain Text"),
            ("a.square.fill", "Boxed Text", "Boxed Text"),
            ("a.square", "Outlined Text", "Outlined Text")
        ], action: #selector(textStyleChanged))

        colorSwatch.color = Preferences.shared.annotationColor
        colorSwatch.onColorChange = { [weak self] color in
            guard let self, let canvas = self.canvas else { return }
            if canvas.selectedAnnotation == nil { Preferences.shared.annotationColor = color }
            canvas.updateSelectedStyle { $0.colorHex = color.hexString }
        }

        fontControls.insertArrangedSubview(textStyleControl, at: 0)
        fontControls.isHidden = true
        fontControls.onFamilyChange = { [weak self] family in
            guard let self, let canvas = self.canvas else { return }
            canvas.updateSelectedStyle { $0.fontName = family }
            self.syncSelection()
            canvas.restoreKeyboardFocus()
        }
        fontControls.onSizeChange = { [weak self] value in
            self?.applyFontSize(value)
        }

        widthSlider.undoManagerForGesture = { [weak canvas] in
            guard let canvas else { return nil }
            canvas.commitTextEditor()
            return canvas.selectedAnnotation != nil ? canvas.store.undoManager : nil
        }
        widthSlider.minValue = 1
        widthSlider.maxValue = 16
        widthSlider.doubleValue = Preferences.shared.annotationLineWidth
        widthSlider.target = self
        widthSlider.action = #selector(widthChanged)
        widthSlider.isContinuous = true
        widthSlider.toolTip = "Line Width"
        widthSlider.translatesAutoresizingMaskIntoConstraints = false
        widthSlider.widthAnchor.constraint(equalToConstant: 70).isActive = true

        autoRedactButton.title = "Auto"
        autoRedactButton.bezelStyle = .regularSquare
        autoRedactButton.isBordered = false
        autoRedactButton.font = .systemFont(ofSize: 11, weight: .medium)
        autoRedactButton.imagePosition = .imageLeading
        autoRedactButton.image = NSImage(
            systemSymbolName: "sparkles",
            accessibilityDescription: "Auto Redact"
        )?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium))
        autoRedactButton.contentTintColor = .controlAccentColor
        autoRedactButton.wantsLayer = true
        autoRedactButton.layer?.cornerRadius = 5
        autoRedactButton.layer?.cornerCurve = .continuous
        autoRedactButton.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        autoRedactButton.toolTip = "Auto Redact (QR, Barcodes, Names, Emails, Codes, Text)"
        autoRedactButton.target = self
        autoRedactButton.action = #selector(toggleAutoRedact)
        autoRedactButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            autoRedactButton.widthAnchor.constraint(equalToConstant: 56),
            autoRedactButton.heightAnchor.constraint(equalToConstant: 20)
        ])
        autoRedactButton.isHidden = true

        properties.orientation = .horizontal
        properties.alignment = .centerY
        properties.distribution = .fill
        properties.spacing = 6
        properties.setHuggingPriority(.required, for: .horizontal)
        properties.addArrangedSubview(redactionModeControl)
        properties.addArrangedSubview(redactionShapeControl)
        properties.addArrangedSubview(spotlightShapeControl)
        properties.addArrangedSubview(highlightModeControl)
        properties.addArrangedSubview(colorSwatch)
        properties.addArrangedSubview(fontControls)
        properties.addArrangedSubview(widthSlider)
        properties.addArrangedSubview(autoRedactButton)
    }

    @objc private func undoGroupClosed() { syncSelection() }

    override func show(attachedTo parent: NSWindow) {
        super.show(attachedTo: parent)
        syncSelection()
    }

    override func hide() {
        colorSwatch.stopPicking()
        autoRedactController?.dismiss()
        super.hide()
    }

    func syncSelection() {
        guard let canvas else { return }

        if canvas.tool.isRedaction {
            preferredRedactionTool = canvas.tool
            preferredRedactionStyle = canvas.style.redactionStyle ?? (canvas.tool == .blur ? .solid : .mosaic)
        }
        for (tool, button) in toolButtons {
            let active = tool == canvas.tool || (tool == .mosaic && canvas.tool.isRedaction)
            button.contentTintColor = active ? .controlAccentColor : .labelColor
        }

        let state = AnnotationToolbarState.compute(
            tool: canvas.tool,
            activeAnnotation: canvas.activeAnnotation,
            defaultStyle: canvas.style,
            canUndo: canvas.store.undoManager.canUndo,
            canRedo: canvas.store.undoManager.canRedo,
            hasSelection: canvas.selectedAnnotation != nil
        )

        colorSwatch.setColorSilently(state.effectiveStyle.color)
        widthSlider.doubleValue = Double(state.effectiveStyle.lineWidth)
        properties.isHidden = state.isPropertiesHidden

        redactionModeControl.isHidden = state.isRedactionControlHidden
        if !state.isRedactionControlHidden { redactionModeControl.selectedSegment = state.redactionSegment }
        redactionShapeControl.isHidden = state.isRedactionShapeControlHidden
        if !state.isRedactionShapeControlHidden { redactionShapeControl.selectedSegment = state.redactionShapeSegment }
        autoRedactButton.isHidden = state.isAutoRedactButtonHidden
        if state.isAutoRedactButtonHidden { autoRedactController?.dismiss() }
        spotlightShapeControl.isHidden = state.isSpotlightControlHidden
        if !state.isSpotlightControlHidden { spotlightShapeControl.selectedSegment = state.spotlightSegment }
        highlightModeControl.isHidden = state.isHighlightControlHidden
        if !state.isHighlightControlHidden { highlightModeControl.selectedSegment = state.highlightSegment }
        textStyleControl.isHidden = state.isTextStyleControlHidden
        if !state.isTextStyleControlHidden { textStyleControl.selectedSegment = state.textStyleSegment }

        colorSwatch.isHidden = state.isColorSwatchHidden
        fontControls.isHidden = state.isFontControlsHidden
        fontControls.familyPopUp.isHidden = state.isFontFamilyHidden
        widthSlider.isHidden = state.isWidthSliderHidden
        widthSlider.toolTip = state.widthSliderToolTip

        fontControls.sync(
            family: TextDefaults.displayFontFamily(named: state.effectiveStyle.fontName),
            size: state.effectiveStyle.fontSize
        )
        undoButton?.isEnabled = state.canUndo
        redoButton?.isEnabled = state.canRedo
        deleteButton?.isEnabled = state.canDelete

        panel.contentView?.layoutSubtreeIfNeeded()
        panel.setContentSize(panel.contentView?.fittingSize ?? panel.frame.size)
        reposition()
    }

    // MARK: - Actions

    @objc private func selectTool(_ sender: NSButton) {
        guard Self.tools.indices.contains(sender.tag), let canvas else { return }
        let chosen = Self.tools[sender.tag]
        if chosen == .mosaic {
            canvas.style.redactionStyle = preferredRedactionStyle
            canvas.tool = preferredRedactionTool
        } else {
            canvas.tool = chosen
        }
        syncSelection()
    }

    @objc private func redactionModeChanged() {
        let styleChoice: AnnotationRedactionStyle
        switch redactionModeControl.selectedSegment {
        case 1: styleChoice = .blur
        case 2: styleChoice = .solid
        default: styleChoice = .mosaic
        }
        applyRedactionStyle(styleChoice)
    }

    func applyRedactionStyle(_ styleChoice: AnnotationRedactionStyle) {
        guard let canvas else { return }
        canvas.commitTextEditor()
        let toolChoice: AnnotationTool = styleChoice == .solid ? .blur : .mosaic
        preferredRedactionStyle = styleChoice
        preferredRedactionTool = toolChoice
        canvas.style.redactionStyle = styleChoice
        if var selected = canvas.selectedAnnotation, selected.tool.isRedaction {
            selected.tool = toolChoice
            selected.style.redactionStyle = styleChoice
            canvas.store.update(selected, actionName: "Change Redaction Style")
        } else {
            canvas.tool = toolChoice
        }
        syncSelection()
    }

    func openAutoRedact() {
        syncSelection()
        autoRedactController?.show(relativeTo: autoRedactButton)
    }

    @objc private func toggleAutoRedact() {
        autoRedactController?.toggle(relativeTo: autoRedactButton)
    }

    @objc private func redactionShapeChanged() {
        guard let canvas else { return }
        canvas.commitTextEditor()
        let shape: AnnotationRedactionShape = redactionShapeControl.selectedSegment == 1 ? .freehand : .rectangle
        canvas.style.redactionShape = shape
        if canvas.selectedAnnotation != nil {
            canvas.selectAnnotation(id: nil)
        }
        if !canvas.tool.isRedaction {
            canvas.style.redactionStyle = preferredRedactionStyle
            canvas.tool = preferredRedactionTool
        }
        syncSelection()
    }

    @objc private func spotlightShapeChanged() {
        let shape: AnnotationSpotlightShape = spotlightShapeControl.selectedSegment == 1 ? .ellipse : .rectangle
        canvas?.updateSelectedStyle { $0.spotlightShape = shape }
        syncSelection()
    }

    @objc private func highlightModeChanged() {
        let mode: AnnotationHighlightMode = highlightModeControl.selectedSegment == 1 ? .freehand : .rectangle
        canvas?.style.highlightMode = mode
        syncSelection()
    }

    @objc private func textStyleChanged() {
        let styleChoice: AnnotationTextStyle
        switch textStyleControl.selectedSegment {
        case 1: styleChoice = .box
        case 2: styleChoice = .outline
        default: styleChoice = .standard
        }
        canvas?.updateSelectedStyle { $0.textStyle = styleChoice }
        syncSelection()
    }

    @objc private func widthChanged() {
        guard let canvas else { return }
        let width = widthSlider.doubleValue
        canvas.commitTextEditor()
        if canvas.selectedAnnotation == nil { Preferences.shared.annotationLineWidth = width }
        canvas.updateSelectedStyle { $0.lineWidth = CGFloat(width) }
    }

    private func applyFontSize(_ value: CGFloat) {
        guard let canvas, value >= 6, value <= 400 else { return syncSelection() }
        if canvas.selectedAnnotation == nil {
            Preferences.shared.annotationFontSize = Double(value)
        }
        canvas.updateSelectedStyle { $0.fontSize = value }
        syncSelection()
        canvas.restoreKeyboardFocus()
    }

    @objc private func undo() { canvas?.commitTextEditor(); canvas?.store.undoManager.undo(); syncSelection() }
    @objc private func redo() { canvas?.store.undoManager.redo(); syncSelection() }
    @objc private func duplicate() { canvas?.duplicateSelection() }
    @objc private func deleteSelection() { canvas?.deleteSelection() }

    @objc private func resetAll() {
        if let pin {
            pin.restoreOriginalImage()
        } else {
            canvas?.commitTextEditor()
            canvas?.cancelCrop()
            canvas?.store.reset()
        }
    }

    @objc private func finish() { pin?.endEditing() }
}

/// Brackets a continuous slider drag into a single undo group when mutating
/// an active selection.
private final class AnnotationWidthSlider: NSSlider {
    var undoManagerForGesture: (() -> UndoManager?)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let manager = undoManagerForGesture?()
        manager?.beginUndoGrouping()
        defer { manager?.endUndoGrouping() }
        super.mouseDown(with: event)
    }
}
