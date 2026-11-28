import AppKit
import XCTest
@testable import PinboardKit

final class SharedUIComponentsTests: XCTestCase {
    func testColorPickerPreservesLowercaseHexDuringTyping() {
        let picker = ColorPickerView(clearTitle: nil)
        var picked: [NSColor] = []
        picker.onPick = { picked.append($0) }

        picker.hexField.stringValue = "#112233"
        XCTAssertTrue(picker.applyHexField())
        XCTAssertEqual(picker.hexField.stringValue, "#112233", "typing 6-digit hex must not rewrite the field mid-edit")
        XCTAssertEqual(picked.count, 1)

        picker.hexField.stringValue = "#11223380"
        XCTAssertTrue(picker.applyHexField())
        XCTAssertEqual(picker.hexField.stringValue, "#11223380")
        XCTAssertEqual(picked.count, 2)
        XCTAssertEqual(picked.last?.usingColorSpace(.sRGB)?.alphaComponent ?? 0, 128.0 / 255.0, accuracy: 0.01)
    }

    func testFontControlsViewFormatsAndSyncsFamilyAndSize() {
        let controls = FontControlsView(
            familyWidth: 120,
            sizeWidth: 54,
            presetSizes: [12, 14, 18],
            minSize: 6,
            maxSize: 200,
            showsStepper: true
        )
        controls.sync(family: "Helvetica", size: 14)
        XCTAssertEqual(controls.sizeCombo.stringValue, "14")
        XCTAssertEqual(controls.sizeStepper?.doubleValue, 14)

        controls.sync(family: "Helvetica", size: 14.5)
        XCTAssertEqual(controls.sizeCombo.stringValue, "14.5")
    }

    func testScreenGeometryClampsOriginWithinVisibleMargin() {
        let visible = NSRect(x: 100, y: 50, width: 1000, height: 700)
        let clampedLow = ScreenGeometry.clampedFrame(NSRect(x: 10, y: 0, width: 200, height: 100), in: visible, margin: 8)
        XCTAssertEqual(clampedLow.origin, NSPoint(x: 108, y: 58))

        let clampedHigh = ScreenGeometry.clampedFrame(NSRect(x: 1050, y: 720, width: 200, height: 100), in: visible, margin: 8)
        XCTAssertEqual(clampedHigh.origin, NSPoint(x: 892, y: 642))
    }

    func testToolbarPanelForwardsCancelOperationToHostWindow() {
        final class MockHostWindow: NSWindow, ToolbarHostingWindow {
            var cancelCount = 0
            func forwardToolbarMagnify(_ event: NSEvent) {}
            func cancelToolbarEditing() { cancelCount += 1 }
        }

        let host = MockHostWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let toolbar = AttachedToolbar()
        toolbar.show(attachedTo: host)
        defer { toolbar.hide() }

        toolbar.panel.cancelOperation(nil)
        XCTAssertEqual(host.cancelCount, 1)
    }
}
