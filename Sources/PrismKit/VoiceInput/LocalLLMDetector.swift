// SPDX-License-Identifier: MIT

import Foundation

typealias LocalHTTPDataFetcher = @Sendable (URL) async throws -> (Data, Int)

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum LocalLLMDetector {
    static let ollamaBaseURL = "http://127.0.0.1:11434"
    static let lmStudioBaseURL = "http://127.0.0.1:1234/v1"

    private static let loopbackSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 1.5
        cfg.timeoutIntervalForResource = 1.5
        return URLSession(configuration: cfg, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    static let defaultFetcher: LocalHTTPDataFetcher = { url in
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        let (data, resp) = try await loopbackSession.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        return (data, code)
    }

    static func detectAll(
        translationConfig: TranslationConfig = TranslationConfig(),
        ollamaModelsDir: URL? = defaultOllamaModelsDirectory(),
        lmStudioDirs: [URL] = defaultLMStudioDirectories(),
        fetcher: @escaping LocalHTTPDataFetcher = defaultFetcher
    ) async -> [VoiceDiscoveredLLMModel] {
        var results: [VoiceDiscoveredLLMModel] = []

        async let ollamaModels = detectOllama(modelsDir: ollamaModelsDir, fetcher: fetcher)
        async let lmStudioModels = detectLMStudio(modelDirs: lmStudioDirs, fetcher: fetcher)

        results.append(contentsOf: await ollamaModels)
        results.append(contentsOf: await lmStudioModels)

        if let reused = detectTranslationReuse(config: translationConfig) {
            results.append(reused)
        }
        return sortModels(results)
    }

    static func detectOllama(
        modelsDir: URL? = defaultOllamaModelsDirectory(),
        fetcher: @escaping LocalHTTPDataFetcher = defaultFetcher
    ) async -> [VoiceDiscoveredLLMModel] {
        guard let tagsURL = URL(string: "\(ollamaBaseURL)/api/tags"),
              let psURL = URL(string: "\(ollamaBaseURL)/api/ps") else {
            return []
        }

        if let (tagsData, status) = try? await fetcher(tagsURL), status == 200,
           let parsedTags = parseOllamaTagsJSON(tagsData) {
            let hotNames: Set<String>
            if let (psData, psStatus) = try? await fetcher(psURL), psStatus == 200 {
                hotNames = parseOllamaPSNames(psData)
            } else {
                hotNames = []
            }
            let models = parsedTags.map { item in
                VoiceDiscoveredLLMModel(
                    id: "ollama:\(item.name)",
                    modelID: item.name,
                    displayName: item.name,
                    origin: .ollamaOnline,
                    endpoint: ollamaBaseURL,
                    isServiceOnline: true,
                    isHotLoaded: hotNames.contains(item.name),
                    sizeBytes: item.sizeBytes
                )
            }
            return sortModels(models)
        }

        guard let modelsDir else { return [] }
        return scanOllamaOfflineManifests(at: modelsDir)
    }

    static func detectLMStudio(
        modelDirs: [URL] = defaultLMStudioDirectories(),
        fetcher: @escaping LocalHTTPDataFetcher = defaultFetcher
    ) async -> [VoiceDiscoveredLLMModel] {
        if let url = URL(string: "\(lmStudioBaseURL)/models"),
           let (data, status) = try? await fetcher(url),
           status == 200,
           let ids = parseOpenAIModelsJSON(data) {
            return ids.map { modelID in
                VoiceDiscoveredLLMModel(
                    id: "lmstudio:\(modelID)",
                    modelID: modelID,
                    displayName: modelID,
                    origin: .lmStudioOnline,
                    endpoint: lmStudioBaseURL,
                    isServiceOnline: true,
                    isHotLoaded: false,
                    sizeBytes: nil
                )
            }
        }
        return scanLMStudioOfflineModels(in: modelDirs)
    }

    static func detectTranslationReuse(config: TranslationConfig) -> VoiceDiscoveredLLMModel? {
        guard config.provider == .openAI else { return nil }
        let base = config.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = config.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !model.isEmpty else { return nil }
        return VoiceDiscoveredLLMModel(
            id: "translation:\(model)",
            modelID: model,
            displayName: "\(model) (\(L("翻译页")))",
            origin: .translationReuse,
            endpoint: base,
            isServiceOnline: true,
            isHotLoaded: false,
            sizeBytes: nil
        )
    }

    static func parseOllamaTagsJSON(_ data: Data) -> [(name: String, sizeBytes: Int64?)]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else {
            return nil
        }
        var out: [(String, Int64?)] = []
        for item in models {
            guard let name = item["name"] as? String, !name.isEmpty else { continue }
            let size = (item["size"] as? NSNumber)?.int64Value
            out.append((name, size))
        }
        return out
    }

    static func parseOllamaPSNames(_ data: Data) -> Set<String> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else {
            return []
        }
        return Set(models.compactMap { $0["name"] as? String })
    }

    static func parseOpenAIModelsJSON(_ data: Data) -> [String]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["data"] as? [[String: Any]] else {
            return nil
        }
        // 严格验证响应符合 OpenAI /v1/models 契约，避免把非目标本机进程（如 8080/其他服务）误判为 LM Studio。
        guard !items.isEmpty || (root["object"] as? String) == "list" else {
            return nil
        }
        let valid = items.compactMap { item -> String? in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            if let obj = item["object"] as? String, obj != "model" { return nil }
            return id
        }
        return valid
    }

    static func scanOllamaOfflineManifests(at modelsRoot: URL) -> [VoiceDiscoveredLLMModel] {
        let fm = FileManager.default
        var byName: [String: VoiceDiscoveredLLMModel] = [:]
        for subdir in ["manifests", "manifests-v2"] {
            let manifestsRoot = modelsRoot.appendingPathComponent(subdir, isDirectory: true)
            guard fm.fileExists(atPath: manifestsRoot.path),
                  let enumerator = fm.enumerator(at: manifestsRoot, includingPropertiesForKeys: [.isRegularFileKey]) else {
                continue
            }
            let isV2 = (subdir == "manifests-v2")
            let baseComponents = manifestsRoot.standardizedFileURL.pathComponents
            for case let fileURL as URL in enumerator {
                guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                guard let data = try? Data(contentsOf: fileURL),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      obj["config"] is [String: Any] else {
                    continue
                }
                let rel = fileURL.standardizedFileURL.pathComponents.dropFirst(baseComponents.count)
                guard rel.count >= 3 else { continue }
                let parts = Array(rel)
                let tag = parts.last ?? "latest"
                let nameSlice: ArraySlice<String>
                if parts[0].caseInsensitiveCompare("registry.ollama.ai") == .orderedSame {
                    if parts.count >= 4 && parts[1].caseInsensitiveCompare("library") == .orderedSame {
                        nameSlice = parts[2..<(parts.count - 1)]
                    } else {
                        nameSlice = parts[1..<(parts.count - 1)]
                    }
                } else {
                    nameSlice = parts[0..<(parts.count - 1)]
                }
                let modelName = nameSlice.joined(separator: "/")
                let fullName = modelName.isEmpty ? tag : "\(modelName):\(tag)"
                let layers = (obj["layers"] as? [[String: Any]]) ?? []
                let totalSize = layers.reduce(Int64(0)) { $0 + (($1["size"] as? NSNumber)?.int64Value ?? 0) }
                let item = VoiceDiscoveredLLMModel(
                    id: "ollama-offline:\(fullName)",
                    modelID: fullName,
                    displayName: fullName,
                    origin: .ollamaOffline,
                    endpoint: ollamaBaseURL,
                    isServiceOnline: false,
                    isHotLoaded: false,
                    sizeBytes: totalSize > 0 ? totalSize : nil
                )
                if let existing = byName[fullName] {
                    let oldSize = existing.sizeBytes ?? 0
                    let newSize = item.sizeBytes ?? 0
                    if newSize > oldSize || (newSize == oldSize && isV2) {
                        byName[fullName] = item
                    }
                } else {
                    byName[fullName] = item
                }
            }
        }
        return byName.values.sorted { $0.modelID.localizedStandardCompare($1.modelID) == .orderedAscending }
    }

    static func scanLMStudioOfflineModels(in roots: [URL]) -> [VoiceDiscoveredLLMModel] {
        let fm = FileManager.default
        var seen = Set<String>()
        var results: [VoiceDiscoveredLLMModel] = []
        for root in roots {
            guard fm.fileExists(atPath: root.path),
                  let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else {
                continue
            }
            for case let fileURL as URL in enumerator {
                let ext = fileURL.pathExtension.lowercased()
                guard ext == "gguf" || ext == "safetensors" else { continue }
                let modelID = fileURL.deletingPathExtension().lastPathComponent
                guard seen.insert(modelID).inserted else { continue }
                let size = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                results.append(VoiceDiscoveredLLMModel(
                    id: "lmstudio-offline:\(modelID)",
                    modelID: modelID,
                    displayName: modelID,
                    origin: .lmStudioOffline,
                    endpoint: lmStudioBaseURL,
                    isServiceOnline: false,
                    isHotLoaded: false,
                    sizeBytes: size > 0 ? size : nil
                ))
            }
        }
        return results.sorted { $0.modelID.localizedStandardCompare($1.modelID) == .orderedAscending }
    }

    static func sortModels(_ models: [VoiceDiscoveredLLMModel]) -> [VoiceDiscoveredLLMModel] {
        models.sorted { lhs, rhs in
            if lhs.isHotLoaded != rhs.isHotLoaded { return lhs.isHotLoaded && !rhs.isHotLoaded }
            if lhs.isServiceOnline != rhs.isServiceOnline { return lhs.isServiceOnline && !rhs.isServiceOnline }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    static func defaultOllamaModelsDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let custom = environment["OLLAMA_MODELS"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return homeDirectory.appendingPathComponent(".ollama/models", isDirectory: true)
    }

    static func defaultLMStudioDirectories(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        [
            homeDirectory.appendingPathComponent(".lmstudio/models", isDirectory: true),
            homeDirectory.appendingPathComponent(".cache/lm-studio/models", isDirectory: true),
        ]
    }
}
