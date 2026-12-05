import AppKit
import XCTest
@testable import PinboardKit

final class StatusPanelTests: XCTestCase {
    private let manager = PinWindowManager.shared
    private var controller: MenuBarController!
    private var host: NSWindow!
    private var anchor: NSButton!
    private var desktop: MenuBarTestDesktop!

    private func makeController(pasteboard: NSPasteboard = .general,
                                onOpenSettings: @escaping () -> Void = {}) -> MenuBarController {
        desktop = MenuBarTestDesktop()
        return MenuBarController(manager: manager, historyPasteboard: pasteboard,
                                 panel: desktop.makePanel(), onOpenSettings: onOpenSettings)
    }

    override func setUp() {
        super.setUp()
        manager.closeAll()
        controller = makeController()
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 800)
        host = NSWindow(contentRect: NSRect(x: screen.midX - 50, y: screen.maxY - 120, width: 100, height: 40),
                        styleMask: [.borderless], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        anchor = NSButton(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        anchor.title = "Pinboard"
        anchor.target = controller.statusItem.button?.target
        anchor.action = controller.statusItem.button?.action
        host.contentView = anchor
        host.orderFrontRegardless()
    }

    override func tearDown() {
        controller.popover.close()
        manager.onChange = nil
        manager.closeAll()
        host.close()
        controller = nil
        host = nil
        anchor = nil
        super.tearDown()
    }

    private func flushUpdates() {
        let updated = expectation(description: "next main queue update")
        DispatchQueue.main.async { updated.fulfill() }
        wait(for: [updated], timeout: 2)
    }

    private func buttons(in view: NSView) -> [NSButton] {
        (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
    }

    func testPanelFixtureIsIndependentOfDesktopActivation() {
        anchor.performClick(nil)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        XCTAssertTrue(controller.panel.isShown)
        desktop.resignActive?()
        XCTAssertFalse(controller.panel.isShown)
        XCTAssertNil(desktop.mouseDown)
        XCTAssertNil(desktop.resignActive)
    }

    func testSystemPanelObservesApplicationDeactivation() {
        let panel = MenuBarFloatingPanel()
        panel.show(relativeTo: anchor.bounds, of: anchor)
        XCTAssertTrue(panel.isShown)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        XCTAssertFalse(panel.isShown)
    }

    func testStatusItemOpensAPanelInsteadOfANestedMenu() throws {
        XCTAssertNil(controller.statusItem.menu)
        let statusButton = try XCTUnwrap(controller.statusItem.button)
        XCTAssertTrue(statusButton.target === controller)
        XCTAssertNotNil(statusButton.action)
        anchor.performClick(nil)
        XCTAssertTrue(controller.popover.isShown)
        anchor.performClick(nil)
        XCTAssertFalse(controller.popover.isShown)
    }

    func testStatusAnchorMouseDownKeepsPanelOpenUntilToggle() throws {
        anchor.performClick(nil)
        try clickVisible("History")
        let point = host.convertPoint(toScreen: anchor.convert(
            NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: nil))

        try XCTUnwrap(desktop.mouseDown)(point)
        XCTAssertTrue(controller.panel.isShown, "The status item's mouse-down must wait for its toggle action")
        anchor.performClick(nil)
        XCTAssertFalse(controller.panel.isShown, "The same click must close the panel without reopening it")

        anchor.performClick(nil)
        XCTAssertTrue(controller.panel.isShown)
        XCTAssertEqual(controller.activePage, .history)
    }

    func testGlobalClicksOutsideStatusAnchorStillDismissPanel() throws {
        let rect = host.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let points = [
            NSPoint(x: rect.minX - 1, y: rect.midY),
            NSPoint(x: rect.maxX + 1, y: rect.midY),
            NSPoint(x: rect.midX, y: rect.minY - 1),
            NSPoint(x: rect.midX, y: rect.maxY + 1)
        ]
        for point in points {
            anchor.performClick(nil)
            XCTAssertTrue(controller.panel.isShown)
            try XCTUnwrap(desktop.mouseDown)(point)
            XCTAssertFalse(controller.panel.isShown, "Outside click at \(point) must dismiss the panel")
        }
    }

    func testPopoverShrinksWhenReturningFromHistory() throws {
        anchor.performClick(nil)
        try assertPopoverFitsActivePage("initial-pins")
        try clickVisible("History")
        try assertPopoverFitsActivePage("history")
        try clickVisible("Pins")
        try assertPopoverFitsActivePage("returned-pins")
    }

    func testPopoverFitsRepeatedNavigationReopeningAndLiveListChanges() throws {
        anchor.performClick(nil)
        for cycle in 0..<3 {
            for index in 0..<8 {
                _ = manager.createPin(content: .text(NSAttributedString(string: "Pin \(index)")), textMode: .plainText)
            }
            try assertPopoverFitsActivePage("grown-pins-\(cycle)")
            try clickVisible("History")
            try assertPopoverFitsActivePage("shorter-history-\(cycle)")
            manager.closeAll()
            try assertPopoverFitsActivePage("history-after-inactive-pins-change-\(cycle)")
            try clickVisible("Pins")
            try assertPopoverFitsActivePage("empty-pins-\(cycle)")
            anchor.performClick(nil)
            anchor.performClick(nil)
            try assertPopoverFitsActivePage("reopened-pins-\(cycle)")
            for index in 0..<4 {
                _ = manager.createPin(content: .text(NSAttributedString(string: "Pin \(index)")), textMode: .plainText)
            }
            try assertPopoverFitsActivePage("regrown-pins-\(cycle)")
            try clickVisible("Close All")
            try assertPopoverFitsActivePage("closed-all-pins-\(cycle)")
        }
    }

    private func assertPopoverFitsActivePage(_ name: String,
                                            file: StaticString = #filePath, line: UInt = #line) throws {
        flushUpdates()
        let page = try XCTUnwrap(controller.popover.contentViewController, file: file, line: line)
        let window = try XCTUnwrap(page.view.window, file: file, line: line)
        window.contentView?.layoutSubtreeIfNeeded()
        let expected = page.preferredContentSize
        let pageInWindow = page.view.convert(page.view.bounds, to: nil)
        let topInset = window.frame.height - pageInWindow.maxY
        if let path = ProcessInfo.processInfo.environment["PINBOARD_TEST_ARTIFACTS"],
           let frameView = window.contentView?.superview {
            let directory = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let rep = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
            frameView.cacheDisplay(in: frameView.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent("popover-\(name).png"))
        }
        XCTAssertEqual(controller.popover.contentSize.height, expected.height, accuracy: 1,
                       "\(name): the outer popover must fit the active page", file: file, line: line)
        XCTAssertEqual(page.view.bounds.size, expected,
                       "\(name): the active page must not be stretched or clipped", file: file, line: line)
        XCTAssertLessThanOrEqual(window.frame.height - expected.height, 40,
                                 "\(name): only native border/arrow space may surround the page", file: file, line: line)
        XCTAssertGreaterThanOrEqual(window.frame.height, expected.height,
                                    "\(name): the window must not crop the active page", file: file, line: line)
        XCTAssertGreaterThanOrEqual(topInset, 0, file: file, line: line)
        XCTAssertLessThanOrEqual(topInset, 32,
                                 "\(name): unexpected blank space above the page (\(topInset) pt)", file: file, line: line)
    }

    func testPanelUsesCompactIconControlsWithAccessibleHelp() throws {
        controller.pinsViewController.reloadPins()
        let view = controller.pinsViewController.view
        view.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(view.frame.width, 400)
        for button in buttons(in: view).compactMap({ $0 as? PanelIconButton }) {
            XCTAssertNotNil(button.image)
            XCTAssertEqual(button.imagePosition, .imageOnly)
            XCTAssertFalse(button.toolTip?.isEmpty ?? true)
            XCTAssertFalse(button.accessibilityLabel()?.isEmpty ?? true)
            XCTAssertTrue((24...26).contains(button.frame.width))
            XCTAssertTrue((24...26).contains(button.frame.height))
        }
    }

    func testOpenPanelTracksExternalChangesAndKeepsOpenAfterPinActions() throws {
        let first = manager.createPin(content: .text(NSAttributedString(string: "first")), textMode: .plainText)
        anchor.performClick(nil)
        XCTAssertTrue(controller.popover.isShown)
        let panel = controller.pinsViewController
        let second = manager.createPin(content: .text(NSAttributedString(string: "second")), textMode: .plainText)
        flushUpdates()
        XCTAssertEqual(panel.rows.map(\.pinID), [first.id, second.id])
        panel.rows[1].visibilityButton.performClick(nil)
        XCTAssertTrue(controller.popover.isShown)
        XCTAssertFalse(second.isPinVisible)
        panel.rows[1].visibilityButton.performClick(nil)
        XCTAssertTrue(controller.popover.isShown)
        XCTAssertTrue(second.isPinVisible)
        panel.rows[1].closeButton.performClick(nil)
        XCTAssertTrue(controller.popover.isShown)
        XCTAssertEqual(panel.rows.map(\.pinID), [first.id])
        first.closePin()
        flushUpdates()
        XCTAssertTrue(panel.rows.isEmpty)
        XCTAssertEqual(panel.view.accessibilityLabel(), "Pins: 0 total, 0 visible")
        XCTAssertTrue(controller.popover.isShown)
    }

    func testContentChangeRefreshesWithoutAHistoryStore() throws {
        let pin = manager.createPin(content: .text(NSAttributedString(string: "old")), textMode: .plainText)
        let text = try XCTUnwrap(pin.contentView as? TextPinView)
        text.beginEditing(at: nil)
        anchor.performClick(nil)
        // Modify storage and signal the same content notification used by edits
        // and image arrivals, without moving keyboard focus away from the panel.
        text.editableTextView.textStorage?.setAttributedString(NSAttributedString(string: "new"))
        pin.contentDidChange()
        flushUpdates()
        XCTAssertEqual(controller.pinsViewController.rows.first?.titleLabel.stringValue, "new")
    }

    func testHistoryStaysInTheSamePopoverAndSettingsDismissesIt() throws {
        controller.popover.close()
        manager.onChange = nil
        var settings = 0
        controller = makeController { settings += 1 }
        anchor.target = controller
        anchor.performClick(nil)
        let window = controller.pinsViewController.view.window
        try XCTUnwrap(buttons(in: controller.pinsViewController.view).first { $0.identifier?.rawValue == "History" }).performClick(nil)
        XCTAssertTrue(controller.popover.isShown)
        let history = try XCTUnwrap(controller.historyViewController)
        XCTAssertTrue(controller.popover.contentViewController === history)
        XCTAssertFalse(history === controller.pinsViewController)
        XCTAssertTrue(history.view.window === window)
        let settingsIndex = try XCTUnwrap(history.toolbar.appMenu.items.firstIndex { $0.identifier?.rawValue == "Settings" })
        history.toolbar.appMenu.performActionForItem(at: settingsIndex)
        XCTAssertEqual(settings, 1)
        XCTAssertFalse(controller.popover.isShown)
    }

    func testEscapeDismissesThePanel() throws {
        anchor.performClick(nil)
        XCTAssertTrue(controller.popover.isShown)
        let window = try XCTUnwrap(controller.pinsViewController.view.window)
        window.makeKey()
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.sendEvent(escape)
        XCTAssertFalse(controller.popover.isShown)
    }

    func testEscapeFromHistorySearchDismissesThePopover() throws {
        anchor.performClick(nil)
        try clickVisible("History")
        let history = try XCTUnwrap(controller.historyViewController)
        let window = try XCTUnwrap(history.view.window)
        window.makeFirstResponder(history.searchField)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.sendEvent(escape)
        XCTAssertFalse(controller.popover.isShown)
    }

    func testPinPreviewsRefreshWhenPanelAppearanceChanges() throws {
        _ = manager.createPin(content: .text(NSAttributedString(string: "Appearance preview")), textMode: .plainText)
        anchor.performClick(nil)
        let pins = controller.pinsViewController
        pins.view.appearance = NSAppearance(named: .aqua)
        flushUpdates()
        let light = try XCTUnwrap(pins.rows.first?.previewView.image?.pngData())
        pins.view.appearance = NSAppearance(named: .darkAqua)
        flushUpdates()
        XCTAssertNotEqual(light, pins.rows.first?.previewView.image?.pngData())
        XCTAssertEqual(manager.count, 1)
    }

    func testHistoryActionsAndReturnUseOnePopoverWindow() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        defer {
            manager.closeAll()
            manager.historyStore = nil
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let store = HistoryStore(directory: directory)
        manager.historyStore = store
        let id = try store.upsert(content: .text(NSAttributedString(string: "Saved note")), textMode: .plainText)
        controller = makeController(pasteboard: pasteboard)
        anchor.target = controller
        anchor.performClick(nil)
        let window = controller.pinsViewController.view.window
        try XCTUnwrap(buttons(in: controller.pinsViewController.view).first { $0.identifier?.rawValue == "History" }).performClick(nil)
        let history = try XCTUnwrap(controller.historyViewController)
        history.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertEqual(history.model?.selection, id)
        try XCTUnwrap(buttons(in: history.view).first { $0.identifier?.rawValue == "Copy" }).performClick(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), "Saved note")
        try XCTUnwrap(buttons(in: history.view).first { $0.identifier?.rawValue == "Pin Again" }).performClick(nil)
        flushUpdates()
        XCTAssertTrue(controller.popover.isShown)
        XCTAssertTrue(history.view.window === window)
        XCTAssertEqual(manager.count, 1)
        try XCTUnwrap(buttons(in: history.view).first { $0.identifier?.rawValue == "Back" }).performClick(nil)
        try XCTUnwrap(buttons(in: history.view).first { $0.identifier?.rawValue == "Pins" }).performClick(nil)
        XCTAssertTrue(controller.popover.contentViewController === controller.pinsViewController)
        XCTAssertEqual(controller.pinsViewController.rows.count, 1)
        XCTAssertTrue(controller.popover.isShown)
    }

    func testMenuBarStatesRenderInLightAndDarkAppearance() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let originalAppearance = NSApp.appearance
        defer {
            controller.popover.close()
            manager.closeAll()
            manager.historyStore = nil
            NSApp.appearance = originalAppearance
            try? FileManager.default.removeItem(at: directory)
        }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            controller.popover.close()
            manager.closeAll()
            NSApp.appearance = NSAppearance(named: appearance)
            let store = HistoryStore(directory: directory.appendingPathComponent(name))
            manager.historyStore = store
            controller = makeController()
            anchor.target = controller
            anchor.performClick(nil)
            try capture("empty-pins-\(name)")
            try clickVisible("History")
            let history = try XCTUnwrap(controller.historyViewController)
            try capture("empty-history-\(name)")
            let textID = try store.upsert(content: .text(NSAttributedString(string:
                "# Release checklist\n\n- Verify the menu bar\n- Preview saved content\n\n**Ready to ship.**")), textMode: .markdown)
            let picture = ImagePinView(image: TestImage.make(width: 400, height: 240, color: .systemTeal))
            picture.annotationStore.add(Annotation(tool: .arrow,
                points: [CGPoint(x: 60, y: 60), CGPoint(x: 310, y: 175)],
                style: AnnotationStyle(colorHex: "#FFFFFF", lineWidth: 6, fontSize: 18)))
            let state = picture.captureState()
            let imageID = try store.upsert(content: state.content, annotationData: state.annotationData)
            _ = try store.upsert(content: .text(NSAttributedString(string: String(repeating: "设计笔记 👩🏽‍💻 A long title ", count: 8))))
            try capture("history-\(name)")
            if let hoveredHistoryRow = history.tableView.view(atColumn: 0, row: 0, makeIfNecessary: false) as? HistoryRowView {
                hoveredHistoryRow.isHovered = true
                try capture("hovered-history-\(name)")
                hoveredHistoryRow.isHovered = false
            }
            history.searchField.stringValue = "checklist"
            history.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: history.searchField))
            XCTAssertEqual(history.records.map(\.id), [textID])
            try capture("search-\(name)")
            history.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            try capture("text-detail-\(name)")
            try clickVisible("Back")
            history.searchField.stringValue = "no-match"
            history.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: history.searchField))
            try capture("empty-search-\(name)")
            history.searchField.stringValue = ""
            history.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: history.searchField))
            history.tableView.selectRowIndexes(IndexSet(integer: try XCTUnwrap(history.records.firstIndex { $0.id == imageID })), byExtendingSelection: false)
            try capture("image-detail-\(name)")
            try clickVisible("Back")
            try clickVisible("Clear History")
            try capture("clear-confirmation-\(name)")
            try clickVisible("Cancel")
            try clickVisible("Pins")
            _ = manager.createPin(content: .text(NSAttributedString(string: "Meeting notes\nShip the menu bar update")), textMode: .plainText)
            let imagePin = manager.createPin(content: .image(TestImage.make(width: 400, height: 240, color: .systemTeal)))
            imagePin.hidePin()
            flushUpdates()
            try capture("pins-\(name)")
            if let firstPinRow = controller.pinsViewController.rows.first {
                firstPinRow.isHovered = true
                try capture("hovered-pins-\(name)")
                firstPinRow.isHovered = false
            }
            for index in 0..<12 {
                _ = manager.createPin(content: .text(NSAttributedString(string: "\(index) · " + String(repeating: "Long title 中文 👩🏽‍💻 ", count: 12))), textMode: .plainText)
            }
            flushUpdates()
            let pins = controller.pinsViewController
            pins.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 180))
            try capture("long-pins-\(name)")
            XCTAssertLessThanOrEqual(pins.view.bounds.height, 560)
            try clickVisible("History")
            history.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 100))
            try capture("long-history-\(name)")
            let origin = history.scrollView.contentView.bounds.origin.y
            try store.upsert(id: textID, content: .text(NSAttributedString(string: "Updated while open")))
            XCTAssertEqual(history.scrollView.contentView.bounds.origin.y, origin, accuracy: 1)
        }
    }

    private func clickVisible(_ identifier: String) throws {
        let root = try XCTUnwrap(controller.popover.contentViewController?.view)
        try XCTUnwrap(buttons(in: root).first { $0.identifier?.rawValue == identifier && !$0.isHiddenOrHasHiddenAncestor }).performClick(nil)
    }

    private func capture(_ name: String) throws {
        try assertPopoverFitsActivePage(name)
        XCTAssertTrue(controller.popover.isShown)
        let view = try XCTUnwrap(controller.popover.contentViewController?.view)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        // NSSearchField owns native search/cancel buttons with internal cell
        // titles. The app's navigation and action controls are PanelIconButton.
        let actions = buttons(in: view).compactMap { $0 as? PanelIconButton }
        XCTAssertFalse(actions.isEmpty)
        for identifier in ["Pins", "History", "Pin Clipboard", "App Menu"] {
            XCTAssertNotNil(buttons(in: view).first { $0.identifier?.rawValue == identifier && !$0.isHiddenOrHasHiddenAncestor },
                            "\(name): header must expose \(identifier)")
        }
        for button in actions where !button.isHiddenOrHasHiddenAncestor {
            XCTAssertTrue(button.title.isEmpty, "\(name): \(type(of: button)), title=\(button.title)")
            XCTAssertNotNil(button.image)
            XCTAssertFalse(button.toolTip?.isEmpty ?? true, "\(name): \(type(of: button)), title=\(button.title)")
            XCTAssertFalse(button.accessibilityLabel()?.isEmpty ?? true)
            if button.enclosingScrollView == nil {
                XCTAssertTrue(view.bounds.contains(button.convert(button.bounds, to: view)), "\(name): \(button.identifier?.rawValue ?? "")")
            }
        }
        let navigation = buttons(in: view).filter { ["Pins", "History"].contains($0.identifier?.rawValue ?? "") }
        XCTAssertEqual(navigation.filter { $0.state == .on }.count, 1)
        if let path = ProcessInfo.processInfo.environment["PINBOARD_TEST_ARTIFACTS"] {
            let directory = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent("\(name).png"))
        }
    }

    func testPanelSnapshotHasVisibleControlsAndPreviews() throws {
        _ = manager.createPin(content: .text(NSAttributedString(string: "Meeting notes\nShip the pins panel")), textMode: .plainText)
        let image = manager.createPin(content: .image(TestImage.make(width: 400, height: 240, color: .systemBlue)))
        image.hidePin()
        anchor.performClick(nil)
        XCTAssertTrue(controller.popover.isShown)
        let view = controller.pinsViewController.view
        flushUpdates()
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        for button in buttons(in: view) {
            let frame = button.convert(button.bounds, to: view)
            XCTAssertTrue(view.bounds.contains(frame), "\(button.title) must fit inside the panel: \(frame)")
            XCTAssertGreaterThan(frame.width, 20)
        }
        if let path = ProcessInfo.processInfo.environment["PINBOARD_TEST_ARTIFACTS"] {
            let directory = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent("pins-panel.png"))
        }
    }

    func testReopeningOnHistoryFlushesPendingPinEditsAndPreservesNavigationSelection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            manager.closeAll()
            manager.historyStore = nil
            try? FileManager.default.removeItem(at: directory)
        }
        let store = HistoryStore(directory: directory)
        manager.historyStore = store
        let pin = manager.createPin(content: .text(NSAttributedString(string: "Initial")), textMode: .plainText)
        let recordID = try XCTUnwrap(pin.historyRecordID)

        anchor.performClick(nil)
        try clickVisible("History")
        let history = try XCTUnwrap(controller.historyViewController)
        let pinsButtons = buttons(in: controller.pinsViewController.view).filter {
            ["Pins", "History"].contains($0.identifier?.rawValue ?? "")
        }
        XCTAssertEqual(pinsButtons.filter { $0.state == .on }.map { $0.identifier?.rawValue }, ["Pins"],
                       "leaving Pins for History must not leave both navigation icons selected on the Pins toolbar")

        // Close while on History, edit the live pin without flushing the debounce, then reopen.
        anchor.performClick(nil)
        XCTAssertFalse(controller.popover.isShown)
        let textView = try XCTUnwrap(pin.contentView as? TextPinView)
        textView.beginEditing(at: nil)
        textView.editableTextView.insertText("Edited while closed", replacementRange: NSRange(location: 0, length: 7))

        anchor.performClick(nil)
        XCTAssertTrue(controller.popover.isShown)
        XCTAssertEqual(store.record(id: recordID)?.text, "Edited while closed",
                       "reopening on History must flush pending pin edits")
        XCTAssertEqual(history.records.first?.text, "Edited while closed")

        try clickVisible("Pins")
        let historyButtons = buttons(in: history.view).filter {
            ["Pins", "History"].contains($0.identifier?.rawValue ?? "")
        }
        XCTAssertEqual(historyButtons.filter { $0.state == .on }.map { $0.identifier?.rawValue }, ["History"],
                       "returning to Pins must not leave both navigation icons selected on the History toolbar")
    }

    func testBorderlessFloatingGlassPanelTopAnchoringAndRowInteractions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        defer {
            controller.panel.close()
            manager.closeAll()
            manager.historyStore = nil
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let store = HistoryStore(directory: directory)
        manager.historyStore = store
        controller = makeController(pasteboard: pasteboard)
        anchor.target = controller

        anchor.performClick(nil)
        let window = controller.panel.window
        XCTAssertTrue(window.styleMask.contains(.borderless))
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.frame.height, controller.pinsViewController.preferredContentSize.height, accuracy: 0.5)
        let anchoredTopY = window.frame.maxY

        // Adding a pin grows downward while keeping the top edge anchored below the menu bar.
        let hiddenPin = manager.createPin(content: .text(NSAttributedString(string: "Click card to reveal")), textMode: .plainText)
        hiddenPin.hidePin()
        flushUpdates()
        XCTAssertEqual(window.frame.maxY, anchoredTopY, accuracy: 1)
        XCTAssertFalse(hiddenPin.isPinVisible)

        // Clicking the card body directly reveals the hidden pin.
        let row = try XCTUnwrap(controller.pinsViewController.rows.first)
        let clickPoint = row.convert(NSPoint(x: 24, y: 24), to: nil)
        let mouseUp = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: clickPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        row.mouseUp(with: mouseUp)
        XCTAssertTrue(hiddenPin.isPinVisible)

        // Hover quick actions on HistoryRowView copy and re-pin directly from the list.
        try clickVisible("History")
        let history = try XCTUnwrap(controller.historyViewController)
        history.tableView.layoutSubtreeIfNeeded()
        let historyRow = try XCTUnwrap(history.tableView.view(atColumn: 0, row: 0, makeIfNecessary: true) as? HistoryRowView)
        historyRow.isHovered = true
        historyRow.quickCopyButton.performClick(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), "Click card to reveal")
        historyRow.quickPinButton.performClick(nil)
        XCTAssertEqual(manager.count, 2)
        XCTAssertNil(history.model?.selection, "Quick actions must not force open the detail view")

        // Escape clears an active search query first, then closes on the next Escape.
        window.makeFirstResponder(history.searchField)
        history.searchField.stringValue = "Click"
        history.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: history.searchField))
        let escape = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53
        ))
        window.sendEvent(escape)
        XCTAssertTrue(controller.panel.isShown)
        XCTAssertEqual(history.searchField.stringValue, "")
        window.sendEvent(escape)
        XCTAssertFalse(controller.panel.isShown)
    }
}
