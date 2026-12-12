import AppKit
import ImageIO

/// Cancellable handle returned by asynchronous local image file reads.
protocol DeferredImageLoadCancellable: AnyObject {
    func cancel()
}

/// Asynchronous bounded local file loader seam (allows deterministic slow/oversize
/// read injection in tests without blocking the main thread).
protocol LocalImageFetching: AnyObject {
    @discardableResult
    func loadFile(
        at url: URL,
        maxBytes: Int,
        completion: @escaping (Data?) -> Void
    ) -> DeferredImageLoadCancellable

    @discardableResult
    func loadDecodedFile(
        at url: URL,
        maxDisplayPixelDimension: CGFloat,
        limits: DeferredImages.DecodeLimits,
        decoder: @escaping (Data, CGFloat, DeferredImages.DecodeLimits) -> NSImage?,
        completion: @escaping (NSImage?) -> Void
    ) -> DeferredImageLoadCancellable

    @discardableResult
    func decodeDataURIAsync(
        _ source: String,
        maxDisplayPixelDimension: CGFloat,
        limits: DeferredImages.DecodeLimits,
        decoder: @escaping (Data, CGFloat, DeferredImages.DecodeLimits) -> NSImage?,
        completion: @escaping (NSImage?) -> Void
    ) -> DeferredImageLoadCancellable
}

extension LocalImageFetching {
    @discardableResult
    func loadDecodedFile(
        at url: URL,
        maxDisplayPixelDimension: CGFloat,
        limits: DeferredImages.DecodeLimits,
        decoder: @escaping (Data, CGFloat, DeferredImages.DecodeLimits) -> NSImage?,
        completion: @escaping (NSImage?) -> Void
    ) -> DeferredImageLoadCancellable {
        loadFile(at: url, maxBytes: limits.maxBytes) { data in
            guard let data else { completion(nil); return }
            completion(decoder(data, maxDisplayPixelDimension, limits))
        }
    }

    @discardableResult
    func decodeDataURIAsync(
        _ source: String,
        maxDisplayPixelDimension: CGFloat,
        limits: DeferredImages.DecodeLimits,
        decoder: @escaping (Data, CGFloat, DeferredImages.DecodeLimits) -> NSImage?,
        completion: @escaping (NSImage?) -> Void
    ) -> DeferredImageLoadCancellable {
        let data = DeferredImages.dataURI(source, maxBytes: limits.maxBytes)
        let image = data.flatMap { decoder($0, maxDisplayPixelDimension, limits) }
        completion(image)
        return NoOpDeferredImageLoadHandle()
    }
}

final class NoOpDeferredImageLoadHandle: DeferredImageLoadCancellable {
    func cancel() {}
}

final class DeferredOperationHandle: DeferredImageLoadCancellable {
    private weak var operation: BlockOperation?
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        let flag = cancelled
        lock.unlock()
        return flag
    }

    func attach(_ operation: BlockOperation) {
        lock.lock()
        self.operation = operation
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { operation.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let op = operation
        lock.unlock()
        op?.cancel()
    }
}

/// An image whose pixels have to be resolved after the text around it exists.
///
/// Two producers tag attachments this way — `ClipboardReader` for `<img>` tags
/// (AppKit's HTML importer never resolves their content) and
/// `MarkdownRenderer` for `![alt](url)` — and `TextPinView` resolves them once
/// the pin has a window and a wrap width.
enum DeferredImages {
    /// Unified resource ceilings across remote downloads, local files, `data:` URIs,
    /// and ImageIO header preflight before pixel allocation.
    struct DecodeLimits: Equatable {
        var maxBytes: Int
        var maxPixelDimension: Int
        var maxPixelCount: Int64
        var maxFrameCount: Int

        static let `default` = DecodeLimits(
            maxBytes: 20 * 1024 * 1024,
            maxPixelDimension: 16_384,
            maxPixelCount: 40_000_000,
            maxFrameCount: 300
        )
    }

