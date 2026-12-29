// SPDX-License-Identifier: MIT

import Foundation

// MARK: - Enums & Configuration

enum AIMemoryDeviceRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case primary
    case secondary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .primary: L("主力机 (primary)")
        case .secondary: L("辅助机 (secondary)")
        }
    }
}

enum AIMemoryRunnerPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude
    case codex
    case gemini
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        case .custom: L("自定义命令")
        }
    }

    var defaultCommandHint: String {
        switch self {
        case .claude: "claude -p - --add-dir <vault>"
        case .codex: "codex exec -C <vault> -"
        case .gemini: "gemini -p <prompt>"
        case .custom: "my-agent --prompt {prompt_file} --vault {vault_path}"
        }
    }
}

enum AIMemoryLayer: String, Codable, CaseIterable, Identifiable, Sendable {
    case wiki
    case memory
    case learning
    case raw
    case templates
    case root

    var id: String { rawValue }

    var displayLabel: String {
        switch self {
        case .wiki: "Wiki"
        case .memory: "Memory"
        case .learning: "Learning"
        case .raw: "Raw"
        case .templates: "Templates"
        case .root: L("根目录")
        }
    }
}

enum AIMemoryProposalKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case fact
    case decision
    case troubleshooting
    case idea
    case concept
    case entity

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fact: L("事实/偏好")
        case .decision: L("架构决策")
        case .troubleshooting: L("踩坑排障")
        case .idea: L("灵感")
        case .concept: L("概念原理")
        case .entity: L("工具/实体")
        }
    }
}

enum AIMemoryInboxStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case pending
    case applied
    case discarded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pending: L("待处理")
        case .applied: L("已归档")
        case .discarded: L("已忽略")
        }
    }
}

enum AIHubLandingTab: String, Codable, CaseIterable, Identifiable, Sendable {
    case overview
    case sessions
    case inbox
    case last

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: L("概览")
        case .sessions: L("全部会话")
        case .inbox: L("收件箱")
        case .last: L("上次所在页面")
        }
    }
}

enum AISessionDistillStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case pending
    case proposed
    case distilled

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pending: L("未整理")
        case .proposed: L("已提炼")
        case .distilled: L("已整理")
        }
    }
}

struct AISessionMemoryLink: Codable, Equatable, Sendable {
    var status: AISessionDistillStatus
    var inboxItemIDs: [String]
    var linkedNotePaths: [String]
    var linkedNoteTitles: [String]

    static let emptyPending = AISessionMemoryLink(
        status: .pending,
        inboxItemIDs: [],
        linkedNotePaths: [],
        linkedNoteTitles: []
    )

    enum CodingKeys: String, CodingKey {
        case status
        case inboxItemIDs = "inbox_item_ids"
        case linkedNotePaths = "linked_note_paths"
        case linkedNoteTitles = "linked_note_titles"
    }
}

struct AIMemoryConfig: Codable, Equatable, Sendable {
    static let defaultHotMaxLines = 50

    var enabled = true
    var vaultPath: String = AIMemoryConfig.detectDefaultVaultPath()
    var deviceRole: AIMemoryDeviceRole = .primary
    var deviceID: String = ""
    var hotMaxLines: Int = AIMemoryConfig.defaultHotMaxLines
    var autoIndexOnLaunch = true
    var agentRunnerPreset: AIMemoryRunnerPreset = .claude
    var customRunnerCommand: String = ""
    var autoPushOnCommit = false
    var scheduledDistillEnabled = false
    var dailyDistillHour = 22
    var dailyDistillMinute = 30
    var weeklyDistillWeekday = 1
    var weeklyDistillHour = 21
    var autoCommitOnPass = false
    var defaultLandingTab: AIHubLandingTab = .overview
    var showMenuBarBadge = true

