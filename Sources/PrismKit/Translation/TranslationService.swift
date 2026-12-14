// SPDX-License-Identifier: MIT

import Foundation

enum TranslationError: LocalizedError, Equatable {
    case emptyText
    case missingAPIKey(String)
    case invalidEndpoint
    case network(String)
    case unexpectedResponse

    var errorDescription: String? {
        switch self {
        case .emptyText:
            L("请输入要翻译的内容")
        case .missingAPIKey(let provider):
            L("请先在设置中填写 %@ API Key", provider)
        case .invalidEndpoint:
            L("接口地址格式无效，请检查翻译设置")
        case .network(let detail):
            L("翻译请求失败：%@", detail)
        case .unexpectedResponse:
            L("未能解析翻译服务返回的数据")
        }
    }
}

/// 异步翻译服务，支持内置免 Key（Google + Bing 自动回退）、OpenAI 兼容接口与 DeepL，并带内存结果缓存。
actor TranslationService {
    static let shared = TranslationService()

    private struct CacheKey: Hashable {
        let provider: TranslationProviderKind
        let source: TranslationLanguage
        let target: TranslationLanguage
        let text: String
        let model: String
    }

    private struct CacheEntry {
        let result: TranslationResult
        let timestamp: Date
    }

    private var cache: [CacheKey: CacheEntry] = [:]
    private let maxCacheEntries = 200
    private var bingToken: (value: String, expiresAt: Date)?

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    /// 检查是否已有内存缓存，用于搜索框零延迟展示。
    func cachedResult(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        config: TranslationConfig
    ) -> TranslationResult? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = CacheKey(
            provider: config.provider,
            source: source,
            target: target,
            text: trimmed,
            model: config.provider == .openAI ? config.openAIModel : ""
        )
        return cache[key]?.result
    }

    func clearCache() {
        cache.removeAll()
        bingToken = nil
    }

    func translate(
        text: String,
        source: TranslationLanguage = .auto,
        target: TranslationLanguage? = nil,
        config: TranslationConfig
    ) async throws -> TranslationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TranslationError.emptyText }

        let resolvedTarget = (target == nil || target == .auto)
            ? TranslationLanguage.resolveTarget(
                for: trimmed,
                preferred: config.defaultTargetLanguage,
                secondary: config.secondaryTargetLanguage
            )
            : target!

        let cacheKey = CacheKey(
            provider: config.provider,
            source: source,
            target: resolvedTarget,
            text: trimmed,
            model: config.provider == .openAI ? config.openAIModel : ""
        )
        if let hit = cache[cacheKey] {
            return hit.result
        }

        let result: TranslationResult
        switch config.provider {
        case .builtIn:
            do {
                result = try await translateWithGoogle(text: trimmed, source: source, target: resolvedTarget)
            } catch {
                if Task.isCancelled { throw error }
                Log.translation.notice("Google 翻译失败，尝试回退到必应：\(error.localizedDescription, privacy: .public)")
                result = try await translateWithBing(text: trimmed, source: source, target: resolvedTarget)
            }
        case .bing:
            do {
                result = try await translateWithBing(text: trimmed, source: source, target: resolvedTarget)
            } catch {
                if Task.isCancelled { throw error }
                Log.translation.notice("必应翻译失败，尝试回退到 Google：\(error.localizedDescription, privacy: .public)")
                result = try await translateWithGoogle(text: trimmed, source: source, target: resolvedTarget)
            }
        case .openAI:
            result = try await translateWithOpenAI(text: trimmed, source: source, target: resolvedTarget, config: config)
        case .deepL:
            result = try await translateWithDeepL(text: trimmed, source: source, target: resolvedTarget, config: config)
        }

        storeCache(result, for: cacheKey)
        return result
    }

    private func storeCache(_ result: TranslationResult, for key: CacheKey) {
        if cache.count >= maxCacheEntries {
            let oldest = cache.sorted { $0.value.timestamp < $1.value.timestamp }.prefix(maxCacheEntries / 4)
            for item in oldest {
                cache.removeValue(forKey: item.key)
            }
        }
        cache[key] = CacheEntry(result: result, timestamp: Date())
    }

    // MARK: - Google Translate (Free gtx endpoint)

    private func translateWithGoogle(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage
    ) async throws -> TranslationResult {
        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: source.googleCode),
            URLQueryItem(name: "tl", value: target.googleCode),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "dt", value: "bd"),
            URLQueryItem(name: "dt", value: "rm"),
            URLQueryItem(name: "q", value: text),
        ]
        guard let url = components?.url else { throw TranslationError.invalidEndpoint }

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")

        let data = try await perform(request)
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

        let translated = translatedParts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !translated.isEmpty else { throw TranslationError.unexpectedResponse }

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

        let phonetic = pronunciationParts.first(where: { $0.lowercased() != text.lowercased() && $0.lowercased() != translated.lowercased() })
        return TranslationResult(
            sourceText: text,
            translatedText: translated,
            detectedSource: detected,
            targetLanguage: target,
            pronunciation: phonetic,
            dictionaryEntries: dictEntries,
            providerName: "Google"
        )
    }

    // MARK: - Bing / Microsoft Edge Translator (Free auth token)

    private func fetchBingToken() async throws -> String {
        if let existing = bingToken, existing.expiresAt > Date().addingTimeInterval(30) {
            return existing.value
        }
        guard let url = URL(string: "https://edge.microsoft.com/translate/auth") else {
            throw TranslationError.invalidEndpoint
        }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
        let data = try await perform(request)
        guard let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            throw TranslationError.unexpectedResponse
        }
        bingToken = (token, Date().addingTimeInterval(540))
        return token
    }

    private func translateWithBing(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage
    ) async throws -> TranslationResult {
        let token = try await fetchBingToken()
        var components = URLComponents(string: "https://api-edge.cognitive.microsofttranslator.com/translate")
        var items = [
            URLQueryItem(name: "api-version", value: "3.0"),
            URLQueryItem(name: "to", value: target.bingCode),
        ]
        if source != .auto {
            items.append(URLQueryItem(name: "from", value: source.bingCode))
        }
        components?.queryItems = items
        guard let url = components?.url else { throw TranslationError.invalidEndpoint }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [["Text": text]])

        let data = try await perform(request)
        guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let first = array.first,
              let translations = first["translations"] as? [[String: Any]],
              let translated = translations.first?["text"] as? String,
              !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranslationError.unexpectedResponse
        }

        var detected: TranslationLanguage?
        if let detectedObj = first["detectedLanguage"] as? [String: Any],
           let langCode = detectedObj["language"] as? String {
            detected = TranslationLanguage.parseAlias(langCode)
        } else if source != .auto {
            detected = source
        }

        return TranslationResult(
            sourceText: text,
            translatedText: translated.trimmingCharacters(in: .whitespacesAndNewlines),
            detectedSource: detected,
            targetLanguage: target,
            pronunciation: nil,
            dictionaryEntries: [],
            providerName: L("必应")
        )
    }

    // MARK: - OpenAI Compatible LLM

    private func translateWithOpenAI(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        config: TranslationConfig
    ) async throws -> TranslationResult {
        let apiKey = config.openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = config.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let isLocal = base.contains("localhost") || base.contains("127.0.0.1")
        if apiKey.isEmpty && !isLocal {
            throw TranslationError.missingAPIKey("OpenAI")
        }
        let endpointString = base.hasSuffix("/chat/completions") ? base : "\(base)/chat/completions"
        guard let url = URL(string: endpointString), url.scheme == "https" || url.scheme == "http" else {
            throw TranslationError.invalidEndpoint
        }
        let model = config.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = model.isEmpty ? "gpt-4o-mini" : model
        let sourceHint = source == .auto ? "the source language" : source.promptName
        let systemPrompt = "You are a concise, accurate translator. Translate the user's text from \(sourceHint) into \(target.promptName). Return ONLY the translated text without explanations, quotes, or markdown wrappers."

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let payload: [String: Any] = [
            "model": resolvedModel,
            "temperature": 0.2,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": text],
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data = try await perform(request)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw TranslationError.unexpectedResponse
        }
        let translated = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !translated.isEmpty else { throw TranslationError.unexpectedResponse }

        return TranslationResult(
            sourceText: text,
            translatedText: translated,
            detectedSource: source == .auto ? TranslationLanguage.detectScriptLanguage(in: text) : source,
            targetLanguage: target,
            pronunciation: nil,
            dictionaryEntries: [],
            providerName: resolvedModel
        )
    }

    // MARK: - DeepL API

    private func translateWithDeepL(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        config: TranslationConfig
    ) async throws -> TranslationResult {
        let apiKey = config.deepLAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw TranslationError.missingAPIKey("DeepL")
        }
        let host = config.deepLUseFreeAPI ? "https://api-free.deepl.com/v2/translate" : "https://api.deepl.com/v2/translate"
        guard let url = URL(string: host) else { throw TranslationError.invalidEndpoint }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("DeepL-Auth-Key \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = [
            "text": [text],
            "target_lang": target.deepLTargetCode,
        ]
        if let src = source.deepLSourceCode {
            body["source_lang"] = src
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data = try await perform(request)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let translations = root["translations"] as? [[String: Any]],
              let first = translations.first,
              let translated = first["text"] as? String,
              !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranslationError.unexpectedResponse
        }
        let detected = (first["detected_source_language"] as? String).flatMap(TranslationLanguage.parseAlias)
            ?? (source == .auto ? nil : source)

        return TranslationResult(
            sourceText: text,
            translatedText: translated.trimmingCharacters(in: .whitespacesAndNewlines),
            detectedSource: detected,
            targetLanguage: target,
            pronunciation: nil,
            dictionaryEntries: [],
            providerName: "DeepL"
        )
    }

    // MARK: - HTTP Helper

    private func perform(_ request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw TranslationError.network("HTTP \(http.statusCode)")
            }
            return data
        } catch let err as TranslationError {
            throw err
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TranslationError.network(error.localizedDescription)
        }
    }
}
