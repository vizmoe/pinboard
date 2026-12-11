import AppKit

/// Image pin: displays the original bitmap and hosts the annotation canvas.
///
/// Editing is non-destructive — the window scales the presentation layer while
/// annotations live in `AnnotationStore`, and `ImageCompositor` flattens
/// pixels only when copying, saving, or generating previews.
final class ImagePinView: NSView, PinContentDisplaying {
    typealias CropGeometryState = CropWindowGeometry.State

    weak var pinController: PinWindowController?

    private(set) var baseImage: NSImage
    private var baseCGImage: CGImage?
    var detectionCGImage: CGImage? { baseCGImage }
    let annotationStore = AnnotationStore()
    private let effects: ImageEffects?
    private let canvas: AnnotationCanvasView
    private(set) var annotationToolbar: AnnotationToolbar?
    private(set) var isAnnotating = false
    private(set) var cropGeometryState: CropGeometryState
    private var preCropFrame: NSRect?
    private weak var observedWindow: NSWindow?

    var minimumPinSize: CGSize { CGSize(width: 60, height: 40) }
    var supportsZoom: Bool { true }
    var hasOpaqueIntrinsicContent: Bool { true }
    var contentAspectRatio: CGSize? { sourceRect.size }
    var pinUndoManager: UndoManager? { isAnnotating ? annotationStore.undoManager : nil }

    private var pixelSize: CGSize { baseImage.pixelSize }
    private var sourceRect: CGRect { annotationStore.cropRect ?? CGRect(origin: .zero, size: pixelSize) }

    var previewTitle: String {
        "\(annotationStore.isEmpty ? "Image" : "Annotated Image") · \(Int(sourceRect.width)) × \(Int(sourceRect.height))"
    }

