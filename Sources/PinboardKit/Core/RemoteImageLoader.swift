import AppKit
import SafeImageDownload

protocol RemoteImageFetching {
    /// Main-thread completion. nil means the image is unavailable; the display
    /// boundary deliberately keeps alt text while canonical source stays intact.
    func fetch(_ url: URL, completion: @escaping (Data?) -> Void)

    /// Fetches and decodes an image payload with bounded display sizing.
    /// Production loaders decode off the main thread; test stubs inherit a
    /// synchronous decode fallback via the default extension.
    @discardableResult
    func fetchDecoded(
        _ url: URL,
        maxDisplayPixelDimension: CGFloat,
        limits: DeferredImages.DecodeLimits,
        decoder: @escaping (Data, CGFloat, DeferredImages.DecodeLimits) -> NSImage?,
        completion: @escaping (NSImage?) -> Void
    ) -> DeferredImageLoadCancellable
}

extension RemoteImageFetching {
    @discardableResult
    func fetchDecoded(
        _ url: URL,
        maxDisplayPixelDimension: CGFloat,
        limits: DeferredImages.DecodeLimits,
        decoder: @escaping (Data, CGFloat, DeferredImages.DecodeLimits) -> NSImage?,
        completion: @escaping (NSImage?) -> Void
    ) -> DeferredImageLoadCancellable {
        fetch(url) { data in
            let decoded = data.flatMap { decoder($0, maxDisplayPixelDimension, limits) }
            completion(decoded)
        }
        return NoOpDeferredImageLoadHandle()
    }
}

/// Bounded image downloads. DNS answers are validated at socket creation (also
/// after redirects), never by a racy preflight lookup. No cookies, credentials
/// or environment proxies are used. The byte limit is enforced while receiving.
final class RemoteImageLoader: RemoteImageFetching {
    static let shared = RemoteImageLoader()

    struct DownloadError: Error {
        static let fileSizeExceededCode: Int32 = 63
        let code: Int32
    }

    private let maximumBytes: Int
    private let download: (URL, Int) throws -> Data
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Pinboard image downloads"
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let decodeQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Pinboard remote image decode"
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var pending: [URL: [(Data?) -> Void]] = [:]
    private let cache: NSCache<NSURL, NSData> = {
        let cache = NSCache<NSURL, NSData>()
        cache.countLimit = 64
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    init(maximumBytes: Int = 20 * 1024 * 1024,
         download: @escaping (URL, Int) throws -> Data = RemoteImageLoader.download) {
        precondition(maximumBytes > 0)
        self.maximumBytes = maximumBytes
        self.download = download
    }

    private static func download(_ url: URL, limit: Int) throws -> Data {
        var bytes: UnsafeMutablePointer<UInt8>?
        var length = 0
        let code = pinboard_download_image(url.absoluteString, limit, &bytes, &length)
        guard code == 0 else { throw DownloadError(code: code) }
        guard let bytes else { return Data() }
        return Data(bytesNoCopy: bytes, count: length, deallocator: .free)
    }

    func fetch(_ url: URL, completion: @escaping (Data?) -> Void) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.fetch(url, completion: completion) }
            return
        }
        guard ["http", "https"].contains(url.scheme?.lowercased()),
              url.host != nil, url.user == nil, url.password == nil else {
            completion(nil)
            return
        }
        if let cached = cache.object(forKey: url as NSURL) {
            completion(cached as Data)
            return
        }
        if var waiters = pending[url] {
            guard waiters.count < 64 else {
                NSLog("Pinboard image request has too many waiting displays")
                completion(nil)
                return
            }
            waiters.append(completion)
            pending[url] = waiters
            return
        }
        guard pending.count < 64 else {
            NSLog("Pinboard image queue is full")
            completion(nil)
            return
        }
        pending[url] = [completion]
        queue.addOperation { [self] in
            let result: Result<Data, Error> = Result {
                let data = try download(url, maximumBytes)
                guard data.count <= maximumBytes else {
                    throw DownloadError(code: DownloadError.fileSizeExceededCode)
                }
                return data
            }
            DispatchQueue.main.async { [self] in
                let data: Data?
                switch result {
                case .success(let bytes):
                    if !bytes.isEmpty {
                        cache.setObject(bytes as NSData, forKey: url as NSURL, cost: bytes.count)
                    }
                    data = bytes
                case .failure(let error):
                    NSLog("Pinboard image download failed: %@", String(describing: error))
                    data = nil
                }
                let callbacks = pending.removeValue(forKey: url) ?? []
                callbacks.forEach { $0(data) }
            }
        }
    }

    @discardableResult
    func fetchDecoded(
        _ url: URL,
        maxDisplayPixelDimension: CGFloat,
        limits: DeferredImages.DecodeLimits,
        decoder: @escaping (Data, CGFloat, DeferredImages.DecodeLimits) -> NSImage?,
        completion: @escaping (NSImage?) -> Void
    ) -> DeferredImageLoadCancellable {
        let handle = DeferredOperationHandle()
        fetch(url) { [weak self] data in
            guard !handle.isCancelled else { return }
            guard let self, let data else {
                completion(nil)
                return
            }
            let operation = BlockOperation {
                guard !handle.isCancelled else { return }
                let decoded = decoder(data, maxDisplayPixelDimension, limits)
                guard !handle.isCancelled else { return }
                DispatchQueue.main.async {
                    guard !handle.isCancelled else { return }
                    completion(decoded)
                }
            }
            handle.attach(operation)
            self.decodeQueue.addOperation(operation)
        }
        return handle
    }
}
