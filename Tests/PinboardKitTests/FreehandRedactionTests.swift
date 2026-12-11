import AppKit
import XCTest
@testable import PinboardKit

final class FreehandRedactionTests: XCTestCase {
    private var manager: PinWindowManager { .shared }

    override func tearDown() {
        manager.closeAll()
        super.tearDown()
    }

    private func makeCheckerboard(width: Int = 200, height: Int = 160) throws -> (NSImage, CGImage) {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = CGSize(width: width, height: height)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        for row in 0..<(height / 10) {
            for col in 0..<(width / 10) {
                (row + col).isMultiple(of: 2) ? NSColor.black.setFill() : NSColor.white.setFill()
                NSRect(x: col * 10, y: row * 10, width: 10, height: 10).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        return (image, cg)
    }

    func testFreehandMosaicBlurAndSolidFillRenderAlongStrokeOnlyAndMatchHeadlessExport() throws {
        let (baseImage, baseCG) = try makeCheckerboard()
        let strokePoints = [
            CGPoint(x: 20, y: 80),
            CGPoint(x: 100, y: 80),
            CGPoint(x: 180, y: 80)
        ]

        var solidStyle = AnnotationStyle(colorHex: "#1E88E5", lineWidth: 6, fontSize: 18)
        solidStyle.redactionStyle = .solid
        solidStyle.redactionShape = .freehand
        let solidStroke = Annotation(tool: .blur, points: strokePoints, style: solidStyle)
        XCTAssertEqual(solidStroke.effectiveRedactionShape, .freehand)

        let renderedSolid = try ImageCompositor.renderImage(
            baseImage,
            payload: AnnotationStore.Payload(annotations: [solidStroke], cropRect: nil)
        )
        let solidRep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(renderedSolid.pngData())))
        // Two adjacent checkerboard cells along the stroke must be identical opaque solid color (no bleed-through)
        let onStrokeA = try XCTUnwrap(solidRep.colorAt(x: 95, y: 80)?.usingColorSpace(.sRGB))
        let onStrokeB = try XCTUnwrap(solidRep.colorAt(x: 105, y: 80)?.usingColorSpace(.sRGB))
        XCTAssertEqual(onStrokeA.redComponent, onStrokeB.redComponent, accuracy: 0.005)
        XCTAssertEqual(onStrokeA.greenComponent, onStrokeB.greenComponent, accuracy: 0.005)
        XCTAssertEqual(onStrokeA.blueComponent, onStrokeB.blueComponent, accuracy: 0.005)
        XCTAssertEqual(onStrokeA.alphaComponent, 1.0, accuracy: 0.01)
        XCTAssertGreaterThan(onStrokeA.blueComponent, onStrokeA.redComponent + 0.5)

        // Compare against rectangular solid fill through the exact same compositor pipeline
        var rectSolidStyle = solidStyle
        rectSolidStyle.redactionShape = .rectangle
        let rectSolid = Annotation(
            tool: .blur,
            points: [CGPoint(x: 80, y: 60), CGPoint(x: 120, y: 100)],
            style: rectSolidStyle
        )
        let renderedRect = try ImageCompositor.renderImage(
            baseImage,
            payload: AnnotationStore.Payload(annotations: [rectSolid], cropRect: nil)
        )
        let rectRep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(renderedRect.pngData())))
        let rectColor = try XCTUnwrap(rectRep.colorAt(x: 100, y: 80)?.usingColorSpace(.sRGB))
        XCTAssertEqual(onStrokeA.redComponent, rectColor.redComponent, accuracy: 0.005)
        XCTAssertEqual(onStrokeA.greenComponent, rectColor.greenComponent, accuracy: 0.005)
        XCTAssertEqual(onStrokeA.blueComponent, rectColor.blueComponent, accuracy: 0.005)

        // Pixel far away from the brush stroke must stay untouched (black or white checkerboard)
        let baseRep = NSBitmapImageRep(cgImage: baseCG)
        let offBefore = try XCTUnwrap(baseRep.colorAt(x: 100, y: 15)?.usingColorSpace(.sRGB))
        let offAfter = try XCTUnwrap(solidRep.colorAt(x: 100, y: 15)?.usingColorSpace(.sRGB))
        XCTAssertEqual(offBefore.redComponent, offAfter.redComponent, accuracy: 0.01)
        XCTAssertEqual(offBefore.blueComponent, offAfter.blueComponent, accuracy: 0.01)

        // Freehand mosaic & secure blur must modify pixels along the stroke and leave distant pixels intact
        for styleKind in [AnnotationRedactionStyle.mosaic, .blur] {
            var style = AnnotationStyle(colorHex: "#000000", lineWidth: 6, fontSize: 18)
            style.redactionStyle = styleKind
            style.redactionShape = .freehand
            let stroke = Annotation(tool: .mosaic, points: strokePoints, style: style)
            let rendered = try ImageCompositor.renderImage(
                baseImage,
                payload: AnnotationStore.Payload(annotations: [stroke], cropRect: nil)
            )
            let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(rendered.pngData())))

            // At least several samples along the checkerboard band should differ from pure black/white
            var changed = 0
            for x in stride(from: 35, through: 165, by: 10) {
                let before = try XCTUnwrap(baseRep.colorAt(x: x, y: 80)?.usingColorSpace(.sRGB))
                let after = try XCTUnwrap(rep.colorAt(x: x, y: 80)?.usingColorSpace(.sRGB))
                let diff = abs(before.redComponent - after.redComponent)
                    + abs(before.greenComponent - after.greenComponent)
                    + abs(before.blueComponent - after.blueComponent)
                if diff > 0.1 { changed += 1 }
            }
            XCTAssertGreaterThan(changed, 5, "freehand \(styleKind) must mask pixels along the painted path")

            let outsideAfter = try XCTUnwrap(rep.colorAt(x: 100, y: 15)?.usingColorSpace(.sRGB))
            XCTAssertEqual(offBefore.redComponent, outsideAfter.redComponent, accuracy: 0.01,
                           "freehand \(styleKind) must not alter pixels outside the brush path")
        }
    }

    func testFreehandRedactionHitTestPersistenceAndLegacyDecoding() throws {
        // Legacy JSON without redactionShape decodes as rectangular redaction
        let legacyJSON = """
        {"annotations":[{"id":"00000000-0000-0000-0000-000000000001","tool":"mosaic","points":[[10,10],[80,60]],"style":{"colorHex":"#000000","lineWidth":4,"fontSize":18}}]}
        """
        let decodedLegacy = try AnnotationStore.decode(Data(legacyJSON.utf8))
        let legacy = try XCTUnwrap(decodedLegacy.annotations.first)
        XCTAssertNil(legacy.style.redactionShape)
        XCTAssertEqual(legacy.effectiveRedactionShape, .rectangle)

        // Freehand redaction persists and restores cleanly with exact shape and hit-testing
        var style = AnnotationStyle(colorHex: "#222222", lineWidth: 5, fontSize: 18)
        style.redactionStyle = .solid
        style.redactionShape = .freehand
        let stroke = Annotation(
            tool: .blur,
            points: [CGPoint(x: 10, y: 50), CGPoint(x: 150, y: 50)],
            style: style
        )
        XCTAssertTrue(stroke.hitTest(CGPoint(x: 80, y: 52), textSizer: AnnotationRenderer.textSize))
        XCTAssertFalse(stroke.hitTest(CGPoint(x: 80, y: 120), textSizer: AnnotationRenderer.textSize))
        XCTAssertTrue(AnnotationGeometry.selectionHandles(for: stroke).isEmpty)
        XCTAssertTrue(AnnotationGeometry.isMeaningful(stroke))

        let store = AnnotationStore()
        store.add(stroke)
        let data = try XCTUnwrap(store.encoded())
        let restored = try AnnotationStore.decode(data)
        XCTAssertEqual(restored.annotations, [stroke])
        XCTAssertEqual(restored.annotations.first?.effectiveRedactionShape, .freehand)
    }

    func testToolbarStateAndControlsForFreehandRedaction() throws {
        let baseStyle = AnnotationStyle(colorHex: "#111111", lineWidth: 5, fontSize: 18)

        var freehandSolid = baseStyle
        freehandSolid.redactionStyle = .solid
        freehandSolid.redactionShape = .freehand
        let freehandSolidState = AnnotationToolbarState.compute(
            tool: .blur, activeAnnotation: nil, defaultStyle: freehandSolid,
            canUndo: false, canRedo: false, hasSelection: false
        )
        XCTAssertFalse(freehandSolidState.isRedactionControlHidden)
        XCTAssertFalse(freehandSolidState.isRedactionShapeControlHidden)
        XCTAssertEqual(freehandSolidState.redactionShapeSegment, 1)
        XCTAssertFalse(freehandSolidState.isColorSwatchHidden, "Freehand Solid Fill exposes color swatch")
        XCTAssertFalse(freehandSolidState.isWidthSliderHidden, "Freehand Solid Fill exposes brush size slider")
        XCTAssertEqual(freehandSolidState.widthSliderToolTip, "Brush Size")

        var rectSolid = baseStyle
        rectSolid.redactionStyle = .solid
        rectSolid.redactionShape = .rectangle
        let rectSolidState = AnnotationToolbarState.compute(
            tool: .blur, activeAnnotation: nil, defaultStyle: rectSolid,
            canUndo: false, canRedo: false, hasSelection: false
        )
        XCTAssertFalse(rectSolidState.isColorSwatchHidden)
        XCTAssertTrue(rectSolidState.isWidthSliderHidden, "Rectangle Solid Fill hides slider")

        // Live toolbar switching shape deselects an existing rectangular redaction without mutating it
        let pin = manager.createPin(content: .image(TestImage.make(width: 240, height: 160)))
        let view = try XCTUnwrap(pin.contentView as? ImagePinView)
        view.beginAnnotating()
        let canvas = try XCTUnwrap(view.subviews.compactMap { $0 as? AnnotationCanvasView }.first)
        let toolbar = try XCTUnwrap(view.annotationToolbar)
        let properties = try XCTUnwrap(toolbar.stack.arrangedSubviews.last as? NSStackView)
        let segmentedControls = properties.arrangedSubviews.compactMap { $0 as? NSSegmentedControl }
        let shapeControl = try XCTUnwrap(segmentedControls.first {
            $0.toolTip(forSegment: 1)?.contains("Brush") == true || $0.toolTip(forSegment: 1)?.contains("Freehand") == true
        })

        let existingRect = Annotation(tool: .mosaic, points: [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 60)], style: .current())
        view.annotationStore.add(existingRect)
        view.annotationStore.undoManager.removeAllActions()
        canvas.selectAnnotation(id: existingRect.id)

        shapeControl.selectedSegment = 1
        XCTAssertTrue(shapeControl.sendAction(shapeControl.action, to: shapeControl.target))
        XCTAssertEqual(canvas.style.redactionShape, .freehand)
        XCTAssertNil(canvas.selectedAnnotation, "Switching to Freehand Brush starts a fresh draw mode without mutating selected box")
        XCTAssertEqual(view.annotationStore.annotation(with: existingRect.id)?.effectiveRedactionShape, .rectangle)
        XCTAssertFalse(view.annotationStore.undoManager.canUndo)
    }

    func testEightHandleResizeAdjustsSingleEdgeOfRedactionInOneUndoStep() throws {
        let pin = manager.createPin(content: .image(TestImage.make(width: 400, height: 240)))
        pin.setFrame(NSRect(x: 100, y: 100, width: 400, height: 240))
        let view = try XCTUnwrap(pin.contentView as? ImagePinView)
        view.beginAnnotating()
        let canvas = try XCTUnwrap(view.subviews.compactMap { $0 as? AnnotationCanvasView }.first)
        canvas.layoutSubtreeIfNeeded()

        let original = Annotation(
            tool: .mosaic,
            points: [CGPoint(x: 60, y: 60), CGPoint(x: 200, y: 140)],
            style: .current()
        )
        view.annotationStore.add(original)
        canvas.selectAnnotation(id: original.id)

        let handles = AnnotationGeometry.selectionHandles(for: original)
        XCTAssertEqual(handles.count, 8, "Rectangular redaction exposes 4 corners + 4 edge midpoints")

        // Drag the right-edge midpoint (handle index 5) from x=200 to x=280; vertical bounds stay unchanged.
        let rightMidStart = canvas.convert(canvas.viewPoint(from: handles[5]), to: nil)
        let rightMidEnd = canvas.convert(canvas.viewPoint(from: CGPoint(x: 280, y: 100)), to: nil)
        func mouse(_ type: NSEvent.EventType, _ loc: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: loc, modifierFlags: [], timestamp: 0,
                windowNumber: pin.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        NSApp.postEvent(try mouse(.leftMouseDragged, rightMidEnd), atStart: false)
        NSApp.postEvent(try mouse(.leftMouseUp, rightMidEnd), atStart: false)
        canvas.mouseDown(with: try mouse(.leftMouseDown, rightMidStart))

        let updated = try XCTUnwrap(view.annotationStore.annotation(with: original.id))
        XCTAssertEqual(updated.rect.minX, 60, accuracy: 0.5)
        XCTAssertEqual(updated.rect.maxX, 280, accuracy: 0.5)
        XCTAssertEqual(updated.rect.minY, 60, accuracy: 0.5)
        XCTAssertEqual(updated.rect.maxY, 140, accuracy: 0.5)

        view.annotationStore.undoManager.undo()
        XCTAssertEqual(view.annotationStore.annotation(with: original.id), original)
    }

    func testFreehandBrushDrawingLoopCreatesUndoableStrokeAndRecolorsInSolidMode() throws {
        let pin = manager.createPin(content: .image(TestImage.make(width: 300, height: 200)))
        pin.setFrame(NSRect(x: 100, y: 100, width: 300, height: 200))
        let view = try XCTUnwrap(pin.contentView as? ImagePinView)
        view.beginAnnotating()
        let canvas = try XCTUnwrap(view.subviews.compactMap { $0 as? AnnotationCanvasView }.first)
        canvas.layoutSubtreeIfNeeded()

        canvas.tool = .blur
        canvas.style.redactionStyle = .solid
        canvas.style.redactionShape = .freehand
        canvas.style.colorHex = "#000000"

        func mouse(_ type: NSEvent.EventType, _ imgPoint: CGPoint) throws -> NSEvent {
            let loc = canvas.convert(canvas.viewPoint(from: imgPoint), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: loc, modifierFlags: [], timestamp: 0,
                windowNumber: pin.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }

        NSApp.postEvent(try mouse(.leftMouseDragged, CGPoint(x: 120, y: 100)), atStart: false)
        NSApp.postEvent(try mouse(.leftMouseDragged, CGPoint(x: 200, y: 120)), atStart: false)
        NSApp.postEvent(try mouse(.leftMouseUp, CGPoint(x: 200, y: 120)), atStart: false)
        canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 40, y: 100)))

        XCTAssertEqual(view.annotationStore.annotations.count, 1)
        let stroke = try XCTUnwrap(view.annotationStore.annotations.first)
        XCTAssertEqual(stroke.effectiveRedactionShape, .freehand)
        XCTAssertEqual(stroke.effectiveRedactionStyle, .solid)
        XCTAssertGreaterThanOrEqual(stroke.points.count, 3)

        // Recoloring the selected freehand redaction updates it undoably
        canvas.updateSelectedStyle { $0.colorHex = "#FFFFFF" }
        XCTAssertEqual(view.annotationStore.annotation(with: stroke.id)?.style.colorHex, "#FFFFFF")

        view.annotationStore.undoManager.undo()
        XCTAssertEqual(view.annotationStore.annotation(with: stroke.id)?.style.colorHex, "#000000")
        view.annotationStore.undoManager.undo()
        XCTAssertTrue(view.annotationStore.annotations.isEmpty)
    }

    func testCurvedFreehandStrokeHasIdenticalCoverageMaskAcrossSolidMosaicAndBlur() throws {
        // Use a high-contrast alternating color checkerboard (red/cyan 4x4) so mosaic/blur
        // never accidentally matches an unmodified base pixel.
        let width = 200
        let height = 160
        let baseRep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        baseRep.size = CGSize(width: width, height: height)
        let ctx = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: baseRep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        for row in 0..<(height / 4) {
            for col in 0..<(width / 4) {
                let color = (row + col).isMultiple(of: 2)
                    ? NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
                    : NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1)
                color.setFill()
                NSRect(x: col * 4, y: row * 4, width: 4, height: 4).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        let baseImage = NSImage(size: baseRep.size)
        baseImage.addRepresentation(baseRep)
        let baselineRendered = try ImageCompositor.renderFullImage(
            baseImage: baseImage,
            baseCGImage: baseImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
            annotations: [],
            cropRect: nil,
            effects: nil
        )
        let baselineRep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(baselineRendered.pngData())))

        // Sharp V-turn where quadratic Bézier midpoint (91.25, 98.75) diverges by >20px from
        // the old doubled-control-point cubic Bézier midpoint (95.625, 119.375).
        let curvedPoints = [
            CGPoint(x: 30, y: 30),
            CGPoint(x: 100, y: 140),
            CGPoint(x: 170, y: 30)
        ]

        func renderMask(for redactionStyle: AnnotationRedactionStyle) throws -> Set<String> {
            var style = AnnotationStyle(colorHex: "#808080", lineWidth: 3, fontSize: 18)
            style.redactionStyle = redactionStyle
            style.redactionShape = .freehand
            let stroke = Annotation(tool: .blur, points: curvedPoints, style: style)
            let rendered = try ImageCompositor.renderImage(
                baseImage,
                payload: AnnotationStore.Payload(annotations: [stroke], cropRect: nil)
            )
            let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(rendered.pngData())))
            var changed: Set<String> = []
            for y in stride(from: 20, to: 150, by: 2) {
                for x in stride(from: 20, to: 180, by: 2) {
                    let yTop = height - 1 - y
                    let before = try XCTUnwrap(baselineRep.colorAt(x: x, y: yTop)?.usingColorSpace(.sRGB))
                    let after = try XCTUnwrap(rep.colorAt(x: x, y: yTop)?.usingColorSpace(.sRGB))
                    let delta = abs(before.redComponent - after.redComponent)
                        + abs(before.greenComponent - after.greenComponent)
                        + abs(before.blueComponent - after.blueComponent)
                    if delta > 0.02 {
                        changed.insert("\(x),\(y)")
                    }
                }
            }
            return changed
        }

        let solidMask = try renderMask(for: .solid)
        let mosaicMask = try renderMask(for: .mosaic)
        let blurMask = try renderMask(for: .blur)

        XCTAssertFalse(solidMask.isEmpty)
        // Point on quadratic Bézier curve midpoint (92, 98) must be covered in all three styles.
        XCTAssertTrue(solidMask.contains("92,98"))
        XCTAssertTrue(mosaicMask.contains("92,98"))
        XCTAssertTrue(blurMask.contains("92,98"))
        // Point at old cubic apex (96, 120) must be uncovered in all three styles.
        XCTAssertFalse(solidMask.contains("96,120"))
        XCTAssertFalse(mosaicMask.contains("96,120"))
        XCTAssertFalse(blurMask.contains("96,120"))
        // Solid, mosaic, and blur masks must match across the entire curved stroke.
        XCTAssertEqual(solidMask, mosaicMask, "solid and mosaic freehand strokes must share identical geometry")
        XCTAssertEqual(solidMask, blurMask, "solid and blur freehand strokes must share identical geometry")

        // Hit-testing uses the same quadratic curve geometry.
        var style = AnnotationStyle(colorHex: "#1E88E5", lineWidth: 3, fontSize: 18)
        style.redactionStyle = .solid
        style.redactionShape = .freehand
        let stroke = Annotation(tool: .blur, points: curvedPoints, style: style)
        XCTAssertTrue(stroke.hitTest(CGPoint(x: 91, y: 99), textSizer: AnnotationRenderer.textSize))
        XCTAssertFalse(stroke.hitTest(CGPoint(x: 96, y: 124), textSizer: AnnotationRenderer.textSize))
    }
}
