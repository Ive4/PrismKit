// SPDX-License-Identifier: MIT

import Foundation

// MARK: - Modes & Configuration

enum AISessionSyncMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case incrementalMirror = "incremental_mirror"
    case liveQueryOnly = "live_query_only"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .incrementalMirror: L("增量镜像")
        case .liveQueryOnly: L("仅实时查询")
        }
    }
}

enum AISessionRoleMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case workerNode = "worker_node"
    case masterHub = "master_hub"
    case multiMaster = "multi_master"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .workerNode: L("节点")
        case .masterHub: L("主控")
        case .multiMaster: L("多主")
        }
    }

    var servesRemoteNodes: Bool {
        self == .workerNode || self == .multiMaster
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch raw {
        case "worker_node", "node":
            self = .workerNode
        case "master_hub", "master":
            self = .masterHub
        case "multi_master", "multimaster":
            self = .multiMaster
        default:
            self = .masterHub
        }
    }
}

enum AISessionInWindowSettingsTab: String, CaseIterable, Identifiable, Sendable {
    case sources
    case gateway
    case network
    case reading
    case memory

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sources: L("采集与隐私")
        case .gateway: L("网关与 CLI")
        case .network: L("同步与网络")
        case .reading: L("阅读与导出")
        case .memory: L("记忆与知识库")
        }
    }
}

struct PairedSessionNode: Codable, Equatable, Identifiable, Sendable {
    var nodeID: String
    var nodeName: String
    var platform: String
    var hostPort: String
    var publicKeyBase64: String
    var fingerprint: String
    var enabled: Bool = true
    var roleMode: String? = nil
    var relayEnabled: Bool = false
    var lastCursorMs: Int64 = 0
    var lastCursorID: String = ""
    var lastSyncedAtMs: Int64? = nil
    var cachedSessionCount: Int = 0

    var id: String { nodeID }

    init(
        nodeID: String,
        nodeName: String,
        platform: String,
        hostPort: String,
        publicKeyBase64: String,
        fingerprint: String,
        enabled: Bool = true,
        roleMode: String? = nil,
        relayEnabled: Bool = false,
        lastCursorMs: Int64 = 0,
        lastCursorID: String = "",
        lastSyncedAtMs: Int64? = nil,
        cachedSessionCount: Int = 0
    ) {
        self.nodeID = nodeID
        self.nodeName = nodeName
        self.platform = platform
        self.hostPort = hostPort
        self.publicKeyBase64 = publicKeyBase64
        self.fingerprint = fingerprint
        self.enabled = enabled
        self.roleMode = roleMode
        self.relayEnabled = relayEnabled
        self.lastCursorMs = lastCursorMs
        self.lastCursorID = lastCursorID
        self.lastSyncedAtMs = lastSyncedAtMs
        self.cachedSessionCount = cachedSessionCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nodeID = (try? c.decodeIfPresent(String.self, forKey: .nodeID)) ?? ""
        nodeName = (try? c.decodeIfPresent(String.self, forKey: .nodeName)) ?? ""
        platform = (try? c.decodeIfPresent(String.self, forKey: .platform)) ?? "macos"
        hostPort = (try? c.decodeIfPresent(String.self, forKey: .hostPort)) ?? ""
        publicKeyBase64 = (try? c.decodeIfPresent(String.self, forKey: .publicKeyBase64)) ?? ""
        fingerprint = (try? c.decodeIfPresent(String.self, forKey: .fingerprint)) ?? ""
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        roleMode = try? c.decodeIfPresent(String.self, forKey: .roleMode)
        relayEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .relayEnabled)) ?? false
        lastCursorMs = (try? c.decodeIfPresent(Int64.self, forKey: .lastCursorMs)) ?? 0
        lastCursorID = (try? c.decodeIfPresent(String.self, forKey: .lastCursorID)) ?? ""
        lastSyncedAtMs = try? c.decodeIfPresent(Int64.self, forKey: .lastSyncedAtMs)
        cachedSessionCount = (try? c.decodeIfPresent(Int.self, forKey: .cachedSessionCount)) ?? 0
    }
}

struct TailscaleDiscoveredPeer: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var hostName: String
    var dnsName: String
    var ipv4: String
    var os: String
    var online: Bool
    var suggestedHostPort: String
}

enum AISessionDiscoverySource: String, Codable, Equatable, Sendable {
    case lan
    case bonjour
    case tailscale