    init(image: NSImage, annotations: AnnotationStore.Payload? = nil) {
        baseImage = image
        cropGeometryState = CropWindowGeometry.initialState(pixelSize: image.pixelSize, cropRect: annotations?.cropRect)
        baseCGImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        effects = baseCGImage.map(ImageEffects.init(base:))
        canvas = AnnotationCanvasView(store: annotationStore, imageSize: image.pixelSize, effects: effects)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.masksToBounds = true
        layer?.contents = baseCGImage
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .trilinear
        layer?.minificationFilter = .trilinear

        canvas.imagePin = self
        canvas.translatesAutoresizingMaskIntoConstraints = false
        addSubview(canvas)
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: trailingAnchor),
            canvas.topAnchor.constraint(equalTo: topAnchor),
            canvas.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        annotationStore.onChange = { [weak self] in
            self?.refreshAfterStoreChange()
            self?.pinController?.contentDidChange()
        }
        if let annotations { annotationStore.restore(annotations) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layer?.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let observedWindow {
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.didResizeNotification, object: observedWindow
            )
            self.observedWindow = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        observedWindow = window
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowGeometryChanged),
            name: NSWindow.didResizeNotification, object: window
        )
    }

    @objc private func windowGeometryChanged() {
        annotationToolbar?.reposition()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            pinController?.copyAndClose()
            return
        }
        WindowInteraction.move(window: window, dragCursor: .closedHand, endCursor: .openHand)
        preCropFrame = nil
        pinController?.noteFrameMoved()
    }

    override func magnify(with event: NSEvent) {
        guard let pinController else { return }
        pinController.manager?.handleResponderMagnify(event, for: pinController)
    }

    // MARK: - Annotation mode

    func beginAnnotating() {
        guard !isAnnotating else { return }
        isAnnotating = true
        pinController?.rootView.isEditingContent = true
        canvas.isActive = true
        canvas.style = .current()
        if annotationToolbar == nil {
            annotationToolbar = AnnotationToolbar(canvas: canvas, pin: self)
        }
        pinController?.requestKeyboardFocus()
        if let window {
            annotationToolbar?.show(attachedTo: window)
            window.makeFirstResponder(canvas)
        }
        pinController?.refreshChrome()
    }

    func beginAutoRedacting() {
        if !isAnnotating { beginAnnotating() }
        if !canvas.tool.isRedaction {
            canvas.tool = .mosaic
        }
        annotationToolbar?.syncSelection()
        annotationToolbar?.openAutoRedact()
    }

    func endEditing() {
        guard isAnnotating else { return }
        canvas.commitTextEditor()
        isAnnotating = false
        pinController?.rootView.isEditingContent = false
        canvas.isActive = false
        annotationToolbar?.hide()
        pinController?.refreshChrome()
    }

    func handleResignKey() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isAnnotating else { return }
            guard NSApp.isActive else { return self.endEditing() }
            if let key = NSApp.keyWindow, key is PinPanel, key !== self.window { self.endEditing() }
        }
    }

    func refreshAfterStoreChange() {
        canvas.reconcileSelection()
        updateContentsRect()
        let previousState = cropGeometryState
        let currentWindowFrame = window?.frame
        let transition = CropWindowGeometry.reconcile(
            currentState: cropGeometryState,
            cropRect: annotationStore.cropRect,
            pixelSize: pixelSize,
            windowSize: currentWindowFrame?.size,
            minimumPinSize: minimumPinSize,
            maximumPinSize: window.map { PinGeometry.maxPinSize(on: $0.screen) }
        )
        cropGeometryState = transition.nextState
        if case .uncropped = previousState, case .cropped = transition.nextState {
            preCropFrame = currentWindowFrame
        }
        if let targetSize = transition.targetWindowSize {
            if annotationStore.cropRect == nil,
               case .cropped(_, _, let cropped) = previousState,
               currentWindowFrame?.size == cropped,
               let savedFrame = preCropFrame {
                preCropFrame = nil
                applyFrame(savedFrame)
            } else {
                if annotationStore.cropRect == nil { preCropFrame = nil }
                resize(to: targetSize)
            }
        }
        canvas.needsDisplay = true
        annotationToolbar?.syncSelection()
    }

    func restoreOriginalImage() {
        let wasEmpty = annotationStore.isEmpty
        canvas.commitTextEditor()
        canvas.cancelCrop()
        annotationStore.reset()
        if wasEmpty { refreshAfterStoreChange() }
    }

    func restoreAnnotations(_ data: Data) throws {
        annotationStore.restore(try AnnotationStore.decode(data))
    }

    private func updateContentsRect() {
        guard let layer, let rect = CropWindowGeometry.contentsRect(sourceRect: sourceRect, pixelSize: pixelSize) else {
            return
        }
        layer.contentsRect = rect
    }

    // MARK: - PinContentDisplaying

    func menuPreview(fitting maxSize: CGSize) -> NSImage? {
        try? ImageCompositor.renderPreview(
            baseCGImage: baseCGImage,
            pixelSize: pixelSize,
            annotations: canvas.previewAnnotations,
            cropRect: annotationStore.cropRect,
            effects: effects,
            fitting: maxSize
        )
    }

    func idealSize(fitting maxSize: CGSize) -> CGSize {
        CropWindowGeometry.croppedWindowSize(
            for: naturalPointSize,
            displayScale: (x: 1, y: 1),
            minimumPinSize: minimumPinSize,
            maximumPinSize: maxSize
        )
    }

    var naturalPointSize: CGSize {
        let pixels = sourceRect.size
        let declared = baseImage.size
        if annotationStore.cropRect == nil, declared.width > 1, abs(declared.width - pixels.width) > 1 { return declared }
        let scale = (window?.screen ?? NSScreen.underMouse)?.backingScaleFactor ?? 2
        return CGSize(width: pixels.width / scale, height: pixels.height / scale)
    }

    func currentContent() -> PinContent {
        if let rendered = try? renderedImage() { return .image(rendered) }
        return annotationStore.isEmpty ? .image(baseImage) : .image(NSImage(size: .zero))
    }

    func captureState() -> PinContentState {
        PinContentState(
            content: .image(baseImage),
            annotationData: annotationStore.isEmpty ? nil : annotationStore.encoded()
        )
    }

    func cursor(at point: NSPoint) -> NSCursor {
        isAnnotating ? canvas.cursor(at: convert(point, from: superview)) : .openHand
    }

    @discardableResult
    func copy(to pasteboard: NSPasteboard) -> Bool {
        guard let image = try? renderedImage() else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([image])
    }

    func editChromeItem() -> ChromeItem? {
        ChromeItem(
            symbol: isAnnotating ? "checkmark" : "pencil",
            tooltip: isAnnotating ? "Done Editing" : "Annotate Image",
            action: { [weak self] in
                guard let self else { return }
                self.isAnnotating ? self.endEditing() : self.beginAnnotating()
            },
            isToggled: isAnnotating
        )
    }

    func saveChromeItem() -> ChromeItem? {
        ChromeItem(symbol: "square.and.arrow.down", tooltip: "Save as PNG") { [weak self] in
            self?.saveToFile()
        }
    }

    func chromeItems() -> [ChromeItem] { [] }

    func contextMenuItems() -> [NSMenuItem] {
        let canRestore = !annotationStore.isEmpty || canvas.hasUncommittedDraft
        return [
            .pinAction(
                isAnnotating ? "Done Editing" : "Annotate Image",
                symbol: isAnnotating ? "checkmark.circle" : "pencil"
            ) { [weak self] in
                guard let self else { return }
                self.isAnnotating ? self.endEditing() : self.beginAnnotating()
            },
            .pinAction("Auto Redact…", symbol: "sparkles") { [weak self] in
                self?.beginAutoRedacting()
            },
            .pinAction(
                "Restore Original Image",
                symbol: "arrow.counterclockwise",
                isEnabled: canRestore
            ) { [weak self] in
                self?.restoreOriginalImage()
            }
        ]
    }

    func saveContextMenuItem() -> NSMenuItem? {
        .pinAction("Save as PNG…", symbol: "square.and.arrow.down") { [weak self] in
            self?.saveToFile()
        }
    }

    func viewContextMenuItems() -> [NSMenuItem] {
        [
            .pinAction("Default Size", symbol: "1.magnifyingglass") { [weak self] in
                self?.resize(to: self?.naturalPointSize)
            },
            .pinAction("Actual Pixel Size", symbol: "arrow.up.left.and.down.right.magnifyingglass") { [weak self] in
                self?.resize(to: self?.sourceRect.size)
            }
        ]
    }

    private func resize(to size: CGSize?) {
        guard let size, let window else { return }
        var frame = window.frame
        frame.origin.y += frame.height - size.height
        frame.size = size
        let visible = PinGeometry.visibleFrame(for: window.screen)
        frame = ScreenGeometry.clampedFrame(frame, in: visible, margin: 0)
        applyFrame(frame)
    }

    private func applyFrame(_ frame: NSRect) {
        guard let window else { return }
        window.setFrame(frame, display: true)
        window.invalidateShadow()
        pinController?.syncBaseSizeToCurrentFrame()
    }

    // MARK: - Export

    enum ExportError: LocalizedError {
        case pngEncodingFailed

        var errorDescription: String? {
            switch self {
            case .pngEncodingFailed: return "PNG encoding failed."
            }
        }
    }

    func renderedImage() throws -> NSImage {
        canvas.commitTextEditor()
        return try ImageCompositor.renderFullImage(
            baseImage: baseImage,
            baseCGImage: baseCGImage,
            annotations: annotationStore.annotations,
            cropRect: annotationStore.cropRect,
            effects: effects
        )
    }

    func exportPNGData() throws -> Data {
        let image = try renderedImage()
        guard let data = image.pngData() else { throw ExportError.pngEncodingFailed }
        return data
    }

    func saveToFile() {
        let data: Data
        do {
            data = try exportPNGData()
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Could Not Save Image"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }
        PinFileExporter.save(
            data: data,
            fileExtension: "png",
            allowedContentTypes: [.png],
            failureTitle: "Could Not Save Image"
        )
    }
}
