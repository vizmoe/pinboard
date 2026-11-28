import AppKit

/// Reusable font family picker + editable point-size combo box (with optional
/// stepper) shared by rich-text and annotation toolbars.
final class FontControlsView: NSStackView, NSComboBoxDelegate {
    let familyPopUp = FirstMousePopUpButton(frame: .zero, pullsDown: false)
    let sizeCombo = FirstMouseComboBox()
    let sizeStepper: FirstMouseStepper?

    var onFamilyChange: ((String) -> Void)?
    var onSizeChange: ((CGFloat) -> Void)?

    private let minSize: CGFloat
    private let maxSize: CGFloat
    private var isSyncing = false

    init(
        familyWidth: CGFloat,
        sizeWidth: CGFloat,
        presetSizes: [Int],
        minSize: CGFloat,
        maxSize: CGFloat,
        showsStepper: Bool = false,
        familyToolTip: String = "Font",
        sizeToolTip: String = "Font Size"
    ) {
        self.minSize = minSize
        self.maxSize = maxSize
        self.sizeStepper = showsStepper ? FirstMouseStepper() : nil
        super.init(frame: .zero)

        orientation = .horizontal
        alignment = .centerY
        distribution = .fill
        spacing = 4
        setHuggingPriority(.required, for: .horizontal)

        familyPopUp.addItems(withTitles: NSFontManager.shared.availableFontFamilies)
        familyPopUp.target = self
        familyPopUp.action = #selector(familyChanged)
        familyPopUp.controlSize = .small
        familyPopUp.font = .systemFont(ofSize: 11)
        familyPopUp.toolTip = familyToolTip
        familyPopUp.translatesAutoresizingMaskIntoConstraints = false
        familyPopUp.widthAnchor.constraint(equalToConstant: familyWidth).isActive = true
        addArrangedSubview(familyPopUp)

        sizeCombo.addItems(withObjectValues: presetSizes)
        sizeCombo.isEditable = true
        sizeCombo.completes = false
        sizeCombo.delegate = self
        sizeCombo.target = self
        sizeCombo.action = #selector(sizeChanged)
        sizeCombo.controlSize = .small
        sizeCombo.font = .systemFont(ofSize: 11)
        sizeCombo.toolTip = sizeToolTip
        sizeCombo.translatesAutoresizingMaskIntoConstraints = false
        sizeCombo.widthAnchor.constraint(equalToConstant: sizeWidth).isActive = true
        addArrangedSubview(sizeCombo)

        if let stepper = sizeStepper {
            stepper.minValue = Double(minSize)
            stepper.maxValue = Double(maxSize)
            stepper.increment = 2
            stepper.valueWraps = false
            stepper.controlSize = .small
            stepper.target = self
            stepper.action = #selector(sizeStepped)
            stepper.toolTip = "Adjust Text Size"
            stepper.translatesAutoresizingMaskIntoConstraints = false
            addArrangedSubview(stepper)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    var selectedFamilyTitle: String? { familyPopUp.titleOfSelectedItem }

    func sync(family: String, size: CGFloat) {
        isSyncing = true
        defer { isSyncing = false }

        familyPopUp.selectItem(withTitle: family)
        if familyPopUp.selectedItem == nil {
            familyPopUp.selectItem(withTitle: TextDefaults.font.familyName ?? "PingFang SC")
        }
        sizeCombo.stringValue = Self.formattedSize(size)
        sizeStepper?.doubleValue = Double(size)
    }

    static func formattedSize(_ size: CGFloat) -> String {
        size == size.rounded() ? String(Int(size)) : String(format: "%.1f", size)
    }

    @objc private func familyChanged() {
        guard !isSyncing, let family = familyPopUp.titleOfSelectedItem else { return }
        onFamilyChange?(family)
    }

    @objc private func sizeChanged() {
        guard !isSyncing else { return }
        let raw = sizeCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = CGFloat(Double(raw) ?? sizeCombo.doubleValue)
        guard parsed >= minSize, parsed <= maxSize else {
            onSizeChange?(-1)
            return
        }
        onSizeChange?(parsed)
    }

    @objc private func sizeStepped() {
        guard !isSyncing, let stepper = sizeStepper else { return }
        let value = CGFloat(stepper.doubleValue.rounded())
        guard value >= minSize, value <= maxSize else { return }
        onSizeChange?(value)
    }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        guard !isSyncing else { return }
        if let selected = sizeCombo.objectValueOfSelectedItem as? NSNumber {
            let value = CGFloat(selected.doubleValue)
            if value >= minSize, value <= maxSize {
                onSizeChange?(value)
                return
            }
        }
        DispatchQueue.main.async { [weak self] in self?.sizeChanged() }
    }
}
