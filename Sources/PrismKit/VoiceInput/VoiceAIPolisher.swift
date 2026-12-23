// SPDX-License-Identifier: MIT

import Foundation

enum VoiceAIPolishError: LocalizedError, Equatable, Sendable {
    case missingEndpointOrModel
    case invalidEndpoint
    case missingAPIKey
    case httpError(Int)
    case emptyOrInvalidResponse

    var errorDescription: String? {
        switch self {
        case .missingEndpointOrModel:
            return L("请先填写润色接口地址与模型名称。")
        case .invalidEndpoint:
            return L("润色接口地址格式无效。")
        case .missingAPIKey:
            return L("非本地润色接口需要先在翻译页填写 API Key。")
        case .httpError(let code):
            return L("润色接口返回错误（HTTP %ld）。", code)
        case .emptyOrInvalidResponse:
            return L("润色接口未返回可用文本。")
        }
    }
}

struct VoiceAIPolishRequestSpec: Equatable, Sendable {
    let url: URL
    let headers: [String: String]
    let body: Data
    let isOllamaNative: Bool
}

typealias VoiceAIPolishFetcher = @Sendable (URLRequest, TimeInterval) async throws -> (Data, Int)

enum VoiceAIPolisher {
    static let defaultFetcher: VoiceAIPolishFetcher = { request, timeout in
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
    }

    static func systemPrompt(for level: VoiceAIPolishLevel) -> String {
        let guidance: String
        switch level {
        case .light:
            guidance = "Fix punctuation, obvious typos, and casing lightly while preserving the speaker's original wording and tone."
        case .standard:
            guidance = "Clean up repetitions, false starts, and awkward phrasing into clear, natural written sentences without changing meaning."
        case .concise:
            guidance = "Tighten verbose dictation into crisp, direct sentences while keeping every key fact and preserving meaning."
        }
        return "You are a voice dictation editor. \(guidance) Always keep the same language as the input text. Output ONLY the edited text with no explanations, quotes, preamble, or markdown fences."
    }

    static func buildRequestSpec(
        text: String,
        config: VoiceInputConfig,
        translationConfig: TranslationConfig
    ) throws -> VoiceAIPolishRequestSpec {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = systemPrompt(for: config.aiPolishLevel)

        let rawEndpoint: String
        let modelID: String
        var apiKey = ""
        var preferOllamaNative = false

        switch config.aiPolishSource {
        case .ollama:
            let configured = config.aiPolishEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            rawEndpoint = configured.isEmpty ? LocalLLMDetector.ollamaBaseURL : configured
            modelID = config.aiPolishModelID.trimmingCharacters(in: .whitespacesAndNewlines)
            preferOllamaNative = true
        case .lmStudio:
            let configured = config.aiPolishEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            rawEndpoint = configured.isEmpty ? LocalLLMDetector.lmStudioBaseURL : configured
            modelID = config.aiPolishModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        case .translationReuse:
            guard translationConfig.provider == .openAI else {
                throw VoiceAIPolishError.missingEndpointOrModel
            }
            rawEndpoint = translationConfig.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            modelID = translationConfig.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
            apiKey = translationConfig.openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if apiKey.isEmpty && !VoiceURLPolicy.isLoopbackURLString(rawEndpoint) {
                throw VoiceAIPolishError.missingAPIKey
            }
        case .manualEndpoint:
            rawEndpoint = config.aiPolishEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            modelID = config.aiPolishModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard !rawEndpoint.isEmpty, !modelID.isEmpty else {
            throw VoiceAIPolishError.missingEndpointOrModel
        }

        let cleanBase = rawEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let lowerBase = cleanBase.lowercased()
        let isOllamaNative: Bool
        let urlString: String

        if lowerBase.hasSuffix("/api/chat") {
            isOllamaNative = true
            urlString = cleanBase
        } else if lowerBase.hasSuffix("/chat/completions") {
            isOllamaNative = false
            urlString = cleanBase
        } else if preferOllamaNative && !lowerBase.hasSuffix("/v1") {
            isOllamaNative = true
            urlString = "\(cleanBase)/api/chat"
        } else {
            isOllamaNative = false
            urlString = "\(cleanBase)/chat/completions"
        }

        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw VoiceAIPolishError.invalidEndpoint
        }

        var headers: [String: String] = ["Content-Type": "application/json"]
        if !apiKey.isEmpty {
            headers["Authorization"] = "Bearer \(apiKey)"
        }

        let payload: [String: Any]
        if isOllamaNative {
            payload = [
                "model": modelID,
                "stream": false,
                "think": false,
                "options": ["temperature": 0.2],
                "messages": [
                    ["role": "system", "content": prompt],
                    ["role": "user", "content": trimmedText],
                ],
            ]
        } else {
            payload = [
                "model": modelID,
                "temperature": 0.2,
                "messages": [
                    ["role": "system", "content": prompt],
                    ["role": "user", "content": trimmedText],
                ],
            ]
        }

        let body = try JSONSerialization.data(withJSONObject: payload)
        return VoiceAIPolishRequestSpec(url: url, headers: headers, body: body, isOllamaNative: isOllamaNative)
    }

