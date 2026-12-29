// SPDX-License-Identifier: MIT

import Foundation

enum AISessionSanitizer {
    private static let systemMessageRegex = try! NSRegularExpression(
        pattern: #"<SYSTEM_MESSAGE>[\s\S]*?</SYSTEM_MESSAGE>"#,
        options: [.caseInsensitive]
    )

    private static let dataURIRegex = try! NSRegularExpression(
        pattern: #"data:[a-zA-Z0-9.+_-]+/[a-zA-Z0-9.+_-]+;base64,[A-Za-z0-9+/=\s]{64,}"#,
        options: [.caseInsensitive]
    )

    private static let longBase64Regex = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9+/]{257,}={0,2}"#,
        options: []
    )

    private static let pemPrivateKeyRegex = try! NSRegularExpression(
        pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
        options: []
    )

    private static let userRequestBlockRegex = try! NSRegularExpression(
        pattern: #"<USER_REQUEST>([\s\S]*?)</USER_REQUEST>"#,
        options: [.caseInsensitive]
    )

    private static let additionalMetadataRegex = try! NSRegularExpression(
        pattern: #"<ADDITIONAL_METADATA>[\s\S]*?</ADDITIONAL_METADATA>"#,
        options: [.caseInsensitive]
    )

    private static let userSettingsChangeRegex = try! NSRegularExpression(
        pattern: #"<USER_SETTINGS_CHANGE>[\s\S]*?</USER_SETTINGS_CHANGE>"#,
        options: [.caseInsensitive]
    )

    // Secret masking rules: keep prefix, replace secret value with ***REDACTED***
    private static let tokenSecretRegexes: [(regex: NSRegularExpression, prefixLength: Int)] = [
        (try! NSRegularExpression(pattern: #"sk-[A-Za-z0-9_-]{16,}"#), 3),
        (try! NSRegularExpression(pattern: #"ghp_[A-Za-z0-9]{20,}"#), 4),
        (try! NSRegularExpression(pattern: #"github_pat_[A-Za-z0-9_]{20,}"#), 11),
        (try! NSRegularExpression(pattern: #"AKIA[0-9A-Z]{16}"#), 4),
        (try! NSRegularExpression(pattern: #"xox[baprs]-[A-Za-z0-9-]{16,}"#), 5),
        (try! NSRegularExpression(pattern: #"AIza[0-9A-Za-z_-]{35}"#), 4),
        (try! NSRegularExpression(pattern: #"glpat-[A-Za-z0-9_-]{20,}"#), 6),
        (try! NSRegularExpression(pattern: #"hf_[A-Za-z0-9]{20,}"#), 3),
        (try! NSRegularExpression(pattern: #"npm_[A-Za-z0-9]{20,}"#), 4),
        (try! NSRegularExpression(pattern: #"(?i)Bearer\s+[A-Za-z0-9._~+/=-]{20,}"#), 7),
    ]

    private static let keyValueSecretRegex = try! NSRegularExpression(
        pattern: #"(?i)(api[_-]?key|secret|token|password)(\s*[:=]\s*["']?)([A-Za-z0-9._/+=-]{16,})(["']?)"#,
        options: []
    )

    /// Collapses noisy system blocks, oversized tool output, and Base64 blobs; optionally redacts secrets.
    static func sanitize(
        _ input: String,
        redactSecrets: Bool = true,
        maxLines: Int = 120,
        maxChars: Int = 6000
    ) -> String {
        guard !input.isEmpty else { return "" }
        var text = input

        text = replaceMatches(in: text, regex: systemMessageRegex) { matched in
            "[Tool output collapsed: \(matched.count) chars]"
        }
        text = replaceMatches(in: text, regex: dataURIRegex) { matched in
            "[Tool output collapsed: \(matched.count) chars]"
        }
        text = replaceMatches(in: text, regex: longBase64Regex) { matched in
            "[Tool output collapsed: \(matched.count) chars]"
        }

        if redactSecrets {
            text = self.redactSecrets(in: text)
        }

        text = collapseOversizedOutput(text, maxLines: maxLines, maxChars: maxChars)
        return text
    }

    static func sanitizeToolOutput(_ input: String, redactSecrets: Bool = true) -> String {
        sanitize(input, redactSecrets: redactSecrets, maxLines: 60, maxChars: 2000)
    }

    static func redactSecrets(in input: String) -> String {
        guard !input.isEmpty else { return "" }
        var text = replaceMatches(in: input, regex: pemPrivateKeyRegex) { _ in
            "[PRIVATE KEY ***REDACTED***]"
        }

        for rule in tokenSecretRegexes {
            let ns = text as NSString
            let matches = rule.regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let mutable = NSMutableString(string: text)
            for match in matches.reversed() {
                let raw = mutable.substring(with: match.range)
                let prefix = String(raw.prefix(min(rule.prefixLength, raw.count)))
                // Keep exact "Bearer " prefix even if multiple spaces occurred
                let normalizedPrefix: String
                if prefix.lowercased().hasPrefix("bearer") {
                    normalizedPrefix = "Bearer "
                } else {
                    normalizedPrefix = prefix
                }
                mutable.replaceCharacters(in: match.range, with: normalizedPrefix + "***REDACTED***")
            }
            text = mutable as String
        }

        let ns = text as NSString
        let kvMatches = keyValueSecretRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        if !kvMatches.isEmpty {
            let mutable = NSMutableString(string: text)
            for match in kvMatches.reversed() {
                guard match.numberOfRanges >= 5 else { continue }
                let key = mutable.substring(with: match.range(at: 1))
                let sep = mutable.substring(with: match.range(at: 2))
                let closingQuote = mutable.substring(with: match.range(at: 4))
                mutable.replaceCharacters(in: match.range, with: "\(key)\(sep)***REDACTED***\(closingQuote)")
            }
            text = mutable as String
        }

        return text
    }

    static func collapseOversizedOutput(_ input: String, maxLines: Int = 120, maxChars: Int = 6000) -> String {
        let lineCount = input.reduce(into: 1) { count, ch in
            if ch == "\n" { count += 1 }
        }
        guard lineCount > maxLines || input.count > maxChars else { return input }

        let lines = input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let headCount = min(12, max(4, maxLines / 6))
        let tailCount = min(8, max(2, maxLines / 10))
        if lines.count > headCount + tailCount + 1 {
            let head = lines.prefix(headCount).joined(separator: "\n")
            let tail = lines.suffix(tailCount).joined(separator: "\n")
            let collapsedCount = lines.dropFirst(headCount).dropLast(tailCount).reduce(0) { $0 + $1.count + 1 }
            let candidate = "\(head)\n[Tool output collapsed: \(collapsedCount) chars]\n\(tail)"
            if candidate.count <= maxChars + 256 {
                return candidate
            }
        }
        let headChars = max(200, min(1200, maxChars / 2))
        let tailChars = max(100, min(400, maxChars / 6))
        if input.count > headChars + tailChars + 64 {
            let collapsed = input.count - headChars - tailChars
            let head = input.prefix(headChars)
            let tail = input.suffix(tailChars)
            return "\(head)\n[Tool output collapsed: \(collapsed) chars]\n\(tail)"
        }
        return input
    }

    static func sanitizeSession(_ session: CanonicalSession, redactSecrets: Bool = true) -> CanonicalSession {
        var copy = session
        copy.title = sanitize(session.title, redactSecrets: redactSecrets, maxLines: 5, maxChars: 300)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        copy.turns = session.turns.map { turn in
            CanonicalTurn(
                turnIndex: turn.turnIndex,
                timestampMs: turn.timestampMs,
                userText: sanitize(turn.userText, redactSecrets: redactSecrets),
                assistantText: sanitize(turn.assistantText, redactSecrets: redactSecrets),
                toolSummary: turn.toolSummary.map { sanitize($0, redactSecrets: redactSecrets, maxLines: 10, maxChars: 400) }
            )
        }
        copy.turnCount = max(copy.turnCount, copy.turns.count)
        return copy
    }

    static func previewText(_ input: String, maxChars: Int) -> String {
        let singleLine = input
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        guard singleLine.count > maxChars else { return singleLine }
        return String(singleLine.prefix(maxChars)) + "..."
    }

    static func cleanAntigravityUserInput(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let ns = raw as NSString
        let matches = userRequestBlockRegex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        if !matches.isEmpty {
            let extracted = matches.compactMap { match -> String? in
                guard match.numberOfRanges >= 2 else { return nil }
                let inner = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                return inner.isEmpty ? nil : inner
            }
            if !extracted.isEmpty {
                return extracted.joined(separator: "\n\n")
            }
        }
        var cleaned = replaceMatches(in: raw, regex: additionalMetadataRegex) { _ in "" }
        cleaned = replaceMatches(in: cleaned, regex: userSettingsChangeRegex) { _ in "" }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func unquoteJSONString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.first == "\"", trimmed.last == "\"" else {
            return trimmed
        }
        if let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) {
            return decoded
        }
        return trimmed
    }

    private static func replaceMatches(
        in text: String,
        regex: NSRegularExpression,
        transform: (String) -> String
    ) -> String {
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            let matched = mutable.substring(with: match.range)
            mutable.replaceCharacters(in: match.range, with: transform(matched))
        }
        return mutable as String
    }
}
