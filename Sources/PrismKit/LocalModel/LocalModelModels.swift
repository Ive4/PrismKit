// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI

// MARK: - Persistent Local Model Configuration

enum LocalMLXEnginePreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case vllmMLX = "vllm_mlx"
    case omlx
    case mlxLM = "mlx_lm"

    var id: Self { self }

    var title: String {
        switch self {
        case .auto: L("自动优选（vllm-mlx / oMLX / mlx-lm）")
        case .vllmMLX: "vllm-mlx"
        case .omlx: "oMLX"
        case .mlxLM: "mlx-lm / mlx-vlm"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: L("自动优选")
        case .vllmMLX: "vllm-mlx"
        case .omlx: "oMLX"
        case .mlxLM: "mlx-lm"
        }
    }
}

enum LocalHFMirrorMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case hfMirror = "hf_mirror"
    case official
    case custom

    var id: Self { self }

    var title: String {
        switch self {
        case .hfMirror: "HF-Mirror"
        case .official: L("官方源")
        case .custom: L("自定义")
        }
    }
}

struct LocalModelConfig: Codable, Equatable, Sendable {
    var enabled = true
    var gatewayAutoStart = true
    var gatewayPort = 11435
    var openShortcut: WinShortcut?
    var modelsDirectory = ""
    var extraScanDirectories: [String] = []
    var scanExternalCaches = true
    var ignoredUnmanagedPaths: [String] = []
    var preferredMLXEngine: LocalMLXEnginePreference = .auto
    var customLlamaServerPath = ""
    var customMLXExecutablePath = ""
    var activeToolModelID = ""
    var activeVisionModelID = ""
    var idleUnloadEnabled = true
    var idleTimeoutSeconds = 300
    var unloadOnMemoryPressure = true
    var stopWorkersOnQuit = true
    var disableThinkingForToolAlias = true
    var contextLength = 16384
    var hfMirrorMode: LocalHFMirrorMode = .hfMirror
    var customHFMirrorURL = "https://hf-mirror.com"
    var almaAPIBaseURL = "http://127.0.0.1:23001"

    static let defaultGatewayPort = 11435
    static let defaultAlmaAPIBaseURL = "http://127.0.0.1:23001"
    static let defaultHFMirrorURL = "https://hf-mirror.com"
    static let officialHFURL = "https://huggingface.co"
    static let toolAlias = "local-tool"
    static let visionAlias = "local-vision"

