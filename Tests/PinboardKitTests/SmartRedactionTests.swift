import AppKit
import CoreImage
import CoreText
import Vision
import XCTest
@testable import PinboardKit

final class SmartRedactionTests: XCTestCase {
    private var manager: PinWindowManager { .shared }

    override func tearDown() {
        manager.closeAll()
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeDocumentImage(width: Int = 820, height: Int = 520) throws -> (NSImage, CGImage) {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let ciContext = CIContext(options: [.useSoftwareRenderer: true])
        if let qrFilter = CIFilter(name: "CIQRCodeGenerator") {
            qrFilter.setValue(Data("https://example.com/secret-token".utf8), forKey: "inputMessage")
            qrFilter.setValue("M", forKey: "inputCorrectionLevel")
            if let output = qrFilter.outputImage?.transformed(by: CGAffineTransform(scaleX: 5, y: 5)),
               let cgQR = ciContext.createCGImage(output, from: output.extent) {
                ctx.interpolationQuality = .none
                ctx.draw(cgQR, in: CGRect(x: 40, y: 40, width: 150, height: 150))
            }
        }
        if let barFilter = CIFilter(name: "CICode128BarcodeGenerator") {
            barFilter.setValue(Data("ABC-123456".utf8), forKey: "inputMessage")
            if let output = barFilter.outputImage?.transformed(by: CGAffineTransform(scaleX: 2, y: 2)),
               let cgBar = ciContext.createCGImage(output, from: output.extent) {
                ctx.interpolationQuality = .none
                ctx.draw(cgBar, in: CGRect(x: 260, y: 60, width: 280, height: 100))
            }
        }

        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 26, nil)
        let lines: [(String, CGFloat)] = [
            ("姓名：李小明", 440),
            ("Name: Alice Johnson", 390),
            ("Email: alice@example.com", 340),
            ("您的验证码是 482910，5分钟内有效", 290),
            ("Verification code: 739 204", 240)
        ]
        for (str, y) in lines {
            let attr = CFAttributedStringCreate(nil, str as CFString, [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: CGColor(red: 0, green: 0, blue: 0, alpha: 1)
            ] as CFDictionary)!
            ctx.textPosition = CGPoint(x: 40, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        }

        let cgImage = try XCTUnwrap(ctx.makeImage())
        let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
        bitmapRep.size = CGSize(width: width, height: height)
        let nsImage = NSImage(size: bitmapRep.size)
        nsImage.addRepresentation(bitmapRep)
        return (nsImage, cgImage)
    }

    private func syntheticLine(_ text: String, rect: CGRect) -> RecognizedTextLine {
        RecognizedTextLine(text: text, boundingBox: rect) { range in
            let total = max(text.count, 1)
            let startOffset = text.distance(from: text.startIndex, to: range.lowerBound)
            let length = max(text.distance(from: range.lowerBound, to: range.upperBound), 1)
            let charWidth = rect.width / CGFloat(total)
            return CGRect(
                x: rect.minX + CGFloat(startOffset) * charWidth,
                y: rect.minY,
                width: CGFloat(length) * charWidth,
                height: rect.height
            )
        }
    }

    // MARK: - Tests

    func testCategorySymbolsAndDefaultSelection() {
        for category in SmartRedactionCategory.allCases {
            XCTAssertNotNil(
                NSImage(systemSymbolName: category.symbol, accessibilityDescription: category.title),
                "\(category.rawValue) symbol \(category.symbol) must exist in SF Symbols"
            )
        }
        XCTAssertTrue(SmartRedactionCategory.defaultSelected.contains(.qrCode))
        XCTAssertTrue(SmartRedactionCategory.defaultSelected.contains(.barcode))
        XCTAssertTrue(SmartRedactionCategory.defaultSelected.contains(.name))
        XCTAssertTrue(SmartRedactionCategory.defaultSelected.contains(.email))
        XCTAssertTrue(SmartRedactionCategory.defaultSelected.contains(.verificationCode))
        XCTAssertFalse(SmartRedactionCategory.defaultSelected.contains(.text),
                       "All Text must be opt-in so sensitive auto-redaction does not mask every word by default")
    }

    func testClassifierDetectsEmailsNamesVerificationCodesAndAllTextWithPrecision() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let lines: [RecognizedTextLine] = [
            syntheticLine("姓名：李小明", rect: CGRect(x: 40, y: 520, width: 160, height: 26)),
            syntheticLine("收件人：王芳", rect: CGRect(x: 40, y: 480, width: 160, height: 26)),
            syntheticLine("From: Alice Johnson <alice.wang+tag@sub.example.com>", rect: CGRect(x: 40, y: 440, width: 520, height: 24)),
            syntheticLine("您的验证码是 482910，5分钟内有效", rect: CGRect(x: 40, y: 400, width: 380, height: 26)),
            syntheticLine("G-849201 is your Google verification code", rect: CGRect(x: 40, y: 360, width: 420, height: 24)),
            // Cross-line OTP: label above standalone code
            syntheticLine("Your verification code", rect: CGRect(x: 40, y: 300, width: 220, height: 24)),
            syntheticLine("592814", rect: CGRect(x: 40, y: 262, width: 110, height: 28)),
            // Cross-line table name: label to the left of standalone Chinese name
            syntheticLine("姓名", rect: CGRect(x: 40, y: 210, width: 50, height: 24)),
            syntheticLine("陈晨", rect: CGRect(x: 130, y: 210, width: 50, height: 24)),
            // Standalone authenticator 2FA code
            syntheticLine("482 910", rect: CGRect(x: 40, y: 160, width: 100, height: 26)),
            // Negative controls (should NOT match verificationCode or name)
            syntheticLine("Date: 2026-11-30 14:30 Total: $19.99", rect: CGRect(x: 40, y: 110, width: 360, height: 24)),
            syntheticLine("Settings · Cancel · Delete", rect: CGRect(x: 40, y: 70, width: 240, height: 24))
        ]

        let candidates = SmartRedactionClassifier.classify(lines: lines, bounds: bounds)
        let result = SmartRedactionScanResult(candidates: candidates)

        let emails = result.activeCandidates(for: [.email]).compactMap(\.matchedText)
        XCTAssertEqual(emails, ["alice.wang+tag@sub.example.com"])

        let codes = Set(result.activeCandidates(for: [.verificationCode]).compactMap(\.matchedText))
        XCTAssertTrue(codes.contains("482910"), "Chinese same-line OTP: \(codes)")
        XCTAssertTrue(codes.contains("G-849201"), "Prefixed English OTP: \(codes)")
        XCTAssertTrue(codes.contains("592814"), "Cross-line OTP below label: \(codes)")
        XCTAssertTrue(codes.contains("482 910"), "Standalone 2FA code: \(codes)")
        XCTAssertFalse(codes.contains("2026"), "Year must not match as verification code")
        XCTAssertFalse(codes.contains("14:30"), "Time must not match as verification code")

        let names = Set(result.activeCandidates(for: [.name]).compactMap(\.matchedText))
        XCTAssertTrue(names.contains("李小明"), "Labeled Chinese name: \(names)")
        XCTAssertTrue(names.contains("王芳"), "Recipient Chinese name: \(names)")
        XCTAssertTrue(names.contains("Alice Johnson"), "English From name: \(names)")
        XCTAssertTrue(names.contains("陈晨"), "Cross-line adjacent table name: \(names)")
        XCTAssertFalse(names.contains("Settings"), "UI keyword must not match as name")
        XCTAssertFalse(names.contains("Cancel"), "UI keyword must not match as name")

        XCTAssertEqual(result.count(for: .text), lines.count)

        // Coalescing removes smaller contained boxes when All Text is also selected
        let emailAndTextRects = result.coalescedRects(for: [.email, .text])
        XCTAssertEqual(emailAndTextRects.count, lines.count,
                       "Email box already contained inside its All Text line must be coalesced")
    }

