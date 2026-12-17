// SPDX-License-Identifier: MIT

import Foundation

/// 必应网页翻译页面解析得到的会话令牌。
struct BingWebSession: Equatable, Sendable {
    let host: String
    let ig: String
    let iid: String
    let key: String
    let token: String
    let expiresAt: Date
    var counter: Int
}

enum BingParseOutcome: Equatable {
    case success(TranslationResult)
    case sessionExpired
}

enum BaiduParseOutcome: Equatable {
    case success(TranslationResult)
    case rateLimited
}

/// 各翻译服务响应解析与分段纯函数集合。
enum TranslationParsers {
    private static let bingIGRegex = try? NSRegularExpression(pattern: #"IG:"([^"]+)""#)
    private static let bingIIDRegex = try? NSRegularExpression(pattern: #"data-iid="([^"]+)""#)
    private static let bingAbuseRegex = try? NSRegularExpression(
        pattern: #"params_AbusePreventionHelper\s*=\s*\[(\d+)\s*,\s*"([^"]+)"\s*,\s*(\d+)\]"#
    )

    // MARK: - Text Chunking

    /// 对超长文本按行与句子边界分段，避免单次网页接口超过字符上限。
    static func splitTextForChunking(_ text: String, maxLength: Int) -> [String] {
        guard maxLength > 0, text.count > maxLength else { return [text] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var chunks: [String] = []
        var current = ""

        func flushCurrent() {
            if !current.isEmpty {
                chunks.append(current)
                current = ""
            }
        }

        for line in lines {
            if line.count > maxLength {
                flushCurrent()
                var start = line.startIndex
                while start < line.endIndex {
                    let remaining = line.distance(from: start, to: line.endIndex)
                    if remaining <= maxLength {
                        chunks.append(String(line[start...]))
                        break
                    }
                    let hardEnd = line.index(start, offsetBy: maxLength)
                    let slice = line[start..<hardEnd]
                    let splitAt = slice.lastIndex(where: { " 。！？.!?;；".contains($0) })
                        .map { line.index(after: $0) }
                        .flatMap { $0 > start ? $0 : nil }
                        ?? hardEnd
                    chunks.append(String(line[start..<splitAt]))
                    start = splitAt
                }
                continue
            }

            if current.isEmpty {
                current = line
            } else if current.count + 1 + line.count <= maxLength {
                current += "\n" + line
            } else {
                flushCurrent()
                current = line
            }
        }
        flushCurrent()
        return chunks.isEmpty ? [text] : chunks
    }

    // MARK: - Bing Web Translator

    static func parseBingTranslatorPage(
        html: String,
        host: String,
        now: Date = Date()
    ) -> BingWebSession? {
        guard let igRegex = bingIGRegex, let abuseRegex = bingAbuseRegex else { return nil }
        let ns = html as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let igMatch = igRegex.firstMatch(in: html, range: full),
              let abuseMatch = abuseRegex.firstMatch(in: html, range: full) else {
            return nil
        }
        let ig = ns.substring(with: igMatch.range(at: 1))
        let key = ns.substring(with: abuseMatch.range(at: 1))
        let token = ns.substring(with: abuseMatch.range(at: 2))
        let expMs = Double(ns.substring(with: abuseMatch.range(at: 3))) ?? 1_800_000
        guard !ig.isEmpty, !key.isEmpty, !token.isEmpty else { return nil }

        let iid = bingIIDRegex?.firstMatch(in: html, range: full)
            .map { ns.substring(with: $0.range(at: 1)) }
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? "translator.5024"

        let ttlSeconds = min(max(expMs / 1000.0, 60), 3300)
        return BingWebSession(
            host: host,
            ig: ig,
            iid: iid,
            key: key,
            token: token,
            expiresAt: now.addingTimeInterval(max(30, ttlSeconds - 60)),
            counter: 1
        )
    }

    static func parseBingResponse(
        _ data: Data,
        source: TranslationLanguage,
        target: TranslationLanguage,
        originalText: String
    ) throws -> BingParseOutcome {
        let json = try JSONSerialization.jsonObject(with: data)
        if let dict = json as? [String: Any] {
            if dict["statusCode"] != nil || dict["ShowCaptcha"] != nil {
                return .sessionExpired
            }
            if let message = (dict["errorMessage"] as? String)?.trimmedNonEmpty {
                throw TranslationError.serviceError(message)
            }
            throw TranslationError.unexpectedResponse
        }

        guard let array = json as? [[String: Any]],
              let first = array.first,
              let translations = first["translations"] as? [[String: Any]],
              let firstTrans = translations.first,
              let translated = (firstTrans["text"] as? String)?.trimmedNonEmpty else {
            throw TranslationError.unexpectedResponse
        }

        var detected: TranslationLanguage?
        if let detectedObj = first["detectedLanguage"] as? [String: Any],
           let langCode = detectedObj["language"] as? String {
            detected = TranslationLanguage.parseAlias(langCode)
        }
        if detected == nil, source != .auto {
            detected = source
        }

        var pronunciation: String?
        if originalText.count <= 120,
           let translit = firstTrans["transliteration"] as? [String: Any],
           let phonetic = (translit["text"] as? String)?.trimmedNonEmpty,
           phonetic.lowercased() != originalText.lowercased(),
           phonetic.lowercased() != translated.lowercased() {
            pronunciation = phonetic
        }

        return .success(TranslationResult(
            sourceText: originalText,
            translatedText: translated,
            detectedSource: detected,
            targetLanguage: target,
            pronunciation: pronunciation,
            dictionaryEntries: [],
            providerName: L("必应")
        ))
    }

    // MARK: - Google Free

    static func parseGoogleTranslateTResponse(
        _ data: Data,
        source: TranslationLanguage,
        target: TranslationLanguage,
        originalText: String
    ) throws -> TranslationResult {
        let json = try JSONSerialization.jsonObject(with: data)
        guard let array = json as? [Any], !array.isEmpty else {
            throw TranslationError.unexpectedResponse
        }

        var translatedParts: [String] = []
        var detected: TranslationLanguage?

        if array.first is String, array.allSatisfy({ $0 is String }) {
            for case let piece as String in array where !piece.isEmpty {
                translatedParts.append(piece)
            }
        } else {
            for entry in array {
                if let pair = entry as? [Any] {
                    if let segment = pair.first as? String, !segment.isEmpty {
                        translatedParts.append(segment)
                    }
                    if detected == nil, pair.count > 1, let code = pair[1] as? String {
                        detected = TranslationLanguage.parseAlias(code)
                    }
                } else if let segment = entry as? String, !segment.isEmpty {
                    translatedParts.append(segment)
                }
            }
        }

        guard let translated = translatedParts.joined().trimmedNonEmpty else {
            throw TranslationError.unexpectedResponse
        }
        if detected == nil, source != .auto {
            detected = source
        }

        return TranslationResult(
            sourceText: originalText,
            translatedText: translated,
            detectedSource: detected,
            targetLanguage: target,
            pronunciation: nil,
            dictionaryEntries: [],
            providerName: "Google"
        )
    }

    static func parseGoogleSingleResponse(
        _ data: Data,
        source: TranslationLanguage,
        target: TranslationLanguage,
        originalText: String
    ) throws -> TranslationResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = root.first as? [Any] else {
            throw TranslationError.unexpectedResponse
        }

        var translatedParts: [String] = []
        var pronunciationParts: [String] = []
        for entry in sentences {
            guard let pair = entry as? [Any] else { continue }
            if let segment = pair.first as? String, !segment.isEmpty {
                translatedParts.append(segment)
            }
            if pair.count >= 4, let phonetic = pair[3] as? String, !phonetic.isEmpty {
                pronunciationParts.append(phonetic)
            } else if pair.count >= 3, let phonetic = pair[2] as? String, !phonetic.isEmpty {
                pronunciationParts.append(phonetic)
            }
        }

        guard let translated = translatedParts.joined().trimmedNonEmpty else {
            throw TranslationError.unexpectedResponse
        }

        var detected: TranslationLanguage?
        if root.count > 2, let detectedCode = root[2] as? String {
            detected = TranslationLanguage.parseAlias(detectedCode)
        }
        if detected == nil, source != .auto {
            detected = source
        }

        var dictEntries: [TranslationDictEntry] = []
        if root.count > 1, let dictArray = root[1] as? [Any] {
            for item in dictArray {
                guard let group = item as? [Any],
                      let pos = group.first as? String,
                      group.count > 1,
                      let words = group[1] as? [String],
                      !words.isEmpty else { continue }
                dictEntries.append(TranslationDictEntry(partOfSpeech: pos, terms: Array(words.prefix(6))))
            }
        }

        let phonetic = pronunciationParts.first(where: {
            $0.lowercased() != originalText.lowercased() && $0.lowercased() != translated.lowercased()
        })

        return TranslationResult(
            sourceText: originalText,
            translatedText: translated,
            detectedSource: detected,
            targetLanguage: target,
            pronunciation: phonetic,
            dictionaryEntries: dictEntries,
            providerName: "Google"
        )
    }

    // MARK: - MyMemory

    static func parseMyMemoryResponse(
        _ data: Data,
        source: TranslationLanguage,
        target: TranslationLanguage,
        originalText: String
    ) throws -> TranslationResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationError.unexpectedResponse
        }
        if let quotaFinished = root["quotaFinished"] as? Bool, quotaFinished {
            throw TranslationError.serviceError(L("MyMemory 免费额度已达上限"))
        }
        let status = (root["responseStatus"] as? Int) ?? Int((root["responseStatus"] as? String) ?? "")
        if let status, status != 200 {
            let detail = (root["responseDetails"] as? String)?.trimmedNonEmpty
                ?? L("MyMemory 返回错误（HTTP %ld）", status)
            throw TranslationError.serviceError(detail)
        }
        guard let responseData = root["responseData"] as? [String: Any],
              let translated = (responseData["translatedText"] as? String)?.trimmedNonEmpty else {
            throw TranslationError.unexpectedResponse
        }
        return TranslationResult(
            sourceText: originalText,
            translatedText: translated,
            detectedSource: source == .auto ? TranslationLanguage.detectScriptLanguage(in: originalText) : source,
            targetLanguage: target,
            pronunciation: nil,
            dictionaryEntries: [],
            providerName: "MyMemory"
        )
    }