    static func normalizeModelID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("mlx:") {
            return "mlx-" + trimmed.dropFirst(4)
        }
        if trimmed.hasPrefix("gguf:") {
            return "gguf-" + trimmed.dropFirst(5)
        }
        return trimmed
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LocalModelConfig()
        enabled = c.value(.enabled, default: d.enabled)
        gatewayAutoStart = c.value(.gatewayAutoStart, default: d.gatewayAutoStart)
        gatewayPort = min(max(c.value(.gatewayPort, default: d.gatewayPort), 1024), 65535)
        openShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .openShortcut)
        modelsDirectory = c.value(.modelsDirectory, default: d.modelsDirectory)
        extraScanDirectories = c.value(.extraScanDirectories, default: d.extraScanDirectories)
        scanExternalCaches = c.value(.scanExternalCaches, default: d.scanExternalCaches)
        ignoredUnmanagedPaths = c.value(.ignoredUnmanagedPaths, default: d.ignoredUnmanagedPaths)
        preferredMLXEngine = c.value(.preferredMLXEngine, default: d.preferredMLXEngine)
        customLlamaServerPath = c.value(.customLlamaServerPath, default: d.customLlamaServerPath)
        customMLXExecutablePath = c.value(.customMLXExecutablePath, default: d.customMLXExecutablePath)
        activeToolModelID = Self.normalizeModelID(c.value(.activeToolModelID, default: d.activeToolModelID))
        activeVisionModelID = Self.normalizeModelID(c.value(.activeVisionModelID, default: d.activeVisionModelID))
        idleUnloadEnabled = c.value(.idleUnloadEnabled, default: d.idleUnloadEnabled)
        idleTimeoutSeconds = min(max(c.value(.idleTimeoutSeconds, default: d.idleTimeoutSeconds), 60), 3600)
        unloadOnMemoryPressure = c.value(.unloadOnMemoryPressure, default: d.unloadOnMemoryPressure)
        stopWorkersOnQuit = c.value(.stopWorkersOnQuit, default: d.stopWorkersOnQuit)
        disableThinkingForToolAlias = c.value(.disableThinkingForToolAlias, default: d.disableThinkingForToolAlias)
        contextLength = min(max(c.value(.contextLength, default: d.contextLength), 2048), 131072)
        hfMirrorMode = c.value(.hfMirrorMode, default: d.hfMirrorMode)
        customHFMirrorURL = c.value(.customHFMirrorURL, default: d.customHFMirrorURL)
        almaAPIBaseURL = c.value(.almaAPIBaseURL, default: d.almaAPIBaseURL)
    }

    var resolvedModelsDirectoryURL: URL {
        let trimmed = modelsDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("PrismKit/Models", isDirectory: true)
    }

    var resolvedHFMirrorBaseURL: String {
        let raw: String
        switch hfMirrorMode {
        case .hfMirror:
            raw = Self.defaultHFMirrorURL
        case .official:
            raw = Self.officialHFURL
        case .custom:
            let trimmed = customHFMirrorURL.trimmingCharacters(in: .whitespacesAndNewlines)
            raw = trimmed.isEmpty ? Self.defaultHFMirrorURL : trimmed
        }
        let noTrailing = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        if noTrailing.hasPrefix("http://") || noTrailing.hasPrefix("https://") {
            return noTrailing
        }
        return Self.defaultHFMirrorURL
    }

    var resolvedGatewayBaseURL: String {
        "http://127.0.0.1:\(min(max(gatewayPort, 1024), 65535))/v1"
    }

    var resolvedAlmaAPIBaseURL: String {
        let trimmed = almaAPIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? Self.defaultAlmaAPIBaseURL : trimmed
        return base.hasSuffix("/") ? String(base.dropLast()) : base
    }
}

// MARK: - Workbench Sections & Filters

enum LocalModelWorkbenchSection: String, CaseIterable, Identifiable, Sendable {
    case installed
    case explore
    case discovery
    case benchmark

    var id: Self { self }

    var title: String {
        switch self {
        case .installed: L("已安装模型")
        case .explore: L("探索与下载")
        case .discovery: L("本机扫描与空间")
        case .benchmark: L("试聊与测速")
        }
    }

    var symbol: String {
        switch self {
        case .installed: "shippingbox.fill"
        case .explore: "arrow.down.circle.fill"
        case .discovery: "internaldrive.fill"
        case .benchmark: "gauge.with.dots.needle.67percent"
        }
    }

    var tint: Color {
        switch self {
        case .installed: .purple
        case .explore: .blue
        case .discovery: .teal
        case .benchmark: .orange
        }
    }
}

enum LocalModelBackend: String, Codable, CaseIterable, Identifiable, Sendable {
    case mlx
    case llamaCpp = "llama_cpp"

    var id: Self { self }

    var title: String {
        switch self {
        case .mlx: "MLX"
        case .llamaCpp: "llama.cpp"
        }
    }

    var shortBadge: String {
        switch self {
        case .mlx: "MLX"
        case .llamaCpp: "GGUF"
        }
    }
}

enum LocalModelFormatFilter: String, Codable, CaseIterable, Identifiable, Sendable {
    case all
    case mlx
    case gguf

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .mlx: "MLX"
        case .gguf: "GGUF"
        }
    }
}

enum LocalModelRegistrySource: String, Codable, CaseIterable, Identifiable, Sendable {
    case huggingface
    case modelscope

