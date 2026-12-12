import AppKit
import XCTest
@testable import PinboardKit

/// History ↔ pin association: a pin's record tracks its *latest* content, and
/// re-pinning a record yields an independent window + a new record.
final class HistorySyncTests: XCTestCase {
    private var manager: PinWindowManager { PinWindowManager.shared }
    private var directory: URL!
    private var store: HistoryStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = HistoryStore(directory: directory)
        manager.historyStore = store
    }

    override func tearDown() {
        manager.onCloseSaveFailure = nil
        manager.closeAll(force: true)
        manager.historyStore = nil
        manager.onHistoryError = nil
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func makePin() throws -> PinWindowController {
        let text = NSAttributedString(string: "original", attributes: TextDefaults.attributes)
        return manager.createPin(content: .text(text))
    }

    func testNewPinCreatesRecord() throws {
        let pin = try makePin()
        XCTAssertNotNil(pin.historyRecordID)
        XCTAssertEqual(store.records.count, 1)
        XCTAssertEqual(store.records[0].text, "original")
    }

    func testFailedInitialSaveReportsErrorAndCanRetryForTheSamePin() throws {
        try Data("blocked".utf8).write(to: directory)
        var errors: [Error] = []
        manager.onHistoryError = { errors.append($0) }

        let pin = try makePin()
        let recordID = try XCTUnwrap(pin.historyRecordID)
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(pin.isPinVisible, "a history failure must not discard the live pin")

        try FileManager.default.removeItem(at: directory)
        manager.flushHistorySync(for: pin)
        XCTAssertEqual(store.records.map(\.id), [recordID])
        XCTAssertEqual(store.record(id: recordID)?.text, "original")
        XCTAssertEqual(errors.count, 1)
    }

    func testEditSyncsToSameRecord() throws {
        let pin = try makePin()
        let recordID = try XCTUnwrap(pin.historyRecordID)
        let view = try XCTUnwrap(pin.contentView as? TextPinView)

        view.beginEditing(at: nil)
        let textView = view.editableTextView
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        textView.insertText(" +edited", replacementRange: textView.selectedRange())
        manager.flushHistorySync(for: pin)

        XCTAssertEqual(store.records.count, 1, "edits update the record instead of appending")
        XCTAssertEqual(store.record(id: recordID)?.text, "original +edited")
    }

    func testFormatEditSyncsToRecord() throws {
        let pin = try makePin()
        let recordID = try XCTUnwrap(pin.historyRecordID)
        let view = try XCTUnwrap(pin.contentView as? TextPinView)
        view.beginEditing(at: nil)
        view.editableTextView.setSelectedRange(NSRange(location: 0, length: 4))
        TextFormatter(textView: view.editableTextView).setAttribute(.backgroundColor, value: NSColor.systemYellow)
        manager.flushHistorySync(for: pin)

        guard case .text(let stored) = store.entry(id: recordID)?.content else { return XCTFail() }
        XCTAssertNotNil(stored.attribute(.backgroundColor, at: 0, effectiveRange: nil),
                        "record holds the latest RTF state")
    }

    func testClosedPinKeepsItsRecord() throws {
        let pin = try makePin()
        let recordID = try XCTUnwrap(pin.historyRecordID)
        pin.closePin()
        XCTAssertNotNil(store.record(id: recordID), "closing a pin keeps the history entry")
    }

    func testFlushingAndClosingUnchangedPinDoesNotRewriteHistory() throws {
        let pin = try makePin()
        let id = try XCTUnwrap(pin.historyRecordID)
        let saved = try XCTUnwrap(store.record(id: id))
        var writes = 0
        store.onChange = { writes += 1 }

        manager.flushAllHistorySyncs()
        manager.flushHistorySync(for: pin)
        pin.closePin()

        XCTAssertEqual(writes, 0)
        XCTAssertEqual(store.record(id: id), saved, "closing must not refresh retention or reorder history")
    }

    func testRepeatedEditsFlushOnceAndClosingDoesNotRepeatTheSave() throws {
        let pin = try makePin()
        let view = try XCTUnwrap(pin.contentView as? TextPinView)
        var writes = 0
        store.onChange = { writes += 1 }
        view.beginEditing(at: nil)
        for text in ["first", "latest"] {
            view.editableTextView.insertText(text, replacementRange: NSRange(location: 0, length: view.editableTextView.string.utf16.count))
        }
        manager.flushHistorySync(for: pin)
        manager.flushHistorySync(for: pin)
        pin.closePin()

        XCTAssertEqual(writes, 1)
        XCTAssertEqual(store.record(id: try XCTUnwrap(pin.historyRecordID))?.text, "latest")
    }

    func testDebouncedSaveIsNotRepeatedByFlush() throws {
        let previousDelay = manager.historyWriteDelay
        manager.historyWriteDelay = 0.01
        defer { manager.historyWriteDelay = previousDelay }
        let pin = try makePin()
        let saved = expectation(description: "debounced history write")
        var writes = 0
        store.onChange = {
            writes += 1
            if writes == 1 { saved.fulfill() }
        }
        let view = try XCTUnwrap(pin.contentView as? TextPinView)
        view.beginEditing(at: nil)
        view.editableTextView.insertText("saved", replacementRange: NSRange(location: 0, length: 8))
        wait(for: [saved], timeout: 2)

        manager.flushAllHistorySyncs()
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(store.record(id: try XCTUnwrap(pin.historyRecordID))?.text, "saved")
    }

    func testQuitFlushCommitsActiveAnnotationTextEditor() throws {
        let pin = manager.createPin(content: .image(TestImage.make(width: 200, height: 100)))
        let view = try XCTUnwrap(pin.contentView as? ImagePinView)
        view.beginAnnotating()
        let canvas = try XCTUnwrap(view.subviews.compactMap { $0 as? AnnotationCanvasView }.first)
        canvas.tool = .text
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 30, y: 40),
                                                     modifierFlags: [], timestamp: 0, windowNumber: pin.panel.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        canvas.mouseDown(with: event)
        let editor = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextField }.first)
        editor.stringValue = "last edit before quit"

        manager.flushAllHistorySyncs()

        let entry = try XCTUnwrap(store.entry(id: try XCTUnwrap(pin.historyRecordID)))
        let data = try XCTUnwrap(entry.annotationData)
        let restored = try JSONDecoder().decode(AnnotationStore.Payload.self, from: data)
        XCTAssertEqual(restored.annotations.map(\.text), ["last edit before quit"])
    }

    func testRepinCreatesIndependentWindowAndRecord() throws {
        let pin = try makePin()
        let recordID = try XCTUnwrap(pin.historyRecordID)
        let view = try XCTUnwrap(pin.contentView as? TextPinView)
        view.beginEditing(at: nil)
        view.editableTextView.insertText(" repinned", replacementRange: NSRange(location: 8, length: 0))
        manager.flushHistorySync(for: pin)

        let repinned = try XCTUnwrap(manager.repin(recordID: recordID))
        XCTAssertNotEqual(repinned.historyRecordID, recordID, "re-pin creates a new record")
        XCTAssertEqual(store.records.count, 2)
        guard case .text(let text) = repinned.contentView.currentContent() else { return XCTFail() }
        XCTAssertEqual(text.string, "original repinned")

        // Editing the new pin must not touch the old record.
        pin.closePin()
        repinned.closePin()
        XCTAssertNotNil(store.record(id: recordID))
        XCTAssertNotNil(store.record(id: repinned.historyRecordID!))
    }

    func testNoRecordWithoutStore() throws {
        manager.historyStore = nil
        let pin = manager.createPin(content: .text(NSAttributedString(string: "x")))
        XCTAssertNil(pin.historyRecordID)
        pin.closePin()
        manager.historyStore = store
    }

    /// `pinboard://paste` at launch creates its pin before the app installs
    /// the store; the record must still appear once the store exists.
    func testPinCreatedBeforeTheStoreArrivesIsRegistered() throws {
        manager.historyStore = nil
        let pin = manager.createPin(content: .text(NSAttributedString(string: "pasted at launch")))
        XCTAssertNil(pin.historyRecordID)

        manager.historyStore = store

        let recordID = try XCTUnwrap(pin.historyRecordID, "the pin is adopted once a store exists")
        XCTAssertEqual(store.record(id: recordID)?.text, "pasted at launch")
    }

    /// Adoption only covers pins that never had a record: an explicitly
    /// deleted one must stay deleted.
    func testDeletedHistoryIsNotReregisteredByAStoreChange() throws {
        let pin = try makePin()
        let recordID = try XCTUnwrap(pin.historyRecordID)
        let model = HistoryViewModel(store: store, manager: manager)
        model.selection = recordID
        model.delete(recordID)
        XCTAssertNil(pin.historyRecordID)

        manager.historyStore = nil
        manager.historyStore = store

        XCTAssertNil(pin.historyRecordID, "a deleted record is not recreated")
        XCTAssertNil(store.record(id: recordID))
    }

    func testAnnotationEditSyncs() throws {
        let image = NSImage(size: NSSize(width: 30, height: 30))
        image.lockFocus()
        NSColor.systemGreen.setFill()
        NSRect(x: 0, y: 0, width: 30, height: 30).fill()
        image.unlockFocus()

        let pin = manager.createPin(content: .image(image))
        let recordID = try XCTUnwrap(pin.historyRecordID)
        let view = try XCTUnwrap(pin.contentView as? ImagePinView)
        view.annotationStore.add(Annotation(tool: .arrow,
                                            points: [CGPoint(x: 1, y: 1), CGPoint(x: 9, y: 9)],
                                            style: .current(), text: nil))
        manager.flushHistorySync(for: pin)

        XCTAssertTrue(store.record(id: recordID)?.hasAnnotations == true)
        // Re-pin restores editable annotations, not a flattened bitmap.
        let repinned = try XCTUnwrap(manager.repin(recordID: recordID))
        let repinnedView = try XCTUnwrap(repinned.contentView as? ImagePinView)
        XCTAssertEqual(repinnedView.annotationStore.annotations.count, 1)
        XCTAssertEqual(repinnedView.annotationStore.annotations[0].tool, .arrow)
    }

    func testHideShowDoesNotDuplicateRecords() throws {
        let pin = try makePin()
        pin.hidePin()
        pin.showPin()
        XCTAssertEqual(store.records.count, 1)
    }

    func testDeletedHistoryIsNotRecreatedByLivePinEditsOrClose() throws {
        let pin = try makePin()
        let other = try makePin()
        let recordID = try XCTUnwrap(pin.historyRecordID)
        let otherID = try XCTUnwrap(other.historyRecordID)
        let view = try XCTUnwrap(pin.contentView as? TextPinView)
        view.beginEditing(at: nil)
        view.editableTextView.insertText("pending", replacementRange: NSRange(location: 0, length: 8))
        let model = HistoryViewModel(store: store, manager: manager)
        model.selection = recordID

        model.delete(recordID)

        XCTAssertNil(model.selection)
        XCTAssertNil(pin.historyRecordID)
        XCTAssertTrue(pin.isPinVisible)
        view.editableTextView.insertText("after deletion", replacementRange: NSRange(location: 0, length: 7))
        manager.flushAllHistorySyncs()
        pin.closePin()

        XCTAssertNil(store.record(id: recordID))
        XCTAssertEqual(store.records.map(\.id), [otherID])
        XCTAssertNil(HistoryStore(directory: directory).entry(id: recordID))
    }

    func testClearingHistoryKeepsLivePinsAndRemovesClosedRecords() throws {
        let closed = try makePin()
        let closedID = try XCTUnwrap(closed.historyRecordID)
        closed.closePin()
        let live = try makePin()
        let liveID = try XCTUnwrap(live.historyRecordID)
        let model = HistoryViewModel(store: store, manager: manager)

        model.clearAll()

        XCTAssertNil(store.record(id: closedID))
        XCTAssertEqual(store.records.map(\.id), [liveID])
        XCTAssertEqual(live.historyRecordID, liveID)
        XCTAssertTrue(live.isPinVisible)
    }

    func testFailedHistoryDeletionReportsErrorAndKeepsLiveAssociation() throws {
        let pin = try makePin()
        let id = try XCTUnwrap(pin.historyRecordID)
        let path = directory.appendingPathComponent(id.uuidString).path
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path) }
        var errors: [Error] = []
        manager.onHistoryError = { errors.append($0) }
        let model = HistoryViewModel(store: store, manager: manager)
        model.selection = id

        model.delete(id)

        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(pin.historyRecordID, id)
        XCTAssertEqual(model.selection, id)
        XCTAssertNotNil(store.entry(id: id))
    }

    func testSaveFailurePreventsCloseAndCloseAllUntilRecoveredOrDiscarded() throws {
        let pin = try makePin()
        let recordID = try XCTUnwrap(pin.historyRecordID)
        let view = try XCTUnwrap(pin.contentView as? TextPinView)
        view.beginEditing(at: nil)
        view.editableTextView.insertText(" +unsaved", replacementRange: NSRange(location: 8, length: 0))

        // Block staging directory creation inside `directory` by making `directory` immutable.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: directory.path)
        var locked = true
        defer {
            if locked { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: directory.path) }
        }

        var errors = 0
        manager.onHistoryError = { _ in errors += 1 }

        XCTAssertFalse(pin.closePin(), "closePin must stay open when history save fails")
        XCTAssertEqual(pin.lifecycleState, .visible)
        XCTAssertTrue(pin.isPinVisible)
        XCTAssertTrue(pin.isHistoryDirty)
        XCTAssertNotNil(pin.panel.contentView)
        XCTAssertEqual(manager.count, 1)
        XCTAssertEqual(errors, 1)

        XCTAssertFalse(manager.closeAll(), "closeAll must not drop pins whose final save failed")
        XCTAssertEqual(manager.count, 1)
        XCTAssertTrue(pin.isHistoryDirty)

        // Retry resolution: unlock inside callback and verify pin saves and closes cleanly.
        manager.onCloseSaveFailure = { [directory = self.directory!] _, _ in
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: directory.path)
            locked = false
            return .retry
        }
        XCTAssertTrue(pin.closePin())
        XCTAssertEqual(pin.lifecycleState, .closed)
        XCTAssertEqual(manager.count, 0)
        XCTAssertEqual(store.record(id: recordID)?.text, "original +unsaved")

        // Explicit discard resolution closes pin without saving.
        let second = try makePin()
        let secondID = try XCTUnwrap(second.historyRecordID)
        let secondView = try XCTUnwrap(second.contentView as? TextPinView)
        secondView.beginEditing(at: nil)
        secondView.editableTextView.insertText(" +discarded", replacementRange: NSRange(location: 8, length: 0))
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: directory.path)
        locked = true
        manager.onCloseSaveFailure = { _, _ in .discard }
        XCTAssertTrue(second.closePin())
        XCTAssertEqual(manager.count, 0)
        XCTAssertEqual(store.record(id: secondID)?.text, "original")
    }

    func testApplicationShouldTerminateCancelsQuitOnSaveFailureAndSupportsRetryOrDiscard() throws {
        let pin = try makePin()
        let recordID = try XCTUnwrap(pin.historyRecordID)
        let view = try XCTUnwrap(pin.contentView as? TextPinView)
        view.beginEditing(at: nil)
        view.editableTextView.insertText(" +before-quit", replacementRange: NSRange(location: 8, length: 0))

        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: directory.path)
        var locked = true
        defer {
            if locked { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: directory.path) }
        }

        let delegate = AppDelegate(manager: manager)
        delegate.onTerminateSaveFailure = { failures in
            XCTAssertEqual(failures.count, 1)
            XCTAssertTrue(failures[0].controller === pin)
            return .keepOpen
        }
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateCancel)
        XCTAssertTrue(pin.isHistoryDirty)
        XCTAssertEqual(manager.count, 1)

        // Retry path unlocks storage and completes termination after persisting latest edit.
        delegate.onTerminateSaveFailure = { [directory = self.directory!] _ in
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: directory.path)
            locked = false
            return .retry
        }
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateNow)
        XCTAssertFalse(pin.isHistoryDirty)
        XCTAssertEqual(store.record(id: recordID)?.text, "original +before-quit")

        // Discard path allows explicit quit when storage stays broken.
        view.beginEditing(at: nil)
        view.editableTextView.insertText(" +drop", replacementRange: NSRange(location: view.editableTextView.string.utf16.count, length: 0))
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: directory.path)
        locked = true
        delegate.onTerminateSaveFailure = { _ in .discard }
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateNow)
        XCTAssertFalse(pin.isHistoryDirty)
    }

    func testAnnotationOnlyEditsDoNotReEncodeBaseImagePNG() throws {
        var encodeCalls = 0
        store.encodeImage = { image in
            encodeCalls += 1
            return PinPayloadCodec.encodeImage(image)
        }

        let pin = manager.createPin(content: .image(TestImage.make(width: 120, height: 80, color: .systemBlue)))
        let recordID = try XCTUnwrap(pin.historyRecordID)
        XCTAssertEqual(encodeCalls, 1, "initial image pin save encodes base PNG once")

        let view = try XCTUnwrap(pin.contentView as? ImagePinView)
        for idx in 0..<3 {
            view.annotationStore.add(Annotation(
                tool: .rectangle,
                points: [CGPoint(x: idx * 10, y: 10), CGPoint(x: idx * 10 + 30, y: 40)],
                style: .current()
            ))
            manager.flushHistorySync(for: pin)
        }
        XCTAssertEqual(encodeCalls, 1, "pure annotation edits must reuse persisted base image.png")

        let entry = try XCTUnwrap(store.entry(id: recordID))
        let payload = try AnnotationStore.decode(try XCTUnwrap(entry.annotationData))
        XCTAssertEqual(payload.annotations.count, 3)
        if case .image(let restored) = entry.content {
            XCTAssertEqual(restored.pixelSize, CGSize(width: 120, height: 80))
        } else {
            XCTFail("expected image content")
        }

        // If image.png disappeared from disk, saving gracefully falls back to re-encoding it.
        try FileManager.default.removeItem(
            at: directory.appendingPathComponent(recordID.uuidString).appendingPathComponent("image.png")
        )
        view.annotationStore.add(Annotation(
            tool: .ellipse,
            points: [CGPoint(x: 5, y: 5), CGPoint(x: 25, y: 25)],
            style: .current()
        ))
        manager.flushHistorySync(for: pin)
        XCTAssertEqual(encodeCalls, 2)
        XCTAssertNotNil(store.entry(id: recordID))
    }

    func testAsyncDebouncedSaveRunsOffMainThreadAndPreservesDirtyOnConcurrentEdit() throws {
        let previousDelay = manager.historyWriteDelay
        manager.historyWriteDelay = 0.02
        defer { manager.historyWriteDelay = previousDelay }

        let pin = try makePin()
        let recordID = try XCTUnwrap(pin.historyRecordID)
        let view = try XCTUnwrap(pin.contentView as? TextPinView)

        let stageEntered = expectation(description: "async write entered background stage")
        let allowFirstCommit = DispatchSemaphore(value: 0)
        var stagedOffMainThread = false
        var stagedCount = 0

        store.onAsyncStageReady = { _ in
            stagedCount += 1
            if stagedCount == 1 {
                stagedOffMainThread = !Thread.isMainThread
                stageEntered.fulfill()
                allowFirstCommit.wait()
            }
        }

        view.beginEditing(at: nil)
        view.editableTextView.insertText("v1", replacementRange: NSRange(location: 0, length: view.editableTextView.string.utf16.count))
        wait(for: [stageEntered], timeout: 2)
        XCTAssertTrue(stagedOffMainThread, "debounced staging must run off the main thread")

        // Perform a second edit while v1 is still committing on the background queue.
        let secondSaved = expectation(description: "v2 saved after v1 completed")
        store.onChange = { [weak store] in
            if store?.record(id: recordID)?.text == "v2" {
                secondSaved.fulfill()
            }
        }
        view.editableTextView.insertText("v2", replacementRange: NSRange(location: 0, length: view.editableTextView.string.utf16.count))
        allowFirstCommit.signal()

        wait(for: [secondSaved], timeout: 2)
        XCTAssertEqual(store.record(id: recordID)?.text, "v2")
        XCTAssertFalse(pin.isHistoryDirty)
    }

    func testActiveRetentionPrunesOnClosePeriodicTimerWakeAndHistoryView() throws {
        let preferences = Preferences.shared
        let originalRetention = preferences.historyRetention
        let originalClock = manager.historyClock
        let originalInterval = manager.historyPruneInterval
        defer {
            manager.stopHistoryRetentionTimer()
            manager.historyClock = originalClock
            manager.historyPruneInterval = originalInterval
            preferences.historyRetention = originalRetention
        }

        preferences.historyRetention = .days7
        var currentTime = Date()
        store.now = { currentTime }
        manager.historyClock = { currentTime }
        manager.historyPruneInterval = 60

        // 1. Expired record held by an open pin is spared while open, then pruned immediately on close.
        let openPin = try makePin()
        let openID = try XCTUnwrap(openPin.historyRecordID)
        currentTime = currentTime.addingTimeInterval(10 * 86_400)
        manager.pruneHistoryIfDue(force: true)
        XCTAssertNotNil(store.record(id: openID), "open pin must spare its expired record")

        XCTAssertTrue(openPin.closePin())
        XCTAssertNil(store.record(id: openID), "closing the last open pin must prune its now-expired record")

        // 2. Periodic timer prunes expired records during idle residency with no new pins created.
        let timerPin = try makePin()
        let timerID = try XCTUnwrap(timerPin.historyRecordID)
        XCTAssertTrue(timerPin.closePin())
        XCTAssertNotNil(store.record(id: timerID))
        currentTime = currentTime.addingTimeInterval(10 * 86_400)

        let timerPruned = expectation(description: "periodic retention timer pruned expired record")
        store.onChange = { [weak store] in
            if store?.record(id: timerID) == nil {
                timerPruned.fulfill()
            }
        }
        manager.startHistoryRetentionTimer(interval: 0.02)
        wait(for: [timerPruned], timeout: 2)
        manager.stopHistoryRetentionTimer()
        store.onChange = nil
        XCTAssertNil(store.record(id: timerID))

        // 3. System wake prunes expired records when the throttle interval has elapsed.
        let wakePin = try makePin()
        let wakeID = try XCTUnwrap(wakePin.historyRecordID)
        XCTAssertTrue(wakePin.closePin())
        XCTAssertNotNil(store.record(id: wakeID))
        currentTime = currentTime.addingTimeInterval(10 * 86_400)
        manager.handleSystemWake()
        XCTAssertNil(store.record(id: wakeID), "system wake must prune expired records")

        // 4. Wake and History panel open prune newly expired records even within pruneInterval of lastPrune.
        manager.historyPruneInterval = 3600
        let soonExpiring = try makePin()
        let soonID = try XCTUnwrap(soonExpiring.historyRecordID)
        XCTAssertTrue(soonExpiring.closePin())
        // Advance to 6 days 23h50m -> not yet expired; force prune sets lastPrune.
        currentTime = currentTime.addingTimeInterval(7 * 86_400 - 600)
        manager.pruneHistoryIfDue(force: true)
        XCTAssertNotNil(store.record(id: soonID))

        // Advance only 15 minutes (< 1h pruneInterval) -> now past 7-day retention!
        currentTime = currentTime.addingTimeInterval(900)
        manager.handleSystemWake()
        XCTAssertNil(store.record(id: soonID), "wake must prune expired record even when <1h since last prune")

        // 5. Periodic timer forces prune so slight wall-clock jitter never skips alternating ticks.
        let jitterPin = try makePin()
        let jitterID = try XCTUnwrap(jitterPin.historyRecordID)
        XCTAssertTrue(jitterPin.closePin())
        currentTime = currentTime.addingTimeInterval(7 * 86_400 - 10)
        manager.pruneHistoryIfDue(force: true)
        XCTAssertNotNil(store.record(id: jitterID))
        currentTime = currentTime.addingTimeInterval(20) // only 20s (< 3600s pruneInterval), but record expired!
        let jitterPruned = expectation(description: "timer tick forces prune despite <pruneInterval delta")
        store.onChange = { [weak store] in
            if store?.record(id: jitterID) == nil { jitterPruned.fulfill() }
        }
        manager.startHistoryRetentionTimer(interval: 0.02)
        wait(for: [jitterPruned], timeout: 2)
        manager.stopHistoryRetentionTimer()
        store.onChange = nil
        XCTAssertNil(store.record(id: jitterID))
    }
}