    var displayLabel: String {
        switch self {
        case .lan: L("局域网")
        case .bonjour: "Bonjour"
        case .tailscale: "Tailscale"
        }
    }
}

struct DiscoveredSessionNode: Equatable, Identifiable, Sendable {
    var id: String
    var nodeID: String?
    var nodeName: String
    var platform: String
    var hostPort: String
    var fingerprint: String?
    var source: AISessionDiscoverySource
    var pairingOpen: Bool
    var allowLAN: Bool
    var online: Bool
    var lastSeen: Date
}

struct AISessionCustomSource: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var directoryPath: String
    var enabled: Bool = true

    init(id: String = UUID().uuidString, name: String, directoryPath: String, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.directoryPath = directoryPath
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        directoryPath = (try? c.decodeIfPresent(String.self, forKey: .directoryPath)) ?? ""
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }
}

struct AISessionConfig: Codable, Equatable, Sendable {
    static let defaultGatewayPort = 11436
    static let defaultWorkerPort = 37225

    var enabled = true
    var roleMode: AISessionRoleMode = .masterHub
    var relayRemoteSessions: Bool = true
    var syncMode: AISessionSyncMode = .incrementalMirror
    var gatewayAutoStart = true
    var gatewayPort = AISessionConfig.defaultGatewayPort
    var workerPort = AISessionConfig.defaultWorkerPort
    var bindInterface = ""
    var autoSyncIntervalMinutes = 15
    var redactSecrets = true
    var deduplicateOrchestrators = true
    var enabledTools: [String] = AISessionToolCatalog.defaultEnabledTools
    var excludedPathPrefixes: [String] = []
    var customSources: [AISessionCustomSource] = []
    var pairedNodes: [PairedSessionNode] = []
    var openShortcut: WinShortcut? = nil
    var showInMenuBar: Bool = true
    var defaultRenderMarkdown: Bool = true
    var defaultExpandToolSummary: Bool = false
    var handoffDefaultTurns: Int = 5
    var exportIncludeMetadataHeader: Bool = true
    var exportIncludeToolSummary: Bool = true

    func clampedPorts() -> AISessionConfig {
        var copy = self
        copy.gatewayPort = min(max(copy.gatewayPort, 1024), 65535)
        copy.workerPort = min(max(copy.workerPort, 1024), 65535)
        copy.bindInterface = copy.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.autoSyncIntervalMinutes = min(max(copy.autoSyncIntervalMinutes, 0), 1440)
        copy.handoffDefaultTurns = max(copy.handoffDefaultTurns, 0)
        return copy
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AISessionConfig()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        roleMode = (try? c.decodeIfPresent(AISessionRoleMode.self, forKey: .roleMode)) ?? d.roleMode
        relayRemoteSessions = (try? c.decodeIfPresent(Bool.self, forKey: .relayRemoteSessions)) ?? d.relayRemoteSessions
        syncMode = (try? c.decodeIfPresent(AISessionSyncMode.self, forKey: .syncMode)) ?? d.syncMode
        gatewayAutoStart = (try? c.decodeIfPresent(Bool.self, forKey: .gatewayAutoStart)) ?? d.gatewayAutoStart
        let rawGatewayPort = (try? c.decodeIfPresent(Int.self, forKey: .gatewayPort)) ?? d.gatewayPort
        gatewayPort = min(max(rawGatewayPort, 1024), 65535)
        let rawWorkerPort = (try? c.decodeIfPresent(Int.self, forKey: .workerPort)) ?? d.workerPort
        workerPort = min(max(rawWorkerPort, 1024), 65535)
        bindInterface = ((try? c.decodeIfPresent(String.self, forKey: .bindInterface)) ?? d.bindInterface)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawInterval = (try? c.decodeIfPresent(Int.self, forKey: .autoSyncIntervalMinutes)) ?? d.autoSyncIntervalMinutes
        autoSyncIntervalMinutes = min(max(rawInterval, 0), 1440)
        redactSecrets = (try? c.decodeIfPresent(Bool.self, forKey: .redactSecrets)) ?? d.redactSecrets
        deduplicateOrchestrators = (try? c.decodeIfPresent(Bool.self, forKey: .deduplicateOrchestrators)) ?? d.deduplicateOrchestrators
        enabledTools = (try? c.decodeIfPresent([String].self, forKey: .enabledTools)) ?? d.enabledTools
        excludedPathPrefixes = (try? c.decodeIfPresent([String].self, forKey: .excludedPathPrefixes)) ?? d.excludedPathPrefixes
        customSources = (try? c.decodeIfPresent([AISessionCustomSource].self, forKey: .customSources)) ?? d.customSources
        pairedNodes = (try? c.decodeIfPresent([PairedSessionNode].self, forKey: .pairedNodes)) ?? d.pairedNodes
        openShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .openShortcut)
        showInMenuBar = (try? c.decodeIfPresent(Bool.self, forKey: .showInMenuBar)) ?? d.showInMenuBar
        defaultRenderMarkdown = (try? c.decodeIfPresent(Bool.self, forKey: .defaultRenderMarkdown)) ?? d.defaultRenderMarkdown
        defaultExpandToolSummary = (try? c.decodeIfPresent(Bool.self, forKey: .defaultExpandToolSummary)) ?? d.defaultExpandToolSummary
        let rawHandoffTurns = (try? c.decodeIfPresent(Int.self, forKey: .handoffDefaultTurns)) ?? d.handoffDefaultTurns
        handoffDefaultTurns = max(rawHandoffTurns, 0)
        exportIncludeMetadataHeader = (try? c.decodeIfPresent(Bool.self, forKey: .exportIncludeMetadataHeader)) ?? d.exportIncludeMetadataHeader
        exportIncludeToolSummary = (try? c.decodeIfPresent(Bool.self, forKey: .exportIncludeToolSummary)) ?? d.exportIncludeToolSummary
    }
}