    func normalized() -> AIMemoryConfig {
        var copy = self
        copy.vaultPath = copy.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.deviceID = copy.deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.hotMaxLines = min(max(copy.hotMaxLines, 10), 500)
        copy.customRunnerCommand = copy.customRunnerCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.dailyDistillHour = min(max(copy.dailyDistillHour, 0), 23)
        copy.dailyDistillMinute = min(max(copy.dailyDistillMinute, 0), 59)
        copy.weeklyDistillWeekday = min(max(copy.weeklyDistillWeekday, 1), 7)
        copy.weeklyDistillHour = min(max(copy.weeklyDistillHour, 0), 23)
        return copy
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AIMemoryConfig()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        vaultPath = ((try? c.decodeIfPresent(String.self, forKey: .vaultPath)) ?? d.vaultPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        deviceRole = (try? c.decodeIfPresent(AIMemoryDeviceRole.self, forKey: .deviceRole)) ?? d.deviceRole
        deviceID = ((try? c.decodeIfPresent(String.self, forKey: .deviceID)) ?? d.deviceID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawMax = (try? c.decodeIfPresent(Int.self, forKey: .hotMaxLines)) ?? d.hotMaxLines
        hotMaxLines = min(max(rawMax, 10), 500)
        autoIndexOnLaunch = (try? c.decodeIfPresent(Bool.self, forKey: .autoIndexOnLaunch)) ?? d.autoIndexOnLaunch
        agentRunnerPreset = (try? c.decodeIfPresent(AIMemoryRunnerPreset.self, forKey: .agentRunnerPreset)) ?? d.agentRunnerPreset
        customRunnerCommand = ((try? c.decodeIfPresent(String.self, forKey: .customRunnerCommand)) ?? d.customRunnerCommand)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        autoPushOnCommit = (try? c.decodeIfPresent(Bool.self, forKey: .autoPushOnCommit)) ?? d.autoPushOnCommit
        scheduledDistillEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .scheduledDistillEnabled)) ?? d.scheduledDistillEnabled
        let rawDailyHour = (try? c.decodeIfPresent(Int.self, forKey: .dailyDistillHour)) ?? d.dailyDistillHour
        dailyDistillHour = min(max(rawDailyHour, 0), 23)
        let rawDailyMinute = (try? c.decodeIfPresent(Int.self, forKey: .dailyDistillMinute)) ?? d.dailyDistillMinute
        dailyDistillMinute = min(max(rawDailyMinute, 0), 59)
        let rawWeeklyDay = (try? c.decodeIfPresent(Int.self, forKey: .weeklyDistillWeekday)) ?? d.weeklyDistillWeekday
        weeklyDistillWeekday = min(max(rawWeeklyDay, 1), 7)
        let rawWeeklyHour = (try? c.decodeIfPresent(Int.self, forKey: .weeklyDistillHour)) ?? d.weeklyDistillHour
        weeklyDistillHour = min(max(rawWeeklyHour, 0), 23)
        autoCommitOnPass = (try? c.decodeIfPresent(Bool.self, forKey: .autoCommitOnPass)) ?? d.autoCommitOnPass
        defaultLandingTab = (try? c.decodeIfPresent(AIHubLandingTab.self, forKey: .defaultLandingTab)) ?? d.defaultLandingTab
        showMenuBarBadge = (try? c.decodeIfPresent(Bool.self, forKey: .showMenuBarBadge)) ?? d.showMenuBarBadge
    }

