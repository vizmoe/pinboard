import AppKit

/// Non-destructive annotation state for one image pin: the original image is
/// never modified, only this list and the crop rectangle.
final class AnnotationStore {
    private(set) var annotations: [Annotation] = []
    private(set) var cropRect: CGRect?

    let undoManager = UndoManager()
    var onChange: (() -> Void)?

    private var inTransaction = false
    private var pendingChangeNotification = false

    var isEmpty: Bool { annotations.isEmpty && cropRect == nil }

    init() {
        // Edits happen inside modal mouse-tracking loops, where run loop
        // boundaries are unreliable; group explicitly so every edit is one undo step.
        undoManager.groupsByEvent = false
    }

    /// Wraps one user-visible edit in its own undo group and fires `onChange`
    /// only after `endUndoGrouping()` finishes, so observers see final undo state.
    private func transaction(_ body: () -> Void) {
        let wasInTransaction = inTransaction
        inTransaction = true
        let shouldGroup = !undoManager.isUndoing && !undoManager.isRedoing && undoManager.groupingLevel == 0
        if shouldGroup { undoManager.beginUndoGrouping() }
        body()
        if shouldGroup { undoManager.endUndoGrouping() }
        inTransaction = wasInTransaction
        if !wasInTransaction, pendingChangeNotification {
            pendingChangeNotification = false
            onChange?()
        }
    }

    private func notifyChange() {
        if inTransaction {
            pendingChangeNotification = true
        } else {
            onChange?()
        }
    }

    func annotation(with id: UUID) -> Annotation? {
        annotations.first { $0.id == id }
    }

    func add(_ annotation: Annotation) {
        transaction { apply(annotations + [annotation], actionName: "Add Annotation") }
    }

    func addBatch(_ newAnnotations: [Annotation], actionName: String = "Auto Redact") {
        guard !newAnnotations.isEmpty else { return }
        transaction { apply(annotations + newAnnotations, actionName: actionName) }
    }

    func update(_ annotation: Annotation, actionName: String = "Move Annotation") {
        guard let index = annotations.firstIndex(where: { $0.id == annotation.id }),
              annotations[index] != annotation else { return }
        var next = annotations
        next[index] = annotation
        transaction { apply(next, actionName: actionName) }
    }

    func remove(id: UUID) {
        transaction { apply(annotations.filter { $0.id != id }, actionName: "Delete Annotation") }
    }

    func setCrop(_ rect: CGRect?) {
        guard cropRect != rect else { return }
        transaction { applyCrop(rect) }
    }

    func reset() {
        guard !isEmpty else { return }
        transaction {
            restore(annotations: [], crop: nil, actionName: "Restore Original")
        }
    }

    private func applyCrop(_ rect: CGRect?) {
        let previous = cropRect
        undoManager.registerUndo(withTarget: self) { store in
            store.applyCrop(previous)
        }
        undoManager.setActionName(rect == nil ? "Remove Crop" : "Crop Image")
        cropRect = rect
        notifyChange()
    }

    private func apply(_ next: [Annotation], actionName: String) {
        let previous = annotations
        undoManager.registerUndo(withTarget: self) { store in
            store.apply(previous, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        annotations = next
        notifyChange()
    }

    private func restore(annotations next: [Annotation], crop: CGRect?, actionName: String) {
        let previousAnnotations = annotations
        let previousCrop = cropRect
        undoManager.registerUndo(withTarget: self) { store in
            store.restore(annotations: previousAnnotations, crop: previousCrop, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        annotations = next
        cropRect = crop
        notifyChange()
    }

    // MARK: - Persistence

    struct Payload: Codable {
        var annotations: [Annotation]
        var cropRect: CGRect?
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(Payload(annotations: annotations, cropRect: cropRect))
    }

    enum PayloadError: Error { case invalidGeometry }

    static func decode(_ data: Data) throws -> Payload {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        for annotation in payload.annotations {
            let minimumPoints = [.text, .counter].contains(annotation.tool) ? 1 : 2
            guard annotation.points.count >= minimumPoints,
                  annotation.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
                  annotation.style.lineWidth.isFinite, annotation.style.lineWidth > 0,
                  annotation.style.fontSize.isFinite, annotation.style.fontSize > 0,
                  annotation.tool != .select, annotation.tool != .crop else {
                throw PayloadError.invalidGeometry
            }
        }
        if let crop = payload.cropRect {
            guard crop.origin.x.isFinite, crop.origin.y.isFinite,
                  crop.width.isFinite, crop.height.isFinite,
                  crop.width > 0, crop.height > 0 else {
                throw PayloadError.invalidGeometry
            }
        }
        return payload
    }

    func restore(_ payload: Payload) {
        annotations = payload.annotations
        cropRect = payload.cropRect
        undoManager.removeAllActions()
        onChange?()
    }
}
