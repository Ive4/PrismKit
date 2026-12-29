// SPDX-License-Identifier: MIT

import AppKit
import Combine
import Foundation

@MainActor
final class AIMemoryController: ObservableObject {
    static private(set) var isInstantiated = false
    static let shared: AIMemoryController = {
        isInstantiated = true
        return AIMemoryController()
    }()

    @Published var status: AIMemoryStatusSummary? = nil
    @Published var lintReport: AIMemoryLintReport? = nil
    @Published var diffReport: AIMemoryDiffReport? = nil
    @Published var inboxItems: [AIMemoryInboxItem] = []
    @Published var inboxFilterStatus: String = "pending"
    @Published var searchQuery: String = ""
    @Published var selectedLayer: String = "all"
    @Published var searchResults: [AIMemoryNoteRecord] = []
    @Published var selectedNote: AIMemoryNoteRecord? = nil
    @Published var selectedNoteLinks: AIMemoryLinksResponse? = nil
    @Published var isIndexing: Bool = false
    @Published var isRunningAgent: Bool = false
    @Published var runnerLog: String = ""
    @Published var lastRunnerExitCode: Int32? = nil
    @Published var cliInstalled: Bool = false
    @Published var skillInstalled: Bool = false
    @Published var skillOverviews: [AISkillInstallOverview] = []
    @Published var cliStatuses: [AICLIInstallStatus] = []
    @Published var sessionMemoryLinks: [String: AISessionMemoryLink] = [:]
    @Published var recentRuns: [AIMemoryRunRecord] = []
    @Published var recentActivity: [AIMemoryActivityItem] = []
    @Published var contextPreview: AIMemoryContextResponse? = nil
    @Published var contextProject: String = ""
    @Published var toast: AIMemoryToast? = nil

    private let configBox: Locked<AIMemoryConfig>
    private let store: AIMemoryStore?
    private let runner = AIMemoryAgentRunner()
    private var toastClearTask: Task<Void, Never>?
    private var schedulerTask: Task<Void, Never>?
    private var lastAwaitingCommitRunID: String? = nil
    private var started = false
    private let sessionStoreProvider: @Sendable () -> AISessionStore?

    var onConfigMutated: ((AIMemoryConfig) -> Void)?
    var currentConfig: AIMemoryConfig { configBox.get() }
    var databaseURL: URL { store?.databaseURL ?? AIMemoryConfigStore.defaultDatabaseURL }
    var appCLIVersion: String { AppVersion.current }

    init(
        config: AIMemoryConfig = AIMemoryConfigStore.load(),
        databaseURL: URL = AIMemoryConfigStore.defaultDatabaseURL,
        sessionStoreProvider: @escaping @Sendable () -> AISessionStore? = {
            let url = AISessionConfigStore.defaultDatabaseURL
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try? AISessionStore(databaseURL: url)
        }
    ) {
        self.configBox = Locked(config.normalized())
        self.store = try? AIMemoryStore(databaseURL: databaseURL)
        self.sessionStoreProvider = sessionStoreProvider
        refreshInstallStatus()
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        refreshInstallStatus()
        let cfg = configBox.get()
        updateScheduler(config: cfg)
        guard cfg.enabled else { return }
        Task { [weak self] in
            if cfg.autoIndexOnLaunch {
                await self?.reindex(forceFull: false, quiet: true)
            } else {
                await self?.refreshAll()
            }
        }
    }

    func applyConfig(_ config: AIMemoryConfig) {
        let normalized = config.normalized()
        let previous = configBox.get()
        guard previous != normalized else { return }
        configBox.set(normalized)
        AIMemoryConfigStore.save(normalized)
        if started {
            updateScheduler(config: normalized)
        }

        let vaultChanged = previous.vaultPath != normalized.vaultPath
        let limitChanged = previous.hotMaxLines != normalized.hotMaxLines
        if vaultChanged {
            selectedNote = nil
            selectedNoteLinks = nil
            contextPreview = nil
            Task { [weak self] in
                await self?.reindex(forceFull: true, quiet: true)
            }
        } else if limitChanged {
            Task { [weak self] in
                await self?.refreshAll()
            }
        }
    }

