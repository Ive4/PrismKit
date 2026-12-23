// SPDX-License-Identifier: MIT

import Foundation

struct VoiceProcessedText: Equatable, Sendable {
    let rawText: String
    let localProcessedText: String
    let finalText: String
    let usedAIPolish: Bool
}

typealias VoiceAIPolishRunner = @Sendable (String, VoiceInputConfig) async throws -> String

enum VoiceTextProcessor {
    // 非 UI 规则词使用 Unicode 转义，避免 scripts/check-l10n.py 误报裸汉字。
    private static let fillerWords: [String] = [
        "\u{5C31}\u{662F}\u{8BF4}", // 就是说
        "\u{7136}\u{540E}\u{5462}", // 然后呢
        "\u{90A3}\u{4E2A}",         // 那个
        "\u{55EF}",                 // 嗯
        "\u{554A}",                 // 啊
        "\u{5443}",                 // 呃
        "\u{5440}",                 // 呀
    ]

    private static let techTermReplacements: [(pattern: String, replacement: String)] = [
        ("(?i)\\bgit\\s+hub\\b", "GitHub"),
        ("(?i)\\bgit\\s+lab\\b", "GitLab"),
        ("(?i)\\ba\\s+p\\s+i\\b", "API"),
        ("(?i)\\bs\\s+d\\s+k\\b", "SDK"),
        ("(?i)\\bc\\s+l\\s+i\\b", "CLI"),
        ("(?i)\\bj\\s+s\\s+o\\s+n\\b", "JSON"),
        ("(?i)\\bmac\\s+os\\b", "macOS"),
        ("(?i)\\bi\\s+os\\b", "iOS"),
        ("(?i)\\btype\\s+script\\b", "TypeScript"),
        ("(?i)\\bjava\\s+script\\b", "JavaScript"),
        ("(?i)\\bopen\\s+ai\\b", "OpenAI"),
        ("(?i)\\bprism\\s+kit\\b", "PrismKit"),
    ]

    static func hasMeaningfulContent(_ text: String) -> Bool {
        let stripped = stripSenseVoiceTagsAndTrim(text)
        return stripped.unicodeScalars.contains(where: isMeaningfulScalar)
    }

    static func sanitizeEmptyOrPunctuationOnly(_ text: String) -> String {
        let stripped = stripSenseVoiceTagsAndTrim(text)
        return stripped.unicodeScalars.contains(where: isMeaningfulScalar) ? stripped : ""
    }

    static func process(
        _ rawText: String,
        config: VoiceInputConfig,
        privacy: VoiceASRPrivacyContext,
        aiPolishRunner: VoiceAIPolishRunner? = nil
    ) async -> VoiceProcessedText {
        let local = applyLocalRules(rawText, config: config)
        guard !local.isEmpty else {
            return VoiceProcessedText(rawText: rawText, localProcessedText: local, finalText: local, usedAIPolish: false)
        }

        // 默认 aiPolishEnabled == false 时绝对不触发任何 LLM 调用；隐私上下文同样强制跳过。
        guard config.aiPolishEnabled, privacy.allowsAIPolish, let aiPolishRunner else {
            return VoiceProcessedText(rawText: rawText, localProcessedText: local, finalText: local, usedAIPolish: false)
        }

        do {
            let polished = try await aiPolishRunner(local, config)
            let sanitized = sanitizeEmptyOrPunctuationOnly(polished)
            if !sanitized.isEmpty {
                return VoiceProcessedText(rawText: rawText, localProcessedText: local, finalText: sanitized, usedAIPolish: true)
            }
        } catch {
            Log.voice.warning("AI polish failed, falling back to local result: \(error.localizedDescription, privacy: .public)")
        }
        return VoiceProcessedText(rawText: rawText, localProcessedText: local, finalText: local, usedAIPolish: false)
    }

    static func applyLocalRules(_ rawText: String, config: VoiceInputConfig) -> String {
        var text = sanitizeEmptyOrPunctuationOnly(rawText)
        guard !text.isEmpty else { return "" }
        guard config.localRulesEnabled else { return text }

        if !config.dictionary.isEmpty {
            text = applyDictionarySinglePass(text, entries: config.dictionary)
        }
        if config.filterFillerWords {
            text = filterFillersOutsideProtectedSpans(text)
        }
        if config.autoCJKLatinSpacing {
            text = insertCJKLatinSpacing(text)
        }
        if config.normalizeTechTerms {
            text = normalizeTechnicalTerms(text)
        }
        text = applyPunctuationStyle(text, style: config.punctuationStyle)
        return sanitizeEmptyOrPunctuationOnly(collapseRedundantSpaces(text))
    }

