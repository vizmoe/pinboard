import AppKit

/// Interactive annotation layer stacked on top of an image pin.
///
/// All geometry is stored in image pixel coordinates; `CanvasTransform` maps
/// view points to pixels so annotations track every window size and export 1:1.
final class AnnotationCanvasView: NSView {
    weak var imagePin: ImagePinView?
    let store: AnnotationStore
    let imageSize: CGSize
    var effects: ImageEffects?

    enum EditSession {
        case idle
        case draggingShape(draft: Annotation, replacingID: UUID?)
        case editingText(field: NSTextField, annotation: Annotation, isExisting: Bool)
        case cropping(rect: CGRect)
    }

    var tool: AnnotationTool = .select {
        willSet { if newValue != tool { commitTextEditor() } }
        didSet {
            if tool != .select, selectedAnnotation?.tool != tool { selectedID = nil }
            if tool != .crop, case .cropping = nonTextSession { nonTextSession = .idle }
            needsDisplay = true
            onSelectionChange?()
        }
    }

    /// Style seeded onto newly drawn annotations. Decoupled from selected
    /// annotations so switching tools never clobbers a selected shape.
    var style: AnnotationStyle = .current()

    var isActive = false {
        didSet {
            if !isActive {
                selectedID = nil
                commitTextEditor()
                nonTextSession = .idle
                redactionPreviewRects = []
            }
            needsDisplay = true
        }
    }

    var redactionPreviewRects: [CGRect] = [] {
        didSet { needsDisplay = true }
    }

    private(set) var selectedID: UUID? {
        didSet { onSelectionChange?() }
    }
    var onSelectionChange: (() -> Void)?

    private let textEditorController = AnnotationTextEditorController()
    private var nonTextSession: EditSession = .idle

    func setNonTextSession(_ session: EditSession) {
        nonTextSession = session
    }

    var editSession: EditSession {
        if let session = textEditorController.session {
            return .editingText(field: session.field, annotation: session.annotation, isExisting: session.isExisting)
        }
        return nonTextSession
    }

    var activeDraft: Annotation? {
        if case .draggingShape(let draft, _) = nonTextSession { return draft }
        return nil
    }

    private var suppressedID: UUID? {
        if let textSuppressed = textEditorController.suppressedID { return textSuppressed }
        if case .draggingShape(_, let replacingID) = nonTextSession { return replacingID }
        return nil
    }

    var cropDraft: CGRect? {
        get {
            if case .cropping(let rect) = nonTextSession { return rect }
            return nil
        }
        set {
            if let rect = newValue {
                commitTextEditor()
                nonTextSession = .cropping(rect: rect)
            } else if case .cropping = nonTextSession {
                nonTextSession = .idle
            }
        }
    }

    var hasUncommittedDraft: Bool {
        if textEditorController.isEditing { return true }
        if case .idle = nonTextSession { return false }
        return true
    }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { isActive }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(store: AnnotationStore, imageSize: CGSize, effects: ImageEffects?) {
        self.store = store
        self.imageSize = imageSize
        self.effects = effects
        super.init(frame: .zero)
        textEditorController.onTextChange = { [weak self] in
            guard let self else { return }
            self.textEditorController.refreshAppearance(transform: self.transform)
        }
        textEditorController.onCommitRequest = { [weak self] in
            self?.commitTextEditor()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isActive ? super.hitTest(point) : nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        textEditorController.refreshAppearance(transform: transform)
    }

    // MARK: - Coordinate mapping

    var sourceRect: CGRect { store.cropRect ?? CGRect(origin: .zero, size: imageSize) }
    var transform: CanvasTransform { CanvasTransform(sourceRect: sourceRect, bounds: bounds) }

    func imagePoint(from viewPoint: NSPoint) -> CGPoint { transform.imagePoint(from: viewPoint) }
    func viewPoint(from imagePoint: CGPoint) -> NSPoint { transform.viewPoint(from: imagePoint) }
    func viewRect(from imageRect: CGRect) -> NSRect { transform.viewRect(from: imageRect) }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }
        let currentTransform = transform
        context.saveGraphicsState()
        context.cgContext.scaleBy(x: currentTransform.scaleX, y: currentTransform.scaleY)
        context.cgContext.translateBy(x: -sourceRect.minX, y: -sourceRect.minY)
        var visible = store.annotations.filter { $0.id != suppressedID }
        if let activeDraft { visible.append(activeDraft) }
        AnnotationRenderer.draw(visible, imageSize: imageSize, effects: effects, in: context)
        context.restoreGraphicsState()