    var id: Self { self }

    var title: String {
        switch self {
        case .huggingface: "Hugging Face"
        case .modelscope: L("ModelScope 魔搭")
        }
    }

    var shortBadge: String {
        switch self {
        case .huggingface: "HF"
        case .modelscope: L("魔搭")
        }
    }
}

enum LocalModelSortOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case downloads
    case recent
    case likes

    var id: Self { self }

    var title: String {
        switch self {
        case .downloads: L("热门下载")
        case .recent: L("最近更新")
        case .likes: L("最多点赞")
        }
    }

    var hfSortKey: String {
        switch self {
        case .downloads: "downloads"
        case .recent: "lastModified"
        case .likes: "likes"
        }
    }

    var modelScopeSortKey: String {
        switch self {
        case .downloads: "DownloadsCount"
        case .recent: "GmtModified"
        case .likes: "StarsCount"
        }
    }
}

// MARK: - Memory Fit Estimation

enum LocalMemoryFitLevel: Equatable, Sendable {
    case comfortable(Double)
    case tight(Double)
    case exceeds(Double)

    var ratio: Double {
        switch self {
        case .comfortable(let r), .tight(let r), .exceeds(let r): r
        }
    }

    var isExceeds: Bool {
        if case .exceeds = self { return true }
        return false
    }

    static func estimatedPeakBytes(forModelBytes sizeBytes: Int64) -> Int64 {
        let clamped = max(0, sizeBytes)
        return Int64(Double(clamped) * 1.22) + 768 * 1024 * 1024
    }

    static func evaluate(
        modelBytes: Int64,
        totalMemoryBytes: Int64 = Int64(ProcessInfo.processInfo.physicalMemory)
    ) -> LocalMemoryFitLevel {
        let peak = estimatedPeakBytes(forModelBytes: modelBytes)
        let denom = max(Int64(1), totalMemoryBytes)
        let ratio = Double(peak) / Double(denom)
        if ratio < 0.65 {
            return .comfortable(ratio)
        } else if ratio <= 0.85 {
            return .tight(ratio)
        } else {
            return .exceeds(ratio)
        }
    }
}

// MARK: - Installed & Running Models

