import CoreGraphics
import CoreML
import Foundation
import Vision

/// Cancellable handle returned by `SmartRedactionDetector.detectAsync`.
final class SmartRedactionScanHandle {
    private let lock = NSLock()
    private var cancelled = false
    private var onCancel: (() -> Void)?

    var isCancelled: Bool {
        lock.lock()
        let value = cancelled
        lock.unlock()
        return value
    }

    init(onCancel: (() -> Void)? = nil) {
        self.onCancel = onCancel
    }

    func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        let callback = onCancel
        onCancel = nil
        lock.unlock()
        callback?()
    }
}

/// Manages queued Vision detection jobs with cancellation, active `VNRequest`
/// interruption, and in-flight coalescing across identical image/crop requests.
final class SmartRedactionScanCoordinator {
    typealias Runner = (
        CGImage,
        CGSize?,
        CGRect?,
        _ isCancelled: @escaping () -> Bool,
        _ registerRequests: @escaping ([VNRequest]) -> Void
    ) throws -> SmartRedactionScanResult

    private struct ScanKey: Hashable {
        let imageID: ObjectIdentifier
        let imageWidth: CGFloat?
        let imageHeight: CGFloat?
        let cropX: CGFloat?
        let cropY: CGFloat?
        let cropWidth: CGFloat?
        let cropHeight: CGFloat?

        init(cgImage: CGImage, imageSize: CGSize?, cropRect: CGRect?) {
            self.imageID = ObjectIdentifier(cgImage)
            self.imageWidth = imageSize?.width
            self.imageHeight = imageSize?.height
            self.cropX = cropRect?.origin.x
            self.cropY = cropRect?.origin.y
            self.cropWidth = cropRect?.size.width
            self.cropHeight = cropRect?.size.height
        }
    }

    private final class Waiter {
        let id = UUID()
        let completion: (Result<SmartRedactionScanResult, Error>) -> Void
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool {
            lock.lock()
            let value = cancelled
            lock.unlock()
            return value
        }

        init(completion: @escaping (Result<SmartRedactionScanResult, Error>) -> Void) {
            self.completion = completion
        }

        func markCancelled() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }

    private final class InFlightJob {
        let key: ScanKey
        var waiters: [UUID: Waiter] = [:]
        var activeRequests: [VNRequest] = []
        var isCancelled = false

        init(key: ScanKey) {
            self.key = key
        }
    }

    static let shared = SmartRedactionScanCoordinator()

    private let detectionQueue: DispatchQueue
    private let runner: Runner
    private let stateLock = NSLock()
    private var inFlight: [ScanKey: InFlightJob] = [:]

    init(
        queueLabel: String = "com.pinboard.smart-redaction",
        runner: @escaping Runner = SmartRedactionDetector.detectCancellable
    ) {
        self.detectionQueue = DispatchQueue(label: queueLabel, qos: .userInitiated)
        self.runner = runner
    }

    @discardableResult
    func detectAsync(
        in cgImage: CGImage,
        imageSize: CGSize? = nil,
        cropRect: CGRect? = nil,
        completion: @escaping (Result<SmartRedactionScanResult, Error>) -> Void
    ) -> SmartRedactionScanHandle {
        let key = ScanKey(cgImage: cgImage, imageSize: imageSize, cropRect: cropRect)
        let waiter = Waiter(completion: completion)
        let job: InFlightJob
        let shouldEnqueue: Bool

        stateLock.lock()
        if let existing = inFlight[key], !existing.isCancelled {
            existing.waiters[waiter.id] = waiter
            job = existing
            shouldEnqueue = false
        } else {
            let created = InFlightJob(key: key)
            created.waiters[waiter.id] = waiter
            inFlight[key] = created
            job = created
            shouldEnqueue = true
        }
        stateLock.unlock()

        let handle = SmartRedactionScanHandle { [weak self, weak job] in
            waiter.markCancelled()
            guard let self, let job else { return }
            self.cancelWaiter(waiter.id, in: job)
        }

        if shouldEnqueue {
            detectionQueue.async { [weak self] in
                self?.execute(job: job, cgImage: cgImage, imageSize: imageSize, cropRect: cropRect)
            }
        }
        return handle
    }

    private func cancelWaiter(_ waiterID: UUID, in job: InFlightJob) {
        var requestsToCancel: [VNRequest] = []
        stateLock.lock()
        job.waiters.removeValue(forKey: waiterID)
        if job.waiters.isEmpty {
            job.isCancelled = true
            if inFlight[job.key] === job {
                inFlight.removeValue(forKey: job.key)
            }
            requestsToCancel = job.activeRequests
            job.activeRequests = []
        }
        stateLock.unlock()

        for request in requestsToCancel {
            request.cancel()
        }
    }

    private func isJobCancelled(_ job: InFlightJob) -> Bool {
        stateLock.lock()
        let cancelled = job.isCancelled
        stateLock.unlock()
        return cancelled
    }

