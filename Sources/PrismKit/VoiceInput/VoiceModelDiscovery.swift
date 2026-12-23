// SPDX-License-Identifier: MIT

import Foundation

struct VoiceDiscoveryResult: Equatable, Sendable {
    var appleLanguages: [VoiceAppleLanguageStatus]
    var models: [VoiceDiscoveredASRModel]
    var hasOpenBotSenseVoice: Bool
}

struct VoiceDiscoveryDirectories: Sendable {
    var openBotRuntimes: URL
    var managedModels: URL
    var huggingFaceHub: URL
    var modelScopeHub: URL
    var whisperCache: URL
    var customDirectories: [URL]

    static func defaultDirectories(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appSupportBase: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        customPaths: [String] = []
    ) -> VoiceDiscoveryDirectories {
        VoiceDiscoveryDirectories(
            openBotRuntimes: VoicePaths.openBotModelsDirectory(homeDirectory: homeDirectory),
            managedModels: VoicePaths.managedModelsDirectory(appSupportBase: appSupportBase),
            huggingFaceHub: homeDirectory.appendingPathComponent(".cache/huggingface/hub", isDirectory: true),
            modelScopeHub: homeDirectory.appendingPathComponent(".cache/modelscope/hub", isDirectory: true),
            whisperCache: homeDirectory.appendingPathComponent(".cache/whisper", isDirectory: true),
            customDirectories: customPaths.compactMap {
                let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed, isDirectory: true)
            }
        )
    }
}

enum VoiceModelDiscovery {
    static func discoverAll(
        directories: VoiceDiscoveryDirectories = .defaultDirectories(),
        customModels: [VoiceCustomModelRecord] = [],
        includeAppleLanguages: Bool = true
    ) async -> VoiceDiscoveryResult {
        let apple: [VoiceAppleLanguageStatus] = includeAppleLanguages
            ? await AppleSpeechEngine.inspectAvailableLanguages()
            : []

        let models = scanLocalModels(directories: directories, customModels: customModels)
        let hasOpenBotSenseVoice = models.contains {
            $0.origin == .openBotRuntime && $0.architecture == .senseVoice && $0.isReady
        }
        return VoiceDiscoveryResult(
            appleLanguages: apple,
            models: models,
            hasOpenBotSenseVoice: hasOpenBotSenseVoice
        )
    }