    static func detectDefaultVaultPath(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let fm = FileManager.default
        let primary = homeDirectory.appendingPathComponent("Documents/Ive4-Vualt").path
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: primary, isDirectory: &isDir), isDir.boolValue {
            return primary
        }
        let tolaria = homeDirectory.appendingPathComponent(".config/com.tolaria.app/vaults.json")
        if let data = try? Data(contentsOf: tolaria),
           let parsed = parseTolariaVaultPath(from: data) {
            var dirFlag: ObjCBool = false
            if fm.fileExists(atPath: parsed, isDirectory: &dirFlag), dirFlag.boolValue {
                return parsed
            }
        }
        return ""
    }

    static func parseTolariaVaultPath(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let dict = obj as? [String: Any] {
            if let active = dict["active"] as? String, !active.isEmpty {
                return active
            }
            if let activePath = dict["activePath"] as? String, !activePath.isEmpty {
                return activePath
            }
            if let vaults = dict["vaults"] as? [[String: Any]] {
                if let activeEntry = vaults.first(where: { ($0["active"] as? Bool) == true }),
                   let path = activeEntry["path"] as? String, !path.isEmpty {
                    return path
                }
                if let first = vaults.first, let path = first["path"] as? String, !path.isEmpty {
                    return path
                }
            }
            if let vaults = dict["vaults"] as? [String], let first = vaults.first, !first.isEmpty {
                return first
            }
        }
        if let arr = obj as? [[String: Any]], let first = arr.first,
           let path = first["path"] as? String, !path.isEmpty {
            return path
        }
        return nil
    }
}

enum AIMemoryConfigStore {
    private static let defaultsKey = "io.github.lingcore.winshun.aiMemory.config.v1"

    static func load() -> AIMemoryConfig {
        if let appData = UserDefaults.standard.data(forKey: "config.v1"),
           let appConfig = try? JSONDecoder().decode(AppConfig.self, from: appData) {
            return appConfig.aiMemory.normalized()
        }
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(AIMemoryConfig.self, from: data) else {
            return AIMemoryConfig()
        }
        return decoded.normalized()
    }

    static func save(_ config: AIMemoryConfig) {
        let normalized = config.normalized()
        if let data = try? JSONEncoder().encode(normalized) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    static var defaultDataDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("PrismKit/AIMemory", isDirectory: true)
    }

    static var defaultDatabaseURL: URL {
        defaultDataDirectory.appendingPathComponent("memory.sqlite")
    }

    static var defaultRunsDirectory: URL {
        defaultDataDirectory.appendingPathComponent("runs", isDirectory: true)
    }
}

// MARK: - Canonical Records & Responses

struct AIMemoryNoteRecord: Codable, Equatable, Identifiable, Sendable {
    var path: String
    var title: String
    var layer: String
    var noteType: String
    var tags: [String]
    var aliases: [String]
    var confidence: String
    var reviewed: Bool
    var created: String
    var updated: String
    var sources: [String]
    var lineCount: Int
    var mtimeMs: Int64
    var sizeBytes: Int64
    var snippet: String
    var incomingLinkCount: Int
    var outgoingLinkCount: Int
    var body: String? = nil

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case path
        case title
        case layer
        case noteType = "note_type"
        case tags
        case aliases
        case confidence
        case reviewed
        case created
        case updated
        case sources
        case lineCount = "line_count"
        case mtimeMs = "mtime_ms"
        case sizeBytes = "size_bytes"
        case snippet
        case incomingLinkCount = "incoming_link_count"
        case outgoingLinkCount = "outgoing_link_count"
        case body
    }
}

struct AIMemoryLinkInfo: Codable, Equatable, Identifiable, Sendable {
    var target: String
    var rawTarget: String
    var resolvedPath: String?
    var exists: Bool
    var alias: String?

    var id: String { "\(rawTarget)|\(resolvedPath ?? "")|\(alias ?? "")" }

    enum CodingKeys: String, CodingKey {
        case target
        case rawTarget = "raw_target"
        case resolvedPath = "resolved_path"
        case exists
        case alias
    }
}

struct AIMemoryLinksResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var path: String
    var title: String
    var outgoing: [AIMemoryLinkInfo]
    var incoming: [AIMemoryLinkInfo]
    var broken: [AIMemoryLinkInfo]
}