    struct PersistedMetadata: Codable, Equatable {
        /// 0-based index among `.attachment` characters in document order.
        let attachmentIndex: Int
        let source: String
        let alt: String?
    }

    /// The image's `src`/`url`: a `data:` URI, a `file:` URL or an `http(s)`
    /// URL. Relative URLs never resolve, so their alt text stands in.
    static let sourceAttribute = NSAttributedString.Key("Pinboard.DeferredImageSource")

    /// Text shown in place of the image when it cannot be loaded. Only
    /// producers that have alt text set it (Markdown); an HTML placeholder
    /// without one simply stays empty.
    static let altAttribute = NSAttributedString.Key("Pinboard.DeferredImageAlt")

    static let maxImageBytes: Int = DecodeLimits.default.maxBytes

    /// Classifies a deferred image source string without performing I/O.
    enum SourceKind: Equatable {
        case dataURI(String)
        case fileURL(URL)
        case remoteURL(URL)
        case unsupported
    }

    static func classify(_ source: String) -> SourceKind {
        if source.lowercased().hasPrefix("data:") {
            return .dataURI(source)
        }
        guard let url = URL(string: source) else { return .unsupported }
        if url.isFileURL {
            return .fileURL(url)
        }
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return .remoteURL(url)
        }
        return .unsupported
    }

    /// The bounded bytes behind a `data:` URI or `file:` URL. Remote sources return
    /// nil; the caller fetches those asynchronously.
    static func localData(from source: String, maxBytes: Int = maxImageBytes) -> Data? {
        switch classify(source) {
        case .dataURI(let raw):
            return dataURI(raw, maxBytes: maxBytes)
        case .fileURL(let url):
            return readBoundedFile(at: url, maxBytes: maxBytes, isCancelled: { false })
        case .remoteURL, .unsupported:
            return nil
        }
    }

    /// `data:[<image/type>][;base64],<payload>` with pre-decode byte ceiling.
    static func dataURI(_ source: String, maxBytes: Int = maxImageBytes) -> Data? {
        guard maxBytes > 0,
              source.lowercased().hasPrefix("data:"),
              let prefixEnd = source.index(source.startIndex, offsetBy: 5, limitedBy: source.endIndex),
              let comma = source[prefixEnd...].firstIndex(of: ",") else { return nil }
        let metadata = source[prefixEnd..<comma].lowercased()
        guard metadata.hasPrefix("image/") else { return nil }
        let payloadSlice = source[source.index(after: comma)...]
        if metadata.hasSuffix(";base64") {
            // Fast pre-check before allocating: 4 base64 chars encode 3 bytes (allow modest whitespace).
            let maxEncodedBytes = (maxBytes / 3 + 2) * 4 + (maxBytes / 16) + 64
            guard payloadSlice.utf8.count <= maxEncodedBytes else { return nil }
            guard let decoded = Data(base64Encoded: String(payloadSlice), options: [.ignoreUnknownCharacters]),
                  decoded.count <= maxBytes else {
                return nil
            }
            return decoded
        }
        // Percent-encoded payload is at least as long as decoded bytes (at most 3x).
        guard payloadSlice.utf8.count <= maxBytes * 3 + 16,
              let unescaped = String(payloadSlice).removingPercentEncoding else { return nil }
        let data = Data(unescaped.utf8)
        return data.count <= maxBytes ? data : nil
    }

    /// Streams a local file in bounded chunks, aborting before exceeding `maxBytes`
    /// or once `isCancelled()` becomes true.
    static func readBoundedFile(
        at url: URL,
        maxBytes: Int = maxImageBytes,
        chunkSize: Int = 64 * 1024,
        isCancelled: () -> Bool
    ) -> Data? {
        guard url.isFileURL, maxBytes > 0, !isCancelled() else { return nil }
        if let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) {
            if values.isRegularFile == false { return nil }
            if let fileSize = values.fileSize, fileSize > maxBytes { return nil }
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var buffer = Data()
        let step = max(1, chunkSize)
        while !isCancelled() {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: step)
            } catch {
                return nil
            }
            guard let chunk, !chunk.isEmpty else { break }
            if buffer.count + chunk.count > maxBytes {
                return nil
            }
            buffer.append(chunk)
        }
        return isCancelled() ? nil : buffer
    }

    /// Inspects image header properties with ImageIO before allocating pixel buffers,
    /// rejecting oversized dimensions/pixel counts/frame counts and downsampling
    /// images larger than `maxDisplayPixelDimension`.
    static func decodeImage(
        _ data: Data,
        maxDisplayPixelDimension: CGFloat = 1600,
        limits: DecodeLimits = .default
    ) -> NSImage? {
        guard !data.isEmpty, data.count <= limits.maxBytes else { return nil }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0, frameCount <= limits.maxFrameCount else { return nil }

        var maxFrameDimension = 0
        var totalPixels: Int64 = 0
        for index in 0..<frameCount {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let widthNumber = props[kCGImagePropertyPixelWidth] as? NSNumber,
                  let heightNumber = props[kCGImagePropertyPixelHeight] as? NSNumber else {
                return nil
            }
            let pixelWidth = widthNumber.intValue
            let pixelHeight = heightNumber.intValue
            guard pixelWidth > 0, pixelHeight > 0,
                  pixelWidth <= limits.maxPixelDimension,
                  pixelHeight <= limits.maxPixelDimension else {
                return nil
            }
            let framePixels = Int64(pixelWidth) * Int64(pixelHeight)
            let (nextTotal, overflow) = totalPixels.addingReportingOverflow(framePixels)
            guard !overflow, nextTotal <= limits.maxPixelCount else {
                return nil
            }
            totalPixels = nextTotal
            maxFrameDimension = max(maxFrameDimension, max(pixelWidth, pixelHeight))
        }

        let targetMaxPixel = max(64, Int(ceil(maxDisplayPixelDimension)))
        if maxFrameDimension > targetMaxPixel {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: targetMaxPixel,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                return nil
            }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            let size = NSSize(width: cgImage.width, height: cgImage.height)
            rep.size = size
            let image = NSImage(size: size)
            image.addRepresentation(rep)
            return image
        }

        guard let image = NSImage(data: data), image.isValid else { return nil }
        return image
    }

    /// Captures unresolved deferred-image source/alt tags indexed by attachment position
    /// so RTFD serialization can round-trip them via a sidecar file.
    static func extractPersistedMetadata(from attributed: NSAttributedString) -> [PersistedMetadata] {
        guard attributed.length > 0 else { return [] }
        var metadata: [PersistedMetadata] = []
        var attachmentIndex = 0
        attributed.enumerateAttribute(
            .attachment,
            in: attributed.fullRange,
            options: .longestEffectiveRangeNotRequired
        ) { value, range, _ in
            guard value is NSTextAttachment else { return }
            for offset in 0..<range.length {
                let location = range.location + offset
                if let source = attributed.attribute(sourceAttribute, at: location, effectiveRange: nil) as? String {
                    let alt = attributed.attribute(altAttribute, at: location, effectiveRange: nil) as? String
                    metadata.append(PersistedMetadata(attachmentIndex: attachmentIndex, source: source, alt: alt))
                }
                attachmentIndex += 1
            }
        }
        return metadata
    }

    /// Re-attaches persisted deferred-image source/alt tags to decoded RTFD attachments.
    static func restorePersistedMetadata(
        _ metadata: [PersistedMetadata],
        into attributed: NSAttributedString
    ) -> NSAttributedString {
        guard !metadata.isEmpty, attributed.length > 0 else { return attributed }
        var byIndex: [Int: PersistedMetadata] = [:]
        for entry in metadata where entry.attachmentIndex >= 0 {
            if byIndex[entry.attachmentIndex] == nil {
                byIndex[entry.attachmentIndex] = entry
            }
        }
        guard !byIndex.isEmpty else { return attributed }
        let mutable = NSMutableAttributedString(attributedString: attributed)
        var attachmentIndex = 0
        mutable.enumerateAttribute(
            .attachment,
            in: mutable.fullRange,
            options: .longestEffectiveRangeNotRequired
        ) { value, range, _ in
            guard value is NSTextAttachment else { return }
            for offset in 0..<range.length {
                let location = range.location + offset
                if let entry = byIndex[attachmentIndex] {
                    let charRange = NSRange(location: location, length: 1)
                    mutable.addAttribute(sourceAttribute, value: entry.source, range: charRange)
                    if let alt = entry.alt {
                        mutable.addAttribute(altAttribute, value: alt, range: charRange)
                    }
                }
                attachmentIndex += 1
            }
        }
        return mutable
    }
}

