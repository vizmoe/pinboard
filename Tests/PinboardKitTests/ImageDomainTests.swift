import AppKit
import XCTest
@testable import PinboardKit

final class ImageDomainTests: XCTestCase {
    private var manager: PinWindowManager { .shared }

    override func tearDown() {
        manager.closeAll()
        super.tearDown()
    }

    func testHeadlessImageCompositorRendersAnnotationsAndCropWithoutViews() throws {
        let base = TestImage.make(width: 200, height: 100, color: .white)
        let highlight = Annotation(
            tool: .highlight,
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 100)],
            style: AnnotationStyle(colorHex: "#FF0000", lineWidth: 20, fontSize: 18)
        )
        let payload = AnnotationStore.Payload(
            annotations: [highlight],
            cropRect: CGRect(x: 50, y: 20, width: 100, height: 60)
        )

        let full = ImageCompositor.renderImage(base, payload: payload)
        XCTAssertEqual(full.pixelSize.width, 100, accuracy: 1)
        XCTAssertEqual(full.pixelSize.height, 60, accuracy: 1)

        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(full.pngData())))
        let pixel = try XCTUnwrap(rep.colorAt(x: 50, y: 30)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(pixel.redComponent, pixel.greenComponent + 0.2)

        let preview = ImageCompositor.renderImage(base, payload: payload, fitting: CGSize(width: 50, height: 50))
        XCTAssertLessThanOrEqual(preview.size.width, 50.5)
        XCTAssertLessThanOrEqual(preview.size.height, 50.5)
    }

    func testCanvasTransformStaysFiniteOnZeroBoundsOrZeroSource() {
        let zeroBounds = CanvasTransform(
            sourceRect: CGRect(x: 10, y: 20, width: 200, height: 100),
            bounds: .zero
        )
        XCTAssertEqual(zeroBounds.scaleX, 1)
        XCTAssertEqual(zeroBounds.scaleY, 1)
        let pt = zeroBounds.imagePoint(from: NSPoint(x: 5, y: 6))
        XCTAssertTrue(pt.x.isFinite && pt.y.isFinite)

        let zeroSource = CanvasTransform(sourceRect: .zero, bounds: CGRect(x: 0, y: 0, width: 100, height: 50))
        XCTAssertEqual(zeroSource.scaleX, 1)
        XCTAssertEqual(zeroSource.scaleY, 1)
        let viewPt = zeroSource.viewPoint(from: CGPoint(x: 12, y: 14))
        XCTAssertTrue(viewPt.x.isFinite && viewPt.y.isFinite)
    }

    func testAnnotationStoreFiresOnChangeAfterUndoGroupCloses() {
        let store = AnnotationStore()
        var observedGroupingLevel: Int?
        var observedCanUndo: Bool?
        store.onChange = {
            observedGroupingLevel = store.undoManager.groupingLevel
            observedCanUndo = store.undoManager.canUndo
        }

        let rect = Annotation(
            tool: .rectangle,
            points: [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 50)],
            style: .current()
        )
        store.add(rect)

        XCTAssertEqual(observedGroupingLevel, 0, "onChange must fire only after endUndoGrouping completes")
        XCTAssertEqual(observedCanUndo, true, "observers inside onChange must see canUndo == true")
    }

    func testAnnotationToolbarStateProjectsControlsForEachTool() {
        let baseStyle = AnnotationStyle(colorHex: "#FF3B30", lineWidth: 3, fontSize: 18)

        let selectState = AnnotationToolbarState.compute(
            tool: .select, activeAnnotation: nil, defaultStyle: baseStyle,
            canUndo: true, canRedo: false, hasSelection: false
        )
        XCTAssertTrue(selectState.isPropertiesHidden)
        XCTAssertTrue(selectState.canUndo)
        XCTAssertFalse(selectState.canRedo)
        XCTAssertFalse(selectState.canDelete)

        let spotlightState = AnnotationToolbarState.compute(
            tool: .spotlight, activeAnnotation: nil, defaultStyle: baseStyle,
            canUndo: false, canRedo: false, hasSelection: false
        )
        XCTAssertFalse(spotlightState.isPropertiesHidden)
        XCTAssertFalse(spotlightState.isSpotlightControlHidden)
        XCTAssertTrue(spotlightState.isColorSwatchHidden)
        XCTAssertFalse(spotlightState.isWidthSliderHidden)
        XCTAssertEqual(spotlightState.widthSliderToolTip, "Spotlight Dimming")

        let counterState = AnnotationToolbarState.compute(
            tool: .counter, activeAnnotation: nil, defaultStyle: baseStyle,
            canUndo: false, canRedo: false, hasSelection: true
        )
        XCTAssertFalse(counterState.isFontControlsHidden)
        XCTAssertTrue(counterState.isFontFamilyHidden)
        XCTAssertTrue(counterState.isWidthSliderHidden)
        XCTAssertTrue(counterState.canDelete)
    }

    func testSwitchingToRedactToolDoesNotClobberSelectedShapeOrAddUndoStep() throws {
        let pin = manager.createPin(content: .image(TestImage.make(width: 200, height: 100)))
        let view = try XCTUnwrap(pin.contentView as? ImagePinView)
        view.beginAnnotating()
        let canvas = try XCTUnwrap(view.subviews.compactMap { $0 as? AnnotationCanvasView }.first)
        let toolbar = try XCTUnwrap(view.annotationToolbar)
        let toolsRow = try XCTUnwrap(toolbar.stack.arrangedSubviews.first as? NSStackView)
        let redactButton = try XCTUnwrap(
            toolsRow.arrangedSubviews.compactMap { $0 as? NSButton }.first {
                $0.toolTip?.contains("Redact") == true
            }
        )

        let originalStyle = AnnotationStyle(colorHex: "#00AA55", lineWidth: 9, fontSize: 22)
        let rect = Annotation(
            tool: .rectangle,
            points: [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 60)],
            style: originalStyle
        )
        view.annotationStore.add(rect)
        view.annotationStore.undoManager.removeAllActions()
        canvas.selectAnnotation(id: rect.id)

        redactButton.performClick(nil)

        XCTAssertEqual(
            view.annotationStore.annotation(with: rect.id)?.style,
            originalStyle,
            "switching tools must never overwrite the previously selected annotation's style"
        )
        XCTAssertFalse(
            view.annotationStore.undoManager.canUndo,
            "switching tools must never push a spurious undo step"
        )
    }
}