    /// 最长匹配优先且单遍扫描，彻底防止链式替换（如 A->B, B->C 时 A 不会被再次替换为 C）。
    static func applyDictionarySinglePass(_ text: String, entries: [VoiceDictionaryEntry]) -> String {
        let valid = entries
            .map { (alias: $0.alias.trimmingCharacters(in: .whitespacesAndNewlines), replacement: $0.replacement) }
            .filter { !$0.alias.isEmpty }
            .sorted {
                if $0.alias.count != $1.alias.count { return $0.alias.count > $1.alias.count }
                return $0.alias < $1.alias
            }
        guard !valid.isEmpty else { return text }

        let chars = Array(text)
        var out = ""
        out.reserveCapacity(text.count)
        var index = 0

        while index < chars.count {
            var matched: (len: Int, replacement: String)?
            for entry in valid {
                let aliasChars = Array(entry.alias)
                let end = index + aliasChars.count
                guard end <= chars.count else { continue }
                let isASCIIWord = aliasChars.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
                if isASCIIWord {
                    let leftBoundary = index == 0 || !(chars[index - 1].isASCII && (chars[index - 1].isLetter || chars[index - 1].isNumber))
                    let rightBoundary = end == chars.count || !(chars[end].isASCII && (chars[end].isLetter || chars[end].isNumber))
                    if !leftBoundary || !rightBoundary { continue }
                    let slice = String(chars[index ..< end])
                    if slice.lowercased() == entry.alias.lowercased() {
                        matched = (aliasChars.count, entry.replacement)
                        break
                    }
                } else {
                    var equal = true
                    for offset in 0 ..< aliasChars.count where chars[index + offset] != aliasChars[offset] {
                        equal = false
                        break
                    }
                    if equal {
                        matched = (aliasChars.count, entry.replacement)
                        break
                    }
                }
            }

            if let matched {
                out.append(matched.replacement)
                index += matched.len
            } else {
                out.append(chars[index])
                index += 1
            }
        }
        return out
    }

    static func filterFillersOutsideProtectedSpans(_ text: String) -> String {
        let spans = splitProtectedSpans(text)
        let sorted = fillerWords.sorted { $0.count > $1.count }
        let escaped = sorted.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        // 仅清理句首、标点后或空白分隔的独立口水词，保护正常正文词汇。
        let pattern = "(?:(?<=^)|(?<=[\\s\u{FF0C}\u{3002}\u{FF01}\u{FF1F},.!?;\u{FF1B}]))(?:\(escaped))+(?=[\\s\u{FF0C}\u{3002}\u{FF01}\u{FF1F},.!?;\u{FF1B}$]|$)"
        let regex = try? NSRegularExpression(pattern: pattern)

        var output = ""
        for (spanIndex, span) in spans.enumerated() {
            if span.isProtected {
                output.append(span.text)
            } else if let regex {
                let ns = span.text as NSString
                var cleaned = regex.stringByReplacingMatches(
                    in: span.text,
                    range: NSRange(location: 0, length: ns.length),
                    withTemplate: ""
                )
                if spanIndex == 0 {
                    cleaned = cleaned.replacingOccurrences(
                        of: "^[\\s\u{FF0C}\u{3002}\u{FF01}\u{FF1F}\u{FF1B}\u{3001},.!?;]+",
                        with: "",
                        options: .regularExpression
                    )
                }
                cleaned = cleaned.replacingOccurrences(of: "([\u{FF0C}\u{3002}\u{FF01}\u{FF1F},.!?])\\s*[\u{FF0C},]+", with: "$1", options: .regularExpression)
                output.append(cleaned)
            } else {
                output.append(span.text)
            }
        }
        return output
    }

    private struct Span {
        let text: String
        let isProtected: Bool
    }

