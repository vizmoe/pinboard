import Foundation

/// Converts rich `NSAttributedString` content into Markdown source text,
/// preserving `.link` runs as `[label](url)` syntax while keeping plain text
/// runs and surrounding whitespace clean.
enum MarkdownLinkSerializer {
    static func markdownSource(from attributed: NSAttributedString) -> String {
        guard attributed.length > 0 else { return "" }
        let fullRange = NSRange(location: 0, length: attributed.length)
        var hasLinks = false
        attributed.enumerateAttribute(.link, in: fullRange, options: []) { value, _, stop in
            if linkDestination(from: value) != nil {
                hasLinks = true
                stop.pointee = true
            }
        }
        guard hasLinks else { return attributed.string }

        let nsString = attributed.string as NSString
        var output = ""
        attributed.enumerateAttribute(.link, in: fullRange, options: []) { value, range, _ in
            let segment = nsString.substring(with: range)
            guard let destination = linkDestination(from: value) else {
                output.append(segment)
                return
            }
            let trimmed = splitSurroundingWhitespace(segment)
            let core = trimmed.core
            guard !core.isEmpty, core != "\u{FFFC}" else {
                output.append(segment)
                return
            }
            if core == destination || destination == "mailto:\(core)" {
                output.append(segment)
                return
            }
            let formattedDestination = formatMarkdownDestination(destination)
            output.append("\(trimmed.leading)[\(core)](\(formattedDestination))\(trimmed.trailing)")
        }
        return output
    }

    private static func linkDestination(from value: Any?) -> String? {
        if let url = value as? URL, !url.absoluteString.isEmpty {
            return url.absoluteString
        }
        if let str = value as? String, !str.isEmpty {
            return str
        }
        return nil
    }

    private static func splitSurroundingWhitespace(
        _ text: String
    ) -> (leading: String, core: String, trailing: String) {
        let scalars = text.unicodeScalars
        let ws = CharacterSet.whitespacesAndNewlines
        var start = scalars.startIndex
        while start < scalars.endIndex, ws.contains(scalars[start]) {
            start = scalars.index(after: start)
        }
        var end = scalars.endIndex
        while end > start {
            let prev = scalars.index(before: end)
            if ws.contains(scalars[prev]) {
                end = prev
            } else {
                break
            }
        }
        return (
            leading: String(scalars[scalars.startIndex..<start]),
            core: String(scalars[start..<end]),
            trailing: String(scalars[end..<scalars.endIndex])
        )
    }

    private static func formatMarkdownDestination(_ urlString: String) -> String {
        let hasWhitespace = urlString.unicodeScalars.contains {
            CharacterSet.whitespacesAndNewlines.contains($0)
        }
        var depth = 0
        var balancedParens = true
        for ch in urlString {
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                depth -= 1
                if depth < 0 {
                    balancedParens = false
                    break
                }
            }
        }
        if depth != 0 { balancedParens = false }
        return (hasWhitespace || !balancedParens) ? "<\(urlString)>" : urlString
    }
}