struct LocalInstalledModel: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var displayName: String
    var backend: LocalModelBackend
    var canonicalPath: String
    var mmprojPath: String?
    var sizeBytes: Int64
    var architecture: String?
    var quantization: String?
    var parameterSize: String?
    var contextLength: Int?
    var supportsVision: Bool
    var supportsTools: Bool
    var capabilities: [LocalModelCapability]
    var architectureDensity: LocalModelDensity
    var activeParameterSize: String?
    var expertCount: Int?
    var activeExpertCount: Int?
    var traits: [LocalModelTrait]
    var sourceOrigin: String
    var sourceRepo: String?
    var isReadonlyExternal: Bool
    var enabled: Bool
    var discoveredAt: Date
    var sha256: String?
    var shardCount: Int

    init(
        id: String,
        displayName: String,
        backend: LocalModelBackend,
        canonicalPath: String,
        mmprojPath: String? = nil,
        sizeBytes: Int64,
        architecture: String? = nil,
        quantization: String? = nil,
        parameterSize: String? = nil,
        contextLength: Int? = nil,
        supportsVision: Bool = false,
        supportsTools: Bool = false,
        capabilities: [LocalModelCapability] = [],
        architectureDensity: LocalModelDensity = .unknown,
        activeParameterSize: String? = nil,
        expertCount: Int? = nil,
        activeExpertCount: Int? = nil,
        traits: [LocalModelTrait] = [],
        sourceOrigin: String,
        sourceRepo: String? = nil,
        isReadonlyExternal: Bool = false,
        enabled: Bool = true,
        discoveredAt: Date = Date(),
        sha256: String? = nil,
        shardCount: Int = 1
    ) {
        self.id = id
        self.displayName = displayName
        self.backend = backend
        self.canonicalPath = canonicalPath
        self.mmprojPath = mmprojPath
        self.sizeBytes = sizeBytes
        self.architecture = architecture
        self.quantization = quantization
        self.parameterSize = parameterSize
        self.contextLength = contextLength
        self.supportsVision = supportsVision
        self.supportsTools = supportsTools
        self.capabilities = capabilities
        self.architectureDensity = architectureDensity
        self.activeParameterSize = activeParameterSize
        self.expertCount = expertCount
        self.activeExpertCount = activeExpertCount
        self.traits = traits
        self.sourceOrigin = sourceOrigin
        self.sourceRepo = sourceRepo
        self.isReadonlyExternal = isReadonlyExternal
        self.enabled = enabled
        self.discoveredAt = discoveredAt
        self.sha256 = sha256
        self.shardCount = max(1, shardCount)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = c.value(.displayName, default: id)
        backend = c.value(.backend, default: .llamaCpp)
        canonicalPath = c.value(.canonicalPath, default: "")
        mmprojPath = try? c.decodeIfPresent(String.self, forKey: .mmprojPath)
        sizeBytes = c.value(.sizeBytes, default: 0)
        architecture = try? c.decodeIfPresent(String.self, forKey: .architecture)
        quantization = try? c.decodeIfPresent(String.self, forKey: .quantization)
        parameterSize = try? c.decodeIfPresent(String.self, forKey: .parameterSize)
        contextLength = try? c.decodeIfPresent(Int.self, forKey: .contextLength)
        supportsVision = c.value(.supportsVision, default: false)
        supportsTools = c.value(.supportsTools, default: false)
        let decodedCaps = c.value(.capabilities, default: [LocalModelCapability]())
        if decodedCaps.isEmpty {
            var fallback: [LocalModelCapability] = [.text]
            if supportsVision { fallback.append(.vision) }
            if supportsTools { fallback.append(.tools) }
            capabilities = fallback
        } else {
            capabilities = decodedCaps
        }
        architectureDensity = c.value(.architectureDensity, default: .unknown)
        activeParameterSize = try? c.decodeIfPresent(String.self, forKey: .activeParameterSize)
        expertCount = try? c.decodeIfPresent(Int.self, forKey: .expertCount)
        activeExpertCount = try? c.decodeIfPresent(Int.self, forKey: .activeExpertCount)
        traits = c.value(.traits, default: [LocalModelTrait]())
        sourceOrigin = c.value(.sourceOrigin, default: "managed")
        sourceRepo = try? c.decodeIfPresent(String.self, forKey: .sourceRepo)
        isReadonlyExternal = c.value(.isReadonlyExternal, default: false)
        enabled = c.value(.enabled, default: true)
        discoveredAt = c.value(.discoveredAt, default: Date())
        sha256 = try? c.decodeIfPresent(String.self, forKey: .sha256)
        shardCount = max(1, c.value(.shardCount, default: 1))
    }

    var effectiveCapabilities: [LocalModelCapability] {
        if !capabilities.isEmpty { return capabilities }
        var derived: [LocalModelCapability] = [.text]
        if supportsVision { derived.append(.vision) }
        if supportsTools { derived.append(.tools) }
        return derived
    }

    var pickerSummaryLabel: String {
        var parts: [String] = [displayName, backend.shortBadge]
        let capText = effectiveCapabilities.prefix(3).map(\.title).joined(separator: "/")
        if !capText.isEmpty {
            parts.append(capText)
        }
        if let densityText = architectureDensity.badgeText(
            activeParameterSize: activeParameterSize,
            expertCount: expertCount,
            activeExpertCount: activeExpertCount
        ) {
            parts.append(densityText)
        }
        return parts.joined(separator: " · ")
    }

    static func conciseDisplayTitle(from raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }
        if result.contains("/") {
            let parts = result.split(separator: "/").map(String.init).filter { !$0.isEmpty }
            if let leaf = parts.last {
                result = leaf
            }
        }
        if result.contains("--") {
            let parts = result.components(separatedBy: "--").filter { !$0.isEmpty }
            if let leaf = parts.last {
                result = leaf
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"[-_](?:mlx|gguf)$"#, options: [.caseInsensitive]) {
            let range = NSRange(result.startIndex..., in: result)
            let stripped = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
            if !stripped.isEmpty {
                result = stripped
            }
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "-_ \t"))
    }

    static func shortBadgeTitle(from raw: String) -> String {
        var result = conciseDisplayTitle(from: raw)
        guard !result.isEmpty else { return "" }
        if let moeRegex = try? NSRegularExpression(pattern: #"[-_]A\d+(?:\.\d+)?B\b"#, options: [.caseInsensitive]) {
            let range = NSRange(result.startIndex..., in: result)
            result = moeRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        if let suffixRegex = try? NSRegularExpression(pattern: #"[-_](?:instruct|chat)\b"#, options: [.caseInsensitive]) {
            let range = NSRange(result.startIndex..., in: result)
            result = suffixRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        if let dupHyphenRegex = try? NSRegularExpression(pattern: #"-{2,}"#) {
            let range = NSRange(result.startIndex..., in: result)
            result = dupHyphenRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "-")
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-_ \t"))
        return trimmed.isEmpty ? conciseDisplayTitle(from: raw) : trimmed
    }

    var conciseDisplayName: String {
        Self.conciseDisplayTitle(from: displayName)
    }

    var shortBadgeName: String {
        Self.shortBadgeTitle(from: displayName)
    }

    var originDisplayName: String {
        switch sourceOrigin {
        case "managed": L("PrismKit 托管库")
        case "hf_cache": "Hugging Face Cache"
        case "lm_studio": "LM Studio"
        case "llama_cache": "llama.cpp Cache"
        case "custom_import": L("本地导入")
        case "custom_scan": L("自定义扫描目录")
        default: sourceOrigin
        }
    }
}

struct LocalRunningWorker: Identifiable, Equatable, Sendable {
    var id: String { modelID }
    let modelID: String
    let displayName: String
    let backend: LocalModelBackend
    let engineLabel: String
    let pid: Int32
    let port: Int
    var rssBytes: Int64
    let contextLength: Int
    var activeRequests: Int
    let startedAt: Date
    var lastUsedAt: Date
    var lastTokensPerSec: Double?

    func remainingIdleSeconds(now: Date, timeoutSeconds: Int) -> Int {
        guard activeRequests == 0 else { return timeoutSeconds }
        let elapsed = max(0, now.timeIntervalSince(lastUsedAt))
        return max(0, timeoutSeconds - Int(elapsed.rounded(.down)))
    }

    func remainingIdleText(now: Date, timeoutSeconds: Int) -> String {
        let secs = remainingIdleSeconds(now: now, timeoutSeconds: timeoutSeconds)
        if secs >= 60 {
            let m = secs / 60
            let s = secs % 60
            return s == 0 ? "\(m)m" : "\(m)m \(s)s"
        }
        return "\(secs)s"
    }
}

struct LocalRuntimeStatus: Equatable, Sendable {
    var llamaServerPath: String?
    var llamaServerVersion: String?
    var mlxEngineKind: LocalMLXEnginePreference?
    var mlxExecutablePath: String?
    var mlxEngineLabel: String?
    var mlxPythonPath: String?
    var mlxVLMServerPath: String? = nil
    var hasMLXVLM: Bool = false
    var uvPath: String?
    var brewPath: String?

    var hasLlamaCpp: Bool { llamaServerPath != nil }
    var hasMLX: Bool { mlxExecutablePath != nil }
}

// MARK: - Discovery & Space Health

struct LocalUnmanagedCandidate: Identifiable, Equatable, Sendable {
    var id: String { canonicalPath }
    let displayName: String
    let backend: LocalModelBackend
    let canonicalPath: String
    let mmprojPath: String?
    let sizeBytes: Int64
    let architecture: String?
    let quantization: String?
    let parameterSize: String?
    let contextLength: Int?
    let supportsVision: Bool
    let supportsTools: Bool
    var capabilities: [LocalModelCapability] = []
    var architectureDensity: LocalModelDensity = .unknown
    var activeParameterSize: String? = nil
    var expertCount: Int? = nil
    var activeExpertCount: Int? = nil
    var traits: [LocalModelTrait] = []
    let sourceOrigin: String
    let sourceRepo: String?
    let shardCount: Int

    var originDisplayName: String {
        switch sourceOrigin {
        case "hf_cache": "Hugging Face Cache"
        case "lm_studio": "LM Studio"
        case "llama_cache": "llama.cpp Cache"
        case "custom_scan": L("自定义扫描目录")
        default: sourceOrigin
        }
    }
}

struct LocalDuplicateWeightGroup: Identifiable, Equatable, Sendable {
    var id: String { sha256 }
    let sha256: String
    let keepPath: String
    let duplicatePaths: [String]
    let fileSizeBytes: Int64

    var reclaimableBytes: Int64 {
        fileSizeBytes * Int64(duplicatePaths.count)
    }
}

struct LocalPartialArtifact: Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let sizeBytes: Int64
    let modifiedAt: Date
    let isActiveDownload: Bool
}