/// Standalone persistence fallback used before Wave 2 wires `ConfigStore.shared.config.aiSessions`.
enum AISessionConfigStore {
    private static let defaultsKey = "io.github.lingcore.winshun.aiSessions.config.v1"

    static func load() -> AISessionConfig {
        if let appData = UserDefaults.standard.data(forKey: "config.v1"),
           let appConfig = try? JSONDecoder().decode(AppConfig.self, from: appData) {
            return appConfig.aiSessions
        }
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(AISessionConfig.self, from: data) else {
            return AISessionConfig()
        }
        return decoded
    }

    static func save(_ config: AISessionConfig) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    static var defaultDataDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("PrismKit/AISessions", isDirectory: true)
    }

    static var defaultDatabaseURL: URL {
        defaultDataDirectory.appendingPathComponent("hub.sqlite")
    }
}

// MARK: - UI Runtime Models

struct AISessionToast: Equatable, Identifiable, Sendable {
    var id = UUID()
    var message: String
    var symbol: String
    var isError: Bool

    init(id: UUID = UUID(), message: String, symbol: String = "checkmark.circle", isError: Bool = false) {
        self.id = id
        self.message = message
        self.symbol = symbol
        self.isError = isError
    }
}

struct AISessionToolStat: Codable, Equatable, Identifiable, Sendable {
    var tool: String
    var displayName: String
    var detected: Bool
    var sessionCount: Int

    var id: String { tool }
}

enum AISessionNodeConnectionStatus: Equatable, Sendable {
    case checking
    case online
    case offline
}

struct AISessionNodeRuntimeState: Equatable, Sendable {
    var online = false
    var syncing = false
    var syncPhase: String = ""
    var syncedCount: Int = 0
    var pendingTurns: Int = 0
    var lastError: String? = nil
    var lastCheckedAt: Date? = nil
    var consecutiveFailures: Int = 0

    var connectionStatus: AISessionNodeConnectionStatus {
        if online { return .online }
        if lastCheckedAt == nil { return .checking }
        return .offline
    }
}

struct AISessionBatchTurnItem: Codable, Equatable, Sendable {
    var id: String
    var afterTurn: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case afterTurn = "after_turn"
    }
}

struct AISessionBatchTurnsRequest: Codable, Equatable, Sendable {
    var items: [AISessionBatchTurnItem]
    var maxBytes: Int?

    enum CodingKeys: String, CodingKey {
        case items
        case maxBytes = "max_bytes"
    }
}

struct AISessionBatchTurnsResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var nodeID: String?
    var nodeName: String?
    var sessions: [CanonicalSession]?
    var partialAfterTurn: [String: Int]?
    var missingIDs: [String]?

    enum CodingKeys: String, CodingKey {
        case ok
        case nodeID = "node_id"
        case nodeName = "node_name"
        case sessions
        case partialAfterTurn = "partial_after_turn"
        case missingIDs = "missing_ids"
    }
}