    func testVisionDetectorFindsQRBarcodeNameEmailCodeAndTextOnRealBitmap() throws {
        let (_, cgImage) = try makeDocumentImage()
        let result = try SmartRedactionDetector.detect(in: cgImage)

        let qrCandidates = result.activeCandidates(for: [.qrCode])
        XCTAssertEqual(qrCandidates.count, 1, "Must detect QR code via Vision")
        XCTAssertTrue(qrCandidates[0].rect.intersects(CGRect(x: 40, y: 40, width: 150, height: 150)))

        let barcodeCandidates = result.activeCandidates(for: [.barcode])
        XCTAssertEqual(barcodeCandidates.count, 1, "Must detect Code128 barcode via Vision")
        XCTAssertTrue(barcodeCandidates[0].rect.intersects(CGRect(x: 260, y: 60, width: 280, height: 100)))

        let emailCandidates = result.activeCandidates(for: [.email])
        XCTAssertEqual(emailCandidates.count, 1, "Must detect email address from OCR")
        XCTAssertEqual(emailCandidates[0].matchedText, "alice@example.com")

        let nameCandidates = result.activeCandidates(for: [.name])
        let matchedNames = Set(nameCandidates.compactMap(\.matchedText))
        XCTAssertTrue(matchedNames.contains("李小明"), "Must detect Chinese name: \(matchedNames)")
        XCTAssertTrue(matchedNames.contains("Alice Johnson"), "Must detect English name: \(matchedNames)")

        let codeCandidates = result.activeCandidates(for: [.verificationCode])
        let matchedCodes = Set(codeCandidates.compactMap(\.matchedText))
        XCTAssertTrue(matchedCodes.contains("482910"), "Must detect Chinese verification code: \(matchedCodes)")
        XCTAssertTrue(matchedCodes.contains("739 204"), "Must detect English spaced verification code: \(matchedCodes)")

        XCTAssertGreaterThanOrEqual(result.count(for: .text), 5)
    }

