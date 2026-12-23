// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI

// MARK: - Persistent Config

enum AIHFMirrorMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case official
    case hfMirror
    case custom

    var id: Self { self }

    var title: String {
        switch self {
        case .official: L("官方")
        case .hfMirror: "hf-mirror"
        case .custom: L("自定义")
        }
    }
}

enum AIKeepAliveOption: String, Codable, CaseIterable, Identifiable, Sendable {
    case immediate = "0"
    case oneMinute = "1m"
    case fiveMinutes = "5m"
    case fifteenMinutes = "15m"
    case thirtyMinutes = "30m"
    case keepForever = "-1"

    var id: Self { self }

    var title: String {
        switch self {
        case .immediate: L("用完立即卸载")
        case .oneMinute: L("1 分钟")
        case .fiveMinutes: L("5 分钟")
        case .fifteenMinutes: L("15 分钟")
        case .thirtyMinutes: L("30 分钟")
        case .keepForever: L("长期驻留")
        }
    }
}

struct AICenterConfig: Codable, Equatable, Sendable {
    var enabled = true
    var openShortcut: WinShortcut?
    var customOllamaPath = ""
    var customModelsDir = ""
    var hostURL = LocalLLMDetector.ollamaBaseURL
    var keepAlive: AIKeepAliveOption = .fiveMinutes
    var autoStartOllama = false
    var stopManagedOnQuit = true
    var httpProxy = ""
    var hfMirrorMode: AIHFMirrorMode = .hfMirror
    var customHFMirrorURL = ""
    var useMirrorDirectImport = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AICenterConfig()
        enabled = c.value(.enabled, default: d.enabled)
        openShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .openShortcut)
        customOllamaPath = c.value(.customOllamaPath, default: d.customOllamaPath)
        customModelsDir = c.value(.customModelsDir, default: d.customModelsDir)
        hostURL = c.value(.hostURL, default: d.hostURL)
        keepAlive = c.value(.keepAlive, default: d.keepAlive)
        autoStartOllama = c.value(.autoStartOllama, default: d.autoStartOllama)
        stopManagedOnQuit = c.value(.stopManagedOnQuit, default: d.stopManagedOnQuit)
        httpProxy = c.value(.httpProxy, default: d.httpProxy)
        hfMirrorMode = c.value(.hfMirrorMode, default: d.hfMirrorMode)
        customHFMirrorURL = c.value(.customHFMirrorURL, default: d.customHFMirrorURL)
        useMirrorDirectImport = c.value(.useMirrorDirectImport, default: d.useMirrorDirectImport)
    }

    var resolvedHFMirrorURL: String? {
        switch hfMirrorMode {
        case .official: return nil
        case .hfMirror: return HuggingFaceDownloader.mirrorChinaEndpoint
        case .custom:
            let trimmed = customHFMirrorURL.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }
}

// MARK: - Navigation & Enums

enum AIWorkbenchDomain: String, CaseIterable, Identifiable, Sendable {
    case localModels
    case skills
    case mcp
    case agents
    case memoryAndSessions

    var id: Self { self }

    var title: String {
        switch self {
        case .localModels: L("本地模型")
        case .skills: L("Skill 管理")
        case .mcp: L("MCP 管理")
        case .agents: L("Agent 设置")
        case .memoryAndSessions: L("记忆与会话")
        }
    }

    var symbol: String {
        switch self {
        case .localModels: "cpu.fill"
        case .skills: "square.stack.3d.up.fill"
        case .mcp: "cable.connector.horizontal"
        case .agents: "slider.horizontal.3"
        case .memoryAndSessions: "brain.head.profile"
        }
    }

    var tint: Color {
        switch self {
        case .localModels: .purple
        case .skills: .blue
        case .mcp: .teal
        case .agents: .indigo
        case .memoryAndSessions: .orange
        }
    }

    var isPlannedPlaceholder: Bool {
        false
    }
}

enum AIMemorySegment: String, CaseIterable, Identifiable, Sendable {
    case core
    case vault
    case inbox
    case sessions
    case bridge

    var id: Self { self }

    var title: String {
        switch self {
        case .core: L("核心记忆")
        case .vault: L("记忆库")
        case .inbox: L("待审")
        case .sessions: L("跨工具会话")
        case .bridge: L("接入桥接")
        }
    }
}

enum AILocalModelsSegment: String, CaseIterable, Identifiable, Sendable {
    case hub
    case unmanaged
    case health
    case explore
    case benchmark

    var id: Self { self }

    var title: String {
        switch self {
        case .hub: L("已纳管中央库")
        case .unmanaged: L("未纳管发现")
        case .health: L("重复与空间体检")
        case .explore: L("探索与下载")
        case .benchmark: L("轻量试聊测速")
        }
    }

    var shortTitle: String {
        switch self {
        case .hub: L("中央库")
        case .unmanaged: L("未纳管")
        case .health: L("体检")
        case .explore: L("探索")
        case .benchmark: L("测速")
        }
    }
}

enum AIModelRegistrySource: String, Codable, CaseIterable, Identifiable, Sendable {
    case ollama
    case huggingface
    case modelscope
    case local

    static let browsableCases: [AIModelRegistrySource] = [.ollama, .huggingface, .modelscope]

    var id: Self { self }

    var title: String {
        switch self {
        case .ollama: L("Ollama 官方库")
        case .huggingface: "Hugging Face"
        case .modelscope: L("魔搭 ModelScope")
        case .local: L("本地")
        }
    }

    var shortBadge: String {
        switch self {
        case .ollama: L("官方")
        case .huggingface: "HF"
        case .modelscope: L("魔搭")
        case .local: L("本地")
        }
    }
}

enum AIModelSortOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case popular
    case newest

    var id: Self { self }

    var title: String {
        switch self {
        case .popular: L("热门")
        case .newest: L("最新")
        }
    }
}

enum AIModelScenarioFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case recommended
    case vision
    case tools
    case thinking
    case lightweight
    case embedding

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .recommended: L("热门推荐")
        case .vision: L("视觉多模态")
        case .tools: L("工具调用")
        case .thinking: L("深度思考")
        case .lightweight: L("轻量 1-4B")
        case .embedding: "Embedding"
        }
    }

    var apiValue: String? {
        self == .all ? nil : rawValue
    }

    func matches(tags: [String]) -> Bool {
        guard let apiValue else { return true }
        return tags.contains { $0.lowercased() == apiValue }
    }
}

enum AIBenchmarkPreset: String, CaseIterable, Identifiable, Sendable {
    case voicePolish
    case translation
    case structuredJSON
    case freeChat

    var id: Self { self }

    var title: String {
        switch self {
        case .voicePolish: L("语音润色实测")
        case .translation: L("中英翻译实测")
        case .structuredJSON: L("结构化 JSON")
        case .freeChat: L("自由测试")
        }
    }

    var systemPrompt: String? {
        switch self {
        case .voicePolish:
            VoiceAIPolisher.systemPrompt(for: .standard)
        case .translation:
            "You are a concise, accurate bilingual translator. Translate Chinese to English or English to Chinese, preserving technical terms verbatim. Output only the translation."
        case .structuredJSON:
            "Extract key structured fields from the user text and output ONLY valid compact JSON with keys: task, date, time, action."
        case .freeChat:
            nil
        }
    }

    var sampleInput: String {
        switch self {
        case .voicePolish:
            L("嗯那个就是帮我把明天上午十点的产品评审改到下午两点，然后顺便发一下邮件通知大家。")
        case .translation:
            L("我们在 macOS 上通过本地回环 HTTP 与 SSE 协议接入轻量 Rust Sidecar 引擎。")
        case .structuredJSON:
            L("明天下午三点半在二楼会议室和设计同学评审 AI 工作台界面。")
        case .freeChat:
            L("用两句话解释为什么量化模型适合本地笔记本运行。")
        }
    }
}

// MARK: - Unified Two-Layer Status

enum AICoreConnectionState: Equatable, Sendable {
    case starting
    case connected(pid: Int, port: Int, version: String)
    case missing
    case crashed(reason: String)
    case ipcRefused(reason: String)
}

enum AIRuntimeOwnership: String, Codable, Equatable, Sendable {
    case notInstalled = "not_installed"
    case stopped
    case starting
    case managed
    case attached
    case error
}

enum AIUnifiedServiceStatus: Equatable, Sendable {
    case bootingCore
    case coreUnavailable(reason: String, isMissing: Bool)
    case ollamaNotInstalled
    case ollamaStopped(offlineCount: Int)
    case ollamaStarting
    case runningManaged(hotCount: Int, vramBytes: Int64)
    case attachedExternal(hotCount: Int, vramBytes: Int64)
    case error(message: String)

    static func resolve(
        core: AICoreConnectionState,
        runtime: AIRuntimeStatus?,
        runningModels: [AIRunningModelState],
        offlineCount: Int
    ) -> AIUnifiedServiceStatus {
        switch core {
        case .starting:
            return .bootingCore
        case .missing:
            return .coreUnavailable(reason: L("未找到 prism-ai 核心组件。"), isMissing: true)
        case .crashed(let reason):
            return .coreUnavailable(reason: reason, isMissing: false)
        case .ipcRefused(let reason):
            return .coreUnavailable(reason: reason, isMissing: false)
        case .connected:
            break
        }

        guard let runtime else {
            return .bootingCore
        }
        let hotCount = runningModels.count
        let vramBytes = runningModels.reduce(Int64(0)) { $0 + max($1.sizeVramBytes, $1.sizeBytes) }

        switch runtime.ownership {
        case .notInstalled:
            return .ollamaNotInstalled
        case .stopped:
            return .ollamaStopped(offlineCount: offlineCount)
        case .starting:
            return .ollamaStarting
        case .managed:
            return .runningManaged(hotCount: hotCount, vramBytes: vramBytes)
        case .attached:
            return .attachedExternal(hotCount: hotCount, vramBytes: vramBytes)
        case .error:
            return .error(message: runtime.errorMessage ?? L("Ollama 启动失败"))
        }
    }

    var isOllamaRunning: Bool {
        switch self {
        case .runningManaged, .attachedExternal: true
        default: false
        }
    }

    var hotModelCount: Int {
        switch self {
        case .runningManaged(let count, _), .attachedExternal(let count, _): count
        default: 0
        }
    }

    var shortLabel: String {
        switch self {
        case .bootingCore: L("正在准备 AI 引擎…")
        case .coreUnavailable: L("AI 核心引擎未就绪")
        case .ollamaNotInstalled: L("未检测到 Ollama CLI")
        case .ollamaStopped: L("Ollama 未启动")
        case .ollamaStarting: L("正在启动 Ollama…")
        case .runningManaged: L("运行中 · 托管实例")
        case .attachedExternal: L("已附着 · 外部")
        case .error: L("Ollama 启动失败")
        }
    }
}

// MARK: - Memory Fit Assessment

enum AIMemoryFitLevel: Equatable, Sendable {
    case comfortable(ratio: Double)
    case tight(ratio: Double)
    case exceeds(ratio: Double)

    static func evaluate(estimatedRunBytes: Int64, totalMemoryBytes: Int64) -> AIMemoryFitLevel {
        guard totalMemoryBytes > 0 else { return .tight(ratio: 0) }
        let ratio = Double(estimatedRunBytes) / Double(totalMemoryBytes)
        if ratio <= 0.60 { return .comfortable(ratio: ratio) }
        if ratio <= 0.85 { return .tight(ratio: ratio) }
        return .exceeds(ratio: ratio)
    }

    static func from(rawLevel: String, ratio: Double) -> AIMemoryFitLevel {
        switch rawLevel {
        case "recommended": .comfortable(ratio: ratio)
        case "tight": .tight(ratio: ratio)
        case "not_recommended", "exceeds": .exceeds(ratio: ratio)
        default: .tight(ratio: ratio)
        }
    }

    var isExceeds: Bool {
        if case .exceeds = self { return true }
        return false
    }
}

// MARK: - Protocol v1 DTOs

struct AISidecarHandshake: Codable, Equatable, Sendable {
    let protocolVersion: String
    let pid: Int
    let port: Int
    let token: String

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case pid, port, token
    }
}

struct AISystemHello: Codable, Equatable, Sendable {
    let protocolVersion: String
    let coreVersion: String
    let pid: Int
    let os: String
    let arch: String
    let capabilities: [String]

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case coreVersion = "core_version"
        case pid, os, arch, capabilities
    }
}

struct AIHardwareInfo: Codable, Equatable, Sendable {
    let totalMemoryBytes: Int64
    let safeMemoryBudgetBytes: Int64
    let availableDiskBytes: Int64
    let isAppleSilicon: Bool
    let memoryLabel: String

    enum CodingKeys: String, CodingKey {
        case totalMemoryBytes = "total_memory_bytes"
        case safeMemoryBudgetBytes = "safe_memory_budget_bytes"
        case availableDiskBytes = "available_disk_bytes"
        case isAppleSilicon = "is_apple_silicon"
        case memoryLabel = "memory_label"
    }

    var totalMemoryGB: Int {
        Int((Double(totalMemoryBytes) / 1_073_741_824.0).rounded())
    }
}

struct AIRuntimeStatus: Codable, Equatable, Sendable {
    let cliPath: String?
    let hostURL: String
    let ownership: AIRuntimeOwnership
    let pid: Int?
    let version: String?
    let hasDesktopConflict: Bool
    let systemdManaged: Bool
    let lmStudioDetected: Bool
    let errorMessage: String?

    enum CodingKeys: String, CodingKey {
        case cliPath = "cli_path"
        case hostURL = "host_url"
        case ownership, pid, version
        case hasDesktopConflict = "has_desktop_conflict"
        case systemdManaged = "systemd_managed"
        case lmStudioDetected = "lm_studio_detected"
        case errorMessage = "error_message"
    }
}

struct AIInstalledModel: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let source: AIModelRegistrySource
    let sizeBytes: Int64
    let parameterSize: String?
    let quantization: String?
    let family: String?
    let contextLength: Int64?
    let capabilities: [String]
    let modifiedAt: String?
    let offlineReadOnly: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, source
        case sizeBytes = "size_bytes"
        case parameterSize = "parameter_size"
        case quantization, family
        case contextLength = "context_length"
        case capabilities
        case modifiedAt = "modified_at"
        case offlineReadOnly = "offline_read_only"
    }

    var hasVision: Bool {
        capabilities.contains { $0.lowercased().contains("vision") }
    }
}