struct LocalBrokenLink: Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let target: String
}

struct LocalSpaceHealthReport: Equatable, Sendable {
    var duplicateGroups: [LocalDuplicateWeightGroup] = []
    var partialArtifacts: [LocalPartialArtifact] = []
    var brokenLinks: [LocalBrokenLink] = []
    var scannedAt: Date = Date()

    var totalReclaimableBytes: Int64 {
        duplicateGroups.reduce(0) { $0 + $1.reclaimableBytes }
    }

    var totalPartialBytes: Int64 {
        partialArtifacts.reduce(0) { $0 + $1.sizeBytes }
    }

    var issueCount: Int {
        duplicateGroups.count + partialArtifacts.filter { !$0.isActiveDownload }.count + brokenLinks.count
    }
}

// MARK: - Remote Registry & Download Jobs

struct LocalRemoteFileSpec: Identifiable, Codable, Equatable, Sendable {
    var id: String { relativePath }
    let relativePath: String
    let downloadURL: String
    let sizeBytes: Int64
    let expectedSHA256: String?
}

struct LocalRemoteVariant: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let repoID: String
    let backend: LocalModelBackend
    let label: String
    let quantization: String?
    let sizeBytes: Int64
    let shardCount: Int
    let includesMMProj: Bool
    let files: [LocalRemoteFileSpec]

    var memoryFit: LocalMemoryFitLevel {
        LocalMemoryFitLevel.evaluate(modelBytes: sizeBytes)
    }
}