/// Bounded background reader for `file:` image URLs so disk reads never block
/// the main thread and cancel cleanly when a pin resets or closes.
final class LocalImageFileLoader: LocalImageFetching {
    static let shared = LocalImageFileLoader()

    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Pinboard local image reads"
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    @discardableResult
    func loadFile(
        at url: URL,
        maxBytes: Int,
        completion: @escaping (Data?) -> Void
    ) -> DeferredImageLoadCancellable {
        let handle = DeferredOperationHandle()
        let operation = BlockOperation {
            guard !handle.isCancelled else { return }
            let data = DeferredImages.readBoundedFile(at: url, maxBytes: maxBytes) {
                handle.isCancelled
            }
            guard !handle.isCancelled else { return }
            DispatchQueue.main.async {
                guard !handle.isCancelled else { return }
                completion(data)
            }
        }
        handle.attach(operation)
        queue.addOperation(operation)
        return handle
    }

    @discardableResult
    func loadDecodedFile(
        at url: URL,
        maxDisplayPixelDimension: CGFloat,
        limits: DeferredImages.DecodeLimits,
        decoder: @escaping (Data, CGFloat, DeferredImages.DecodeLimits) -> NSImage?,
        completion: @escaping (NSImage?) -> Void
    ) -> DeferredImageLoadCancellable {
        let handle = DeferredOperationHandle()
        let operation = BlockOperation {
            guard !handle.isCancelled else { return }
            let data = DeferredImages.readBoundedFile(at: url, maxBytes: limits.maxBytes) {
                handle.isCancelled
            }
            guard !handle.isCancelled else { return }
            let decoded = data.flatMap { decoder($0, maxDisplayPixelDimension, limits) }
            guard !handle.isCancelled else { return }
            DispatchQueue.main.async {
                guard !handle.isCancelled else { return }
                completion(decoded)
            }
        }
        handle.attach(operation)
        queue.addOperation(operation)
        return handle
    }

    @discardableResult
    func decodeDataURIAsync(
        _ source: String,
        maxDisplayPixelDimension: CGFloat,
        limits: DeferredImages.DecodeLimits,
        decoder: @escaping (Data, CGFloat, DeferredImages.DecodeLimits) -> NSImage?,
        completion: @escaping (NSImage?) -> Void
    ) -> DeferredImageLoadCancellable {
        let handle = DeferredOperationHandle()
        let operation = BlockOperation {
            guard !handle.isCancelled else { return }
            let data = DeferredImages.dataURI(source, maxBytes: limits.maxBytes)
            guard !handle.isCancelled else { return }
            let decoded = data.flatMap { decoder($0, maxDisplayPixelDimension, limits) }
            guard !handle.isCancelled else { return }
            DispatchQueue.main.async {
                guard !handle.isCancelled else { return }
                completion(decoded)
            }
        }
        handle.attach(operation)
        queue.addOperation(operation)
        return handle
    }
}