    private func updateScheduler(config: AIMemoryConfig) {
        schedulerTask?.cancel()
        schedulerTask = nil
        guard config.enabled && config.scheduledDistillEnabled && config.deviceRole == .primary else {
            return
        }
        schedulerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled, let self else { break }
                await self.checkScheduledDistillation()
            }
        }
    }

    private func checkScheduledDistillation() async {
        let cfg = configBox.get()
        guard cfg.enabled && cfg.scheduledDistillEnabled && cfg.deviceRole == .primary else { return }
        guard !isRunningAgent, let store else { return }
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else { return }

        let now = Date()
        let cal = Calendar.current
        let comps = cal.dateComponents([.yearForWeekOfYear, .weekOfYear, .weekday, .year, .month, .day, .hour, .minute], from: now)
        guard let hour = comps.hour, let minute = comps.minute, let weekday = comps.weekday else { return }

        if weekday == cfg.weeklyDistillWeekday && hour == cfg.weeklyDistillHour && minute >= 0 && minute <= 5 {
            let weekKey = "\(comps.yearForWeekOfYear ?? 0)-W\(comps.weekOfYear ?? 0)"
            if store.getMeta("last_auto_weekly_key") != weekKey {
                store.setMeta("last_auto_weekly_key", value: weekKey)
                await runAgentDistillation(weekly: true)
                return
            }
        }

        if hour == cfg.dailyDistillHour && minute >= cfg.dailyDistillMinute && minute <= min(59, cfg.dailyDistillMinute + 5) {
            let dayKey = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
            if store.getMeta("last_auto_daily_date") != dayKey {
                store.setMeta("last_auto_daily_date", value: dayKey)
                await runAgentDistillation(weekly: false)
            }
        }
    }

    func refreshInstallStatus() {
        cliInstalled = AIMemorySkillInstaller.isCLIInstalled()
        skillInstalled = AIMemorySkillInstaller.isSkillInstalled()
        skillOverviews = AIMemorySkillInstaller.allSkillOverviews()
        cliStatuses = AIMemorySkillInstaller.cliStatuses()
    }

    func showToast(_ message: String, symbol: String = "checkmark.circle", isError: Bool = false) {
        toastClearTask?.cancel()
        toast = AIMemoryToast(message: message, symbol: symbol, isError: isError)
        toastClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: - Refresh, Index & Lint

    func refreshAll() async {
        refreshInstallStatus()
        await refreshStatusAndInbox()
        await runSearch()
        await refreshDiffAndVerify()
        await refreshContext()
    }

    func memoryLink(for session: CanonicalSession) -> AISessionMemoryLink {
        if let link = sessionMemoryLinks[session.globalID] {
            return link
        }
        let cursor = status?.lastDailyCursorMs ?? 0
        if cursor > 0 && session.updatedAtMs <= cursor {
            return AISessionMemoryLink(status: .distilled, inboxItemIDs: [], linkedNotePaths: [], linkedNoteTitles: [])
        }
        return .emptyPending
    }

    func refreshSessionMemoryLinks(sessions: [CanonicalSession]? = nil) async {
        guard let store else { return }
        let provider = self.sessionStoreProvider
        let cursor = status?.lastDailyCursorMs
        let links = await Task.detached(priority: .utility) { () -> [String: AISessionMemoryLink] in
            let targets: [CanonicalSession]
            if let sessions {
                targets = sessions
            } else if let sStore = provider() {
                targets = sStore.querySessions(AISessionQueryFilter(limit: 500, includeTurns: false))
            } else {
                targets = []
            }
            return store.sessionMemoryLinks(for: targets, lastDailyCursorMs: cursor)
        }.value
        sessionMemoryLinks = links
    }

    func refreshContext(project: String? = nil, maxChars: Int = 6000) async {
        if let project {
            contextProject = project.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cfg = configBox.get()
        let activeProject = contextProject.isEmpty ? nil : contextProject
        guard let store, AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else {
            contextPreview = nil
            return
        }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let response = await Task.detached(priority: .utility) {
            store.buildContext(vaultURL: vaultURL, config: cfg, project: activeProject, maxChars: maxChars)
        }.value
        contextPreview = response
    }

    func searchUnified(
        query: String,
        sessionController: AISessionController? = nil,
        limit: Int = 6
    ) async -> AIHubUnifiedSearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLimit = max(1, min(limit, 30))
        let memStore = self.store
        let sessStore = sessionController?.sessionStore ?? sessionStoreProvider()

        return await Task.detached(priority: .userInitiated) { () -> AIHubUnifiedSearchResult in
            let sessions: [CanonicalSession]
            if let sessStore {
                sessions = sessStore.querySessions(AISessionQueryFilter(query: trimmed, limit: safeLimit, includeTurns: false))
            } else {
                sessions = []
            }

            let notes: [AIMemoryNoteRecord]
            let inbox: [AIMemoryInboxItem]
            if let memStore {
                notes = memStore.searchNotes(query: trimmed, limit: safeLimit).items
                if trimmed.isEmpty {
                    inbox = Array(memStore.listInbox(status: "pending", limit: safeLimit).prefix(safeLimit))
                } else {
                    let lower = trimmed.lowercased()
                    inbox = memStore.listInbox(status: "all", limit: 100)
                        .filter { item in
                            item.title.lowercased().contains(lower)
                            || item.content.lowercased().contains(lower)
                            || item.why.lowercased().contains(lower)
                            || item.project.lowercased().contains(lower)
                        }
                        .prefix(safeLimit)
                        .map { $0 }
                }
            } else {
                notes = []
                inbox = []
            }

            return AIHubUnifiedSearchResult(sessions: sessions, notes: notes, inboxItems: inbox)
        }.value
    }

    func reindex(forceFull: Bool = false, quiet: Bool = false) async {
        let cfg = configBox.get()
        guard !cfg.vaultPath.isEmpty, AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else {
            if !quiet { showToast(L("Vault 目录不存在"), symbol: "exclamationmark.triangle", isError: true) }
            await refreshStatusAndInbox()
            return
        }
        guard let store else { return }
        isIndexing = true
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let result = await Task.detached(priority: .utility) { () -> Result<(indexed: Int, removed: Int, total: Int), Error> in
            do {
                let res = try store.reindexVault(vaultURL: vaultURL, forceFull: forceFull)
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value
        isIndexing = false

        switch result {
        case .success(let res):
            await refreshAll()
            if !quiet {
                showToast(L("索引已更新 · 共 %ld 篇（更新 %ld）", res.total, res.indexed))
            }
        case .failure(let err):
            if !quiet {
                showToast(L("索引失败：%@", err.localizedDescription), symbol: "xmark.octagon", isError: true)
            }
        }
    }

    func refreshStatusAndInbox() async {
        let cfg = configBox.get()
        let filter = inboxFilterStatus
        let store = self.store
        let provider = self.sessionStoreProvider

        let payload = await Task.detached(priority: .utility) { () -> (
            summary: AIMemoryStatusSummary?,
            lint: AIMemoryLintReport?,
            inbox: [AIMemoryInboxItem],
            links: [String: AISessionMemoryLink],
            runs: [AIMemoryRunRecord],
            activity: [AIMemoryActivityItem]
        ) in
            guard let store else { return (nil, nil, [], [:], [], []) }
            let inbox = store.listInbox(status: filter, limit: 200)
            let exists = AIMemoryVaultEngine.vaultExists(cfg.vaultPath)
            var isGit = false
            var lint: AIMemoryLintReport? = nil
            var dirtyCount = 0
            var activity: [AIMemoryActivityItem] = []
            if exists {
                let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
                isGit = AIMemoryVaultEngine.isGitRepository(vaultURL: vaultURL)
                lint = store.runLint(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines)
                if isGit {
                    dirtyCount = AIMemoryVaultEngine.verifyVault(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines).changedFiles.count
                }
                activity = AIMemoryVaultEngine.parseRecentLogActivity(vaultURL: vaultURL, limit: 10)
            }
            let sStore = provider()
            let recentSess = sStore?.querySessions(AISessionQueryFilter(limit: 500, includeTurns: false)) ?? []
            let cursor = store.lastDailyCursorMs()
            let links = store.sessionMemoryLinks(for: recentSess, lastDailyCursorMs: cursor)
            let runs = AIMemoryAgentRunner.loadRecentRuns(limit: 20)
            let summary = AIMemoryStatusSummary(
                ok: true,
                enabled: cfg.enabled,
                vaultPath: cfg.vaultPath,
                vaultExists: exists,
                isGitRepo: isGit,
                totalNotes: store.totalNoteCount(),
                countsByLayer: store.countsByLayer(),
                pendingInboxCount: store.pendingInboxCount(),
                undistilledSessionCount: store.countUndistilledSessions(sessionStore: sStore),
                lastDailyCursorMs: cursor,
                lastIndexedAtMs: store.lastIndexedAtMs(),
                lintHealth: lint?.healthLevel ?? "ok",
                lintIssueCount: lint?.issues.count ?? 0,
                hotLineCount: lint?.hotLineCount ?? 0,
                hotMaxLines: cfg.hotMaxLines,
                gitDirtyCount: dirtyCount
            )
            return (summary, lint, inbox, links, runs, activity)
        }.value

        status = payload.summary
        lintReport = payload.lint
        inboxItems = payload.inbox
        sessionMemoryLinks = payload.links
        recentRuns = payload.runs
        recentActivity = payload.activity
    }

    func runLint() async {
        await refreshStatusAndInbox()
        if let lint = lintReport {
            showToast(L("体检完成 · 发现 %ld 项", lint.issues.count), symbol: "stethoscope")
        }
    }

    // MARK: - Search & Navigation

    func runSearch() async {
        guard let store else { return }
        let q = searchQuery
        let layer = selectedLayer == "all" ? nil : selectedLayer
        let res = await Task.detached(priority: .userInitiated) {
            store.searchNotes(query: q, layer: layer, limit: 80)
        }.value
        searchResults = res.items
        if selectedNote == nil, let first = res.items.first {
            await selectNote(path: first.path)
        }
    }

    func selectNote(path: String) async {
        guard let store else { return }
        let result = await Task.detached(priority: .userInitiated) { () -> (AIMemoryNoteRecord?, AIMemoryLinksResponse?) in
            let note = store.getNote(ref: path, maxChars: 60_000)
            let links = note.flatMap { store.getLinks(ref: $0.path) }
            return (note, links)
        }.value
        selectedNote = result.0
        selectedNoteLinks = result.1
    }

    // MARK: - Inbox Actions

    func proposeItem(
        kind: AIMemoryProposalKind,
        title: String,
        content: String,
        why: String,
        project: String = "",
        sessionGlobalID: String = "",
        targetPath: String = ""
    ) async -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty && !c.isEmpty, let store else {
            showToast(L("请填写标题与内容"), symbol: "exclamationmark.triangle", isError: true)
            return false
        }
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            (try? store.propose(
                kind: kind.rawValue,
                title: t,
                content: c,
                why: why,
                project: project,
                sessionGlobalID: sessionGlobalID,
                targetPath: targetPath
            )) != nil
        }.value
        if ok {
            await refreshStatusAndInbox()
            showToast(L("已加入待编译收件箱"))
        } else {
            showToast(L("写入收件箱失败"), symbol: "xmark.octagon", isError: true)
        }
        return ok
    }

    func updateInboxItem(
        id: String,
        kind: AIMemoryProposalKind? = nil,
        title: String? = nil,
        content: String? = nil,
        why: String? = nil,
        project: String? = nil,
        targetPath: String? = nil
    ) async -> Bool {
        guard let store else { return false }
        let updated = await Task.detached(priority: .userInitiated) {
            store.updateInboxItem(
                id: id,
                kind: kind?.rawValue,
                title: title,
                content: content,
                why: why,
                project: project,
                targetPath: targetPath
            )
        }.value
        if updated != nil {
            await refreshStatusAndInbox()
            showToast(L("已保存修改"))
            return true
        }
        showToast(L("未找到该收件箱条目"), symbol: "exclamationmark.triangle", isError: true)
        return false
    }

    func updateInboxStatus(id: String, status newStatus: AIMemoryInboxStatus) async {
        guard let store else { return }
        let changed = await Task.detached(priority: .userInitiated) {
            store.updateInboxStatus(id: id, status: newStatus)
        }.value
        if changed {
            await refreshStatusAndInbox()
        }
    }

    func deleteInboxItem(id: String) async {
        guard let store else { return }
        let changed = await Task.detached(priority: .userInitiated) {
            store.deleteInboxItem(id: id)
        }.value
        if changed {
            await refreshStatusAndInbox()
        }
    }

    // MARK: - Diff, Verify & Commit

    func refreshDiffAndVerify() async {
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else {
            diffReport = nil
            return
        }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let report = await Task.detached(priority: .utility) {
            AIMemoryVaultEngine.buildDiffReport(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines)
        }.value
        diffReport = report
    }

    func commitDaily(message: String, push: Bool, markInboxApplied: Bool = true) async {
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath), let store else { return }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let pendingRunID = lastAwaitingCommitRunID
        let res = await Task.detached(priority: .userInitiated) { () -> Result<(String, Int, String), NSError> in
            switch AIMemoryVaultEngine.commitChanges(vaultURL: vaultURL, message: message, hotMaxLines: cfg.hotMaxLines, push: push) {
            case .success(let summary):
                store.setLastDailyCursorMs(Int64(Date().timeIntervalSince1970 * 1000))
                let applied = markInboxApplied ? store.markPendingInboxApplied() : 0
                let commitHash = AIMemoryVaultEngine.headCommitShortHash(vaultURL: vaultURL)
                if let runID = pendingRunID,
                   var run = AIMemoryAgentRunner.loadRecentRuns(limit: 50).first(where: { $0.id == runID }) {
                    run.commitHash = commitHash
                    run.appliedInboxCount = applied
                    try? AIMemoryAgentRunner.saveRunRecord(run)
                }
                return .success((summary, applied, commitHash))
            case .failure(let err):
                return .failure(err)
            }
        }.value

        switch res {
        case .success(let (_, applied, _)):
            lastAwaitingCommitRunID = nil
            await refreshAll()
            if applied > 0 {
                showToast(L("已提交并推进水位线（归档 %ld 条）", applied))
            } else {
                showToast(L("已提交并推进水位线"))
            }
        case .failure(let err):
            showToast(err.localizedDescription, symbol: "xmark.octagon", isError: true)
        }
    }

    func discardVaultChanges() async {
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else { return }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let res = await Task.detached(priority: .userInitiated) {
            AIMemoryVaultEngine.discardTrackedChanges(vaultURL: vaultURL)
        }.value
        switch res {
        case .success:
            await reindex(forceFull: false, quiet: true)
            showToast(L("已放弃未提交改动"))
        case .failure(let err):
            showToast(err.localizedDescription, symbol: "xmark.octagon", isError: true)
        }
    }

    // MARK: - External Agent Runner

    func runAgentDistillation(weekly: Bool) async {
        guard !isRunningAgent else { return }
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath), let store else {
            showToast(L("请先配置有效的 Vault 目录"), symbol: "exclamationmark.triangle", isError: true)
            return
        }
        isRunningAgent = true
        runnerLog = ""
        lastRunnerExitCode = nil
        let runStarted = Date()
        let runStartedMs = Int64(runStarted.timeIntervalSince1970 * 1000)
        let runID = AIMemoryAgentRunner.makeRunID(weekly: weekly, date: runStarted)
        let runsDir = AIMemoryConfigStore.defaultRunsDirectory
        let logURL = runsDir.appendingPathComponent("\(runID).log")
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let provider = self.sessionStoreProvider
        let runner = self.runner
        let capturedLog = Locked<String>("")

        let onChunk: @Sendable (String) -> Void = { [weak self] chunk in
            capturedLog.update { current in
                current += chunk
                if current.count > 120_000 {
                    current = String(current.suffix(100_000))
                }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.runnerLog += chunk
                if self.runnerLog.count > 120_000 {
                    self.runnerLog = String(self.runnerLog.suffix(100_000))
                }
            }
        }

        let exitCode = await Task.detached(priority: .userInitiated) { () -> Int32 in
            _ = try? store.reindexVault(vaultURL: vaultURL, forceFull: false)
            let bundleMarkdown: String
            if weekly {
                bundleMarkdown = store.buildWeeklyBundle(vaultURL: vaultURL, config: cfg, days: 7).markdownBrief
            } else {
                bundleMarkdown = store.buildDailyBundle(
                    vaultURL: vaultURL,
                    config: cfg,
                    sessionStore: provider()
                ).markdownBrief
            }
            return runner.run(config: cfg, weekly: weekly, vaultURL: vaultURL, bundleMarkdown: bundleMarkdown, onOutput: onChunk)
        }.value

        let finishedMs = Int64(Date().timeIntervalSince1970 * 1000)
        let durationSec = max(0, Int((finishedMs - runStartedMs) / 1000))
        let verify = AIMemoryVaultEngine.verifyVault(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines)
        let succeeded = (exitCode == 0) && verify.passed
        let errorSummary: String
        if exitCode != 0 {
            errorSummary = "exit \(exitCode)"
        } else if !verify.passed {
            errorSummary = verify.violations.map { "[\($0.rule)] \($0.message)" }.joined(separator: "; ")
        } else {
            errorSummary = ""
        }

        let logText = capturedLog.get()
        try? FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        try? logText.write(to: logURL, atomically: true, encoding: .utf8)

        let record = AIMemoryRunRecord(
            id: runID,
            startedAtMs: runStartedMs,
            finishedAtMs: finishedMs,
            durationSec: durationSec,
            kind: weekly ? "weekly" : "daily",
            runner: cfg.agentRunnerPreset.rawValue,
            exitCode: exitCode,
            succeeded: succeeded,
            changedFileCount: verify.changedFiles.count,
            appliedInboxCount: 0,
            commitHash: "",
            errorSummary: errorSummary,
            logPath: logURL.path
        )
        try? AIMemoryAgentRunner.saveRunRecord(record, runsDirectory: runsDir)
        lastAwaitingCommitRunID = succeeded ? runID : nil

        isRunningAgent = false
        lastRunnerExitCode = exitCode
        if cfg.autoCommitOnPass && succeeded && !verify.changedFiles.isEmpty {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd"
            let dateStr = df.string(from: Date())
            let autoMsg = weekly ? "weekly: distill \(dateStr)" : "daily: distill \(dateStr)"
            await commitDaily(message: autoMsg, push: cfg.autoPushOnCommit, markInboxApplied: true)
            return
        }
        await reindex(forceFull: false, quiet: true)
        if exitCode == 0 {
            showToast(L("外部 Agent 整理完成，请核对变更与红线"))
        } else {
            showToast(L("外部 Agent 退出（代码 %ld）", exitCode), symbol: "exclamationmark.triangle", isError: true)
        }
    }

    func cancelAgentRun() {
        runner.cancel()
    }

    func copyAgentPrompt(weekly: Bool) {
        let cfg = configBox.get()
        let prompt = AIMemoryAgentRunner.buildCopyableAgentPrompt(weekly: weekly, vaultPath: cfg.vaultPath)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(prompt, forType: .string)
        showToast(L("已复制整理指令到剪贴板"), symbol: "doc.on.doc")
    }

    // MARK: - CLI & Skill Installation

    func installCLI() {
        do {
            _ = try AIMemorySkillInstaller.installCLI()
            refreshInstallStatus()
            showToast(L("已安装 prism-memory CLI"))
        } catch {
            showToast(L("安装失败：%@", error.localizedDescription), symbol: "xmark.octagon", isError: true)
        }
    }

    func installSkill() {
        do {
            _ = try AIMemorySkillInstaller.installSkill()
            refreshInstallStatus()
            showToast(L("已部署 ai-memory-wiki Skill"))
        } catch {
            showToast(L("部署失败：%@", error.localizedDescription), symbol: "xmark.octagon", isError: true)
        }
    }

    func installAllCLIAndSkill() {
        do {
            try AIMemorySkillInstaller.installAll()
            refreshInstallStatus()
            showToast(L("已安装 prism-memory CLI 与 Skill"))
        } catch {
            showToast(L("安装失败：%@", error.localizedDescription), symbol: "xmark.octagon", isError: true)
        }
    }

    func installSessionSkill() {
        do {
            _ = try AISessionSkillInstaller.installSkill()
            refreshInstallStatus()
            showToast(L("已更新 ai-session-digest Skill"))
        } catch {
            showToast(L("部署失败：%@", error.localizedDescription), symbol: "xmark.octagon", isError: true)
        }
    }

    func installAllSkillsAndCLIs() {
        do {
            try AISessionSkillInstaller.installAll()
            try AIMemorySkillInstaller.installAll()
            refreshInstallStatus()
            showToast(L("已安装全部 CLI 与 Skill"))
        } catch {
            showToast(L("安装失败：%@", error.localizedDescription), symbol: "xmark.octagon", isError: true)
        }
    }
}

