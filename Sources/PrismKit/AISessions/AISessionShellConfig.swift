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

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = AISessionSyncMode(rawValue: raw) ?? .incrementalMirror
    }
}

enum AISessionRoleMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case node = "node"
    case master = "master"
    case multiMaster = "multi_master"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .node: L("子节点（Node）")
        case .master: L("主控中心（Master）")
        case .multiMaster: L("多主控枢纽（Multi-Master）")
        }
    }

    var summary: String {
        switch self {
        case .node:
            L("仅作为工作节点，向主控设备提供加密只读会话同步")
        case .master:
            L("运行本地检索网关并汇聚其他节点的会话，不对外暴露节点同步端口")
        case .multiMaster:
            L("同时作为主控中心与工作节点，支持多台主控设备双向对等同步与防环中继")
        }
    }

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = Self.fromWireValue(raw)
    }

    static func fromWireValue(_ raw: String) -> AISessionRoleMode {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "node", "worker_node", "worker":
            return .node
        case "master":
            return .master
        case "multi_master", "multimaster", "master_hub":
            return .multiMaster
        default:
            return .multiMaster
        }
    }
}

/// 轻量外壳配置，与 `AppConfig.aiSessions`（`config.v1` JSON）完全向后兼容。
/// 旧版本遗留字段（如 `pairedNodes`、`enabledTools`、`customSources` 等）在解码时自动安全忽略。
struct AISessionConfig: Codable, Equatable, Sendable {
    static let defaultGatewayPort = 11436
    static let defaultWorkerPort = 37225

    var enabled = true
    var roleMode: AISessionRoleMode = .multiMaster
    var syncMode: AISessionSyncMode = .incrementalMirror
    var gatewayPort = AISessionConfig.defaultGatewayPort
    var workerPort = AISessionConfig.defaultWorkerPort
    var openShortcut: WinShortcut? = nil

    init(
        enabled: Bool = true,
        roleMode: AISessionRoleMode = .multiMaster,
        syncMode: AISessionSyncMode = .incrementalMirror,
        gatewayPort: Int = AISessionConfig.defaultGatewayPort,
        workerPort: Int = AISessionConfig.defaultWorkerPort,
        openShortcut: WinShortcut? = nil
    ) {
        self.enabled = enabled
        self.roleMode = roleMode
        self.syncMode = syncMode
        self.gatewayPort = gatewayPort
        self.workerPort = workerPort
        self.openShortcut = openShortcut
    }

    func clampedPorts() -> AISessionConfig {
        var copy = self
        copy.gatewayPort = min(max(copy.gatewayPort, 1024), 65535)
        copy.workerPort = min(max(copy.workerPort, 1024), 65535)
        return copy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AISessionConfig()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        roleMode = (try? c.decodeIfPresent(AISessionRoleMode.self, forKey: .roleMode)) ?? d.roleMode
        syncMode = (try? c.decodeIfPresent(AISessionSyncMode.self, forKey: .syncMode)) ?? d.syncMode
        let rawGatewayPort = (try? c.decodeIfPresent(Int.self, forKey: .gatewayPort)) ?? d.gatewayPort
        gatewayPort = min(max(rawGatewayPort, 1024), 65535)
        let rawWorkerPort = (try? c.decodeIfPresent(Int.self, forKey: .workerPort)) ?? d.workerPort
        workerPort = min(max(rawWorkerPort, 1024), 65535)
        openShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .openShortcut)
    }
}

// MARK: - Helper & Data Directory Resolution

enum AISessionShellPaths {
    static let daemonBinaryName = "prism-node"
    static let uiBinaryName = "prism-node-ui"

    static func defaultDataDirectory(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory.appendingPathComponent("Library/Application Support/PrismNode", isDirectory: true)
    }