struct AIRunningModelState: Codable, Equatable, Identifiable, Sendable {
    var id: String { name }
    let name: String
    let sizeBytes: Int64
    let sizeVramBytes: Int64
    let contextLength: Int64?
    let expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case name
        case sizeBytes = "size_bytes"
        case sizeVramBytes = "size_vram_bytes"
        case contextLength = "context_length"
        case expiresAt = "expires_at"
    }

    func remainingText(now: Date = Date()) -> String? {
        guard let expiresAt,
              let date = AIRFC3339Parser.parse(expiresAt) else {
            return nil
        }
        let secs = Int(date.timeIntervalSince(now).rounded(.down))
        if secs <= 0 { return L("即将卸载") }
        let m = secs / 60
        let s = secs % 60
        if m >= 60 {
            let h = m / 60
            return String(format: "%dh %dm", h, m % 60)
        }
        if m > 0 {
            return String(format: "%dm %02ds", m, s)
        }
        return String(format: "%ds", s)
    }
}

enum AIRFC3339Parser {
    private static let withFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(_ raw: String) -> Date? {
        withFractional.date(from: raw) ?? plain.date(from: raw)
    }
}

struct AIModelShowInfo: Codable, Equatable, Sendable {
    let name: String
    let family: String?
    let parameterSize: String?
    let quantization: String?
    let contextLength: Int64?
    let capabilities: [String]
    let systemPrompt: String?
    let modelfile: String?

    enum CodingKeys: String, CodingKey {
        case name, family
        case parameterSize = "parameter_size"
        case quantization
        case contextLength = "context_length"
        case capabilities
        case systemPrompt = "system_prompt"
        case modelfile
    }
}

struct AIMemoryFitDTO: Codable, Equatable, Sendable {
    let level: String
    let estimatedPeakBytes: Int64
    let budgetBytes: Int64
    let ratio: Double

    enum CodingKeys: String, CodingKey {
        case level
        case estimatedPeakBytes = "estimated_peak_bytes"
        case budgetBytes = "budget_bytes"
        case ratio
    }

    var fitLevel: AIMemoryFitLevel {
        AIMemoryFitLevel.from(rawLevel: level, ratio: ratio)
    }
}

struct AIDownloadFileSpec: Codable, Equatable, Sendable {
    let path: String
    let downloadURL: String
    let fallbackURL: String?
    let sizeBytes: Int64
    let sha256: String?
    let isCompanion: Bool

    enum CodingKeys: String, CodingKey {
        case path
        case downloadURL = "download_url"
        case fallbackURL = "fallback_url"
        case sizeBytes = "size_bytes"
        case sha256
        case isCompanion = "is_companion"
    }

    var dictionary: [String: Any] {
        var d: [String: Any] = [
            "path": path,
            "download_url": downloadURL,
            "size_bytes": sizeBytes,
            "is_companion": isCompanion,
        ]
        if let fallbackURL { d["fallback_url"] = fallbackURL }
        if let sha256 { d["sha256"] = sha256 }
        return d
    }
}

struct AIAria2Status: Codable, Equatable, Sendable {
    let ownership: String
    let rpcURL: String?
    let owner: String?
    let pid: Int?
    let version: String?
    let binaryPath: String?
    let activeCount: Int
    let waitingCount: Int
    let stoppedCount: Int
    let downloadSpeedBytes: Int64
    let proxyMode: String
    let message: String?

    enum CodingKeys: String, CodingKey {
        case ownership, owner, pid, version, message
        case rpcURL = "rpc_url"
        case binaryPath = "binary_path"
        case activeCount = "active_count"
        case waitingCount = "waiting_count"
        case stoppedCount = "stopped_count"
        case downloadSpeedBytes = "download_speed_bytes"
        case proxyMode = "proxy_mode"
    }
}

struct AIQuantizationVariant: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(quantLabel)|\(pullRef)" }
    let quantLabel: String
    let pullRef: String
    let downloadURLs: [String]
    let sizeBytes: Int64
    let isSharded: Bool
    let shardCount: Int
    let contextWindow: String?
    let files: [AIDownloadFileSpec]
    let companionFiles: [AIDownloadFileSpec]
    let memoryFit: AIMemoryFitDTO

    enum CodingKeys: String, CodingKey {
        case quantLabel = "quant_label"
        case pullRef = "pull_ref"
        case downloadURLs = "download_urls"
        case sizeBytes = "size_bytes"
        case isSharded = "is_sharded"
        case shardCount = "shard_count"
        case contextWindow = "context_window"
        case files
        case companionFiles = "companion_files"
        case memoryFit = "memory_fit"
    }

    init(
        quantLabel: String,
        pullRef: String,
        downloadURLs: [String],
        sizeBytes: Int64,
        isSharded: Bool,
        shardCount: Int,
        contextWindow: String? = nil,
        files: [AIDownloadFileSpec] = [],
        companionFiles: [AIDownloadFileSpec] = [],
        memoryFit: AIMemoryFitDTO
    ) {
        self.quantLabel = quantLabel
        self.pullRef = pullRef
        self.downloadURLs = downloadURLs
        self.sizeBytes = sizeBytes
        self.isSharded = isSharded
        self.shardCount = shardCount
        self.contextWindow = contextWindow
        self.files = files
        self.companionFiles = companionFiles
        self.memoryFit = memoryFit
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quantLabel = try c.decode(String.self, forKey: .quantLabel)
        pullRef = try c.decode(String.self, forKey: .pullRef)
        downloadURLs = try c.decodeIfPresent([String].self, forKey: .downloadURLs) ?? []
        sizeBytes = try c.decode(Int64.self, forKey: .sizeBytes)
        isSharded = try c.decodeIfPresent(Bool.self, forKey: .isSharded) ?? false
        shardCount = try c.decodeIfPresent(Int.self, forKey: .shardCount) ?? 1
        contextWindow = try c.decodeIfPresent(String.self, forKey: .contextWindow)
        files = try c.decodeIfPresent([AIDownloadFileSpec].self, forKey: .files) ?? []
        companionFiles = try c.decodeIfPresent([AIDownloadFileSpec].self, forKey: .companionFiles) ?? []
        memoryFit = try c.decode(AIMemoryFitDTO.self, forKey: .memoryFit)
    }
}

struct AIModelSearchPage: Codable, Equatable, Sendable {
    let items: [AIRemoteModelCandidate]
    let totalCount: Int
    let page: Int
    let pageSize: Int
    let hasMore: Bool
    let isFallback: Bool

    enum CodingKeys: String, CodingKey {
        case items
        case totalCount = "total_count"
        case page
        case pageSize = "page_size"
        case hasMore = "has_more"
        case isFallback = "is_fallback"
    }

    init(
        items: [AIRemoteModelCandidate],
        totalCount: Int,
        page: Int,
        pageSize: Int,
        hasMore: Bool,
        isFallback: Bool
    ) {
        self.items = items
        self.totalCount = totalCount
        self.page = page
        self.pageSize = pageSize
        self.hasMore = hasMore
        self.isFallback = isFallback
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedItems = try c.decodeIfPresent([AIRemoteModelCandidate].self, forKey: .items) ?? []
        items = decodedItems
        totalCount = try c.decodeIfPresent(Int.self, forKey: .totalCount) ?? decodedItems.count
        page = try c.decodeIfPresent(Int.self, forKey: .page) ?? 1
        pageSize = try c.decodeIfPresent(Int.self, forKey: .pageSize) ?? max(decodedItems.count, 30)
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        isFallback = try c.decodeIfPresent(Bool.self, forKey: .isFallback) ?? false
    }
}

struct AIRemoteModelCandidate: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(source.rawValue):\(repoID)" }
    let source: AIModelRegistrySource
    let repoID: String
    let title: String
    let author: String
    let summary: String
    let downloads: Int64
    let updatedAt: String?
    let tags: [String]
    var variants: [AIQuantizationVariant]

    enum CodingKeys: String, CodingKey {
        case source
        case repoID = "repo_id"
        case title, author, summary, downloads
        case updatedAt = "updated_at"
        case tags, variants
    }
}

enum AIDownloadMode: String, Codable, Equatable, Sendable {
    case ollamaNative = "ollama_native"
    case mirrorDirectImport = "mirror_direct_import"
}

enum AIDownloadJobState: String, Codable, Equatable, Sendable {
    case queued
    case pulling
    case verifying
    case importing
    case paused
    case completed
    case cancelled
    case failed

    var isActive: Bool {
        switch self {
        case .queued, .pulling, .verifying, .importing: true
        default: false
        }
    }

    var isTerminal: Bool {
        switch self {
        case .completed, .cancelled, .failed: true
        default: false
        }
    }
}

struct AIModelDownloadJob: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let pullRef: String
    let source: AIModelRegistrySource
    let mode: AIDownloadMode
    let state: AIDownloadJobState
    let statusText: String?
    let completedBytes: Int64
    let totalBytes: Int64
    let bytesPerSec: Double
    let etaSeconds: Int64?
    let errorMessage: String?
    let engine: String?
    let connections: Int?
    let resumable: Bool?
    let errorCode: String?
    let aria2GID: String?
    let bitfield: String?
    let numPieces: Int?
    let fileCount: Int?
    let currentFileIndex: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case pullRef = "pull_ref"
        case source, mode, state
        case statusText = "status_text"
        case completedBytes = "completed_bytes"
        case totalBytes = "total_bytes"
        case bytesPerSec = "bytes_per_sec"
        case etaSeconds = "eta_seconds"
        case errorMessage = "error_message"
        case engine, connections, resumable, bitfield
        case errorCode = "error_code"
        case aria2GID = "aria2_gid"
        case numPieces = "num_pieces"
        case fileCount = "file_count"
        case currentFileIndex = "current_file_index"
    }

    var progressFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedBytes) / Double(totalBytes)))
    }
}

struct AIBenchmarkRequest: Codable, Sendable {
    let modelName: String
    let systemPrompt: String?
    let prompt: String
    let promptPreset: String?
    let numCtx: Int
    let thinkingEnabled: Bool
    let unloadAfter: Bool

    enum CodingKeys: String, CodingKey {
        case modelName = "model_name"
        case systemPrompt = "system_prompt"
        case prompt
        case promptPreset = "prompt_preset"
        case numCtx = "num_ctx"
        case thinkingEnabled = "thinking_enabled"
        case unloadAfter = "unload_after"
    }
}

struct AIBenchmarkResult: Codable, Equatable, Sendable {
    let modelName: String
    let promptPreset: String?
    let numCtx: Int
    let thinkingEnabled: Bool
    let outputPreview: String
    let ttftMs: Double
    let decodeTokensPerSec: Double
    let totalMs: Double
    let promptTokens: Int64
    let outputTokens: Int64
    let loadDurationMs: Double
    let wasColdLoad: Bool
    let vramAfterBytes: Int64?

    enum CodingKeys: String, CodingKey {
        case modelName = "model_name"
        case promptPreset = "prompt_preset"
        case numCtx = "num_ctx"
        case thinkingEnabled = "thinking_enabled"
        case outputPreview = "output_preview"
        case ttftMs = "ttft_ms"
        case decodeTokensPerSec = "decode_tokens_per_sec"
        case totalMs = "total_ms"
        case promptTokens = "prompt_tokens"
        case outputTokens = "output_tokens"
        case loadDurationMs = "load_duration_ms"
        case wasColdLoad = "was_cold_load"
        case vramAfterBytes = "vram_after_bytes"
    }
}

enum AIBenchmarkStreamEvent: Equatable, Sendable {
    case loading(modelName: String)
    case delta(text: String)
    case done(result: AIBenchmarkResult)
    case error(message: String)
}

enum AILogSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case core
    case ollama

    var id: Self { self }

    var title: String {
        switch self {
        case .core: L("AI 核心引擎")
        case .ollama: L("Ollama 服务")
        }
    }
}

struct AILogLine: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(timestamp)|\(source.rawValue)|\(message.prefix(24))" }
    let timestamp: String
    let source: AILogSource
    let level: String
    let message: String
}

enum AISSEEvent: Equatable, Sendable {
    case runtimeStatus(AIRuntimeStatus)
    case runningModels([AIRunningModelState])
    case installedModelsChanged
    case downloadJob(AIModelDownloadJob)
    case logLine(AILogLine)
    case warning(String)
    case hubScanProgress(scannedRoots: Int, totalRoots: Int, currentTool: String, discoveredCount: Int)
    case hubScanCompleted(managedCount: Int, unmanagedCount: Int, duplicateGroups: Int, partialCount: Int, elapsedMs: Int)
    case hubShareChanged(assetID: String, toolID: String, shared: Bool, linkKind: String?)
    case hubDedupeProgress(planID: String, completed: Int, total: Int, freedBytes: Int64)
    case hubMigrateProgress(phase: String, completedBytes: Int64, totalBytes: Int64, currentFile: String?)
    case hubVolumeOffline(rootPath: String, affectedAssets: Int)
    case memoryStagingUpdated(pendingCount: Int)
    case memoryConflictDetected(conflictCount: Int, baseID: String)
    case memoryCoreBudgetChanged(usedBytes: Int, budgetBytes: Int)
    case memorySyncBatchApplied(batchID: String, fromPeer: String, itemCount: Int)
    case memorySyncBatchRolledBack(batchID: String)
    case memoryDlpBlocked(category: String, source: String)
    case sessionsScanProgress(toolID: String, scannedFiles: Int, totalFiles: Int, indexedSessions: Int)
    case sessionsScanCompleted(scannedTools: Int, totalSessions: Int, elapsedMs: Int)
    case sessionsScanWarning(toolID: String, message: String)
    case syncNetworkChanged(fingerprintID: String?, label: String?, trusted: Bool, status: String)
    case syncPeerPresence(peerID: String, name: String, online: Bool, effectiveMemory: String, effectiveSessions: String)
    case syncPairingState(sessionID: String, phase: String, peerName: String?, sasCode: String?, sasWords: [String], expiresAt: String?, cooldownUntil: String?, error: String?)
    case syncProgress(peerID: String, peerName: String, domain: String, completed: Int, total: Int, bytesTransferred: Int64)
    case syncBatchCompleted(peerID: String, peerName: String, domain: String, batchID: String?, applied: Int, staged: Int, conflicts: Int, sanitizedCount: Int, blockedCount: Int, skippedLocalOnly: Int, rollbackable: Bool)
    case syncOutboundSanitized(peerID: String, domain: String, action: String, ruleCategories: [String], count: Int)
    case syncInboundStaged(peerID: String, peerName: String, domain: String, count: Int)
    case syncPeerRevoked(peerID: String, peerName: String, initiatedBy: String, reason: String)
}

enum AISSEEventParser {
    private struct Envelope: Decodable {
        let event: String
    }

