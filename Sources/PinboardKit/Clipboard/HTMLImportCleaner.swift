import AppKit

/// HTML preprocessing and whitespace/block-separator normalization for web clipboard imports.
enum HTMLImportCleaner {
    private static let openingTagPattern = try? NSRegularExpression(pattern: #"<[A-Za-z][^>]*>"#)
    private static let styleAttributePattern = try? NSRegularExpression(
        pattern: #"\bstyle\s*=\s*(?:"[^"]*"|'[^']*')"#, options: [.caseInsensitive]
    )
    private static let cssVariablePattern = try? NSRegularExpression(
        pattern: #"var\(\s*--[^,)]+,\s*([^)]+)\)"#, options: [.caseInsensitive]
    )
    private static let systemSerifPattern = try? NSRegularExpression(
        pattern: #"(?:-apple-system-)?ui-serif"#, options: [.caseInsensitive]
    )
    private static let containerIndentPattern = try? NSRegularExpression(
        pattern: #"(?:margin-(?:left|right|inline(?:-start|-end)?)|text-indent\s*:\s*0(?:px|pt|em|rem|%)?)\s*(?::\s*[^;"']+)?"#,
        options: [.caseInsensitive]
    )
    private static let lineSeparatorPattern = try? NSRegularExpression(
        pattern: #"[\u2028\u2029]+(?=\n|$)|([\u2028\u2029])[\u2028\u2029]+"#
    )

    /// Rewrites inline `style` attribute values before `NSHTMLReader` parses HTML.
    /// Visible text (including pasted CSS snippets) passes through untouched.
    static func preprocessHTML(_ data: Data) -> Data {
        guard let html = String(data: data, encoding: .utf8) else { return data }
        let rewritten = replacingMatches(of: openingTagPattern, in: html) { tag in
            replacingMatches(of: styleAttributePattern, in: tag) { attribute in
                guard let quoteIndex = attribute.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return attribute }
                let prefix = attribute[...quoteIndex]
                let value = attribute[attribute.index(after: quoteIndex)..<attribute.index(before: attribute.endIndex)]
                return String(prefix) + rewriteInlineStyle(String(value)) + String(attribute[quoteIndex])
            }
        }
        return Data(rewritten.utf8)
    }

    /// Rebuilds `rich` using the whitespace runs of `plain`, keeping every
    /// non-whitespace character and its attributes from `rich`. Returns nil
    /// when the two do not describe the same text.
    static func restoreWhitespace(of plain: String, into rich: NSAttributedString) -> NSAttributedString? {
        let richString = rich.string as NSString
        let plainString = plain as NSString
        let richRuns = wordRuns(in: richString)
        let plainRuns = wordRuns(in: plainString)
        guard richRuns.count == plainRuns.count, zip(richRuns, plainRuns).allSatisfy({
            richString.substring(with: $0) == plainString.substring(with: $1)
        }) else { return nil }

        func whitespace(_ string: String, styledLike position: Int, keepLink: Bool) -> NSAttributedString {
            guard !string.isEmpty else { return NSAttributedString() }
            var attributes = rich.length > 0
                ? rich.attributes(at: min(max(position, 0), rich.length - 1), effectiveRange: nil)
                : TextDefaults.attributes
            if !keepLink {
                attributes.removeValue(forKey: .link)
            }
            return NSAttributedString(string: string, attributes: attributes)
        }

        func linksMatch(_ lhs: Any?, _ rhs: Any?) -> Bool {
            guard let lhs, let rhs else { return false }
            if let u1 = lhs as? URL, let u2 = rhs as? URL { return u1 == u2 }
            if let s1 = lhs as? String, let s2 = rhs as? String { return s1 == s2 }
            return String(describing: lhs) == String(describing: rhs)
        }

        let result = NSMutableAttributedString()
        if let first = plainRuns.first {
            result.append(whitespace(plainString.substring(to: first.location), styledLike: 0, keepLink: false))
        }
        for (index, run) in richRuns.enumerated() {
            result.append(rich.attributedSubstring(from: run))
            let nextRich = index + 1 < richRuns.count ? richRuns[index + 1].location : richString.length
            let nextPlain = index + 1 < plainRuns.count ? plainRuns[index + 1].location : plainString.length
            let gap = NSRange(location: NSMaxRange(plainRuns[index]), length: nextPlain - NSMaxRange(plainRuns[index]))
            let keepLink: Bool
            if index + 1 < richRuns.count {
                let leftLink = rich.attribute(.link, at: NSMaxRange(run) - 1, effectiveRange: nil)
                let rightLink = rich.attribute(.link, at: richRuns[index + 1].location, effectiveRange: nil)
                keepLink = linksMatch(leftLink, rightLink)
            } else {
                keepLink = false
            }
            result.append(whitespace(plainString.substring(with: gap), styledLike: nextRich - 1, keepLink: keepLink))
        }
        return result
    }