// MARK: - Loopback Gateway Delegate

extension AIMemoryController: AIMemoryGatewayDelegate {
    nonisolated func memoryGatewayStatus() -> AIMemoryStatusSummary {
        let cfg = configBox.get()
        let exists = AIMemoryVaultEngine.vaultExists(cfg.vaultPath)
        var isGit = false
        var lint: AIMemoryLintReport? = nil
        var dirtyCount = 0
        if exists, let store {
            let url = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
            isGit = AIMemoryVaultEngine.isGitRepository(vaultURL: url)
            lint = store.runLint(vaultURL: url, hotMaxLines: cfg.hotMaxLines)
            if isGit {
                dirtyCount = AIMemoryVaultEngine.verifyVault(vaultURL: url, hotMaxLines: cfg.hotMaxLines).changedFiles.count
            }
        }
        return AIMemoryStatusSummary(
            ok: true,
            enabled: cfg.enabled,
            vaultPath: cfg.vaultPath,
            vaultExists: exists,
            isGitRepo: isGit,
            totalNotes: store?.totalNoteCount() ?? 0,
            countsByLayer: store?.countsByLayer() ?? [:],
            pendingInboxCount: store?.pendingInboxCount() ?? 0,
            undistilledSessionCount: store?.countUndistilledSessions(sessionStore: sessionStoreProvider()) ?? 0,
            lastDailyCursorMs: store?.lastDailyCursorMs() ?? 0,
            lastIndexedAtMs: store?.lastIndexedAtMs() ?? 0,
            lintHealth: lint?.healthLevel ?? "ok",
            lintIssueCount: lint?.issues.count ?? 0,
            hotLineCount: lint?.hotLineCount ?? 0,
            hotMaxLines: cfg.hotMaxLines,
            gitDirtyCount: dirtyCount
        )
    }