    // MARK: - Baidu Translate

    static func parseBaiduResponse(
        _ data: Data,
        source: TranslationLanguage,
        target: TranslationLanguage,
        originalText: String
    ) throws -> BaiduParseOutcome {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationError.unexpectedResponse
        }

        if let rawCode = root["error_code"] {
            let code = String(describing: rawCode)
            if code != "52000" {
                switch code {
                case "54003":
                    return .rateLimited
                case "52003":
                    throw TranslationError.serviceError(L("百度翻译未授权，请检查 APP ID、密钥及是否已开通通用文本翻译"))
                case "54001":
                    throw TranslationError.serviceError(L("百度翻译签名验证失败，请检查密钥是否正确"))
                case "54004":
                    throw TranslationError.serviceError(L("百度翻译账户余额或免费额度不足"))
                case "54005":
                    throw TranslationError.serviceError(L("百度翻译长文本请求过于频繁，请稍后再试"))
                case "58000":
                    throw TranslationError.serviceError(L("百度翻译拒绝当前 IP 访问，请在百度控制台检查 IP 白名单"))
                case "58001":
                    throw TranslationError.serviceError(L("百度翻译暂不支持当前语种方向"))
                default:
                    let msg = (root["error_msg"] as? String)?.trimmedNonEmpty
                        ?? L("百度翻译返回错误（%@）", code)
                    throw TranslationError.serviceError(msg)
                }
            }
        }

