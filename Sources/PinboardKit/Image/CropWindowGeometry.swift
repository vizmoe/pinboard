import AppKit

/// Pure state transitions coordinating an image pin's window size across
/// crop apply, crop undo/redo, and reset operations.
enum CropWindowGeometry {
    enum State: Equatable {
        case uncropped(sourceSize: CGSize)
        case cropped(sourceSize: CGSize, uncroppedWindowSize: CGSize, croppedWindowSize: CGSize)

        var sourceSize: CGSize {
            switch self {
            case .uncropped(let size), .cropped(let size, _, _): return size
            }
        }

        var uncroppedWindowSize: CGSize? {
            if case .cropped(_, let uncropped, _) = self { return uncropped }
            return nil
        }
    }

    static func initialState(pixelSize: CGSize, cropRect: CGRect?) -> State {
        if let cropRect {
            return .cropped(
                sourceSize: cropRect.size,
                uncroppedWindowSize: pixelSize,
                croppedWindowSize: cropRect.size
            )
        }
        return .uncropped(sourceSize: pixelSize)
    }

    static func croppedWindowSize(
        for sourceSize: CGSize,
        displayScale: (x: CGFloat, y: CGFloat),
        minimumPinSize: CGSize,
        maximumPinSize: CGSize? = nil
    ) -> CGSize {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return minimumPinSize }
        let positiveScales = [displayScale.x, displayScale.y].filter { $0 > 0 }
        let baseScale = positiveScales.min() ?? 1
        var width = sourceSize.width * baseScale
        var height = sourceSize.height * baseScale

        if width < minimumPinSize.width || height < minimumPinSize.height {
            let up = max(minimumPinSize.width / width, minimumPinSize.height / height)
            width *= up
            height *= up
        }
        if let maxSize = maximumPinSize, maxSize.width > 0, maxSize.height > 0 {
            let effectiveMaxW = max(maxSize.width, minimumPinSize.width)
            let effectiveMaxH = max(maxSize.height, minimumPinSize.height)
            if width > effectiveMaxW || height > effectiveMaxH {
                let down = min(effectiveMaxW / width, effectiveMaxH / height, 1)
                width *= down
                height *= down
            }
            return CGSize(
                width: min(max(width.rounded(), minimumPinSize.width), effectiveMaxW),
                height: min(max(height.rounded(), minimumPinSize.height), effectiveMaxH)
            )
        }
        return CGSize(
            width: max(width.rounded(), minimumPinSize.width),
            height: max(height.rounded(), minimumPinSize.height)
        )
    }

    static func reconcile(
        currentState: State,
        cropRect: CGRect?,
        pixelSize: CGSize,
        windowSize: CGSize?,
        minimumPinSize: CGSize,
        maximumPinSize: CGSize? = nil
    ) -> (nextState: State, targetWindowSize: CGSize?) {
        let currentSourceSize = cropRect?.size ?? pixelSize
        let previousSize = currentState.sourceSize

        if previousSize != currentSourceSize,
           previousSize.width > 0, previousSize.height > 0,
           let windowSize {
            if cropRect == nil,
               case .cropped(_, let uncropped, let cropped) = currentState,
               windowSize == cropped {
                return (.uncropped(sourceSize: currentSourceSize), uncropped)
            }
            let beforeCrop = previousSize == pixelSize ? windowSize : currentState.uncroppedWindowSize
            let scale = (x: windowSize.width / previousSize.width, y: windowSize.height / previousSize.height)
            let nextWindowSize = croppedWindowSize(
                for: currentSourceSize,
                displayScale: scale,
                minimumPinSize: minimumPinSize,
                maximumPinSize: maximumPinSize
            )
            if let beforeCrop, cropRect != nil {
                return (
                    .cropped(
                        sourceSize: currentSourceSize,
                        uncroppedWindowSize: beforeCrop,
                        croppedWindowSize: nextWindowSize
                    ),
                    nextWindowSize
                )
            }
            return (.uncropped(sourceSize: currentSourceSize), nextWindowSize)
        }

        switch currentState {
        case .uncropped:
            if let cropRect {
                let size = windowSize ?? currentSourceSize
                return (
                    .cropped(sourceSize: cropRect.size, uncroppedWindowSize: pixelSize, croppedWindowSize: size),
                    nil
                )
            }
            return (.uncropped(sourceSize: currentSourceSize), nil)
        case .cropped(_, let uncropped, let cropped):
            guard cropRect != nil else { return (.uncropped(sourceSize: currentSourceSize), nil) }
            return (
                .cropped(sourceSize: currentSourceSize, uncroppedWindowSize: uncropped, croppedWindowSize: cropped),
                nil
            )
        }
    }

    static func contentsRect(sourceRect: CGRect, pixelSize: CGSize) -> CGRect? {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        return CGRect(
            x: sourceRect.minX / pixelSize.width,
            y: (pixelSize.height - sourceRect.maxY) / pixelSize.height,
            width: sourceRect.width / pixelSize.width,
            height: sourceRect.height / pixelSize.height
        )
    }
}
