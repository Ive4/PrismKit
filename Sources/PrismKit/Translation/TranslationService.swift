// SPDX-License-Identifier: MIT

import Foundation

enum TranslationError: LocalizedError, Equatable {
    case emptyText
    case missingCredentials(provider: String, fields: String)
    case unsupportedLanguage(provider: String, detail: String)
    case invalidEndpoint
    case network(String)
    case serviceError(String)
    case unexpectedResponse

    var isConfigurationError: Bool {
        switch self {
        case .missingCredentials, .invalidEndpoint:
            true
        case .emptyText, .unsupportedLanguage, .network, .serviceError, .unexpectedResponse:
            false
        }
    }

    var errorDescription: String? {
        switch self {
        case .emptyText:
            L("请输入要翻译的内容")
        case .missingCredentials(let provider, let fields):
            L("请先在设置中填写%@（%@）", provider, fields)
        case .unsupportedLanguage(_, let detail):
            detail
        case .invalidEndpoint:
            L("接口地址格式无效，请检查翻译设置")
        case .network(let detail):
            L("翻译请求失败：%@", detail)
        case .serviceError(let message):
            message
        case .unexpectedResponse:
            L("未能解析翻译服务返回的数据")
        }
    }
}

/// 异步翻译服务，支持内置免配置多源自动回退与百度、腾讯、有道、阿里、彩云、DeepL、OpenAI 兼容接口。
actor TranslationService {
    static let shared = TranslationService()

    private struct CacheKey: Hashable {
        let provider: TranslationProviderKind
        let source: TranslationLanguage
        let target: TranslationLanguage
        let text: String
        let fingerprint: String
    }

    private struct CacheEntry {
        let result: TranslationResult
        let timestamp: Date
    }

    private static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private var cache: [CacheKey: CacheEntry] = [:]
    private let maxCacheEntries = 200
    private var bingSession: BingWebSession?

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
            fingerprint: config.cacheFingerprint
        )
        return cache[key]?.result
    }

    func clearCache() {
        cache.removeAll()
        bingSession = nil
    }

    func translate(
        text: String,
        source: TranslationLanguage = .auto,
        target: TranslationLanguage? = nil,
        config: TranslationConfig,
        bypassCache: Bool = false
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
            fingerprint: config.cacheFingerprint
        )
        if !bypassCache, let hit = cache[cacheKey] {
            return hit.result
        }

        let result: TranslationResult
        switch config.provider {
        case .builtIn:
            result = try await translateWithBuiltIn(text: trimmed, source: source, target: resolvedTarget)
        case .bing:
            result = try await translateWithBingWeb(text: trimmed, source: source, target: resolvedTarget, timeout: 9)
        case .google:
            result = try await translateWithGoogleFree(text: trimmed, source: source, target: resolvedTarget, timeout: 8)
        case .baidu:
            result = try await translateWithBaidu(text: trimmed, source: source, target: resolvedTarget, config: config)
        case .tencent:
            result = try await translateWithTencent(text: trimmed, source: source, target: resolvedTarget, config: config)
        case .youdao:
            result = try await translateWithYoudao(text: trimmed, source: source, target: resolvedTarget, config: config)
        case .aliyun:
            result = try await translateWithAliyun(text: trimmed, source: source, target: resolvedTarget, config: config)
        case .caiyun:
            result = try await translateWithCaiyun(text: trimmed, source: source, target: resolvedTarget, config: config)
        case .deepL:
            result = try await translateWithDeepL(text: trimmed, source: source, target: resolvedTarget, config: config)
        case .openAI:
            result = try await translateWithOpenAI(text: trimmed, source: source, target: resolvedTarget, config: config)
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

    // MARK: - Built-in Fallback Chain (Bing Web -> Google Free -> MyMemory)

    private func translateWithBuiltIn(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage
    ) async throws -> TranslationResult {
        do {
            return try await translateWithBingWeb(text: text, source: source, target: target, timeout: 6)
        } catch {
            if Task.isCancelled || error is CancellationError { throw error }
            Log.translation.notice("内置必应翻译失败，回退至 Google：\(error.localizedDescription, privacy: .public)")
        }

        do {
            return try await translateWithGoogleFree(text: text, source: source, target: target, timeout: 6)
        } catch {
            if Task.isCancelled || error is CancellationError { throw error }
            guard text.count <= 500 else { throw error }
            Log.translation.notice("内置 Google 翻译失败，回退至 MyMemory：\(error.localizedDescription, privacy: .public)")
            return try await translateWithMyMemory(text: text, source: source, target: target, timeout: 6)
        }
    }

    // MARK: - Bing Web Translator (Free)

    private func fetchBingSession(forceRefresh: Bool, timeout: TimeInterval) async throws -> BingWebSession {
        if !forceRefresh, let existing = bingSession, existing.expiresAt > Date() {
            return existing
        }

        let candidateURLs = [
            "https://www.bing.com/translator",
            "https://cn.bing.com/translator",
        ]
        var lastError: Error = TranslationError.unexpectedResponse

        for rawURL in candidateURLs {
            if Task.isCancelled { throw CancellationError() }
            guard let url = URL(string: rawURL) else { continue }
            var request = URLRequest(url: url)
            request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

            do {
                let (data, _, finalURL) = try await performWithResponseURL(request, timeout: timeout, allowErrorBody: false)
                guard let html = String(data: data, encoding: .utf8),
                      let host = finalURL?.host ?? url.host,
                      let parsed = TranslationParsers.parseBingTranslatorPage(html: html, host: host) else {
                    lastError = TranslationError.unexpectedResponse
                    continue
                }
                bingSession = parsed
                return parsed
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    private func translateWithBingWeb(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        timeout: TimeInterval
    ) async throws -> TranslationResult {
        let chunks = TranslationParsers.splitTextForChunking(text, maxLength: 900)
        var translatedChunks: [String] = []
        var detected: TranslationLanguage?
        var pronunciation: String?

        for chunk in chunks {
            let res = try await performBingChunk(chunk: chunk, source: source, target: target, timeout: timeout)
            translatedChunks.append(res.translatedText)
            if detected == nil { detected = res.detectedSource }
            if chunks.count == 1 { pronunciation = res.pronunciation }
        }

        let joined = translatedChunks.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { throw TranslationError.unexpectedResponse }
        return TranslationResult(
            sourceText: text,
            translatedText: joined,
            detectedSource: detected ?? (source == .auto ? nil : source),
            targetLanguage: target,
            pronunciation: pronunciation,
            dictionaryEntries: [],
            providerName: L("必应")
        )
    }

    private func performBingChunk(
        chunk: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        timeout: TimeInterval
    ) async throws -> TranslationResult {
        for attempt in 0..<2 {
            var sessionInfo = try await fetchBingSession(forceRefresh: attempt > 0, timeout: timeout)
            let counter = sessionInfo.counter
            sessionInfo.counter += 1
            bingSession = sessionInfo

            var components = URLComponents(string: "https://\(sessionInfo.host)/ttranslatev3")
            components?.queryItems = [
                URLQueryItem(name: "isVertical", value: "1"),
                URLQueryItem(name: "IG", value: sessionInfo.ig),
                URLQueryItem(name: "IID", value: "\(sessionInfo.iid).\(counter)"),
            ]
            guard let url = components?.url else { throw TranslationError.invalidEndpoint }

            let fromLang = source == .auto ? "auto-detect" : source.bingCode
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://\(sessionInfo.host)/translator", forHTTPHeaderField: "Referer")
            request.setValue("https://\(sessionInfo.host)", forHTTPHeaderField: "Origin")
            request.httpBody = TranslationCrypto.formURLEncoded([
                ("fromLang", fromLang),
                ("text", chunk),
                ("to", target.bingCode),
                ("token", sessionInfo.token),
                ("key", sessionInfo.key),
            ])

            let (data, statusCode, _) = try await performWithResponseURL(request, timeout: timeout, allowErrorBody: true)
            if statusCode == 401 || statusCode == 403 {
                bingSession = nil
                if attempt == 0 { continue }
                throw TranslationError.network("HTTP \(statusCode)")
            }

            do {
                let outcome = try parseResponse(data: data, statusCode: statusCode) {
                    try TranslationParsers.parseBingResponse($0, source: source, target: target, originalText: chunk)
                }
                switch outcome {
                case .success(let result):
                    return result
                case .sessionExpired:
                    bingSession = nil
                    if attempt == 0 { continue }
                    throw TranslationError.unexpectedResponse
                }
            }
        }
        throw TranslationError.unexpectedResponse
    }

    // MARK: - Google Translate (Multi-endpoint Free)

    private func translateWithGoogleFree(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        timeout: TimeInterval
    ) async throws -> TranslationResult {
        let tEndpoints = [
            "https://clients5.google.com/translate_a/t",
            "https://translate.googleapis.com/translate_a/t",
        ]
        var lastError: Error = TranslationError.unexpectedResponse

        for endpoint in tEndpoints {
            if Task.isCancelled { throw CancellationError() }
            var components = URLComponents(string: endpoint)
            components?.queryItems = [
                URLQueryItem(name: "client", value: "dict-chrome-ex"),
                URLQueryItem(name: "sl", value: source.googleCode),
                URLQueryItem(name: "tl", value: target.googleCode),
            ]
            guard let url = components?.url else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
            request.httpBody = TranslationCrypto.formURLEncoded([("q", text)])

            do {
                let (data, _, _) = try await performWithResponseURL(request, timeout: timeout, allowErrorBody: false)
                return try TranslationParsers.parseGoogleTranslateTResponse(
                    data,
                    source: source,
                    target: target,
                    originalText: text
                )
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                lastError = error
            }
        }

        // gtx 端点额外返回音标与词典释义（短文本兜底）
        if text.count <= 1500 {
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
            if let url = components?.url {
                var request = URLRequest(url: url)
                request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
                do {
                    let (data, _, _) = try await performWithResponseURL(request, timeout: timeout, allowErrorBody: false)
                    return try TranslationParsers.parseGoogleSingleResponse(
                        data,
                        source: source,
                        target: target,
                        originalText: text
                    )
                } catch {
                    if error is CancellationError || Task.isCancelled { throw error }
                    lastError = error
                }
            }
        }

        throw lastError
    }

    // MARK: - MyMemory (Last-resort Built-in Fallback)

    private func translateWithMyMemory(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        timeout: TimeInterval
    ) async throws -> TranslationResult {
        let inferredSource = source == .auto
            ? (TranslationLanguage.detectScriptLanguage(in: text) ?? (target == .en ? .zhCN : .en))
            : source
        let resolvedSource = inferredSource == target ? (target == .en ? .zhCN : .en) : inferredSource

        var components = URLComponents(string: "https://api.mymemory.translated.net/get")
        components?.queryItems = [
            URLQueryItem(name: "q", value: text),
            URLQueryItem(name: "langpair", value: "\(resolvedSource.googleCode)|\(target.googleCode)"),
        ]
        guard let url = components?.url else { throw TranslationError.invalidEndpoint }
        let request = URLRequest(url: url)
        return try await performJSONRequest(request, timeout: timeout) {
            try TranslationParsers.parseMyMemoryResponse($0, source: resolvedSource, target: target, originalText: text)
        }
    }

    // MARK: - 百度翻译 API

    private func translateWithBaidu(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        config: TranslationConfig
    ) async throws -> TranslationResult {
        let appID = config.baiduAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretKey = config.baiduSecretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appID.isEmpty, !secretKey.isEmpty else {
            throw TranslationError.missingCredentials(provider: L("百度翻译"), fields: L("APP ID 和密钥"))
        }
        guard let url = URL(string: "https://fanyi-api.baidu.com/api/trans/vip/translate") else {
            throw TranslationError.invalidEndpoint
        }

        for attempt in 0..<2 {
            let salt = String(Int.random(in: 100_000_000...999_999_999))
            let sign = TranslationCrypto.baiduSign(appID: appID, query: text, salt: salt, secretKey: secretKey)
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = TranslationCrypto.formURLEncoded([
                ("q", text),
                ("from", source.baiduCode),
                ("to", target.baiduCode),
                ("appid", appID),
                ("salt", salt),
                ("sign", sign),
            ])

            let outcome = try await performJSONRequest(request) {
                try TranslationParsers.parseBaiduResponse($0, source: source, target: target, originalText: text)
            }
            switch outcome {
            case .success(let result):
                return result
            case .rateLimited:
                if attempt == 0 {
                    try await Task.sleep(nanoseconds: 1_100_000_000)
                    continue
                }
                throw TranslationError.serviceError(L("百度翻译请求过于频繁，请稍后再试"))
            }
        }
        throw TranslationError.unexpectedResponse
    }

    // MARK: - 腾讯云机器翻译 TMT

    private func translateWithTencent(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        config: TranslationConfig
    ) async throws -> TranslationResult {
        let secretId = config.tencentSecretId.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretKey = config.tencentSecretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secretId.isEmpty, !secretKey.isEmpty else {
            throw TranslationError.missingCredentials(provider: L("腾讯翻译"), fields: "SecretId / SecretKey")
        }

        let host = "tmt.tencentcloudapi.com"
        let service = "tmt"
        let action = "TextTranslate"
        let version = "2018-03-21"
        let rawRegion = config.tencentRegion.trimmingCharacters(in: .whitespacesAndNewlines)
        let region = rawRegion.isEmpty ? TencentTranslationRegion.beijing.rawValue : rawRegion
        let contentType = "application/json; charset=utf-8"

        guard let url = URL(string: "https://\(host)") else {
            throw TranslationError.invalidEndpoint
        }

        let bodyDict: [String: Any] = [
            "SourceText": text,
            "Source": source.tencentCode,
            "Target": target.tencentCode,
            "ProjectId": 0,
        ]
        let payload = try JSONSerialization.data(withJSONObject: bodyDict, options: [.sortedKeys])
        let timestamp = Int(Date().timeIntervalSince1970)
        let authorization = TranslationCrypto.tencentTC3Authorization(
            secretId: secretId,
            secretKey: secretKey,
            host: host,
            service: service,
            action: action,
            contentType: contentType,
            payload: payload,
            timestamp: timestamp
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(host, forHTTPHeaderField: "Host")
        request.setValue(action, forHTTPHeaderField: "X-TC-Action")
        request.setValue(String(timestamp), forHTTPHeaderField: "X-TC-Timestamp")
        request.setValue(version, forHTTPHeaderField: "X-TC-Version")
        request.setValue(region, forHTTPHeaderField: "X-TC-Region")
        request.httpBody = payload

        return try await performJSONRequest(request) {
            try TranslationParsers.parseTencentResponse($0, source: source, target: target, originalText: text)
        }
    }

    // MARK: - 有道智云翻译 v3

    private func translateWithYoudao(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        config: TranslationConfig
    ) async throws -> TranslationResult {
        let appKey = config.youdaoAppKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let appSecret = config.youdaoAppSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appKey.isEmpty, !appSecret.isEmpty else {
            throw TranslationError.missingCredentials(provider: L("有道翻译"), fields: L("应用 ID 和应用密钥"))
        }
        guard let url = URL(string: "https://openapi.youdao.com/api") else {
            throw TranslationError.invalidEndpoint
        }

        let salt = UUID().uuidString
        let curtime = String(Int(Date().timeIntervalSince1970))
        let sign = TranslationCrypto.youdaoSign(
            appKey: appKey,
            query: text,
            salt: salt,
            curtime: curtime,
            appSecret: appSecret
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = TranslationCrypto.formURLEncoded([
            ("q", text),
            ("from", source.youdaoCode),
            ("to", target.youdaoCode),
            ("appKey", appKey),
            ("salt", salt),
            ("sign", sign),
            ("signType", "v3"),
            ("curtime", curtime),
        ])

        return try await performJSONRequest(request) {
            try TranslationParsers.parseYoudaoResponse($0, source: source, target: target, originalText: text)
        }
    }

    // MARK: - 阿里云机器翻译

    private func translateWithAliyun(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        config: TranslationConfig
    ) async throws -> TranslationResult {
        let accessKeyId = config.aliyunAccessKeyId.trimmingCharacters(in: .whitespacesAndNewlines)
        let accessKeySecret = config.aliyunAccessKeySecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accessKeyId.isEmpty, !accessKeySecret.isEmpty else {
            throw TranslationError.missingCredentials(provider: L("阿里翻译"), fields: "AccessKey ID / Secret")
        }
        guard let url = URL(string: "https://mt.cn-hangzhou.aliyuncs.com/") else {
            throw TranslationError.invalidEndpoint
        }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        let timestamp = formatter.string(from: Date())

        let params: [String: String] = [
            "AccessKeyId": accessKeyId,
            "Action": "TranslateGeneral",
            "Format": "JSON",
            "FormatType": "text",
            "RegionId": "cn-hangzhou",
            "Scene": "general",
            "SignatureMethod": "HMAC-SHA1",
            "SignatureNonce": UUID().uuidString,
            "SignatureVersion": "1.0",
            "SourceLanguage": source.aliyunCode,
            "SourceText": text,
            "TargetLanguage": target.aliyunCode,
            "Timestamp": timestamp,
            "Version": "2018-10-12",
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = TranslationCrypto.aliyunSignedFormBody(
            method: "POST",
            parameters: params,
            accessKeySecret: accessKeySecret
        )

        return try await performJSONRequest(request) {
            try TranslationParsers.parseAliyunResponse($0, source: source, target: target, originalText: text)
        }
    }

    // MARK: - 彩云小译

    private func translateWithCaiyun(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        config: TranslationConfig
    ) async throws -> TranslationResult {
        let token = config.caiyunToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw TranslationError.missingCredentials(provider: L("彩云小译"), fields: "API Token")
        }
        guard let dstCode = target.caiyunCode else {
            throw TranslationError.unsupportedLanguage(
                provider: L("彩云小译"),
                detail: L("彩云小译仅支持简体中文、英语和日语")
            )
        }
        if source != .auto && source.caiyunCode == nil {
            throw TranslationError.unsupportedLanguage(
                provider: L("彩云小译"),
                detail: L("彩云小译仅支持简体中文、英语和日语")
            )
        }
        let srcCode = source.caiyunCode ?? "auto"
        guard let url = URL(string: "https://api.interpreter.caiyunai.com/v1/translator") else {
            throw TranslationError.invalidEndpoint
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("token \(token)", forHTTPHeaderField: "X-Authorization")
        let payload: [String: Any] = [
            "source": [text],
            "trans_type": "\(srcCode)2\(dstCode)",
            "request_id": UUID().uuidString,
            "detect": source == .auto,
            "media": "text",
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        return try await performJSONRequest(request) {
            try TranslationParsers.parseCaiyunResponse($0, source: source, target: target, originalText: text)
        }
    }

    // MARK: - OpenAI Compatible LLM

    private func translateWithOpenAI(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        config: TranslationConfig
    ) async throws -> TranslationResult {
        let apiKey = config.openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = config.openAIBaseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let isLocal = base.contains("localhost") || base.contains("127.0.0.1")
        if apiKey.isEmpty && !isLocal {
            throw TranslationError.missingCredentials(provider: "OpenAI", fields: "API Key")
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

        return try await performJSONRequest(request) {
            try TranslationParsers.parseOpenAIResponse(
                $0,
                source: source,
                target: target,
                originalText: text,
                modelName: resolvedModel
            )
        }
    }

    // MARK: - DeepL API (Official & Custom Endpoint / DeepLX)

    private func translateWithDeepL(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        config: TranslationConfig
    ) async throws -> TranslationResult {
        let custom = config.deepLCustomURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = config.deepLAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let url: URL
        let isDeepLXRoute: Bool
        if !custom.isEmpty {
            guard let parsed = URL(string: custom), parsed.scheme == "https" || parsed.scheme == "http" else {
                throw TranslationError.invalidEndpoint
            }
            url = parsed
            // DeepLX `/translate` 接受字符串 `text`，而官方及代理 `/v2/translate` 接受字符串数组 `[text]`
            isDeepLXRoute = !parsed.path.lowercased().contains("/v2/")
        } else {
            guard !apiKey.isEmpty else {
                throw TranslationError.missingCredentials(provider: "DeepL", fields: "API Key")
            }
            let host = config.deepLUseFreeAPI
                ? "https://api-free.deepl.com/v2/translate"
                : "https://api.deepl.com/v2/translate"
            guard let parsed = URL(string: host) else { throw TranslationError.invalidEndpoint }
            url = parsed
            isDeepLXRoute = false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if !apiKey.isEmpty {
            request.setValue("DeepL-Auth-Key \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = [
            "text": isDeepLXRoute ? text : [text],
            "target_lang": target.deepLTargetCode,
        ]
        if let src = source.deepLSourceCode {
            body["source_lang"] = src
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        return try await performJSONRequest(request) {
            try TranslationParsers.parseDeepLResponse($0, source: source, target: target, originalText: text)
        }
    }

    // MARK: - HTTP Helper

    private func performJSONRequest<T>(
        _ request: URLRequest,
        timeout: TimeInterval? = nil,
        _ parser: (Data) throws -> T
    ) async throws -> T {
        let (data, statusCode, _) = try await performWithResponseURL(request, timeout: timeout, allowErrorBody: true)
        return try parseResponse(data: data, statusCode: statusCode, parser)
    }

    private func parseResponse<T>(
        data: Data,
        statusCode: Int,
        _ parser: (Data) throws -> T
    ) throws -> T {
        do {
            return try parser(data)
        } catch let error as TranslationError {
            if case .unexpectedResponse = error, !(200...299).contains(statusCode) {
                throw TranslationError.network("HTTP \(statusCode)")
            }
            throw error
        } catch {
            if !(200...299).contains(statusCode) {
                throw TranslationError.network("HTTP \(statusCode)")
            }
            throw TranslationError.unexpectedResponse
        }
    }

    // MARK: - HTTP Helper

    private func performWithResponseURL(
        _ request: URLRequest,
        timeout: TimeInterval? = nil,
        allowErrorBody: Bool
    ) async throws -> (Data, Int, URL?) {
        var req = request
        if let timeout {
            req.timeoutInterval = timeout
        }
        do {
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let statusCode = http?.statusCode ?? 200
            if !allowErrorBody && !(200...299).contains(statusCode) {
                throw TranslationError.network("HTTP \(statusCode)")
            }
            return (data, statusCode, response.url)
        } catch let err as TranslationError {
            throw err
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TranslationError.network(error.localizedDescription)
        }
    }
}
