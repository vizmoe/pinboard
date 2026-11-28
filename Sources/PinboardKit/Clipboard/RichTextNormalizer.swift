import AppKit

/// Normalizes imported RTF and HTML rich text so web container artifacts drop out
/// while semantic formatting (emphasis, links, highlights, intentional colours) survives.
enum RichTextNormalizer {
    private enum Threshold {
        static let webStrokeWidthEpsilon: Double = 0.01
        static let lowSatBackgroundAlpha: CGFloat = 0.05
        static let lowSatBackgroundMaxSaturation: CGFloat = 0.22
        static let containerBackgroundCoverage: Double = 0.5
        static let webBodyMinSize: CGFloat = 15.5
        static let webBodyMaxSize: CGFloat = 22
        static let minFontScale: CGFloat = 0.72
        static let scaledFontFloor: CGFloat = 11
        static let neutralForegroundMaxSaturation: CGFloat = 0.15
        static let nearWhiteBrightness: CGFloat = 0.82
        static let nearBlackBrightness: CGFloat = 0.22
    }

    static func normalize(_ attributed: NSAttributedString, isFromHTML: Bool) -> NSAttributedString {
        let normalizedFonts = TextDefaults.normalizingSystemFonts(in: attributed)
        guard normalizedFonts.length > 0 else { return normalizedFonts }
        let mutable = NSMutableAttributedString(attributedString: normalizedFonts)
        let fullRange = NSRange(location: 0, length: mutable.length)

        var hasWebStroke = false
        var nonWhitespaceCount = 0
        var lowSatBackgroundCount = 0
        var fontSizeCounts: [CGFloat: Int] = [:]
        let nsString = mutable.string as NSString

        mutable.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
            let sub = nsString.substring(with: range)
            let charCount = sub.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
            nonWhitespaceCount += charCount

            if attrs[.strokeColor] != nil {
                let width = (attrs[.strokeWidth] as? NSNumber)?.doubleValue ?? 0
                if abs(width) < Threshold.webStrokeWidthEpsilon {
                    hasWebStroke = true
                }
            }
            if let bg = (attrs[.backgroundColor] as? NSColor)?.usingColorSpace(.sRGB),
               bg.alphaComponent > Threshold.lowSatBackgroundAlpha,
               bg.saturationComponent < Threshold.lowSatBackgroundMaxSaturation {
                lowSatBackgroundCount += charCount
            }
            if charCount > 0, let font = attrs[.font] as? NSFont {
                let rounded = (font.pointSize * 2).rounded() / 2
                fontSizeCounts[rounded, default: 0] += charCount
            }
        }

        let isWebContent = isFromHTML || hasWebStroke
        let stripContainerBackground = isWebContent && nonWhitespaceCount > 0
            && Double(lowSatBackgroundCount) / Double(nonWhitespaceCount) >= Threshold.containerBackgroundCoverage

        var fontScale: CGFloat = 1.0
        if isWebContent,
           let dominantSize = fontSizeCounts.max(by: { $0.value < $1.value })?.key,
           dominantSize > Threshold.webBodyMinSize, dominantSize <= Threshold.webBodyMaxSize {
            fontScale = max(Threshold.minFontScale, TextDefaults.fontSize / dominantSize)
        }

        mutable.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
            if attrs[.strokeColor] != nil {
                let width = (attrs[.strokeWidth] as? NSNumber)?.doubleValue ?? 0
                if abs(width) < Threshold.webStrokeWidthEpsilon {
                    mutable.removeAttribute(.strokeColor, range: range)
                    mutable.removeAttribute(.strokeWidth, range: range)
                }
            }

            if stripContainerBackground,
               let bg = (attrs[.backgroundColor] as? NSColor)?.usingColorSpace(.sRGB),
               bg.saturationComponent < Threshold.lowSatBackgroundMaxSaturation {
                mutable.removeAttribute(.backgroundColor, range: range)
            }

            if isWebContent,
               let fg = (attrs[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB),
               fg.saturationComponent < Threshold.neutralForegroundMaxSaturation {
                if stripContainerBackground
                    || fg.brightnessComponent > Threshold.nearWhiteBrightness
                    || fg.brightnessComponent < Threshold.nearBlackBrightness {
                    mutable.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
                }
            }

            if fontScale < 0.99, let font = attrs[.font] as? NSFont {
                let newSize = max(Threshold.scaledFontFloor, (font.pointSize * fontScale * 2).rounded() / 2)
                if let scaled = NSFont(descriptor: font.fontDescriptor, size: newSize) {
                    mutable.addAttribute(.font, value: scaled, range: range)
                }
            }

            if let paragraph = attrs[.paragraphStyle] as? NSParagraphStyle {
                mutable.addAttribute(.paragraphStyle, value: cleanParagraphStyle(paragraph, isWebContent: isWebContent), range: range)
            }
        }

        return mutable
    }

    private static func cleanParagraphStyle(_ style: NSParagraphStyle, isWebContent: Bool) -> NSParagraphStyle {
        let mutable = (style.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        if mutable.tailIndent > 0 || (isWebContent && mutable.tailIndent != 0) {
            mutable.tailIndent = 0
        }
        if isWebContent, mutable.textLists.isEmpty {
            if mutable.firstLineHeadIndent == 0, mutable.headIndent > 0 {
                mutable.headIndent = 0
            } else if mutable.headIndent > 36 {
                mutable.headIndent = 0
                mutable.firstLineHeadIndent = 0
            }
        }
        if isWebContent {
            mutable.lineSpacing = max(mutable.lineSpacing, 2)
            if !mutable.textLists.isEmpty {
                if mutable.paragraphSpacing > 4 { mutable.paragraphSpacing = 4 }
            } else if mutable.paragraphSpacing > 10 {
                mutable.paragraphSpacing = 8
            }
            if mutable.paragraphSpacingBefore > 8 {
                mutable.paragraphSpacingBefore = 4
            }
        }
        return mutable
    }
}