struct AIMemoryInboxItem: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var kind: String
    var title: String
    var content: String
    var why: String
    var project: String
    var sessionGlobalID: String
    var tags: [String]
    var status: String
    var createdAtMs: Int64
    var updatedAtMs: Int64
    var targetPath: String = ""
    var similarNotePath: String = ""
    var similarNoteTitle: String = ""

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case title
        case content
        case why
        case project
        case sessionGlobalID = "session_global_id"
        case tags
        case status
        case createdAtMs = "created_at_ms"
        case updatedAtMs = "updated_at_ms"
        case targetPath = "target_path"
        case similarNotePath = "similar_note_path"
        case similarNoteTitle = "similar_note_title"
    }

    init(
        id: String,
        kind: String,
        title: String,
        content: String,
        why: String,
        project: String,
        sessionGlobalID: String,
        tags: [String],
        status: String,
        createdAtMs: Int64,
        updatedAtMs: Int64,
        targetPath: String = "",
        similarNotePath: String = "",
        similarNoteTitle: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.content = content
        self.why = why
        self.project = project
        self.sessionGlobalID = sessionGlobalID
        self.tags = tags
        self.status = status
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
        self.targetPath = targetPath
        self.similarNotePath = similarNotePath
        self.similarNoteTitle = similarNoteTitle
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "fact"
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        content = (try? c.decodeIfPresent(String.self, forKey: .content)) ?? ""
        why = (try? c.decodeIfPresent(String.self, forKey: .why)) ?? ""
        project = (try? c.decodeIfPresent(String.self, forKey: .project)) ?? ""
        sessionGlobalID = (try? c.decodeIfPresent(String.self, forKey: .sessionGlobalID)) ?? ""
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? []
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? AIMemoryInboxStatus.pending.rawValue
        createdAtMs = (try? c.decodeIfPresent(Int64.self, forKey: .createdAtMs)) ?? 0
        updatedAtMs = (try? c.decodeIfPresent(Int64.self, forKey: .updatedAtMs)) ?? 0
        targetPath = (try? c.decodeIfPresent(String.self, forKey: .targetPath)) ?? ""
        similarNotePath = (try? c.decodeIfPresent(String.self, forKey: .similarNotePath)) ?? ""
        similarNoteTitle = (try? c.decodeIfPresent(String.self, forKey: .similarNoteTitle)) ?? ""
    }
}

struct AIMemoryRunRecord: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var startedAtMs: Int64
    var finishedAtMs: Int64
    var durationSec: Int
    var kind: String
    var runner: String
    var exitCode: Int32
    var succeeded: Bool
    var changedFileCount: Int
    var appliedInboxCount: Int
    var commitHash: String
    var errorSummary: String
    var logPath: String

    enum CodingKeys: String, CodingKey {
        case id
        case startedAtMs = "started_at_ms"
        case finishedAtMs = "finished_at_ms"
        case durationSec = "duration_sec"
        case kind
        case runner
        case exitCode = "exit_code"
        case succeeded
        case changedFileCount = "changed_file_count"
        case appliedInboxCount = "applied_inbox_count"
        case commitHash = "commit_hash"
        case errorSummary = "error_summary"
        case logPath = "log_path"
    }
}

struct AIMemoryActivityItem: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var timestamp: String
    var summary: String
}

struct AIHubUnifiedSearchResult: Equatable, Sendable {
    var sessions: [CanonicalSession]
    var notes: [AIMemoryNoteRecord]
    var inboxItems: [AIMemoryInboxItem]

    static let empty = AIHubUnifiedSearchResult(sessions: [], notes: [], inboxItems: [])
}

struct AISkillDirectoryStatus: Equatable, Identifiable, Sendable {
    var skillName: String
    var directoryPath: String
    var displayDir: String
    var installed: Bool
    var upToDate: Bool

    var id: String { "\(skillName):\(directoryPath)" }
}

struct AISkillInstallOverview: Equatable, Identifiable, Sendable {
    var skillName: String
    var directories: [AISkillDirectoryStatus]

    var id: String { skillName }
    var allInstalled: Bool { directories.allSatisfy(\.installed) }
    var allUpToDate: Bool { directories.allSatisfy { $0.installed && $0.upToDate } }
}

