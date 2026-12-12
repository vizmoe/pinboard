import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PinboardKit

final class TextDomainTests: XCTestCase {
    private final class CapturingImageLoader: RemoteImageFetching {
        var requests: [(url: URL, completion: (Data?) -> Void)] = []
        func fetch(_ url: URL, completion: @escaping (Data?) -> Void) {
            requests.append((url, completion))
        }
    }

    private final class StubDeferredHost: DeferredImageHost {
        let storage: NSTextStorage
        var wrapWidth: CGFloat = 300
        var shouldDeferImageMutation = false
        var installedRanges: [NSRange] = []
        var fallbackCount = 0

        init(storage: NSTextStorage) {
            self.storage = storage
        }

        var textStorageForDeferredImages: NSTextStorage? { storage }
        var wrapWidthForDeferredImages: CGFloat { wrapWidth }
        func deferredImageDidInstall(in range: NSRange) { installedRanges.append(range) }
        func deferredImageDidFallbackToAltText() { fallbackCount += 1 }
    }

    // MARK: - MarkdownLinkSerializer

    func testMarkdownLinkSerializerHandlesWhitespaceUnbalancedParensAndAutolinks() {
        let rich = NSMutableAttributedString(string: "See  Docs  and https://example.com or Parens.")
        let ns = rich.string as NSString
        rich.addAttribute(
            .link,
            value: URL(string: "https://example.com/a(b")!,
            range: ns.range(of: "  Docs  ")
        )
        rich.addAttribute(
            .link,
            value: "https://example.com",
            range: ns.range(of: "https://example.com")
        )
        rich.addAttribute(
            .link,
            value: "https://example.com/ok(1)",
            range: ns.range(of: "Parens")
        )

        XCTAssertEqual(
            MarkdownLinkSerializer.markdownSource(from: rich),
            "See  [Docs](<https://example.com/a(b>)  and https://example.com or [Parens](https://example.com/ok(1))."
        )
    }

    // MARK: - TextDocumentState