    static func cliWrapperURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory.appendingPathComponent(".local/bin/prism-sessions")
    }

    static func skillCandidateURLs(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        [
            homeDirectory.appendingPathComponent(".agents/skills/ai-session-digest/SKILL.md"),
            homeDirectory.appendingPathComponent(".gemini/config/skills/ai-session-digest/SKILL.md"),
        ]
    }

    static func candidateHelperURLs(
        named name: String,
        bundleURL: URL = Bundle.main.bundleURL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        [
            bundleURL.appendingPathComponent("Contents/Helpers/\(name)"),
            homeDirectory.appendingPathComponent(".local/bin/\(name)"),
            URL(fileURLWithPath: "/usr/local/bin/\(name)"),
            URL(fileURLWithPath: "/opt/homebrew/bin/\(name)"),
        ]
    }

    static func resolveHelper(
        named name: String,
        bundleURL: URL = Bundle.main.bundleURL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> URL? {
        for candidate in candidateHelperURLs(named: name, bundleURL: bundleURL, homeDirectory: homeDirectory) {
            if fileManager.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}

// MARK: - Shell UI & Gateway Status DTOs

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
    var sessionCount: Int

    var id: String { tool }

    static func displayName(for tool: String) -> String {
        switch tool.lowercased() {
        case "antigravity": "Antigravity"
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "t3code": "T3 Code"
        case "alma": "Alma / Herdr"
        case "gemini": "Gemini CLI"
        case "opencode": "OpenCode"
        case "cursor": "Cursor"
        case "windsurf": "Windsurf"
        case "pi": "Pi"
        case "amp": "Amp"
        case "hermes": "Hermes"
        case "aider": "Aider"
        default: tool
        }
    }
}

/// 兼容 camelCase 与 snake_case 的本地网关状态响应（`GET /v1/sessions/status`）。
struct AISessionGatewayStatusDTO: Decodable, Equatable, Sendable {
    var ok: Bool
    var roleMode: AISessionRoleMode
    var gatewayPort: Int
    var localNodeID: String
    var sessionCount: Int
    var pairedNodeCount: Int
    var onlineNodeCount: Int
    var countsByTool: [String: Int]
    var uiCapable: Bool

    private enum CodingKeys: String, CodingKey {
        case ok
        case roleMode
        case roleModeSnake = "role_mode"
        case gatewayPort
        case gatewayPortSnake = "gateway_port"
        case localNodeID
        case localNodeIDSnake = "local_node_id"
        case totalSessionCount
        case totalSessionCountSnake = "total_session_count"
        case sessionCount
        case sessionCountSnake = "session_count"
        case pairedNodeCount
        case pairedNodeCountSnake = "paired_node_count"
        case onlineNodeCount
        case onlineNodeCountSnake = "online_node_count"
        case countsByTool
        case countsByToolSnake = "counts_by_tool"
        case uiCapable
        case uiCapableSnake = "ui_capable"
    }

    init(
        ok: Bool = true,
        roleMode: AISessionRoleMode = .multiMaster,
        gatewayPort: Int = AISessionConfig.defaultGatewayPort,
        localNodeID: String = "",
        sessionCount: Int = 0,
        pairedNodeCount: Int = 0,
        onlineNodeCount: Int = 0,
        countsByTool: [String: Int] = [:],
        uiCapable: Bool = false
    ) {
        self.ok = ok
        self.roleMode = roleMode
        self.gatewayPort = gatewayPort
        self.localNodeID = localNodeID
        self.sessionCount = sessionCount
        self.pairedNodeCount = pairedNodeCount
        self.onlineNodeCount = onlineNodeCount
        self.countsByTool = countsByTool
        self.uiCapable = uiCapable
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? true
        if let rawRole = (try? c.decodeIfPresent(String.self, forKey: .roleModeSnake))
            ?? (try? c.decodeIfPresent(String.self, forKey: .roleMode)) {
            roleMode = AISessionRoleMode.fromWireValue(rawRole)
        } else {
            roleMode = .multiMaster
        }
        gatewayPort = (try? c.decodeIfPresent(Int.self, forKey: .gatewayPortSnake))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .gatewayPort))
            ?? 0
        localNodeID = (try? c.decodeIfPresent(String.self, forKey: .localNodeIDSnake))
            ?? (try? c.decodeIfPresent(String.self, forKey: .localNodeID))
            ?? ""
        sessionCount = (try? c.decodeIfPresent(Int.self, forKey: .totalSessionCountSnake))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .totalSessionCount))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .sessionCountSnake))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .sessionCount))
            ?? 0
        pairedNodeCount = (try? c.decodeIfPresent(Int.self, forKey: .pairedNodeCountSnake))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .pairedNodeCount))
            ?? 0
        onlineNodeCount = (try? c.decodeIfPresent(Int.self, forKey: .onlineNodeCountSnake))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .onlineNodeCount))
            ?? 0
        countsByTool = (try? c.decodeIfPresent([String: Int].self, forKey: .countsByToolSnake))
            ?? (try? c.decodeIfPresent([String: Int].self, forKey: .countsByTool))
            ?? [:]
        uiCapable = (try? c.decodeIfPresent(Bool.self, forKey: .uiCapableSnake))
            ?? (try? c.decodeIfPresent(Bool.self, forKey: .uiCapable))
            ?? false
    }

    var toolStats: [AISessionToolStat] {
        countsByTool
            .filter { $0.value > 0 }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .map { key, count in
                AISessionToolStat(
                    tool: key,
                    displayName: AISessionToolStat.displayName(for: key),
                    sessionCount: count
                )
            }
    }
}

/// 控制端点健康检查响应（`GET /v1/control/health`）。
struct AISessionControlHealthDTO: Decodable, Equatable, Sendable {
    var ok: Bool
    var pid: Int
    var roleMode: AISessionRoleMode
    var uiCapable: Bool

    private enum CodingKeys: String, CodingKey {
        case ok
        case pid
        case roleMode
        case roleModeSnake = "role_mode"
        case uiCapable
        case uiCapableSnake = "ui_capable"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? false
        pid = (try? c.decodeIfPresent(Int.self, forKey: .pid)) ?? 0
        if let rawRole = (try? c.decodeIfPresent(String.self, forKey: .roleModeSnake))
            ?? (try? c.decodeIfPresent(String.self, forKey: .roleMode)) {
            roleMode = AISessionRoleMode.fromWireValue(rawRole)
        } else {
            roleMode = .multiMaster
        }
        uiCapable = (try? c.decodeIfPresent(Bool.self, forKey: .uiCapableSnake))
            ?? (try? c.decodeIfPresent(Bool.self, forKey: .uiCapable))
            ?? false
    }
}
