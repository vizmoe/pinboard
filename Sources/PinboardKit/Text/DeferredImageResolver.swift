import AppKit

/// Host seam for `DeferredImageResolver` so deferred image resolution is
/// testable independently of `TextPinView` and `PinWindowController`.
protocol DeferredImageHost: AnyObject {
    var textStorageForDeferredImages: NSTextStorage? { get }
    var wrapWidthForDeferredImages: CGFloat { get }
    /// True while an interactive rich-text editing session owns the storage,
    /// deferring async image mutations until editing ends.
    var shouldDeferImageMutation: Bool { get }
    func deferredImageDidInstall(in range: NSRange)
    func deferredImageDidFallbackToAltText()
}

/// Resolves `DeferredImages.sourceAttribute` placeholders locally or over the
/// network using a monotonic generation token so stale callbacks from prior
/// documents or modes can never mutate restored attachments.
final class DeferredImageResolver {
    private struct DeferredImage {
        let source: String
        let alt: String?
        let attachment: NSTextAttachment
    }

    private struct PendingResult {
        let generation: UInt64
        let image: DeferredImage
        let decodedImage: NSImage?
    }

    /// Inline `data:` URIs larger than 64 KiB decode asynchronously off the main thread.
    static let asyncDataURIThresholdBytes = 64 * 1024

    var imageLoader: RemoteImageFetching = RemoteImageLoader.shared
    var localFileLoader: LocalImageFetching = LocalImageFileLoader.shared
    var decodeLimits: DeferredImages.DecodeLimits = .default
    /// Optional override for downsampling ceiling in tests.
    var maxDisplayPixelDimensionOverride: CGFloat?
    var imageDecoder: (Data, CGFloat, DeferredImages.DecodeLimits) -> NSImage? = DeferredImages.decodeImage

    private(set) var generation: UInt64 = 0
    private var inFlightAttachments: Set<ObjectIdentifier> = []
    private var activeLoads: [ObjectIdentifier: DeferredImageLoadCancellable] = [:]
    private var failedAttachments: Set<ObjectIdentifier> = []
    private var queuedPendingAttachments: Set<ObjectIdentifier> = []
    private var pendingResults: [PendingResult] = []

    deinit {
        cancelActiveLoads()
    }

    /// Invalidates all in-flight and queued callbacks for prior content and
    /// cancels active decode/file operations.
    func reset() {
        generation &+= 1
        cancelActiveLoads()
        inFlightAttachments.removeAll()
        failedAttachments.removeAll()
        queuedPendingAttachments.removeAll()
        pendingResults.removeAll()
    }

    func resolve(host: DeferredImageHost) {
        let expectedGeneration = generation
        let maxDisplayPixels = maxDisplayPixelDimensionOverride
            ?? max(1600, ceil(host.wrapWidthForDeferredImages * 2))
        let decoder = imageDecoder
        let limits = decodeLimits
        for image in deferredImages(in: host.textStorageForDeferredImages) {
            let attachmentID = ObjectIdentifier(image.attachment)
            guard !failedAttachments.contains(attachmentID),
                  !queuedPendingAttachments.contains(attachmentID) else { continue }

            switch DeferredImages.classify(image.source) {
            case .dataURI(let raw):
                if raw.utf8.count > Self.asyncDataURIThresholdBytes {
                    guard inFlightAttachments.insert(attachmentID).inserted else { continue }
                    let handle = localFileLoader.decodeDataURIAsync(
                        raw,
                        maxDisplayPixelDimension: maxDisplayPixels,
                        limits: limits,
                        decoder: decoder
                    ) { [weak self, weak host] decoded in
                        guard let self else { return }
                        self.inFlightAttachments.remove(attachmentID)
                        self.activeLoads.removeValue(forKey: attachmentID)
                        guard self.generation == expectedGeneration, let host else { return }
                        self.applyDecoded(decoded, for: image, expectedGeneration: expectedGeneration, host: host)
                    }
                    if inFlightAttachments.contains(attachmentID) {
                        activeLoads[attachmentID] = handle
                    }
                } else {
                    let data = DeferredImages.dataURI(raw, maxBytes: limits.maxBytes)
                    let decoded = data.flatMap { decoder($0, maxDisplayPixels, limits) }
                    applyDecoded(decoded, for: image, expectedGeneration: expectedGeneration, host: host)
                }
            case .fileURL(let url):
                guard inFlightAttachments.insert(attachmentID).inserted else { continue }
                let handle = localFileLoader.loadDecodedFile(
                    at: url,
                    maxDisplayPixelDimension: maxDisplayPixels,
                    limits: limits,
                    decoder: decoder
                ) { [weak self, weak host] decoded in
                    guard let self else { return }
                    self.inFlightAttachments.remove(attachmentID)
                    self.activeLoads.removeValue(forKey: attachmentID)
                    guard self.generation == expectedGeneration, let host else { return }
                    self.applyDecoded(decoded, for: image, expectedGeneration: expectedGeneration, host: host)
                }
                if inFlightAttachments.contains(attachmentID) {
                    activeLoads[attachmentID] = handle
                }
            case .remoteURL(let url):
                guard inFlightAttachments.insert(attachmentID).inserted else { continue }
                let handle = imageLoader.fetchDecoded(
                    url,
                    maxDisplayPixelDimension: maxDisplayPixels,
                    limits: limits,
                    decoder: decoder
                ) { [weak self, weak host] decoded in
                    guard let self else { return }
                    self.inFlightAttachments.remove(attachmentID)
                    self.activeLoads.removeValue(forKey: attachmentID)
                    guard self.generation == expectedGeneration, let host else { return }
                    self.applyDecoded(decoded, for: image, expectedGeneration: expectedGeneration, host: host)
                }
                if inFlightAttachments.contains(attachmentID) {
                    activeLoads[attachmentID] = handle
                }
            case .unsupported:
                applyDecoded(nil, for: image, expectedGeneration: expectedGeneration, host: host)
            }
        }
    }