    static func parse(dataLine: String) -> AISSEEvent? {
        let trimmed = dataLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let payload = trimmed.hasPrefix("data:")
            ? String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            : trimmed
        guard let data = payload.data(using: .utf8),
              let env = try? JSONDecoder().decode(Envelope.self, from: data) else {
            return nil
        }

        let decoder = JSONDecoder()
        switch env.event {
        case "runtime_status":
            struct Wrapped: Decodable { let data: AIRuntimeStatus }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .runtimeStatus($0.data) }
        case "running_models":
            struct Wrapped: Decodable { let data: [AIRunningModelState] }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .runningModels($0.data) }
        case "installed_models_changed":
            return .installedModelsChanged
        case "download_job":
            struct Wrapped: Decodable { let data: AIModelDownloadJob }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .downloadJob($0.data) }
        case "log_line":
            struct Wrapped: Decodable { let data: AILogLine }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .logLine($0.data) }
        case "warning":
            struct WarningData: Decodable { let message: String }
            struct Wrapped: Decodable { let data: WarningData }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .warning($0.data.message) }
        case "hub.scan_progress":
            struct Payload: Decodable {
                let scanned_roots: Int
                let total_roots: Int
                let current_tool: String
                let discovered_count: Int
            }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .hubScanProgress(
                    scannedRoots: $0.data.scanned_roots,
                    totalRoots: $0.data.total_roots,
                    currentTool: $0.data.current_tool,
                    discoveredCount: $0.data.discovered_count
                )
            }
        case "hub.scan_completed":
            struct Payload: Decodable {
                let managed_count: Int
                let unmanaged_count: Int
                let duplicate_groups: Int
                let partial_count: Int
                let elapsed_ms: Int
            }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .hubScanCompleted(
                    managedCount: $0.data.managed_count,
                    unmanagedCount: $0.data.unmanaged_count,
                    duplicateGroups: $0.data.duplicate_groups,
                    partialCount: $0.data.partial_count,
                    elapsedMs: $0.data.elapsed_ms
                )
            }
        case "hub.share_changed":
            struct Payload: Decodable {
                let asset_id: String
                let tool_id: String
                let shared: Bool
                let link_kind: String?
            }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .hubShareChanged(
                    assetID: $0.data.asset_id,
                    toolID: $0.data.tool_id,
                    shared: $0.data.shared,
                    linkKind: $0.data.link_kind
                )
            }
        case "hub.dedupe_progress":
            struct Payload: Decodable {
                let plan_id: String
                let completed: Int
                let total: Int
                let freed_bytes: Int64
            }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .hubDedupeProgress(
                    planID: $0.data.plan_id,
                    completed: $0.data.completed,
                    total: $0.data.total,
                    freedBytes: $0.data.freed_bytes
                )
            }
        case "hub.migrate_progress":
            struct Payload: Decodable {
                let phase: String
                let completed_bytes: Int64
                let total_bytes: Int64
                let current_file: String?
            }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .hubMigrateProgress(
                    phase: $0.data.phase,
                    completedBytes: $0.data.completed_bytes,
                    totalBytes: $0.data.total_bytes,
                    currentFile: $0.data.current_file
                )
            }
        case "hub.volume_offline":
            struct Payload: Decodable {
                let root_path: String
                let affected_assets: Int
            }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .hubVolumeOffline(rootPath: $0.data.root_path, affectedAssets: $0.data.affected_assets)
            }
        case "memory.staging_updated":
            struct Payload: Decodable { let pending_count: Int }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .memoryStagingUpdated(pendingCount: $0.data.pending_count) }
        case "memory.conflict_detected":
            struct Payload: Decodable { let conflict_count: Int; let base_id: String }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .memoryConflictDetected(conflictCount: $0.data.conflict_count, baseID: $0.data.base_id) }
        case "memory.core_budget_changed":
            struct Payload: Decodable { let used_bytes: Int; let budget_bytes: Int }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .memoryCoreBudgetChanged(usedBytes: $0.data.used_bytes, budgetBytes: $0.data.budget_bytes) }
        case "memory.sync_batch_applied":
            struct Payload: Decodable { let batch_id: String; let from_peer: String; let item_count: Int }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .memorySyncBatchApplied(batchID: $0.data.batch_id, fromPeer: $0.data.from_peer, itemCount: $0.data.item_count) }
        case "memory.sync_batch_rolled_back":
            struct Payload: Decodable { let batch_id: String }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .memorySyncBatchRolledBack(batchID: $0.data.batch_id) }
        case "memory.dlp_blocked":
            struct Payload: Decodable { let category: String; let source: String }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .memoryDlpBlocked(category: $0.data.category, source: $0.data.source) }
        case "sessions.scan_progress":
            struct Payload: Decodable { let tool_id: String; let scanned_files: Int; let total_files: Int; let indexed_sessions: Int }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .sessionsScanProgress(toolID: $0.data.tool_id, scannedFiles: $0.data.scanned_files, totalFiles: $0.data.total_files, indexedSessions: $0.data.indexed_sessions)
            }
        case "sessions.scan_completed":
            struct Payload: Decodable { let scanned_tools: Int; let total_sessions: Int; let elapsed_ms: Int }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .sessionsScanCompleted(scannedTools: $0.data.scanned_tools, totalSessions: $0.data.total_sessions, elapsedMs: $0.data.elapsed_ms)
            }
        case "sessions.scan_warning":
            struct Payload: Decodable { let tool_id: String; let message: String }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map { .sessionsScanWarning(toolID: $0.data.tool_id, message: $0.data.message) }
        case "sync.network_changed":
            struct Payload: Decodable { let fingerprint_id: String?; let label: String?; let trusted: Bool; let status: String }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .syncNetworkChanged(fingerprintID: $0.data.fingerprint_id, label: $0.data.label, trusted: $0.data.trusted, status: $0.data.status)
            }
        case "sync.peer_presence":
            struct Payload: Decodable { let peer_id: String; let name: String; let online: Bool; let effective_memory: String; let effective_sessions: String }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .syncPeerPresence(peerID: $0.data.peer_id, name: $0.data.name, online: $0.data.online, effectiveMemory: $0.data.effective_memory, effectiveSessions: $0.data.effective_sessions)
            }
        case "sync.pairing_state":
            struct Payload: Decodable { let session_id: String; let phase: String; let peer_name: String?; let sas_code: String?; let sas_words: [String]?; let expires_at: String?; let cooldown_until: String?; let error: String? }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .syncPairingState(sessionID: $0.data.session_id, phase: $0.data.phase, peerName: $0.data.peer_name, sasCode: $0.data.sas_code, sasWords: $0.data.sas_words ?? [], expiresAt: $0.data.expires_at, cooldownUntil: $0.data.cooldown_until, error: $0.data.error)
            }
        case "sync.progress":
            struct Payload: Decodable { let peer_id: String; let peer_name: String; let domain: String; let completed: Int; let total: Int; let bytes_transferred: Int64 }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .syncProgress(peerID: $0.data.peer_id, peerName: $0.data.peer_name, domain: $0.data.domain, completed: $0.data.completed, total: $0.data.total, bytesTransferred: $0.data.bytes_transferred)
            }
        case "sync.batch_completed":
            struct Payload: Decodable { let peer_id: String; let peer_name: String; let domain: String; let batch_id: String?; let applied: Int; let staged: Int; let conflicts: Int; let sanitized_count: Int; let blocked_count: Int; let skipped_local_only: Int; let rollbackable: Bool }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .syncBatchCompleted(peerID: $0.data.peer_id, peerName: $0.data.peer_name, domain: $0.data.domain, batchID: $0.data.batch_id, applied: $0.data.applied, staged: $0.data.staged, conflicts: $0.data.conflicts, sanitizedCount: $0.data.sanitized_count, blockedCount: $0.data.blocked_count, skippedLocalOnly: $0.data.skipped_local_only, rollbackable: $0.data.rollbackable)
            }
        case "sync.outbound_sanitized":
            struct Payload: Decodable { let peer_id: String; let domain: String; let action: String; let rule_categories: [String]; let count: Int }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .syncOutboundSanitized(peerID: $0.data.peer_id, domain: $0.data.domain, action: $0.data.action, ruleCategories: $0.data.rule_categories, count: $0.data.count)
            }
        case "sync.inbound_staged":
            struct Payload: Decodable { let peer_id: String; let peer_name: String; let domain: String; let count: Int }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .syncInboundStaged(peerID: $0.data.peer_id, peerName: $0.data.peer_name, domain: $0.data.domain, count: $0.data.count)
            }
        case "sync.peer_revoked":
            struct Payload: Decodable { let peer_id: String; let peer_name: String; let initiated_by: String; let reason: String }
            struct Wrapped: Decodable { let data: Payload }
            return (try? decoder.decode(Wrapped.self, from: data)).map {
                .syncPeerRevoked(peerID: $0.data.peer_id, peerName: $0.data.peer_name, initiatedBy: $0.data.initiated_by, reason: $0.data.reason)
            }
        default:
            return nil
        }
    }

    static func parseBenchmarkEvent(dataLine: String) -> AIBenchmarkStreamEvent? {
        let trimmed = dataLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let payload = trimmed.hasPrefix("data:")
            ? String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            : trimmed
        guard let data = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = obj["type"] as? String else {
            return nil
        }
        switch kind {
        case "loading":
            return .loading(modelName: (obj["model_name"] as? String) ?? "")
        case "delta":
            return .delta(text: (obj["text"] as? String) ?? "")
        case "error":
            return .error(message: (obj["message"] as? String) ?? L("测速失败"))
        case "done":
            if let resObj = obj["result"],
               let resData = try? JSONSerialization.data(withJSONObject: resObj),
               let result = try? JSONDecoder().decode(AIBenchmarkResult.self, from: resData) {
                return .done(result: result)
            }
            return nil
        default:
            return nil
        }
    }
}

struct AIToastMessage: Identifiable, Equatable {
    let id = UUID()
    let message: String
    var symbol: String = "info.circle.fill"
    var tint: Color = .purple
    var isError: Bool = false
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    static func == (lhs: AIToastMessage, rhs: AIToastMessage) -> Bool {
        lhs.id == rhs.id && lhs.message == rhs.message && lhs.isError == rhs.isError
    }
}

// MARK: - Host Binding & Redaction Helpers

enum AIHostBindingHelper {
    static func resolveInitialSegment(
        current: AILocalModelsSegment,
        userManuallySelected: Bool,
        hasCompletedInitialSync: Bool,
        installedCount: Int,
        unmanagedCount: Int = 0
    ) -> AILocalModelsSegment {
        guard !userManuallySelected, !hasCompletedInitialSync else {
            return current
        }
        if installedCount > 0 { return current }
        return unmanagedCount > 0 ? .unmanaged : .explore
    }

    static func preferredDefaultVariant(in variants: [AIQuantizationVariant]) -> AIQuantizationVariant? {
        guard !variants.isEmpty else { return nil }
        let comfortable = variants.filter {
            if case .comfortable = $0.memoryFit.fitLevel { return true }
            return false
        }
        let pool = comfortable.isEmpty ? variants : comfortable
        let sweetCapBytes: Int64 = 6_442_450_944 // ~6 GiB
        if let q4 = pool.first(where: {
            let label = $0.quantLabel.uppercased()
            return (label == "Q4_K_M" || label == "UD-Q4_K_XL") && $0.sizeBytes <= sweetCapBytes
        }) {
            return q4
        }
        if let q4Any = pool.first(where: {
            let label = $0.quantLabel.uppercased()
            return label == "Q4_K_M" || label == "UD-Q4_K_XL"
        }) {
            return q4Any
        }
        if let sweet = pool.first(where: { $0.sizeBytes > 0 && $0.sizeBytes <= sweetCapBytes }) {
            return sweet
        }
        return pool.first
    }

    static func formatCompactCount(_ count: Int64) -> String {
        if count >= 1_000_000_000 {
            let v = Double(count) / 1_000_000_000.0
            return v >= 10 ? String(format: "%.0fB", v) : String(format: "%.1fB", v)
        }
        if count >= 1_000_000 {
            let v = Double(count) / 1_000_000.0
            return v >= 100 ? String(format: "%.0fM", v) : String(format: "%.1fM", v)
        }
        if count >= 1_000 {
            let v = Double(count) / 1_000.0
            return v >= 100 ? String(format: "%.0fK", v) : String(format: "%.1fK", v)
        }
        return "\(count)"
    }

    static func bindVoicePolish(modelName: String, hostURL: String, config: inout AppConfig) {
        config.voiceInput.aiPolishSource = .ollama
        config.voiceInput.aiPolishEndpoint = hostURL
        config.voiceInput.aiPolishModelID = modelName
    }

    /// Returns true if a non-vision model was bound (caller shows OCR fallback toast).
    @discardableResult
    static func bindTranslation(
        modelName: String,
        hostURL: String,
        hasVision: Bool,
        config: inout AppConfig
    ) -> Bool {
        let base = hostURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        config.translation.provider = .openAI
        config.translation.openAIBaseURL = base.hasSuffix("/v1") ? base : "\(base)/v1"
        config.translation.openAIModel = modelName
        return !hasVision
    }

    static func boundFeatures(for modelName: String, in config: AppConfig) -> [String] {
        var out: [String] = []
        if config.voiceInput.aiPolishSource == .ollama && config.voiceInput.aiPolishModelID == modelName {
            out.append(L("语音润色默认"))
        }
        if config.translation.provider == .openAI && config.translation.openAIModel == modelName {
            out.append(L("翻译默认"))
        }
        return out
    }

    static func unbindIfDeleted(modelName: String, config: inout AppConfig) -> [String] {
        var unbound: [String] = []
        if config.voiceInput.aiPolishSource == .ollama && config.voiceInput.aiPolishModelID == modelName {
            config.voiceInput.aiPolishModelID = ""
            config.voiceInput.aiPolishEnabled = false
            unbound.append(L("语音润色默认"))
        }
        if config.translation.provider == .openAI && config.translation.openAIModel == modelName {
            config.translation.openAIModel = ""
            unbound.append(L("翻译默认"))
        }
        return unbound
    }

