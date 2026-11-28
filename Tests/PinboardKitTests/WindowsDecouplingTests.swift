import AppKit
import XCTest
@testable import PinboardKit

final class WindowsDecouplingTests: XCTestCase {
    private final class StubPinView: NSView, PinContentDisplaying {
        weak var pinController: PinWindowController?
        var supportsZoom: Bool
        var hasOpaqueIntrinsicContent: Bool
        var preferredPaperColor: NSColor?
        var textValue: String
        var didInstallCount = 0

        init(
            text: String = "stub",
            supportsZoom: Bool = false,
            hasOpaqueIntrinsicContent: Bool = false,
            preferredPaperColor: NSColor? = nil
        ) {
            self.textValue = text
            self.supportsZoom = supportsZoom
            self.hasOpaqueIntrinsicContent = hasOpaqueIntrinsicContent
            self.preferredPaperColor = preferredPaperColor
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
        var previewTitle: String { textValue }
        func menuPreview(fitting maxSize: CGSize) -> NSImage? { nil }
        func idealSize(fitting maxSize: CGSize) -> CGSize { CGSize(width: 220, height: 120) }
        func currentContent() -> PinContent { .text(NSAttributedString(string: textValue)) }
        @discardableResult func copy(to pasteboard: NSPasteboard) -> Bool { true }
        func didInstallInWindow(imageLoader: RemoteImageFetching) { didInstallCount += 1 }
    }

    func testIsolatedPinWindowManagerWorksWithoutConcreteContentViews() {
        let suite = "PinboardWindowsDecoupling.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)

        var createdView: StubPinView?
        let factory = PinContentFactory(
            makeView: { content, _, _, _ in
                let text: String
                if case .text(let attributed) = content { text = attributed.string } else { text = "img" }
                let view = StubPinView(text: text, supportsZoom: content.kind == .image, preferredPaperColor: .systemTeal)
                createdView = view
                return view
            },
            readClipboard: { .text(NSAttributedString(string: "from-stub-clipboard")) }
        )
        let manager = PinWindowManager(contentFactory: factory, preferences: prefs, installSystemMonitors: false)
        defer { manager.closeAll() }

        XCTAssertTrue(manager.pasteFromClipboard())
        XCTAssertEqual(manager.count, 1)
        XCTAssertEqual(createdView?.didInstallCount, 1)
        XCTAssertEqual(manager.pins.first?.rootView.themedBackground, .systemTeal)
        XCTAssertFalse(manager.pins.first?.supportsZoom ?? true)
    }

    func testHistoryStoreSwapCancelsPendingDebouncedWritesForPreviousStore() throws {
        let dirA = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dirB = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }
        let storeA = HistoryStore(directory: dirA)
        let storeB = HistoryStore(directory: dirB)
        let suite = "PinboardWindowsDecoupling.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let stubView = StubPinView(text: "v1")
        let factory = PinContentFactory(makeView: { _, _, _, _ in stubView }, readClipboard: { nil })
        let manager = PinWindowManager(contentFactory: factory, preferences: Preferences(defaults: defaults), installSystemMonitors: false)
        defer { manager.closeAll() }

        manager.historyWriteDelay = 0.08
        manager.historyStore = storeA
        let pin = manager.createPin(content: .text(NSAttributedString(string: "v1")))
        let recordID = try XCTUnwrap(pin.historyRecordID)

        stubView.textValue = "v2-pending"
        pin.contentDidChange()
        manager.historyStore = storeB

        let done = expectation(description: "debounce window elapsed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { done.fulfill() }
        wait(for: [done], timeout: 2)

        XCTAssertNil(storeB.record(id: recordID), "pending debounced write from previous store must not bleed into new store")
        XCTAssertEqual(storeA.record(id: recordID)?.text, "v1")
    }

    func testResetPointerStateCancelsTransientZoomBadgeWhenPointerOutside() {
        let root = PinRootView()
        root.supportsZoom = true
        root.showZoomFeedback(percent: 150)
        XCTAssertNotEqual(root.zoomBadgeState, .hidden)

        root.resetPointerState()
        XCTAssertEqual(root.zoomBadgeState, .hidden)
    }
}