    func testVisionDetectorRespectsCropRectAndMapsCoordinatesToFullImageSpace() throws {
        let (_, cgImage) = try makeDocumentImage()
        // Crop to bottom-left quadrant containing ONLY the QR code (40..190, 40..190), excluding barcode (x: 260..540) and upper text (y >= 240)
        let crop = CGRect(x: 20, y: 20, width: 200, height: 200)
        let result = try SmartRedactionDetector.detect(in: cgImage, cropRect: crop)

        let qrs = result.activeCandidates(for: [.qrCode])
        XCTAssertEqual(qrs.count, 1)
        XCTAssertTrue(crop.contains(qrs[0].rect), "Detected QR rect \(qrs[0].rect) must stay in full-image coordinates inside crop \(crop)")
        XCTAssertTrue(qrs[0].rect.intersects(CGRect(x: 40, y: 40, width: 150, height: 150)))
        XCTAssertTrue(result.activeCandidates(for: [.barcode]).isEmpty, "Barcode outside cropRect must be ignored")
        XCTAssertTrue(result.activeCandidates(for: [.email]).isEmpty, "Text outside cropRect must be ignored")
    }

    func testAnnotationStoreAddBatchIsSingleUndoStepAndFiresOnChangeOnce() {
        let store = AnnotationStore()
        var changeCalls = 0
        var observedGroupingLevel: Int?
        var observedCanUndo: Bool?
        store.onChange = {
            changeCalls += 1
            observedGroupingLevel = store.undoManager.groupingLevel
            observedCanUndo = store.undoManager.canUndo
        }

        let batch = [
            Annotation(tool: .mosaic, points: [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 40)], style: .current()),
            Annotation(tool: .mosaic, points: [CGPoint(x: 10, y: 60), CGPoint(x: 120, y: 90)], style: .current()),
            Annotation(tool: .mosaic, points: [CGPoint(x: 10, y: 110), CGPoint(x: 90, y: 140)], style: .current())
        ]
        store.addBatch(batch, actionName: "Auto Redact")

