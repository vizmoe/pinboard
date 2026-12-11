import AppKit

/// Owns the `AutoRedactPopoverView` popover lifecycle, background Vision scan
/// cancellation/caching, live canvas preview rects, and batch apply wiring.
final class AutoRedactPopoverController: NSObject, NSPopoverDelegate {
    typealias ScanStarter = (
        CGImage,
        CGSize?,
        CGRect?,
        @escaping (Result<SmartRedactionScanResult, Error>) -> Void
    ) -> SmartRedactionScanHandle

    private weak var canvas: AnnotationCanvasView?
    private weak var pin: ImagePinView?
    private weak var toolbar: AnnotationToolbar?

    private var popover: NSPopover?
    private var contentView: AutoRedactPopoverView?
    private var selectedCategories: Set<SmartRedactionCategory> = SmartRedactionCategory.defaultSelected
    private var scanGeneration = 0
    private var activeScanHandle: SmartRedactionScanHandle?
    private var cachedScan: (cropRect: CGRect?, result: SmartRedactionScanResult)?
    var scanStarter: ScanStarter = SmartRedactionDetector.detectAsync

    var isShown: Bool { popover?.isShown ?? false }

    init(canvas: AnnotationCanvasView, pin: ImagePinView, toolbar: AnnotationToolbar) {
        self.canvas = canvas
        self.pin = pin
        self.toolbar = toolbar
        super.init()
    }

    deinit {
        activeScanHandle?.cancel()
    }

    func toggle(relativeTo anchor: NSView) {
        if isShown { dismiss() } else { show(relativeTo: anchor) }
    }

    func show(relativeTo anchor: NSView) {
        guard let canvas, let pin else { return }
        dismiss()

        let view = AutoRedactPopoverView()
        view.onCategoryToggle = { [weak self] category, enabled in
            self?.toggleCategory(category, enabled: enabled)
        }
        view.onStyleChange = { [weak self] style in
            self?.applyStyleChoice(style)
        }
        view.onColorChange = { [weak self] color in
            self?.applyColorChoice(color)
        }
        view.onRescan = { [weak self] in
            self?.cachedScan = nil
            self?.startScan()
        }
        view.onApply = { [weak self] in
            self?.applySelectedBatch()
        }

        let controller = NSViewController()
        controller.view = view

        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self

        self.contentView = view
        self.popover = popover

        let currentStyle = activeRedactionStyle(for: canvas)
        view.syncStyle(currentStyle, color: canvas.style.color)
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)

        if let cached = cachedScan, cached.cropRect == pin.annotationStore.cropRect {
            presentResult(cached.result)
        } else {
            startScan()
        }
    }

    func dismiss() {
        scanGeneration += 1
        activeScanHandle?.cancel()
        activeScanHandle = nil
        popover?.close()
        popover = nil
        contentView = nil
        canvas?.redactionPreviewRects = []
    }

    func popoverDidClose(_ notification: Notification) {
        scanGeneration += 1
        activeScanHandle?.cancel()
        activeScanHandle = nil
        popover = nil
        contentView = nil
        canvas?.redactionPreviewRects = []
    }

    private func startScan() {
        guard let pin, let cgImage = pin.detectionCGImage else {
            contentView?.showFailure("Image data is unavailable for detection.")
            return
        }
        let cropRect = pin.annotationStore.cropRect
        let imageSize = pin.baseImage.pixelSize
        scanGeneration += 1
        activeScanHandle?.cancel()
        activeScanHandle = nil
        let token = scanGeneration
        contentView?.showScanning(selectedCategories: selectedCategories)
        canvas?.redactionPreviewRects = []

        activeScanHandle = scanStarter(cgImage, imageSize, cropRect) { [weak self] outcome in
            guard let self, self.scanGeneration == token, self.isShown else { return }
            self.activeScanHandle = nil
            switch outcome {
            case .success(let result):
                self.cachedScan = (cropRect, result)
                self.presentResult(result)
            case .failure(let error):
                self.contentView?.showFailure("Detection failed: \(error.localizedDescription)")
            }
        }
    }

    private func presentResult(_ result: SmartRedactionScanResult) {
        let rects = result.coalescedRects(for: selectedCategories)
        contentView?.showResult(result, selectedCategories: selectedCategories, coalescedCount: rects.count)
        canvas?.redactionPreviewRects = rects
    }

    private func toggleCategory(_ category: SmartRedactionCategory, enabled: Bool) {
        if enabled { selectedCategories.insert(category) } else { selectedCategories.remove(category) }
        if let cached = cachedScan {
            presentResult(cached.result)
        }
    }

    private func activeRedactionStyle(for canvas: AnnotationCanvasView) -> AnnotationRedactionStyle {
        if let explicit = canvas.style.redactionStyle { return explicit }
        return canvas.tool == .blur ? .solid : .mosaic
    }

    private func applyStyleChoice(_ style: AnnotationRedactionStyle) {
        guard let canvas else { return }
        toolbar?.applyRedactionStyle(style)
        contentView?.syncStyle(style, color: canvas.style.color)
        if let contentView {
            contentView.layoutSubtreeIfNeeded()
            popover?.contentSize = contentView.fittingSize
        }
    }

    private func applyColorChoice(_ color: NSColor) {
        guard let canvas else { return }
        Preferences.shared.annotationColor = color
        canvas.style.colorHex = color.hexString
        if let selected = canvas.selectedAnnotation, selected.tool.isRedaction {
            canvas.updateSelectedStyle { $0.colorHex = color.hexString }
        }
        toolbar?.syncSelection()
        contentView?.syncStyle(activeRedactionStyle(for: canvas), color: color)
    }

    private func applySelectedBatch() {
        guard let canvas, let cached = cachedScan else { return }
        let rects = cached.result.coalescedRects(for: selectedCategories)
        guard !rects.isEmpty else { return }
        let style = activeRedactionStyle(for: canvas)
        canvas.applyBatchRedaction(
            rects: rects,
            redactionStyle: style,
            colorHex: canvas.style.colorHex,
            lineWidth: canvas.style.lineWidth
        )
        dismiss()
        toolbar?.syncSelection()
    }
}
