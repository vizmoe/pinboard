import AppKit

/// Popover content view for macOS Vision-based automatic sensitive-content detection
/// and batch redaction.
final class AutoRedactPopoverView: NSView {
    private static let solidColorPresets: [(name: String, color: NSColor)] = [
        ("Black", .black),
        ("White", .white),
        ("Gray", .systemGray),
        ("Red", .systemRed),
        ("Blue", .systemBlue),
        ("Green", .systemGreen)
    ]

    var onCategoryToggle: ((SmartRedactionCategory, Bool) -> Void)?
    var onStyleChange: ((AnnotationRedactionStyle) -> Void)?
    var onColorChange: ((NSColor) -> Void)?
    var onRescan: (() -> Void)?
    var onApply: (() -> Void)?

    private let statusLabel = NSTextField(labelWithString: "Scanning…")
    private let spinner = NSProgressIndicator()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let styleControl = NSSegmentedControl()
    private let colorRow = NSStackView()
    private let rescanButton = NSButton(title: "Rescan", target: nil, action: nil)
    private let applyButton = NSButton(title: "Redact", target: nil, action: nil)

    private var categoryRows: [SmartRedactionCategory: CategoryRow] = [:]
    private var colorSwatches: [PresetSwatch] = []

    private struct CategoryRow {
        let checkbox: NSButton
        let icon: NSImageView
        let titleLabel: NSTextField
        let countLabel: NSTextField
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func buildUI() {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor),
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: 248)
        ])

        root.addArrangedSubview(buildHeaderRow())
        for category in SmartRedactionCategory.allCases {
            root.addArrangedSubview(buildCategoryRow(for: category))
        }

        emptyLabel.font = .systemFont(ofSize: 11)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.isHidden = true
        emptyLabel.maximumNumberOfLines = 2
        root.addArrangedSubview(emptyLabel)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        root.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24).isActive = true

        root.addArrangedSubview(buildStyleRow())
        root.addArrangedSubview(buildColorRow())
        root.addArrangedSubview(buildFooterRow())
    }

    private func buildHeaderRow() -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Auto Redact")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        icon.contentTintColor = .controlAccentColor

        let title = NSTextField(labelWithString: "Auto Redact")
        title.font = .systemFont(ofSize: 12, weight: .semibold)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .right

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [icon, title, spacer, spinner, statusLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: 224).isActive = true
        return row
    }

    private func buildCategoryRow(for category: SmartRedactionCategory) -> NSView {
        let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(categoryCheckboxClicked(_:)))
        checkbox.controlSize = .small
        checkbox.tag = SmartRedactionCategory.allCases.firstIndex(of: category) ?? 0

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: category.symbol, accessibilityDescription: category.title)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15)
        ])

        let titleLabel = NSTextField(labelWithString: category.title)
        titleLabel.font = .systemFont(ofSize: 12)

        let countLabel = NSTextField(labelWithString: "–")
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [checkbox, icon, titleLabel, spacer, countLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: 224).isActive = true

        categoryRows[category] = CategoryRow(
            checkbox: checkbox,
            icon: icon,
            titleLabel: titleLabel,
            countLabel: countLabel
        )
        return row
    }

    private func buildStyleRow() -> NSView {
        let label = NSTextField(labelWithString: "Style")
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor

        styleControl.segmentCount = 3
        styleControl.trackingMode = .selectOne
        styleControl.controlSize = .small
        styleControl.segmentStyle = .rounded
        let items: [(String, String, String)] = [
            (AnnotationTool.mosaic.symbol, "Mosaic", "Mosaic"),
            ("aqi.medium", "Secure Blur", "Secure Blur"),
            (AnnotationTool.blur.symbol, "Solid Fill", "Solid Fill")
        ]
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        for (idx, item) in items.enumerated() {
            styleControl.setImage(
                NSImage(systemSymbolName: item.0, accessibilityDescription: item.1)?.withSymbolConfiguration(cfg),
                forSegment: idx
            )
            styleControl.setToolTip(item.2, forSegment: idx)
            styleControl.setWidth(32, forSegment: idx)
        }
        styleControl.target = self
        styleControl.action = #selector(styleSegmentChanged)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [label, spacer, styleControl])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: 224).isActive = true
        return row
    }

    private func buildColorRow() -> NSView {
        colorRow.orientation = .horizontal
        colorRow.alignment = .centerY
        colorRow.spacing = 5
        colorRow.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "Color")
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        colorRow.addArrangedSubview(label)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        colorRow.addArrangedSubview(spacer)

        for preset in Self.solidColorPresets {
            let swatch = PresetSwatch(color: preset.color, size: NSSize(width: 20, height: 18))
            swatch.toolTip = preset.name
            swatch.target = self
            swatch.action = #selector(colorSwatchClicked(_:))
            colorSwatches.append(swatch)
            colorRow.addArrangedSubview(swatch)
        }
        colorRow.widthAnchor.constraint(equalToConstant: 224).isActive = true
        colorRow.isHidden = true
        return colorRow
    }

    private func buildFooterRow() -> NSView {
        rescanButton.bezelStyle = .rounded
        rescanButton.controlSize = .small
        rescanButton.target = self
        rescanButton.action = #selector(rescanClicked)

        applyButton.bezelStyle = .rounded
        applyButton.controlSize = .small
        applyButton.keyEquivalent = "\r"
        applyButton.target = self
        applyButton.action = #selector(applyClicked)
        applyButton.isEnabled = false

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [rescanButton, spacer, applyButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: 224).isActive = true
        return row
    }

    // MARK: - State updates

    func showScanning(selectedCategories: Set<SmartRedactionCategory>) {
        spinner.startAnimation(nil)
        statusLabel.stringValue = "Scanning…"
        emptyLabel.isHidden = true
        rescanButton.isEnabled = false
        applyButton.isEnabled = false
        applyButton.title = "Redact"
        for (category, row) in categoryRows {
            row.checkbox.state = selectedCategories.contains(category) ? .on : .off
            row.checkbox.isEnabled = false
            row.countLabel.stringValue = "–"
            row.titleLabel.textColor = .secondaryLabelColor
        }
    }

    func showResult(
        _ result: SmartRedactionScanResult,
        selectedCategories: Set<SmartRedactionCategory>,
        coalescedCount: Int
    ) {
        spinner.stopAnimation(nil)
        rescanButton.isEnabled = true

        let totalUnique = result.coalescedRects(for: Set(SmartRedactionCategory.allCases)).count
        statusLabel.stringValue = totalUnique == 0 ? "No items" : "\(totalUnique) detected"

        for (category, row) in categoryRows {
            let count = result.count(for: category)
            row.countLabel.stringValue = "\(count)"
            row.checkbox.state = selectedCategories.contains(category) && count > 0 ? .on : .off
            row.checkbox.isEnabled = count > 0
            row.titleLabel.textColor = count > 0 ? .labelColor : .tertiaryLabelColor
            row.icon.contentTintColor = count > 0 ? .secondaryLabelColor : .tertiaryLabelColor
        }

        if result.isEmpty {
            emptyLabel.stringValue = "No QR codes, barcodes, or text detected. You can draw or brush regions manually."
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
        }

        applyButton.isEnabled = coalescedCount > 0
        if coalescedCount == 0 {
            applyButton.title = "Redact"
        } else if coalescedCount == 1 {
            applyButton.title = "Redact 1 Item"
        } else {
            applyButton.title = "Redact \(coalescedCount) Items"
        }
    }

    func showFailure(_ message: String) {
        spinner.stopAnimation(nil)
        rescanButton.isEnabled = true
        statusLabel.stringValue = "Unavailable"
        emptyLabel.stringValue = message
        emptyLabel.isHidden = false
        applyButton.isEnabled = false
        applyButton.title = "Redact"
    }

    func syncStyle(_ style: AnnotationRedactionStyle, color: NSColor) {
        switch style {
        case .mosaic: styleControl.selectedSegment = 0
        case .blur: styleControl.selectedSegment = 1
        case .solid: styleControl.selectedSegment = 2
        }
        colorRow.isHidden = style != .solid
        let srgb = color.usingColorSpace(.sRGB)
        for swatch in colorSwatches {
            swatch.isChosen = swatch.matches(srgb)
        }
    }

    // MARK: - Actions

    @objc private func categoryCheckboxClicked(_ sender: NSButton) {
        guard SmartRedactionCategory.allCases.indices.contains(sender.tag) else { return }
        onCategoryToggle?(SmartRedactionCategory.allCases[sender.tag], sender.state == .on)
    }

    @objc private func styleSegmentChanged() {
        let style: AnnotationRedactionStyle
        switch styleControl.selectedSegment {
        case 1: style = .blur
        case 2: style = .solid
        default: style = .mosaic
        }
        onStyleChange?(style)
    }

    @objc private func colorSwatchClicked(_ sender: PresetSwatch) {
        onColorChange?(sender.fill)
    }

    @objc private func rescanClicked() { onRescan?() }
    @objc private func applyClicked() { onApply?() }
}