        guard isActive else { return }
        drawSelectionOverlay()
        drawCropOverlay()
        drawRedactionPreviewOverlay()
    }

    // MARK: - Mouse dispatch

    override func mouseDown(with event: NSEvent) {
        guard isActive, let window else { return }
        let committedActiveText = textEditorController.hasNonEmptyDraftText
        commitTextEditor()
        window.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)

        if let selected = selectedAnnotation, let handle = handleIndex(at: point, for: selected) {
            runResizeLoop(for: selected, handle: handle)
            return
        }
        switch tool {
        case .select:
            if let hit = topmostAnnotation(at: imagePoint(from: point)) {
                selectedID = hit.id
                needsDisplay = true
                if event.clickCount >= 2, hit.tool == .text {
                    beginTextEditing(for: hit)
                } else {
                    runMoveLoop(for: hit, from: point)
                }
            } else {
                selectedID = nil
                needsDisplay = true
                WindowInteraction.move(window: window, dragCursor: .closedHand, endCursor: .openHand)
            }
        case .crop:
            runCropLoop(from: point)
        case .text:
            if let hit = topmostAnnotation(at: imagePoint(from: point)), hit.tool == .text {
                selectedID = hit.id
                needsDisplay = true
                if event.clickCount >= 2 { beginTextEditing(for: hit) } else { runMoveLoop(for: hit, from: point) }
            } else if !committedActiveText {
                beginTextEditing(at: imagePoint(from: point))
            }
        case .counter:
            if let hit = topmostAnnotation(at: imagePoint(from: point)), hit.tool == .counter {
                selectedID = hit.id
                needsDisplay = true
                runMoveLoop(for: hit, from: point)
            } else {
                addCounter(at: imagePoint(from: point))
            }
        default:
            runDrawingLoop(from: point)
        }
    }

    private func topmostAnnotation(at point: CGPoint) -> Annotation? {
        store.annotations.reversed().first { $0.hitTest(point, textSizer: AnnotationRenderer.textSize) }
    }

    func visibleSelectionHandles(for annotation: Annotation) -> [(index: Int, point: CGPoint)] {
        let handles = AnnotationGeometry.selectionHandles(for: annotation)
        guard handles.count == 8 else {
            return handles.enumerated().map { ($0.offset, viewPoint(from: $0.element)) }
        }
        let viewBox = viewRect(from: annotation.rect)
        var visible: [(index: Int, point: CGPoint)] = (0..<4).map { ($0, viewPoint(from: handles[$0])) }
        if viewBox.width >= 24 {
            visible.append((4, viewPoint(from: handles[4])))
            visible.append((6, viewPoint(from: handles[6])))
        }
        if viewBox.height >= 24 {
            visible.append((5, viewPoint(from: handles[5])))
            visible.append((7, viewPoint(from: handles[7])))
        }
        return visible
    }

    private func handleIndex(at point: CGPoint, for annotation: Annotation) -> Int? {
        visibleSelectionHandles(for: annotation).first {
            hypot($0.point.x - point.x, $0.point.y - point.y) <= 7
        }?.index
    }

    // MARK: - Mutations, selection & keyboard

    func addCounter(at point: CGPoint) {
        let next = (store.annotations.filter { $0.tool == .counter }.compactMap { Int($0.text ?? "") }.max() ?? 0) + 1
        let annotation = Annotation(tool: .counter, points: [point], style: style, text: String(next))
        store.add(annotation)
        selectedID = annotation.id
        needsDisplay = true
    }

    func duplicateSelection() {
        commitTextEditor()
        guard var copy = selectedAnnotation else { return }
        copy.id = UUID()
        copy.translate(by: transform.imageOffset(fromViewOffset: CGVector(dx: 10, dy: -10)))
        store.add(copy)
        selectedID = copy.id
        needsDisplay = true
    }

    func moveSelection(by offset: CGVector) {
        guard var annotation = selectedAnnotation else { return }
        annotation.translate(by: transform.imageOffset(fromViewOffset: offset))
        store.update(annotation)
        needsDisplay = true
    }

    func reconcileSelection() {
        if let selectedID, store.annotation(with: selectedID) == nil { self.selectedID = nil }
    }

    func confirmCrop() {
        guard let rect = cropDraft, rect.width >= 8, rect.height >= 8 else { return }
        cropDraft = nil
        store.setCrop(rect)
        tool = .select
        imagePin?.annotationToolbar?.syncSelection()
    }

    func cancelCrop() {
        cropDraft = nil
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.modifierFlags.contains(.command), key == "d" { duplicateSelection(); return }
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let tool = AnnotationTool.allCases.first(where: { $0.shortcut == key }) {
            self.tool = tool
            return
        }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: moveSelection(by: CGVector(dx: -step, dy: 0))
        case 124: moveSelection(by: CGVector(dx: step, dy: 0))
        case 125: moveSelection(by: CGVector(dx: 0, dy: -step))
        case 126: moveSelection(by: CGVector(dx: 0, dy: step))
        case 36, 76:
            if tool == .crop { confirmCrop() } else { super.keyDown(with: event) }
        case 51, 117:
            deleteSelection()
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if cropDraft != nil { cancelCrop() }
        else if selectedID != nil { selectedID = nil; needsDisplay = true }
        else { imagePin?.endEditing() }
    }

    func deleteSelection() {
        commitTextEditor()
        guard let selectedID else { return }
        store.remove(id: selectedID)
        self.selectedID = nil
        needsDisplay = true
    }

    var selectedAnnotation: Annotation? { selectedID.flatMap { store.annotation(with: $0) } }
    var activeAnnotation: Annotation? { textEditorController.annotation ?? selectedAnnotation }
    var isEditingText: Bool { textEditorController.isEditing }
    var previewAnnotations: [Annotation] { textEditorController.previewAnnotations(over: store.annotations) }

    func selectAnnotation(id: UUID?) {
        selectedID = id
        needsDisplay = true
    }

    func applyBatchRedaction(
        rects: [CGRect],
        redactionStyle: AnnotationRedactionStyle,
        colorHex: String,
        lineWidth: CGFloat
    ) {
        commitTextEditor()
        redactionPreviewRects = []
        let toolChoice: AnnotationTool = redactionStyle == .solid ? .blur : .mosaic
        var batchStyle = style
        batchStyle.colorHex = colorHex
        batchStyle.lineWidth = lineWidth
        batchStyle.redactionStyle = redactionStyle
        batchStyle.redactionShape = .rectangle

        let created: [Annotation] = rects.compactMap { rect in
            guard rect.width > 3, rect.height > 3 else { return nil }
            return Annotation(
                tool: toolChoice,
                points: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)],
                style: batchStyle
            )
        }
        guard !created.isEmpty else { return }
        store.addBatch(created, actionName: "Auto Redact")
        selectedID = created.count == 1 ? created[0].id : nil
        needsDisplay = true
    }

    func updateSelectedStyle(_ mutate: (inout AnnotationStyle) -> Void) {
        if let updated = textEditorController.updateStyle(mutate, transform: transform) {
            if store.annotation(with: updated.id) != nil {
                store.update(updated, actionName: "Style Annotation")
            } else {
                mutate(&style)
            }
            needsDisplay = true
            onSelectionChange?()
            return
        }
        if let selectedID, var annotation = store.annotation(with: selectedID) {
            mutate(&annotation.style)
            store.update(annotation, actionName: "Style Annotation")
        } else {
            mutate(&style)
        }
    }

    func restoreKeyboardFocus() {
        guard let window else { return }
        if imagePin?.annotationToolbar?.panel.isKeyWindow == true { window.makeKey() }
        window.makeFirstResponder(textEditorController.field ?? self)
    }

    func beginTextEditing(at imageOrigin: CGPoint) {
        presentTextEditor(for: Annotation(tool: .text, points: [imageOrigin], style: style, text: ""), isNew: true)
    }

    func beginTextEditing(for annotation: Annotation) {
        presentTextEditor(for: annotation, isNew: false)
    }

    private func presentTextEditor(for annotation: Annotation, isNew: Bool) {
        commitTextEditor()
        selectedID = isNew ? nil : annotation.id
        let field = textEditorController.begin(annotation: annotation, isNew: isNew, in: self, transform: transform)
        needsDisplay = true
        imagePin?.pinController?.requestKeyboardFocus()
        window?.makeFirstResponder(field)
        onSelectionChange?()
    }

    func commitTextEditor() {
        guard textEditorController.isEditing else { return }
        if let committedID = textEditorController.commit(into: store) {
            selectedID = committedID
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
        onSelectionChange?()
    }

    func cursor(at point: NSPoint) -> NSCursor {
        guard isActive else { return .openHand }
        if let selected = selectedAnnotation, handleIndex(at: point, for: selected) != nil { return .crosshair }
        switch tool {
        case .select:
            return topmostAnnotation(at: imagePoint(from: point)) != nil ? .openHand : .arrow
        case .text:
            if let hit = topmostAnnotation(at: imagePoint(from: point)), hit.tool == .text { return .openHand }
            return .iBeam
        default:
            return .crosshair
        }
    }
}
