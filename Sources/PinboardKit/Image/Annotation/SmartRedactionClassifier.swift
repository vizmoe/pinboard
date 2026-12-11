import CoreGraphics
import Foundation
import NaturalLanguage

enum SmartRedactionCategory: String, CaseIterable, Hashable, Identifiable {
    case qrCode
    case barcode
    case name
    case email
    case verificationCode
    case text

    var id: String { rawValue }

    var title: String {
        switch self {
        case .qrCode: return "QR Codes"
        case .barcode: return "Barcodes"
        case .name: return "Names"
        case .email: return "Emails"
        case .verificationCode: return "Verification Codes"
        case .text: return "All Text"
        }
    }

    var symbol: String {
        switch self {
        case .qrCode: return "qrcode"
        case .barcode: return "barcode"
        case .name: return "person.text.rectangle"
        case .email: return "envelope"
        case .verificationCode: return "number.square"
        case .text: return "text.alignleft"
        }
    }

    static let defaultSelected: Set<SmartRedactionCategory> = [
        .qrCode, .barcode, .name, .email, .verificationCode
    ]
}

struct SmartRedactionCandidate: Identifiable, Equatable {
    let id: UUID
    let category: SmartRedactionCategory
    let rect: CGRect
    let matchedText: String?

    init(id: UUID = UUID(), category: SmartRedactionCategory, rect: CGRect, matchedText: String? = nil) {
        self.id = id
        self.category = category
        self.rect = rect
        self.matchedText = matchedText
    }
}

struct SmartRedactionScanResult: Equatable {
    let candidates: [SmartRedactionCandidate]

    var isEmpty: Bool { candidates.isEmpty }

    func count(for category: SmartRedactionCategory) -> Int {
        candidates.reduce(0) { $0 + ($1.category == category ? 1 : 0) }
    }

    func activeCandidates(for categories: Set<SmartRedactionCategory>) -> [SmartRedactionCandidate] {
        candidates.filter { categories.contains($0.category) }
    }

    func availableCategories() -> Set<SmartRedactionCategory> {
        Set(candidates.map(\.category))
    }

    /// Deduplicates candidates whose areas are completely covered by a larger or
    /// identical selected region (e.g. when both Emails and All Text are checked),
    /// without ever shrinking the covered union.
    func coalescedRects(for categories: Set<SmartRedactionCategory>) -> [CGRect] {
        let filtered: [CGRect] = activeCandidates(for: categories).compactMap { candidate in
            let rect = candidate.rect.standardized
            return (rect.width > 1 && rect.height > 1) ? rect : nil
        }
        let rects = filtered.sorted { lhs, rhs in
            let lhsArea = lhs.width * lhs.height
            let rhsArea = rhs.width * rhs.height
            if lhsArea != rhsArea { return lhsArea > rhsArea }
            if lhs.minX != rhs.minX { return lhs.minX < rhs.minX }
            if lhs.minY != rhs.minY { return lhs.minY < rhs.minY }
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            return lhs.height > rhs.height
        }

        var kept: [CGRect] = []
        for rect in rects {
            let contained = kept.contains { existing in
                existing.contains(rect)
            }
            if !contained { kept.append(rect) }
        }
        return kept
    }
}

struct RecognizedTextLine {
    let text: String
    let boundingBox: CGRect
    let substringRect: (Range<String.Index>) -> CGRect?
}