struct AISessionPendingHydration: Equatable, Sendable {
    var globalID: String
    var updatedAtMs: Int64
    var turnsCursor: Int
    var turnsTargetMs: Int64
}

enum AISessionSyncLimits {
    static let defaultSummaryPageLimit = 100
    static let summaryMaxBytes = 128 * 1024
    static let defaultBatchMaxBytes = 96 * 1024
    static let minBatchMaxBytes = 16 * 1024
    static let maxBatchMaxBytes = 384 * 1024
    static let maxBatchRequestBody = 512 * 1024
    static let batchMaxItems = 20
}

// MARK: - Tool Catalog

enum AISessionToolCatalog {
    struct Entry: Sendable {
        let id: String
        let displayName: String
        let sfSymbol: String
        let defaultEnabled: Bool
    }

    static let entries: [Entry] = [
        Entry(id: "antigravity", displayName: "Antigravity", sfSymbol: "sparkles", defaultEnabled: true),
        Entry(id: "claude", displayName: "Claude Code", sfSymbol: "terminal", defaultEnabled: true),
        Entry(id: "codex", displayName: "Codex", sfSymbol: "chevron.left.forwardslash.chevron.right", defaultEnabled: true),
        Entry(id: "t3code", displayName: "T3 Code", sfSymbol: "square.stack.3d.up", defaultEnabled: true),
        Entry(id: "alma", displayName: "Alma / Herdr", sfSymbol: "rectangle.3.group", defaultEnabled: true),
        Entry(id: "gemini", displayName: "Gemini CLI", sfSymbol: "wand.and.stars", defaultEnabled: true),
        Entry(id: "opencode", displayName: "OpenCode", sfSymbol: "cpu", defaultEnabled: true),
        Entry(id: "cursor", displayName: "Cursor", sfSymbol: "cursorarrow.rays", defaultEnabled: true),
        Entry(id: "windsurf", displayName: "Windsurf", sfSymbol: "wind", defaultEnabled: true),
        Entry(id: "pi", displayName: "Pi", sfSymbol: "circle.grid.2x2", defaultEnabled: true),
        Entry(id: "amp", displayName: "Amp", sfSymbol: "bolt.fill", defaultEnabled: true),
        Entry(id: "hermes", displayName: "Hermes", sfSymbol: "paperplane", defaultEnabled: true),
        Entry(id: "aider", displayName: "Aider", sfSymbol: "bubble.left.and.text.bubble.right", defaultEnabled: true),
        Entry(id: "custom", displayName: "Custom", sfSymbol: "folder.badge.plus", defaultEnabled: false),
    ]

    static let defaultEnabledTools: [String] = entries.filter(\.defaultEnabled).map(\.id)
    static let allToolIDs: [String] = entries.map(\.id)

    private static let byID: [String: Entry] = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })

    static func displayName(for tool: String) -> String {
        byID[tool.lowercased()]?.displayName ?? tool
    }

    static func sfSymbol(for tool: String) -> String {
        byID[tool.lowercased()]?.sfSymbol ?? "doc.text"
    }

    static func symbolName(for tool: String) -> String {
        sfSymbol(for: tool)
    }
}

// MARK: - Canonical Wire Protocol Models (snake_case)

struct CanonicalTurn: Codable, Equatable, Sendable {
    var turnIndex: Int
    var timestampMs: Int64
    var userText: String
    var assistantText: String
    var toolSummary: [String]

    enum CodingKeys: String, CodingKey {
        case turnIndex = "turn_index"
        case timestampMs = "timestamp_ms"
        case userText = "user_text"
        case assistantText = "assistant_text"
        case toolSummary = "tool_summary"
    }

    init(
        turnIndex: Int,
        timestampMs: Int64,
        userText: String,
        assistantText: String,
        toolSummary: [String] = []
    ) {
        self.turnIndex = turnIndex
        self.timestampMs = timestampMs
        self.userText = userText
        self.assistantText = assistantText
        self.toolSummary = toolSummary
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        turnIndex = (try? c.decodeIfPresent(Int.self, forKey: .turnIndex)) ?? 0
        timestampMs = (try? c.decodeIfPresent(Int64.self, forKey: .timestampMs)) ?? 0
        userText = (try? c.decodeIfPresent(String.self, forKey: .userText)) ?? ""
        assistantText = (try? c.decodeIfPresent(String.self, forKey: .assistantText)) ?? ""
        toolSummary = (try? c.decodeIfPresent([String].self, forKey: .toolSummary)) ?? []
    }
}