    /// Instant hardware-matched recommendation list rendered before remote network calls complete.
    static func recommendedCatalog(totalMemoryGB: Int) -> [AIRemoteModelCandidate] {
        let gib: Int64 = 1_073_741_824
        let totalBytes = max(8, Int64(totalMemoryGB)) * gib
        let budget = Int64(Double(totalBytes) * 0.70)

        func makeFit(_ sizeBytes: Int64) -> AIMemoryFitDTO {
            let peak = Int64(Double(sizeBytes) * 1.25) + gib
            let ratio = Double(peak) / Double(max(1, totalBytes))
            let level = ratio <= 0.60 ? "recommended" : (ratio <= 0.85 ? "tight" : "not_recommended")
            return AIMemoryFitDTO(level: level, estimatedPeakBytes: peak, budgetBytes: budget, ratio: ratio)
        }

        let seeds: [(String, String, String, String, [String], String, Int64)] = [
            ("qwen3.5", "Qwen3.5-4B", "Alibaba Qwen", L("中英互译、语音润色与多模态理解的甜点首选。"), ["recommended", "vision", "tools", "lightweight"], "4b", 2_900_000_000),
            ("qwen3.5", "Qwen3.5-9B", "Alibaba Qwen", L("更高质量的文稿精修、术语翻译与代码短问答。"), ["recommended", "vision", "tools"], "9b", 5_800_000_000),
            ("qwen3", "Qwen3-4B", "Alibaba Qwen", L("通用指令遵循与 JSON 提取稳健，关闭思考延迟低。"), ["recommended", "tools", "thinking", "lightweight"], "4b", 2_500_000_000),
            ("gemma4", "Gemma 4 E4B", "Google", L("轻量多模态通用模型，适合本地图文理解与速查。"), ["recommended", "vision", "lightweight"], "e4b", 3_000_000_000),
            ("hy-mt1.5", "HY-MT1.5-1.8B", "Tencent Hunyuan", L("极速专精多语种离线翻译模型，占用极低。"), ["recommended", "lightweight"], "1.8b", 1_200_000_000),
            ("bge-m3", "bge-m3", "BAAI", L("多语言本地 Embedding 向量模型，为检索与记忆预留。"), ["recommended", "embedding"], "latest", 1_200_000_000),
        ]

        return seeds.map { repo, title, author, summary, tags, quant, size in
            AIRemoteModelCandidate(
                source: .ollama,
                repoID: "\(repo):\(quant)",
                title: title,
                author: author,
                summary: summary,
                downloads: 0,
                updatedAt: nil,
                tags: tags,
                variants: [
                    AIQuantizationVariant(
                        quantLabel: quant,
                        pullRef: "\(repo):\(quant)",
                        downloadURLs: [],
                        sizeBytes: size,
                        isSharded: false,
                        shardCount: 1,
                        contextWindow: nil,
                        memoryFit: makeFit(size)
                    ),
                ]
            )
        }
    }

    static func normalizeDirectPullInput(_ raw: String) -> (source: AIModelRegistrySource?, pullRef: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("..") || trimmed.contains(" ") || trimmed.contains(";") || trimmed.contains("|") {
            return nil
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("https://huggingface.co/") || lower.hasPrefix("http://huggingface.co/") {
            let repo = trimmed
                .replacingOccurrences(of: "https://huggingface.co/", with: "")
                .replacingOccurrences(of: "http://huggingface.co/", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return (.huggingface, "hf.co/\(repo)")
        }
        if lower.hasPrefix("https://hf-mirror.com/") {
            let repo = trimmed
                .replacingOccurrences(of: "https://hf-mirror.com/", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return (.huggingface, "hf.co/\(repo)")
        }
        if lower.hasPrefix("hf.co/") {
            return (.huggingface, trimmed)
        }
        if lower.hasPrefix("https://modelscope.cn/models/") {
            let repo = trimmed
                .replacingOccurrences(of: "https://modelscope.cn/models/", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return (.modelscope, "modelscope.cn/\(repo)")
        }
        if lower.hasPrefix("modelscope.cn/") {
            return (.modelscope, trimmed)
        }
        return (nil, trimmed)
    }

    static func redactTokens(_ raw: String) -> String {
        var result = raw
        let patterns = [
            #"(?i)(Bearer\s+)[A-Za-z0-9._\-]{8,}"#,
            #"\b(sk-|ghp_|hf_|ms-)[A-Za-z0-9_\-]{8,}"#,
            #"\b[0-9a-fA-F]{64}\b"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..., in: result)
                if pattern.contains("Bearer") || pattern.contains("sk-") {
                    result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1[REDACTED]")
                } else {
                    result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "[REDACTED]")
                }
            }
        }
        return result
    }
}

// MARK: - Phase 2: Skills DTOs

enum AISkillDeployMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case symlink
    case copy

    var id: Self { self }

    var title: String {
        switch self {
        case .symlink: L("软链")
        case .copy: L("拷贝")
        }
    }
}

enum AISkillCellState: String, Codable, Equatable, Sendable {
    case linked
    case copied
    case drifted
    case conflict
    case broken
    case readonlyBuiltin = "readonly_builtin"
    case paused
    case undeployed

    var needsAttention: Bool {
        self == .drifted || self == .conflict || self == .broken
    }
}

enum AISkillRiskSeverity: String, Codable, Equatable, Sendable {
    case high
    case medium
}

struct AISkillRiskFinding: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(file):\(line):\(rule)" }
    let rule: String
    let severity: AISkillRiskSeverity
    let file: String
    let line: Int
    let snippet: String
}

struct AISkillVersionMeta: Codable, Equatable, Sendable {
    let sourceKind: String
    let repo: String?
    let skillPath: String?
    let branch: String?
    let installedCommit: String?
    let installedVersionLabel: String?
    let installedAt: String?
    let installedHash: String?
    let latestCommit: String?
    let latestCheckedAt: String?
    let updateAvailable: Bool

    enum CodingKeys: String, CodingKey {
        case repo, branch
        case sourceKind = "source_kind"
        case skillPath = "skill_path"
        case installedCommit = "installed_commit"
        case installedVersionLabel = "installed_version_label"
        case installedAt = "installed_at"
        case installedHash = "installed_hash"
        case latestCommit = "latest_commit"
        case latestCheckedAt = "latest_checked_at"
        case updateAvailable = "update_available"
    }

    init(
        sourceKind: String = "",
        repo: String? = nil,
        skillPath: String? = nil,
        branch: String? = nil,
        installedCommit: String? = nil,
        installedVersionLabel: String? = nil,
        installedAt: String? = nil,
        installedHash: String? = nil,
        latestCommit: String? = nil,
        latestCheckedAt: String? = nil,
        updateAvailable: Bool = false
    ) {
        self.sourceKind = sourceKind
        self.repo = repo
        self.skillPath = skillPath
        self.branch = branch
        self.installedCommit = installedCommit
        self.installedVersionLabel = installedVersionLabel
        self.installedAt = installedAt
        self.installedHash = installedHash
        self.latestCommit = latestCommit
        self.latestCheckedAt = latestCheckedAt
        self.updateAvailable = updateAvailable
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceKind = try c.decodeIfPresent(String.self, forKey: .sourceKind) ?? ""
        repo = try c.decodeIfPresent(String.self, forKey: .repo)
        skillPath = try c.decodeIfPresent(String.self, forKey: .skillPath)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        installedCommit = try c.decodeIfPresent(String.self, forKey: .installedCommit)
        installedVersionLabel = try c.decodeIfPresent(String.self, forKey: .installedVersionLabel)
        installedAt = try c.decodeIfPresent(String.self, forKey: .installedAt)
        installedHash = try c.decodeIfPresent(String.self, forKey: .installedHash)
        latestCommit = try c.decodeIfPresent(String.self, forKey: .latestCommit)
        latestCheckedAt = try c.decodeIfPresent(String.self, forKey: .latestCheckedAt)
        updateAvailable = try c.decodeIfPresent(Bool.self, forKey: .updateAvailable) ?? false
    }
}

struct AISkillSummary: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let description: String
    let path: String
    let sha256: String
    let fileCount: Int
    let sizeBytes: Int64
    let pausedHere: Bool
    let localOnly: Bool
    let tags: [String]
    let source: String?
    let riskFindings: [AISkillRiskFinding]
    let hasRisk: Bool
    let deployedAgents: [String]
    let version: AISkillVersionMeta?
    let hasLocalEdits: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, description, path, sha256, tags, source, version
        case fileCount = "file_count"
        case sizeBytes = "size_bytes"
        case pausedHere = "paused_here"
        case localOnly = "local_only"
        case riskFindings = "risk_findings"
        case hasRisk = "has_risk"
        case deployedAgents = "deployed_agents"
        case hasLocalEdits = "has_local_edits"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        path = try c.decode(String.self, forKey: .path)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        fileCount = try c.decodeIfPresent(Int.self, forKey: .fileCount) ?? 0
        sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        pausedHere = try c.decodeIfPresent(Bool.self, forKey: .pausedHere) ?? false
        localOnly = try c.decodeIfPresent(Bool.self, forKey: .localOnly) ?? false
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        source = try c.decodeIfPresent(String.self, forKey: .source)
        riskFindings = try c.decodeIfPresent([AISkillRiskFinding].self, forKey: .riskFindings) ?? []
        hasRisk = try c.decodeIfPresent(Bool.self, forKey: .hasRisk) ?? false
        deployedAgents = try c.decodeIfPresent([String].self, forKey: .deployedAgents) ?? []
        version = try c.decodeIfPresent(AISkillVersionMeta.self, forKey: .version)
        hasLocalEdits = try c.decodeIfPresent(Bool.self, forKey: .hasLocalEdits) ?? false
    }

    var updateAvailable: Bool {
        version?.updateAvailable ?? false
    }

    var shortVersionBadge: String? {
        if let label = version?.installedVersionLabel, !label.isEmpty {
            return "v@\(label)"
        }
        if let sha = version?.installedCommit, !sha.isEmpty {
            return "v@\(String(sha.prefix(7)))"
        }
        return nil
    }

    var compactSizeLabel: String {
        if sizeBytes >= 1_048_576 {
            return String(format: "%.1f MB", Double(sizeBytes) / 1_048_576.0)
        }
        let kb = max(1, Int((Double(sizeBytes) / 1024.0).rounded()))
        return "\(kb) KB"
    }
}

struct AISkillDetail: Codable, Equatable, Sendable {
    let summary: AISkillSummary
    let frontmatterRaw: String
    let markdownBody: String
    let skillMDRaw: String
    let files: [String]

    enum CodingKeys: String, CodingKey {
        case summary, files
        case frontmatterRaw = "frontmatter_raw"
        case markdownBody = "markdown_body"
        case skillMDRaw = "skill_md_raw"
    }
}

struct AISkillAgentInfo: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let title: String?
    let kind: String
    let skillsDir: String
    let extraSkillsDirs: [String]
    let detected: Bool
    let isSSOT: Bool
    let readonly: Bool
    let mode: AISkillDeployMode
    let readonlySkillCount: Int
    let enabled: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, title, kind, detected, readonly, mode, enabled
        case skillsDir = "skills_dir"
        case extraSkillsDirs = "extra_skills_dirs"
        case isSSOT = "is_ssot"
        case readonlySkillCount = "readonly_skill_count"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        kind = try c.decode(String.self, forKey: .kind)
        skillsDir = try c.decode(String.self, forKey: .skillsDir)
        extraSkillsDirs = try c.decodeIfPresent([String].self, forKey: .extraSkillsDirs) ?? []
        detected = try c.decodeIfPresent(Bool.self, forKey: .detected) ?? false
        isSSOT = try c.decodeIfPresent(Bool.self, forKey: .isSSOT) ?? false
        readonly = try c.decodeIfPresent(Bool.self, forKey: .readonly) ?? false
        mode = try c.decodeIfPresent(AISkillDeployMode.self, forKey: .mode) ?? .symlink
        readonlySkillCount = try c.decodeIfPresent(Int.self, forKey: .readonlySkillCount) ?? 0
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    var shortLabel: String {
        switch id {
        case "claude": "Claude"
        case "codex": "Codex"
        case "antigravity": "AGY"
        case "cursor": "Cursor"
        case "opencode": "OpenCode"
        case "openbot_global": L("OpenBot 全局")
        default: name
        }
    }
}

struct AISkillMatrixCell: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(skillID)|\(agentID)" }
    let skillID: String
    let agentID: String
    let state: AISkillCellState
    let mode: AISkillDeployMode?
    let managedByPrism: Bool
    let targetPath: String?
    let localHash: String?
    let libraryHash: String
    let detail: String?

    enum CodingKeys: String, CodingKey {
        case state, mode, detail
        case skillID = "skill_id"
        case agentID = "agent_id"
        case managedByPrism = "managed_by_prism"
        case targetPath = "target_path"
        case localHash = "local_hash"
        case libraryHash = "library_hash"
    }
}

struct AIUnmanagedSkill: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(agentID)|\(slug)|\(path)" }
    let slug: String
    let name: String
    let description: String
    let agentID: String
    let agentName: String
    let path: String
    let sha256: String
    let existsInLibrary: Bool
    let readonlySource: Bool
    let hasRisk: Bool
    let riskCount: Int

    enum CodingKeys: String, CodingKey {
        case slug, name, description, path, sha256
        case agentID = "agent_id"
        case agentName = "agent_name"
        case existsInLibrary = "exists_in_library"
        case readonlySource = "readonly_source"
        case hasRisk = "has_risk"
        case riskCount = "risk_count"
    }
}

struct AISkillPreset: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var description: String
    var skillIDs: [String]
    var agentIDs: [String]

    enum CodingKeys: String, CodingKey {
        case id, name, description
        case skillIDs = "skill_ids"
        case agentIDs = "agent_ids"
    }
}

struct AISkillProjectDir: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let mode: AISkillDeployMode
}

struct AISkillsMatrixResponse: Codable, Equatable, Sendable {
    let centralDir: String
    let agents: [AISkillAgentInfo]
    let skills: [AISkillSummary]
    let cells: [AISkillMatrixCell]
    let unmanaged: [AIUnmanagedSkill]
    let presets: [AISkillPreset]
    let projects: [AISkillProjectDir]
    let conflictCount: Int
    let brokenCount: Int
    let riskCount: Int

    enum CodingKeys: String, CodingKey {
        case agents, skills, cells, unmanaged, presets, projects
        case centralDir = "central_dir"
        case conflictCount = "conflict_count"
        case brokenCount = "broken_count"
        case riskCount = "risk_count"
    }
}

struct AISkillConflictItem: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(skillID)|\(agentID)" }
    let skillID: String
    let agentID: String
    let agentName: String
    let targetPath: String
    let libraryPath: String
    let libraryHash: String
    let localHash: String?
    let kind: String
    let diff: String

    enum CodingKeys: String, CodingKey {
        case kind, diff
        case skillID = "skill_id"
        case agentID = "agent_id"
        case agentName = "agent_name"
        case targetPath = "target_path"
        case libraryPath = "library_path"
        case libraryHash = "library_hash"
        case localHash = "local_hash"
    }
}

enum AISkillConflictResolution: String, Codable, Sendable {
    case useLibrary = "use_library"
    case keepOwn = "keep_own"
    case promoteToLibrary = "promote_to_library"
}

struct AISkillStagedChange: Equatable, Identifiable, Sendable {
    var id: String { "\(skillID)|\(agentID)" }
    let skillID: String
    let agentID: String
    let deploy: Bool
}

enum AISkillFilterTab: String, CaseIterable, Identifiable, Sendable {
    case all
    case deployed
    case unmanaged
    case alerts
    case discover

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .deployed: L("已部署")
        case .unmanaged: L("未纳管")
        case .alerts: L("有告警")
        case .discover: L("发现技能")
        }
    }
}