/// Classifies OCR lines into emails, verification codes, personal names, and all text.
enum SmartRedactionClassifier {
    private static let emailRegex = makeRegex(
        #"(?<![A-Za-z0-9._%+\-])[A-Za-z0-9._%+\-]+@(?:[A-Za-z0-9\-]+\.)+[A-Za-z]{2,24}(?![A-Za-z0-9\-])"#
    )
    private static let dateOrTimeRegex = makeRegex(
        #"\b\d{4}[-/.]\d{1,2}[-/.]\d{1,2}\b|\b\d{1,2}:\d{2}(?::\d{2})?\b|\b\d{4}年"#
    )
    private static let otpContextKeywordRegex = makeRegex(
        #"验证码|校验码|动态码|安全码|确认码|登录码|短信码|认证码|一次性密码|动态密码|动态口令|取件码|提取码|核销码|授权码|邀请码|\b(?:verification|verify|security|auth|authentication|login|sign[\-\s]?in|confirmation|access|recovery|one[\-\s]?time|pass|pin|secret)\s*(?:code|password|pin)\b|\b(?:passcode|otp|2fa|mfa)\b|\bcode\s*(?:is|:|#)"#,
        caseInsensitive: true
    )
    private static let otpSpanRegex = makeRegex(
        #"\b[A-Z]{1,3}-\d{4,8}\b|\b\d{3}[\s\-]\d{3}\b|\b\d{4}[\s\-]\d{4}\b|\b\d{2}\s\d{2}\s\d{2}\b|(?<![0-9A-Za-z])\d{4,8}(?![0-9A-Za-z])|\b(?=[A-Z0-9]{4,8}\b)(?=[A-Z0-9]*\d)(?=[A-Z0-9]*[A-Z])[A-Z0-9]{4,8}\b"#
    )
    private static let standaloneTwoFARegex = makeRegex(#"^\d{3}[\s\-]\d{3}$"#)
    private static let standaloneAnchoredCodeRegex = makeRegex(
        #"^(?:[A-Z]{1,3}-\d{4,8}|\d{3}[\s\-]\d{3}|\d{4}[\s\-]\d{4}|\d{4,8}|(?=[A-Z0-9]{4,8}$)(?=[A-Z0-9]*\d)(?=[A-Z0-9]*[A-Z])[A-Z0-9]{4,8})$"#
    )
    private static let durationSuffixRegex = makeRegex(
        #"^\s*(?:分钟|秒|小时|天|日|月|年|元|块|min|mins|minute|minutes|sec|secs|second|seconds|hr|hrs|hour|hours|day|days)\b"#,
        caseInsensitive: true
    )

    private static let cjkNameLabelRegex = makeRegex(
        #"(?:真实姓名|客户姓名|用户姓名|会员姓名|姓名|名字|联系人|收件人|发件人|寄件人|收货人|收款人|付款人|开户人|持卡人|申请人|签收人|乘车人|乘客|旅客|患者|签署人|户名)\s*[:：]?\s*([\u4E00-\u9FFF]{2,4}(?:[·•][\u4E00-\u9FFF]{1,6})?)"#
    )
    private static let latinNameLabelRegex = makeRegex(
        #"(?i)\b(?:full\s+name|contact\s+name|customer\s+name|account\s+holder|signed\s+by|first\s+name|last\s+name|name|recipient|sender|contact|cardholder|passenger|patient|applicant|author)\s*[:：]\s*([A-Z][a-zA-Z'\-]+(?:\s+[A-Z][a-zA-Z'\-]+){0,3})"#
    )
    private static let latinFromToNameRegex = makeRegex(
        #"(?i)\b(?:from|to)\s*[:：]\s*([A-Z][a-zA-Z'\-]+(?:\s+[A-Z][a-zA-Z'\-]+){1,3}|[\u4E00-\u9FFF]{2,4}(?:[·•][\u4E00-\u9FFF]{1,6})?)"#
    )
    private static let standaloneNameLabelRegex = makeRegex(
        #"^(?:真实姓名|客户姓名|用户姓名|会员姓名|姓名|名字|联系人|收件人|发件人|寄件人|收货人|收款人|付款人|开户人|持卡人|申请人|签收人|乘车人|乘客|旅客|患者|签署人|户名|full\s+name|contact\s+name|customer\s+name|account\s+holder|name|recipient|sender|contact|cardholder|passenger|patient|applicant)\s*[:：]?$"#,
        caseInsensitive: true
    )
    private static let standaloneCJKNameRegex = makeRegex(#"^[\u4E00-\u9FFF]{2,4}(?:[·•][\u4E00-\u9FFF]{1,6})?$"#)
    private static let standaloneLatinNameRegex = makeRegex(#"^[A-Z][a-zA-Z'\-]+(?:\s+[A-Z][a-zA-Z'\-]+){1,2}$"#)

    private static let nonNameStopwords: Set<String> = [
        "apple", "google", "safari", "chrome", "firefox", "github", "mac", "macos",
        "iphone", "ipad", "pinboard", "email", "verify", "verification", "login",
        "password", "passcode", "code", "admin", "user", "support", "hello", "dear",
        "from", "to", "subject", "date", "order", "total", "copy", "save", "edit",
        "done", "cancel", "delete", "settings", "history", "search", "close", "open",
        "system", "default", "standard", "auto", "redact", "mosaic", "blur", "solid"
    ]

    static func classify(lines: [RecognizedTextLine], bounds: CGRect) -> [SmartRedactionCandidate] {
        var results: [SmartRedactionCandidate] = []
        var emailRangesByLine: [[Range<String.Index>]] = Array(repeating: [], count: lines.count)
        var otpLabelOnlyIndices: [Int] = []
        var nameLabelOnlyIndices: [Int] = []
        var matchedOTPLines: Set<Int> = []
        var matchedNameSpansByLine: [[Range<String.Index>]] = Array(repeating: [], count: lines.count)

        for (index, line) in lines.enumerated() {
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // 1. All Text
            results.append(SmartRedactionCandidate(
                category: .text,
                rect: paddedTextRect(line.boundingBox, bounds: bounds),
                matchedText: trimmed
            ))

            // 2. Emails
            let emails = matchRanges(emailRegex, in: line.text)
            emailRangesByLine[index] = emails
            for range in emails {
                let rawRect = line.substringRect(range) ?? line.boundingBox
                results.append(SmartRedactionCandidate(
                    category: .email,
                    rect: paddedTextRect(rawRect, bounds: bounds),
                    matchedText: String(line.text[range])
                ))
            }

            // 3. Same-line & standalone verification codes
            let otpRanges = extractSameLineOTPs(from: line.text, excluding: emails)
            if !otpRanges.isEmpty {
                matchedOTPLines.insert(index)
                for range in otpRanges {
                    let rawRect = line.substringRect(range) ?? line.boundingBox
                    results.append(SmartRedactionCandidate(
                        category: .verificationCode,
                        rect: paddedTextRect(rawRect, bounds: bounds),
                        matchedText: String(line.text[range])
                    ))
                }
            } else if hasMatch(otpContextKeywordRegex, in: line.text) {
                otpLabelOnlyIndices.append(index)
            } else if hasMatch(standaloneTwoFARegex, in: trimmed),
                      let range = line.text.range(of: trimmed) {
                matchedOTPLines.insert(index)
                let rawRect = line.substringRect(range) ?? line.boundingBox
                results.append(SmartRedactionCandidate(
                    category: .verificationCode,
                    rect: paddedTextRect(rawRect, bounds: bounds),
                    matchedText: trimmed
                ))
            }

            // 4. Same-line personal names (NLTagger + label heuristics)
            let names = extractSameLineNames(from: line.text, excluding: emails)
            matchedNameSpansByLine[index] = names
            for range in names {
                let rawRect = line.substringRect(range) ?? line.boundingBox
                results.append(SmartRedactionCandidate(
                    category: .name,
                    rect: paddedTextRect(rawRect, bounds: bounds),
                    matchedText: String(line.text[range])
                ))
            }
            if names.isEmpty, hasMatch(standaloneNameLabelRegex, in: trimmed) {
                nameLabelOnlyIndices.append(index)
            }
        }

        // 5. Cross-line adjacent verification codes
        for labelIndex in otpLabelOnlyIndices {
            let labelRect = lines[labelIndex].boundingBox
            for (candidateIndex, line) in lines.enumerated() where candidateIndex != labelIndex && !matchedOTPLines.contains(candidateIndex) {
                guard isAdjacentValue(line.boundingBox, toLabel: labelRect) else { continue }
                let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard hasMatch(standaloneAnchoredCodeRegex, in: trimmed),
                      !hasMatch(dateOrTimeRegex, in: trimmed),
                      let range = line.text.range(of: trimmed) else { continue }
                matchedOTPLines.insert(candidateIndex)
                let rawRect = line.substringRect(range) ?? line.boundingBox
                results.append(SmartRedactionCandidate(
                    category: .verificationCode,
                    rect: paddedTextRect(rawRect, bounds: bounds),
                    matchedText: trimmed
                ))
                break
            }
        }

        // 6. Cross-line adjacent names (e.g. form/table "姓名" -> "陈晨")
        for labelIndex in nameLabelOnlyIndices {
            let labelRect = lines[labelIndex].boundingBox
            for (candidateIndex, line) in lines.enumerated() where candidateIndex != labelIndex && matchedNameSpansByLine[candidateIndex].isEmpty {
                guard isAdjacentValue(line.boundingBox, toLabel: labelRect) else { continue }
                let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard isStandalonePlausibleName(trimmed),
                      emailRangesByLine[candidateIndex].isEmpty,
                      let range = line.text.range(of: trimmed) else { continue }
                matchedNameSpansByLine[candidateIndex].append(range)
                let rawRect = line.substringRect(range) ?? line.boundingBox
                results.append(SmartRedactionCandidate(
                    category: .name,
                    rect: paddedTextRect(rawRect, bounds: bounds),
                    matchedText: trimmed
                ))
                break
            }
        }

        return deduplicatePerCategory(results)
    }

    // MARK: - Helpers

    private static func extractSameLineOTPs(
        from text: String,
        excluding emailRanges: [Range<String.Index>]
    ) -> [Range<String.Index>] {
        guard hasMatch(otpContextKeywordRegex, in: text) else { return [] }
        let excluded = emailRanges + matchRanges(dateOrTimeRegex, in: text)
        return matchRanges(otpSpanRegex, in: text).filter { range in
            if excluded.contains(where: { $0.overlaps(range) }) { return false }
            let suffix = String(text[range.upperBound...])
            if hasMatch(durationSuffixRegex, in: suffix) { return false }
            return true
        }
    }

    private static func extractSameLineNames(
        from text: String,
        excluding emailRanges: [Range<String.Index>]
    ) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []

        func appendIfNew(_ candidate: Range<String.Index>) {
            let value = String(text[candidate]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidNameToken(value) else { return }
            guard !emailRanges.contains(where: { $0.overlaps(candidate) }) else { return }
            guard !ranges.contains(where: { $0.overlaps(candidate) }) else { return }
            ranges.append(candidate)
        }

        for regex in [cjkNameLabelRegex, latinNameLabelRegex, latinFromToNameRegex] {
            for range in captureGroupRanges(regex, group: 1, in: text) {
                appendIfNew(range)
            }
        }

        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameType,
            options: [.omitPunctuation, .omitWhitespace, .joinNames]
        ) { tag, range in
            if tag == .personalName {
                appendIfNew(range)
            }
            return true
        }

        return ranges
    }

    private static func isValidNameToken(_ token: String) -> Bool {
        guard token.count >= 2 else { return false }
        if token.contains(where: { $0.isNumber || "@/:_#$%&".contains($0) }) { return false }
        let lower = token.lowercased()
        if nonNameStopwords.contains(lower) { return false }
        let words = lower.split(separator: " ")
        if words.count == 1, nonNameStopwords.contains(String(words[0])) { return false }
        return true
    }

    private static func isStandalonePlausibleName(_ trimmed: String) -> Bool {
        guard isValidNameToken(trimmed) else { return false }
        return hasMatch(standaloneCJKNameRegex, in: trimmed)
            || hasMatch(standaloneLatinNameRegex, in: trimmed)
    }

    /// Checks whether `valueRect` sits immediately below or to the right of `labelRect`
    /// in bottom-left image pixel coordinates.
    private static func isAdjacentValue(_ valueRect: CGRect, toLabel labelRect: CGRect) -> Bool {
        let refHeight = max(labelRect.height, valueRect.height, 12)
        let sameRow = abs(valueRect.midY - labelRect.midY) <= refHeight * 0.9
        if sameRow {
            let horizontalGap = valueRect.minX - labelRect.maxX
            return horizontalGap >= -8 && horizontalGap <= max(labelRect.width * 4, 240)
        }
        let verticalGap = labelRect.minY - valueRect.maxY
        let horizontallyAligned = abs(valueRect.minX - labelRect.minX) <= max(labelRect.width * 1.5, 140)
            || abs(valueRect.midX - labelRect.midX) <= max(labelRect.width, valueRect.width)
        return verticalGap >= -refHeight * 0.4 && verticalGap <= refHeight * 4.5 && horizontallyAligned
    }

    static func paddedTextRect(_ rect: CGRect, bounds: CGRect) -> CGRect {
        let pad = max(2, min(8, rect.height * 0.14))
        return rect.insetBy(dx: -pad, dy: -pad).intersection(bounds)
    }

    private static func deduplicatePerCategory(_ candidates: [SmartRedactionCandidate]) -> [SmartRedactionCandidate] {
        let valid = candidates.compactMap { candidate -> SmartRedactionCandidate? in
            let rect = candidate.rect.standardized
            guard rect.width > 1, rect.height > 1 else { return nil }
            return SmartRedactionCandidate(
                category: candidate.category,
                rect: rect,
                matchedText: candidate.matchedText
            )
        }.sorted { lhs, rhs in
            let lhsArea = lhs.rect.width * lhs.rect.height
            let rhsArea = rhs.rect.width * rhs.rect.height
            if lhsArea != rhsArea { return lhsArea > rhsArea }
            if lhs.rect.minX != rhs.rect.minX { return lhs.rect.minX < rhs.rect.minX }
            if lhs.rect.minY != rhs.rect.minY { return lhs.rect.minY < rhs.rect.minY }
            if lhs.rect.width != rhs.rect.width { return lhs.rect.width > rhs.rect.width }
            return lhs.rect.height > rhs.rect.height
        }

        var kept: [SmartRedactionCandidate] = []
        for candidate in valid {
            let contained = kept.contains { existing in
                existing.category == candidate.category && existing.rect.contains(candidate.rect)
            }
            if !contained { kept.append(candidate) }
        }
        return kept
    }

    private static func makeRegex(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    private static func hasMatch(_ regex: NSRegularExpression?, in text: String) -> Bool {
        guard let regex else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func matchRanges(_ regex: NSRegularExpression?, in text: String) -> [Range<String.Index>] {
        guard let regex else { return [] }
        let nsRange = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, options: [], range: nsRange).compactMap {
            Range($0.range, in: text)
        }
    }

    private static func captureGroupRanges(
        _ regex: NSRegularExpression?,
        group: Int,
        in text: String
    ) -> [Range<String.Index>] {
        guard let regex else { return [] }
        let nsRange = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, options: [], range: nsRange).compactMap { match in
            guard match.numberOfRanges > group else { return nil }
            let groupRange = match.range(at: group)
            guard groupRange.location != NSNotFound else { return nil }
            return Range(groupRange, in: text)
        }
    }
}
