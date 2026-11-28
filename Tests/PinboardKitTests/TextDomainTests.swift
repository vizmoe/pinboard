import AppKit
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
}