struct LocalRemoteModelCandidate: Identifiable, Equatable, Sendable {
    let id: String
    let repoID: String
    let author: String
    let title: String
    let source: LocalModelRegistrySource
    let backends: [LocalModelBackend]
    let downloads: Int
    let likes: Int
    let updatedAt: String?
    let pipelineTag: String?
    let tags: [String]
    var architecture: String? = nil
    var architectures: [String] = []
    var variants: [LocalRemoteVariant]

    var profile: LocalModelProfile {
        LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: title,
                repoID: repoID,
                architecture: architecture,
                architectures: architectures,
                pipelineTag: pipelineTag,
                tags: tags,
                hasMMProj: variants.contains(where: \.includesMMProj)
            )
        )
    }

    var capabilities: [LocalModelCapability] {
        profile.capabilities
    }

    var architectureDensity: LocalModelDensity {
        profile.density
    }

    var activeParameterSize: String? {
        profile.activeParameterSize
    }

    var traits: [LocalModelTrait] {
        profile.traits
    }

    var parameterSize: String? {
        LocalModelScanner.extractParameterSizeHint(from: repoID)
    }

    var supportsVision: Bool {
        capabilities.contains(.vision)
    }
}

enum LocalDownloadJobState: String, Codable, Equatable, Sendable {
    case queued
    case downloading
    case verifying
    case paused
    case completed
    case cancelled
    case failed

