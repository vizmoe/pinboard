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
        let data: Data?
    }

    var imageLoader: RemoteImageFetching = RemoteImageLoader.shared
    private(set) var generation: UInt64 = 0
    private var inFlightAttachments: Set<ObjectIdentifier> = []
    private var failedAttachments: Set<ObjectIdentifier> = []
    private var pendingResults: [PendingResult] = []

    /// Invalidates all in-flight and queued callbacks for prior content.
    func reset() {
        generation &+= 1
        inFlightAttachments.removeAll()
        failedAttachments.removeAll()
        pendingResults.removeAll()
    }

    func resolve(host: DeferredImageHost) {
        let expectedGeneration = generation
        for image in deferredImages(in: host.textStorageForDeferredImages) {
            let attachmentID = ObjectIdentifier(image.attachment)
            guard !failedAttachments.contains(attachmentID) else { continue }

            if let data = DeferredImages.localData(from: image.source) {
                applyResult(data, for: image, expectedGeneration: expectedGeneration, host: host)
            } else if let url = URL(string: image.source),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" {
                guard inFlightAttachments.insert(attachmentID).inserted else { continue }
                imageLoader.fetch(url) { [weak self, weak host] data in
                    guard let self else { return }
                    self.inFlightAttachments.remove(attachmentID)
                    guard self.generation == expectedGeneration, let host else { return }
                    self.applyResult(data, for: image, expectedGeneration: expectedGeneration, host: host)
                }
            } else {
                applyResult(nil, for: image, expectedGeneration: expectedGeneration, host: host)
            }
        }
    }

    /// Applies results whose callbacks arrived while rich-text editing was active.
    func flushPending(host: DeferredImageHost) {
        guard !host.shouldDeferImageMutation, !pendingResults.isEmpty else { return }
        let queued = pendingResults
        pendingResults.removeAll()
        for entry in queued where entry.generation == generation {
            applyResult(entry.data, for: entry.image, expectedGeneration: entry.generation, host: host)
        }
    }

    private func applyResult(
        _ data: Data?,
        for image: DeferredImage,
        expectedGeneration: UInt64,
        host: DeferredImageHost
    ) {
        guard generation == expectedGeneration else { return }
        if host.shouldDeferImageMutation {
            pendingResults.append(PendingResult(generation: expectedGeneration, image: image, data: data))
            return
        }
        if let data, let nsImage = NSImage(data: data), nsImage.isValid {
            install(nsImage, for: image, host: host)
        } else {
            failedAttachments.insert(ObjectIdentifier(image.attachment))
            showAltText(for: image, host: host)
        }
    }

    private func deferredImages(in storage: NSTextStorage?) -> [DeferredImage] {
        guard let storage else { return [] }
        var images: [DeferredImage] = []
        storage.enumerateAttribute(
            DeferredImages.sourceAttribute,
            in: storage.fullRange,
            options: []
        ) { value, range, _ in
            guard let source = value as? String,
                  let attachment = storage.attribute(
                      .attachment,
                      at: range.location,
                      effectiveRange: nil
                  ) as? NSTextAttachment else { return }
            images.append(DeferredImage(
                source: source,
                alt: storage.attribute(
                    DeferredImages.altAttribute,
                    at: range.location,
                    effectiveRange: nil
                ) as? String,
                attachment: attachment
            ))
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

    private func currentRange(of image: DeferredImage, in storage: NSTextStorage) -> NSRange? {
        var found: NSRange?
        storage.enumerateAttribute(
            DeferredImages.sourceAttribute,
            in: storage.fullRange,
            options: []
        ) { value, range, stop in
            guard (value as? String) == image.source,
                  (storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment)
                    === image.attachment else { return }
            found = range
            stop.pointee = true
        }
        return found
    }
}
