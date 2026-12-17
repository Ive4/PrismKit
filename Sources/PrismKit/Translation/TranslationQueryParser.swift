// SPDX-License-Identifier: MIT

import Foundation

/// 语种别名表（纯输入解析词典，不是界面显示文案）。
enum TranslationLanguageAliases {
    static func parse(_ raw: String) -> TranslationLanguage? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        switch normalized {
        case "auto": return .auto
        case "zh", "zh-cn", "zh_cn", "zh-hans", "zh-chs", "cn", "chs", "中文", "简体", "简体中文", "汉语":
            return .zhCN
        case "zh-tw", "zh_tw", "zh-hant", "zh-hk", "zh-cht", "tw", "cht", "繁体", "繁体中文", "繁體":
            return .zhTW
        case "en", "en-us", "en-gb", "eng", "英语", "英文":
            return .en
        case "ja", "jp", "jpn", "日语", "日文":
            return .ja
        case "ko", "kr", "kor", "韩语", "韩文":
            return .ko
        case "fr", "fra", "法语", "法文":
            return .fr
        case "de", "ger", "deu", "德语", "德文":
            return .de
        case "es", "spa", "西语", "西班牙语":
            return .es
        case "ru", "rus", "俄语", "俄文":
            return .ru
        default:
            return nil
        }
    }
}

/// 解析搜索框中的 `fy` / `fanyi` / `翻译` / `tr` 指令。
/// 支持：`fy hello`、`fy->ja 你好`、`fy:en 你好`、`fy en->ja hello`、`翻译 hello`。
enum TranslationQueryParser {
    private static let prefixes = ["fanyi", "fy", "tr", "翻译"]

    static func parse(_ raw: String) -> TranslationQueryCommand? {
        let trimmedLeft = raw.drop { $0.isWhitespace }
        guard !trimmedLeft.isEmpty else { return nil }
        let lower = trimmedLeft.lowercased()

        guard let matchedPrefix = prefixes.first(where: { lower.hasPrefix($0) }) else {
            return nil
        }

        let afterPrefix = trimmedLeft.dropFirst(matchedPrefix.count)
        // 避免误匹配普通文件名，如 "fy2025.xlsx" 或 "translate.md"
        if let first = afterPrefix.first {
            let validBoundary = first.isWhitespace || first == ":" || first == "：" || first == ">" || first == "-" || first == "/"
            guard validBoundary else { return nil }
        } else {
            return .prompt(target: nil)
        }

        var remainder = Substring(afterPrefix)
        var source: TranslationLanguage = .auto
        var target: TranslationLanguage?

        // 形态 1：`fy->ja 你好`、`fy:ja 你好`、`fy/ja 你好`、`fy>ja 你好`
        if let first = remainder.first, !first.isWhitespace {
            let specToken = remainder.prefix { !$0.isWhitespace }
            let restAfterSpec = remainder.dropFirst(specToken.count)
            if let parsed = parseAttachedLanguageSpec(String(specToken)) {
                source = parsed.source
                target = parsed.target
                remainder = restAfterSpec
            } else {
                // 比如 `fy-report` 不是合法语言标记，不拦截普通文件名搜索
                return nil
            }
        }

        let body = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty {
            return .prompt(target: target)
        }

        // 形态 2：`fy en->ja hello` 或 `fy ->ja 你好`
        if target == nil, let firstSpace = body.firstIndex(where: \.isWhitespace) {
            let firstWord = String(body[..<firstSpace])
            let restText = body[firstSpace...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !restText.isEmpty, let arrowSpec = parseArrowLanguageSpec(firstWord) {
                return .translate(text: restText, source: arrowSpec.source, target: arrowSpec.target)
            }
        }

        return .translate(text: body, source: source, target: target)
    }

    private static func parseAttachedLanguageSpec(_ token: String) -> (source: TranslationLanguage, target: TranslationLanguage)? {
        var cleaned = token
        if cleaned.hasPrefix("->") {
            cleaned = String(cleaned.dropFirst(2))
        } else if let first = cleaned.first, first == ":" || first == "：" || first == ">" || first == "/" {
            cleaned = String(cleaned.dropFirst())
        } else {
            return nil
        }
        if let arrow = parseArrowLanguageSpec(cleaned) {
            return arrow
        }
        if let lang = TranslationLanguage.parseAlias(cleaned), lang != .auto {
            return (.auto, lang)
        }
        return nil
    }

    private static func parseArrowLanguageSpec(_ token: String) -> (source: TranslationLanguage, target: TranslationLanguage)? {
        let separator: String
        if token.contains("->") {
            separator = "->"
        } else if token.contains("→") {
            separator = "→"
        } else if token.hasPrefix(">") {
            let targetRaw = String(token.dropFirst())
            if let target = TranslationLanguage.parseAlias(targetRaw), target != .auto {
                return (.auto, target)
            }
            return nil
        } else {
            return nil
        }
        let parts = token.components(separatedBy: separator)
        guard parts.count == 2 else { return nil }
        let srcRaw = parts[0].trimmingCharacters(in: .whitespaces)
        let dstRaw = parts[1].trimmingCharacters(in: .whitespaces)
        guard let dst = TranslationLanguage.parseAlias(dstRaw), dst != .auto else { return nil }
        if srcRaw.isEmpty {
            return (.auto, dst)
        }
        guard let src = TranslationLanguage.parseAlias(srcRaw) else { return nil }
        return (src, dst)
    }
}