    func testTextDocumentStateModeBackupRoundTripAndEditInvalidation() {
        let bold = NSAttributedString(string: "**bold**", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 22),
            .foregroundColor: NSColor.systemRed
        ])
        var state = TextDocumentState(attributedString: bold, mode: .richText, hasExplicitMode: false)

        let toMarkdown = state.switchMode(to: .markdown, explicit: false, currentCanonical: bold)
        XCTAssertNotNil(toMarkdown)
        XCTAssertEqual(state.textMode, .markdown)
        XCTAssertFalse(state.hasExplicitTextMode)
        XCTAssertEqual(state.sourceText, "**bold**")

        let backToRich = state.switchMode(
            to: .richText,
            explicit: false,
            currentCanonical: state.canonicalAttributedString(liveRichText: nil, liveEditorText: nil, isEditing: false)
        )
        XCTAssertEqual(backToRich?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .systemRed)

        let toPlain = state.switchMode(to: .plainText, explicit: true, currentCanonical: bold)
        XCTAssertNotNil(toPlain)
        XCTAssertTrue(state.hasExplicitTextMode)
        state.noteUserEdit(liveText: "edited plain")
        XCTAssertNil(state.modeBackup)
        XCTAssertEqual(state.sourceText, "edited plain")
    }

    // MARK: - DeferredImageResolver

    func testDeferredImageResolverDropsStaleGenerationCallbacks() throws {
        let png = try XCTUnwrap(HTMLImageSourceTests.makePNG(width: 40, height: 20, color: .systemBlue))
        let attachment = NSTextAttachment()
        let storage = NSTextStorage(attributedString: NSAttributedString(
            string: "\u{FFFC}",
            attributes: [
                .attachment: attachment,
                DeferredImages.sourceAttribute: "HTTPS://Example.com/chart.png",
                DeferredImages.altAttribute: "chart"
            ]
        ))
        let host = StubDeferredHost(storage: storage)
        let loader = CapturingImageLoader()
        let resolver = DeferredImageResolver()
        resolver.imageLoader = loader

        resolver.resolve(host: host)
        XCTAssertEqual(loader.requests.count, 1, "uppercase HTTPS scheme must still be fetched")
        let staleCompletion = loader.requests[0].completion

        // Simulate mode switch / reset before the first callback arrives.
        resolver.reset()
        staleCompletion(png)

        XCTAssertNil(attachment.image, "stale callback from a prior generation must never mutate attachments")
        XCTAssertTrue(host.installedRanges.isEmpty)
    }

    func testDeferredImageResolverDefersMutationDuringRichEditingAndPreventsRefetchLoops() throws {
        let png = try XCTUnwrap(HTMLImageSourceTests.makePNG(width: 30, height: 20, color: .systemGreen))
        let goodAttachment = NSTextAttachment()
        let badAttachment = NSTextAttachment()
        let mutable = NSMutableAttributedString(string: "\u{FFFC}\u{FFFC}")
        mutable.addAttributes([
            .attachment: goodAttachment,
            DeferredImages.sourceAttribute: "https://example.com/good.png"
        ], range: NSRange(location: 0, length: 1))
        mutable.addAttributes([
            .attachment: badAttachment,
            DeferredImages.sourceAttribute: "https://example.com/missing.png"
        ], range: NSRange(location: 1, length: 1))

        let storage = NSTextStorage(attributedString: mutable)
        let host = StubDeferredHost(storage: storage)
        let loader = CapturingImageLoader()
        let resolver = DeferredImageResolver()
        resolver.imageLoader = loader

        resolver.resolve(host: host)
        XCTAssertEqual(loader.requests.count, 2)

        // First callback arrives while rich-text editing is active: defer mutation.
        host.shouldDeferImageMutation = true
        loader.requests[0].completion(png)
        XCTAssertNil(goodAttachment.image, "live rich-text editing must not be mutated mid-keystroke")

        // Second callback fails with nil data and no alt text.
        host.shouldDeferImageMutation = false
        loader.requests[1].completion(nil)
        resolver.flushPending(host: host)

        XCTAssertNotNil(goodAttachment.image, "queued remote image installs as soon as editing ends")
        XCTAssertNil(badAttachment.image)

        // Calling resolve again must not refetch the already-failed HTML placeholder.
        resolver.resolve(host: host)
        XCTAssertEqual(loader.requests.count, 2, "failed HTML placeholder must not loop-refetch")
    }

    // MARK: - TextFormatter PingFang SC synthetic italic

    func testTextFormatterAppliesAndClearsSyntheticObliquenessForPingFangSC() throws {
        let manager = PinWindowManager.shared
        defer { manager.closeAll() }

        let text = NSAttributedString(string: "Hello 中文", attributes: TextDefaults.attributes)
        let pin = manager.createPin(content: .text(text), textMode: .richText)
        let view = try XCTUnwrap(pin.contentView as? TextPinView)
        view.beginEditing(at: nil)

        let formatter = TextFormatter(textView: view.editableTextView)
        view.editableTextView.setSelectedRange(NSRange(location: 0, length: 8))
        XCTAssertFalse(formatter.isTraitActive(.italic))

        let undoManager = try XCTUnwrap(view.editableTextView.undoManager)
        formatter.toggleTrait(.italic)
        XCTAssertTrue(formatter.isTraitActive(.italic), "italic must become active even on PingFang SC")
        let obliqueness = view.attributedString.attribute(.obliqueness, at: 0, effectiveRange: nil) as? CGFloat
        XCTAssertEqual(obliqueness ?? 0, TextDefaults.italicObliqueness, accuracy: 0.001)

        // Separate undo group so the second toggle is an independent undo step.
        undoManager.endUndoGrouping()
        undoManager.beginUndoGrouping()
        formatter.toggleTrait(.italic)
        XCTAssertFalse(formatter.isTraitActive(.italic), "toggling italic again must clear synthetic obliqueness")
        XCTAssertNil(view.attributedString.attribute(.obliqueness, at: 0, effectiveRange: nil))

        undoManager.undo()
        XCTAssertTrue(formatter.isTraitActive(.italic))
    }

    // MARK: - Adjacent same-source deferred images, link escaping & decode budgets

    func testAdjacentSameSourceAttachmentsResolveAndFallbackIndependently() throws {
        let png = try XCTUnwrap(HTMLImageSourceTests.makePNG(width: 40, height: 20, color: .systemBlue))
        let first = NSTextAttachment()
        let second = NSTextAttachment()
        let source = "https://example.com/shared.png"

        let mutable = NSMutableAttributedString(string: "\u{FFFC}\u{FFFC}")
        mutable.addAttributes([
            .attachment: first,
            DeferredImages.sourceAttribute: source,
            DeferredImages.altAttribute: "first-alt"
        ], range: NSRange(location: 0, length: 1))
        mutable.addAttributes([
            .attachment: second,
            DeferredImages.sourceAttribute: source,
            DeferredImages.altAttribute: "second-alt"
        ], range: NSRange(location: 1, length: 1))

        let storage = NSTextStorage(attributedString: mutable)
        let host = StubDeferredHost(storage: storage)
        let loader = CapturingImageLoader()
        let resolver = DeferredImageResolver()
        resolver.imageLoader = loader

        resolver.resolve(host: host)
        XCTAssertEqual(loader.requests.count, 2, "each adjacent attachment must trigger its own resolution")

        loader.requests[0].completion(png)
        XCTAssertNotNil(first.image)
        XCTAssertNil(second.image)
        XCTAssertEqual(
            storage.attribute(DeferredImages.sourceAttribute, at: 1, effectiveRange: nil) as? String,
            source,
            "installing the first attachment must not strip the adjacent attachment's source tag"
        )

        loader.requests[1].completion(png)
        XCTAssertNotNil(second.image)
        XCTAssertNil(storage.attribute(DeferredImages.sourceAttribute, at: 0, effectiveRange: nil))
        XCTAssertNil(storage.attribute(DeferredImages.sourceAttribute, at: 1, effectiveRange: nil))
        XCTAssertEqual(host.installedRanges.count, 2)

        // Failure case with distinct alt text on two adjacent same-source attachments.
        let failA = NSTextAttachment()
        let failB = NSTextAttachment()
        let failMutable = NSMutableAttributedString(string: "\u{FFFC}\u{FFFC}")
        failMutable.addAttributes([
            .attachment: failA,
            DeferredImages.sourceAttribute: source,
            DeferredImages.altAttribute: "ALT-A"
        ], range: NSRange(location: 0, length: 1))
        failMutable.addAttributes([
            .attachment: failB,
            DeferredImages.sourceAttribute: source,
            DeferredImages.altAttribute: "ALT-B"
        ], range: NSRange(location: 1, length: 1))

        let failStorage = NSTextStorage(attributedString: failMutable)
        let failHost = StubDeferredHost(storage: failStorage)
        let failLoader = CapturingImageLoader()
        let failResolver = DeferredImageResolver()
        failResolver.imageLoader = failLoader

        failResolver.resolve(host: failHost)
        XCTAssertEqual(failLoader.requests.count, 2)
        failLoader.requests[0].completion(nil)
        XCTAssertEqual(failStorage.string, "ALT-A\u{FFFC}")
        failLoader.requests[1].completion(nil)
        XCTAssertEqual(failStorage.string, "ALT-AALT-B", "each adjacent failure must expand to its own alt text")
    }

    func testMarkdownLinkSerializerEscapesLabelCharactersAndRoundTripsThroughRenderer() throws {
        let cases: [(label: String, url: String)] = [
            ("A]B", "https://example.com/bracket-close"),
            ("foo[1]", "https://example.com/brackets"),
            ("code `x` \\ slash", "https://example.com/code-slash"),
            ("*star* _under_ ~tilde~ <angle> !bang", "https://example.com/punct")
        ]

        let rich = NSMutableAttributedString(string: "**raw** ")
        for (index, item) in cases.enumerated() {
            if index > 0 { rich.append(NSAttributedString(string: " | ")) }
            rich.append(NSAttributedString(
                string: item.label,
                attributes: [.link: try XCTUnwrap(URL(string: item.url))]
            ))
        }

        let markdown = MarkdownLinkSerializer.markdownSource(from: rich)
        XCTAssertTrue(markdown.hasPrefix("**raw** "), "non-link text must remain unescaped raw Markdown")

        let rendered = MarkdownRenderer.render(markdown)
        var renderedLinks: [(text: String, url: String)] = []
        rendered.enumerateAttribute(.link, in: rendered.fullRange, options: []) { value, range, _ in
            guard let url = (value as? URL)?.absoluteString ?? (value as? String) else { return }
            let text = (rendered.string as NSString).substring(with: range)
            renderedLinks.append((text, url))
        }

        XCTAssertEqual(renderedLinks.count, cases.count, "all links must survive CommonMark round-trip: \(markdown)")
        for (actual, expected) in zip(renderedLinks, cases) {
            XCTAssertEqual(actual.text, expected.label, "rendered link text must match original label")
            XCTAssertEqual(actual.url, expected.url, "rendered link destination must match original URL")
        }
    }

    func testDeferredImageResourceBudgetsRejectOversizeAndCancelSlowLocalReads() throws {
        let png = try XCTUnwrap(HTMLImageSourceTests.makePNG(width: 240, height: 120, color: .systemOrange))

        // 1. Oversize data: URI rejected before decode.
        let dataURI = "data:image/png;base64,\(png.base64EncodedString())"
        XCTAssertNil(DeferredImages.dataURI(dataURI, maxBytes: 16))
        XCTAssertEqual(DeferredImages.dataURI(dataURI, maxBytes: png.count + 64), png)

        // 2. Oversize local file rejected by bounded reader.
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try png.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }
        XCTAssertNil(DeferredImages.readBoundedFile(at: tempFile, maxBytes: 16, isCancelled: { false }))
        XCTAssertEqual(DeferredImages.readBoundedFile(at: tempFile, maxBytes: png.count + 64, isCancelled: { false }), png)

        // 3. ImageIO preflight rejects images exceeding pixel/dimension limits before full decode.
        let tightDim = DeferredImages.DecodeLimits(maxBytes: 1024 * 1024, maxPixelDimension: 100, maxPixelCount: 10_000_000, maxFrameCount: 10)
        XCTAssertNil(DeferredImages.decodeImage(png, maxDisplayPixelDimension: 400, limits: tightDim))
        let tightPixels = DeferredImages.DecodeLimits(maxBytes: 1024 * 1024, maxPixelDimension: 1000, maxPixelCount: 5_000, maxFrameCount: 10)
        XCTAssertNil(DeferredImages.decodeImage(png, maxDisplayPixelDimension: 400, limits: tightPixels))

        // 4. Downsampling caps decoded dimensions to display target while preserving aspect ratio.
        let downsampled = try XCTUnwrap(DeferredImages.decodeImage(png, maxDisplayPixelDimension: 80, limits: .default))
        XCTAssertLessThanOrEqual(max(downsampled.pixelSize.width, downsampled.pixelSize.height), 80.5)
        XCTAssertEqual(downsampled.pixelSize.width / downsampled.pixelSize.height, 2.0, accuracy: 0.1)

        // 5. Injectable slow local file reader does not block resolve() and cancels cleanly on reset().
        final class StubLocalHandle: DeferredImageLoadCancellable {
            var isCancelled = false
            func cancel() { isCancelled = true }
        }
        final class CapturingLocalLoader: LocalImageFetching {
            var requests: [(url: URL, maxBytes: Int, handle: StubLocalHandle, completion: (Data?) -> Void)] = []
            func loadFile(at url: URL, maxBytes: Int, completion: @escaping (Data?) -> Void) -> DeferredImageLoadCancellable {
                let handle = StubLocalHandle()
                requests.append((url, maxBytes, handle, completion))
                return handle
            }
        }

        let attachment = NSTextAttachment()
        let storage = NSTextStorage(attributedString: NSAttributedString(
            string: "\u{FFFC}",
            attributes: [
                .attachment: attachment,
                DeferredImages.sourceAttribute: tempFile.absoluteString
            ]
        ))
        let host = StubDeferredHost(storage: storage)
        let localLoader = CapturingLocalLoader()
        let resolver = DeferredImageResolver()
        resolver.localFileLoader = localLoader

        resolver.resolve(host: host)
        XCTAssertEqual(localLoader.requests.count, 1, "file: URLs must load asynchronously through LocalImageFetching")
        XCTAssertNil(attachment.image, "slow local file read must not block resolve()")

        resolver.reset()
        XCTAssertTrue(localLoader.requests[0].handle.isCancelled, "reset() must cancel in-flight local file reads")
        localLoader.requests[0].completion(png)
        XCTAssertNil(attachment.image, "cancelled local callback must not mutate attachment")

        // 6. Real LocalImageFileLoader resolves temp PNG asynchronously off main thread.
        let realAttachment = NSTextAttachment()
        let realStorage = NSTextStorage(attributedString: NSAttributedString(
            string: "\u{FFFC}",
            attributes: [
                .attachment: realAttachment,
                DeferredImages.sourceAttribute: tempFile.absoluteString
            ]
        ))
        let installed = expectation(description: "real local file loaded asynchronously")
        final class AsyncHost: DeferredImageHost {
            let storage: NSTextStorage
            let onInstall: () -> Void
            init(storage: NSTextStorage, onInstall: @escaping () -> Void) {
                self.storage = storage
                self.onInstall = onInstall
            }
            var textStorageForDeferredImages: NSTextStorage? { storage }
            var wrapWidthForDeferredImages: CGFloat { 300 }
            var shouldDeferImageMutation: Bool { false }
            func deferredImageDidInstall(in range: NSRange) { onInstall() }
            func deferredImageDidFallbackToAltText() {}
        }
        let realHost = AsyncHost(storage: realStorage) { installed.fulfill() }
        let realResolver = DeferredImageResolver()
        realResolver.resolve(host: realHost)
        wait(for: [installed], timeout: 2)
        XCTAssertNotNil(realAttachment.image)
    }

    private func makeMultiFrameTIFF(frames: [(width: Int, height: Int)]) throws -> Data {
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(
            data,
            UTType.tiff.identifier as CFString,
            frames.count,
            nil
        ))
        for frame in frames {
            let img = TestImage.make(width: frame.width, height: frame.height, color: .systemBlue)
            let cg = try XCTUnwrap(img.cgImage(forProposedRect: nil, context: nil, hints: nil))
            CGImageDestinationAddImage(dest, cg, nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    func testDecodeImageEnforcesMaxFrameCountCumulativePixelsAndSubsequentFrameDimensions() throws {
        // 1. Frame count exceeding maxFrameCount is rejected.
        let fiveFrames = try makeMultiFrameTIFF(frames: Array(repeating: (10, 10), count: 5))
        let frameCap = DeferredImages.DecodeLimits(
            maxBytes: 10 * 1024 * 1024,
            maxPixelDimension: 1000,
            maxPixelCount: 1_000_000,
            maxFrameCount: 3
        )
        XCTAssertNil(DeferredImages.decodeImage(fiveFrames, maxDisplayPixelDimension: 400, limits: frameCap))

        // 2. Cumulative pixels across frames exceeding maxPixelCount is rejected even if frame 0 is small.
        let cumulativeTIFF = try makeMultiFrameTIFF(frames: [(60, 60), (60, 60), (60, 60)]) // 3 * 3600 = 10_800 px
        let pixelCap = DeferredImages.DecodeLimits(
            maxBytes: 10 * 1024 * 1024,
            maxPixelDimension: 1000,
            maxPixelCount: 8_000,
            maxFrameCount: 10
        )
        XCTAssertNil(
            DeferredImages.decodeImage(cumulativeTIFF, maxDisplayPixelDimension: 400, limits: pixelCap),
            "cumulative pixel budget across all frames must be enforced"
        )

        // 3. Subsequent frame exceeding maxPixelDimension is rejected even when frame 0 is tiny.
        let mixedTIFF = try makeMultiFrameTIFF(frames: [(10, 10), (200, 20)])
        let dimCap = DeferredImages.DecodeLimits(
            maxBytes: 10 * 1024 * 1024,
            maxPixelDimension: 100,
            maxPixelCount: 1_000_000,
            maxFrameCount: 10
        )
        XCTAssertNil(
            DeferredImages.decodeImage(mixedTIFF, maxDisplayPixelDimension: 400, limits: dimCap),
            "oversized frame 1 must not bypass preflight behind a small frame 0"
        )

        // 4. Multi-frame within all limits decodes cleanly.
        let okLimits = DeferredImages.DecodeLimits(
            maxBytes: 10 * 1024 * 1024,
            maxPixelDimension: 1000,
            maxPixelCount: 1_000_000,
            maxFrameCount: 10
        )
        XCTAssertNotNil(DeferredImages.decodeImage(mixedTIFF, maxDisplayPixelDimension: 400, limits: okLimits))
    }

    func testRestorePersistedMetadataHandlesDuplicateAndNegativeIndicesSafely() {
        let attachment = NSTextAttachment()
        let attributed = NSAttributedString(string: "\u{FFFC}", attributes: [.attachment: attachment])
        let duplicateMetadata = [
            DeferredImages.PersistedMetadata(attachmentIndex: 0, source: "https://example.com/first.png", alt: "First"),
            DeferredImages.PersistedMetadata(attachmentIndex: 0, source: "https://example.com/dup.png", alt: "Dup"),
            DeferredImages.PersistedMetadata(attachmentIndex: -1, source: "https://example.com/bad.png", alt: nil)
        ]
        let restored = DeferredImages.restorePersistedMetadata(duplicateMetadata, into: attributed)
        let source = restored.attribute(DeferredImages.sourceAttribute, at: 0, effectiveRange: nil) as? String
        XCTAssertEqual(source, "https://example.com/first.png")
    }

    func testLocalFileDecodingRunsOffMainThreadAndEditingDedupesPendingDataURIs() throws {
        let png = try XCTUnwrap(HTMLImageSourceTests.makePNG(width: 24, height: 24, color: .systemGreen))
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("off-main.png")
        try png.write(to: fileURL)

        let decodedOffMain = expectation(description: "decoder executed on background thread")
        var ranOffMain = false
        var completedOnMain = false
        _ = LocalImageFileLoader.shared.loadDecodedFile(
            at: fileURL,
            maxDisplayPixelDimension: 200,
            limits: .default,
            decoder: { data, maxDim, limits in
                ranOffMain = !Thread.isMainThread
                return DeferredImages.decodeImage(data, maxDisplayPixelDimension: maxDim, limits: limits)
            },
            completion: { image in
                completedOnMain = Thread.isMainThread
                XCTAssertNotNil(image)
                decodedOffMain.fulfill()
            }
        )
        wait(for: [decodedOffMain], timeout: 2)
        XCTAssertTrue(ranOffMain, "local image file decoding must run off the main thread")
        XCTAssertTrue(completedOnMain, "completion must still deliver on the main thread")

        // Repeated resolve() while editing must not repeatedly decode the same pending data URI.
        final class EditingHost: DeferredImageHost {
            let storage: NSTextStorage
            var deferring = true
            var installs = 0
            init(storage: NSTextStorage) { self.storage = storage }
            var textStorageForDeferredImages: NSTextStorage? { storage }
            var wrapWidthForDeferredImages: CGFloat { 300 }
            var shouldDeferImageMutation: Bool { deferring }
            func deferredImageDidInstall(in range: NSRange) { installs += 1 }
            func deferredImageDidFallbackToAltText() {}
        }

        let attachment = NSTextAttachment()
        let dataSource = "data:image/png;base64,\(png.base64EncodedString())"
        let storage = NSTextStorage(attributedString: NSAttributedString(
            string: "\u{FFFC}",
            attributes: [.attachment: attachment, DeferredImages.sourceAttribute: dataSource]
        ))
        let host = EditingHost(storage: storage)
        let resolver = DeferredImageResolver()
        var decodeCalls = 0
        resolver.imageDecoder = { data, maxDim, limits in
            decodeCalls += 1
            return DeferredImages.decodeImage(data, maxDisplayPixelDimension: maxDim, limits: limits)
        }

        resolver.resolve(host: host)
        resolver.resolve(host: host)
        resolver.resolve(host: host)
        XCTAssertEqual(decodeCalls, 1, "already-queued pending data URI must not be re-decoded on repeated resolve() during editing")
        XCTAssertEqual(host.installs, 0)

        host.deferring = false
        resolver.flushPending(host: host)
        XCTAssertEqual(host.installs, 1)
        XCTAssertNotNil(attachment.image)
    }

    func testRemoteImageDecodingRunsOffMainThreadForProductionLoader() throws {
        let png = try XCTUnwrap(HTMLImageSourceTests.makePNG(width: 24, height: 24, color: .systemBlue))
        let loader = RemoteImageLoader { _, _ in png }
        let attachment = NSTextAttachment()
        let storage = NSTextStorage(attributedString: NSAttributedString(
            string: "\u{FFFC}",
            attributes: [.attachment: attachment, DeferredImages.sourceAttribute: "https://example.com/remote.png"]
        ))
        final class AsyncHost: DeferredImageHost {
            let storage: NSTextStorage
            let onInstall: () -> Void
            init(storage: NSTextStorage, onInstall: @escaping () -> Void) {
                self.storage = storage
                self.onInstall = onInstall
            }
            var textStorageForDeferredImages: NSTextStorage? { storage }
            var wrapWidthForDeferredImages: CGFloat { 300 }
            var shouldDeferImageMutation: Bool { false }
            func deferredImageDidInstall(in range: NSRange) { onInstall() }
            func deferredImageDidFallbackToAltText() {}
        }

        let installed = expectation(description: "remote image decoded and installed")
        var ranOffMain = false
        var installedOnMain = false
        let host = AsyncHost(storage: storage) {
            installedOnMain = Thread.isMainThread
            installed.fulfill()
        }
        let resolver = DeferredImageResolver()
        resolver.imageLoader = loader
        resolver.imageDecoder = { data, maxDim, limits in
            ranOffMain = !Thread.isMainThread
            return DeferredImages.decodeImage(data, maxDisplayPixelDimension: maxDim, limits: limits)
        }
        resolver.resolve(host: host)
        wait(for: [installed], timeout: 2)
        XCTAssertTrue(ranOffMain, "production RemoteImageLoader decoding must run off the main thread")
        XCTAssertTrue(installedOnMain, "attachment installation must run on the main thread")
        XCTAssertNotNil(attachment.image)
    }
}
