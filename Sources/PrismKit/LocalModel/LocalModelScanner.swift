// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

// MARK: - Registry Persistence

private struct LocalModelRegistryRecord: Codable, Equatable, Sendable {
    var path: String
    var displayName: String?
    var sourceOrigin: String
    var sourceRepo: String?
    var enabled: Bool
    var adoptedAt: Date
    var sha256: String?
}

private struct LocalModelRegistrySnapshot: Codable, Equatable, Sendable {
    var version = 1
    var adoptedRecords: [LocalModelRegistryRecord] = []
    var disabledManagedPaths: Set<String> = []
}

// MARK: - Scan Result

struct LocalModelScanResult: Sendable {
    var installedModels: [LocalInstalledModel]
    var unmanagedCandidates: [LocalUnmanagedCandidate]
    var elapsedMs: Double
}

// MARK: - GGUF Header Metadata

struct GGUFHeaderMetadata: Equatable, Sendable {
    var architecture: String?
    var name: String?
    var sizeLabel: String?
    var finetune: String?
    var contextLength: Int?
    var expertCount: Int?
    var activeExpertCount: Int?
    var hasChatTemplate: Bool = false
    var supportsTools: Bool = false
    var supportsThinking: Bool = false
    var tags: [String] = []
}

// MARK: - Disk Scanner & Metadata Inspector

final class LocalModelScanner: @unchecked Sendable {
    private let registryURL: URL
    private let lock = NSLock()

