import AppKit

/// Pure TextKit 1 measurement, attachment sizing, and offscreen menu preview
/// rendering for text pins.
enum TextLayoutMetrics {
    static func measure(_ text: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        guard text.length > 0 else { return CGSize(width: 160, height: 24) }
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        return CGSize(width: min(ceil(used.width), maxWidth), height: ceil(used.height))
    }

    /// Computes a wrap width tailored to text volume so short snippets open as
    /// compact cards while multi-paragraph notes scale smoothly.
    static func idealWrapWidth(for text: NSAttributedString, maxSize: CGSize, padding: CGFloat) -> CGFloat {
        let maxAllowed = max(120, min(maxSize.width, 680) - padding * 2)
        guard text.length > 0 else { return min(160, maxAllowed) }

        var hasAttachment = text.containsAttachments
        if !hasAttachment {
            let fullRange = NSRange(location: 0, length: text.length)
            text.enumerateAttribute(DeferredImages.sourceAttribute, in: fullRange, options: []) { value, _, stop in
                if value != nil {
                    hasAttachment = true
                    stop.pointee = true
                }
            }
        }

        let minMultiLineWidth = min(240, maxAllowed)
        let unwrapped = measure(text, maxWidth: 10_000)
        if !hasAttachment {
            if unwrapped.width <= minMultiLineWidth {
                return max(120, unwrapped.width)
            }
            if !text.string.contains("\n"), unwrapped.width <= min(maxAllowed, 360) {
                return unwrapped.width
            }
        }

        let referenceWidth = min(460, maxAllowed)
        let ref = measure(text, maxWidth: referenceWidth)
        let area = max(ref.width, minMultiLineWidth) * max(ref.height, 24)
        var target = ceil(sqrt(1.8 * area))
        if hasAttachment {
            target = max(target, min(maxAllowed, 520 - padding * 2))
        }
        return min(max(target, minMultiLineWidth), maxAllowed)
    }

    /// Scales an image attachment to the current wrap width without upscaling.
    static func imageBounds(for image: NSImage, fitting width: CGFloat) -> NSRect {
        let size = image.size
        guard size.width > 1, size.height > 1 else { return .zero }
        let scale = width > 1 ? min(1, width / size.width) : 1
        return NSRect(
            x: 0,
            y: 0,
            width: (size.width * scale).rounded(.down),
            height: (size.height * scale).rounded(.down)
        )
    }

    static func fitAttachmentBounds(
        in storage: NSTextStorage,
        layoutManager: NSLayoutManager?,
        wrapWidth: CGFloat
    ) {
        guard wrapWidth > 1, storage.length > 0 else { return }
        storage.enumerateAttribute(.attachment, in: storage.fullRange, options: []) { value, range, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            if attachment.image == nil,
               storage.attribute(DeferredImages.sourceAttribute, at: range.location, effectiveRange: nil) == nil,
               let data = attachment.fileWrapper?.regularFileContents,
               let image = NSImage(data: data), image.isValid {
                attachment.image = image
            }
            guard let image = attachment.image else { return }
            let fitted = imageBounds(for: image, fitting: wrapWidth)
            if attachment.bounds != fitted {
                attachment.bounds = fitted
                layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            }
        }
    }

    static func menuSummary(of text: String, attachmentText: String) -> String? {
        let prefix = text.prefix(240)
        let summary = prefix.replacingOccurrences(of: "\u{FFFC}", with: attachmentText)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !summary.isEmpty else { return nil }
        let truncated = summary.count > 60 || prefix.endIndex != text.endIndex
        return String(summary.prefix(60)) + (truncated ? "…" : "")
    }

    /// Renders a live text snapshot in an independent TextKit 1 stack so menu
    /// previews never disturb the user's active layout.
    static func menuPreview(
        from live: NSTextStorage,
        paper: NSColor?,
        fitting maxSize: CGSize
    ) -> NSImage? {
        guard maxSize.width > 24, maxSize.height > 24 else { return nil }
        let length = min(live.length, 4096)
        let range = (live.string as NSString).rangeOfComposedCharacterSequences(
            for: NSRange(location: 0, length: length)
        )
        let storage = NSTextStorage(attributedString: live.attributedSubstring(from: range))
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: maxSize.width - 24, height: maxSize.height - 24))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byTruncatingTail
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(for: container)
        return PinMenuPreview.image(size: maxSize) { graphics, rect in
            (paper ?? NSColor.textBackgroundColor).setFill()
            rect.fill()
            let context = graphics.cgContext
            context.translateBy(x: 12, y: rect.height - 12)
            context.scaleBy(x: 1, y: -1)
            context.clip(to: CGRect(origin: .zero, size: container.size))
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            layout.drawBackground(forGlyphRange: glyphs, at: .zero)
            layout.drawGlyphs(forGlyphRange: glyphs, at: .zero)
        }
    }
}
