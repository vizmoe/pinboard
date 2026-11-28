import AppKit
import Carbon
import SafeImageDownload
import XCTest
@testable import PinboardKit

final class CorePrimitivesTests: XCTestCase {
    func testPreferencesInitWithIsolatedDefaultsAndAtomicHotkeyBroadcast() {
        let suiteName = "PinboardCorePrimitivesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = Preferences(defaults: defaults)
        var notifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: Preferences.didChange, object: prefs, queue: nil
        ) { _ in
            notifications += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let custom = Shortcut(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(cmdKey | shiftKey))
        prefs.setHotkey(custom)
        XCTAssertEqual(notifications, 1, "setHotkey must post one atomic notification")
        XCTAssertEqual(prefs.hotkeyShortcut, custom)

        prefs.setHotkey(nil)
        XCTAssertEqual(notifications, 2)
        XCTAssertNil(prefs.hotkeyShortcut)

        let reloaded = Preferences(defaults: defaults)
        XCTAssertNil(reloaded.hotkeyShortcut)
    }

    func testPreferencesIgnoresOutOfRangePersistedHotkeyIntegers() {
        let suiteName = "PinboardCorePrimitivesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(-1, forKey: "hotkey.keyCode")
        defaults.set(-99, forKey: "hotkey.modifiers")
        let prefs = Preferences(defaults: defaults)
        XCTAssertEqual(prefs.hotkeyKeyCode, Preferences.defaultHotkeyKeyCode)
        XCTAssertEqual(prefs.hotkeyModifiers, Preferences.defaultHotkeyModifiers)
    }

    func testColorHexSafelyHandlesPatternColor() {
        let pattern = NSColor(patternImage: TestImage.make(width: 4, height: 4, color: .red))
        XCTAssertEqual(pattern.hexString, "#000000")
        XCTAssertEqual(NSColor(rgb: 0x272E33).hexString, "#272E33")
    }

    func testHTMLImagesIgnoresDataSrcAndHandlesMixedCaseTags() {
        let html = #"<Img data-src="https://wrong.example/placeholder.png" src="https://right.example/real.png" Style="opacity: 1">"#
        XCTAssertEqual(HTMLImages.sources(in: Data(html.utf8)) as [String?], ["https://right.example/real.png"])

        let hidden = #"<Img data-src="https://wrong.example/a.png" src="https://right.example/b.png" Style="Display: None">"#
        XCTAssertEqual(HTMLImages.sources(in: Data(hidden.utf8)) as [String?], [nil])
    }

    func testDeferredImagesDataURISafelyRejectsMalformedInputs() {
        XCTAssertNil(DeferredImages.dataURI("a,b"))
        XCTAssertNil(DeferredImages.dataURI("data:"))
        XCTAssertNil(DeferredImages.dataURI("https://example.com/a,b"))
        XCTAssertNil(DeferredImages.dataURI("data:text/plain;base64,SGVsbG8="))
    }

    func testHistoryStoreLoadSweepsOrphanedStagingDirectories() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let orphan = directory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)

        let store = HistoryStore(directory: directory)
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    func testPinSnapshotDecodesLegacyJSONWithoutTextMode() throws {
        let legacyJSON = """
        {
          "id": "00000000-0000-0000-0000-000000000001",
          "kind": "text",
          "plainText": "legacy",
          "frame": { "x": 0, "y": 0, "width": 200, "height": 100 },
          "isHidden": false,
          "opacity": 1.0
        }
        """
        let snapshot = try JSONDecoder().decode(PinSnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(snapshot.textMode, .richText)
        guard case .text(let attributed)? = snapshot.makeContent() else {
            return XCTFail("expected text content")
        }
        XCTAssertEqual(attributed.string, "legacy")
    }

    func testSafeImageDownloadRejectsNullArguments() {
        XCTAssertEqual(pinboard_image_address_is_public(nil), 0)
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        XCTAssertNotEqual(pinboard_download_image(nil, 1024, &bytes, &count), 0)
        XCTAssertNotEqual(pinboard_download_image("https://example.com/a.png", 0, &bytes, &count), 0)
        XCTAssertNotEqual(pinboard_download_image("https://example.com/a.png", 1024, nil, &count), 0)
    }
}