    static func defaultRegistryURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("PrismKit/data/local-models-registry.json", isDirectory: false)
    }

    init(registryURL: URL? = nil) {
        self.registryURL = registryURL ?? Self.defaultRegistryURL()
    }

    private func loadRegistry() -> LocalModelRegistrySnapshot {
        lock.withLock {
            guard let data = try? Data(contentsOf: registryURL),
                  let decoded = try? JSONDecoder().decode(LocalModelRegistrySnapshot.self, from: data) else {
                return LocalModelRegistrySnapshot()
            }
            return decoded
        }
    }

    private func saveRegistry(_ snapshot: LocalModelRegistrySnapshot) {
        lock.withLock {
            let dir = registryURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? encoder.encode(snapshot) else { return }
            try? data.write(to: registryURL, options: .atomic)
        }
    }

    func scan(config: LocalModelConfig) -> LocalModelScanResult {
        let start = CFAbsoluteTimeGetCurrent()
        let fm = FileManager.default
        let registry = loadRegistry()
        let ignored = Set(config.ignoredUnmanagedPaths.map { Self.canonicalizedPath($0) })

        let managedRoot = config.resolvedModelsDirectoryURL
        let managedMLXDir = managedRoot.appendingPathComponent("mlx", isDirectory: true)
        let managedGGUFDir = managedRoot.appendingPathComponent("gguf", isDirectory: true)

        var installed: [LocalInstalledModel] = []
        var seenCanonical: Set<String> = []
        var unmanaged: [LocalUnmanagedCandidate] = []

        // 1. Scan PrismKit managed directory (mlx/ and gguf/ plus direct children)
        let managedItems = scanDirectory(managedMLXDir, origin: "managed", isReadonly: false, fm: fm)
            + scanDirectory(managedGGUFDir, origin: "managed", isReadonly: false, fm: fm)
            + scanDirectory(managedRoot, origin: "managed", isReadonly: false, fm: fm, maxDepth: 1)

        for cand in managedItems {
            let key = Self.canonicalizedPath(cand.canonicalPath)
            guard !seenCanonical.contains(key) else { continue }
            seenCanonical.insert(key)
            let enabled = !registry.disabledManagedPaths.contains(key)
            installed.append(
                LocalInstalledModel(
                    id: Self.stableModelID(backend: cand.backend, displayName: cand.displayName, path: key),
                    displayName: cand.displayName,
                    backend: cand.backend,
                    canonicalPath: key,
                    mmprojPath: cand.mmprojPath,
                    sizeBytes: cand.sizeBytes,
                    architecture: cand.architecture,
                    quantization: cand.quantization,
                    parameterSize: cand.parameterSize,
                    contextLength: cand.contextLength,
                    supportsVision: cand.supportsVision,
                    supportsTools: cand.supportsTools,
                    capabilities: cand.capabilities,
                    architectureDensity: cand.architectureDensity,
                    activeParameterSize: cand.activeParameterSize,
                    expertCount: cand.expertCount,
                    activeExpertCount: cand.activeExpertCount,
                    traits: cand.traits,
                    sourceOrigin: "managed",
                    sourceRepo: cand.sourceRepo,
                    isReadonlyExternal: false,
                    enabled: enabled,
                    discoveredAt: Date(),
                    sha256: nil,
                    shardCount: cand.shardCount
                )
            )
        }

        // 2. Load adopted/imported external references from registry
        var adoptedByPath: [String: LocalModelRegistryRecord] = [:]
        for record in registry.adoptedRecords {
            let key = Self.canonicalizedPath(record.path)
            adoptedByPath[key] = record
            guard !seenCanonical.contains(key) else { continue }
            guard fm.fileExists(atPath: key) else { continue }
            if let inspected = Self.inspectSingleModel(
                at: URL(fileURLWithPath: key),
                origin: record.sourceOrigin,
                displayNameOverride: record.displayName,
                sourceRepoOverride: record.sourceRepo,
                fm: fm
            ) {
                seenCanonical.insert(key)
                installed.append(
                    LocalInstalledModel(
                        id: Self.stableModelID(backend: inspected.backend, displayName: inspected.displayName, path: key),
                        displayName: inspected.displayName,
                        backend: inspected.backend,
                        canonicalPath: key,
                        mmprojPath: inspected.mmprojPath,
                        sizeBytes: inspected.sizeBytes,
                        architecture: inspected.architecture,
                        quantization: inspected.quantization,
                        parameterSize: inspected.parameterSize,
                        contextLength: inspected.contextLength,
                        supportsVision: inspected.supportsVision,
                        supportsTools: inspected.supportsTools,
                        capabilities: inspected.capabilities,
                        architectureDensity: inspected.architectureDensity,
                        activeParameterSize: inspected.activeParameterSize,
                        expertCount: inspected.expertCount,
                        activeExpertCount: inspected.activeExpertCount,
                        traits: inspected.traits,
                        sourceOrigin: record.sourceOrigin,
                        sourceRepo: inspected.sourceRepo ?? record.sourceRepo,
                        isReadonlyExternal: true,
                        enabled: record.enabled,
                        discoveredAt: record.adoptedAt,
                        sha256: record.sha256,
                        shardCount: inspected.shardCount
                    )
                )
            }
        }

        // 3. Scan external caches and custom scan directories as unmanaged discoveries
        var externalRoots: [(url: URL, origin: String, maxDepth: Int)] = []
        if config.scanExternalCaches {
            let home = fm.homeDirectoryForCurrentUser
            externalRoots.append((home.appendingPathComponent(".cache/huggingface/hub", isDirectory: true), "hf_cache", 5))
            externalRoots.append((home.appendingPathComponent(".lmstudio/models", isDirectory: true), "lm_studio", 4))
            externalRoots.append((home.appendingPathComponent(".cache/llama.cpp", isDirectory: true), "llama_cache", 4))
        }
        for rawDir in config.extraScanDirectories {
            let trimmed = rawDir.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let expanded = (trimmed as NSString).expandingTildeInPath
            externalRoots.append((URL(fileURLWithPath: expanded, isDirectory: true), "custom_scan", 4))
        }

        var seenUnmanaged: Set<String> = []
        for root in externalRoots {
            guard fm.fileExists(atPath: root.url.path) else { continue }
            let found = scanDirectory(root.url, origin: root.origin, isReadonly: true, fm: fm, maxDepth: root.maxDepth)
            for item in found {
                let key = Self.canonicalizedPath(item.canonicalPath)
                if seenCanonical.contains(key) || adoptedByPath[key] != nil || ignored.contains(key) || seenUnmanaged.contains(key) {
                    continue
                }
                seenUnmanaged.insert(key)
                unmanaged.append(item)
            }
        }

        installed.sort {
            if $0.isReadonlyExternal != $1.isReadonlyExternal { return !$0.isReadonlyExternal }
            return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        unmanaged.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        return LocalModelScanResult(installedModels: installed, unmanagedCandidates: unmanaged, elapsedMs: elapsedMs)
    }

    // MARK: - Adoption / Import / Enable / Removal

    @discardableResult
    func adoptExternalModels(candidates: [LocalUnmanagedCandidate]) -> Int {
        var snapshot = loadRegistry()
        var existing = Set(snapshot.adoptedRecords.map { Self.canonicalizedPath($0.path) })
        var added = 0
        for cand in candidates {
            let key = Self.canonicalizedPath(cand.canonicalPath)
            guard !existing.contains(key) else { continue }
            existing.insert(key)
            snapshot.adoptedRecords.append(
                LocalModelRegistryRecord(
                    path: key,
                    displayName: cand.displayName,
                    sourceOrigin: cand.sourceOrigin,
                    sourceRepo: cand.sourceRepo,
                    enabled: true,
                    adoptedAt: Date(),
                    sha256: nil
                )
            )
            added += 1
        }
        if added > 0 { saveRegistry(snapshot) }
        return added
    }

    func importLocalPath(_ url: URL) throws -> LocalInstalledModel {
        let key = Self.canonicalizedPath(url.path)
        let fm = FileManager.default
        guard fm.fileExists(atPath: key) else {
            throw NSError(domain: "LocalModelScanner", code: 404, userInfo: [NSLocalizedDescriptionKey: L("路径不存在。")])
        }
        guard let inspected = Self.inspectSingleModel(at: URL(fileURLWithPath: key), origin: "custom_import", fm: fm) else {
            throw NSError(
                domain: "LocalModelScanner",
                code: 415,
                userInfo: [NSLocalizedDescriptionKey: L("未识别为有效的 GGUF 文件或 MLX 模型目录（需含 config.json 与 .safetensors）。")]
            )
        }
        var snapshot = loadRegistry()
        if !snapshot.adoptedRecords.contains(where: { Self.canonicalizedPath($0.path) == key }) {
            snapshot.adoptedRecords.append(
                LocalModelRegistryRecord(
                    path: key,
                    displayName: inspected.displayName,
                    sourceOrigin: "custom_import",
                    sourceRepo: inspected.sourceRepo,
                    enabled: true,
                    adoptedAt: Date(),
                    sha256: nil
                )
            )
            saveRegistry(snapshot)
        }
        return LocalInstalledModel(
            id: Self.stableModelID(backend: inspected.backend, displayName: inspected.displayName, path: key),
            displayName: inspected.displayName,
            backend: inspected.backend,
            canonicalPath: key,
            mmprojPath: inspected.mmprojPath,
            sizeBytes: inspected.sizeBytes,
            architecture: inspected.architecture,
            quantization: inspected.quantization,
            parameterSize: inspected.parameterSize,
            contextLength: inspected.contextLength,
            supportsVision: inspected.supportsVision,
            supportsTools: inspected.supportsTools,
            capabilities: inspected.capabilities,
            architectureDensity: inspected.architectureDensity,
            activeParameterSize: inspected.activeParameterSize,
            expertCount: inspected.expertCount,
            activeExpertCount: inspected.activeExpertCount,
            traits: inspected.traits,
            sourceOrigin: "custom_import",
            sourceRepo: inspected.sourceRepo,
            isReadonlyExternal: true,
            enabled: true,
            discoveredAt: Date(),
            sha256: nil,
            shardCount: inspected.shardCount
        )
    }

    func setModelEnabled(_ model: LocalInstalledModel, enabled: Bool) {
        var snapshot = loadRegistry()
        let key = Self.canonicalizedPath(model.canonicalPath)
        if model.isReadonlyExternal {
            if let idx = snapshot.adoptedRecords.firstIndex(where: { Self.canonicalizedPath($0.path) == key }) {
                snapshot.adoptedRecords[idx].enabled = enabled
                saveRegistry(snapshot)
            }
        } else {
            if enabled {
                snapshot.disabledManagedPaths.remove(key)
            } else {
                snapshot.disabledManagedPaths.insert(key)
            }
            saveRegistry(snapshot)
        }
    }

    func updateModelSHA256(path: String, sha256: String) {
        var snapshot = loadRegistry()
        let key = Self.canonicalizedPath(path)
        if let idx = snapshot.adoptedRecords.firstIndex(where: { Self.canonicalizedPath($0.path) == key }) {
            snapshot.adoptedRecords[idx].sha256 = sha256
            saveRegistry(snapshot)
        }
    }

    /// Removes external reference only when readonly, or moves managed files to Trash.
    func removeModel(_ model: LocalInstalledModel, moveManagedToTrash: Bool = true) throws {
        var snapshot = loadRegistry()
        let key = Self.canonicalizedPath(model.canonicalPath)
        if model.isReadonlyExternal {
            snapshot.adoptedRecords.removeAll { Self.canonicalizedPath($0.path) == key }
            saveRegistry(snapshot)
            return
        }

        snapshot.disabledManagedPaths.remove(key)
        saveRegistry(snapshot)

        guard moveManagedToTrash else { return }
        let fm = FileManager.default
        let targetURL = URL(fileURLWithPath: key)
        if model.backend == .llamaCpp && model.shardCount > 1 {
            let parent = targetURL.deletingLastPathComponent()
            let basePrefix = Self.shardBasePrefix(for: targetURL.lastPathComponent)
            if let siblings = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) {
                for sib in siblings where sib.lastPathComponent.hasPrefix(basePrefix) && sib.pathExtension.lowercased() == "gguf" {
                    try? fm.trashItem(at: sib, resultingItemURL: nil)
                }
            }
        } else if fm.fileExists(atPath: key) {
            try fm.trashItem(at: targetURL, resultingItemURL: nil)
        }
        if let mmproj = model.mmprojPath, fm.fileExists(atPath: mmproj) {
            let parentManaged = URL(fileURLWithPath: mmproj).deletingLastPathComponent().path
            if parentManaged == targetURL.deletingLastPathComponent().path {
                let remainingGGUFs = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: parentManaged), includingPropertiesForKeys: nil))?
                    .filter { $0.pathExtension.lowercased() == "gguf" && !$0.lastPathComponent.lowercased().contains("mmproj") } ?? []
                if remainingGGUFs.isEmpty {
                    try? fm.trashItem(at: URL(fileURLWithPath: mmproj), resultingItemURL: nil)
                }
            }
        }
    }

    // MARK: - Space Health Scan (Duplicates, Partials, Broken Links)

    func analyzeSpaceHealth(
        config: LocalModelConfig,
        activeDownloadPaths: Set<String> = []
    ) -> LocalSpaceHealthReport {
        let fm = FileManager.default
        let activeSet = Set(activeDownloadPaths.map { Self.canonicalizedPath($0) })
        var roots: [URL] = [config.resolvedModelsDirectoryURL]
        for rawDir in config.extraScanDirectories {
            let trimmed = rawDir.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                roots.append(URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true))
            }
        }
        if config.scanExternalCaches {
            let home = fm.homeDirectoryForCurrentUser
            roots.append(home.appendingPathComponent(".cache/llama.cpp", isDirectory: true))
            roots.append(home.appendingPathComponent(".lmstudio/models", isDirectory: true))
        }

        var ggufBySize: [Int64: [URL]] = [:]
        var partials: [LocalPartialArtifact] = []
        var brokenLinks: [LocalBrokenLink] = []
        let partialExts: Set<String> = ["part", "incomplete", "tmp", "aria2"]

        for root in roots where fm.fileExists(atPath: root.path) {
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
                if values?.isSymbolicLink == true {
                    let target = (try? fm.destinationOfSymbolicLink(atPath: url.path)) ?? ""
                    if !fm.fileExists(atPath: url.path) {
                        brokenLinks.append(LocalBrokenLink(path: url.path, target: target))
                    }
                    continue
                }
                guard values?.isRegularFile == true else { continue }
                let ext = url.pathExtension.lowercased()
                let size = Int64(values?.fileSize ?? 0)
                if partialExts.contains(ext) {
                    let path = Self.canonicalizedPath(url.path)
                    partials.append(
                        LocalPartialArtifact(
                            path: path,
                            sizeBytes: size,
                            modifiedAt: values?.contentModificationDate ?? Date.distantPast,
                            isActiveDownload: activeSet.contains(path) || activeSet.contains(where: { path.hasPrefix($0) })
                        )
                    )
                } else if ext == "gguf", size > 1_048_576, !url.lastPathComponent.lowercased().contains("mmproj") {
                    ggufBySize[size, default: []].append(url)
                }
            }
        }

        // Duplicate detection: size -> fast head/tail 64KB hash -> full SHA-256
        var duplicateGroups: [LocalDuplicateWeightGroup] = []
        for (size, urls) in ggufBySize where urls.count > 1 {
            var byQuick: [String: [URL]] = [:]
            for u in urls {
                if let q = Self.quickSampleHash(of: u, fileSize: size) {
                    byQuick[q, default: []].append(u)
                }
            }
            for (_, sameQuick) in byQuick where sameQuick.count > 1 {
                var byFull: [String: [URL]] = [:]
                for u in sameQuick {
                    if let full = Self.computeSHA256(of: u) {
                        byFull[full, default: []].append(u)
                    }
                }
                let managedPrefix = Self.canonicalizedPath(config.resolvedModelsDirectoryURL.path)
                for (sha, dupURLs) in byFull where dupURLs.count > 1 {
                    let sorted = dupURLs.map { Self.canonicalizedPath($0.path) }.sorted { a, b in
                        let aManaged = a.hasPrefix(managedPrefix)
                        let bManaged = b.hasPrefix(managedPrefix)
                        if aManaged != bManaged { return !aManaged }
                        return a < b
                    }
                    duplicateGroups.append(
                        LocalDuplicateWeightGroup(
                            sha256: sha,
                            keepPath: sorted[0],
                            duplicatePaths: Array(sorted.dropFirst()),
                            fileSizeBytes: size
                        )
                    )
                }
            }
        }

        duplicateGroups.sort { $0.reclaimableBytes > $1.reclaimableBytes }
        partials.sort { $0.sizeBytes > $1.sizeBytes }
        return LocalSpaceHealthReport(
            duplicateGroups: duplicateGroups,
            partialArtifacts: partials,
            brokenLinks: brokenLinks,
            scannedAt: Date()
        )
    }

    func trashFiles(at paths: [String]) -> (trashed: Int, failed: Int) {
        let fm = FileManager.default
        var trashed = 0
        var failed = 0
        for p in paths {
            let url = URL(fileURLWithPath: p)
            guard fm.fileExists(atPath: url.path) else { continue }
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
                trashed += 1
            } catch {
                failed += 1
            }
        }
        return (trashed, failed)
    }

    // MARK: - Directory Walking & Inspection

    private func scanDirectory(
        _ root: URL,
        origin: String,
        isReadonly: Bool,
        fm: FileManager,
        maxDepth: Int = 3
    ) -> [LocalUnmanagedCandidate] {
        guard fm.fileExists(atPath: root.path) else { return [] }
        var results: [LocalUnmanagedCandidate] = []
        var mlxDirectoriesVisited: Set<String> = []

        func walk(_ dir: URL, depth: Int) {
            if depth > maxDepth { return }
            let canonicalDir = Self.canonicalizedPath(dir.path)
            if mlxDirectoriesVisited.contains(canonicalDir) { return }

            guard let contents = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            let fileNames = Set(contents.map { $0.lastPathComponent.lowercased() })
            let hasConfigJSON = fileNames.contains("config.json")
            let hasSafetensors = contents.contains { $0.pathExtension.lowercased() == "safetensors" }

            // MLX model folder: contains config.json + at least one .safetensors
            if hasConfigJSON && hasSafetensors {
                if let cand = Self.inspectMLXDirectory(dir, contents: contents, origin: origin, fm: fm) {
                    mlxDirectoriesVisited.insert(canonicalDir)
                    results.append(cand)
                    return
                }
            }

            // Collect GGUF files in this directory
            let ggufs = contents.filter {
                $0.pathExtension.lowercased() == "gguf" && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }
            if !ggufs.isEmpty {
                results.append(contentsOf: Self.inspectGGUFFiles(ggufs, in: dir, origin: origin, fm: fm))
            }

            // Recurse subdirectories (skip Hugging Face blobs/.no_exist/refs)
            for child in contents {
                let name = child.lastPathComponent
                if name == "blobs" || name == "refs" || name == ".no_exist" || name == ".locks" { continue }
                if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    walk(child, depth: depth + 1)
                }
            }
        }

        walk(root, depth: 0)
        return results
    }

    static func inspectSingleModel(
        at url: URL,
        origin: String,
        displayNameOverride: String? = nil,
        sourceRepoOverride: String? = nil,
        fm: FileManager = .default
    ) -> LocalUnmanagedCandidate? {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        if isDir.boolValue {
            guard let contents = try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { return nil }
            if var cand = inspectMLXDirectory(url, contents: contents, origin: origin, fm: fm) {
                if let override = displayNameOverride, !override.isEmpty {
                    cand = LocalUnmanagedCandidate(
                        displayName: override,
                        backend: cand.backend,
                        canonicalPath: cand.canonicalPath,
                        mmprojPath: cand.mmprojPath,
                        sizeBytes: cand.sizeBytes,
                        architecture: cand.architecture,
                        quantization: cand.quantization,
                        parameterSize: cand.parameterSize,
                        contextLength: cand.contextLength,
                        supportsVision: cand.supportsVision,
                        supportsTools: cand.supportsTools,
                        capabilities: cand.capabilities,
                        architectureDensity: cand.architectureDensity,
                        activeParameterSize: cand.activeParameterSize,
                        expertCount: cand.expertCount,
                        activeExpertCount: cand.activeExpertCount,
                        traits: cand.traits,
                        sourceOrigin: cand.sourceOrigin,
                        sourceRepo: sourceRepoOverride ?? cand.sourceRepo,
                        shardCount: cand.shardCount
                    )
                }
                return cand
            }
            return nil
        }

        guard url.pathExtension.lowercased() == "gguf",
              !url.lastPathComponent.lowercased().contains("mmproj") else {
            return nil
        }
        let parent = url.deletingLastPathComponent()
        let siblings = (try? fm.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ))?.filter { $0.pathExtension.lowercased() == "gguf" } ?? [url]
        let inspectedList = inspectGGUFFiles(siblings, in: parent, origin: origin, fm: fm)
        let targetCanonical = canonicalizedPath(url.path)
        guard var match = inspectedList.first(where: { canonicalizedPath($0.canonicalPath) == targetCanonical }) else {
            return nil
        }
        if let override = displayNameOverride, !override.isEmpty {
            match = LocalUnmanagedCandidate(
                displayName: override,
                backend: match.backend,
                canonicalPath: match.canonicalPath,
                mmprojPath: match.mmprojPath,
                sizeBytes: match.sizeBytes,
                architecture: match.architecture,
                quantization: match.quantization,
                parameterSize: match.parameterSize,
                contextLength: match.contextLength,
                supportsVision: match.supportsVision,
                supportsTools: match.supportsTools,
                capabilities: match.capabilities,
                architectureDensity: match.architectureDensity,
                activeParameterSize: match.activeParameterSize,
                expertCount: match.expertCount,
                activeExpertCount: match.activeExpertCount,
                traits: match.traits,
                sourceOrigin: match.sourceOrigin,
                sourceRepo: sourceRepoOverride ?? match.sourceRepo,
                shardCount: match.shardCount
            )
        }
        return match
    }

    static func inspectMLXDirectory(
        _ dir: URL,
        contents: [URL],
        origin: String,
        fm: FileManager = .default
    ) -> LocalUnmanagedCandidate? {
        let lowerNames = Set(contents.map { $0.lastPathComponent.lowercased() })
        guard lowerNames.contains("config.json"),
              contents.contains(where: { $0.pathExtension.lowercased() == "safetensors" }) else {
            return nil
        }

        let canonical = canonicalizedPath(dir.path)
        let (hfRepo, derivedName) = resolveDisplayName(for: dir)

        var architecture: String?
        var architectures: [String] = []
        var quantization: String?
        var contextLength: Int?
        var hasVisionConfig = lowerNames.contains("video_preprocessor_config.json")
        var hasAudioConfig = false
        let hasPoolingOrEmbeddingFiles = lowerNames.contains("modules.json")
            || lowerNames.contains("sentence_bert_config.json")
            || lowerNames.contains("1_pooling")
        var hasExplicitMoEConfig = false
        var hasDenseTextConfig = false
        var expertCount: Int?
        var activeExpertCount: Int?
        var hasChatTemplate = false
        var supportsTools = false
        var supportsThinking = false

        func inspectMoEDict(_ dict: [String: Any]) {
            let expertTotalKeys = ["num_local_experts", "n_routed_experts", "num_experts", "moe_num_experts"]
            for key in expertTotalKeys {
                if let count = dict[key] as? Int, count > 1 {
                    expertCount = max(expertCount ?? 0, count)
                    hasExplicitMoEConfig = true
                }
            }
            let activeKeys = ["num_experts_per_tok", "num_selected_experts"]
            for key in activeKeys {
                if let count = dict[key] as? Int, count > 0 {
                    activeExpertCount = max(activeExpertCount ?? 0, count)
                    hasExplicitMoEConfig = true
                }
            }
            if dict["moe_intermediate_size"] != nil {
                hasExplicitMoEConfig = true
            }
        }

        let configURL = dir.appendingPathComponent("config.json")
        if let cfgData = try? Data(contentsOf: configURL),
           let obj = try? JSONSerialization.jsonObject(with: cfgData) as? [String: Any] {
            if let modelType = obj["model_type"] as? String {
                architecture = modelType
            }
            if let archs = obj["architectures"] as? [String] {
                architectures = archs
                if architecture == nil, let first = archs.first {
                    architecture = first
                }
            }
            if let qObj = obj["quantization"] as? [String: Any], let bits = qObj["bits"] as? Int {
                quantization = "\(bits)-bit"
            } else if let qCfg = obj["quantization_config"] as? [String: Any], let bits = qCfg["bits"] as? Int {
                quantization = "\(bits)-bit"
            }
            if let ctx = obj["max_position_embeddings"] as? Int {
                contextLength = ctx
            } else if let textCfg = obj["text_config"] as? [String: Any], let ctx = textCfg["max_position_embeddings"] as? Int {
                contextLength = ctx
            }
            if obj["hidden_size"] != nil || obj["num_hidden_layers"] != nil {
                hasDenseTextConfig = true
            }
            if let textCfg = obj["text_config"] as? [String: Any] {
                if textCfg["hidden_size"] != nil || textCfg["num_hidden_layers"] != nil {
                    hasDenseTextConfig = true
                }
                inspectMoEDict(textCfg)
            }
            if let ffnCfg = obj["ffn_config"] as? [String: Any] {
                inspectMoEDict(ffnCfg)
            }
            inspectMoEDict(obj)

            if obj["vision_config"] != nil || obj["visual"] != nil || obj["vision_tower"] != nil || obj["image_token_index"] != nil {
                hasVisionConfig = true
            }
            if obj["audio_config"] != nil || obj["audio_tower"] != nil || obj["talker_config"] != nil || obj["speech_config"] != nil || obj["num_mel_bins"] != nil || obj["n_mels"] != nil {
                hasAudioConfig = true
            }
        }

        // Inspect preprocessor_config.json contents so Whisper / audio feature extractors are NOT mislabeled as vision
        if lowerNames.contains("preprocessor_config.json"),
           let preURL = contents.first(where: { $0.lastPathComponent.lowercased() == "preprocessor_config.json" }),
           let preData = try? Data(contentsOf: preURL),
           let preObj = try? JSONSerialization.jsonObject(with: preData) as? [String: Any] {
            let hasImageProcessor = preObj["image_processor_type"] != nil
                || preObj["image_mean"] != nil
                || preObj["do_resize"] != nil
                || preObj["crop_size"] != nil
            if hasImageProcessor {
                hasVisionConfig = true
            }
            let featType = (preObj["feature_extractor_type"] as? String ?? "").lowercased()
            let isAudioFeat = featType.contains("whisper") || featType.contains("wav2vec") || featType.contains("audio") || featType.contains("speech")
            let hasAudioFields = preObj["sampling_rate"] != nil || preObj["n_mels"] != nil || preObj["num_mel_bins"] != nil
            if isAudioFeat || (!hasImageProcessor && hasAudioFields) {
                hasAudioConfig = true
            }
        }

        // Check both tokenizer_config.json and chat_template.jinja for template capabilities
        let tokConfigURL = dir.appendingPathComponent("tokenizer_config.json")
        if let tokData = try? Data(contentsOf: tokConfigURL),
           let tokText = String(data: tokData, encoding: .utf8) {
            let lower = tokText.lowercased()
            if lower.contains("chat_template") {
                hasChatTemplate = true
            }
            if lower.contains("tool_call") || lower.contains("tools") || lower.contains("function_call") {
                supportsTools = true
            }
            if lower.contains("<think>") || lower.contains("enable_thinking") || lower.contains("reasoning_content") {
                supportsThinking = true
            }
        }
        let jinjaURL = dir.appendingPathComponent("chat_template.jinja")
        if let jinjaData = try? Data(contentsOf: jinjaURL),
           let jinjaText = String(data: jinjaData, encoding: .utf8) {
            hasChatTemplate = true
            let lower = jinjaText.lowercased()
            if lower.contains("tool_call") || lower.contains("tools") || lower.contains("function_call") {
                supportsTools = true
            }
            if lower.contains("<think>") || lower.contains("enable_thinking") || lower.contains("reasoning_content") {
                supportsThinking = true
            }
        }

        if quantization == nil {
            quantization = extractQuantizationHint(from: derivedName)
        }
        let paramSize = extractParameterSizeHint(from: derivedName)
        let totalSize = contents.reduce(Int64(0)) { acc, item in
            let sz = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return acc + Int64(sz)
        }
        let shards = contents.filter { $0.pathExtension.lowercased() == "safetensors" }.count

        let profile = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: derivedName,
                repoID: hfRepo,
                architecture: architecture,
                architectures: architectures,
                hasVisionConfig: hasVisionConfig,
                hasAudioConfig: hasAudioConfig,
                hasPoolingOrEmbeddingFiles: hasPoolingOrEmbeddingFiles,
                hasExplicitMoEConfig: hasExplicitMoEConfig,
                hasDenseTextConfig: hasDenseTextConfig,
                expertCount: expertCount,
                activeExpertCount: activeExpertCount,
                hasChatTemplate: hasChatTemplate,
                chatTemplateSupportsTools: supportsTools,
                chatTemplateSupportsThinking: supportsThinking
            )
        )
        let supportsVision = hasVisionConfig || profile.capabilities.contains(.vision)

        return LocalUnmanagedCandidate(
            displayName: derivedName,
            backend: .mlx,
            canonicalPath: canonical,
            mmprojPath: nil,
            sizeBytes: totalSize,
            architecture: architecture,
            quantization: quantization,
            parameterSize: paramSize,
            contextLength: contextLength,
            supportsVision: supportsVision,
            supportsTools: supportsTools || profile.capabilities.contains(.tools),
            capabilities: profile.capabilities,
            architectureDensity: profile.density,
            activeParameterSize: profile.activeParameterSize,
            expertCount: profile.expertCount,
            activeExpertCount: profile.activeExpertCount,
            traits: profile.traits,
            sourceOrigin: origin,
            sourceRepo: hfRepo,
            shardCount: max(1, shards)
        )
    }

    static func inspectGGUFFiles(
        _ ggufFiles: [URL],
        in dir: URL,
        origin: String,
        fm: FileManager = .default
    ) -> [LocalUnmanagedCandidate] {
        let mmprojFiles = ggufFiles.filter { $0.lastPathComponent.lowercased().contains("mmproj") }
        let modelFiles = ggufFiles.filter { !$0.lastPathComponent.lowercased().contains("mmproj") }
        guard !modelFiles.isEmpty else { return [] }

        // Group split shards like model-00001-of-00003.gguf
        var groups: [String: [URL]] = [:]
        for file in modelFiles {
            let name = file.lastPathComponent
            let key = shardBasePrefix(for: name)
            groups[key, default: []].append(file)
        }

        var results: [LocalUnmanagedCandidate] = []
        let (hfRepo, _) = resolveDisplayName(for: dir)

        for (_, shards) in groups {
            let sortedShards = shards.sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard let primary = sortedShards.first else { continue }
            let primaryName = primary.lastPathComponent
            let isSharded = sortedShards.count > 1 || isShardFilename(primaryName)
            let totalSize = sortedShards.reduce(Int64(0)) { acc, item in
                let sz = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return acc + Int64(sz)
            }

            // Pair mmproj in same directory if matching base token or if single model in dir
            let companionMMProj = matchMMProj(for: primary, in: mmprojFiles, totalModelGroups: groups.count)
            let meta = parseGGUFHeader(at: primary)
            let baseStem = cleanGGUFDisplayName(primaryName)
            let displayName = (meta.name?.isEmpty == false && isSharded) ? meta.name! : baseStem
            let quant = extractQuantizationHint(from: primaryName)
            let paramSize = meta.sizeLabel ?? extractParameterSizeHint(from: primaryName)

            let profile = LocalModelProfileClassifier.classify(
                LocalModelClassificationSignals(
                    name: displayName,
                    repoID: hfRepo,
                    architecture: meta.architecture,
                    tags: meta.tags,
                    finetuneHint: meta.finetune,
                    hasMMProj: companionMMProj != nil,
                    isLocalGGUFWithoutMMProj: companionMMProj == nil,
                    hasDenseTextConfig: meta.architecture != nil,
                    expertCount: meta.expertCount,
                    activeExpertCount: meta.activeExpertCount,
                    hasChatTemplate: meta.hasChatTemplate,
                    chatTemplateSupportsTools: meta.supportsTools,
                    chatTemplateSupportsThinking: meta.supportsThinking
                )
            )

            results.append(
                LocalUnmanagedCandidate(
                    displayName: displayName,
                    backend: .llamaCpp,
                    canonicalPath: canonicalizedPath(primary.path),
                    mmprojPath: companionMMProj.map { canonicalizedPath($0.path) },
                    sizeBytes: totalSize,
                    architecture: meta.architecture,
                    quantization: quant,
                    parameterSize: paramSize,
                    contextLength: meta.contextLength,
                    supportsVision: companionMMProj != nil,
                    supportsTools: meta.supportsTools,
                    capabilities: profile.capabilities,
                    architectureDensity: profile.density,
                    activeParameterSize: profile.activeParameterSize,
                    expertCount: profile.expertCount,
                    activeExpertCount: profile.activeExpertCount,
                    traits: profile.traits,
                    sourceOrigin: origin,
                    sourceRepo: hfRepo,
                    shardCount: max(1, sortedShards.count)
                )
            )
        }
        return results
    }

    // MARK: - Bounds-Checked GGUF v2/v3 Binary Header Reader

    static func parseGGUFHeader(at url: URL) -> GGUFHeaderMetadata {
        var result = GGUFHeaderMetadata()
        guard let handle = try? FileHandle(forReadingFrom: url) else { return result }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256 * 1024), data.count >= 24 else { return result }

        let bytes = [UInt8](data)
        // Magic "GGUF"
        guard bytes[0] == 0x47, bytes[1] == 0x47, bytes[2] == 0x55, bytes[3] == 0x46 else {
            return result
        }

        var cursor = 4
        func readU32() -> UInt32? {
            guard cursor + 4 <= bytes.count else { return nil }
            let val = UInt32(bytes[cursor])
                | (UInt32(bytes[cursor + 1]) << 8)
                | (UInt32(bytes[cursor + 2]) << 16)
                | (UInt32(bytes[cursor + 3]) << 24)
            cursor += 4
            return val
        }
        func readU64() -> UInt64? {
            guard cursor + 8 <= bytes.count else { return nil }
            var val: UInt64 = 0
            for i in 0..<8 {
                val |= UInt64(bytes[cursor + i]) << (UInt64(i) * 8)
            }
            cursor += 8
            return val
        }
        func readString(maxLength: Int = 65536) -> String? {
            guard let len = readU64(), len <= UInt64(maxLength) else { return nil }
            let count = Int(len)
            guard cursor + count <= bytes.count else { return nil }
            let str = String(bytes: bytes[cursor..<(cursor + count)], encoding: .utf8)
            cursor += count
            return str
        }
        func skipValue(type: UInt32) -> Bool {
            switch type {
            case 0, 1, 7: // u8, i8, bool
                guard cursor + 1 <= bytes.count else { return false }
                cursor += 1
                return true
            case 2, 3: // u16, i16
                guard cursor + 2 <= bytes.count else { return false }
                cursor += 2
                return true
            case 4, 5, 6: // u32, i32, f32
                guard cursor + 4 <= bytes.count else { return false }
                cursor += 4
                return true
            case 10, 11, 12: // u64, i64, f64
                guard cursor + 8 <= bytes.count else { return false }
                cursor += 8
                return true
            case 8: // string
                return readString(maxLength: 256 * 1024) != nil
            case 9: // array
                guard let elemType = readU32(), let count = readU64(), count <= 4096 else { return false }
                for _ in 0..<count {
                    if !skipValue(type: elemType) { return false }
                }
                return true
            default:
                return false
            }
        }

        guard let version = readU32(), (version == 2 || version == 3) else { return result }
        guard readU64() != nil else { return result } // tensor count
        guard let kvCount = readU64() else { return result }

        let limit = min(kvCount, 256)
        for _ in 0..<limit {
            guard let key = readString(maxLength: 512), let valueType = readU32() else { break }
            if key == "general.architecture", valueType == 8 {
                result.architecture = readString(maxLength: 128)
            } else if key == "general.name", valueType == 8 {
                result.name = readString(maxLength: 512)
            } else if key == "general.size_label", valueType == 8 {
                result.sizeLabel = readString(maxLength: 64)
            } else if key == "general.finetune", valueType == 8 {
                result.finetune = readString(maxLength: 128)
            } else if key == "general.tags", valueType == 9 {
                guard let elemType = readU32(), let count = readU64(), count <= 4096 else { break }
                if elemType == 8 {
                    var parsedTags: [String] = []
                    var ok = true
                    for idx in 0..<count {
                        guard let tag = readString(maxLength: 256) else { ok = false; break }
                        if idx < 32 { parsedTags.append(tag) }
                    }
                    if !ok { break }
                    result.tags = parsedTags
                } else {
                    var ok = true
                    for _ in 0..<count {
                        if !skipValue(type: elemType) { ok = false; break }
                    }
                    if !ok { break }
                }
            } else if key.hasSuffix(".expert_count"), (valueType == 4 || valueType == 5) {
                if let val = readU32(), val > 0, val <= 16384 {
                    result.expertCount = Int(val)
                }
            } else if key.hasSuffix(".expert_used_count"), (valueType == 4 || valueType == 5) {
                if let val = readU32(), val > 0, val <= 16384 {
                    result.activeExpertCount = Int(val)
                }
            } else if key.hasSuffix(".context_length"), (valueType == 4 || valueType == 5) {
                if let ctx = readU32(), ctx > 0, ctx <= 2_000_000 {
                    result.contextLength = Int(ctx)
                }
            } else if key == "tokenizer.chat_template", valueType == 8 {
                if let tpl = readString(maxLength: 256 * 1024) {
                    result.hasChatTemplate = !tpl.isEmpty
                    let lower = tpl.lowercased()
                    result.supportsTools = lower.contains("tool_call") || lower.contains("tools") || lower.contains("function_call")
                    result.supportsThinking = lower.contains("<think>") || lower.contains("enable_thinking") || lower.contains("reasoning_content")
                } else {
                    break
                }
            } else {
                if !skipValue(type: valueType) { break }
            }
        }
        return result
    }

    // MARK: - Helpers

    static func canonicalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func stableModelID(backend: LocalModelBackend, displayName: String, path: String) -> String {
        let prefix = backend == .mlx ? "mlx" : "gguf"
        let slug = displayName
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9._-]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let hash = SHA256.hash(data: Data(path.utf8)).prefix(3).map { String(format: "%02x", $0) }.joined()
        return "\(prefix)-\(slug.isEmpty ? "model" : String(slug.prefix(48)))-\(hash)"
    }

    static func resolveDisplayName(for dir: URL) -> (hfRepo: String?, displayName: String) {
        let parts = dir.pathComponents
        if let modelsIdx = parts.lastIndex(where: { $0.hasPrefix("models--") }),
           modelsIdx < parts.count {
            let folder = parts[modelsIdx]
            let stripped = String(folder.dropFirst("models--".count))
            let repoParts = stripped.components(separatedBy: "--")
            if repoParts.count >= 2 {
                let repo = "\(repoParts[0])/\(repoParts.dropFirst().joined(separator: "--"))"
                return (repo, repo)
            }
        }
        return (nil, dir.lastPathComponent)
    }

    static func isShardFilename(_ filename: String) -> Bool {
        filename.range(of: #"-\d{5}-of-\d{5}\.gguf$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func shardBasePrefix(for filename: String) -> String {
        filename.replacingOccurrences(
            of: #"-\d{5}-of-\d{5}\.gguf$"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
    }

    static func cleanGGUFDisplayName(_ filename: String) -> String {
        let withoutExt = filename.hasSuffix(".gguf") ? String(filename.dropLast(5)) : filename
        return withoutExt.replacingOccurrences(
            of: #"-\d{5}-of-\d{5}$"#,
            with: "",
            options: .regularExpression
        )
    }

    static func matchMMProj(for modelURL: URL, in mmprojFiles: [URL], totalModelGroups: Int) -> URL? {
        guard !mmprojFiles.isEmpty else { return nil }
        if mmprojFiles.count == 1 && totalModelGroups == 1 {
            return mmprojFiles[0]
        }
        let stem = cleanGGUFDisplayName(modelURL.lastPathComponent).lowercased()
        let stemTokens = Set(stem.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let scored = mmprojFiles.compactMap { mm -> (URL, Int)? in
            let name = mm.lastPathComponent.lowercased()
            let tokens = Set(name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            let overlap = tokens.intersection(stemTokens).count
            return overlap > 0 ? (mm, overlap) : nil
        }
        return scored.sorted { $0.1 > $1.1 }.first?.0 ?? (totalModelGroups == 1 ? mmprojFiles.first : nil)
    }

    static func extractQuantizationHint(from text: String) -> String? {
        let pattern = #"(?i)(IQ[1-4]_[A-Z0-9_]+|Q[2-8]_[A-Z0-9_]+|Q[2-8]_[01]|BF16|F16|FP16|FP8|8-?bit|4-?bit|6-?bit|3-?bit|2-?bit)"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        let matched = String(text[range])
        let lower = matched.lowercased()
        if lower == "4bit" || lower == "4-bit" { return "4-bit" }
        if lower == "8bit" || lower == "8-bit" { return "8-bit" }
        if lower == "6bit" || lower == "6-bit" { return "6-bit" }
        if lower == "3bit" || lower == "3-bit" { return "3-bit" }
        if lower == "2bit" || lower == "2-bit" { return "2-bit" }
        return matched.uppercased()
    }

    static func extractParameterSizeHint(from text: String) -> String? {
        let pattern = #"(?i)(?:^|[-_\s/])(\d+(?:\.\d+)?[BM])(?:[-_\s/.]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsRange = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range]).uppercased()
    }

    static func quickSampleHash(of url: URL, fileSize: Int64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunk = 64 * 1024
        if let head = try? handle.read(upToCount: chunk), !head.isEmpty {
            hasher.update(data: head)
        }
        if fileSize > Int64(chunk) {
            let tailOffset = UInt64(max(0, fileSize - Int64(chunk)))
            try? handle.seek(toOffset: tailOffset)
            if let tail = try? handle.read(upToCount: chunk), !tail.isEmpty {
                hasher.update(data: tail)
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func computeSHA256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
