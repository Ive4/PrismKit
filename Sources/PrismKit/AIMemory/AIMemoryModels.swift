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

enum AIMemoryRunnerTransport: String, Codable, CaseIterable, Identifiable, Sendable {
    case acp
    case cli

    var id: String { rawValue }

    var title: String {
        switch self {
        case .acp: "ACP"
        case .cli: "CLI"
        }
    }
}

enum AIMemoryAgentTaskKind: String, Codable, Equatable, Sendable {
    case daily
    case weekly
    case fixBrokenLinks = "fix_broken_links"
    case fixGuardrails = "fix_guardrails"
    case fixLintIssues = "fix_lint_issues"

    var badgeTitle: String {
        switch self {
        case .daily: L("每日")
        case .weekly: L("每周")
        case .fixBrokenLinks: L("修断链")
        case .fixGuardrails: L("修红线")
        case .fixLintIssues: L("修体检")
        }
    }

    var isHealthFixTask: Bool {
        self == .fixBrokenLinks || self == .fixGuardrails || self == .fixLintIssues
    }
}

enum AIMemoryLintFixCategory: String, Codable, CaseIterable, Sendable {
    case brokenLink = "broken_link"
    case hotOverLimit = "hot_over_limit"
    case unprocessedRaw = "unprocessed_raw"
    case unindexedWiki = "unindexed_wiki"
    case orphanNote = "orphan_note"
    case missingFrontmatter = "missing_frontmatter"
    case lowConfidence = "low_confidence"
}

struct AIMemoryThinkingOption: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let title: String
    let description: String

    static func displayTitle(for rawValue: String) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        switch lower {
        case "", "auto": return L("默认")
        case "none", "off": return "Off"
        case "minimal": return "Minimal"
        case "low": return "Low"
        case "medium": return "Medium"
        case "high": return "High"
        case "xhigh": return "XHigh"
        case "max": return "Max"
        case "ultra": return "Ultra"
        case "persistent": return "Persistent"
        default:
            return trimmed.first?.isLowercase == true ? trimmed.capitalized : trimmed
        }
    }

    static func defaultOption(for token: String) -> AIMemoryThinkingOption {
        AIMemoryThinkingOption(id: token, title: displayTitle(for: token), description: "")
    }
}

struct AIMemoryDiscoveredModel: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let title: String
    let description: String
    let defaultThinkingLevel: String
    let supportedThinkingLevels: [AIMemoryThinkingOption]
}

struct AIMemoryRunnerCatalog: Equatable, Sendable {
    let cacheKey: String
    let models: [AIMemoryDiscoveredModel]
    let defaultThinkingLevels: [AIMemoryThinkingOption]
    let sourceLabel: String
    let errorMessage: String?
    let fetchedAt: Date
}

