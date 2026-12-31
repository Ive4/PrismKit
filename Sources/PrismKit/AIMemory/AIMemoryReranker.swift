// SPDX-License-Identifier: MIT

import Foundation

struct AIMemoryRerankSettings: Equatable, Sendable {
    var provider: String
    var endpoint: String
    var model: String
    var apiKey: String
    var timeoutMs: Int

    var isActive: Bool {
        let p = AIMemoryConfig.normalizedRerankProvider(provider)
        guard p != "off" else { return false }
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    static func fromConfig(
        _ config: AIMemoryConfig,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AIMemoryRerankSettings {
        AIMemoryRerankSettings(
            provider: AIMemoryConfig.normalizedRerankProvider(config.rerankProvider),
            endpoint: config.rerankEndpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            model: config.rerankModel.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: config.effectiveRerankAPIKey(environment: environment),
            timeoutMs: AIMemoryConfig.normalizedRerankTimeoutMs(config.rerankTimeoutMs)
        )
    }
}

/// Optional post-retrieval reranker adapter supporting standard `/v1/rerank` (`rerank_api`)
/// and OpenAI-compatible batch scoring (`openai_decision`).
/// Always degrades silently to `nil` on timeout, error, non-2xx, or malformed payloads.
final class AIMemoryReranker: @unchecked Sendable {
    static let shared = AIMemoryReranker()
    static let maxCandidates = 24
    static let apiKeyEnvName = "PRISM_MEMORY_RERANK_API_KEY"

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    static func isLoopbackURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    static func resolveEndpointURL(base: String, provider: String) -> URL? {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }

        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) ?? URLComponents()
        switch AIMemoryConfig.normalizedRerankProvider(provider) {
        case "rerank_api":
            if path.hasSuffix("rerank") {
                comps.path = "/" + path
            } else if path.hasSuffix("v1") {
                comps.path = "/" + path + "/rerank"
            } else if path.isEmpty {
                comps.path = "/v1/rerank"
            } else {
                comps.path = "/" + path + "/v1/rerank"
            }
            return comps.url
        case "openai_decision":
            if path.hasSuffix("chat/completions") {
                comps.path = "/" + path
            } else if path.hasSuffix("v1") {
                comps.path = "/" + path + "/chat/completions"
            } else if path.isEmpty {
                comps.path = "/v1/chat/completions"
            } else {
                comps.path = "/" + path + "/v1/chat/completions"
            }
            return comps.url
        default:
            return nil
        }
    }

