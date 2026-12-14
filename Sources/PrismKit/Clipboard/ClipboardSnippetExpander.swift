// SPDX-License-Identifier: MIT

import Foundation

/// 剪贴板片段动态变量展开器。
/// 采用单遍前向扫描，绝不递归重扫替换结果（防止 `{clipboard}` 自身包含占位符引发循环或意外展开）。
enum ClipboardSnippetExpander {
    private static let maxCustomDateFormatLength = 48
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    static func containsPlaceholders(_ text: String) -> Bool {
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "{" else {
                index = text.index(after: index)
                continue
            }
            if let match = matchPlaceholder(in: text, startingAt: index) {
                _ = match
                return true
            }
            index = text.index(after: index)
        }
        return false
    }

    static func expand(
        _ template: String,
        clipboard: String?,
        now: Date = Date(),
        uuid: () -> String = { UUID().uuidString }
    ) -> String {
        guard template.contains("{") else { return template }
        var output = ""
        output.reserveCapacity(template.count)

        var index = template.startIndex
        while index < template.endIndex {
            guard let open = template[index...].firstIndex(of: "{") else {
                output.append(contentsOf: template[index...])
                break
            }
            output.append(contentsOf: template[index..<open])
            if let match = matchPlaceholder(in: template, startingAt: open) {
                output.append(resolve(match.token, clipboard: clipboard, now: now, uuid: uuid))
                index = match.endIndex
            } else {
                output.append("{")
                index = template.index(after: open)
            }
        }
        return output
    }

    private enum Token {
        case date(format: String?)
        case time
        case datetime
        case weekday
        case uuid
        case clipboard
    }

    private static func matchPlaceholder(
        in text: String,
        startingAt open: String.Index
    ) -> (token: Token, endIndex: String.Index)? {
        var cursor = text.index(after: open)
        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == "}" {
                let raw = String(text[text.index(after: open)..<cursor])
                guard let token = parseToken(raw) else { return nil }
                return (token, text.index(after: cursor))
            }
            if ch == "{" || ch == "\n" || ch == "\r" {
                return nil
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    private static func parseToken(_ raw: String) -> Token? {
        switch raw {
        case "date":
            return .date(format: nil)
        case "time":
            return .time
        case "datetime":
            return .datetime
        case "weekday":
            return .weekday
        case "uuid":
            return .uuid
        case "clipboard":
            return .clipboard
        default:
            guard raw.hasPrefix("date:") else { return nil }
            let format = String(raw.dropFirst(5))
            guard !format.isEmpty,
                  format.count <= maxCustomDateFormatLength,
                  !format.contains(where: \.isNewline) else {
                return nil
            }
            return .date(format: format)
        }
    }

    private static func resolve(
        _ token: Token,
        clipboard: String?,
        now: Date,
        uuid: () -> String
    ) -> String {
        switch token {
        case .date(let customFormat):
            if let customFormat {
                return formatDate(now, format: customFormat, locale: AppLanguage.uiLocale)
            }
            return formatDate(now, format: "yyyy-MM-dd", locale: posixLocale)
        case .time:
            return formatDate(now, format: "HH:mm", locale: posixLocale)
        case .datetime:
            return formatDate(now, format: "yyyy-MM-dd HH:mm", locale: posixLocale)
        case .weekday:
            return formatDate(now, format: "EEEE", locale: AppLanguage.uiLocale)
        case .uuid:
            return uuid()
        case .clipboard:
            return clipboard ?? ""
        }
    }

    private static func formatDate(_ date: Date, format: String, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.locale = locale
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
