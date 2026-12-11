import AppKit
import XCTest
@testable import PinboardKit

final class ImagePinTests: XCTestCase {
    private var manager: PinWindowManager { PinWindowManager.shared }

    override func tearDown() {
        manager.closeAll()
        super.tearDown()
    }

    private func makePin(width: Int = 400, height: Int = 300) throws -> (PinWindowController, ImagePinView) {
        let pin = manager.createPin(content: .image(TestImage.make(width: width, height: height, color: .white)))
        return (pin, try XCTUnwrap(pin.contentView as? ImagePinView))
    }

    func testAnnotationModeIsOptInAndExposesItsUndoStack() throws {
        let (pin, view) = try makePin()
        XCTAssertFalse(view.isAnnotating)
        XCTAssertNil(view.pinUndoManager)

        view.beginAnnotating()
        XCTAssertTrue(view.isAnnotating)
        XCTAssertNotNil(pin.contentView.pinUndoManager)

        view.endEditing()
        XCTAssertFalse(view.isAnnotating)
    }

    func testAnnotationModeSurvivesLosingKeyFocus() throws {
        let (_, view) = try makePin()
        view.beginAnnotating()
        view.handleResignKey()
        XCTAssertTrue(view.isAnnotating, "colour panel or save sheet must not cancel annotating")
    }