enum AIDiscoverTab: String, CaseIterable, Identifiable, Sendable {
    case allTime = "all-time"
    case trending

    var id: Self { self }

    var title: String {
        switch self {
        case .allTime: L("热门总榜")
        case .trending: L("近期飙升")
        }
    }
}

struct AIDiscoverSkillItem: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(source)|\(skillID)" }
    let source: String
    let skillID: String
    let name: String
    let installs: Int64
    let weeklyInstalls: Int64?
    let isOfficial: Bool
    let reputationTier: String
    let skillsShURL: String
    let alreadyInstalled: Bool
    let installedSlug: String?

    enum CodingKeys: String, CodingKey {
        case source, name, installs
        case skillID = "skill_id"
        case weeklyInstalls = "weekly_installs"
        case isOfficial = "is_official"
        case reputationTier = "reputation_tier"
        case skillsShURL = "skills_sh_url"
        case alreadyInstalled = "already_installed"
        case installedSlug = "installed_slug"
    }
}

struct AIDiscoverSkillsResponse: Codable, Equatable, Sendable {
    let tab: String
    let query: String
    let expandedQuery: String?
    let page: Int
    let limit: Int
    let total: Int
    let hasMore: Bool
    let items: [AIDiscoverSkillItem]

    enum CodingKeys: String, CodingKey {
        case tab, query, page, limit, total, items
        case expandedQuery = "expanded_query"
        case hasMore = "has_more"
    }
}

struct AISkillBatchFailure: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let reason: String
}

struct AISkillAdoptBatchResponse: Codable, Equatable, Sendable {
    let adoptedCount: Int
    let skippedCount: Int
    let failed: [AISkillBatchFailure]

    enum CodingKeys: String, CodingKey {
        case failed
        case adoptedCount = "adopted_count"
        case skippedCount = "skipped_count"
    }
}

struct AISkillResolveBatchResponse: Codable, Equatable, Sendable {
    let resolvedCount: Int
    let skippedCount: Int
    let failed: [AISkillBatchFailure]

    enum CodingKeys: String, CodingKey {
        case failed
        case resolvedCount = "resolved_count"
        case skippedCount = "skipped_count"
    }
}

struct AISkillPauseBatchResponse: Codable, Equatable, Sendable {
    let updatedCount: Int
    let failed: [AISkillBatchFailure]

    enum CodingKeys: String, CodingKey {
        case failed
        case updatedCount = "updated_count"
    }
}

struct AISkillUpdateCheckItem: Codable, Equatable, Identifiable, Sendable {
    var id: String { skillID }
    let skillID: String
    let repo: String
    let installedCommit: String?
    let latestCommit: String?
    let updateAvailable: Bool
    let error: String?

    enum CodingKeys: String, CodingKey {
        case repo, error
        case skillID = "skill_id"
        case installedCommit = "installed_commit"
        case latestCommit = "latest_commit"
        case updateAvailable = "update_available"
    }
}

struct AISkillCheckUpdatesResponse: Codable, Equatable, Sendable {
    let checkedCount: Int
    let updatesAvailableCount: Int
    let rateLimited: Bool
    let rateLimitMessage: String?
    let results: [AISkillUpdateCheckItem]

    enum CodingKeys: String, CodingKey {
        case results
        case checkedCount = "checked_count"
        case updatesAvailableCount = "updates_available_count"
        case rateLimited = "rate_limited"
        case rateLimitMessage = "rate_limit_message"
    }
}

struct AISkillRemoteCommit: Codable, Equatable, Identifiable, Sendable {
    var id: String { sha }
    let sha: String
    let shortSHA: String
    let message: String
    let author: String
    let date: String
    let isCurrent: Bool

    enum CodingKeys: String, CodingKey {
        case sha, message, author, date
        case shortSHA = "short_sha"
        case isCurrent = "is_current"
    }
}

struct AISkillVersionsResponse: Codable, Equatable, Sendable {
    let skillID: String
    let repo: String?
    let skillPath: String?
    let installedCommit: String?
    let hasLocalEdits: Bool
    let commits: [AISkillRemoteCommit]
    let message: String?

    enum CodingKeys: String, CodingKey {
        case repo, commits, message
        case skillID = "skill_id"
        case skillPath = "skill_path"
        case installedCommit = "installed_commit"
        case hasLocalEdits = "has_local_edits"
    }
}

struct AISkillUpdateAllResponse: Codable, Equatable, Sendable {
    let updatedIDs: [String]
    let skippedLocalEdits: [String]
    let failed: [AISkillBatchFailure]

    enum CodingKeys: String, CodingKey {
        case failed
        case updatedIDs = "updated_ids"
        case skippedLocalEdits = "skipped_local_edits"
    }
}

struct AIMCPImportBatchResponse: Codable, Equatable, Sendable {
    let importedCount: Int
    let mergedCount: Int
    let migratedSecretsCount: Int
    let skippedCount: Int
    let errors: [String]

    enum CodingKeys: String, CodingKey {
        case errors
        case importedCount = "imported_count"
        case mergedCount = "merged_count"
        case migratedSecretsCount = "migrated_secrets_count"
        case skippedCount = "skipped_count"
    }
}

struct AIMCPToggleBatchResponse: Codable, Equatable, Sendable {
    let updatedCount: Int
    let enabled: Bool

    enum CodingKeys: String, CodingKey {
        case enabled
        case updatedCount = "updated_count"
    }
}

struct AIMCPProbeAllResponse: Codable, Equatable, Sendable {
    let results: [AIMCPProbeResult]
    let okCount: Int
    let failedCount: Int

    enum CodingKeys: String, CodingKey {
        case results
        case okCount = "ok_count"
        case failedCount = "failed_count"
    }
}

// MARK: - Phase 2: MCP DTOs

enum AIMCPTransport: String, Codable, CaseIterable, Identifiable, Sendable {
    case stdio
    case http
    case sse

    var id: Self { self }

    var title: String {
        switch self {
        case .stdio: "stdio"
        case .http: "HTTP"
        case .sse: "SSE"
        }
    }
}

struct AIMCPProbeResult: Codable, Equatable, Sendable {
    let serverID: String
    let ok: Bool
    let latencyMs: Int
    let toolCount: Int
    let toolNames: [String]
    let error: String?
    let probedAt: String

    enum CodingKeys: String, CodingKey {
        case ok, error
        case serverID = "server_id"
        case latencyMs = "latency_ms"
        case toolCount = "tool_count"
        case toolNames = "tool_names"
        case probedAt = "probed_at"
    }
}

struct AIMCPServerRecord: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let transport: AIMCPTransport
    let enabled: Bool
    let localOnly: Bool
    let command: String?
    let args: [String]
    let workingDirectory: String?
    let url: String?
    let env: [String: String]
    let headers: [String: String]
    let secretKeys: [String]
    let agents: [String]
    let startupTimeoutSecs: Int
    let callTimeoutSecs: Int
    let lastProbe: AIMCPProbeResult?
    let openbotSyncStatus: String

    enum CodingKeys: String, CodingKey {
        case id, name, transport, enabled, command, args, url, env, headers, agents
        case localOnly = "local_only"
        case workingDirectory = "working_directory"
        case secretKeys = "secret_keys"
        case startupTimeoutSecs = "startup_timeout_secs"
        case callTimeoutSecs = "call_timeout_secs"
        case lastProbe = "last_probe"
        case openbotSyncStatus = "openbot_sync_status"
    }
}

struct AIMCPConfigWarning: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(agentID)|\(path)" }
    let agentID: String
    let path: String
    let message: String

    enum CodingKeys: String, CodingKey {
        case path, message
        case agentID = "agent_id"
    }
}

struct AIMCPDiscoveredServer: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(sourceAgent)|\(name)" }
    let sourceAgent: String
    let sourceLabel: String
    let name: String
    let transport: AIMCPTransport
    let enabled: Bool
    let command: String?
    let args: [String]
    let workingDirectory: String?
    let url: String?
    let nonSecretEnv: [String: String]
    let nonSecretHeaders: [String: String]
    let envKeys: [String]
    let headerKeys: [String]
    let plaintextSecretKeys: [String]
    let alreadyManaged: Bool
    let readonlySource: Bool

    enum CodingKeys: String, CodingKey {
        case name, transport, enabled, command, args, url
        case sourceAgent = "source_agent"
        case sourceLabel = "source_label"
        case workingDirectory = "working_directory"
        case nonSecretEnv = "non_secret_env"
        case nonSecretHeaders = "non_secret_headers"
        case envKeys = "env_keys"
        case headerKeys = "header_keys"
        case plaintextSecretKeys = "plaintext_secret_keys"
        case alreadyManaged = "already_managed"
        case readonlySource = "readonly_source"
    }
}

struct AIMCPDiscoveredResponse: Codable, Equatable, Sendable {
    let servers: [AIMCPDiscoveredServer]
    let configWarnings: [AIMCPConfigWarning]
    let secretBackend: String

    enum CodingKeys: String, CodingKey {
        case servers
        case configWarnings = "config_warnings"
        case secretBackend = "secret_backend"
    }
}

struct AIMCPTargetDiff: Codable, Equatable, Identifiable, Sendable {
    var id: String { agentID }
    let agentID: String
    let agentName: String
    let path: String
    let format: String
    let hasChanges: Bool
    let blockedError: String?
    let diff: String

    enum CodingKeys: String, CodingKey {
        case path, format, diff
        case agentID = "agent_id"
        case agentName = "agent_name"
        case hasChanges = "has_changes"
        case blockedError = "blocked_error"
    }
}

struct AIMCPBackupEntry: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let agentID: String
    let targetPath: String
    let backupPath: String
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case agentID = "agent_id"
        case targetPath = "target_path"
        case backupPath = "backup_path"
        case createdAt = "created_at"
    }
}

struct AIMCPSyncApplyResult: Codable, Equatable, Sendable {
    let writtenAgents: [String]
    let backups: [AIMCPBackupEntry]
    let errors: [AIMCPConfigWarning]

    enum CodingKeys: String, CodingKey {
        case backups, errors
        case writtenAgents = "written_agents"
    }
}

struct AIMCPOpenBotExport: Codable, Equatable, Sendable {
    let serverID: String
    let name: String
    let openbotSyncStatus: String
    let jsonSnippet: String
    let prompt: String
    let requiredSecretKeys: [String]

    enum CodingKeys: String, CodingKey {
        case name, prompt
        case serverID = "server_id"
        case openbotSyncStatus = "openbot_sync_status"
        case jsonSnippet = "json_snippet"
        case requiredSecretKeys = "required_secret_keys"
    }
}

enum AIMCPFilterTab: String, CaseIterable, Identifiable, Sendable {
    case all
    case stdio
    case http
    case attention

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .stdio: "stdio"
        case .http: "HTTP"
        case .attention: L("需注意")
        }
    }
}

// MARK: - Unified Agent Settings & Delete/Quick-Setup DTOs

enum AIAgentFilterTab: String, CaseIterable, Identifiable, Sendable {
    case all
    case enabled
    case detected

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .enabled: L("已启用")
        case .detected: L("已检测到")
        }
    }
}

struct AIUnifiedAgentInfo: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let shortLabel: String
    let title: String?
    let kind: String
    let enabled: Bool
    let detected: Bool
    let supportsSkills: Bool
    let supportsMCP: Bool
    let skillsDir: String?
    let defaultSkillsDir: String?
    let skillsIsSSOT: Bool
    let skillsReadonly: Bool
    let skillsMode: AISkillDeployMode
    let mcpConfigPath: String?
    let defaultMCPConfigPath: String?
    let mcpFormat: String?
    let mcpReadonly: Bool
    let deployedSkillCount: Int
    let configuredMCPCount: Int

    enum CodingKeys: String, CodingKey {
        case id, name, title, kind, enabled, detected
        case shortLabel = "short_label"
        case supportsSkills = "supports_skills"
        case supportsMCP = "supports_mcp"
        case skillsDir = "skills_dir"
        case defaultSkillsDir = "default_skills_dir"
        case skillsIsSSOT = "skills_is_ssot"
        case skillsReadonly = "skills_readonly"
        case skillsMode = "skills_mode"
        case mcpConfigPath = "mcp_config_path"
        case defaultMCPConfigPath = "default_mcp_config_path"
        case mcpFormat = "mcp_format"
        case mcpReadonly = "mcp_readonly"
        case deployedSkillCount = "deployed_skill_count"
        case configuredMCPCount = "configured_mcp_count"
    }

    var isCustom: Bool { kind == "custom" }
    var isBuiltInTool: Bool { kind == "tool" || kind == "openbot_global" }
    var isOpenBotAgent: Bool { kind == "openbot_agent" }
    var isProject: Bool { kind == "project" }
}

struct AIAgentsListResponse: Codable, Equatable, Sendable {
    let agents: [AIUnifiedAgentInfo]
    let centralSkillsDir: String

    enum CodingKeys: String, CodingKey {
        case agents
        case centralSkillsDir = "central_skills_dir"
    }
}

struct AISetupAllAgentsResponse: Codable, Equatable, Sendable {
    let targetAgentIDs: [String]
    let skillsDeployedCount: Int
    let skillsSkippedCount: Int
    let mcpAssignedCount: Int
    let mcpWrittenAgents: [String]
    let mcpBackupCount: Int
    let errors: [String]

    enum CodingKeys: String, CodingKey {
        case errors
        case targetAgentIDs = "target_agent_ids"
        case skillsDeployedCount = "skills_deployed_count"
        case skillsSkippedCount = "skills_skipped_count"
        case mcpAssignedCount = "mcp_assigned_count"
        case mcpWrittenAgents = "mcp_written_agents"
        case mcpBackupCount = "mcp_backup_count"
    }
}

struct AIBatchSkillOpResult: Codable, Equatable, Sendable {
    let okCount: Int
    let skipped: [String]
    let errors: [String]

    enum CodingKeys: String, CodingKey {
        case skipped, errors
        case okCount = "ok_count"
    }
}

struct AIDeleteSkillResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let id: String
    let removedFromAgents: [String]
    let skippedAgents: [String]
    let backupPath: String?
    let readonlySources: [String]

    enum CodingKeys: String, CodingKey {
        case ok, id
        case removedFromAgents = "removed_from_agents"
        case skippedAgents = "skipped_agents"
        case backupPath = "backup_path"
        case readonlySources = "readonly_sources"
    }
}

struct AIDeleteUnmanagedSkillResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let agentID: String
    let slug: String
    let backupPath: String?

    enum CodingKeys: String, CodingKey {
        case ok, slug
        case agentID = "agent_id"
        case backupPath = "backup_path"
    }
}

