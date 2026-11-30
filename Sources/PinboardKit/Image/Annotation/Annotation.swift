import AppKit

enum AnnotationTool: String, Codable, CaseIterable {
    case select
    case rectangle
    case ellipse
    case arrow
    case line
    case freehand
    case text
    case counter
    case highlight
    case blur
    case mosaic
    case spotlight
    case crop

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .rectangle: return "rectangle"
        case .ellipse: return "oval"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .freehand: return "scribble.variable"
        case .text: return "textformat"
        case .counter: return "1.circle"
        case .highlight: return "highlighter"
        case .blur: return "rectangle.fill"
        case .mosaic: return "checkerboard.rectangle"
        case .spotlight: return "flashlight.on.fill"
        case .crop: return "crop"
        }
    }

    var localizedName: String {
        switch self {
        case .select: return "Select"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .freehand: return "Pen"
        case .text: return "Text"
        case .counter: return "Counter"
        case .highlight: return "Highlight"
        case .blur: return "Solid Fill"
        case .mosaic: return "Mosaic"
        case .spotlight: return "Spotlight"
        case .crop: return "Crop"
        }
    }

    var shortcut: String {
        switch self {
        case .select: return "v"
        case .rectangle: return "r"
        case .ellipse: return "o"
        case .arrow: return "a"
        case .line: return "l"
        case .freehand: return "p"
        case .text: return "t"
        case .counter: return "n"
        case .highlight: return "h"
        case .blur: return "b"
        case .mosaic: return "m"
        case .spotlight: return "s"
        case .crop: return "c"
        }
    }

    func constrainedEndpoint(from start: CGPoint, to end: CGPoint) -> CGPoint {
        AnnotationGeometry.constrainedEndpoint(for: self, from: start, to: end)
    }

    var isRectangular: Bool {
        switch self {
        case .rectangle, .ellipse, .highlight, .blur, .mosaic, .spotlight, .crop: return true
        default: return false
        }
    }

    var isRedaction: Bool {
        self == .mosaic || self == .blur
    }
}

enum AnnotationRedactionStyle: String, Codable, CaseIterable {
    case mosaic
    case blur
    case solid
}

enum AnnotationRedactionShape: String, Codable, CaseIterable {
    case rectangle
    case freehand
}

enum AnnotationTextStyle: String, Codable, CaseIterable {
    case standard
    case box
    case outline
}

enum AnnotationSpotlightShape: String, Codable, CaseIterable {
    case rectangle
    case ellipse
}

enum AnnotationHighlightMode: String, Codable, CaseIterable {
    case rectangle
    case freehand
}

struct AnnotationStyle: Codable, Equatable {
    var colorHex: String
    var lineWidth: CGFloat
    var fontSize: CGFloat
    /// Optional so payloads written before font support still decode.
    var fontName: String?
    var redactionStyle: AnnotationRedactionStyle?
    var redactionShape: AnnotationRedactionShape?
    var textStyle: AnnotationTextStyle?
    var spotlightShape: AnnotationSpotlightShape?
    var highlightMode: AnnotationHighlightMode?

    var color: NSColor { NSColor(hex: colorHex) ?? .systemRed }

    func font(pointSize: CGFloat) -> NSFont {
        let size = max(pointSize, 1)
        let family = TextDefaults.displayFontFamily(named: fontName)
        if let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) {
            return font
        }
        return TextDefaults.font.withSize(size)
    }

    static func current() -> AnnotationStyle {
        let preferences = Preferences.shared
        return AnnotationStyle(
            colorHex: preferences.annotationColorHex,
            lineWidth: CGFloat(preferences.annotationLineWidth),
            fontSize: CGFloat(preferences.annotationFontSize),
            fontName: nil
        )
    }
}

/// One annotation stored in image pixel coordinates (bottom-left origin).
struct Annotation: Codable, Identifiable, Equatable {
    var id = UUID()
    var tool: AnnotationTool
    var points: [CGPoint]
    var style: AnnotationStyle
    var text: String?

    var effectiveRedactionStyle: AnnotationRedactionStyle {
        if let redactionStyle = style.redactionStyle { return redactionStyle }
        return tool == .blur ? .solid : .mosaic
    }

    var effectiveRedactionShape: AnnotationRedactionShape {
        style.redactionShape ?? (points.count > 2 ? .freehand : .rectangle)
    }

    var effectiveTextStyle: AnnotationTextStyle {
        style.textStyle ?? .standard
    }

    var effectiveSpotlightShape: AnnotationSpotlightShape {
        style.spotlightShape ?? .rectangle
    }

    var effectiveHighlightMode: AnnotationHighlightMode {
        style.highlightMode ?? (points.count > 2 ? .freehand : .rectangle)
    }

    var rect: CGRect {
        AnnotationGeometry.boundingRect(for: self)
    }

    func boundingBox(textSizer: (Annotation) -> CGSize) -> CGRect {
        AnnotationGeometry.boundingBox(for: self, textSizer: textSizer)
    }

    func hitTest(_ point: CGPoint, textSizer: (Annotation) -> CGSize) -> Bool {
        AnnotationGeometry.hitTest(self, point: point, textSizer: textSizer)
    }

    func arrowCurveSamples(steps: Int = 16) -> [CGPoint] {
        AnnotationGeometry.arrowCurveSamples(points: points, steps: steps)
    }

    static func quadraticBezierPoint(start: CGPoint, passThrough mid: CGPoint, end: CGPoint, t: CGFloat) -> CGPoint {
        AnnotationGeometry.quadraticBezierPoint(start: start, passThrough: mid, end: end, t: t)
    }

    mutating func translate(by offset: CGVector) {
        points = points.map { CGPoint(x: $0.x + offset.dx, y: $0.y + offset.dy) }
    }

    static func distance(from point: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        AnnotationGeometry.distance(from: point, toSegment: a, b)
    }
}