    /// Performs a strictly timeout-bounded rerank request.
    /// Must NOT be called on `@MainActor`.
    /// Returns `[candidateIndex: score]` on success, or `nil` on any failure/timeout.
    func rerank(
        query: String,
        documents: [String],
        settings: AIMemoryRerankSettings
    ) -> [Int: Double]? {
        let provider = AIMemoryConfig.normalizedRerankProvider(settings.provider)
        guard provider != "off",
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !documents.isEmpty else {
            return nil
        }

        guard let targetURL = Self.resolveEndpointURL(base: settings.endpoint, provider: provider) else {
            return nil
        }

        let apiKey = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // Remote endpoints require an API key; loopback endpoints permit keyless access.
        if !Self.isLoopbackURL(targetURL) && apiKey.isEmpty {
            return nil
        }

        let clampedTimeoutMs = AIMemoryConfig.normalizedRerankTimeoutMs(settings.timeoutMs)
        let timeoutSec = Double(clampedTimeoutMs) / 1000.0

        guard let requestBody = buildRequestBody(provider: provider, query: query, documents: documents, model: settings.model) else {
            return nil
        }

        var request = URLRequest(url: targetURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutSec
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = requestBody

        let sem = DispatchSemaphore(value: 0)
        let resultBox = Locked<Data?>(nil)

        let task = session.dataTask(with: request) { data, response, error in
            defer { sem.signal() }
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data,
                  !data.isEmpty else {
                return
            }
            resultBox.set(data)
        }
        task.resume()

        let waitResult = sem.wait(timeout: .now() + .milliseconds(clampedTimeoutMs))
        if waitResult == .timedOut {
            task.cancel()
            return nil
        }

        guard let data = resultBox.get() else {
            return nil
        }

        switch provider {
        case "rerank_api":
            return Self.parseRerankAPIResponse(data, count: documents.count)
        case "openai_decision":
            return Self.parseOpenAIDecisionResponse(data, count: documents.count)
        default:
            return nil
        }
    }

    private func buildRequestBody(
        provider: String,
        query: String,
        documents: [String],
        model: String
    ) -> Data? {
        switch provider {
        case "rerank_api":
            var payload: [String: Any] = [
                "query": query,
                "documents": documents,
                "top_n": documents.count
            ]
            if !model.isEmpty {
                payload["model"] = model
            }
            return try? JSONSerialization.data(withJSONObject: payload)

        case "openai_decision":
            var numbered = ""
            for (idx, doc) in documents.enumerated() {
                let clipped = doc.count > 480 ? String(doc.prefix(480)) : doc
                numbered += "[\(idx)] \(clipped)\n"
            }
            let sysPrompt = "You are a retrieval reranker. Return ONLY valid JSON {\"scores\": [float, ...]} with exactly \(documents.count) numbers in [0.0, 1.0] rating each document's relevance to the query in index order."
            let userPrompt = "Query: \(query)\n\nDocuments:\n\(numbered)"
            var payload: [String: Any] = [
                "temperature": 0,
                "response_format": ["type": "json_object"],
                "messages": [
                    ["role": "system", "content": sysPrompt],
                    ["role": "user", "content": userPrompt]
                ]
            ]
            if !model.isEmpty {
                payload["model"] = model
            }
            return try? JSONSerialization.data(withJSONObject: payload)

        default:
            return nil
        }
    }

    static func parseRerankAPIResponse(_ data: Data, count: Int) -> [Int: Double]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]] else {
            return nil
        }
        var scores: [Int: Double] = [:]
        for item in results {
            guard let idx = item["index"] as? Int,
                  idx >= 0, idx < count else {
                continue
            }
            let rawScore: Double?
            if let v = item["relevance_score"] as? Double {
                rawScore = v
            } else if let v = item["relevance_score"] as? NSNumber {
                rawScore = v.doubleValue
            } else if let v = item["score"] as? Double {
                rawScore = v
            } else if let v = item["score"] as? NSNumber {
                rawScore = v.doubleValue
            } else {
                rawScore = nil
            }
            if let s = rawScore, s.isFinite {
                scores[idx] = s
            }
        }
        return scores.isEmpty ? nil : scores
    }

    static func parseOpenAIDecisionResponse(_ data: Data, count: Int) -> [Int: Double]? {
        let rootObj = try? JSONSerialization.jsonObject(with: data)
        // Direct JSON payload support (`{"scores": [...]}` or `[...]`).
        if let direct = extractScoreArray(from: rootObj, count: count) {
            return direct
        }
        // Standard OpenAI chat completion envelope.
        guard let dict = rootObj as? [String: Any],
              let choices = dict["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            return nil
        }
        let cleaned = stripCodeFence(content)
        guard let innerData = cleaned.data(using: .utf8),
              let innerObj = try? JSONSerialization.jsonObject(with: innerData) else {
            return nil
        }
        return extractScoreArray(from: innerObj, count: count)
    }

    private static func extractScoreArray(from obj: Any?, count: Int) -> [Int: Double]? {
        let arr: [Any]?
        if let dict = obj as? [String: Any], let scores = dict["scores"] as? [Any] {
            arr = scores
        } else if let direct = obj as? [Any] {
            arr = direct
        } else {
            return nil
        }
        guard let arr, !arr.isEmpty else { return nil }
        var out: [Int: Double] = [:]
        for (idx, elem) in arr.enumerated() where idx < count {
            if let num = elem as? NSNumber, num.doubleValue.isFinite {
                out[idx] = num.doubleValue
            } else if let d = elem as? Double, d.isFinite {
                out[idx] = d
            }
        }
        return out.isEmpty ? nil : out
    }

    private static func stripCodeFence(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            if let nl = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: nl)...])
            }
            if s.hasSuffix("```") {
                s = String(s.dropLast(3))
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