struct AISetMCPServerAgentsResponse: Codable, Equatable, Sendable {
    let server: AIMCPServerRecord
    let writtenAgents: [String]
    let backups: [AIMCPBackupEntry]
    let errors: [AIMCPConfigWarning]

    enum CodingKeys: String, CodingKey {
        case server, backups, errors
        case writtenAgents = "written_agents"
    }
}

struct AIApplyEnabledMCPResponse: Codable, Equatable, Sendable {
    let assignedCount: Int
    let writtenAgents: [String]
    let backups: [AIMCPBackupEntry]
    let errors: [AIMCPConfigWarning]

    enum CodingKeys: String, CodingKey {
        case backups, errors
        case assignedCount = "assigned_count"
        case writtenAgents = "written_agents"
    }
}

struct AIDeleteMCPServerResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let id: String
    let removedFromAgents: [String]
    let backups: [AIMCPBackupEntry]
    let errors: [AIMCPConfigWarning]
    let readonlySources: [String]

    enum CodingKeys: String, CodingKey {
        case ok, id, backups, errors
        case removedFromAgents = "removed_from_agents"
        case readonlySources = "readonly_sources"
    }
}

struct AIDeleteDiscoveredMCPResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let sourceAgent: String
    let name: String
    let backup: AIMCPBackupEntry?

    enum CodingKeys: String, CodingKey {
        case ok, name, backup
        case sourceAgent = "source_agent"
    }
}

// MARK: - Unified Local Model Hub DTOs

enum AIModelHubCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case llm
    case embedding
    case audio
    case vision

    var id: Self { self }

    var title: String {
        switch self {
        case .llm: "LLM"
        case .embedding: "Embedding"
        case .audio: L("语音")
        case .vision: L("图像")
        }
    }

    var symbol: String {
        switch self {
        case .llm: "text.bubble.fill"
        case .embedding: "point.3.connected.trianglepath.dotted"
        case .audio: "waveform"
        case .vision: "photo.stack.fill"
        }
    }

    var tint: Color {
        switch self {
        case .llm: .purple
        case .embedding: .teal
        case .audio: .blue
        case .vision: .orange
        }
    }
}

struct AIModelHubAsset: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let category: AIModelHubCategory
    let format: String
    let subRole: String?
    let architecture: String?
    let quantization: String?
    let sizeLabel: String?
    let contextLength: Int?
    let logicalSizeBytes: Int64
    let dedupedDiskBytes: Int64
    let sha256: String?
    let canonicalPath: String
    let storageMode: String
    let isReadonlySource: Bool
    var enabled: Bool
    let originTool: String
    let sourceRepo: String?
    let revision: String?
    let discoveredAt: String
    let volumeOnline: Bool
    var sharedTools: [String]
    let previouslySharedTools: [String]?
    let hasExternalOnnxData: Bool?
    let isDirectory: Bool?
    let memoryFit: AIMemoryFitDTO?
    let ollamaModelName: String?

    enum CodingKeys: String, CodingKey {
        case id, category, format, architecture, quantization, sha256, enabled, revision
        case displayName = "display_name"
        case subRole = "sub_role"
        case sizeLabel = "size_label"
        case contextLength = "context_length"
        case logicalSizeBytes = "logical_size_bytes"
        case dedupedDiskBytes = "deduped_disk_bytes"
        case canonicalPath = "canonical_path"
        case storageMode = "storage_mode"
        case isReadonlySource = "is_readonly_source"
        case originTool = "origin_tool"
        case sourceRepo = "source_repo"
        case discoveredAt = "discovered_at"
        case volumeOnline = "volume_online"
        case sharedTools = "shared_tools"
        case previouslySharedTools = "previously_shared_tools"
        case hasExternalOnnxData = "has_external_onnx_data"
        case isDirectory = "is_directory"
        case memoryFit = "memory_fit"
        case ollamaModelName = "ollama_model_name"
    }

    var shortFormatBadge: String {
        let base: String
        switch format {
        case "gguf_llm": base = "GGUF"
        case "gguf_vlm": base = "GGUF·VLM"
        case "gguf_mmproj": base = "mmproj"
        case "comfyui_gguf": base = "GGUF·CV"
        case "mlx": base = "MLX"
        case "safetensors": base = "Safetensors"
        case "onnx_asr": base = "ONNX·ASR"
        case "onnx_tts": base = "ONNX·TTS"
        case "onnx_embed": base = "ONNX"
        case "diffusion": base = subRole?.uppercased() ?? "Diffusion"
        case "coreml": base = "CoreML"
        case "ollama_blob": base = "Ollama"
        default: base = format
        }
        if let q = quantization, !q.isEmpty {
            return "\(base) · \(q)"
        }
        return base
    }

    var originToolDisplayName: String {
        Self.toolDisplayName(originTool)
    }

    static func toolDisplayName(_ id: String) -> String {
        switch id {
        case "central_hub": L("中央库")
        case "ollama": "Ollama"
        case "openbot": "OpenBot"
        case "prismkit_voice": "PrismKit"
        case "hf_hub": "HF"
        case "modelscope": "ModelScope"
        case "lm_studio": "LM Studio"
        case "llama_cpp": "llama.cpp"
        case "comfyui": "ComfyUI"
        case "magpie": "Magpie"
        case "jan": "Jan"
        case "gpt4all": "GPT4All"
        case "mlx_lm": "MLX"
        default: id
        }
    }

    static func linkKindLabel(_ kind: String?) -> String {
        switch kind {
        case "apfs_clone": L("APFS 零拷贝")
        case "hardlink": L("硬链")
        case "symlink": L("软链")
        case "junction": "Junction"
        case "ollama_register": L("Ollama 注册")
        case "extra_paths_yaml": "YAML"
        case "readonly_ref", "origin": L("只读引用")
        case "copy": L("独立副本")
        default: L("未共享")
        }
    }
}

struct AIModelHubDeletePreview: Codable, Equatable, Sendable {
    let assetID: String
    let confirmToken: String
    let nlink: Int
    let deploymentCount: Int
    let honestFreedBytes: Int64
    let freedHint: String
    let usesOllamaAPI: Bool
    let isReadonlySource: Bool
    let isActiveInUse: Bool
    let activeReason: String?

    enum CodingKeys: String, CodingKey {
        case nlink
        case assetID = "asset_id"
        case confirmToken = "confirm_token"
        case deploymentCount = "deployment_count"
        case honestFreedBytes = "honest_freed_bytes"
        case freedHint = "freed_hint"
        case usesOllamaAPI = "uses_ollama_api"
        case isReadonlySource = "is_readonly_source"
        case isActiveInUse = "is_active_in_use"
        case activeReason = "active_reason"
    }
}

struct AIModelHubToolShareEntry: Codable, Identifiable, Equatable, Sendable {
    var id: String { toolID }
    let toolID: String
    let toolName: String
    let compatible: Bool
    let incompatibleReason: String?
    let isReadonlySource: Bool
    var shared: Bool
    let linkKind: String?
    let targetPath: String?

    enum CodingKeys: String, CodingKey {
        case compatible, shared
        case toolID = "tool_id"
        case toolName = "tool_name"
        case incompatibleReason = "incompatible_reason"
        case isReadonlySource = "is_readonly_source"
        case linkKind = "link_kind"
        case targetPath = "target_path"
    }
}

struct AIModelHubAssetDetail: Codable, Equatable, Sendable {
    let asset: AIModelHubAsset
    let matrix: [AIModelHubToolShareEntry]
    let deletePreview: AIModelHubDeletePreview

    enum CodingKeys: String, CodingKey {
        case asset, matrix
        case deletePreview = "delete_preview"
    }
}

struct AIModelHubDedupeGroup: Codable, Identifiable, Equatable, Sendable {
    var id: String { groupID }
    let groupID: String
    let sha256: String
    let keepCanonicalPath: String
    let keepReason: String
    let keepIsReadonly: Bool
    let replaceTargets: [String]
    let fileSizeBytes: Int64
    let reclaimableBytes: Int64
    let warnings: [String]

    enum CodingKeys: String, CodingKey {
        case sha256, warnings
        case groupID = "group_id"
        case keepCanonicalPath = "keep_canonical_path"
        case keepReason = "keep_reason"
        case keepIsReadonly = "keep_is_readonly"
        case replaceTargets = "replace_targets"
        case fileSizeBytes = "file_size_bytes"
        case reclaimableBytes = "reclaimable_bytes"
    }
}

struct AIModelHubDedupePreview: Codable, Identifiable, Equatable, Sendable {
    var id: String { planID }
    let planID: String
    let totalReclaimableBytes: Int64
    let groups: [AIModelHubDedupeGroup]
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case groups
        case planID = "plan_id"
        case totalReclaimableBytes = "total_reclaimable_bytes"
        case createdAt = "created_at"
    }
}

struct AIModelHubDedupeApplyResult: Codable, Equatable, Sendable {
    let planID: String
    let replacedCount: Int
    let skippedCount: Int
    let freedBytes: Int64
    let warnings: [String]

    enum CodingKeys: String, CodingKey {
        case warnings
        case planID = "plan_id"
        case replacedCount = "replaced_count"
        case skippedCount = "skipped_count"
        case freedBytes = "freed_bytes"
    }
}

struct AIModelHubPartialArtifact: Codable, Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let sourceTool: String
    let kind: String
    let sizeBytes: Int64
    let modifiedAt: String
    let ageSeconds: Int64
    let isActiveDownload: Bool
    let quietWindowBlocked: Bool
    let skipReason: String?

    enum CodingKeys: String, CodingKey {
        case path, kind
        case sourceTool = "source_tool"
        case sizeBytes = "size_bytes"
        case modifiedAt = "modified_at"
        case ageSeconds = "age_seconds"
        case isActiveDownload = "is_active_download"
        case quietWindowBlocked = "quiet_window_blocked"
        case skipReason = "skip_reason"
    }
}

struct AIModelHubBrokenLink: Codable, Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let target: String
    let sourceTool: String

    enum CodingKeys: String, CodingKey {
        case path, target
        case sourceTool = "source_tool"
    }
}

struct AIModelHubOfflineVolume: Codable, Identifiable, Equatable, Sendable {
    var id: String { rootPath }
    let rootPath: String
    let affectedAssets: Int
    let toolID: String

    enum CodingKeys: String, CodingKey {
        case rootPath = "root_path"
        case affectedAssets = "affected_assets"
        case toolID = "tool_id"
    }
}

struct AIModelHubHealthResponse: Codable, Equatable, Sendable {
    let duplicateGroups: [AIModelHubDedupeGroup]
    let totalReclaimableBytes: Int64
    let partialArtifacts: [AIModelHubPartialArtifact]
    let totalPartialBytes: Int64
    let brokenLinks: [AIModelHubBrokenLink]
    let offlineVolumes: [AIModelHubOfflineVolume]
    let scannedAt: String

    enum CodingKeys: String, CodingKey {
        case duplicateGroups = "duplicate_groups"
        case totalReclaimableBytes = "total_reclaimable_bytes"
        case partialArtifacts = "partial_artifacts"
        case totalPartialBytes = "total_partial_bytes"
        case brokenLinks = "broken_links"
        case offlineVolumes = "offline_volumes"
        case scannedAt = "scanned_at"
    }

    var issueCount: Int {
        duplicateGroups.count + partialArtifacts.count + brokenLinks.count + offlineVolumes.count
    }
}

struct AIModelHubCustomScanDir: Codable, Identifiable, Equatable, Sendable {
    var id: String { path }
    var path: String
    var readonly: Bool
    var enabled: Bool
}

struct AIModelHubSettings: Codable, Equatable, Sendable {
    var hubRootDir: String
    var customScanDirs: [AIModelHubCustomScanDir]
    var defaultLinkMode: String
    var offlineVolumePolicy: String

    enum CodingKeys: String, CodingKey {
        case hubRootDir = "hub_root_dir"
        case customScanDirs = "custom_scan_dirs"
        case defaultLinkMode = "default_link_mode"
        case offlineVolumePolicy = "offline_volume_policy"
    }
}

struct AIModelHubMigrationPlan: Codable, Equatable, Sendable {
    let sourceRoot: String
    let targetRoot: String
    let totalBytes: Int64
    let targetFreeBytes: Int64
    let sourceFreeBytes: Int64
    let isCrossVolume: Bool
    let sufficientSpace: Bool
    let assetCount: Int
    let estimatedSeconds: Int64

    enum CodingKeys: String, CodingKey {
        case sourceRoot = "source_root"
        case targetRoot = "target_root"
        case totalBytes = "total_bytes"
        case targetFreeBytes = "target_free_bytes"
        case sourceFreeBytes = "source_free_bytes"
        case isCrossVolume = "is_cross_volume"
        case sufficientSpace = "sufficient_space"
        case assetCount = "asset_count"
        case estimatedSeconds = "estimated_seconds"
    }
}

struct AIModelHubMigrationResult: Codable, Equatable, Sendable {
    let newHubRoot: String
    let movedAssets: Int
    let verifiedBytes: Int64
    let trashedOldRoot: String?

    enum CodingKeys: String, CodingKey {
        case newHubRoot = "new_hub_root"
        case movedAssets = "moved_assets"
        case verifiedBytes = "verified_bytes"
        case trashedOldRoot = "trashed_old_root"
    }
}

struct AIModelHubScanSummary: Codable, Equatable, Sendable {
    let managedCount: Int
    let unmanagedCount: Int
    let logicalTotalBytes: Int64
    let dedupedDiskBytes: Int64
    let duplicateGroups: Int
    let partialCount: Int
    let offlineVolumeCount: Int
    let elapsedMs: Int64

    enum CodingKeys: String, CodingKey {
        case managedCount = "managed_count"
        case unmanagedCount = "unmanaged_count"
        case logicalTotalBytes = "logical_total_bytes"
        case dedupedDiskBytes = "deduped_disk_bytes"
        case duplicateGroups = "duplicate_groups"
        case partialCount = "partial_count"
        case offlineVolumeCount = "offline_volume_count"
        case elapsedMs = "elapsed_ms"
    }
}

struct AIModelHubAdoptResult: Codable, Equatable, Sendable {
    let adopted: [AIModelHubAsset]
    let skipped: [String]
    let errors: [String]
}

struct AIModelHubCleanupResult: Codable, Equatable, Sendable {
    let trashedPaths: [String]
    let freedBytes: Int64
    let skipped: [String]

    enum CodingKeys: String, CodingKey {
        case skipped
        case trashedPaths = "trashed_paths"
        case freedBytes = "freed_bytes"
    }
}

struct AIModelHubDeleteResult: Codable, Equatable, Sendable {
    let assetID: String
    let deleted: Bool
    let method: String
    let honestFreedBytes: Int64
    let freedHint: String

    enum CodingKeys: String, CodingKey {
        case deleted, method
        case assetID = "asset_id"
        case honestFreedBytes = "honest_freed_bytes"
        case freedHint = "freed_hint"
    }
}