    func testAnnotationsAreCompositedIntoTheExport() throws {
        let (_, view) = try makePin()
        let style = AnnotationStyle(colorHex: "#FF0000", lineWidth: 40, fontSize: 18)
        view.annotationStore.add(Annotation(
            tool: .highlight,
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 400, y: 300)],
            style: style
        ))

        let exported = try view.renderedImage()
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(exported.pngData())))
        let pixel = try XCTUnwrap(rep.colorAt(x: 200, y: 150)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(pixel.redComponent, pixel.greenComponent + 0.2, "highlight must tint the export")
    }

    func testCropIsNonDestructiveAndUndoable() throws {
        let (_, view) = try makePin(width: 400, height: 300)
        XCTAssertEqual(try view.renderedImage().pixelSize.width, 400, accuracy: 1)

        view.annotationStore.setCrop(CGRect(x: 50, y: 40, width: 200, height: 100))
        let cropped = try view.renderedImage()
        XCTAssertEqual(cropped.pixelSize.width, 200, accuracy: 1)
        XCTAssertEqual(cropped.pixelSize.height, 100, accuracy: 1)

        view.annotationStore.undoManager.undo()
        XCTAssertNil(view.annotationStore.cropRect)
        XCTAssertEqual(try view.renderedImage().pixelSize.width, 400, accuracy: 1, "original pixels are kept")
    }

    func testResetRestoresOriginalImage() throws {
        let (_, view) = try makePin()
        view.annotationStore.add(Annotation(
            tool: .rectangle,
            points: [CGPoint(x: 10, y: 10), CGPoint(x: 100, y: 100)],
            style: .current()
        ))
        view.annotationStore.setCrop(CGRect(x: 0, y: 0, width: 100, height: 100))
        view.annotationStore.reset()
        XCTAssertTrue(view.annotationStore.isEmpty)
        XCTAssertEqual(try view.renderedImage().pixelSize.width, 400, accuracy: 1)
    }

    func testEachEditIsOneUndoStep() throws {
        let (_, view) = try makePin()
        for index in 0..<3 {
            view.annotationStore.add(Annotation(
                tool: .ellipse,
                points: [CGPoint(x: index * 10, y: 0), CGPoint(x: index * 10 + 30, y: 30)],
                style: .current()
            ))
        }
        XCTAssertEqual(view.annotationStore.annotations.count, 3)
        view.annotationStore.undoManager.undo()
        XCTAssertEqual(view.annotationStore.annotations.count, 2)
        view.annotationStore.undoManager.undo()
        XCTAssertEqual(view.annotationStore.annotations.count, 1)
        view.annotationStore.undoManager.redo()
        XCTAssertEqual(view.annotationStore.annotations.count, 2)
    }

    func testSnapshotRoundTripKeepsOriginalPixelsAndEditableAnnotations() throws {
        let (pin, view) = try makePin(width: 400, height: 300)
        view.annotationStore.add(Annotation(
            tool: .highlight,
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 400, y: 300)],
            style: AnnotationStyle(colorHex: "#FF0000", lineWidth: 3, fontSize: 18)
        ))
        view.annotationStore.setCrop(CGRect(x: 50, y: 40, width: 200, height: 100))

        let snapshot = try JSONDecoder().decode(PinSnapshot.self, from: JSONEncoder().encode(pin.snapshot()))
        let restored = manager.createPin(content: try XCTUnwrap(snapshot.makeContent()),
                                         annotations: try snapshot.annotationData.map(AnnotationStore.decode))
        let restoredView = try XCTUnwrap(restored.contentView as? ImagePinView)

        XCTAssertEqual(restoredView.baseImage.pixelSize, CGSize(width: 400, height: 300))
        XCTAssertEqual(restoredView.annotationStore.annotations, view.annotationStore.annotations)
        XCTAssertEqual(restoredView.annotationStore.cropRect, view.annotationStore.cropRect)
        let original = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(try view.renderedImage().pngData())))
        let roundTrip = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(try restoredView.renderedImage().pngData())))
        let expected = try XCTUnwrap(original.colorAt(x: 100, y: 50)?.usingColorSpace(.sRGB))
        let actual = try XCTUnwrap(roundTrip.colorAt(x: 100, y: 50)?.usingColorSpace(.sRGB))
        XCTAssertEqual(actual.greenComponent, expected.greenComponent, accuracy: 0.01,
                       "restoring must not apply the highlight twice")

        restoredView.annotationStore.reset()
        XCTAssertEqual(try restoredView.renderedImage().pixelSize, CGSize(width: 400, height: 300))
        let reset = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(try restoredView.renderedImage().pngData())))
        let pixel = try XCTUnwrap(reset.colorAt(x: 200, y: 150)?.usingColorSpace(.sRGB))
        XCTAssertEqual(pixel.greenComponent, 1, accuracy: 0.01,
                       "reset must recover untinted original pixels")
    }

    func testCropUndoRedoAndResetKeepWindowGeometryProportional() throws {
        let (pin, view) = try makePin(width: 800, height: 600)
        pin.setFrame(NSRect(x: 100, y: 200, width: 400, height: 300))
        let originalFrame = pin.panel.frame

        view.annotationStore.setCrop(CGRect(x: 100, y: 100, width: 400, height: 200))
        XCTAssertEqual(pin.panel.frame.width, 200, accuracy: 1, "crop shrinks the window at the same display scale")
        XCTAssertEqual(pin.panel.frame.height, 100, accuracy: 1)
        XCTAssertEqual(pin.panel.frame.maxY, originalFrame.maxY, accuracy: 1, "top-left corner stays anchored")

        view.annotationStore.undoManager.undo()
        XCTAssertEqual(pin.panel.frame, originalFrame,
                       "undoing a crop must restore the window size instead of squashing the image into the cropped frame")

        view.annotationStore.undoManager.redo()
        XCTAssertEqual(pin.panel.frame.size, CGSize(width: 200, height: 100),
                       "redoing a crop must re-apply the cropped window size")

        view.annotationStore.reset()
        XCTAssertEqual(pin.panel.frame, originalFrame,
                       "restoring the original image must restore the uncropped window dimensions")
    }

    func testNarrowAndShortCropsPreserveAspectRatioWhenHittingMinimumPinSize() throws {
        let (pin, view) = try makePin(width: 800, height: 600)
        pin.setFrame(NSRect(x: 100, y: 200, width: 400, height: 300))
        let originalFrame = pin.panel.frame

        // Narrow crop (20x200, ratio 0.1): scaled 10x100 hits minWidth=60 -> must scale uniformly to 60x600.
        view.annotationStore.setCrop(CGRect(x: 100, y: 100, width: 20, height: 200))
        XCTAssertGreaterThanOrEqual(pin.panel.frame.width, view.minimumPinSize.width)
        XCTAssertGreaterThanOrEqual(pin.panel.frame.height, view.minimumPinSize.height)
        XCTAssertEqual(pin.panel.frame.width / pin.panel.frame.height, 20.0 / 200.0, accuracy: 0.02,
                       "narrow crop hitting minimum width must scale uniformly to keep aspect ratio")
        XCTAssertEqual(pin.panel.frame.width, 60, accuracy: 1)
        XCTAssertEqual(pin.panel.frame.height, 600, accuracy: 1)

        view.annotationStore.undoManager.undo()
        XCTAssertEqual(pin.panel.frame, originalFrame, "undo after narrow crop restores original window frame")

        view.annotationStore.undoManager.redo()
        XCTAssertEqual(pin.panel.frame.size, CGSize(width: 60, height: 600),
                       "redo restores proportional narrow crop window size")

        view.annotationStore.reset()
        XCTAssertEqual(pin.panel.frame, originalFrame)

        // Short crop (400x20, ratio 20.0): scaled 200x10 hits minHeight=40 -> must scale uniformly to 800x40.
        view.annotationStore.setCrop(CGRect(x: 100, y: 100, width: 400, height: 20))
        XCTAssertGreaterThanOrEqual(pin.panel.frame.width, view.minimumPinSize.width)
        XCTAssertGreaterThanOrEqual(pin.panel.frame.height, view.minimumPinSize.height)
        XCTAssertEqual(pin.panel.frame.width / pin.panel.frame.height, 400.0 / 20.0, accuracy: 0.5,
                       "short crop hitting minimum height must scale uniformly to keep aspect ratio")
        XCTAssertEqual(pin.panel.frame.width, 800, accuracy: 1)
        XCTAssertEqual(pin.panel.frame.height, 40, accuracy: 1)

        view.annotationStore.undoManager.undo()
        XCTAssertEqual(pin.panel.frame, originalFrame)
    }

    func testExtremeStripCropsRespectMaximumPinSizeStayOnScreenAndRestoreOnUndo() throws {
        let maxSize = CGSize(width: 800, height: 500)
        let minSize = CGSize(width: 60, height: 40)

        let tallStrip = CropWindowGeometry.croppedWindowSize(
            for: CGSize(width: 10, height: 600),
            displayScale: (x: 0.5, y: 0.5),
            minimumPinSize: minSize,
            maximumPinSize: maxSize
        )
        XCTAssertGreaterThanOrEqual(tallStrip.width, minSize.width)
        XCTAssertGreaterThanOrEqual(tallStrip.height, minSize.height)
        XCTAssertLessThanOrEqual(tallStrip.width, maxSize.width)
        XCTAssertLessThanOrEqual(tallStrip.height, maxSize.height,
                                 "minimumPinSize upscaling must not blow past maximumPinSize")

        let wideStrip = CropWindowGeometry.croppedWindowSize(
            for: CGSize(width: 800, height: 10),
            displayScale: (x: 0.5, y: 0.5),
            minimumPinSize: minSize,
            maximumPinSize: maxSize
        )
        XCTAssertGreaterThanOrEqual(wideStrip.width, minSize.width)
        XCTAssertGreaterThanOrEqual(wideStrip.height, minSize.height)
        XCTAssertLessThanOrEqual(wideStrip.width, maxSize.width,
                                 "minimumPinSize upscaling must not exceed maximumPinSize width")
        XCTAssertLessThanOrEqual(wideStrip.height, maxSize.height)

        let (_, stripView) = try makePin(width: 10, height: 600)
        let ideal = stripView.idealSize(fitting: maxSize)
        XCTAssertLessThanOrEqual(ideal.width, maxSize.width)
        XCTAssertLessThanOrEqual(ideal.height, maxSize.height)

        // End-to-end pin crop with extreme strip stays within screen visibleFrame and restores on undo.
        let (pin, view) = try makePin(width: 1000, height: 800)
        let visible = PinGeometry.visibleFrame(for: pin.panel.screen)
        let startFrame = NSRect(x: visible.minX + 40, y: visible.minY + 40, width: 400, height: 320)
        pin.setFrame(startFrame)
        let originalFrame = pin.panel.frame

        view.annotationStore.setCrop(CGRect(x: 0, y: 0, width: 10, height: 800))
        let screenMax = PinGeometry.maxPinSize(on: pin.panel.screen)
        XCTAssertLessThanOrEqual(pin.panel.frame.height, screenMax.height + 1)
        XCTAssertGreaterThanOrEqual(pin.panel.frame.minY, visible.minY - 1,
                                    "cropped pin window must remain clamped inside screen visibleFrame")

        view.annotationStore.undoManager.undo()
        XCTAssertEqual(pin.panel.frame, originalFrame, "undo restores exact pre-crop window frame")
    }
}
