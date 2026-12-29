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
    @Published var toast: AIMemoryToast? = nil

    private let configBox: Locked<AIMemoryConfig>
    private let store: AIMemoryStore?
    private let runner = AIMemoryAgentRunner()
    private var toastClearTask: Task<Void, Never>?
    private var started = false
    private let sessionStoreProvider: @Sendable () -> AISessionStore?

    var onConfigMutated: ((AIMemoryConfig) -> Void)?
    var currentConfig: AIMemoryConfig { configBox.get() }
    var databaseURL: URL { store?.databaseURL ?? AIMemoryConfigStore.defaultDatabaseURL }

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

        let vaultChanged = previous.vaultPath != normalized.vaultPath
        let limitChanged = previous.hotMaxLines != normalized.hotMaxLines
        if vaultChanged {
            selectedNote = nil
            selectedNoteLinks = nil
            Task { [weak self] in
                await self?.reindex(forceFull: true, quiet: true)
            }
        } else if limitChanged {
            Task { [weak self] in
                await self?.refreshAll()
            }
        }
    }

    func refreshInstallStatus() {
        cliInstalled = AIMemorySkillInstaller.isCLIInstalled()
        skillInstalled = AIMemorySkillInstaller.isSkillInstalled()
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

        let payload = await Task.detached(priority: .utility) { () -> (AIMemoryStatusSummary?, AIMemoryLintReport?, [AIMemoryInboxItem]) in
            guard let store else { return (nil, nil, []) }
            let inbox = store.listInbox(status: filter, limit: 200)
            let exists = AIMemoryVaultEngine.vaultExists(cfg.vaultPath)
            var isGit = false
            var lint: AIMemoryLintReport? = nil
            var dirtyCount = 0
            if exists {
                let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
                isGit = AIMemoryVaultEngine.isGitRepository(vaultURL: vaultURL)
                lint = store.runLint(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines)
                if isGit {
                    dirtyCount = AIMemoryVaultEngine.verifyVault(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines).changedFiles.count
                }
            }
            let summary = AIMemoryStatusSummary(
                ok: true,
                enabled: cfg.enabled,
                vaultPath: cfg.vaultPath,
                vaultExists: exists,
                isGitRepo: isGit,
                totalNotes: store.totalNoteCount(),
                countsByLayer: store.countsByLayer(),
                pendingInboxCount: store.pendingInboxCount(),
                undistilledSessionCount: store.countUndistilledSessions(sessionStore: provider()),
                lastDailyCursorMs: store.lastDailyCursorMs(),
                lastIndexedAtMs: store.lastIndexedAtMs(),
                lintHealth: lint?.healthLevel ?? "ok",
                lintIssueCount: lint?.issues.count ?? 0,
                hotLineCount: lint?.hotLineCount ?? 0,
                hotMaxLines: cfg.hotMaxLines,
                gitDirtyCount: dirtyCount
            )
            return (summary, lint, inbox)
        }.value

        status = payload.0
        lintReport = payload.1
        inboxItems = payload.2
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

    func proposeItem(kind: AIMemoryProposalKind, title: String, content: String, why: String, project: String = "", sessionGlobalID: String = "") async -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty && !c.isEmpty, let store else {
            showToast(L("请填写标题与内容"), symbol: "exclamationmark.triangle", isError: true)
            return false
        }
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            (try? store.propose(kind: kind.rawValue, title: t, content: c, why: why, project: project, sessionGlobalID: sessionGlobalID)) != nil
        }.value
        if ok {
            await refreshStatusAndInbox()
            showToast(L("已加入待编译收件箱"))
        } else {
            showToast(L("写入收件箱失败"), symbol: "xmark.octagon", isError: true)
        }
        return ok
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
        let res = await Task.detached(priority: .userInitiated) { () -> Result<(String, Int), NSError> in
            switch AIMemoryVaultEngine.commitChanges(vaultURL: vaultURL, message: message, hotMaxLines: cfg.hotMaxLines, push: push) {
            case .success(let summary):
                store.setLastDailyCursorMs(Int64(Date().timeIntervalSince1970 * 1000))
                let applied = markInboxApplied ? store.markPendingInboxApplied() : 0
                return .success((summary, applied))
            case .failure(let err):
                return .failure(err)
            }
        }.value

        switch res {
        case .success(let (_, applied)):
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
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let provider = self.sessionStoreProvider
        let runner = self.runner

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
            return runner.run(config: cfg, weekly: weekly, vaultURL: vaultURL, bundleMarkdown: bundleMarkdown) { chunk in
                Task { @MainActor in
                    let ctrl = AIMemoryController.shared
                    ctrl.runnerLog += chunk
                    if ctrl.runnerLog.count > 120_000 {
                        ctrl.runnerLog = String(ctrl.runnerLog.suffix(100_000))
                    }
                }
            }
        }.value

        isRunningAgent = false
        lastRunnerExitCode = exitCode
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
        do {
            let item = try store.propose(kind: kind, title: title, content: content, why: why, project: project, sessionGlobalID: session, tags: tags)
            return .success(item)
        } catch {
            return .failure(error as NSError)
        }
    }

    nonisolated func memoryGatewayListInbox(status: String, limit: Int) -> [AIMemoryInboxItem] {
        store?.listInbox(status: status, limit: limit) ?? []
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