    nonisolated func memoryGatewayReindex(forceFull: Bool) -> [String: Any] {
        let cfg = configBox.get()
        guard let store, AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else {
            return ["ok": false, "error": "Vault directory not found"]
        }
        let url = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        do {
            let res = try store.reindexVault(vaultURL: url, forceFull: forceFull)
            return ["ok": true, "indexed": res.indexed, "removed": res.removed, "total": res.total]
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }

    nonisolated func memoryGatewayContext(project: String?, maxChars: Int) -> AIMemoryContextResponse? {
        let cfg = configBox.get()
        guard let store, AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else { return nil }
        return store.buildContext(
            vaultURL: URL(fileURLWithPath: cfg.vaultPath, isDirectory: true),
            config: cfg,
            project: project,
            maxChars: maxChars
        )
    }

    nonisolated func memoryGatewaySearch(query: String, layer: String?, noteType: String?, tag: String?, reviewed: Bool?, limit: Int) -> AIMemorySearchResponse {
        guard let store else {
            return AIMemorySearchResponse(ok: false, query: query, totalMatched: 0, items: [])
        }
        return store.searchNotes(query: query, layer: layer, noteType: noteType, tag: tag, reviewed: reviewed, limit: limit)
    }

    nonisolated func memoryGatewayGetNote(ref: String, maxChars: Int) -> AIMemoryNoteRecord? {
        store?.getNote(ref: ref, maxChars: maxChars)
    }

    nonisolated func memoryGatewayGetLinks(ref: String) -> AIMemoryLinksResponse? {
        store?.getLinks(ref: ref)
    }

    nonisolated func memoryGatewayPropose(body: Data) -> Result<AIMemoryInboxItem, NSError> {
        guard let store else {
            return .failure(NSError(domain: "AIMemory", code: 500, userInfo: [NSLocalizedDescriptionKey: "Memory store unavailable"]))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .failure(NSError(domain: "AIMemory", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON body"]))
        }
        let kind = (obj["kind"] as? String) ?? "fact"
        let title = (obj["title"] as? String) ?? ""
        let content = (obj["content"] as? String) ?? ""
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(NSError(domain: "AIMemory", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing title or content"]))
        }
        let why = (obj["why"] as? String) ?? ""
        let project = (obj["project"] as? String) ?? ""
        let session = (obj["session_global_id"] as? String) ?? ""
        let tags = (obj["tags"] as? [String]) ?? []
        let targetPath = (obj["target_path"] as? String) ?? ""
        do {
            let item = try store.propose(
                kind: kind,
                title: title,
                content: content,
                why: why,
                project: project,
                sessionGlobalID: session,
                tags: tags,
                targetPath: targetPath
            )
            return .success(item)
        } catch {
            return .failure(error as NSError)
        }
    }

    nonisolated func memoryGatewayListInbox(status: String, limit: Int) -> [AIMemoryInboxItem] {
        store?.listInbox(status: status, limit: limit) ?? []
    }

    nonisolated func memoryGatewayUpdateInboxItem(body: Data) -> Result<AIMemoryInboxItem, NSError> {
        guard let store,
              let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let id = obj["id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(NSError(domain: "AIMemory", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid inbox update payload"]))
        }
        let kind = obj["kind"] as? String
        let title = obj["title"] as? String
        let content = obj["content"] as? String
        let why = obj["why"] as? String
        let project = obj["project"] as? String
        let targetPath = obj["target_path"] as? String
        guard let updated = store.updateInboxItem(
            id: id,
            kind: kind,
            title: title,
            content: content,
            why: why,
            project: project,
            targetPath: targetPath
        ) else {
            return .failure(NSError(domain: "AIMemory", code: 404, userInfo: [NSLocalizedDescriptionKey: "Inbox item not found"]))
        }
        return .success(updated)
    }

    nonisolated func memoryGatewayUpdateInboxStatus(body: Data) -> Result<[String: Any], NSError> {
        guard let store,
              let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let id = obj["id"] as? String,
              let rawStatus = obj["status"] as? String,
              let status = AIMemoryInboxStatus(rawValue: rawStatus) else {
            return .failure(NSError(domain: "AIMemory", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid inbox status update payload"]))
        }
        guard store.updateInboxStatus(id: id, status: status) else {
            return .failure(NSError(domain: "AIMemory", code: 404, userInfo: [NSLocalizedDescriptionKey: "Inbox item not found"]))
        }
        return .success(["ok": true, "id": id, "status": status.rawValue])
    }

    nonisolated func memoryGatewayMarkPendingInboxApplied() -> Int {
        store?.markPendingInboxApplied() ?? 0
    }

    nonisolated func memoryGatewayListRuns(limit: Int) -> [AIMemoryRunRecord] {
        AIMemoryAgentRunner.loadRecentRuns(limit: limit)
    }

    nonisolated func memoryGatewayLint() -> AIMemoryLintReport? {
        let cfg = configBox.get()
        guard let store, AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else { return nil }
        return store.runLint(vaultURL: URL(fileURLWithPath: cfg.vaultPath, isDirectory: true), hotMaxLines: cfg.hotMaxLines)
    }

    nonisolated func memoryGatewayPrepareDaily(sinceCursorMs: Int64?, days: Int?, limit: Int) -> AIMemoryDailyBundle? {
        let cfg = configBox.get()
        guard let store, AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else { return nil }
        let url = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        _ = try? store.reindexVault(vaultURL: url, forceFull: false)
        return store.buildDailyBundle(
            vaultURL: url,
            config: cfg,
            sessionStore: sessionStoreProvider(),
            sinceCursorMs: sinceCursorMs,
            days: days,
            maxSessions: limit
        )
    }

    nonisolated func memoryGatewayPrepareWeekly(days: Int) -> AIMemoryWeeklyBundle? {
        let cfg = configBox.get()
        guard let store, AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else { return nil }
        let url = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        _ = try? store.reindexVault(vaultURL: url, forceFull: false)
        return store.buildWeeklyBundle(vaultURL: url, config: cfg, days: days)
    }

    nonisolated func memoryGatewayVerify() -> AIMemoryVerifyReport? {
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else { return nil }
        return AIMemoryVaultEngine.verifyVault(vaultURL: URL(fileURLWithPath: cfg.vaultPath, isDirectory: true), hotMaxLines: cfg.hotMaxLines)
    }

    nonisolated func memoryGatewayDiff() -> AIMemoryDiffReport? {
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else { return nil }
        return AIMemoryVaultEngine.buildDiffReport(vaultURL: URL(fileURLWithPath: cfg.vaultPath, isDirectory: true), hotMaxLines: cfg.hotMaxLines)
    }

    nonisolated func memoryGatewayCommitDaily(body: Data) -> Result<[String: Any], NSError> {
        let cfg = configBox.get()
        guard let store, AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else {
            return .failure(NSError(domain: "AIMemory", code: 404, userInfo: [NSLocalizedDescriptionKey: "Vault directory not found"]))
        }
        let obj = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        let msg = (obj["message"] as? String) ?? ""
        let push = (obj["push"] as? Bool) ?? false
        let markApplied = (obj["mark_inbox_applied"] as? Bool) ?? false
        let cursor = obj["cursor_ms"] as? Int64
        let url = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        switch AIMemoryVaultEngine.commitChanges(vaultURL: url, message: msg, hotMaxLines: cfg.hotMaxLines, push: push) {
        case .success(let summary):
            store.setLastDailyCursorMs(cursor ?? Int64(Date().timeIntervalSince1970 * 1000))
            let applied = markApplied ? store.markPendingInboxApplied() : 0
            return .success(["ok": true, "summary": summary, "applied_inbox": applied])
        case .failure(let err):
            return .failure(err)
        }
    }
}