struct CanonicalSession: Codable, Equatable, Identifiable, Sendable {
    var globalID: String
    var rawSessionID: String
    var nodeID: String
    var nodeName: String
    var platform: String
    var tool: String
    var viaOrchestrator: String?
    var projectPath: String
    var projectName: String
    var gitBranch: String
    var title: String
    var models: [String]
    var touchedFiles: [String]
    var startedAtMs: Int64
    var updatedAtMs: Int64
    var turnCount: Int
    var turns: [CanonicalTurn]

    var id: String { globalID }

    enum CodingKeys: String, CodingKey {
        case globalID = "global_id"
        case rawSessionID = "raw_session_id"
        case nodeID = "node_id"
        case nodeName = "node_name"
        case platform
        case tool
        case viaOrchestrator = "via_orchestrator"
        case projectPath = "project_path"
        case projectName = "project_name"
        case gitBranch = "git_branch"
        case title
        case models
        case touchedFiles = "touched_files"
        case startedAtMs = "started_at_ms"
        case updatedAtMs = "updated_at_ms"
        case turnCount = "turn_count"
        case turns
    }

    init(
        globalID: String,
        rawSessionID: String,
        nodeID: String,
        nodeName: String,
        platform: String,
        tool: String,
        viaOrchestrator: String? = nil,
        projectPath: String = "",
        projectName: String = "",
        gitBranch: String = "",
        title: String = "",
        models: [String] = [],
        touchedFiles: [String] = [],
        startedAtMs: Int64 = 0,
        updatedAtMs: Int64 = 0,
        turnCount: Int? = nil,
        turns: [CanonicalTurn] = []
    ) {
        self.globalID = globalID
        self.rawSessionID = rawSessionID
        self.nodeID = nodeID
        self.nodeName = nodeName
        self.platform = platform
        self.tool = tool.lowercased()
        self.viaOrchestrator = viaOrchestrator?.lowercased()
        self.projectPath = projectPath
        self.projectName = projectName.isEmpty ? Self.inferProjectName(from: projectPath) : projectName
        self.gitBranch = gitBranch
        self.title = title
        self.models = models
        self.touchedFiles = touchedFiles
        self.startedAtMs = startedAtMs
        self.updatedAtMs = updatedAtMs
        self.turns = turns
        self.turnCount = turnCount ?? turns.count
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        globalID = (try? c.decodeIfPresent(String.self, forKey: .globalID)) ?? ""
        rawSessionID = (try? c.decodeIfPresent(String.self, forKey: .rawSessionID)) ?? ""
        nodeID = (try? c.decodeIfPresent(String.self, forKey: .nodeID)) ?? ""
        nodeName = (try? c.decodeIfPresent(String.self, forKey: .nodeName)) ?? ""
        platform = (try? c.decodeIfPresent(String.self, forKey: .platform)) ?? "macos"
        tool = ((try? c.decodeIfPresent(String.self, forKey: .tool)) ?? "custom").lowercased()
        viaOrchestrator = (try? c.decodeIfPresent(String.self, forKey: .viaOrchestrator))?.lowercased()
        projectPath = (try? c.decodeIfPresent(String.self, forKey: .projectPath)) ?? ""
        let rawProjectName = (try? c.decodeIfPresent(String.self, forKey: .projectName)) ?? ""
        projectName = rawProjectName.isEmpty ? Self.inferProjectName(from: projectPath) : rawProjectName
        gitBranch = (try? c.decodeIfPresent(String.self, forKey: .gitBranch)) ?? ""
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        models = (try? c.decodeIfPresent([String].self, forKey: .models)) ?? []
        touchedFiles = (try? c.decodeIfPresent([String].self, forKey: .touchedFiles)) ?? []
        startedAtMs = (try? c.decodeIfPresent(Int64.self, forKey: .startedAtMs)) ?? 0
        updatedAtMs = (try? c.decodeIfPresent(Int64.self, forKey: .updatedAtMs)) ?? 0
        turns = (try? c.decodeIfPresent([CanonicalTurn].self, forKey: .turns)) ?? []
        turnCount = (try? c.decodeIfPresent(Int.self, forKey: .turnCount)) ?? turns.count
    }