        guard let items = root["trans_result"] as? [[String: Any]], !items.isEmpty else {
            throw TranslationError.unexpectedResponse
        }
        let segments = items.compactMap { $0["dst"] as? String }
        guard let translated = segments.joined(separator: "\n").trimmedNonEmpty else {
            throw TranslationError.unexpectedResponse
        }
        let detected = (root["from"] as? String).flatMap(TranslationLanguage.parseAlias)
            ?? (source == .auto ? nil : source)

        return .success(TranslationResult(
            sourceText: originalText,
            translatedText: translated,
            detectedSource: detected,
            targetLanguage: target,
            pronunciation: nil,
            dictionaryEntries: [],
            providerName: L("百度")
        ))
    }

    // MARK: - Tencent Cloud TMT

    static func parseTencentResponse(
        _ data: Data,
        source: TranslationLanguage,
        target: TranslationLanguage,
        originalText: String
    ) throws -> TranslationResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["Response"] as? [String: Any] else {
            throw TranslationError.unexpectedResponse
        }

        if let error = response["Error"] as? [String: Any] {
            let code = (error["Code"] as? String) ?? ""
            let message = (error["Message"] as? String)?.trimmedNonEmpty
            if code.hasPrefix("AuthFailure.") {
                throw TranslationError.serviceError(L("腾讯翻译鉴权失败，请检查 SecretId 与 SecretKey"))
            }
            if code == "FailedOperation.NoFreeAmount" || code == "ResourceInsufficient" {
                throw TranslationError.serviceError(L("腾讯翻译免费额度已用完，请检查账户余额或资源包"))
            }
            if code.contains("LimitExceeded") {
                throw TranslationError.serviceError(L("腾讯翻译请求过于频繁，请稍后再试"))
            }
            if code.contains("UnsupportedLanguage") || code.contains("UnsupportedOperation") {
                throw TranslationError.serviceError(L("腾讯翻译暂不支持当前语种方向"))
            }
            throw TranslationError.serviceError(message ?? (code.isEmpty ? L("未能解析翻译服务返回的数据") : code))
        }

        guard let translated = (response["TargetText"] as? String)?.trimmedNonEmpty else {
            throw TranslationError.unexpectedResponse
        }
        let detected = (response["Source"] as? String).flatMap(TranslationLanguage.parseAlias)
            ?? (source == .auto ? nil : source)

        return TranslationResult(
            sourceText: originalText,
            translatedText: translated,
            detectedSource: detected,
            targetLanguage: target,
            pronunciation: nil,
            dictionaryEntries: [],
            providerName: L("腾讯")
        )
    }

    // MARK: - Youdao Zhiyun

    static func parseYoudaoResponse(
        _ data: Data,
        source: TranslationLanguage,
        target: TranslationLanguage,
        originalText: String
    ) throws -> TranslationResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationError.unexpectedResponse
        }

        if let errorCode = root["errorCode"] as? String, errorCode != "0" {
            switch errorCode {
            case "108":
                throw TranslationError.serviceError(L("有道翻译应用 ID 无效"))
            case "110":
                throw TranslationError.serviceError(L("有道翻译服务未绑定应用，请在有道控制台绑定文本翻译实例"))
            case "202":
                throw TranslationError.serviceError(L("有道翻译签名校验失败，请检查应用密钥"))
            case "401":
                throw TranslationError.serviceError(L("有道翻译账户欠费或余额不足"))
            case "411":
                throw TranslationError.serviceError(L("有道翻译访问频率受限，请稍后再试"))
            default:
                throw TranslationError.serviceError(L("有道翻译返回错误（%@）", errorCode))
            }
        }

        guard let translations = root["translation"] as? [String],
              let translated = translations.joined(separator: "\n").trimmedNonEmpty else {
            throw TranslationError.unexpectedResponse
        }

        var detected: TranslationLanguage?
        if let pair = root["l"] as? String, let srcPart = pair.components(separatedBy: "2").first {
            detected = TranslationLanguage.parseAlias(srcPart)
        }
        if detected == nil, source != .auto {
            detected = source
        }

        var pronunciation: String?
        var dictEntries: [TranslationDictEntry] = []
        if let basic = root["basic"] as? [String: Any] {
            pronunciation = (basic["us-phonetic"] as? String)?.trimmedNonEmpty
                ?? (basic["uk-phonetic"] as? String)?.trimmedNonEmpty
                ?? (basic["phonetic"] as? String)?.trimmedNonEmpty
            if let explains = basic["explains"] as? [String], !explains.isEmpty {
                dictEntries = parseYoudaoExplains(explains)
            }
        }

        return TranslationResult(
            sourceText: originalText,
            translatedText: translated,
            detectedSource: detected,
            targetLanguage: target,
            pronunciation: pronunciation,
            dictionaryEntries: dictEntries,
            providerName: L("有道")
        )
    }

    private static func parseYoudaoExplains(_ explains: [String]) -> [TranslationDictEntry] {
        var entries: [TranslationDictEntry] = []
        for raw in explains.prefix(6) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let dotSpace = trimmed.range(of: ". "),
               trimmed.distance(from: trimmed.startIndex, to: dotSpace.lowerBound) <= 8 {
                let pos = String(trimmed[..<dotSpace.upperBound]).trimmingCharacters(in: .whitespaces)
                let meaning = String(trimmed[dotSpace.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !meaning.isEmpty {
                    entries.append(TranslationDictEntry(partOfSpeech: pos, terms: [meaning]))
                    continue
                }
            }
            entries.append(TranslationDictEntry(partOfSpeech: L("释义"), terms: [trimmed]))
        }
        return entries
    }

    // MARK: - Aliyun Machine Translation

    static func parseAliyunResponse(
        _ data: Data,
        source: TranslationLanguage,
        target: TranslationLanguage,
        originalText: String
    ) throws -> TranslationResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationError.unexpectedResponse
        }

        let codeString: String?
        if let s = root["Code"] as? String {
            codeString = s
        } else if let n = root["Code"] as? Int {
            codeString = String(n)
        } else {
            codeString = nil
        }

        if let codeString, codeString != "200" {
            let message = (root["Message"] as? String)?.trimmedNonEmpty
                ?? L("阿里翻译返回错误（%@）", codeString)
            throw TranslationError.serviceError(message)
        }

        guard let dataObj = root["Data"] as? [String: Any],
              let translated = (dataObj["Translated"] as? String)?.trimmedNonEmpty else {
            throw TranslationError.unexpectedResponse
        }

        let detected = (dataObj["DetectedLanguage"] as? String).flatMap(TranslationLanguage.parseAlias)
            ?? (source == .auto ? nil : source)

        return TranslationResult(
            sourceText: originalText,
            translatedText: translated,
            detectedSource: detected,
            targetLanguage: target,
            pronunciation: nil,
            dictionaryEntries: [],
            providerName: L("阿里")
        )
    }

    // MARK: - Caiyun LingoCloud

    static func parseCaiyunResponse(
        _ data: Data,
        source: TranslationLanguage,
        target: TranslationLanguage,
        originalText: String
    ) throws -> TranslationResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationError.unexpectedResponse
        }

        if let message = (root["message"] as? String)?.trimmedNonEmpty, root["target"] == nil {
            throw TranslationError.serviceError(message)
        }

        let translated: String?
        if let list = root["target"] as? [String] {
            translated = list.joined(separator: "\n").trimmedNonEmpty
        } else if let single = root["target"] as? String {
            translated = single.trimmedNonEmpty
        } else {
            translated = nil
        }

        guard let translated else {
            if let message = (root["message"] as? String)?.trimmedNonEmpty {
                throw TranslationError.serviceError(message)
            }
            throw TranslationError.unexpectedResponse
        }

        return TranslationResult(
            sourceText: originalText,
            translatedText: translated,
            detectedSource: source == .auto ? TranslationLanguage.detectScriptLanguage(in: originalText) : source,
            targetLanguage: target,
            pronunciation: nil,
            dictionaryEntries: [],
            providerName: L("彩云")
        )
    }

    // MARK: - DeepL (Official & DeepLX)

    static func parseDeepLResponse(
        _ data: Data,
        source: TranslationLanguage,
        target: TranslationLanguage,
        originalText: String
    ) throws -> TranslationResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationError.unexpectedResponse
        }

        if let translations = root["translations"] as? [[String: Any]],
           let first = translations.first,
           let translated = (first["text"] as? String)?.trimmedNonEmpty {
            let detected = (first["detected_source_language"] as? String).flatMap(TranslationLanguage.parseAlias)
                ?? (source == .auto ? nil : source)
            return TranslationResult(
                sourceText: originalText,
                translatedText: translated,
                detectedSource: detected,
                targetLanguage: target,
                pronunciation: nil,
                dictionaryEntries: [],
                providerName: "DeepL"
            )
        }

        if let deeplxText = (root["data"] as? String)?.trimmedNonEmpty,
           (root["code"] as? Int ?? 200) == 200 {
            let detected = (root["source_lang"] as? String).flatMap(TranslationLanguage.parseAlias)
                ?? (source == .auto ? nil : source)
            return TranslationResult(
                sourceText: originalText,
                translatedText: deeplxText,
                detectedSource: detected,
                targetLanguage: target,
                pronunciation: nil,
                dictionaryEntries: [],
                providerName: "DeepL"
            )
        }

        if let message = (root["message"] as? String)?.trimmedNonEmpty {
            throw TranslationError.serviceError(message)
        }
        throw TranslationError.unexpectedResponse
    }

    // MARK: - OpenAI Compatible

    static func parseOpenAIResponse(
        _ data: Data,
        source: TranslationLanguage,
        target: TranslationLanguage,
        originalText: String,
        modelName: String
    ) throws -> TranslationResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationError.unexpectedResponse
        }
        if let err = root["error"] as? [String: Any],
           let message = (err["message"] as? String)?.trimmedNonEmpty {
            throw TranslationError.serviceError(message)
        }
        guard let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = (message["content"] as? String)?.trimmedNonEmpty else {
            throw TranslationError.unexpectedResponse
        }

        return TranslationResult(
            sourceText: originalText,
            translatedText: content,
            detectedSource: source == .auto ? TranslationLanguage.detectScriptLanguage(in: originalText) : source,
            targetLanguage: target,
            pronunciation: nil,
            dictionaryEntries: [],
            providerName: modelName
        )
    }
}

private extension String {
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