struct AICLIInstallStatus: Equatable, Identifiable, Sendable {
    var name: String
    var path: String
    var installed: Bool
    var version: String

    var id: String { name }
}

struct AIMemoryLintIssue: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var category: String
    var severity: String
    var path: String
    var message: String
    var detail: String
}

struct AIMemoryLintReport: Codable, Equatable, Sendable {
    var ok: Bool
    var checkedAtMs: Int64
    var vaultPath: String
    var noteCount: Int
    var hotLineCount: Int
    var hotMaxLines: Int
    var unprocessedRaw: [String]
    var brokenLinks: [AIMemoryLintIssue]
    var orphanNotes: [String]
    var unindexedWiki: [String]
    var missingFrontmatter: [AIMemoryLintIssue]
    var lowConfidence: [String]
    var issues: [AIMemoryLintIssue]
    var healthLevel: String

    enum CodingKeys: String, CodingKey {
        case ok
        case checkedAtMs = "checked_at_ms"
        case vaultPath = "vault_path"
        case noteCount = "note_count"
        case hotLineCount = "hot_line_count"
        case hotMaxLines = "hot_max_lines"
        case unprocessedRaw = "unprocessed_raw"
        case brokenLinks = "broken_links"
        case orphanNotes = "orphan_notes"
        case unindexedWiki = "unindexed_wiki"
        case missingFrontmatter = "missing_frontmatter"
        case lowConfidence = "low_confidence"
        case issues
        case healthLevel = "health_level"
    }

    static func empty(vaultPath: String = "", hotMaxLines: Int = AIMemoryConfig.defaultHotMaxLines) -> AIMemoryLintReport {
        AIMemoryLintReport(
            ok: true,
            checkedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            vaultPath: vaultPath,
            noteCount: 0,
            hotLineCount: 0,
            hotMaxLines: hotMaxLines,
            unprocessedRaw: [],
            brokenLinks: [],
            orphanNotes: [],
            unindexedWiki: [],
            missingFrontmatter: [],
            lowConfidence: [],
            issues: [],
            healthLevel: "ok"
        )
    }
}

struct AIMemoryVerifyViolation: Codable, Equatable, Identifiable, Sendable {
    var rule: String
    var path: String
    var message: String

    var id: String { "\(rule)|\(path)|\(message)" }
}

struct AIMemoryVerifyReport: Codable, Equatable, Sendable {
    var ok: Bool
    var passed: Bool
    var vaultPath: String
    var hotLineCount: Int
    var hotMaxLines: Int
    var changedFiles: [String]
    var violations: [AIMemoryVerifyViolation]

    enum CodingKeys: String, CodingKey {
        case ok
        case passed
        case vaultPath = "vault_path"
        case hotLineCount = "hot_line_count"
        case hotMaxLines = "hot_max_lines"
        case changedFiles = "changed_files"
        case violations
    }
}

struct AIMemoryContextSection: Codable, Equatable, Identifiable, Sendable {
    var path: String
    var title: String
    var content: String
    var truncated: Bool

    var id: String { path }
    var charCount: Int { content.count }
}

struct AIMemoryContextResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var vaultPath: String
    var deviceRole: String
    var hotLineCount: Int
    var hotMaxLines: Int
    var sections: [AIMemoryContextSection]
    var markdown: String
    var truncated: Bool

    enum CodingKeys: String, CodingKey {
        case ok
        case vaultPath = "vault_path"
        case deviceRole = "device_role"
        case hotLineCount = "hot_line_count"
        case hotMaxLines = "hot_max_lines"
        case sections
        case markdown
        case truncated
    }
}

struct AIMemorySearchResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var query: String
    var totalMatched: Int
    var items: [AIMemoryNoteRecord]

    enum CodingKeys: String, CodingKey {
        case ok
        case query
        case totalMatched = "total_matched"
        case items
    }
}