    var summaryOnly: CanonicalSession {
        var copy = self
        copy.turns = []
        return copy
    }

    static func inferProjectName(from path: String) -> String {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/\\ \t\n\r"))
        guard !trimmed.isEmpty else { return "" }
        let parts = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        return parts.last.map(String.init) ?? trimmed
    }
}

// MARK: - 3-Layer Progressive Disclosure Responses

struct AISessionDigestItem: Codable, Equatable, Identifiable, Sendable {
    var globalID: String
    var nodeID: String
    var nodeName: String
    var tool: String
    var viaOrchestrator: String?
    var projectName: String
    var projectPath: String
    var title: String
    var turnCount: Int
    var updatedAtMs: Int64
    var models: [String]
    var snippet: String

    var id: String { globalID }

    enum CodingKeys: String, CodingKey {
        case globalID = "global_id"
        case nodeID = "node_id"
        case nodeName = "node_name"
        case tool
        case viaOrchestrator = "via_orchestrator"
        case projectName = "project_name"
        case projectPath = "project_path"
        case title
        case turnCount = "turn_count"
        case updatedAtMs = "updated_at_ms"
        case models
        case snippet
    }
}

struct AISessionDigestResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var query: String
    var totalMatched: Int
    var flushedNodes: Bool
    var items: [AISessionDigestItem]

    enum CodingKeys: String, CodingKey {
        case ok
        case query
        case totalMatched = "total_matched"
        case flushedNodes = "flushed_nodes"
        case items
    }
}

struct AISessionOutlineTurn: Codable, Equatable, Identifiable, Sendable {
    var turnIndex: Int
    var timestampMs: Int64
    var userPreview: String
    var assistantPreview: String
    var toolCount: Int
    var approxChars: Int

    var id: Int { turnIndex }

    enum CodingKeys: String, CodingKey {
        case turnIndex = "turn_index"
        case timestampMs = "timestamp_ms"
        case userPreview = "user_preview"
        case assistantPreview = "assistant_preview"
        case toolCount = "tool_count"
        case approxChars = "approx_chars"
    }
}

struct AISessionOutlineResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var globalID: String
    var nodeID: String
    var nodeName: String
    var tool: String
    var viaOrchestrator: String?
    var projectName: String
    var projectPath: String
    var gitBranch: String
    var title: String
    var models: [String]
    var touchedFiles: [String]
    var startedAtMs: Int64
    var updatedAtMs: Int64
    var turnCount: Int
    var outline: [AISessionOutlineTurn]

    enum CodingKeys: String, CodingKey {
        case ok
        case globalID = "global_id"
        case nodeID = "node_id"
        case nodeName = "node_name"
        case tool
        case viaOrchestrator = "via_orchestrator"
        case projectName = "project_name"
        case projectPath = "project_path"
        case gitBranch = "git_branch"
        case title
        case models
        case touchedFiles = "touched_files"
        case startedAtMs = "started_at_ms"
        case updatedAtMs = "updated_at_ms"
        case turnCount = "turn_count"
        case outline
    }
}

struct AISessionExcerptResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var globalID: String
    var title: String
    var tool: String
    var nodeName: String
    var fromTurn: Int
    var toTurn: Int
    var maxChars: Int
    var truncated: Bool
    var turns: [CanonicalTurn]

    enum CodingKeys: String, CodingKey {
        case ok
        case globalID = "global_id"
        case title
        case tool
        case nodeName = "node_name"
        case fromTurn = "from_turn"
        case toTurn = "to_turn"
        case maxChars = "max_chars"
        case truncated
        case turns
    }
}

struct AISessionCalendarEntry: Equatable, Identifiable, Sendable {
    var id: String { globalID }
    var globalID: String
    var nodeID: String
    var nodeName: String
    var tool: String
    var projectName: String
    var title: String
    var startedAtMs: Int64
    var updatedAtMs: Int64
    var turnCount: Int
    var turnRows: Int
    var totalChars: Int

    var isMeaningful: Bool {
        let effectiveTurns = max(turnCount, turnRows)
        guard effectiveTurns >= 1 else { return false }
        if turnRows > 0 && totalChars < 40 {
            return false
        }
        return true
    }
}
