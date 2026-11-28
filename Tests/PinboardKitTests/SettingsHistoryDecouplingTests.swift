import AppKit
import Carbon
import XCTest
@testable import PinboardKit

final class SettingsHistoryDecouplingTests: XCTestCase {
    func testHistoryViewModelRendersAnnotatedImageHeadlesslyWithoutImagePinView() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = HistoryStore(directory: dir)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }

        let manager = PinWindowManager(
            contentFactory: PinContentFactory(
                makeView: { _, _, _, _ in fatalError("headless rendering must not build views") },
                readClipboard: { nil }
            ),
            installSystemMonitors: false
        )
        let model = HistoryViewModel(store: store, manager: manager, pasteboard: pasteboard)

        let base = TestImage.make(width: 200, height: 100, color: .white)
        let annotation = Annotation(
            tool: .highlight,
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 100)],
            style: AnnotationStyle(colorHex: "#FF0000", lineWidth: 12, fontSize: 18)
        )
        let payload = AnnotationStore.Payload(
            annotations: [annotation],
            cropRect: CGRect(x: 50, y: 20, width: 100, height: 60)
        )
        let annotationData = try JSONEncoder().encode(payload)
        let state = PinContentState(content: .image(base), annotationData: annotationData)

        let full = try XCTUnwrap(model.renderedImage(from: state))
        XCTAssertEqual(full.pixelSize.width, 100, accuracy: 1)
        XCTAssertEqual(full.pixelSize.height, 60, accuracy: 1)

        let preview = try XCTUnwrap(model.renderedImage(from: state, fitting: CGSize(width: 60, height: 60)))
        XCTAssertLessThanOrEqual(preview.size.width, 60.5)
        XCTAssertLessThanOrEqual(preview.size.height, 60.5)

        let corruptState = PinContentState(content: .image(base), annotationData: Data("broken".utf8))
        XCTAssertThrowsError(try model.renderedImage(from: corruptState))
    }

    func testEmptyHistoryCannotEnterClearConfirmationOrOverlapFooter() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = HistoryStore(directory: dir)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }

        let model = HistoryViewModel(store: store, manager: PinWindowManager.shared, pasteboard: pasteboard)
        let panel = HistoryPanelViewController(model: model)
        panel.reloadHistory()

        // Calling requestClear on empty history must remain in .list with footer hidden.
        panel.requestClear()
        XCTAssertEqual(panel.viewState, .list)
        XCTAssertTrue(panel.footer.isHidden)
        XCTAssertFalse(panel.emptyStateView.isHidden)

        // If the last record is deleted while confirming clear, reload resets to .list.
        let id = try store.upsert(content: .text(NSAttributedString(string: "Temp")))
        model.selection = id
        panel.requestClear()
        XCTAssertEqual(panel.viewState, .confirmingClear)
        XCTAssertNil(model.selection, "entering clear confirmation must clear active selection")

        try store.delete(id: id)
        XCTAssertEqual(panel.viewState, .list, "emptying history must cancel clear confirmation")
        XCTAssertTrue(panel.footer.isHidden)
    }

    func testSettingsAtomicHotkeyRegistrationConflictAndRecorderSuspension() throws {
        let suiteName = "PinboardSettingsDecoupling-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = Preferences(defaults: defaults)

        var notifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: Preferences.didChange,
            object: preferences,
            queue: nil
        ) { _ in notifications += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        var shouldAccept = true
        var resumeCalls = 0
        var registered: [Shortcut] = []
        let actions = SettingsActions(
            registerShortcut: { shortcut in
                registered.append(shortcut)
                return shouldAccept
            },
            suspendHotKey: {},
            resumeHotKey: { resumeCalls += 1 },
            hasBackgroundGestureAccess: { true },
            requestBackgroundGestureAccess: { true }
        )

        let custom = Shortcut(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(cmdKey | shiftKey))
        let error = SettingsView.applyShortcut(custom, preferences: preferences, actions: actions)
        XCTAssertNil(error)
        XCTAssertEqual(registered, [custom])
        XCTAssertEqual(preferences.hotkeyShortcut, custom)
        XCTAssertEqual(notifications, 1, "atomic setHotkey must emit a single Preferences.didChange notification")

        // Rejected shortcut leaves previous binding untouched and resumes prior hotkey.
        shouldAccept = false
        let conflicting = Shortcut(keyCode: UInt32(kVK_ANSI_L), carbonModifiers: UInt32(cmdKey | shiftKey))
        let conflictError = SettingsView.applyShortcut(conflicting, preferences: preferences, actions: actions)
        XCTAssertNotNil(conflictError)
        XCTAssertEqual(preferences.hotkeyShortcut, custom)
        XCTAssertEqual(resumeCalls, 1)

        // Clearing disables hotkey cleanly.
        let clearError = SettingsView.applyShortcut(nil, preferences: preferences, actions: actions)
        XCTAssertNil(clearError)
        XCTAssertNil(preferences.hotkeyShortcut)
        XCTAssertFalse(preferences.hotkeyEnabled)

        // ShortcutRecorderView notifies recording state transitions cleanly.
        let recorder = ShortcutRecorderView()
        var states: [Bool] = []
        recorder.onRecordingChange = { states.append($0) }
        let down = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        recorder.mouseDown(with: down)
        let esc = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: UInt16(kVK_Escape)
        ))
        recorder.keyDown(with: esc)
        XCTAssertEqual(states, [true, false])
    }
}
