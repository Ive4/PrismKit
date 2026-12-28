// SPDX-License-Identifier: MIT

import Foundation

// MARK: - Search Response

struct LocalRegistrySearchResult: Sendable {
    let candidates: [LocalRemoteModelCandidate]
    let hasMore: Bool
    let totalCount: Int
}

struct LocalRemoteRepoInspection: Sendable {
    let variants: [LocalRemoteVariant]
    let pipelineTag: String?
    let tags: [String]
    let architecture: String?
    let architectures: [String]
}

// MARK: - Remote Registry Client (Hugging Face / HF-Mirror & ModelScope)

final class LocalModelRegistryClient: @unchecked Sendable {
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Search Catalog (Zero Hardcoded Recommendations)

    func searchModels(
        query: String,
        source: LocalModelRegistrySource,
        format: LocalModelFormatFilter,
        capability: LocalModelCapabilityFilter = .all,
        sort: LocalModelSortOrder,
        hfBaseURL: String,
        offset: Int = 0,
        limit: Int = 24
    ) async throws -> LocalRegistrySearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch source {
        case .huggingface:
            return try await searchHuggingFace(
                query: trimmed,
                format: format,
                capability: capability,
                sort: sort,
                baseURL: hfBaseURL,
                offset: offset,
                limit: limit
            )
        case .modelscope:
            return try await searchModelScope(
                query: trimmed,
                format: format,
                capability: capability,
                sort: sort,
                offset: offset,
                limit: limit
            )
        }
    }

    private func searchHuggingFace(
        query: String,
        format: LocalModelFormatFilter,
        capability: LocalModelCapabilityFilter,
        sort: LocalModelSortOrder,
        baseURL: String,
        offset: Int,
        limit: Int
    ) async throws -> LocalRegistrySearchResult {
        if capability == .audio && query.isEmpty {
            let half = max(6, limit / 2)
            async let asrRes = fetchHuggingFacePage(
                query: "",
                format: format,
                pipelineTag: "automatic-speech-recognition",
                sort: sort,
                baseURL: baseURL,
                offset: offset / 2,
                limit: half
            )
            async let ttsRes = fetchHuggingFacePage(
                query: "",
                format: format,
                pipelineTag: "text-to-speech",
                sort: sort,
                baseURL: baseURL,
                offset: offset / 2,
                limit: half
            )
            let (asr, tts) = try await (asrRes, ttsRes)
            var merged: [LocalRemoteModelCandidate] = []
            var seen: Set<String> = []
            for item in (asr.candidates + tts.candidates) where !seen.contains(item.id) {
                seen.insert(item.id)
                if capability.matches(item.capabilities) {
                    merged.append(item)
                }
            }
            switch sort {
            case .downloads: merged.sort { $0.downloads > $1.downloads }
            case .likes: merged.sort { $0.likes > $1.likes }
            case .recent: merged.sort { ($0.updatedAt ?? "") > ($1.updatedAt ?? "") }
            }
            return LocalRegistrySearchResult(
                candidates: merged,
                hasMore: asr.rawCount >= half || tts.rawCount >= half,
                totalCount: offset + asr.rawCount + tts.rawCount
            )
        }

        var pipelineTag: String?
        var effectiveQuery = query
        var effectiveLimit = limit
        if query.isEmpty {
            switch capability {
            case .text: pipelineTag = "text-generation"
            case .vision: pipelineTag = "image-text-to-text"
            case .embedding: pipelineTag = "feature-extraction"
            case .imageGeneration: pipelineTag = "text-to-image"
            case .code: effectiveQuery = "coder"
            case .reasoning, .tools: effectiveLimit = max(limit, 60)
            case .all, .audio: break
            }
        }

        let page = try await fetchHuggingFacePage(
            query: effectiveQuery,
            format: format,
            pipelineTag: pipelineTag,
            sort: sort,
            baseURL: baseURL,
            offset: offset,
            limit: effectiveLimit
        )
        let filtered = capability == .all
            ? page.candidates
            : page.candidates.filter { capability.matches($0.capabilities) }
        return LocalRegistrySearchResult(
            candidates: filtered,
            hasMore: page.rawCount >= effectiveLimit,
            totalCount: offset + page.rawCount
        )
    }

    private func fetchHuggingFacePage(
        query: String,
        format: LocalModelFormatFilter,
        pipelineTag: String?,
        sort: LocalModelSortOrder,
        baseURL: String,
        offset: Int,
        limit: Int
    ) async throws -> (candidates: [LocalRemoteModelCandidate], rawCount: Int) {
        guard var comps = URLComponents(string: "\(baseURL)/api/models") else {
            throw URLError(.badURL)
        }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "sort", value: sort.hfSortKey),
            URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "full", value: "true"),
            URLQueryItem(name: "config", value: "true"),
        ]
        if offset > 0 {
            items.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        if let pipelineTag, !pipelineTag.isEmpty {
            items.append(URLQueryItem(name: "pipeline_tag", value: pipelineTag))
        }
        switch format {
        case .mlx:
            items.append(URLQueryItem(name: "filter", value: "mlx"))
        case .gguf:
            items.append(URLQueryItem(name: "filter", value: "gguf"))
        case .all:
            if !query.isEmpty {
                items.append(URLQueryItem(name: "search", value: query))
            }
        }
        if format != .all && !query.isEmpty {
            items.append(URLQueryItem(name: "search", value: query))
        }
        comps.queryItems = items
        guard let url = comps.url else { throw URLError(.badURL) }

        var req = URLRequest(url: url)
        req.setValue("PrismKit", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "LocalModelRegistry", code: code, userInfo: [NSLocalizedDescriptionKey: L("检索失败（HTTP %ld）", code)])
        }

        guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return ([], 0)
        }

        let candidates: [LocalRemoteModelCandidate] = array.compactMap { row in
            guard let repoID = row["id"] as? String, !repoID.isEmpty else { return nil }
            let tags = (row["tags"] as? [String]) ?? []
            let lowerTags = Set(tags.map { $0.lowercased() })
            var backends: [LocalModelBackend] = []
            if lowerTags.contains("mlx") || repoID.lowercased().contains("mlx") {
                backends.append(.mlx)
            }
            if lowerTags.contains("gguf") || repoID.lowercased().contains("gguf") {
                backends.append(.llamaCpp)
            }
            if format == .all && backends.isEmpty {
                return nil
            }
            if backends.isEmpty {
                backends = format == .mlx ? [.mlx] : [.llamaCpp]
            }
            let cfgObj = row["config"] as? [String: Any]
            let arch = cfgObj?["model_type"] as? String
            let archs = (cfgObj?["architectures"] as? [String]) ?? []
            let parts = repoID.split(separator: "/", maxSplits: 1)
            let author = (row["author"] as? String) ?? (parts.count > 1 ? String(parts[0]) : "")
            let title = parts.count > 1 ? String(parts[1]) : repoID
            return LocalRemoteModelCandidate(
                id: "hf:\(repoID)",
                repoID: repoID,
                author: author,
                title: title,
                source: .huggingface,
                backends: backends,
                downloads: row["downloads"] as? Int ?? 0,
                likes: row["likes"] as? Int ?? 0,
                updatedAt: row["lastModified"] as? String,
                pipelineTag: row["pipeline_tag"] as? String,
                tags: tags,
                architecture: arch,
                architectures: archs,
                variants: []
            )
        }

        return (candidates, array.count)
    }

    private func searchModelScope(
        query: String,
        format: LocalModelFormatFilter,
        capability: LocalModelCapabilityFilter,
        sort: LocalModelSortOrder,
        offset: Int,
        limit: Int
    ) async throws -> LocalRegistrySearchResult {
        guard let url = URL(string: "https://modelscope.cn/api/v1/dolphin/models") else {
            throw URLError(.badURL)
        }
        let capabilitySeed: String? = {
            guard query.isEmpty else { return nil }
            switch capability {
            case .vision: return "VL"
            case .audio: return "whisper"
            case .code: return "coder"
            case .embedding: return "embedding"
            case .imageGeneration: return "flux"
            case .reasoning: return "R1"
            case .all, .text, .tools: return nil
            }
        }()
        let effectiveQuery: String
        if !query.isEmpty {
            effectiveQuery = query
        } else if let seed = capabilitySeed {
            effectiveQuery = seed
        } else {
            switch format {
            case .mlx: effectiveQuery = "mlx"
            case .gguf: effectiveQuery = "gguf"
            case .all: effectiveQuery = "gguf"
            }
        }
        let pageNumber = (offset / max(1, limit)) + 1
        let body: [String: Any] = [
            "PageSize": limit,
            "PageNumber": pageNumber,
            "SortBy": sort.modelScopeSortKey,
            "Target": "",
            "SingleCriterion": [],
            "Name": effectiveQuery,
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("PrismKit", forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "LocalModelRegistry", code: code, userInfo: [NSLocalizedDescriptionKey: L("魔搭检索失败（HTTP %ld）", code)])
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = root["Data"] as? [String: Any],
              let modelObj = dataObj["Model"] as? [String: Any],
              let rows = modelObj["Models"] as? [[String: Any]] else {
            return LocalRegistrySearchResult(candidates: [], hasMore: false, totalCount: 0)
        }
        let totalCount = modelObj["TotalCount"] as? Int ?? (offset + rows.count)

        let rawCandidates: [LocalRemoteModelCandidate] = rows.compactMap { row in
            guard let path = row["Path"] as? String, let name = row["Name"] as? String else { return nil }
            let repoID = "\(path)/\(name)"
            let lower = repoID.lowercased()
            var backends: [LocalModelBackend] = []
            if lower.contains("mlx") { backends.append(.mlx) }
            if lower.contains("gguf") { backends.append(.llamaCpp) }
            if backends.isEmpty {
                backends = format == .mlx ? [.mlx] : [.llamaCpp]
            }
            var tags = (row["Tags"] as? [String]) ?? []
            if let taskObjects = row["Tasks"] as? [[String: Any]] {
                for t in taskObjects {
                    if let n = t["Name"] as? String, !n.isEmpty { tags.append(n) }
                    if let cn = t["ChineseName"] as? String, !cn.isEmpty { tags.append(cn) }
                }
            } else if let taskNames = row["Tasks"] as? [String] {
                tags.append(contentsOf: taskNames)
            }
            if let domain = row["Domain"] as? String, !domain.isEmpty {
                tags.append(domain)
            }
            return LocalRemoteModelCandidate(
                id: "ms:\(repoID)",
                repoID: repoID,
                author: path,
                title: name,
                source: .modelscope,
                backends: backends,
                downloads: row["Downloads"] as? Int ?? 0,
                likes: row["Stars"] as? Int ?? 0,
                updatedAt: (row["LastUpdatedTime"] as? TimeInterval).map {
                    ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: $0))
                },
                pipelineTag: row["PipelineType"] as? String,
                tags: tags,
                variants: []
            )
        }
        let filtered = capability == .all
            ? rawCandidates
            : rawCandidates.filter { capability.matches($0.capabilities) }
        return LocalRegistrySearchResult(
            candidates: filtered,
            hasMore: (offset + rows.count) < totalCount,
            totalCount: totalCount
        )
    }

    // MARK: - Variant / File Manifest Inspection

    func fetchRepoInspection(
        repoID: String,
        source: LocalModelRegistrySource,
        hfBaseURL: String
    ) async throws -> LocalRemoteRepoInspection {
        switch source {
        case .huggingface:
            return try await fetchHuggingFaceInspection(repoID: repoID, baseURL: hfBaseURL)
        case .modelscope:
            let variants = try await fetchModelScopeVariants(repoID: repoID)
            return LocalRemoteRepoInspection(variants: variants, pipelineTag: nil, tags: [], architecture: nil, architectures: [])
        }
    }

    func fetchVariants(
        repoID: String,
        source: LocalModelRegistrySource,
        hfBaseURL: String
    ) async throws -> [LocalRemoteVariant] {
        try await fetchRepoInspection(repoID: repoID, source: source, hfBaseURL: hfBaseURL).variants
    }

    private func fetchHuggingFaceInspection(repoID: String, baseURL: String) async throws -> LocalRemoteRepoInspection {
        let encodedRepo = repoID
            .split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        guard let url = URL(string: "\(baseURL)/api/models/\(encodedRepo)?blobs=true") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.setValue("PrismKit", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "LocalModelRegistry", code: code, userInfo: [NSLocalizedDescriptionKey: L("读取模型文件列表失败（HTTP %ld）", code)])
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let siblings = root["siblings"] as? [[String: Any]] else {
            return LocalRemoteRepoInspection(variants: [], pipelineTag: nil, tags: [], architecture: nil, architectures: [])
        }

        let entries: [LocalRemoteFileSpec] = siblings.compactMap { sib in
            guard let filename = sib["rfilename"] as? String, !filename.isEmpty else { return nil }
            let size = (sib["size"] as? Int64) ?? Int64(sib["size"] as? Int ?? 0)
            let lfs = sib["lfs"] as? [String: Any]
            let sha = lfs?["oid"] as? String
            let encodedFile = filename
                .split(separator: "/")
                .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                .joined(separator: "/")
            let dlURL = "\(baseURL)/\(encodedRepo)/resolve/main/\(encodedFile)"
            return LocalRemoteFileSpec(
                relativePath: filename,
                downloadURL: dlURL,
                sizeBytes: max(0, size),
                expectedSHA256: sha
            )
        }

        let cfgObj = root["config"] as? [String: Any]
        return LocalRemoteRepoInspection(
            variants: Self.buildVariants(repoID: repoID, entries: entries),
            pipelineTag: root["pipeline_tag"] as? String,
            tags: (root["tags"] as? [String]) ?? [],
            architecture: cfgObj?["model_type"] as? String,
            architectures: (cfgObj?["architectures"] as? [String]) ?? []
        )
    }

    private func fetchModelScopeVariants(repoID: String) async throws -> [LocalRemoteVariant] {
        let encodedRepo = repoID
            .split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        guard let url = URL(string: "https://modelscope.cn/api/v1/models/\(encodedRepo)/repo/files?Revision=master&Recursive=true") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.setValue("PrismKit", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "LocalModelRegistry", code: code, userInfo: [NSLocalizedDescriptionKey: L("读取魔搭文件列表失败（HTTP %ld）", code)])
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = root["Data"] as? [String: Any],
              let files = dataObj["Files"] as? [[String: Any]] else {
            return []
        }

        let entries: [LocalRemoteFileSpec] = files.compactMap { row in
            guard (row["Type"] as? String) != "tree",
                  let path = row["Path"] as? String, !path.isEmpty else {
                return nil
            }
            let size = (row["Size"] as? Int64) ?? Int64(row["Size"] as? Int ?? 0)
            let sha = row["Sha256"] as? String
            let encodedFile = path
                .split(separator: "/")
                .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                .joined(separator: "/")
            let dlURL = "https://modelscope.cn/models/\(encodedRepo)/resolve/master/\(encodedFile)"
            return LocalRemoteFileSpec(
                relativePath: path,
                downloadURL: dlURL,
                sizeBytes: max(0, size),
                expectedSHA256: (sha?.count == 64) ? sha?.lowercased() : nil
            )
        }

        return Self.buildVariants(repoID: repoID, entries: entries)
    }

    static func buildVariants(repoID: String, entries: [LocalRemoteFileSpec]) -> [LocalRemoteVariant] {
        let ggufFiles = entries.filter { $0.relativePath.lowercased().hasSuffix(".gguf") }
        let safetensors = entries.filter { $0.relativePath.lowercased().hasSuffix(".safetensors") }
        let hasConfigJSON = entries.contains { $0.relativePath.lowercased() == "config.json" }

        var variants: [LocalRemoteVariant] = []

        // 1. GGUF single or sharded variants (+ optional companion mmproj)
        if !ggufFiles.isEmpty {
            let mmprojs = ggufFiles.filter { $0.relativePath.lowercased().contains("mmproj") }
            let preferredMMProj = mmprojs.sorted { a, b in
                let aQ8 = a.relativePath.lowercased().contains("q8")
                let bQ8 = b.relativePath.lowercased().contains("q8")
                if aQ8 != bQ8 { return aQ8 }
                return a.sizeBytes < b.sizeBytes
            }.first

            let modelGGUFs = ggufFiles.filter { !$0.relativePath.lowercased().contains("mmproj") }
            var groups: [String: [LocalRemoteFileSpec]] = [:]
            for spec in modelGGUFs {
                let leaf = URL(fileURLWithPath: spec.relativePath).lastPathComponent
                let base = LocalModelScanner.shardBasePrefix(for: leaf)
                groups[base, default: []].append(spec)
            }

            for (base, shards) in groups {
                let sortedShards = shards.sorted { $0.relativePath < $1.relativePath }
                var bundle = sortedShards
                let includeMM = preferredMMProj != nil
                if let mm = preferredMMProj {
                    bundle.append(mm)
                }
                let totalSize = bundle.reduce(Int64(0)) { $0 + $1.sizeBytes }
                let quant = LocalModelScanner.extractQuantizationHint(from: base)
                let label = quant ?? base
                variants.append(
                    LocalRemoteVariant(
                        id: "gguf:\(repoID):\(base)",
                        repoID: repoID,
                        backend: .llamaCpp,
                        label: label,
                        quantization: quant,
                        sizeBytes: totalSize,
                        shardCount: sortedShards.count,
                        includesMMProj: includeMM,
                        files: bundle
                    )
                )
            }
            variants.sort { $0.sizeBytes < $1.sizeBytes }
        }

        // 2. MLX directory bundle (config.json + *.safetensors + tokenizer assets)
        if hasConfigJSON && !safetensors.isEmpty {
            let allowedExts: Set<String> = ["json", "safetensors", "jinja", "tiktoken", "model", "txt", "vocab", "bpe"]
            let bundle = entries.filter { spec in
                let name = URL(fileURLWithPath: spec.relativePath).lastPathComponent.lowercased()
                if name.hasPrefix("readme") || name.hasPrefix("license") || name.hasPrefix(".") { return false }
                let ext = URL(fileURLWithPath: spec.relativePath).pathExtension.lowercased()
                return allowedExts.contains(ext) && !spec.relativePath.contains("/")
            }
            let finalBundle = bundle.isEmpty ? safetensors : bundle
            let totalSize = finalBundle.reduce(Int64(0)) { $0 + $1.sizeBytes }
            let quant = LocalModelScanner.extractQuantizationHint(from: repoID) ?? "MLX"
            variants.append(
                LocalRemoteVariant(
                    id: "mlx:\(repoID)",
                    repoID: repoID,
                    backend: .mlx,
                    label: "MLX · \(quant)",
                    quantization: quant,
                    sizeBytes: totalSize,
                    shardCount: safetensors.count,
                    includesMMProj: false,
                    files: finalBundle
                )
            )
        }

        return variants
    }

    // MARK: - Direct Input Parsing

    static func parseDirectInput(_ raw: String) -> (repoID: String, source: LocalModelRegistrySource?)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }

        if let url = URL(string: trimmed), let host = url.host?.lowercased() {
            var parts = url.pathComponents.filter { $0 != "/" }
            if host.contains("modelscope"), parts.first?.lowercased() == "models" {
                parts.removeFirst()
            }
            guard parts.count >= 2 else { return nil }
            let repoID = "\(parts[0])/\(parts[1])"
            if host.contains("modelscope") {
                return (repoID, .modelscope)
            }
            if host.contains("huggingface") || host.contains("hf-mirror") {
                return (repoID, .huggingface)
            }
        }

        let cleaned = trimmed.split(separator: ":", maxSplits: 1).first.map(String.init) ?? trimmed
        let parts = cleaned.split(separator: "/")
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (cleaned, nil)
    }

    // MARK: - Download Execution via Shared DownloadEngineService

    func downloadVariant(
        jobID: String,
        taskUUID: UUID,
        variant: LocalRemoteVariant,
        source: LocalModelRegistrySource,
        modelsDirectoryURL: URL,
        hfMirrorFallbackURL: String? = nil,
        onProgress: @escaping @Sendable (_ completed: Int64, _ total: Int64, _ speed: Double, _ eta: Int64?, _ fileIndex: Int, _ totalFiles: Int, _ status: String) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        let safeSlug = variant.repoID.replacingOccurrences(of: "/", with: "--")
        let targetDir: URL
        if variant.backend == .mlx {
            targetDir = modelsDirectoryURL.appendingPathComponent("mlx/\(safeSlug)", isDirectory: true)
        } else {
            targetDir = modelsDirectoryURL.appendingPathComponent("gguf/\(safeSlug)", isDirectory: true)
        }
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let totalExpected = variant.files.reduce(Int64(0)) { $0 + $1.sizeBytes }
        var finishedBytes: Int64 = 0
        var primaryResultURL: URL = targetDir

        for (idx, file) in variant.files.enumerated() {
            try Task.checkCancellation()
            let destURL = targetDir.appendingPathComponent(file.relativePath, isDirectory: false)
            try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            if fm.fileExists(atPath: destURL.path), file.sizeBytes > 0 {
                let existingSize = Int64((try? destURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                if existingSize == file.sizeBytes {
                    finishedBytes += file.sizeBytes
                    if variant.backend == .llamaCpp && idx == 0 {
                        primaryResultURL = destURL
                    }
                    onProgress(finishedBytes, max(totalExpected, finishedBytes), 0, nil, idx + 1, variant.files.count, L("已存在，跳过"))
                    continue
                }
            }

            guard let dlURL = URL(string: file.downloadURL) else {
                throw DownloadEngineError.invalidURL
            }
            var uris: [URL] = [dlURL]
            if let fallback = hfMirrorFallbackURL,
               file.downloadURL.hasPrefix("https://huggingface.co/"),
               let mirrorURL = URL(string: file.downloadURL.replacingOccurrences(of: "https://huggingface.co", with: fallback)) {
                uris.append(mirrorURL)
            }

            let req = EngineDownloadRequest(
                taskID: taskUUID,
                uris: uris,
                destinationURL: destURL,
                originKind: .localModel,
                expectedSize: file.sizeBytes,
                expectedSHA256: file.expectedSHA256,
                maxConnections: 8,
                minSplitSize: "8M",
                allowResume: true,
                allowSessionSave: true,
                headers: ["User-Agent": "PrismKit"]
            )

            let baseBytes = finishedBytes
            let totalFiles = variant.files.count
            let result = try await DownloadEngineService.shared.downloadFile(
                req,
                onTaskRegistered: { kind, gid in
                    Task { @MainActor in
                        DownloadWorkbenchController.shared.registerExternalTaskEngine(
                            taskID: taskUUID,
                            engineKind: kind,
                            aria2GID: gid
                        )
                    }
                },
                onVerifying: {
                    onProgress(baseBytes + file.sizeBytes, max(totalExpected, baseBytes + file.sizeBytes), 0, nil, idx + 1, totalFiles, L("正在校验 SHA-256…"))
                    Task { @MainActor in
                        DownloadWorkbenchController.shared.markExternalTaskVerifying(taskID: taskUUID)
                    }
                },
                onProgress: { badge, done, _, bitfield, numPieces in
                    let aggregateDone = baseBytes + done
                    let aggregateTotal = max(totalExpected, aggregateDone)
                    let eta: Int64? = (aggregateTotal > aggregateDone && badge.bytesPerSec > 1)
                        ? Int64((Double(aggregateTotal - aggregateDone) / badge.bytesPerSec).rounded(.up))
                        : nil
                    onProgress(aggregateDone, aggregateTotal, badge.bytesPerSec, eta, idx + 1, totalFiles, L("下载中（%ld/%ld）", idx + 1, totalFiles))
                    Task { @MainActor in
                        DownloadWorkbenchController.shared.updateExternalTaskProgress(
                            taskID: taskUUID,
                            badge: badge,
                            completed: aggregateDone,
                            total: aggregateTotal,
                            bitfield: bitfield,
                            numPieces: numPieces
                        )
                    }
                }
            )

            finishedBytes += max(result.bytesWritten, file.sizeBytes)
            if variant.backend == .llamaCpp && !file.relativePath.lowercased().contains("mmproj") && idx == 0 {
                primaryResultURL = result.fileURL
            }
        }

        return variant.backend == .mlx ? targetDir : primaryResultURL
    }
}