    /// Applies results whose callbacks arrived while rich-text editing was active.
    func flushPending(host: DeferredImageHost) {
        guard !host.shouldDeferImageMutation, !pendingResults.isEmpty else { return }
        let queued = pendingResults
        pendingResults.removeAll()
        queuedPendingAttachments.removeAll()
        for entry in queued where entry.generation == generation {
            applyDecoded(entry.decodedImage, for: entry.image, expectedGeneration: entry.generation, host: host)
        }
    }

    private func cancelActiveLoads() {
        let handles = activeLoads.values
        activeLoads.removeAll()
        for handle in handles {
            handle.cancel()
        }
    }

    private func applyDecoded(
        _ nsImage: NSImage?,
        for image: DeferredImage,
        expectedGeneration: UInt64,
        host: DeferredImageHost
    ) {
        guard generation == expectedGeneration else { return }
        let attachmentID = ObjectIdentifier(image.attachment)
        if host.shouldDeferImageMutation {
            if queuedPendingAttachments.insert(attachmentID).inserted {
                pendingResults.append(PendingResult(generation: expectedGeneration, image: image, decodedImage: nsImage))
            }
            return
        }
        if let nsImage, nsImage.isValid {
            install(nsImage, for: image, host: host)
        } else {
            failedAttachments.insert(attachmentID)
            showAltText(for: image, host: host)
        }
    }

    /// Enumerates attachments individually by character position and identity so
    /// adjacent attachments referencing the same `sourceAttribute` never coalesce.
    private func deferredImages(in storage: NSTextStorage?) -> [DeferredImage] {
        guard let storage, storage.length > 0 else { return [] }
        var images: [DeferredImage] = []
        var seen: Set<ObjectIdentifier> = []
        storage.enumerateAttribute(
            .attachment,
            in: storage.fullRange,
            options: .longestEffectiveRangeNotRequired
        ) { value, range, _ in
            guard value is NSTextAttachment else { return }
            for offset in 0..<range.length {
                let location = range.location + offset
                guard let attachment = storage.attribute(
                    .attachment,
                    at: location,
                    effectiveRange: nil
                ) as? NSTextAttachment,
                      let source = storage.attribute(
                          DeferredImages.sourceAttribute,
                          at: location,
                          effectiveRange: nil
                      ) as? String else { continue }
                let id = ObjectIdentifier(attachment)
                guard seen.insert(id).inserted else { continue }
                let alt = storage.attribute(
                    DeferredImages.altAttribute,
                    at: location,
                    effectiveRange: nil
                ) as? String
                images.append(DeferredImage(source: source, alt: alt, attachment: attachment))
            }
        }
        return images
    }

    private func install(_ nsImage: NSImage, for image: DeferredImage, host: DeferredImageHost) {
        guard let storage = host.textStorageForDeferredImages,
              let range = currentRange(of: image, in: storage) else { return }

        image.attachment.image = nsImage
        image.attachment.bounds = TextLayoutMetrics.imageBounds(
            for: nsImage,
            fitting: host.wrapWidthForDeferredImages
        )
        storage.removeAttribute(DeferredImages.sourceAttribute, range: range)
        storage.removeAttribute(DeferredImages.altAttribute, range: range)
        host.deferredImageDidInstall(in: range)
    }

    /// Replaces failed images that carry alt text (Markdown); placeholders
    /// without alt text (pasted HTML) keep their placeholder in place while
    /// `failedAttachments` prevents repeated refetch attempts.
    private func showAltText(for image: DeferredImage, host: DeferredImageHost) {
        guard let alt = image.alt, !alt.isEmpty,
              let storage = host.textStorageForDeferredImages,
              let range = currentRange(of: image, in: storage) else { return }

        var attributes = storage.attributes(at: range.location, effectiveRange: nil)
        attributes.removeValue(forKey: .attachment)
        attributes.removeValue(forKey: DeferredImages.sourceAttribute)
        attributes.removeValue(forKey: DeferredImages.altAttribute)
        storage.replaceCharacters(in: range, with: NSAttributedString(string: alt, attributes: attributes))
        host.deferredImageDidFallbackToAltText()
    }

    /// Locates the exact single-attachment range matching `image.attachment` by
    /// identity so neighboring attachments with the same source are never touched.
    private func currentRange(of image: DeferredImage, in storage: NSTextStorage) -> NSRange? {
        guard storage.length > 0 else { return nil }
        var found: NSRange?
        storage.enumerateAttribute(
            .attachment,
            in: storage.fullRange,
            options: .longestEffectiveRangeNotRequired
        ) { value, range, stop in
            guard value is NSTextAttachment else { return }
            for offset in 0..<range.length {
                let location = range.location + offset
                guard let attachment = storage.attribute(
                    .attachment,
                    at: location,
                    effectiveRange: nil
                ) as? NSTextAttachment,
                      attachment === image.attachment,
                      (storage.attribute(
                          DeferredImages.sourceAttribute,
                          at: location,
                          effectiveRange: nil
                      ) as? String) == image.source else { continue }
                found = NSRange(location: location, length: 1)
                stop.pointee = true
                return
            }
        }
        return found
    }
}