    static func parseResponseData(_ data: Data, isOllamaNative: Bool) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if isOllamaNative {
            if let message = root["message"] as? [String: Any],
               let content = message["content"] as? String {
                return content
            }
            return root["response"] as? String
        }
        if let choices = root["choices"] as? [[String: Any]],
           let first = choices.first,
           let message = first["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content
        }
        return nil
    }

    static func sanitizePolishOutput(original: String, polished: String) -> String? {
        var text = polished.replacingOccurrences(
            of: "(?s)<think>.*?</think>",
            with: "",
            options: .regularExpression
        )
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // 剥离模型偶发包裹的外层 markdown 代码块。
        if text.hasPrefix("```") && text.hasSuffix("```") && text.count >= 6 {
            var lines = text.components(separatedBy: .newlines)
            if lines.count >= 2 {
                lines.removeFirst()
                lines.removeLast()
                text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // 若原文未带成对引号但模型包了一层引号，剥离外层引号。
        let origTrimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let quotePairs: [(String, String)] = [("\"", "\""), ("\u{201C}", "\u{201D}"), ("'", "'")]
        for (open, close) in quotePairs {
            if text.hasPrefix(open) && text.hasSuffix(close)
                && !(origTrimmed.hasPrefix(open) && origTrimmed.hasSuffix(close))
                && text.count > open.count + close.count {
                let start = text.index(text.startIndex, offsetBy: open.count)
                let end = text.index(text.endIndex, offsetBy: -close.count)
                text = String(text[start ..< end]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        text = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(text)
        guard !text.isEmpty else { return nil }
        let maxAllowed = max(origTrimmed.count * 3 + 40, 200)
        guard text.count <= maxAllowed else { return nil }
        return text
    }

    static func polish(
        _ text: String,
        config: VoiceInputConfig,
        translationConfig: TranslationConfig,
        fetcher: @escaping VoiceAIPolishFetcher = defaultFetcher
    ) async throws -> String {
        let spec = try buildRequestSpec(text: text, config: config, translationConfig: translationConfig)
        var request = URLRequest(url: spec.url)
        request.httpMethod = "POST"
        for (header, value) in spec.headers {
            request.setValue(value, forHTTPHeaderField: header)
        }
        request.httpBody = spec.body

        let (data, statusCode) = try await fetcher(request, config.aiPolishTimeoutSeconds)
        guard (200 ..< 300).contains(statusCode) else {
            throw VoiceAIPolishError.httpError(statusCode)
        }
        guard let rawContent = parseResponseData(data, isOllamaNative: spec.isOllamaNative),
              let cleaned = sanitizePolishOutput(original: text, polished: rawContent) else {
            throw VoiceAIPolishError.emptyOrInvalidResponse
        }
        return cleaned
    }
}
