import AppKit

/// Owns the live on-canvas `NSTextField` used to create or edit a text
/// annotation, keeping field layout, live preview merging, and commit semantics
/// out of `AnnotationCanvasView`.
final class AnnotationTextEditorController: NSObject, NSTextFieldDelegate {
    struct Session {
        let field: NSTextField
        var annotation: Annotation
        let isExisting: Bool
    }

    private(set) var session: Session?
    var onCommitRequest: (() -> Void)?
    var onTextChange: (() -> Void)?

    var isEditing: Bool { session != nil }
    var field: NSTextField? { session?.field }
    var annotation: Annotation? { session?.annotation }
    var hasNonEmptyDraftText: Bool {
        session?.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    var suppressedID: UUID? {
        guard let session, session.isExisting else { return nil }
        return session.annotation.id
    }

    func begin(
        annotation: Annotation,
        isNew: Bool,
        in hostView: NSView,
        transform: CanvasTransform
    ) -> NSTextField {
        let field = NSTextField(frame: .zero)
        field.stringValue = annotation.text ?? ""
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.85)
        field.focusRingType = .none
        field.delegate = self
        field.target = self
        field.action = #selector(fieldSubmitted)
        hostView.addSubview(field)
        session = Session(field: field, annotation: annotation, isExisting: !isNew)
        refreshAppearance(transform: transform)
        return field
    }

    func refreshAppearance(transform: CanvasTransform) {
        guard var current = session else { return }
        current.annotation.text = current.field.stringValue
        session = current

        let origin = transform.viewPoint(from: current.annotation.points.first ?? .zero)
        let fontSize = max(current.annotation.style.fontSize * transform.scaleY, 6)
        let font = current.annotation.style.font(pointSize: fontSize)
        current.field.font = font
        current.field.textColor = current.annotation.style.color
        let measured = (current.field.stringValue as NSString).size(withAttributes: [.font: font])
        let width = max(ceil(measured.width) + 28, 160)
        let height = max(ceil(measured.height) + 8, fontSize * 1.5, 22)
        current.field.frame = NSRect(x: origin.x - 4, y: origin.y - height, width: width, height: height)
    }

    func updateStyle(
        _ mutate: (inout AnnotationStyle) -> Void,
        transform: CanvasTransform
    ) -> Annotation? {
        guard var current = session else { return nil }
        current.annotation.text = current.field.stringValue
        mutate(&current.annotation.style)
        session = current
        refreshAppearance(transform: transform)
        return current.annotation
    }

    func previewAnnotations(over committed: [Annotation]) -> [Annotation] {
        guard let current = session else { return committed }
        var annotations = committed
        var live = current.annotation
        live.text = current.field.stringValue
        if let index = annotations.firstIndex(where: { $0.id == live.id }) {
            annotations[index] = live
        } else {
            annotations.append(live)
        }
        return annotations
    }

    /// Removes the field and writes the edited text to `store`.
    /// Returns the committed annotation's ID when it should remain selected.
    @discardableResult
    func commit(into store: AnnotationStore) -> UUID? {
        guard let current = session else { return nil }
        let value = current.field.stringValue
        current.field.removeFromSuperview()
        session = nil

        var annotation = current.annotation
        let existed = store.annotation(with: annotation.id) != nil
        annotation.text = value
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if existed { store.remove(id: annotation.id) }
            return nil
        }
        if existed {
            store.update(annotation, actionName: "Edit Text")
        } else {
            store.add(annotation)
        }
        return annotation.id
    }

    func controlTextDidChange(_ obj: Notification) {
        onTextChange?()
    }

    @objc private func fieldSubmitted() {
        onCommitRequest?()
    }
}
