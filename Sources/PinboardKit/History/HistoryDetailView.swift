import AppKit

/// Detail preview card inside the History panel: hosts either a scrollable
/// TextKit 1 preview (rich/plain/Markdown), an ambient-backed image preview,
/// or an unreadable-record fallback glyph.
final class HistoryDetailView: NSView {
    let scrollView = NSScrollView()
    let textView: NSTextView = {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 280, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        return NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 40), textContainer: container)
    }()
    let imageView = NSImageView()

    private let ambientWell = AmbientImageWellView()
    private let imageContainer = FlippedView()
    private let errorIcon = NSImageView()
    private(set) var preferredHeight: CGFloat = 40

    var isReadable: Bool { errorIcon.isHidden }
    var cardHeight: CGFloat { errorIcon.isHidden ? preferredHeight : 44 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 10, height: 8)
        textView.textContainer?.widthTracksTextView = true

        ambientWell.cornerRadius = 10.5
        ambientWell.isHidden = true

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 6.5
        imageView.layer?.cornerCurve = .continuous
        imageView.layer?.masksToBounds = true
        imageView.setAccessibilityLabel("Saved image preview")
        imageContainer.addSubview(imageView)

        errorIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        errorIcon.contentTintColor = .secondaryLabelColor
        errorIcon.toolTip = "Preview unavailable: this record's content could not be read."
        errorIcon.setAccessibilityLabel(errorIcon.toolTip)
        errorIcon.isHidden = true

        addSubview(ambientWell)
        addSubview(scrollView)
        addSubview(errorIcon)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let dark = isDarkAppearance
        layer?.backgroundColor = PanelRowStyle.tileFill(dark: dark).cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = PanelRowStyle.hairline(dark: dark).cgColor
    }

    func prepareForReload(visible: Bool) {
        isHidden = !visible
        scrollView.isHidden = !visible
        ambientWell.isHidden = true
        errorIcon.isHidden = true
    }

    @discardableResult
    func display(state: PinContentState?, model: HistoryViewModel?, cardWidth: CGFloat) -> Bool {
        guard let state else {
            showUnreadable()
            return false
        }
        switch state.content {
        case .text(let text):
            let display: NSAttributedString
            switch state.textMode {
            case .markdown:
                display = MarkdownRenderer.render(text.string)
            case .plainText:
                display = NSAttributedString(string: text.string, attributes: TextDefaults.attributes)
            case .richText:
                display = text
            }
            ambientWell.isHidden = true
            textView.textStorage?.setAttributedString(display)
            textView.setAccessibilityLabel("Saved text preview")
            scrollView.documentView = textView
            if let container = textView.textContainer, let layout = textView.layoutManager {
                let wrapWidth = max(1, cardWidth - textView.textContainerInset.width * 2)
                container.containerSize = NSSize(width: wrapWidth, height: .greatestFiniteMagnitude)
                layout.ensureLayout(for: container)
                preferredHeight = min(224, max(40, ceil(layout.usedRect(for: container).height) + 16))
            }
            return true
        case .image:
            let image: NSImage?
            do {
                image = try model?.renderedImage(from: state, fitting: NSSize(width: 800, height: 600))
            } catch {
                showUnreadable()
                return false
            }
            guard let image, image.size.width > 0 else {
                showUnreadable()
                return false
            }
            ambientWell.setAmbientSource(image)
            ambientWell.isHidden = false
            imageView.image = image
            scrollView.documentView = imageContainer
            preferredHeight = min(224, max(56, ceil((cardWidth - 12) * image.size.height / image.size.width) + 12))
            return true
        }
    }

    func showUnreadable() {
        ambientWell.isHidden = true
        imageView.image = nil
        scrollView.isHidden = true
        errorIcon.isHidden = false
    }

    func layoutContent() {
        ambientWell.frame = bounds
        scrollView.frame = bounds
        errorIcon.frame = NSRect(
            x: ((bounds.width - 20) / 2).rounded(),
            y: ((bounds.height - 20) / 2).rounded(),
            width: 20,
            height: 20
        )
        if scrollView.documentView === textView, let container = textView.textContainer {
            let contentSize = scrollView.contentSize
            let wrapWidth = max(contentSize.width - textView.textContainerInset.width * 2, 1)
            container.containerSize = NSSize(width: wrapWidth, height: .greatestFiniteMagnitude)
            textView.minSize = NSSize(width: 0, height: contentSize.height)
            textView.setFrameSize(NSSize(width: contentSize.width, height: textView.frame.height))
            textView.layoutManager?.ensureLayout(for: container)
            textView.sizeToFit()
        }
        imageContainer.frame = scrollView.bounds
        imageView.frame = imageContainer.bounds.insetBy(dx: 6, dy: 6)
    }
}