        XCTAssertEqual(store.annotations.count, 3)
        XCTAssertEqual(changeCalls, 1)
        XCTAssertEqual(observedGroupingLevel, 0)
        XCTAssertEqual(observedCanUndo, true)

        store.undoManager.undo()
        XCTAssertTrue(store.annotations.isEmpty, "One undo must revert the entire auto-redaction batch")

        store.undoManager.redo()
        XCTAssertEqual(store.annotations, batch)
    }

    func testAutoRedactWorkflowAppliesEditableBatchAndContextMenuEntryEntersEditMode() throws {
        let (nsImage, cgImage) = try makeDocumentImage()
        let pin = manager.createPin(content: .image(nsImage))
        let view = try XCTUnwrap(pin.contentView as? ImagePinView)

        XCTAssertTrue(
            view.contextMenuItems().contains { $0.title.contains("Auto Redact") },
            "Idle image pin context menu must expose Auto Redact entry"
        )

        view.beginAutoRedacting()
        XCTAssertTrue(view.isAnnotating)
        let canvas = try XCTUnwrap(view.subviews.compactMap { $0 as? AnnotationCanvasView }.first)
        XCTAssertTrue(canvas.tool.isRedaction)

        let toolbar = try XCTUnwrap(view.annotationToolbar)
        let state = AnnotationToolbarState.compute(
            tool: .mosaic, activeAnnotation: nil, defaultStyle: canvas.style,
            canUndo: false, canRedo: false, hasSelection: false
        )
        XCTAssertFalse(state.isAutoRedactButtonHidden)
        XCTAssertNotNil(toolbar.autoRedactButton)

        // Apply batch redactions from real Vision detection (passing pin.baseImage.pixelSize)
        let scan = try SmartRedactionDetector.detect(in: cgImage, imageSize: view.baseImage.pixelSize)
        let rects = scan.coalescedRects(for: SmartRedactionCategory.defaultSelected)
        XCTAssertGreaterThanOrEqual(rects.count, 5)

        // Also verify scaled imageSize mapping (e.g. 2x Retina NSImage backed by 1x CGImage)
        let scaledSize = CGSize(width: CGFloat(cgImage.width) * 2, height: CGFloat(cgImage.height) * 2)
        let scaledScan = try SmartRedactionDetector.detect(in: cgImage, imageSize: scaledSize)
        let scaledQR = try XCTUnwrap(scaledScan.activeCandidates(for: [.qrCode]).first)
        XCTAssertTrue(scaledQR.rect.intersects(CGRect(x: 80, y: 80, width: 300, height: 300)),
                      "Detected coordinates must scale into annotation imageSize space")

        canvas.redactionPreviewRects = rects
        XCTAssertEqual(canvas.redactionPreviewRects.count, rects.count)

        canvas.applyBatchRedaction(
            rects: rects,
            redactionStyle: .solid,
            colorHex: "#000000",
            lineWidth: 4
        )
        XCTAssertTrue(canvas.redactionPreviewRects.isEmpty, "Applying batch clears preview overlay")
        XCTAssertEqual(view.annotationStore.annotations.count, rects.count)
        XCTAssertTrue(view.annotationStore.annotations.allSatisfy { $0.effectiveRedactionStyle == .solid })

        // Verify exported pixels inside the QR code center are now opaque black
        let exported = try view.renderedImage()
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(exported.pngData())))
        let qrCenter = try XCTUnwrap(rep.colorAt(x: 115, y: 520 - 115)?.usingColorSpace(.sRGB))
        XCTAssertLessThan(qrCenter.redComponent, 0.05)
        XCTAssertLessThan(qrCenter.greenComponent, 0.05)
        XCTAssertLessThan(qrCenter.blueComponent, 0.05)

        // Individual auto-redacted region remains selectable and recolorable in edit mode
        let firstID = try XCTUnwrap(view.annotationStore.annotations.first?.id)
        canvas.selectAnnotation(id: firstID)
        canvas.updateSelectedStyle { $0.colorHex = "#FFFFFF" }
        XCTAssertEqual(view.annotationStore.annotation(with: firstID)?.style.colorHex, "#FFFFFF")

        // Closing edit mode clears any preview and hides popover cleanly
        canvas.redactionPreviewRects = rects
        view.endEditing()
        XCTAssertTrue(canvas.redactionPreviewRects.isEmpty)
    }

    func testAutoRedactPopoverViewStateTransitionsAndStyleSync() throws {
        let popoverView = AutoRedactPopoverView()
        var toggled: (SmartRedactionCategory, Bool)?
        var applied = false
        var pickedStyle: AnnotationRedactionStyle?
        var pickedColor: NSColor?
        popoverView.onCategoryToggle = { toggled = ($0, $1) }
        popoverView.onApply = { applied = true }
        popoverView.onStyleChange = { pickedStyle = $0 }
        popoverView.onColorChange = { pickedColor = $0 }

        let result = SmartRedactionScanResult(candidates: [
            SmartRedactionCandidate(category: .qrCode, rect: CGRect(x: 10, y: 10, width: 80, height: 80)),
            SmartRedactionCandidate(category: .email, rect: CGRect(x: 10, y: 120, width: 160, height: 22), matchedText: "a@b.co")
        ])
        popoverView.showResult(result, selectedCategories: SmartRedactionCategory.defaultSelected, coalescedCount: 2)
        popoverView.syncStyle(.solid, color: .black)

        func collect<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
            var found: [T] = []
            if let match = root as? T { found.append(match) }
            for child in root.subviews { found.append(contentsOf: collect(type, in: child)) }
            return found
        }

        let buttons = collect(NSButton.self, in: popoverView)
        let applyButton = try XCTUnwrap(buttons.first { $0.title == "Redact 2 Items" })
        XCTAssertTrue(applyButton.isEnabled)
        applyButton.performClick(nil)
        XCTAssertTrue(applied)

        let qrCheckbox = try XCTUnwrap(buttons.first { $0.tag == 0 && $0.title.isEmpty && !($0 is PresetSwatch) })
        XCTAssertTrue(qrCheckbox.isEnabled)
        qrCheckbox.performClick(nil)
        XCTAssertEqual(toggled?.0, .qrCode)
        XCTAssertEqual(toggled?.1, false)

        let styleControl = try XCTUnwrap(collect(NSSegmentedControl.self, in: popoverView).first)
        XCTAssertEqual(styleControl.selectedSegment, 2)
        styleControl.selectedSegment = 1
        XCTAssertTrue(styleControl.sendAction(styleControl.action, to: styleControl.target))
        XCTAssertEqual(pickedStyle, .blur)

        let swatches = collect(PresetSwatch.self, in: popoverView)
        XCTAssertFalse(swatches.isEmpty)
        swatches[0].performClick(nil)
        XCTAssertNotNil(pickedColor)

        popoverView.showResult(SmartRedactionScanResult(candidates: []), selectedCategories: SmartRedactionCategory.defaultSelected, coalescedCount: 0)
        XCTAssertFalse(applyButton.isEnabled)
    }

    func testCoalescingAndPerCategoryDedupNeverShrinkCoverageAcrossOverlapsAndOrderings() {
        let boxA = CGRect(x: 10, y: 10, width: 100, height: 20)
        // Overlaps boxA by 90% (width 90 of 100) while extending 10px past boxA's right edge.
        let boxB = CGRect(x: 20, y: 10, width: 100, height: 20)
        // Strictly contained inside boxA — safe to drop.
        let contained = CGRect(x: 30, y: 12, width: 40, height: 14)

        let candidatesForward = [
            SmartRedactionCandidate(category: .email, rect: boxA, matchedText: "a@b.co"),
            SmartRedactionCandidate(category: .text, rect: boxB, matchedText: "b@b.co"),
            SmartRedactionCandidate(category: .verificationCode, rect: contained, matchedText: "123456")
        ]
        let candidatesReversed = Array(candidatesForward.reversed())

        let forward = SmartRedactionScanResult(candidates: candidatesForward)
            .coalescedRects(for: [.email, .text, .verificationCode])
        let reversed = SmartRedactionScanResult(candidates: candidatesReversed)
            .coalescedRects(for: [.email, .text, .verificationCode])

        XCTAssertEqual(forward, reversed, "coalescing must be invariant to input order")
        XCTAssertEqual(forward.count, 2, "only the strictly contained box may be removed")
        XCTAssertTrue(forward.contains(boxA))
        XCTAssertTrue(forward.contains(boxB))

        // Verify every point in every input candidate is covered by the coalesced output union.
        for rect in [boxA, boxB, contained] {
            for dx in stride(from: CGFloat(1), to: rect.width, by: 4) {
                for dy in stride(from: CGFloat(1), to: rect.height, by: 4) {
                    let pt = CGPoint(x: rect.minX + dx, y: rect.minY + dy)
                    XCTAssertTrue(
                        forward.contains { $0.contains(pt) },
                        "coalesced output dropped covered point \(pt) from \(rect)"
                    )
                }
            }
        }

        // Same-category partial overlap (90% overlap) through SmartRedactionClassifier.classify
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 200)
        let lines = [
            syntheticLine("foo@example.com", rect: CGRect(x: 20, y: 40, width: 140, height: 20)),
            syntheticLine("foo@example.com", rect: CGRect(x: 32, y: 40, width: 140, height: 20))
        ]
        let classified = SmartRedactionClassifier.classify(lines: lines, bounds: bounds)
        let emailBoxes = classified.filter { $0.category == .email }.map(\.rect)
        XCTAssertEqual(emailBoxes.count, 2, "same-category 90% partial overlap must keep both boxes so edge coverage cannot shrink")
    }

    func testScanCoordinatorSkipsCancelledQueuedJobsAndCoalescesIdenticalInFlightScans() throws {
        let imgA = try XCTUnwrap(TestImage.make(width: 40, height: 40, color: .red).cgImage(forProposedRect: nil, context: nil, hints: nil))
        let imgB = try XCTUnwrap(TestImage.make(width: 40, height: 40, color: .green).cgImage(forProposedRect: nil, context: nil, hints: nil))
        let imgC = try XCTUnwrap(TestImage.make(width: 40, height: 40, color: .blue).cgImage(forProposedRect: nil, context: nil, hints: nil))
        let imgD = try XCTUnwrap(TestImage.make(width: 40, height: 40, color: .yellow).cgImage(forProposedRect: nil, context: nil, hints: nil))

        let firstStarted = expectation(description: "first scan entered runner")
        let releaseFirst = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var executedImageIDs: [ObjectIdentifier] = []

        let coordinator = SmartRedactionScanCoordinator(queueLabel: "com.pinboard.test.smart-redaction.\(UUID().uuidString)") { cgImage, _, _, isCancelled, _ in
            let id = ObjectIdentifier(cgImage)
            lock.lock()
            executedImageIDs.append(id)
            lock.unlock()
            if id == ObjectIdentifier(imgA) {
                firstStarted.fulfill()
                releaseFirst.wait()
            }
            if isCancelled() {
                return SmartRedactionScanResult(candidates: [])
            }
            return SmartRedactionScanResult(candidates: [
                SmartRedactionCandidate(category: .qrCode, rect: CGRect(x: 2, y: 2, width: 10, height: 10))
            ])
        }

        // 1. Start slow scan A and cancel it once running; callback must not fire.
        var aCompleted = false
        let handleA = coordinator.detectAsync(in: imgA) { _ in aCompleted = true }
        wait(for: [firstStarted], timeout: 2)

        // 2. While A occupies the queue, enqueue B and cancel it before A finishes.
        var bCompleted = false
        let handleB = coordinator.detectAsync(in: imgB) { _ in bCompleted = true }
        handleB.cancel()

        // 3. Enqueue two identical requests for C (coalesced): cancel the first waiter, keep the second.
        let cCompleted = expectation(description: "coalesced second waiter for C receives result")
        var cFirstWaiterCalled = false
        let handleC1 = coordinator.detectAsync(in: imgC, imageSize: CGSize(width: 40, height: 40), cropRect: nil) { _ in
            cFirstWaiterCalled = true
        }
        let handleC2 = coordinator.detectAsync(in: imgC, imageSize: CGSize(width: 40, height: 40), cropRect: nil) { result in
            if case .success(let scan) = result, scan.candidates.count == 1 {
                cCompleted.fulfill()
            }
        }
        handleC1.cancel()

        // 4. Enqueue D for another pin; it must run without B ever entering the runner.
        let dCompleted = expectation(description: "D completes")
        _ = coordinator.detectAsync(in: imgD) { _ in dCompleted.fulfill() }

        handleA.cancel()
        releaseFirst.signal()

        wait(for: [cCompleted, dCompleted], timeout: 2)
        XCTAssertFalse(handleC2.isCancelled)
        XCTAssertFalse(aCompleted, "cancelled in-flight scan A must not deliver result")
        XCTAssertFalse(bCompleted, "cancelled queued scan B must not deliver result")
        XCTAssertFalse(cFirstWaiterCalled, "cancelled waiter of coalesced scan must not receive callback")

        lock.lock()
        let executed = executedImageIDs
        lock.unlock()
        XCTAssertFalse(executed.contains(ObjectIdentifier(imgB)), "cancelled queued scan B must be skipped before execution")
        XCTAssertEqual(executed.filter { $0 == ObjectIdentifier(imgC) }.count, 1, "identical concurrent scans for C must coalesce into one execution")
        XCTAssertEqual(executed, [ObjectIdentifier(imgA), ObjectIdentifier(imgC), ObjectIdentifier(imgD)])
    }

    func testAutoRedactPopoverDismissCancelsActiveScanHandle() throws {
        let pin = manager.createPin(content: .image(TestImage.make(width: 200, height: 120, color: .white)))
        let view = try XCTUnwrap(pin.contentView as? ImagePinView)
        view.beginAnnotating()
        let canvas = try XCTUnwrap(view.subviews.compactMap { $0 as? AnnotationCanvasView }.first)
        let toolbar = try XCTUnwrap(view.annotationToolbar)
        let anchor = try XCTUnwrap(toolbar.autoRedactButton)

        let controller = AutoRedactPopoverController(canvas: canvas, pin: view, toolbar: toolbar)
        var issuedHandles: [SmartRedactionScanHandle] = []
        controller.scanStarter = { _, _, _, _ in
            let handle = SmartRedactionScanHandle()
            issuedHandles.append(handle)
            return handle
        }

        controller.show(relativeTo: anchor)
        XCTAssertEqual(issuedHandles.count, 1)
        XCTAssertFalse(issuedHandles[0].isCancelled)

        controller.dismiss()
        XCTAssertTrue(issuedHandles[0].isCancelled, "dismissing popover must cancel active Vision scan")

        controller.show(relativeTo: anchor)
        XCTAssertEqual(issuedHandles.count, 2)
        XCTAssertFalse(issuedHandles[1].isCancelled)
        controller.dismiss()
        XCTAssertTrue(issuedHandles[1].isCancelled)
    }

    func testScanCoordinatorCancelsRegisteredVNRequestsAndSuppressesCallbackAfterHandleDrop() throws {
        final class SpyBarcodeRequest: VNDetectBarcodesRequest {
            let cancelLock = NSLock()
            var cancelCount = 0
            override func cancel() {
                cancelLock.lock()
                cancelCount += 1
                cancelLock.unlock()
                super.cancel()
            }
        }

        let img = try XCTUnwrap(TestImage.make(width: 40, height: 40, color: .orange).cgImage(forProposedRect: nil, context: nil, hints: nil))
        let registered = expectation(description: "requests registered")
        let allowFinish = DispatchSemaphore(value: 0)
        let spy = SpyBarcodeRequest()

        let coordinator = SmartRedactionScanCoordinator(queueLabel: "com.pinboard.test.cancel.\(UUID().uuidString)") { _, _, _, _, registerRequests in
            registerRequests([spy])
            registered.fulfill()
            allowFinish.wait()
            return SmartRedactionScanResult(candidates: [
                SmartRedactionCandidate(category: .qrCode, rect: CGRect(x: 1, y: 1, width: 10, height: 10))
            ])
        }

        // 1. Verify active VNRequest.cancel() is invoked when the last waiter cancels.
        var firstCalled = false
        let handle1 = coordinator.detectAsync(in: img) { _ in firstCalled = true }
        wait(for: [registered], timeout: 2)
        handle1.cancel()
        allowFinish.signal()

        spy.cancelLock.lock()
        let cancelledTimes = spy.cancelCount
        spy.cancelLock.unlock()
        XCTAssertEqual(cancelledTimes, 1, "cancelling the last waiter must cancel registered VNRequests")

        let settled = expectation(description: "drain main queue")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertFalse(firstCalled)

        // 2. Deterministically hit the post-unlock / pre-main-dispatch window:
        //    runner finishes and enqueues main callback while main thread is still blocked,
        //    then main thread cancels and drops handle before yielding to main queue.
        let runnerFinished = DispatchSemaphore(value: 0)
        let coordinator2 = SmartRedactionScanCoordinator(queueLabel: "com.pinboard.test.drop.\(UUID().uuidString)") { _, _, _, _, _ in
            defer { runnerFinished.signal() }
            return SmartRedactionScanResult(candidates: [
                SmartRedactionCandidate(category: .qrCode, rect: CGRect(x: 1, y: 1, width: 10, height: 10))
            ])
        }

        var droppedWaiterCalled = false
        var handleToDrop: SmartRedactionScanHandle? = coordinator2.detectAsync(in: img) { _ in
            droppedWaiterCalled = true
        }
        XCTAssertEqual(runnerFinished.wait(timeout: .now() + 2), .success)
        // Give coordinator2's background queue a moment to finish unlocking and enqueue DispatchQueue.main.async
        Thread.sleep(forTimeInterval: 0.05)
        handleToDrop?.cancel()
        handleToDrop = nil

        let drainDrop = expectation(description: "drain dropped-handle callback")
        DispatchQueue.main.async { drainDrop.fulfill() }
        wait(for: [drainDrop], timeout: 2)
        XCTAssertFalse(droppedWaiterCalled, "cancelling and dropping handle before main callback executes must never fire completion")

        // 3. Verify popoverDidClose cancels the active scan handle.
        let pin = manager.createPin(content: .image(TestImage.make(width: 200, height: 120, color: .white)))
        let view = try XCTUnwrap(pin.contentView as? ImagePinView)
        view.beginAnnotating()
        let canvas = try XCTUnwrap(view.subviews.compactMap { $0 as? AnnotationCanvasView }.first)
        let toolbar = try XCTUnwrap(view.annotationToolbar)
        let controller = AutoRedactPopoverController(canvas: canvas, pin: view, toolbar: toolbar)
        var handleFromPopover: SmartRedactionScanHandle?
        controller.scanStarter = { _, _, _, _ in
            let handle = SmartRedactionScanHandle()
            handleFromPopover = handle
            return handle
        }
        controller.show(relativeTo: toolbar.autoRedactButton)
        XCTAssertFalse(try XCTUnwrap(handleFromPopover).isCancelled)
        controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        XCTAssertTrue(try XCTUnwrap(handleFromPopover).isCancelled, "popoverDidClose must cancel active scan")
    }
}