    /// Cleans redundant line/paragraph separators emitted for nested HTML list blocks
    /// and trims synthetic trailing block newlines when `plain` ends without them.
    static func cleanBlockLineSeparators(
        in rich: NSAttributedString,
        plainCounterpart plain: String?
    ) -> NSAttributedString {
        guard rich.length > 0 else { return rich }
        let mutable = NSMutableAttributedString(attributedString: rich)

        if let regex = lineSeparatorPattern {
            let matches = regex.matches(in: mutable.string, range: NSRange(location: 0, length: mutable.length))
            for match in matches.reversed() {
                if match.range(at: 1).location != NSNotFound {
                    mutable.replaceCharacters(in: match.range, with: "\u{2028}")
                } else {
                    mutable.deleteCharacters(in: match.range)
                }
            }
        }

        if let plain {
            let richNS = mutable.string as NSString
            let plainNS = plain as NSString
            if let lastRich = wordRuns(in: richNS).last,
               let lastPlain = wordRuns(in: plainNS).last,
               richNS.substring(with: lastRich) == plainNS.substring(with: lastPlain) {
                let plainTrailingNewlines = plain.reversed().prefix(while: { $0 == "\n" || $0 == "\r" }).count
                var richTrailingNewlines = 0
                for ch in mutable.string.reversed() {
                    if ch == "\n" || ch == "\r" || ch == "\u{2028}" || ch == "\u{2029}" {
                        richTrailingNewlines += 1
                    } else {
                        break
                    }
                }
                let excess = richTrailingNewlines - plainTrailingNewlines
                if excess > 0, mutable.length >= excess {
                    mutable.deleteCharacters(in: NSRange(location: mutable.length - excess, length: excess))
                }
            }
        }

        return mutable
    }

    private static func rewriteInlineStyle(_ style: String) -> String {
        var css = style
        if let cssVariablePattern {
            for _ in 0..<3 {
                let next = cssVariablePattern.stringByReplacingMatches(
                    in: css, range: NSRange(location: 0, length: (css as NSString).length), withTemplate: "$1")
                if next == css { break }
                css = next
            }
        }
        for (pattern, template) in [(systemSerifPattern, "Georgia"), (containerIndentPattern, "")] {
            guard let pattern else { continue }
            css = pattern.stringByReplacingMatches(
                in: css, range: NSRange(location: 0, length: (css as NSString).length), withTemplate: template)
        }
        return css
    }

    private static func replacingMatches(
        of pattern: NSRegularExpression?,
        in string: String,
        transform: (String) -> String
    ) -> String {
        guard let pattern else { return string }
        let source = string as NSString
        var output = ""
        var cursor = 0
        for match in pattern.matches(in: string, range: NSRange(location: 0, length: source.length)) {
            output += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            output += transform(source.substring(with: match.range))
            cursor = NSMaxRange(match.range)
        }
        output += source.substring(from: cursor)
        return output
    }

    /// Ranges of non-whitespace runs in `string`, in UTF-16 space.
    private static func wordRuns(in string: NSString) -> [NSRange] {
        let whitespace = CharacterSet.whitespacesAndNewlines
        var runs: [NSRange] = []
        var offset = 0
        var start: Int?
        for scalar in (string as String).unicodeScalars {
            if whitespace.contains(scalar) {
                if let start { runs.append(NSRange(location: start, length: offset - start)) }
                start = nil
            } else if start == nil {
                start = offset
            }
            offset += scalar.utf16.count
        }
        if let start { runs.append(NSRange(location: start, length: offset - start)) }
        return runs
    }
}
