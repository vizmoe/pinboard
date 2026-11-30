import AppKit

/// Pure projection describing visibility, selected segments, slider tooltip,
/// and enabled states for `AnnotationToolbar`.
struct AnnotationToolbarState: Equatable {
    let effectiveTool: AnnotationTool
    let effectiveStyle: AnnotationStyle
    let isPropertiesHidden: Bool
    let redactionStyle: AnnotationRedactionStyle
    let isRedactionControlHidden: Bool
    let redactionSegment: Int
    let redactionShape: AnnotationRedactionShape
    let isRedactionShapeControlHidden: Bool
    let redactionShapeSegment: Int
    let isAutoRedactButtonHidden: Bool
    let isSpotlightControlHidden: Bool
    let spotlightSegment: Int
    let isHighlightControlHidden: Bool
    let highlightSegment: Int
    let isTextStyleControlHidden: Bool
    let textStyleSegment: Int
    let isColorSwatchHidden: Bool
    let isFontControlsHidden: Bool
    let isFontFamilyHidden: Bool
    let isWidthSliderHidden: Bool
    let widthSliderToolTip: String
    let canUndo: Bool
    let canRedo: Bool
    let canDelete: Bool

    static func compute(
        tool: AnnotationTool,
        activeAnnotation: Annotation?,
        defaultStyle: AnnotationStyle,
        canUndo: Bool,
        canRedo: Bool,
        hasSelection: Bool
    ) -> AnnotationToolbarState {
        let selectedText = activeAnnotation?.tool == .text ? activeAnnotation : nil
        let effectiveStyle = activeAnnotation?.style ?? defaultStyle
        let effectiveTool = activeAnnotation?.tool ?? tool
        let isPropertiesHidden = effectiveTool == .select || effectiveTool == .crop

        let redactionStyle: AnnotationRedactionStyle = {
            if let activeAnnotation, activeAnnotation.tool.isRedaction {
                return activeAnnotation.effectiveRedactionStyle
            }
            if let explicit = defaultStyle.redactionStyle {
                return explicit
            }
            return effectiveTool == .blur ? .solid : .mosaic
        }()
        let redactionSegment: Int = {
            switch redactionStyle {
            case .mosaic: return 0
            case .blur: return 1
            case .solid: return 2
            }
        }()
        let redactionShape: AnnotationRedactionShape = {
            if let activeAnnotation, activeAnnotation.tool.isRedaction {
                return activeAnnotation.effectiveRedactionShape
            }
            return defaultStyle.redactionShape ?? .rectangle
        }()
        let redactionShapeSegment = redactionShape == .freehand ? 1 : 0

        let spotlightShape = activeAnnotation?.effectiveSpotlightShape ?? defaultStyle.spotlightShape ?? .rectangle
        let highlightMode = activeAnnotation?.effectiveHighlightMode ?? defaultStyle.highlightMode ?? .rectangle
        let isText = effectiveTool == .text || selectedText != nil
        let textStyle = activeAnnotation?.effectiveTextStyle ?? defaultStyle.textStyle ?? .standard
        let textStyleSegment: Int = {
            switch textStyle {
            case .standard: return 0
            case .box: return 1
            case .outline: return 2
            }
        }()

        let isColorSwatchHidden = effectiveTool == .spotlight
            || (effectiveTool.isRedaction && redactionStyle != .solid)
        let isWidthSliderHidden = effectiveTool == .text
            || effectiveTool == .counter
            || (effectiveTool.isRedaction && redactionStyle == .solid && redactionShape == .rectangle)
            || (effectiveTool == .highlight && highlightMode == .rectangle)

        let widthSliderToolTip: String
        if effectiveTool.isRedaction {
            if redactionShape == .freehand {
                widthSliderToolTip = "Brush Size"
            } else {
                widthSliderToolTip = redactionStyle == .blur ? "Blur Intensity" : "Mosaic Size"
            }
        } else if effectiveTool == .spotlight {
            widthSliderToolTip = "Spotlight Dimming"
        } else {
            widthSliderToolTip = "Line Width"
        }

        return AnnotationToolbarState(
            effectiveTool: effectiveTool,
            effectiveStyle: effectiveStyle,
            isPropertiesHidden: isPropertiesHidden,
            redactionStyle: redactionStyle,
            isRedactionControlHidden: !effectiveTool.isRedaction,
            redactionSegment: redactionSegment,
            redactionShape: redactionShape,
            isRedactionShapeControlHidden: !effectiveTool.isRedaction,
            redactionShapeSegment: redactionShapeSegment,
            isAutoRedactButtonHidden: !effectiveTool.isRedaction,
            isSpotlightControlHidden: effectiveTool != .spotlight,
            spotlightSegment: spotlightShape == .ellipse ? 1 : 0,
            isHighlightControlHidden: effectiveTool != .highlight,
            highlightSegment: highlightMode == .freehand ? 1 : 0,
            isTextStyleControlHidden: !isText,
            textStyleSegment: textStyleSegment,
            isColorSwatchHidden: isColorSwatchHidden,
            isFontControlsHidden: !isText && effectiveTool != .counter,
            isFontFamilyHidden: effectiveTool == .counter,
            isWidthSliderHidden: isWidthSliderHidden,
            widthSliderToolTip: widthSliderToolTip,
            canUndo: canUndo,
            canRedo: canRedo,
            canDelete: hasSelection
        )
    }
}