    static func scanLocalModels(
        directories: VoiceDiscoveryDirectories,
        customModels: [VoiceCustomModelRecord] = []
    ) -> [VoiceDiscoveredASRModel] {
        var discovered: [VoiceDiscoveredASRModel] = []
        var seenPaths = Set<String>()

        func appendCandidate(url: URL, origin: VoiceModelOrigin) {
            let stdPath = url.standardizedFileURL.path
            guard !seenPaths.contains(stdPath) else { return }
            let report = LocalModelInspector.inspect(path: stdPath)
            if report.isExcludedNonASR { return }
            guard let arch = report.architecture else { return }

            let selection: VoiceASRSourceSelection
            let id: String
            switch origin {
            case .openBotRuntime:
                id = url.lastPathComponent
                selection = .openBotLocal(id: id)
            case .prismKitManaged:
                id = url.lastPathComponent
                selection = .huggingFace(repoID: restoredRepoID(from: url.lastPathComponent))
            default:
                id = stdPath
                selection = .customLocal(id: id)
            }
            seenPaths.insert(stdPath)
            discovered.append(VoiceDiscoveredASRModel(
                id: id,
                selection: selection,
                displayName: report.displayName,
                origin: origin,
                rootPath: stdPath,
                architecture: arch,
                files: report.files,
                sizeBytes: report.sizeBytes,
                isReady: report.isReady,
                missingFiles: report.missingFiles,
                diagnosticSummary: report.summary
            ))
        }

        // 1. OpenBot 只读零拷贝目录
        for child in childDirectories(of: directories.openBotRuntimes) {
            appendCandidate(url: child, origin: .openBotRuntime)
        }

        // 2. PrismKit 托管下载目录
        for child in childDirectories(of: directories.managedModels) {
            appendCandidate(url: child, origin: .prismKitManaged)
        }

        // 3. 手动导入/纠偏登记的模型（优先保留手动覆盖信息）
        for record in customModels {
            let stdPath = URL(fileURLWithPath: record.rootPath).standardizedFileURL.path
            let report = LocalModelInspector.inspect(
                path: stdPath,
                displayNameOverride: record.displayName,
                overrideArchitecture: record.architectureOverride,
                overrides: record.fileOverrides
            )
            seenPaths.insert(stdPath)
            discovered.append(VoiceDiscoveredASRModel(
                id: record.id,
                selection: .customLocal(id: record.id),
                displayName: report.displayName,
                origin: .manualImport,
                rootPath: stdPath,
                architecture: report.architecture ?? .unsupportedFormat,
                files: report.files,
                sizeBytes: report.sizeBytes,
                isReady: report.isReady,
                missingFiles: report.missingFiles,
                diagnosticSummary: report.summary
            ))
        }

        // 4. Hugging Face Hub 缓存（仅收录通过 ASR 签名的模型）
        for child in childDirectories(of: directories.huggingFaceHub) where child.lastPathComponent.hasPrefix("models--") {
            appendCandidate(url: child, origin: .huggingFaceCache)
        }

        // 5. ModelScope Hub 缓存
        for child in childDirectories(of: directories.modelScopeHub) {
            appendCandidate(url: child, origin: .modelScopeCache)
        }

        // 6. Whisper 本地缓存（检测 ggml-*.bin 标明暂不支持）
        for item in childItems(of: directories.whisperCache) {
            let name = item.lastPathComponent.lowercased()
            if name.hasPrefix("ggml-") && name.hasSuffix(".bin") {
                let stdPath = item.standardizedFileURL.path
                if seenPaths.insert(stdPath).inserted {
                    let report = LocalModelInspector.inspect(path: stdPath)
                    discovered.append(VoiceDiscoveredASRModel(
                        id: stdPath,
                        selection: .customLocal(id: stdPath),
                        displayName: report.displayName,
                        origin: .whisperCache,
                        rootPath: stdPath,
                        architecture: .unsupportedFormat,
                        files: report.files,
                        sizeBytes: report.sizeBytes,
                        isReady: false,
                        missingFiles: [],
                        diagnosticSummary: report.summary
                    ))
                }
            } else {
                appendCandidate(url: item, origin: .whisperCache)
            }
        }

        // 7. 用户自定义扫描目录
        for customDir in directories.customDirectories {
            appendCandidate(url: customDir, origin: .customDirectory)
            for child in childDirectories(of: customDir) {
                appendCandidate(url: child, origin: .customDirectory)
            }
        }

        return discovered.sorted { lhs, rhs in
            if lhs.isReady != rhs.isReady { return lhs.isReady && !rhs.isReady }
            let lp = originPriority(lhs.origin)
            let rp = originPriority(rhs.origin)
            if lp != rp { return lp < rp }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    private static func originPriority(_ origin: VoiceModelOrigin) -> Int {
        switch origin {
        case .openBotRuntime: 0
        case .prismKitManaged: 1
        case .manualImport: 2
        case .customDirectory: 3
        case .huggingFaceCache: 4
        case .modelScopeCache: 5
        case .whisperCache: 6
        case .appleBuiltIn: 7
        }
    }

    private static func childDirectories(of root: URL) -> [URL] {
        childItems(of: root).filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    private static func childItems(of root: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
    }

    private static func restoredRepoID(from sanitized: String) -> String {
        if let idx = sanitized.range(of: "__") {
            return sanitized.replacingOccurrences(of: "__", with: "/")
        }
        return sanitized
    }
}
