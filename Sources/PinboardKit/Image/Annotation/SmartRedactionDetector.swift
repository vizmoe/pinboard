import CoreGraphics
import CoreML
import Foundation
import Vision

/// Offline sensitive-content detector backed by macOS Vision (`VNDetectBarcodesRequest`
/// and `VNRecognizeTextRequest`). Returns candidate rects in full base-image bottom-left
/// pixel coordinates, respecting any active `cropRect`.
enum SmartRedactionDetector {
    private static let detectionQueue = DispatchQueue(
        label: "com.pinboard.smart-redaction",
        qos: .userInitiated
    )

    static func detectAsync(
        in cgImage: CGImage,
        imageSize: CGSize? = nil,
        cropRect: CGRect? = nil,
        completion: @escaping (Result<SmartRedactionScanResult, Error>) -> Void
    ) {
        detectionQueue.async {
            let outcome = Result { try detect(in: cgImage, imageSize: imageSize, cropRect: cropRect) }
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    static func detect(
        in cgImage: CGImage,
        imageSize: CGSize? = nil,
        cropRect: CGRect? = nil
    ) throws -> SmartRedactionScanResult {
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

        let targetWidth = targetImage.width
        let targetHeight = targetImage.height
        let (barcodes, textObservations) = try runVisionRequests(on: targetImage)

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
        on cgImage: CGImage
    ) throws -> ([VNBarcodeObservation], [VNRecognizedTextObservation]) {
        do {
            return try executeRequests(on: cgImage, cpuOnly: false)
        } catch {
            // Headless or virtualized hosts without a Metal GPU may reject default
            // Vision compute dispatch; retry once explicitly on CPU.
            return try executeRequests(on: cgImage, cpuOnly: true)
        }
    }

    private static func executeRequests(
        on cgImage: CGImage,
        cpuOnly: Bool
    ) throws -> ([VNBarcodeObservation], [VNRecognizedTextObservation]) {
        let (barcodeRequest, textRequest) = makeRequests(cpuOnly: cpuOnly)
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