    var isActive: Bool {
        self == .queued || self == .downloading || self == .verifying
    }

    var isTerminal: Bool {
        self == .completed || self == .cancelled || self == .failed
    }
}

struct LocalModelDownloadJob: Identifiable, Equatable, Sendable {
    let id: String
    let taskUUID: UUID
    let repoID: String
    let displayTitle: String
    let source: LocalModelRegistrySource
    let backend: LocalModelBackend
    let variant: LocalRemoteVariant
    let targetPath: String
    var state: LocalDownloadJobState
    var completedBytes: Int64
    var totalBytes: Int64
    var bytesPerSec: Double
    var etaSeconds: Int64?
    var currentFileIndex: Int
    var totalFiles: Int
    var errorMessage: String?
    var statusText: String?

    var progressFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedBytes) / Double(totalBytes)))
    }
}

// MARK: - Benchmark & Telemetry

enum LocalBenchmarkPreset: String, CaseIterable, Identifiable, Sendable {
    case toolTitle
    case toolJSON
    case toolCall
    case custom

    var id: Self { self }

    var title: String {
        switch self {
        case .toolTitle: L("会话标题与标签")
        case .toolJSON: L("JSON 结构化提取")
        case .toolCall: L("工具函数调用")
        case .custom: L("自由输入")
        }
    }

    var defaultPrompt: String {
        switch self {
        case .toolTitle:
            L("请为下面这段对话生成一个不超过 12 个字的中文标题和 2 个简短标签，严格用 JSON 返回 {\"title\":\"...\",\"tags\":[...]}：\n用户：帮我把 macOS 菜单栏应用改造成按需唤醒的本地推理网关，平时不占内存，空闲五分钟自动卸载。")
        case .toolJSON:
            L("从下面文本提取关键字段，仅输出合法 JSON（键：task、runtime、idleMinutes、targetApp）：\n明天上午给 PrismKit 接入 llama.cpp 与 MLX 两个推理后端，空闲 5 分钟后自动回收内存，供 Alma 作为后台工具模型调用。")
        case .toolCall:
            L("今天杭州天气怎么样？请优先决定是否调用提供的天气查询工具。")
        case .custom:
            ""
        }
    }
}

struct LocalBenchmarkMetrics: Equatable, Sendable {
    let ttftMs: Double
    let totalMs: Double
    let loadDurationMs: Double
    let wasColdLoad: Bool
    let promptTokens: Int
    let outputTokens: Int
    let decodeTokensPerSec: Double
}

struct LocalDiagnosticLogEntry: Identifiable, Equatable, Sendable {
    let id = UUID()
    let timestamp: String
    let source: String
    let level: String
    let message: String
}

// MARK: - Alma Integration State

struct LocalAlmaConnectionStatus: Equatable, Sendable {
    var reachable = false
    var serverVersion: String?
    var providerID: String?
    var providerEnabled = false
    var currentToolModel: String?
    var currentVisionModel: String?
    var lastError: String?

    var isBoundToPrismToolAlias: Bool {
        guard let providerID, let currentToolModel else { return false }
        return currentToolModel == "\(providerID):\(LocalModelConfig.toolAlias)"
    }

    var isBoundToPrismProvider: Bool {
        guard let providerID, !providerID.isEmpty, let currentToolModel else { return false }
        return currentToolModel.hasPrefix("\(providerID):")
    }

    var isBoundToPrismVisionAlias: Bool {
        guard let providerID, let currentVisionModel else { return false }
        return currentVisionModel == "\(providerID):\(LocalModelConfig.visionAlias)"
    }
}