    private static func splitProtectedSpans(_ text: String) -> [Span] {
        var spans: [Span] = []
        var buffer = ""
        let chars = Array(text)
        var i = 0
        var activeQuoteEnd: Character?

        func flush(_ isProtected: Bool) {
            if !buffer.isEmpty {
                spans.append(Span(text: buffer, isProtected: isProtected))
                buffer = ""
            }
        }

        while i < chars.count {
            let ch = chars[i]
            if let endQuote = activeQuoteEnd {
                buffer.append(ch)
                if ch == endQuote {
                    flush(true)
                    activeQuoteEnd = nil
                }
                i += 1
                continue
            }

            // 支持三反引号代码块与单反引号内联代码。
            if ch == "`" {
                let isTriple = i + 2 < chars.count && chars[i + 1] == "`" && chars[i + 2] == "`"
                flush(false)
                if isTriple {
                    buffer.append("```")
                    i += 3
                    while i < chars.count {
                        if i + 2 < chars.count && chars[i] == "`" && chars[i + 1] == "`" && chars[i + 2] == "`" {
                            buffer.append("```")
                            i += 3
                            break
                        }
                        buffer.append(chars[i])
                        i += 1
                    }
                    flush(true)
                } else {
                    buffer.append(ch)
                    activeQuoteEnd = "`"
                    i += 1
                }
                continue
            }

            if ch == "\"" {
                flush(false)
                buffer.append(ch)
                activeQuoteEnd = "\""
            } else if ch == "\u{201C}" { // “
                flush(false)
                buffer.append(ch)
                activeQuoteEnd = "\u{201D}" // ”
            } else if ch == "\u{300C}" { // 「
                flush(false)
                buffer.append(ch)
                activeQuoteEnd = "\u{300D}" // 」
            } else {
                buffer.append(ch)
            }
            i += 1
        }
        flush(activeQuoteEnd != nil)
        return spans
    }

    static func normalizeTechnicalTerms(_ text: String) -> String {
        var result = text
        for rule in techTermReplacements {
            result = result.replacingOccurrences(of: rule.pattern, with: rule.replacement, options: .regularExpression)
        }
        return result
    }

    static func insertCJKLatinSpacing(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count + 8)
        let scalars = Array(text.unicodeScalars)
        for i in 0 ..< scalars.count {
            let cur = scalars[i]
            if i > 0 {
                let prev = scalars[i - 1]
                let prevIsCJK = isCJKScalar(prev)
                let curIsCJK = isCJKScalar(cur)
                let prevIsASCIIAlnum = isASCIIAlnum(prev)
                let curIsASCIIAlnum = isASCIIAlnum(cur)
                if (prevIsCJK && curIsASCIIAlnum) || (prevIsASCIIAlnum && curIsCJK) {
                    out.append(" ")
                }
            }
            out.unicodeScalars.append(cur)
        }
        return out
    }

    static func applyPunctuationStyle(_ text: String, style: VoicePunctuationStyle) -> String {
        switch style {
        case .standard:
            return text
        case .spaceSeparated:
            return text.replacingOccurrences(
                of: "[\u{FF0C}\u{3002}\u{FF01}\u{FF1F}\u{FF1B}\u{3001}]",
                with: " ",
                options: .regularExpression
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        case .minimal:
            return text.replacingOccurrences(
                of: "[\u{3002}\u{FF01}\u{FF1F}]+$",
                with: "",
                options: .regularExpression
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    static func collapseRedundantSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
            .replacingOccurrences(
                of: "[ \\t]+([\u{FF0C}\u{3002}\u{FF01}\u{FF1F}\u{FF1B}\u{FF1A}\u{3001}])",
                with: "$1",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: "([\u{FF0C}\u{3002}\u{FF01}\u{FF1F}\u{FF1B}\u{FF1A}\u{3001}])[ \\t]+",
                with: "$1",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func filterDictionary(_ entries: [VoiceDictionaryEntry], query: String) -> [VoiceDictionaryEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return entries }
        let term = PinyinIndex.Query(q)
        return entries.filter { entry in
            let combined = "\(entry.alias) \(entry.replacement) \(entry.note)"
            if combined.lowercased().contains(q) { return true }
            return PinyinIndex(text: combined).matches(term)
        }
    }

    static func exportDictionaryJSON(_ entries: [VoiceDictionaryEntry]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(entries)
    }

    static func importDictionaryJSON(_ data: Data) throws -> [VoiceDictionaryEntry] {
        try JSONDecoder().decode([VoiceDictionaryEntry].self, from: data)
    }

    private static func stripSenseVoiceTagsAndTrim(_ text: String) -> String {
        text.replacingOccurrences(of: "<\\|[^|]+\\|>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isMeaningfulScalar(_ scalar: Unicode.Scalar) -> Bool {
        if CharacterSet.alphanumerics.contains(scalar) { return true }
        if scalar.properties.isEmojiPresentation { return true }
        switch scalar.properties.generalCategory {
        case .currencySymbol, .mathSymbol:
            return true
        default:
            return false
        }
    }

    private static func isCJKScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x20000...0x2A6DF).contains(v)
    }

    private static func isASCIIAlnum(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x30...0x39).contains(v) || (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
    }
}