    private func setActiveRequests(_ requests: [VNRequest], for job: InFlightJob) {
        var cancelImmediately: [VNRequest] = []
        stateLock.lock()
        if job.isCancelled {
            cancelImmediately = requests
            job.activeRequests = []
        } else {
            job.activeRequests = requests
        }
        stateLock.unlock()

        for request in cancelImmediately {
            request.cancel()
        }
    }

    private func execute(
        job: InFlightJob,
        cgImage: CGImage,
        imageSize: CGSize?,
        cropRect: CGRect?
    ) {
        guard !isJobCancelled(job) else { return }
        let outcome = Result {
            try runner(
                cgImage,
                imageSize,
                cropRect,
                { [weak self, weak job] in
                    guard let self, let job else { return true }
                    return self.isJobCancelled(job)
                },
                { [weak self, weak job] requests in
                    guard let self, let job else { return }
                    self.setActiveRequests(requests, for: job)
                }
            )
        }
        setActiveRequests([], for: job)

        stateLock.lock()
        if inFlight[job.key] === job {
            inFlight.removeValue(forKey: job.key)
        }
        let cancelled = job.isCancelled
        let waiters = Array(job.waiters.values)
        job.waiters.removeAll()
        stateLock.unlock()

        guard !cancelled, !waiters.isEmpty else { return }
        DispatchQueue.main.async {
            for waiter in waiters where !waiter.isCancelled {
                waiter.completion(outcome)
            }
        }
    }
}

/// Offline sensitive-content detector backed by macOS Vision (`VNDetectBarcodesRequest`
/// and `VNRecognizeTextRequest`). Returns candidate rects in full base-image bottom-left
/// pixel coordinates, respecting any active `cropRect`.
enum SmartRedactionDetector {
    @discardableResult
    static func detectAsync(
        in cgImage: CGImage,
        imageSize: CGSize? = nil,
        cropRect: CGRect? = nil,
        completion: @escaping (Result<SmartRedactionScanResult, Error>) -> Void
    ) -> SmartRedactionScanHandle {
        SmartRedactionScanCoordinator.shared.detectAsync(
            in: cgImage,
            imageSize: imageSize,
            cropRect: cropRect,
            completion: completion
        )
    }

    static func detect(
        in cgImage: CGImage,
        imageSize: CGSize? = nil,
        cropRect: CGRect? = nil
    ) throws -> SmartRedactionScanResult {
        try detectCancellable(
            in: cgImage,
            imageSize: imageSize,
            cropRect: cropRect,
            isCancelled: { false },
            registerRequests: { _ in }
        )
    }