struct AIPendingHubDelete: Identifiable, Equatable {
    var id: String { preview.assetID }
    let asset: AIModelHubAsset
    let preview: AIModelHubDeletePreview
}

struct AIPendingCrossVolumeAdopt: Identifiable, Equatable {
    let id = UUID()
    let paths: [String]
    let mode: String
}

// MARK: - Memory & Sessions v2.0 DTOs

struct AICoreBlock: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    let scopeKind: String
    let scopeKey: String
    let content: String
    let byteLen: Int
    let byteLimit: Int
    let userLocked: Bool
    let priority: Int
    let privacyTag: String
    let hlcTs: String
    let originPeer: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id, label, content, priority
        case scopeKind = "scope_kind"
        case scopeKey = "scope_key"
        case byteLen = "byte_len"
        case byteLimit = "byte_limit"
        case userLocked = "user_locked"
        case privacyTag = "privacy_tag"
        case hlcTs = "hlc_ts"
        case originPeer = "origin_peer"
        case updatedAt = "updated_at"
    }
}

struct AICoreBlocksResponse: Codable, Equatable, Sendable {
    let blocks: [AICoreBlock]
    let usedBytes: Int
    let budgetBytes: Int
    let estimatedTokens: Int
    let status: String

    enum CodingKeys: String, CodingKey {
        case blocks, status
        case usedBytes = "used_bytes"
        case budgetBytes = "budget_bytes"
        case estimatedTokens = "estimated_tokens"
    }
}

struct AIMemoryEntry: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let content: String
    let why: String
    let normalizedHash: String
    let kind: String
    let scopeKind: String
    let scopeKey: String
    let tags: [String]
    let origin: String
    let sourceSessionID: String?
    let confidence: Double
    let validFrom: String
    let validUntil: String?
    let createdAt: String
    let expiredAt: String?
    let supersededBy: String?
    let accessCount: Int
    let lastAccessedAt: String?
    let pinned: Bool
    let halflifeDays: Int
    let privacyTag: String
    let hlcTs: String
    let originPeer: String
    let conflictOf: String?
    let deletedAt: String?
    let hasConflict: Bool
    let hasContradiction: Bool
    let score: Double
    let decayFactor: Double

    enum CodingKeys: String, CodingKey {
        case id, title, content, why, kind, tags, origin, confidence, pinned, score
        case normalizedHash = "normalized_hash"
        case scopeKind = "scope_kind"
        case scopeKey = "scope_key"
        case sourceSessionID = "source_session_id"
        case validFrom = "valid_from"
        case validUntil = "valid_until"
        case createdAt = "created_at"
        case expiredAt = "expired_at"
        case supersededBy = "superseded_by"
        case accessCount = "access_count"
        case lastAccessedAt = "last_accessed_at"
        case halflifeDays = "halflife_days"
        case privacyTag = "privacy_tag"
        case hlcTs = "hlc_ts"
        case originPeer = "origin_peer"
        case conflictOf = "conflict_of"
        case deletedAt = "deleted_at"
        case hasConflict = "has_conflict"
        case hasContradiction = "has_contradiction"
        case decayFactor = "decay_factor"
    }
}

struct AIMemoryLink: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(srcID)|\(dstID)|\(relType)" }
    let srcID: String
    let dstID: String
    let relType: String
    let createdAt: String
    let hlcTs: String

    enum CodingKeys: String, CodingKey {
        case srcID = "src_id"
        case dstID = "dst_id"
        case relType = "rel_type"
        case createdAt = "created_at"
        case hlcTs = "hlc_ts"
    }
}

struct AIMemoryDetail: Codable, Equatable, Sendable {
    let entry: AIMemoryEntry
    let links: [AIMemoryLink]
    let evolutionChain: [AIMemoryEntry]
    let conflicts: [AIMemoryEntry]

    enum CodingKeys: String, CodingKey {
        case entry, links, conflicts
        case evolutionChain = "evolution_chain"
    }
}

struct AIMemoryConflictPair: Codable, Equatable, Identifiable, Sendable {
    var id: String { conflict.id }
    let base: AIMemoryEntry
    let conflict: AIMemoryEntry
}

struct AICreateMemoryResponse: Codable, Equatable, Sendable {
    let staged: Bool
    let entry: AIMemoryEntry?
    let stagingItem: AIMemoryStagingItem?
    let riskFlags: [String]

    enum CodingKeys: String, CodingKey {
        case staged, entry
        case stagingItem = "staging_item"
        case riskFlags = "risk_flags"
    }
}

struct AIMemoryStagingItem: Codable, Equatable, Identifiable, Sendable {
    var id: String { stagingID }
    let stagingID: String
    let sourceKind: String
    let sourceRef: String
    let proposedOp: String
    let targetMemoryID: String?
    let payloadTitle: String
    let payloadContent: String
    let payloadWhy: String
    let payloadKind: String
    let payloadScopeKind: String
    let payloadScopeKey: String
    let riskFlags: [String]
    let lockedBlockConflict: Bool
    let clockDrift: Bool
    let status: String
    let createdAt: String
    let decidedAt: String?

    enum CodingKeys: String, CodingKey {
        case stagingID = "staging_id"
        case sourceKind = "source_kind"
        case sourceRef = "source_ref"
        case proposedOp = "proposed_op"
        case targetMemoryID = "target_memory_id"
        case payload
        case riskFlags = "risk_flags"
        case lockedBlockConflict = "locked_block_conflict"
        case clockDrift = "clock_drift"
        case status
        case createdAt = "created_at"
        case decidedAt = "decided_at"
    }

    private struct PayloadFields: Decodable {
        let title: String?
        let content: String?
        let why: String?
        let kind: String?
        let scope_kind: String?
        let scope_key: String?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stagingID = try c.decode(String.self, forKey: .stagingID)
        sourceKind = try c.decode(String.self, forKey: .sourceKind)
        sourceRef = try c.decodeIfPresent(String.self, forKey: .sourceRef) ?? ""
        proposedOp = try c.decode(String.self, forKey: .proposedOp)
        targetMemoryID = try c.decodeIfPresent(String.self, forKey: .targetMemoryID)
        let pf = try? c.decode(PayloadFields.self, forKey: .payload)
        payloadTitle = pf?.title ?? ""
        payloadContent = pf?.content ?? ""
        payloadWhy = pf?.why ?? ""
        payloadKind = pf?.kind ?? "fact"
        payloadScopeKind = pf?.scope_kind ?? "global"
        payloadScopeKey = pf?.scope_key ?? ""
        riskFlags = try c.decodeIfPresent([String].self, forKey: .riskFlags) ?? []
        lockedBlockConflict = try c.decodeIfPresent(Bool.self, forKey: .lockedBlockConflict) ?? false
        clockDrift = try c.decodeIfPresent(Bool.self, forKey: .clockDrift) ?? false
        status = try c.decode(String.self, forKey: .status)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        decidedAt = try c.decodeIfPresent(String.self, forKey: .decidedAt)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(stagingID, forKey: .stagingID)
        try c.encode(sourceKind, forKey: .sourceKind)
        try c.encode(sourceRef, forKey: .sourceRef)
        try c.encode(proposedOp, forKey: .proposedOp)
        try c.encodeIfPresent(targetMemoryID, forKey: .targetMemoryID)
        try c.encode(riskFlags, forKey: .riskFlags)
        try c.encode(lockedBlockConflict, forKey: .lockedBlockConflict)
        try c.encode(clockDrift, forKey: .clockDrift)
        try c.encode(status, forKey: .status)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(decidedAt, forKey: .decidedAt)
    }
}

struct AIApproveSafeBatchResponse: Codable, Equatable, Sendable {
    let approvedCount: Int
    let skippedCount: Int
    let approvedIDs: [String]
    let skippedReasons: [String]

    enum CodingKeys: String, CodingKey {
        case approvedCount = "approved_count"
        case skippedCount = "skipped_count"
        case approvedIDs = "approved_ids"
        case skippedReasons = "skipped_reasons"
    }
}

struct AIMemorySyncBatch: Codable, Equatable, Identifiable, Sendable {
    var id: String { batchID }
    let batchID: String
    let fromPeer: String
    let appliedAt: String
    let itemCount: Int
    let rolledBackAt: String?

    enum CodingKeys: String, CodingKey {
        case batchID = "batch_id"
        case fromPeer = "from_peer"
        case appliedAt = "applied_at"
        case itemCount = "item_count"
        case rolledBackAt = "rolled_back_at"
    }
}

struct AISessionSource: Codable, Equatable, Identifiable, Sendable {
    var id: String { toolID }
    let toolID: String
    let displayName: String
    let enabled: Bool
    let detected: Bool
    let resolvedPath: String?
    let exportPaths: [String]
    let indexedCount: Int
    let lastScanAt: String?
    let lastError: String?
    let isExportOnly: Bool

    enum CodingKeys: String, CodingKey {
        case enabled, detected
        case toolID = "tool_id"
        case displayName = "display_name"
        case resolvedPath = "resolved_path"
        case exportPaths = "export_paths"
        case indexedCount = "indexed_count"
        case lastScanAt = "last_scan_at"
        case lastError = "last_error"
        case isExportOnly = "is_export_only"
    }
}

struct AIScanSessionsReport: Codable, Equatable, Sendable {
    let scannedTools: Int
    let scannedFiles: Int
    let skippedBlacklisted: Int
    let indexedSessions: Int
    let warnings: [String]
    let elapsedMs: Int

    enum CodingKeys: String, CodingKey {
        case warnings
        case scannedTools = "scanned_tools"
        case scannedFiles = "scanned_files"
        case skippedBlacklisted = "skipped_blacklisted"
        case indexedSessions = "indexed_sessions"
        case elapsedMs = "elapsed_ms"
    }
}

struct AISessionSearchHit: Codable, Equatable, Identifiable, Sendable {
    var id: String { sessionID }
    let sessionID: String
    let toolID: String
    let title: String
    let project: String
    let updatedAt: String
    let messageCount: Int
    let originPeer: String
    let snippet: String

    enum CodingKeys: String, CodingKey {
        case title, project, snippet
        case sessionID = "session_id"
        case toolID = "tool_id"
        case updatedAt = "updated_at"
        case messageCount = "message_count"
        case originPeer = "origin_peer"
    }
}

struct AISessionChunk: Codable, Equatable, Identifiable, Sendable {
    var id: Int { chunkIndex }
    let chunkIndex: Int
    let role: String
    let content: String
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case role, content
        case chunkIndex = "chunk_index"
        case createdAt = "created_at"
    }
}

struct AISessionDetail: Codable, Equatable, Sendable {
    let sessionID: String
    let toolID: String
    let externalID: String
    let title: String
    let project: String
    let startedAt: String
    let updatedAt: String
    let messageCount: Int
    let originPeer: String
    let chunks: [AISessionChunk]
    let totalCharsReturned: Int
    let hasMore: Bool
    let nextFrom: Int?

    enum CodingKeys: String, CodingKey {
        case title, project, chunks
        case sessionID = "session_id"
        case toolID = "tool_id"
        case externalID = "external_id"
        case startedAt = "started_at"
        case updatedAt = "updated_at"
        case messageCount = "message_count"
        case originPeer = "origin_peer"
        case totalCharsReturned = "total_chars_returned"
        case hasMore = "has_more"
        case nextFrom = "next_from"
    }
}

struct AISessionHandoff: Codable, Equatable, Sendable {
    let sessionID: String
    let goal: String
    let decisions: [String]
    let modifiedFiles: [String]
    let openTodos: [String]
    let constraintsAndPitfalls: [String]
    let sourceSessionRef: String
    let tokenEstimate: Int
    let mode: String
    let markdown: String
    let generatedAt: String

    enum CodingKeys: String, CodingKey {
        case goal, decisions, mode, markdown
        case sessionID = "session_id"
        case modifiedFiles = "modified_files"
        case openTodos = "open_todos"
        case constraintsAndPitfalls = "constraints_and_pitfalls"
        case sourceSessionRef = "source_session_ref"
        case tokenEstimate = "token_estimate"
        case generatedAt = "generated_at"
    }
}

struct AIRuleBridgeTarget: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    let path: String
    let exists: Bool
    let hasNewMarkers: Bool
    let hasLegacyMarkers: Bool
    let needsMigration: Bool
    let status: String

    enum CodingKeys: String, CodingKey {
        case id, label, path, exists, status
        case hasNewMarkers = "has_new_markers"
        case hasLegacyMarkers = "has_legacy_markers"
        case needsMigration = "needs_migration"
    }
}

struct AIRuleTargetDiff: Codable, Equatable, Identifiable, Sendable {
    var id: String { path }
    let path: String
    let hasChanges: Bool
    let needsMigration: Bool
    let diff: String

    enum CodingKeys: String, CodingKey {
        case path, diff
        case hasChanges = "has_changes"
        case needsMigration = "needs_migration"
    }
}

struct AIRuleBridgePreviewResponse: Codable, Equatable, Identifiable, Sendable {
    var id: String { confirmToken }
    let diffs: [AIRuleTargetDiff]
    let confirmToken: String
    let includeWhy: Bool

    enum CodingKeys: String, CodingKey {
        case diffs
        case confirmToken = "confirm_token"
        case includeWhy = "include_why"
    }
}

struct AIMemoryMCPTargetStatus: Codable, Equatable, Identifiable, Sendable {
    var id: String { agentID }
    let agentID: String
    let name: String
    let configPath: String
    let installed: Bool
    let readonly: Bool

    enum CodingKeys: String, CodingKey {
        case name, installed, readonly
        case agentID = "agent_id"
        case configPath = "config_path"
    }
}

struct AIMemoryMCPSnippets: Codable, Equatable, Sendable {
    let command: String
    let args: [String]
    let jsonSnippet: String
    let tomlSnippet: String

    enum CodingKeys: String, CodingKey {
        case command, args
        case jsonSnippet = "json_snippet"
        case tomlSnippet = "toml_snippet"
    }
}

struct AIWikiBridgeStatus: Codable, Equatable, Sendable {
    let detected: Bool
    let rootPath: String?
    let protectedRules: [String]

    enum CodingKeys: String, CodingKey {
        case detected
        case rootPath = "root_path"
        case protectedRules = "protected_rules"
    }
}

struct AIPhase4HintStatus: Codable, Equatable, Sendable {
    let enabled: Bool
    let detectedEmbeddingModels: [String]
    let detectedDistillModels: [String]
    let note: String

    enum CodingKeys: String, CodingKey {
        case enabled, note
        case detectedEmbeddingModels = "detected_embedding_models"
        case detectedDistillModels = "detected_distill_models"
    }
}

// MARK: - Wave 2B LAN Secure Sync DTOs