struct AIMemoryDailyBundle: Codable, Equatable, Sendable {
    var ok: Bool
    var vaultPath: String
    var deviceRole: String
    var deviceID: String
    var sinceCursorMs: Int64
    var nextCursorMs: Int64
    var sessionCount: Int
    var sessions: [AISessionDigestItem]
    var inboxItems: [AIMemoryInboxItem]
    var unprocessedRaw: [String]
    var lintSummary: AIMemoryLintReport
    var hotLineCount: Int
    var hotMaxLines: Int
    var suggestedDailyPath: String
    var markdownBrief: String

    enum CodingKeys: String, CodingKey {
        case ok
        case vaultPath = "vault_path"
        case deviceRole = "device_role"
        case deviceID = "device_id"
        case sinceCursorMs = "since_cursor_ms"
        case nextCursorMs = "next_cursor_ms"
        case sessionCount = "session_count"
        case sessions
        case inboxItems = "inbox_items"
        case unprocessedRaw = "unprocessed_raw"
        case lintSummary = "lint_summary"
        case hotLineCount = "hot_line_count"
        case hotMaxLines = "hot_max_lines"
        case suggestedDailyPath = "suggested_daily_path"
        case markdownBrief = "markdown_brief"
    }
}

struct AIMemoryWeeklyBundle: Codable, Equatable, Sendable {
    var ok: Bool
    var vaultPath: String
    var days: Int
    var dailyNotes: [AIMemoryContextSection]
    var seedIdeas: [String]
    var recentLogLines: [String]
    var inboxItems: [AIMemoryInboxItem]
    var lintReport: AIMemoryLintReport
    var markdownBrief: String

    enum CodingKeys: String, CodingKey {
        case ok
        case vaultPath = "vault_path"
        case days
        case dailyNotes = "daily_notes"
        case seedIdeas = "seed_ideas"
        case recentLogLines = "recent_log_lines"
        case inboxItems = "inbox_items"
        case lintReport = "lint_report"
        case markdownBrief = "markdown_brief"
    }
}

struct AIMemoryDiffReport: Codable, Equatable, Sendable {
    var ok: Bool
    var vaultPath: String
    var isGitRepo: Bool
    var branch: String
    var statusShort: String
    var changedFiles: [String]
    var unifiedDiff: String
    var verifyReport: AIMemoryVerifyReport

    enum CodingKeys: String, CodingKey {
        case ok
        case vaultPath = "vault_path"
        case isGitRepo = "is_git_repo"
        case branch
        case statusShort = "status_short"
        case changedFiles = "changed_files"
        case unifiedDiff = "unified_diff"
        case verifyReport = "verify_report"
    }
}

struct AIMemoryStatusSummary: Codable, Equatable, Sendable {
    var ok: Bool
    var enabled: Bool
    var vaultPath: String
    var vaultExists: Bool
    var isGitRepo: Bool
    var totalNotes: Int
    var countsByLayer: [String: Int]
    var pendingInboxCount: Int
    var undistilledSessionCount: Int
    var lastDailyCursorMs: Int64
    var lastIndexedAtMs: Int64
    var lintHealth: String
    var lintIssueCount: Int
    var hotLineCount: Int
    var hotMaxLines: Int
    var gitDirtyCount: Int

    enum CodingKeys: String, CodingKey {
        case ok
        case enabled
        case vaultPath = "vault_path"
        case vaultExists = "vault_exists"
        case isGitRepo = "is_git_repo"
        case totalNotes = "total_notes"
        case countsByLayer = "counts_by_layer"
        case pendingInboxCount = "pending_inbox_count"
        case undistilledSessionCount = "undistilled_session_count"
        case lastDailyCursorMs = "last_daily_cursor_ms"
        case lastIndexedAtMs = "last_indexed_at_ms"
        case lintHealth = "lint_health"
        case lintIssueCount = "lint_issue_count"
        case hotLineCount = "hot_line_count"
        case hotMaxLines = "hot_max_lines"
        case gitDirtyCount = "git_dirty_count"
    }
}

struct AIMemoryToast: Equatable, Identifiable, Sendable {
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