enum AIMemoryRunnerPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude
    case codex
    case agy
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .agy: "Antigravity (agy)"
        case .custom: L("自定义命令")
        }
    }

    var defaultCommandHint: String {
        switch self {
        case .claude: "claude -p - --add-dir <vault>"
        case .codex: "codex exec -C <vault> -"
        case .agy: "agy --dangerously-skip-permissions --add-dir <vault> -p \"<prompt>\""
        case .custom: "my-agent --prompt {prompt_file} --vault {vault_path}"
        }
    }

    var acpCommandHint: String {
        switch self {
        case .claude: "claude-code-acp"
        case .codex: "codex-acp"
        case .agy: "agy acp --add-dir <vault>"
        case .custom: "opencode acp"
        }
    }

    func commandHint(transport: AIMemoryRunnerTransport) -> String {
        transport == .acp ? acpCommandHint : defaultCommandHint
    }

    var fallbackThinkingOptions: [AIMemoryThinkingOption] {
        let tokens: [String]
        switch self {
        case .claude:
            tokens = ["low", "medium", "high", "xhigh", "max"]
        case .codex:
            tokens = ["low", "medium", "high", "xhigh", "max"]
        case .agy, .custom:
            tokens = ["none", "low", "medium", "high", "xhigh", "max"]
        }
        return tokens.map(AIMemoryThinkingOption.defaultOption(for:))
    }

    func thinkingHint(transport: AIMemoryRunnerTransport) -> String {
        if transport == .acp {
            return L("通过 ACP session/set_config_option 传递思考等级；默认跟随 Agent 配置")
        }
        switch self {
        case .claude:
            return L("通过 --effort 控制思考深度；默认不传参数")
        case .codex:
            return L("通过 -c model_reasoning_effort 控制推理深度；默认不传参数")
        case .agy:
            return L("通过 --effort 控制思考深度；默认不传参数")
        case .custom:
            return L("通过 PRISM_MEMORY_THINKING_LEVEL 与 {thinking_level} 传递")
        }
    }

    func normalizedThinkingToken(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty || trimmed == "auto" {
            return ""
        }
        if self == .claude && trimmed == "none" {
            return ""
        }
        return trimmed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch raw {
        case "claude":
            self = .claude
        case "codex":
            self = .codex
        case "agy", "gemini":
            self = .agy
        case "custom":
            self = .custom
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown AIMemoryRunnerPreset: \(raw)"
            )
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
    static let defaultBatchConcurrency = 4
    static let minBatchConcurrency = 1
    static let maxBatchConcurrency = 8
    static let defaultWikiSkillSource = "ive4/skills"
    static let defaultWikiSkillName = "llm-wiki"

    var enabled = true
    var vaultPath: String = AIMemoryConfig.detectDefaultVaultPath()
    var deviceRole: AIMemoryDeviceRole = .primary
    var deviceID: String = ""
    var hotMaxLines: Int = AIMemoryConfig.defaultHotMaxLines
    var autoIndexOnLaunch = true
    var agentRunnerPreset: AIMemoryRunnerPreset = .claude
    var agentRunnerTransport: AIMemoryRunnerTransport = .acp
    var customRunnerCommand: String = ""
    var customACPCommand: String = ""
    var runnerModelsByPreset: [String: String] = [:]
    var runnerThinkingByPreset: [String: String] = [:]

    var agentModel: String {
        get {
            (runnerModelsByPreset[agentRunnerPreset.rawValue] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                runnerModelsByPreset.removeValue(forKey: agentRunnerPreset.rawValue)
            } else {
                runnerModelsByPreset[agentRunnerPreset.rawValue] = trimmed
            }
        }
    }

    var agentThinkingLevel: String {
        get {
            agentRunnerPreset.normalizedThinkingToken(
                runnerThinkingByPreset[agentRunnerPreset.rawValue] ?? ""
            )
        }
        set {
            let normalized = agentRunnerPreset.normalizedThinkingToken(newValue)
            if normalized.isEmpty {
                runnerThinkingByPreset.removeValue(forKey: agentRunnerPreset.rawValue)
            } else {
                runnerThinkingByPreset[agentRunnerPreset.rawValue] = normalized
            }
        }
    }

    var effectiveThinkingLevel: String {
        agentThinkingLevel
    }

    func thinkingCLIValue(for preset: AIMemoryRunnerPreset? = nil) -> String? {
        let targetPreset = preset ?? agentRunnerPreset
        let normalized = targetPreset.normalizedThinkingToken(agentThinkingLevel)
        return normalized.isEmpty ? nil : normalized
    }

    var catalogCacheKey: String {
        if agentRunnerPreset == .custom {
            let cmd = agentRunnerTransport == .acp ? customACPCommand : customRunnerCommand
            return "\(agentRunnerPreset.rawValue)|\(agentRunnerTransport.rawValue)|\(cmd)"
        }
        return "\(agentRunnerPreset.rawValue)|\(agentRunnerTransport.rawValue)"
    }

    var runnerDisplayLabel: String {
        var parts = [agentRunnerPreset.title]
        if agentRunnerTransport == .acp {
            parts.append("ACP")
        }
        if !agentModel.isEmpty {
            parts.append(agentModel)
        }
        let thinking = effectiveThinkingLevel
        if !thinking.isEmpty {
            parts.append(AIMemoryThinkingOption.displayTitle(for: thinking))
        }
        return parts.joined(separator: " · ")
    }

    var runnerRecordName: String {
        let base = agentRunnerTransport == .acp ? "\(agentRunnerPreset.rawValue) (acp)" : agentRunnerPreset.rawValue
        var tags: [String] = []
        if !agentModel.isEmpty {
            tags.append(agentModel)
        }
        if let effort = thinkingCLIValue() {
            tags.append(effort)
        }
        return tags.isEmpty ? base : "\(base) [\(tags.joined(separator: ", "))]"
    }

    func commandPreview(vaultDisplay: String) -> String {
        let model = agentModel
        let effort = thinkingCLIValue()

        if agentRunnerTransport == .acp {
            let rawCustom = agentRunnerPreset == .custom ? customACPCommand : ""
            let customHasModel = rawCustom.contains("{model}")
            let customHasThinking = rawCustom.contains("{thinking_level}")
            let base: String
            if agentRunnerPreset == .custom, !rawCustom.isEmpty {
                var rendered = rawCustom
                if customHasModel {
                    rendered = rendered.replacingOccurrences(of: "{model}", with: model)
                }
                if customHasThinking {
                    rendered = rendered.replacingOccurrences(of: "{thinking_level}", with: effort ?? "")
                }
                base = rendered
            } else {
                base = agentRunnerPreset.acpCommandHint.replacingOccurrences(of: "<vault>", with: vaultDisplay)
            }
            var annotations: [String] = []
            if !model.isEmpty && !customHasModel {
                annotations.append("model=\(model)")
            }
            if let effort, !customHasThinking {
                annotations.append("thought_level=\(effort)")
            }
            return annotations.isEmpty ? base : "\(base)  [session: \(annotations.joined(separator: ", "))]"
        }

        switch agentRunnerPreset {
        case .claude:
            var parts = ["claude"]
            if !model.isEmpty {
                parts += ["--model", model]
            }
            if let effort {
                parts += ["--effort", effort]
            }
            parts += ["-p", "-", "--add-dir", vaultDisplay]
            return parts.joined(separator: " ")

        case .codex:
            var parts = ["codex", "exec"]
            if !model.isEmpty {
                parts += ["--model", model]
            }
            if let effort {
                parts += ["-c", "'model_reasoning_effort=\"\(effort)\"'"]
            }
            parts += ["-C", vaultDisplay, "-"]
            return parts.joined(separator: " ")

        case .agy:
            var parts = ["agy", "--dangerously-skip-permissions", "--add-dir", vaultDisplay]
            if !model.isEmpty {
                parts += ["--model", model]
            }
            if let effort {
                parts += ["--effort", effort]
            }
            parts += ["-p", "\"<prompt>\""]
            return parts.joined(separator: " ")

        case .custom:
            guard !customRunnerCommand.isEmpty else {
                return agentRunnerPreset.defaultCommandHint
            }
            var rendered = customRunnerCommand
            if rendered.contains("{model}") {
                rendered = rendered.replacingOccurrences(of: "{model}", with: model)
            }
            if rendered.contains("{thinking_level}") {
                rendered = rendered.replacingOccurrences(of: "{thinking_level}", with: effort ?? "")
            }
            return rendered
        }
    }
    var autoPushOnCommit = false
    var scheduledDistillEnabled = false
    var dailyDistillHour = 22
    var dailyDistillMinute = 30
    var weeklyDistillWeekday = 1
    var weeklyDistillHour = 21
    var weeklyDistillMinute = 0
    var autoCommitOnPass = false
    var batchConcurrency: Int = AIMemoryConfig.defaultBatchConcurrency
    var defaultLandingTab: AIHubLandingTab = .overview
    var showMenuBarBadge = true
    var wikiSkillSource: String = AIMemoryConfig.defaultWikiSkillSource
    var wikiSkillName: String = AIMemoryConfig.defaultWikiSkillName
    var wikiSkillCustomPath: String = ""

    static let defaultSearchHopsValue = 1
    static let defaultRerankProviderValue = "off"
    static let defaultRerankTimeoutMsValue = 1500
    static let minRerankTimeoutMsValue = 100
    static let maxRerankTimeoutMsValue = 5000

    var defaultSearchHops: Int = AIMemoryConfig.defaultSearchHopsValue
    var rerankProvider: String = AIMemoryConfig.defaultRerankProviderValue
    var rerankEndpoint: String = ""
    var rerankModel: String = ""
    var rerankAPIKey: String = ""
    var rerankTimeoutMs: Int = AIMemoryConfig.defaultRerankTimeoutMsValue

    enum CodingKeys: String, CodingKey {
        case enabled
        case vaultPath
        case deviceRole
        case deviceID
        case hotMaxLines
        case autoIndexOnLaunch
        case agentRunnerPreset
        case agentRunnerTransport
        case customRunnerCommand
        case customACPCommand
        case runnerModelsByPreset
        case runnerThinkingByPreset
        case autoPushOnCommit
        case scheduledDistillEnabled
        case dailyDistillHour
        case dailyDistillMinute
        case weeklyDistillWeekday
        case weeklyDistillHour
        case weeklyDistillMinute
        case autoCommitOnPass
        case batchConcurrency
        case defaultLandingTab
        case showMenuBarBadge
        case wikiSkillSource
        case wikiSkillName
        case wikiSkillCustomPath
        case defaultSearchHops = "default_search_hops"
        case rerankProvider = "rerank_provider"
        case rerankEndpoint = "rerank_endpoint"
        case rerankModel = "rerank_model"
        case rerankAPIKey = "rerank_api_key"
        case rerankTimeoutMs = "rerank_timeout_ms"
    }

    static func normalizedRerankProvider(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "rerank_api", "rerank":
            return "rerank_api"
        case "openai_decision", "openai":
            return "openai_decision"
        default:
            return "off"
        }
    }

    static func normalizedRerankTimeoutMs(_ raw: Int) -> Int {
        if raw <= 0 { return defaultRerankTimeoutMsValue }
        return min(max(raw, minRerankTimeoutMsValue), maxRerankTimeoutMsValue)
    }

    func effectiveRerankAPIKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let envKey = (environment["PRISM_MEMORY_RERANK_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !envKey.isEmpty {
            return envKey
        }
        return rerankAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func weekdayTitle(for weekday: Int) -> String {
        switch weekday {
        case 1: return L("周日")
        case 2: return L("周一")
        case 3: return L("周二")
        case 4: return L("周三")
        case 5: return L("周四")
        case 6: return L("周五")
        case 7: return L("周六")
        default: return L("周日")
        }
    }

    var scheduleSummaryText: String {
        L("每日 %02d:%02d · 每%@ %02d:%02d（主力机）", dailyDistillHour, dailyDistillMinute, Self.weekdayTitle(for: weeklyDistillWeekday), weeklyDistillHour, weeklyDistillMinute)
    }

    var scheduleSettingsSubtitle: String {
        L("主力机每天 %02d:%02d 运行今日整理，每%@ %02d:%02d 运行每周升维", dailyDistillHour, dailyDistillMinute, Self.weekdayTitle(for: weeklyDistillWeekday), weeklyDistillHour, weeklyDistillMinute)
    }

    func normalized() -> AIMemoryConfig {
        var copy = self
        copy.vaultPath = copy.vaultPath.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.deviceID = copy.deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.hotMaxLines = min(max(copy.hotMaxLines, 10), 500)
        copy.customRunnerCommand = copy.customRunnerCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.customACPCommand = copy.customACPCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.runnerModelsByPreset = Self.normalizedModels(copy.runnerModelsByPreset)
        copy.runnerThinkingByPreset = Self.normalizedThinkingLevels(copy.runnerThinkingByPreset)
        copy.dailyDistillHour = min(max(copy.dailyDistillHour, 0), 23)
        copy.dailyDistillMinute = min(max(copy.dailyDistillMinute, 0), 59)
        copy.weeklyDistillWeekday = min(max(copy.weeklyDistillWeekday, 1), 7)
        copy.weeklyDistillHour = min(max(copy.weeklyDistillHour, 0), 23)
        copy.weeklyDistillMinute = min(max(copy.weeklyDistillMinute, 0), 59)
        copy.batchConcurrency = min(max(copy.batchConcurrency, Self.minBatchConcurrency), Self.maxBatchConcurrency)
        copy.wikiSkillSource = copy.wikiSkillSource.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.wikiSkillName = copy.wikiSkillName.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.wikiSkillCustomPath = copy.wikiSkillCustomPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if (copy.wikiSkillSource.isEmpty || copy.wikiSkillSource.caseInsensitiveCompare(Self.defaultWikiSkillSource) == .orderedSame)
            && copy.wikiSkillName.caseInsensitiveCompare("ai-memory-wiki") == .orderedSame {
            copy.wikiSkillName = Self.defaultWikiSkillName
        }
        copy.defaultSearchHops = min(max(copy.defaultSearchHops, 1), 2)
        copy.rerankProvider = Self.normalizedRerankProvider(copy.rerankProvider)
        copy.rerankEndpoint = copy.rerankEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.rerankModel = copy.rerankModel.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.rerankAPIKey = copy.rerankAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.rerankTimeoutMs = Self.normalizedRerankTimeoutMs(copy.rerankTimeoutMs)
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
        agentRunnerTransport = (try? c.decodeIfPresent(AIMemoryRunnerTransport.self, forKey: .agentRunnerTransport)) ?? d.agentRunnerTransport
        customRunnerCommand = ((try? c.decodeIfPresent(String.self, forKey: .customRunnerCommand)) ?? d.customRunnerCommand)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        customACPCommand = ((try? c.decodeIfPresent(String.self, forKey: .customACPCommand)) ?? d.customACPCommand)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawModels = (try? c.decodeIfPresent([String: String].self, forKey: .runnerModelsByPreset)) ?? [:]
        runnerModelsByPreset = Self.normalizedModels(rawModels)
        let rawThinking = (try? c.decodeIfPresent([String: String].self, forKey: .runnerThinkingByPreset)) ?? [:]
        runnerThinkingByPreset = Self.normalizedThinkingLevels(rawThinking)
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
        let rawWeeklyMinute = (try? c.decodeIfPresent(Int.self, forKey: .weeklyDistillMinute)) ?? d.weeklyDistillMinute
        weeklyDistillMinute = min(max(rawWeeklyMinute, 0), 59)
        autoCommitOnPass = (try? c.decodeIfPresent(Bool.self, forKey: .autoCommitOnPass)) ?? d.autoCommitOnPass
        let rawConcurrency = (try? c.decodeIfPresent(Int.self, forKey: .batchConcurrency)) ?? d.batchConcurrency
        batchConcurrency = min(max(rawConcurrency, Self.minBatchConcurrency), Self.maxBatchConcurrency)
        defaultLandingTab = (try? c.decodeIfPresent(AIHubLandingTab.self, forKey: .defaultLandingTab)) ?? d.defaultLandingTab
        showMenuBarBadge = (try? c.decodeIfPresent(Bool.self, forKey: .showMenuBarBadge)) ?? d.showMenuBarBadge
        wikiSkillSource = ((try? c.decodeIfPresent(String.self, forKey: .wikiSkillSource)) ?? d.wikiSkillSource)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        wikiSkillName = ((try? c.decodeIfPresent(String.self, forKey: .wikiSkillName)) ?? d.wikiSkillName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if (wikiSkillSource.isEmpty || wikiSkillSource.caseInsensitiveCompare(Self.defaultWikiSkillSource) == .orderedSame)
            && wikiSkillName.caseInsensitiveCompare("ai-memory-wiki") == .orderedSame {
            wikiSkillName = Self.defaultWikiSkillName
        }
        wikiSkillCustomPath = ((try? c.decodeIfPresent(String.self, forKey: .wikiSkillCustomPath)) ?? d.wikiSkillCustomPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawHops = (try? c.decodeIfPresent(Int.self, forKey: .defaultSearchHops)) ?? d.defaultSearchHops
        defaultSearchHops = min(max(rawHops, 1), 2)
        let rawProvider = (try? c.decodeIfPresent(String.self, forKey: .rerankProvider)) ?? d.rerankProvider
        rerankProvider = Self.normalizedRerankProvider(rawProvider)
        rerankEndpoint = ((try? c.decodeIfPresent(String.self, forKey: .rerankEndpoint)) ?? d.rerankEndpoint)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        rerankModel = ((try? c.decodeIfPresent(String.self, forKey: .rerankModel)) ?? d.rerankModel)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        rerankAPIKey = ((try? c.decodeIfPresent(String.self, forKey: .rerankAPIKey)) ?? d.rerankAPIKey)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTimeout = (try? c.decodeIfPresent(Int.self, forKey: .rerankTimeoutMs)) ?? d.rerankTimeoutMs
        rerankTimeoutMs = Self.normalizedRerankTimeoutMs(rawTimeout)
    }

    private static func normalizedModels(_ raw: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (rawKey, rawValue) in raw {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty else { continue }
            result[key] = value
        }
        return result
    }

    private static func normalizedThinkingLevels(_ raw: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (rawKey, rawLevel) in raw {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            let normalized: String
            if let preset = AIMemoryRunnerPreset(rawValue: key) {
                normalized = preset.normalizedThinkingToken(rawLevel)
            } else {
                let lower = rawLevel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                normalized = (lower == "auto") ? "" : lower
            }
            guard !normalized.isEmpty else { continue }
            result[key] = normalized
        }
        return result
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

struct AIMemoryNoteChunk: Codable, Equatable, Identifiable, Sendable {
    var chunkID: String
    var path: String
    var ordinal: Int
    var headingPath: String
    var startLine: Int
    var endLine: Int
    var charCount: Int
    var content: String

    var id: String { chunkID }

    enum CodingKeys: String, CodingKey {
        case chunkID = "chunk_id"
        case path
        case ordinal
        case headingPath = "heading_path"
        case startLine = "start_line"
        case endLine = "end_line"
        case charCount = "char_count"
        case content
    }
}

struct AIMemoryMatchedChunk: Codable, Equatable, Identifiable, Sendable {
    var chunkID: String
    var path: String
    var headingPath: String
    var startLine: Int
    var endLine: Int
    var snippet: String
    var score: Double
    var hop: Int
    var viaTerms: [String]? = nil

    var id: String { chunkID }

    enum CodingKeys: String, CodingKey {
        case chunkID = "chunk_id"
        case path
        case headingPath = "heading_path"
        case startLine = "start_line"
        case endLine = "end_line"
        case snippet
        case score
        case hop
        case viaTerms = "via_terms"
    }
}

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
    var matchedChunks: [AIMemoryMatchedChunk]? = nil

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
        case matchedChunks = "matched_chunks"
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

struct AIWikiSkillSummary: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var description: String
    var relativePath: String
    var absolutePath: String
    var source: String
    var commitHash: String
    var isCustom: Bool
    var updatedAtMs: Int64

    var id: String {
        if !absolutePath.isEmpty { return absolutePath }
        if !relativePath.isEmpty { return relativePath }
        return name
    }

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case relativePath = "relative_path"
        case absolutePath = "absolute_path"
        case source
        case commitHash = "commit_hash"
        case isCustom = "is_custom"
        case updatedAtMs = "updated_at_ms"
    }
}

struct AIWikiSkillStatus: Codable, Equatable, Sendable {
    var vaultConfigured: Bool
    var installed: Bool
    var activeSkill: AIWikiSkillSummary?
    var vaultSkills: [AIWikiSkillSummary]
    var configuredSource: String
    var configuredName: String
    var customPath: String
    var errorMessage: String

    enum CodingKeys: String, CodingKey {
        case vaultConfigured = "vault_configured"
        case installed
        case activeSkill = "active_skill"
        case vaultSkills = "vault_skills"
        case configuredSource = "configured_source"
        case configuredName = "configured_name"
        case customPath = "custom_path"
        case errorMessage = "error_message"
    }

    static func empty(
        configuredSource: String = AIMemoryConfig.defaultWikiSkillSource,
        configuredName: String = AIMemoryConfig.defaultWikiSkillName,
        customPath: String = ""
    ) -> AIWikiSkillStatus {
        AIWikiSkillStatus(
            vaultConfigured: false,
            installed: false,
            activeSkill: nil,
            vaultSkills: [],
            configuredSource: configuredSource,
            configuredName: configuredName,
            customPath: customPath,
            errorMessage: ""
        )
    }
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
    var hops: Int? = nil
    var mode: String? = nil
    var activatedTerms: [String]? = nil
    var passages: [AIMemoryMatchedChunk]? = nil

    enum CodingKeys: String, CodingKey {
        case ok
        case query
        case totalMatched = "total_matched"
        case items
        case hops
        case mode
        case activatedTerms = "activated_terms"
        case passages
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
    var targetDate: String
    var dailyNoteExists: Bool
    var totalUndistilledForScope: Int

    init(
        ok: Bool,
        vaultPath: String,
        deviceRole: String,
        deviceID: String,
        sinceCursorMs: Int64,
        nextCursorMs: Int64,
        sessionCount: Int,
        sessions: [AISessionDigestItem],
        inboxItems: [AIMemoryInboxItem],
        unprocessedRaw: [String],
        lintSummary: AIMemoryLintReport,
        hotLineCount: Int,
        hotMaxLines: Int,
        suggestedDailyPath: String,
        markdownBrief: String,
        targetDate: String = "",
        dailyNoteExists: Bool = false,
        totalUndistilledForScope: Int = 0
    ) {
        self.ok = ok
        self.vaultPath = vaultPath
        self.deviceRole = deviceRole
        self.deviceID = deviceID
        self.sinceCursorMs = sinceCursorMs
        self.nextCursorMs = nextCursorMs
        self.sessionCount = sessionCount
        self.sessions = sessions
        self.inboxItems = inboxItems
        self.unprocessedRaw = unprocessedRaw
        self.lintSummary = lintSummary
        self.hotLineCount = hotLineCount
        self.hotMaxLines = hotMaxLines
        self.suggestedDailyPath = suggestedDailyPath
        self.markdownBrief = markdownBrief
        self.targetDate = targetDate
        self.dailyNoteExists = dailyNoteExists
        self.totalUndistilledForScope = totalUndistilledForScope
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        vaultPath = try c.decode(String.self, forKey: .vaultPath)
        deviceRole = try c.decode(String.self, forKey: .deviceRole)
        deviceID = try c.decode(String.self, forKey: .deviceID)
        sinceCursorMs = try c.decode(Int64.self, forKey: .sinceCursorMs)
        nextCursorMs = try c.decode(Int64.self, forKey: .nextCursorMs)
        sessionCount = try c.decode(Int.self, forKey: .sessionCount)
        sessions = try c.decode([AISessionDigestItem].self, forKey: .sessions)
        inboxItems = try c.decode([AIMemoryInboxItem].self, forKey: .inboxItems)
        unprocessedRaw = try c.decode([String].self, forKey: .unprocessedRaw)
        lintSummary = try c.decode(AIMemoryLintReport.self, forKey: .lintSummary)
        hotLineCount = try c.decode(Int.self, forKey: .hotLineCount)
        hotMaxLines = try c.decode(Int.self, forKey: .hotMaxLines)
        suggestedDailyPath = try c.decode(String.self, forKey: .suggestedDailyPath)
        markdownBrief = try c.decode(String.self, forKey: .markdownBrief)
        targetDate = (try? c.decodeIfPresent(String.self, forKey: .targetDate)) ?? ""
        dailyNoteExists = (try? c.decodeIfPresent(Bool.self, forKey: .dailyNoteExists)) ?? false
        totalUndistilledForScope = (try? c.decodeIfPresent(Int.self, forKey: .totalUndistilledForScope)) ?? sessionCount
    }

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
        case targetDate = "target_date"
        case dailyNoteExists = "daily_note_exists"
        case totalUndistilledForScope = "total_undistilled_for_scope"
    }
}

enum AIMemoryDayDistillState: String, Codable, Equatable, Sendable {
    case empty
    case distilled
    case partial
    case pending
    case missingDaily
}

struct AIMemoryCalendarDaySummary: Codable, Equatable, Identifiable, Sendable {
    var id: String { dateKey }
    var dateKey: String
    var totalSessions: Int
    var distilledSessions: Int
    var undistilledSessions: Int
    var lateSyncedSessions: Int
    var hasDailyNote: Bool
    var dailyNotePath: String?
    var deviceBreakdown: [String: Int]
    var toolBreakdown: [String: Int]
    var state: AIMemoryDayDistillState
    var isToday: Bool
    var isFuture: Bool
}

struct AIMemoryCalendarMonthSummary: Equatable, Sendable {
    var year: Int
    var month: Int
    var days: [AIMemoryCalendarDaySummary]
    var pendingDayKeys: [String]
    var missingDailyDayKeys: [String] = []
    var totalSessionsInMonth: Int
    var totalUndistilledInMonth: Int
    var distilledDayCount: Int

    var backfillableDayKeys: [String] {
        Array(Set(pendingDayKeys).union(missingDailyDayKeys)).sorted()
    }
}

enum AIMemoryWeekDistillState: String, Codable, Equatable, Sendable {
    case empty
    case completed
    case ready
    case sessionsOnly
}

struct AIMemoryWeeklySummary: Codable, Equatable, Identifiable, Sendable {
    var id: String { weekKey }
    var weekKey: String
    var startDateKey: String
    var endDateKey: String
    var dailyNoteCount: Int
    var dailyNotePaths: [String]
    var totalSessions: Int
    var undistilledSessions: Int
    var hasWeeklyNote: Bool
    var weeklyNotePath: String?
    var state: AIMemoryWeekDistillState
    var isCurrentWeek: Bool
}

struct AIMemoryCalendarDaySessionItem: Equatable, Identifiable, Sendable {
    var id: String { entry.globalID }
    var entry: AISessionCalendarEntry
    var distilled: Bool
}

struct AIMemoryBackfillQueueState: Equatable, Sendable {
    var isRunning: Bool = false
    var isWeekly: Bool = false
    var concurrency: Int = 1
    var dates: [String] = []
    var currentIndex: Int = 0
    var currentDate: String? = nil
    var activeDates: [String] = []
    var completedDates: [String] = []
    var skippedDates: [String] = []
    var failedDate: String? = nil
    var failedDates: [String: String] = [:]
    var failureReason: String = ""
    var pushAtEnd: Bool = false
    var cancelRequested: Bool = false
    var workerLogs: [String: String] = [:]
    var selectedLogDate: String? = nil

    var totalCount: Int { dates.count }
    var finishedCount: Int { completedDates.count + skippedDates.count }
    var failedCount: Int { failedDates.isEmpty ? (failedDate == nil ? 0 : 1) : failedDates.count }

    func isDateActive(_ dateKey: String) -> Bool {
        isRunning && (activeDates.contains(dateKey) || currentDate == dateKey)
    }

    func isDateFailed(_ dateKey: String) -> Bool {
        failedDates[dateKey] != nil || failedDate == dateKey
    }

    var remainingDates: [String] {
        let completedSet = Set(completedDates)
        let skippedSet = Set(skippedDates)
        return dates.filter { !completedSet.contains($0) && !skippedSet.contains($0) }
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
    var targetWeek: String
    var startDate: String
    var endDate: String
    var suggestedWeeklyPath: String
    var weeklyNoteExists: Bool
    var fallbackSessions: [AISessionDigestItem]

    init(
        ok: Bool,
        vaultPath: String,
        days: Int,
        dailyNotes: [AIMemoryContextSection],
        seedIdeas: [String],
        recentLogLines: [String],
        inboxItems: [AIMemoryInboxItem],
        lintReport: AIMemoryLintReport,
        markdownBrief: String,
        targetWeek: String = "",
        startDate: String = "",
        endDate: String = "",
        suggestedWeeklyPath: String = "",
        weeklyNoteExists: Bool = false,
        fallbackSessions: [AISessionDigestItem] = []
    ) {
        self.ok = ok
        self.vaultPath = vaultPath
        self.days = days
        self.dailyNotes = dailyNotes
        self.seedIdeas = seedIdeas
        self.recentLogLines = recentLogLines
        self.inboxItems = inboxItems
        self.lintReport = lintReport
        self.markdownBrief = markdownBrief
        self.targetWeek = targetWeek
        self.startDate = startDate
        self.endDate = endDate
        self.suggestedWeeklyPath = suggestedWeeklyPath
        self.weeklyNoteExists = weeklyNoteExists
        self.fallbackSessions = fallbackSessions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        vaultPath = try c.decode(String.self, forKey: .vaultPath)
        days = try c.decode(Int.self, forKey: .days)
        dailyNotes = try c.decode([AIMemoryContextSection].self, forKey: .dailyNotes)
        seedIdeas = try c.decode([String].self, forKey: .seedIdeas)
        recentLogLines = try c.decode([String].self, forKey: .recentLogLines)
        inboxItems = try c.decode([AIMemoryInboxItem].self, forKey: .inboxItems)
        lintReport = try c.decode(AIMemoryLintReport.self, forKey: .lintReport)
        markdownBrief = try c.decode(String.self, forKey: .markdownBrief)
        targetWeek = (try? c.decodeIfPresent(String.self, forKey: .targetWeek)) ?? ""
        startDate = (try? c.decodeIfPresent(String.self, forKey: .startDate)) ?? ""
        endDate = (try? c.decodeIfPresent(String.self, forKey: .endDate)) ?? ""
        suggestedWeeklyPath = (try? c.decodeIfPresent(String.self, forKey: .suggestedWeeklyPath)) ?? ""
        weeklyNoteExists = (try? c.decodeIfPresent(Bool.self, forKey: .weeklyNoteExists)) ?? false
        fallbackSessions = (try? c.decodeIfPresent([AISessionDigestItem].self, forKey: .fallbackSessions)) ?? []
    }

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
        case targetWeek = "target_week"
        case startDate = "start_date"
        case endDate = "end_date"
        case suggestedWeeklyPath = "suggested_weekly_path"
        case weeklyNoteExists = "weekly_note_exists"
        case fallbackSessions = "fallback_sessions"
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