enum AISyncDirection: String, CaseIterable, Identifiable, Codable, Sendable {
    case bidirectional
    case sendOnly = "send_only"
    case receiveOnly = "receive_only"
    case paused

    var id: Self { self }

    var title: String {
        switch self {
        case .bidirectional: L("双向")
        case .sendOnly: L("仅发")
        case .receiveOnly: L("仅收")
        case .paused: L("暂停")
        }
    }
}

enum AISyncOutboundMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case hold
    case redact

    var id: Self { self }

    var title: String {
        switch self {
        case .hold: L("严格挂起待处理（推荐）")
        case .redact: L("自动脱敏后发送")
        }
    }
}

enum AISyncInboundMemoryMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case staging
    case autoMerge = "auto_merge"

    var id: Self { self }

    var title: String {
        switch self {
        case .staging: L("进入待审核收件箱（推荐）")
        case .autoMerge: L("直接合并（高信任）")
        }
    }
}

struct AISyncNetworkFingerprint: Codable, Equatable, Sendable {
    let gatewayMac: String
    let gatewayIP: String
    let subnetCIDR: String
    let interfaceKind: String
    let fingerprintHash: String

    enum CodingKeys: String, CodingKey {
        case gatewayMac = "gateway_mac"
        case gatewayIP = "gateway_ip"
        case subnetCIDR = "subnet_cidr"
        case interfaceKind = "interface_kind"
        case fingerprintHash = "fingerprint_hash"
    }
}

struct AISyncStatus: Codable, Equatable, Sendable {
    let enabled: Bool
    let deviceName: String
    let peerID: String
    let peerIDShort: String
    let state: String
    let trustedNetworksOnly: Bool
    let allowVPNInterfaces: Bool
    let outboundSecretMode: String
    let inboundMemoryMode: String
    let networkSecurityMode: String
    let strictPairing: Bool
    let stealthModeActive: Bool
    let cryptoSuite: String
    let listenPort: Int?
    let currentNetwork: AISyncNetworkFingerprint?
    let currentNetworkTrusted: Bool
    let currentNetworkLabel: String?
    let onlinePeersCount: Int
    let totalPeersCount: Int
    let recentSanitizedCount: Int
    let pendingHeldCount: Int
    let keyStoreBackend: String

    enum CodingKeys: String, CodingKey {
        case enabled, state
        case deviceName = "device_name"
        case peerID = "peer_id"
        case peerIDShort = "peer_id_short"
        case trustedNetworksOnly = "trusted_networks_only"
        case allowVPNInterfaces = "allow_vpn_interfaces"
        case outboundSecretMode = "outbound_secret_mode"
        case inboundMemoryMode = "inbound_memory_mode"
        case networkSecurityMode = "network_security_mode"
        case strictPairing = "strict_pairing"
        case stealthModeActive = "stealth_mode_active"
        case cryptoSuite = "crypto_suite"
        case listenPort = "listen_port"
        case currentNetwork = "current_network"
        case currentNetworkTrusted = "current_network_trusted"
        case currentNetworkLabel = "current_network_label"
        case onlinePeersCount = "online_peers_count"
        case totalPeersCount = "total_peers_count"
        case recentSanitizedCount = "recent_sanitized_count"
        case pendingHeldCount = "pending_held_count"
        case keyStoreBackend = "key_store_backend"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        deviceName = try c.decode(String.self, forKey: .deviceName)
        peerID = try c.decode(String.self, forKey: .peerID)
        peerIDShort = try c.decode(String.self, forKey: .peerIDShort)
        state = try c.decode(String.self, forKey: .state)
        trustedNetworksOnly = try c.decodeIfPresent(Bool.self, forKey: .trustedNetworksOnly) ?? false
        allowVPNInterfaces = try c.decode(Bool.self, forKey: .allowVPNInterfaces)
        outboundSecretMode = try c.decode(String.self, forKey: .outboundSecretMode)
        inboundMemoryMode = try c.decode(String.self, forKey: .inboundMemoryMode)
        networkSecurityMode = try c.decodeIfPresent(String.self, forKey: .networkSecurityMode) ?? "zero_trust_always"
        strictPairing = try c.decodeIfPresent(Bool.self, forKey: .strictPairing) ?? true
        stealthModeActive = try c.decodeIfPresent(Bool.self, forKey: .stealthModeActive) ?? false
        cryptoSuite = try c.decodeIfPresent(String.self, forKey: .cryptoSuite) ?? "knock-v2+tls1.3-mtls+chacha20poly1305-padded"
        listenPort = try c.decodeIfPresent(Int.self, forKey: .listenPort)
        currentNetwork = try c.decodeIfPresent(AISyncNetworkFingerprint.self, forKey: .currentNetwork)
        currentNetworkTrusted = try c.decodeIfPresent(Bool.self, forKey: .currentNetworkTrusted) ?? false
        currentNetworkLabel = try c.decodeIfPresent(String.self, forKey: .currentNetworkLabel)
        onlinePeersCount = try c.decode(Int.self, forKey: .onlinePeersCount)
        totalPeersCount = try c.decode(Int.self, forKey: .totalPeersCount)
        recentSanitizedCount = try c.decode(Int.self, forKey: .recentSanitizedCount)
        pendingHeldCount = try c.decode(Int.self, forKey: .pendingHeldCount)
        keyStoreBackend = try c.decode(String.self, forKey: .keyStoreBackend)
    }
}

struct AISyncEffectiveDirection: Codable, Equatable, Sendable {
    let local: String
    let remote: String?
    let effective: String
    let canPush: Bool
    let canPull: Bool
    let restrictionCode: String?

    enum CodingKeys: String, CodingKey {
        case local, remote, effective
        case canPush = "can_push"
        case canPull = "can_pull"
        case restrictionCode = "restriction_code"
    }

    var restrictionHint: String? {
        switch restrictionCode {
        case "remote_send_only": L("受对方「仅发」限制，当前实际仅收")
        case "remote_receive_only": L("受对方「仅收」限制，当前实际仅发")
        case "both_send_only": L("双方均设为仅发，请至少一端改为仅收或双向")
        case "both_receive_only": L("双方均设为仅收，无数据流动")
        case "remote_paused": L("对端已暂停此域同步")
        default: nil
        }
    }
}

struct AISyncPeer: Codable, Equatable, Identifiable, Sendable {
    var id: String { peerID }
    let peerID: String
    let deviceName: String
    let os: String
    let lastEndpoint: String?
    let status: String
    let memoryDirection: String
    let sessionsDirection: String
    let memoryEffective: AISyncEffectiveDirection
    let sessionsEffective: AISyncEffectiveDirection
    let inboundMemoryMode: String
    let pausedManual: Bool
    let revokedByRemote: Bool
    let bytesSent: Int64
    let bytesReceived: Int64
    let itemsSent: Int64
    let itemsReceived: Int64
    let lastSyncAt: String?
    let pairedAt: String

    enum CodingKeys: String, CodingKey {
        case os, status
        case peerID = "peer_id"
        case deviceName = "device_name"
        case lastEndpoint = "last_endpoint"
        case memoryDirection = "memory_direction"
        case sessionsDirection = "sessions_direction"
        case memoryEffective = "memory_effective"
        case sessionsEffective = "sessions_effective"
        case inboundMemoryMode = "inbound_memory_mode"
        case pausedManual = "paused_manual"
        case revokedByRemote = "revoked_by_remote"
        case bytesSent = "bytes_sent"
        case bytesReceived = "bytes_received"
        case itemsSent = "items_sent"
        case itemsReceived = "items_received"
        case lastSyncAt = "last_sync_at"
        case pairedAt = "paired_at"
    }
}

struct AISyncPairingHostResponse: Codable, Equatable, Sendable {
    let sessionID: String
    let pin: String
    let qrPayload: String
    let qrSecret: String
    let expiresAt: String
    let listenPort: Int
    let strictPairing: Bool
    let suggestedEndpoint: String?

    enum CodingKeys: String, CodingKey {
        case pin
        case sessionID = "session_id"
        case qrPayload = "qr_payload"
        case qrSecret = "qr_secret"
        case expiresAt = "expires_at"
        case listenPort = "listen_port"
        case strictPairing = "strict_pairing"
        case suggestedEndpoint = "suggested_endpoint"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        pin = try c.decode(String.self, forKey: .pin)
        qrPayload = try c.decode(String.self, forKey: .qrPayload)
        qrSecret = try c.decode(String.self, forKey: .qrSecret)
        expiresAt = try c.decode(String.self, forKey: .expiresAt)
        listenPort = try c.decode(Int.self, forKey: .listenPort)
        strictPairing = try c.decodeIfPresent(Bool.self, forKey: .strictPairing) ?? true
        suggestedEndpoint = try c.decodeIfPresent(String.self, forKey: .suggestedEndpoint)
    }
}

struct AISyncPairingJoinResponse: Codable, Equatable, Sendable {
    let sessionID: String
    let peerID: String
    let peerName: String
    let peerOS: String
    let sasCode: String
    let sasWords: [String]
    let expiresAt: String

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case peerID = "peer_id"
        case peerName = "peer_name"
        case peerOS = "peer_os"
        case sasCode = "sas_code"
        case sasWords = "sas_words"
        case expiresAt = "expires_at"
    }
}

struct AISyncPairingConfirmResponse: Codable, Equatable, Sendable {
    let confirmed: Bool
    let message: String
}

struct AISyncAuditEntry: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let createdAt: String
    let peerID: String?
    let peerName: String?
    let domainID: String?
    let eventKind: String
    let ruleCategories: [String]
    let itemCount: Int
    let bytesCount: Int64
    let batchID: String?
    let rollbackable: Bool
    let rolledBackAt: String?
    let summarySafe: String

    enum CodingKeys: String, CodingKey {
        case id, rollbackable
        case createdAt = "created_at"
        case peerID = "peer_id"
        case peerName = "peer_name"
        case domainID = "domain_id"
        case eventKind = "event_kind"
        case ruleCategories = "rule_categories"
        case itemCount = "item_count"
        case bytesCount = "bytes_count"
        case batchID = "batch_id"
        case rolledBackAt = "rolled_back_at"
        case summarySafe = "summary_safe"
    }
}

struct AISyncHeldItem: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let createdAt: String
    let peerID: String
    let domainID: String
    let recordID: String
    let ruleCategories: [String]
    let previewRedacted: String
    let status: String

    enum CodingKeys: String, CodingKey {
        case id, status
        case createdAt = "created_at"
        case peerID = "peer_id"
        case domainID = "domain_id"
        case recordID = "record_id"
        case ruleCategories = "rule_categories"
        case previewRedacted = "preview_redacted"
    }
}

struct AILanSyncMicroStripInfo: Equatable, Sendable {
    let symbol: String
    let text: String
    let isWarning: Bool
}

enum AILanSyncValidator {
    /// Client-side pre-check mirroring Rust `validate_manual_endpoint` (RFC1918 / link-local / CGNAT / ULA).
    static func isPrivateOrTunnelEndpoint(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let host: String
        let portStr: String
        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]") else { return false }
            host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
            let rest = trimmed[trimmed.index(after: closeIdx)...]
            guard rest.hasPrefix(":") else { return false }
            portStr = String(rest.dropFirst())
        } else {
            guard let colon = trimmed.lastIndex(of: ":") else { return false }
            host = String(trimmed[..<colon])
            portStr = String(trimmed[trimmed.index(after: colon)...])
        }
        guard let port = Int(portStr), (1...65535).contains(port) else { return false }

        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) {
            let (a, b) = (octets[0], octets[1])
            if a == 10 { return true }
            if a == 172 && (16...31).contains(b) { return true }
            if a == 192 && b == 168 { return true }
            if a == 169 && b == 254 { return true }
            if a == 100 && (64...127).contains(b) { return true }
            return false
        }
        let lower = host.lowercased()
        if lower.hasPrefix("fc") || lower.hasPrefix("fd") || lower.hasPrefix("fe80:") {
            return true
        }
        return false
    }

    struct ParsedPairingInvite: Equatable, Sendable {
        let peerIDShort: String?
        let endpoint: String?
        let port: Int?
        let pin: String
        let qrSecret: String
    }

    static func parsePairingInvite(_ raw: String) -> ParsedPairingInvite? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              comps.scheme == "prism-ai-pair",
              let items = comps.queryItems else {
            return nil
        }
        func val(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let pin = val("pin"), pin.count == 6, pin.allSatisfy(\.isNumber),
              let qr = val("qr"), !qr.isEmpty else {
            return nil
        }
        let port = val("port").flatMap(Int.init)
        let ep: String? = val("ep") ?? {
            if let host = val("host"), let port { return "\(host):\(port)" }
            return nil
        }()
        return ParsedPairingInvite(
            peerIDShort: val("id"),
            endpoint: ep,
            port: port,
            pin: pin,
            qrSecret: qr
        )
    }

    static func isSecurityAlertEvent(_ kind: String) -> Bool {
        switch kind {
        case "unauthenticated_probe_dropped",
             "identity_mismatch",
             "panic_locked",
             "revocation_replay_rejected",
             "policy_denied",
             "outbound_blocked":
            true
        default:
            false
        }
    }

    static func friendlyPairingError(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return L("配对失败，请重试。") }
        if trimmed.contains("ERR_NETWORK_TRUST_DISABLED") {
            return L("当前已锁定零信任网络模式，永不信任任何网络，仅信任已密码学配对的设备。")
        }
        if trimmed.contains("ERR_PAIRING_COOLDOWN") {
            return L("配对码连续输错次数过多，当前已进入安全冷却期，请稍后再试。")
        }
        if trimmed.contains("ERR_STRICT_PAIRING_REQUIRED") || trimmed.contains("ERR_QR_SECRET_REQUIRED") {
            return L("当前处于高强度配对模式，必须使用完整安全邀请码或填入 128 位邀请秘密。")
        }
        if trimmed.contains("ERR_QR_SECRET_MISMATCH") {
            return L("128 位邀请秘密不匹配，请重新复制完整邀请码后重试。")
        }
        if trimmed.contains("ERR_INVALID_PIN") || trimmed.contains("Invalid pairing code") {
            return L("6 位配对码不正确，请核对两台设备显示的配对码。")
        }
        if trimmed.contains("ERR_PUBLIC_IP_FORBIDDEN") {
            return L("局域网同步禁止连接公网地址，请改用同一局域网或私有隧道地址。")
        }
        if trimmed.contains("Pairing code expired")
            || trimmed.contains("Pairing session expired")
            || trimmed.contains("No active pairing window") {
            return L("当前临时配对窗口已过期或尚未开启，请重新生成配对码。")
        }
        if trimmed.contains("Another pairing handshake is active") {
            return L("另一台设备正在进行配对握手，请稍候片刻再试。")
        }
        return trimmed
    }
}