    static func detectCancellable(
        in cgImage: CGImage,
        imageSize: CGSize? = nil,
        cropRect: CGRect? = nil,
        isCancelled: () -> Bool,
        registerRequests: ([VNRequest]) -> Void
    ) throws -> SmartRedactionScanResult {
        if isCancelled() { return SmartRedactionScanResult(candidates: []) }
        let cgWidth = CGFloat(cgImage.width)
        let cgHeight = CGFloat(cgImage.height)
        guard cgWidth > 0, cgHeight > 0 else {
            return SmartRedactionScanResult(candidates: [])
        }
        let targetCoordSize = imageSize ?? CGSize(width: cgWidth, height: cgHeight)
        guard targetCoordSize.width > 0, targetCoordSize.height > 0 else {
            return SmartRedactionScanResult(candidates: [])
        }
        let scaleX = targetCoordSize.width / cgWidth
        let scaleY = targetCoordSize.height / cgHeight
        let cgFullBounds = CGRect(x: 0, y: 0, width: cgWidth, height: cgHeight)

        let targetImage: CGImage
        let cgOriginOffset: CGPoint
        let activeBounds: CGRect

        if let cropRect {
            let cgCrop = CGRect(
                x: cropRect.minX / scaleX,
                y: cropRect.minY / scaleY,
                width: cropRect.width / scaleX,
                height: cropRect.height / scaleY
            ).intersection(cgFullBounds)
            guard cgCrop.width >= 2, cgCrop.height >= 2 else {
                return SmartRedactionScanResult(candidates: [])
            }
            // `cropRect` uses bottom-left origin; `CGImage.cropping(to:)` uses top-left origin.
            let topLeftCrop = CGRect(
                x: cgCrop.minX,
                y: cgHeight - cgCrop.maxY,
                width: cgCrop.width,
                height: cgCrop.height
            ).integral.intersection(cgFullBounds)
            if let cropped = cgImage.cropping(to: topLeftCrop) {
                targetImage = cropped
                cgOriginOffset = CGPoint(x: topLeftCrop.minX, y: cgHeight - topLeftCrop.maxY)
                activeBounds = CGRect(
                    x: cgOriginOffset.x * scaleX,
                    y: cgOriginOffset.y * scaleY,
                    width: CGFloat(cropped.width) * scaleX,
                    height: CGFloat(cropped.height) * scaleY
                )
            } else {
                targetImage = cgImage
                cgOriginOffset = .zero
                activeBounds = CGRect(origin: .zero, size: targetCoordSize)
            }
        } else {
            targetImage = cgImage
            cgOriginOffset = .zero
            activeBounds = CGRect(origin: .zero, size: targetCoordSize)
        }

        if isCancelled() { return SmartRedactionScanResult(candidates: []) }
        let targetWidth = targetImage.width
        let targetHeight = targetImage.height
        let (barcodes, textObservations) = try runVisionRequests(
            on: targetImage,
            isCancelled: isCancelled,
            registerRequests: registerRequests
        )
        if isCancelled() { return SmartRedactionScanResult(candidates: []) }

        func toAnnotationRect(_ normalizedBox: CGRect) -> CGRect {
            let localCG = VNImageRectForNormalizedRect(normalizedBox, targetWidth, targetHeight)
            let fullCG = localCG.offsetBy(dx: cgOriginOffset.x, dy: cgOriginOffset.y)
            return CGRect(
                x: fullCG.minX * scaleX,
                y: fullCG.minY * scaleY,
                width: fullCG.width * scaleX,
                height: fullCG.height * scaleY
            )
        }

        var candidates: [SmartRedactionCandidate] = []
        for observation in barcodes {
            let fullRect = toAnnotationRect(observation.boundingBox)
            let pad = max(4, min(16, max(fullRect.width, fullRect.height) * 0.06))
            let padded = fullRect.insetBy(dx: -pad, dy: -pad).intersection(activeBounds)
            guard padded.width > 1, padded.height > 1 else { continue }
            let category: SmartRedactionCategory = isQRSymbology(observation.symbology) ? .qrCode : .barcode
            candidates.append(SmartRedactionCandidate(
                category: category,
                rect: padded,
                matchedText: observation.payloadStringValue
            ))
        }

        let recognizedLines: [RecognizedTextLine] = textObservations.compactMap { observation in
            guard let top = observation.topCandidates(1).first else { return nil }
            let lineFull = toAnnotationRect(observation.boundingBox)
            return RecognizedTextLine(text: top.string, boundingBox: lineFull) { range in
                guard let subBox = try? top.boundingBox(for: range) else { return nil }
                return toAnnotationRect(subBox.boundingBox)
            }
        }

        candidates.append(contentsOf: SmartRedactionClassifier.classify(
            lines: recognizedLines,
            bounds: activeBounds
        ))
        return SmartRedactionScanResult(candidates: candidates)
    }

    private static func isQRSymbology(_ symbology: VNBarcodeSymbology) -> Bool {
        symbology == .qr || symbology == .microQR
    }

    private static func makeRequests(cpuOnly: Bool) -> (VNDetectBarcodesRequest, VNRecognizeTextRequest) {
        let barcodeRequest = VNDetectBarcodesRequest()
        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = true
        textRequest.automaticallyDetectsLanguage = true
        if cpuOnly {
            configureCPUCompute(barcodeRequest)
            configureCPUCompute(textRequest)
        }
        return (barcodeRequest, textRequest)
    }

    private static func runVisionRequests(
        on cgImage: CGImage,
        isCancelled: () -> Bool,
        registerRequests: ([VNRequest]) -> Void
    ) throws -> ([VNBarcodeObservation], [VNRecognizedTextObservation]) {
        do {
            return try executeRequests(
                on: cgImage,
                cpuOnly: false,
                isCancelled: isCancelled,
                registerRequests: registerRequests
            )
        } catch {
            if isCancelled() { return ([], []) }
            // Headless or virtualized hosts without a Metal GPU may reject default
            // Vision compute dispatch; retry once explicitly on CPU.
            return try executeRequests(
                on: cgImage,
                cpuOnly: true,
                isCancelled: isCancelled,
                registerRequests: registerRequests
            )
        }
    }

    private static func executeRequests(
        on cgImage: CGImage,
        cpuOnly: Bool,
        isCancelled: () -> Bool,
        registerRequests: ([VNRequest]) -> Void
    ) throws -> ([VNBarcodeObservation], [VNRecognizedTextObservation]) {
        if isCancelled() { return ([], []) }
        let (barcodeRequest, textRequest) = makeRequests(cpuOnly: cpuOnly)
        registerRequests([barcodeRequest, textRequest])
        defer { registerRequests([]) }
        if isCancelled() { return ([], []) }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([barcodeRequest, textRequest])
        return (barcodeRequest.results ?? [], textRequest.results ?? [])
    }

    private static func configureCPUCompute(_ request: VNRequest) {
        if #available(macOS 14.0, *) {
            if let stageDevices = try? request.supportedComputeStageDevices,
               let devices = stageDevices[.main],
               let cpu = devices.first(where: { device in
                   if case .cpu = device { return true }
                   return false
               }) {
                request.setComputeDevice(cpu, for: .main)
            }
        } else {
            request.usesCPUOnly = true
        }
    }
}
