import AppKit

/// Overlay rendering and modal pointer-tracking loops for `AnnotationCanvasView`.
extension AnnotationCanvasView {
    func drawSelectionOverlay() {
        guard let selectedID,
              let annotation = activeDraft?.id == selectedID ? activeDraft : store.annotation(with: selectedID) else {
            return
        }
        let box = viewRect(from: annotation.boundingBox(textSizer: AnnotationRenderer.textSize)).insetBy(dx: -3, dy: -3)
        let path = NSBezierPath(rect: box)
        path.lineWidth = 1
        path.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        path.stroke()
        let handles = visibleSelectionHandles(for: annotation)
        let isEightHandleBox = AnnotationGeometry.selectionHandles(for: annotation).count == 8
        for item in handles {
            let radius: CGFloat = (isEightHandleBox && item.index >= 4) ? 3 : 4
            let rect = CGRect(
                x: item.point.x - radius,
                y: item.point.y - radius,
                width: radius * 2,
                height: radius * 2
            )
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: rect).fill()
            if isEightHandleBox && item.index >= 4 {
                NSColor.white.withAlphaComponent(0.9).setStroke()
                let ring = NSBezierPath(ovalIn: rect)
                ring.lineWidth = 1
                ring.stroke()
            }
        }
    }

    func drawCropOverlay() {
        guard tool == .crop else { return }
        let selection = cropDraft.map { viewRect(from: $0) } ?? bounds
        NSColor.black.withAlphaComponent(0.45).setFill()
        let overlay = NSBezierPath(rect: bounds)
        overlay.append(NSBezierPath(rect: selection))
        overlay.windingRule = .evenOdd
        overlay.fill()

        NSColor.white.setStroke()
        let border = NSBezierPath(rect: selection)
        border.lineWidth = 1
        border.stroke()

        if cropDraft != nil {
            let hint = NSAttributedString(string: "Return to crop · Esc to cancel", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.white
            ])
            hint.draw(at: NSPoint(x: selection.minX + 6, y: max(selection.minY - 18, 4)))
        }
    }

    func drawRedactionPreviewOverlay() {
        guard !redactionPreviewRects.isEmpty else { return }
        for rect in redactionPreviewRects {
            let box = viewRect(from: rect)
            guard box.width >= 2, box.height >= 2 else { continue }
            let path = NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2)
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            path.fill()
            path.lineWidth = 1.5
            path.setLineDash([4, 3], count: 2, phase: 0)
            NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke()
            path.stroke()
        }
    }

    func runDrawingLoop(from startView: NSPoint) {
        guard let window else { return }
        let start = imagePoint(from: startView)
        var annotation = Annotation(tool: tool, points: [start], style: style)
        WindowInteraction.applyCursor(.crosshair)

        let isFreehandPath = tool == .freehand
            || (tool == .highlight && style.highlightMode == .freehand)
            || (tool.isRedaction && style.redactionShape == .freehand)
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            var current = imagePoint(from: convert(event.locationInWindow, from: nil))
            if event.modifierFlags.contains(.shift) { current = tool.constrainedEndpoint(from: start, to: current) }
            if isFreehandPath { annotation.points.append(current) } else { annotation.points = [start, current] }
            setNonTextSession(.draggingShape(draft: annotation, replacingID: nil))
            needsDisplay = true
            if event.type == .leftMouseUp { break }
        }

        setNonTextSession(.idle)
        if AnnotationGeometry.isMeaningful(annotation) {
            store.add(annotation)
            selectAnnotation(id: annotation.id)
        }
        needsDisplay = true
    }

    func runMoveLoop(for annotation: Annotation, from startView: NSPoint) {
        guard let window else { return }
        let start = imagePoint(from: startView)
        var moved = annotation
        setNonTextSession(.draggingShape(draft: annotation, replacingID: annotation.id))
        WindowInteraction.applyCursor(.closedHand)

        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let current = imagePoint(from: convert(event.locationInWindow, from: nil))
            var candidate = annotation
            candidate.translate(by: CGVector(dx: current.x - start.x, dy: current.y - start.y))
            moved = candidate
            setNonTextSession(.draggingShape(draft: candidate, replacingID: annotation.id))
            needsDisplay = true
            if event.type == .leftMouseUp { break }
        }

        setNonTextSession(.idle)
        if moved != annotation { store.update(moved) }
        WindowInteraction.applyCursor(.openHand)
        needsDisplay = true
    }

    func runResizeLoop(for annotation: Annotation, handle: Int) {
        guard let window else { return }
        let handles = AnnotationGeometry.selectionHandles(for: annotation)
        let isLine = annotation.tool == .line || annotation.tool == .arrow
        let isCurveHandle = annotation.tool == .arrow && handle == 2
        let originalRect = annotation.rect
        var resized = annotation
        setNonTextSession(.draggingShape(draft: annotation, replacingID: annotation.id))
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if event.type == .leftMouseUp { break }
            var point = imagePoint(from: convert(event.locationInWindow, from: nil))
            let constrain = event.modifierFlags.contains(.shift)
            if isCurveHandle {
                resized.points = [annotation.points[0], annotation.points[1], point]
            } else if isLine {
                let fixed = handles[1 - handle]
                if constrain {
                    point = annotation.tool.constrainedEndpoint(from: fixed, to: point)
                }
                resized.points[handle] = point
            } else {
                resized.points = AnnotationGeometry.resizedRectPoints(
                    for: originalRect,
                    handle: handle,
                    to: point,
                    tool: annotation.tool,
                    constrain: constrain
                )
            }
            setNonTextSession(.draggingShape(draft: resized, replacingID: annotation.id))
            needsDisplay = true
        }
        setNonTextSession(.idle)
        if resized != annotation, AnnotationGeometry.isMeaningful(resized) {
            store.update(resized, actionName: "Resize Annotation")
        }
        needsDisplay = true
    }

    func runCropLoop(from startView: NSPoint) {
        guard let window else { return }
        let start = imagePoint(from: startView)
        WindowInteraction.applyCursor(.crosshair)

        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let current = imagePoint(from: convert(event.locationInWindow, from: nil))
            let rect = CGRect(
                x: min(start.x, current.x), y: min(start.y, current.y),
                width: abs(current.x - start.x), height: abs(current.y - start.y)
            )
            cropDraft = rect.intersection(sourceRect)
            needsDisplay = true
            if event.type == .leftMouseUp { break }
        }

        if let cropDraft, cropDraft.width < 8 || cropDraft.height < 8 { self.cropDraft = nil }
        needsDisplay = true
    }
}
