// SPDX-License-Identifier: MIT

import AppKit
import Combine
import Foundation

enum AIWikiSkillOperation: Equatable, Sendable {
    case discovering
    case syncing
    case importing
}

enum AIIntegrationInstallTarget: Equatable, Sendable {
    case all
    case sessionSkill
}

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
    @Published var multiHopEnabled: Bool = false
    @Published var lastSearchActivatedTerms: [String] = []
    @Published var searchResults: [AIMemoryNoteRecord] = []
    @Published var loadedSearchLayer: String = ""
    @Published var searchRevision: UInt64 = 0
    @Published var selectedNote: AIMemoryNoteRecord? = nil
    @Published var selectedNoteLinks: AIMemoryLinksResponse? = nil
    @Published var isIndexing: Bool = false
    @Published var isSearchingNotes: Bool = false
    @Published var isLoadingNote: Bool = false
    @Published var isLinting: Bool = false
    @Published var isLoadingCalendar: Bool = false
    @Published var isRefreshingDiff: Bool = false
    @Published var isCommitting: Bool = false
    @Published var isPushingCommit: Bool = false
    @Published var lastCommittedHash: String = ""
    @Published var isDiscardingChanges: Bool = false
    @Published var isRunningAgent: Bool = false
    @Published var activeAgentTask: AIMemoryAgentTaskKind? = nil
    @Published var lastAgentTask: AIMemoryAgentTaskKind? = nil
    @Published var isTestingACP: Bool = false
    @Published var acpTestResult: String? = nil
    @Published var runnerCatalog: AIMemoryRunnerCatalog? = nil
    @Published var isLoadingRunnerCatalog: Bool = false
    @Published var runnerLog: String = ""
    @Published var lastRunnerExitCode: Int32? = nil
    @Published var lastRunSucceeded: Bool = false
    @Published var lastRunErrorSummary: String = ""
    @Published var cliInstalled: Bool = false
    @Published var skillInstalled: Bool = false
    @Published var skillOverviews: [AISkillInstallOverview] = []
    @Published var cliStatuses: [AICLIInstallStatus] = []
    @Published var wikiSkillStatus: AIWikiSkillStatus = .empty()
    @Published var discoveredRepoSkills: [AIWikiSkillSummary] = []
    @Published var wikiSkillOperation: AIWikiSkillOperation? = nil
    var isSyncingWikiSkill: Bool { wikiSkillOperation != nil }
    @Published var installingIntegrationTarget: AIIntegrationInstallTarget? = nil
    var isInstallingIntegrations: Bool { installingIntegrationTarget != nil }
    @Published var sessionMemoryLinks: [String: AISessionMemoryLink] = [:]
    private var hasDistilledTrackingCache: Bool = false
    @Published var recentRuns: [AIMemoryRunRecord] = []
    @Published var recentActivity: [AIMemoryActivityItem] = []
    @Published var contextPreview: AIMemoryContextResponse? = nil
    @Published var contextProject: String = ""
    @Published var calendarMonth: AIMemoryCalendarMonthSummary? = nil
    @Published var displayedCalendarYear: Int
    @Published var displayedCalendarMonth: Int
    @Published var selectedCalendarDate: String? = nil
    @Published var selectedDayEntries: [AIMemoryCalendarDaySessionItem] = []
    @Published var recentBacklogDays: [AIMemoryCalendarDaySummary] = []
    @Published var weeklySummaries: [AIMemoryWeeklySummary] = []
    @Published var selectedWeekKey: String? = nil
    @Published var backfillQueue: AIMemoryBackfillQueueState = AIMemoryBackfillQueueState()
    @Published var activeDistillTargetDate: String? = nil
    @Published var awaitingCommitTargetDate: String? = nil
    @Published var awaitingCommitTargetWeek: String? = nil
    @Published var toast: AIMemoryToast? = nil

    private struct PendingDistillCommitContext: Sendable {
        var runID: String
        var targetDate: String?
        var sessionSnapshots: [(globalID: String, updatedAtMs: Int64)]
        var scopedInboxIDs: [String]?
    }

    private let configBox: Locked<AIMemoryConfig>
    private let store: AIMemoryStore?
    private let runner = AIMemoryAgentRunner()
    private let activeBatchRunners = Locked<[String: AIMemoryAgentRunner]>([:])
    private var toastClearTask: Task<Void, Never>?
    private var schedulerTask: Task<Void, Never>?
    private var batchBackfillTask: Task<Void, Never>?
    private var catalogFetchTask: Task<Void, Never>?
    private var runnerCatalogCache: [String: AIMemoryRunnerCatalog] = [:]
    private var lastAwaitingCommitRunID: String? = nil
    private var pendingCommitContext: PendingDistillCommitContext? = nil
    private var searchRequestToken: UInt64 = 0
    private var noteSelectionToken: UInt64 = 0
    private var indexingTaskCount: Int = 0
    private var calendarRequestToken: UInt64 = 0
    private var dayEntriesRequestToken: UInt64 = 0
    private var calendarTask: Task<Void, Never>?
    private var dayEntriesTask: Task<Void, Never>?
    private var calendarMonthCache: [String: AIMemoryCalendarMonthSummary] = [:]
    private var diffRequestToken: UInt64 = 0
    private var pendingSelectionPath: String? = nil
    private var started = false
    private let sessionStoreProvider: @Sendable () -> AISessionStore?
    nonisolated private static let sharedDefaultSessionStoreCache = Locked<(path: String, store: AISessionStore)?>(nil)

    private func resolveSessionStoreProvider() -> @Sendable () -> AISessionStore? {
        return self.sessionStoreProvider
    }

    private func calendarCacheKey(year: Int, month: Int) -> String {
        "\(year)-\(month)"
    }

    var onConfigMutated: ((AIMemoryConfig) -> Void)?
    var currentConfig: AIMemoryConfig { configBox.get() }
    var databaseURL: URL { store?.databaseURL ?? AIMemoryConfigStore.defaultDatabaseURL }
    var appCLIVersion: String { AppVersion.current }

    nonisolated static func todayDateKey() -> String {
        AIMemoryStore.localDateKey(from: Date())
    }

    nonisolated static func currentWeekKey() -> String {
        AIMemoryStore.isoWeekKey(from: Date())
    }

    func selectWeek(_ weekKey: String?) {
        selectedWeekKey = weekKey
    }

    init(
        config: AIMemoryConfig = AIMemoryConfigStore.load(),
        databaseURL: URL = AIMemoryConfigStore.defaultDatabaseURL,
        sessionStoreProvider: @escaping @Sendable () -> AISessionStore? = {
            let url = AISessionConfigStore.defaultDatabaseURL
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let path = url.standardizedFileURL.path
            if let cached = AIMemoryController.sharedDefaultSessionStoreCache.get(),
               cached.path == path {
                return cached.store
            }
            guard let opened = try? AISessionStore(databaseURL: url) else { return nil }
            AIMemoryController.sharedDefaultSessionStoreCache.set((path: path, store: opened))
            return opened
        }
    ) {
        let nowComps = Calendar.current.dateComponents([.year, .month], from: Date())
        self.displayedCalendarYear = nowComps.year ?? 2026
        self.displayedCalendarMonth = nowComps.month ?? 1
        let normalizedConfig = config.normalized()
        self.configBox = Locked(normalizedConfig)
        self.multiHopEnabled = normalizedConfig.defaultSearchHops >= 2
        let openedStore = try? AIMemoryStore(databaseURL: databaseURL)
        openedStore?.setSearchConfig(normalizedConfig)
        self.store = openedStore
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
        objectWillChange.send()
        configBox.set(normalized)
        store?.setSearchConfig(normalized)
        if previous.defaultSearchHops != normalized.defaultSearchHops {
            multiHopEnabled = normalized.defaultSearchHops >= 2
        }
        AIMemoryConfigStore.save(normalized)
        if started {
            updateScheduler(config: normalized)
        }

        let vaultChanged = previous.vaultPath != normalized.vaultPath
        let limitChanged = previous.hotMaxLines != normalized.hotMaxLines
        let skillChanged = vaultChanged
            || previous.wikiSkillSource != normalized.wikiSkillSource
            || previous.wikiSkillName != normalized.wikiSkillName
            || previous.wikiSkillCustomPath != normalized.wikiSkillCustomPath
        if skillChanged {
            refreshWikiSkillStatus(config: normalized)
        }
        if previous.agentRunnerPreset != normalized.agentRunnerPreset
            || previous.agentRunnerTransport != normalized.agentRunnerTransport
            || previous.customACPCommand != normalized.customACPCommand {
            if acpTestResult != nil {
                acpTestResult = nil
            }
        }
        if previous.catalogCacheKey != normalized.catalogCacheKey {
            if started && normalized.enabled {
                runnerCatalog = runnerCatalogCache[normalized.catalogCacheKey]
                refreshRunnerCatalog(force: false)
            }
        } else if started && normalized.enabled && normalized.agentRunnerTransport == .acp && previous.agentModel != normalized.agentModel {
            refreshRunnerCatalog(force: true)
        }
        if vaultChanged {
            searchResults = []
            loadedSearchLayer = ""
            pendingSelectionPath = nil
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

    nonisolated static func scheduledRunMatch(
        for date: Date,
        config: AIMemoryConfig,
        calendar: Calendar = .current
    ) -> (weekly: Bool, metaKey: String, dedupValue: String)? {
        guard config.enabled && config.scheduledDistillEnabled && config.deviceRole == .primary else {
            return nil
        }
        let comps = calendar.dateComponents(
            [.yearForWeekOfYear, .weekOfYear, .weekday, .year, .month, .day, .hour, .minute],
            from: date
        )
        guard let hour = comps.hour, let minute = comps.minute, let weekday = comps.weekday else {
            return nil
        }
        let nowMinutes = hour * 60 + minute
        let weeklyTarget = config.weeklyDistillHour * 60 + config.weeklyDistillMinute
        if weekday == config.weeklyDistillWeekday && nowMinutes >= weeklyTarget && nowMinutes <= min(1439, weeklyTarget + 5) {
            let weekKey = "\(comps.yearForWeekOfYear ?? 0)-W\(comps.weekOfYear ?? 0)"
            return (weekly: true, metaKey: "last_auto_weekly_key", dedupValue: weekKey)
        }
        let dailyTarget = config.dailyDistillHour * 60 + config.dailyDistillMinute
        if nowMinutes >= dailyTarget && nowMinutes <= min(1439, dailyTarget + 5) {
            let dayKey = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
            return (weekly: false, metaKey: "last_auto_daily_date", dedupValue: dayKey)
        }
        return nil
    }

    private func checkScheduledDistillation() async {
        let cfg = configBox.get()
        guard !isRunningAgent, let store else { return }
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else { return }

        guard let match = Self.scheduledRunMatch(for: Date(), config: cfg) else { return }
        guard store.getMeta(match.metaKey) != match.dedupValue else { return }
        store.setMeta(match.metaKey, value: match.dedupValue)
        await runAgentDistillation(weekly: match.weekly)
    }

    func refreshInstallStatus() {
        cliInstalled = AIMemorySkillInstaller.isCLIInstalled()
        skillOverviews = AIMemorySkillInstaller.allSkillOverviews()
        cliStatuses = AIMemorySkillInstaller.cliStatuses()
        refreshWikiSkillStatus()
    }

    func refreshWikiSkillStatus(config overrideConfig: AIMemoryConfig? = nil) {
        let cfg = (overrideConfig ?? configBox.get()).normalized()
        let vaultURL = AIMemoryVaultEngine.vaultExists(cfg.vaultPath)
            ? URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
            : nil
        let status = AIMemorySkillInstaller.wikiSkillStatus(vaultURL: vaultURL, config: cfg)
        wikiSkillStatus = status
        skillInstalled = status.installed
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
        if cursor > 0 && !hasDistilledTrackingCache && session.updatedAtMs <= cursor {
            return AISessionMemoryLink(status: .distilled, inboxItemIDs: [], linkedNotePaths: [], linkedNoteTitles: [])
        }
        return .emptyPending
    }

    func refreshSessionMemoryLinks(sessions: [CanonicalSession]? = nil) async {
        guard let store else { return }
        let provider = self.sessionStoreProvider
        let cursor = status?.lastDailyCursorMs
        let result = await Task.detached(priority: .utility) { () -> ([String: AISessionMemoryLink], Bool) in
            let targets: [CanonicalSession]
            if let sessions {
                targets = sessions
            } else if let sStore = provider() {
                targets = sStore.querySessions(AISessionQueryFilter(limit: 500, includeTurns: false))
            } else {
                targets = []
            }
            let links = store.sessionMemoryLinks(for: targets, lastDailyCursorMs: cursor)
            let hasTracking = store.hasDistilledSessionTracking()
            return (links, hasTracking)
        }.value
        hasDistilledTrackingCache = result.1
        sessionMemoryLinks = result.0
    }

    func refreshCalendarAndBacklog() async {
        guard let store else { return }
        calendarTask?.cancel()
        calendarTask = nil
        dayEntriesTask?.cancel()
        dayEntriesTask = nil
        calendarRequestToken &+= 1
        dayEntriesRequestToken &+= 1
        let token = calendarRequestToken
        isLoadingCalendar = true
        defer {
            if calendarRequestToken == token {
                isLoadingCalendar = false
            }
        }
        let cfg = configBox.get()
        let year = displayedCalendarYear
        let month = displayedCalendarMonth
        let activeDate = selectedCalendarDate ?? Self.todayDateKey()
        let provider = resolveSessionStoreProvider()

        let payload = await Task.detached(priority: .userInitiated) { () -> (
            monthSummary: AIMemoryCalendarMonthSummary,
            backlog: [AIMemoryCalendarDaySummary],
            dayEntries: [AIMemoryCalendarDaySessionItem],
            weeks: [AIMemoryWeeklySummary]
        ) in
            let vaultURL = AIMemoryVaultEngine.vaultExists(cfg.vaultPath)
                ? URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
                : nil
            let sStore = provider()
            let monthSummary = store.buildCalendarMonth(
                year: year,
                month: month,
                vaultURL: vaultURL,
                config: cfg,
                sessionStore: sStore
            )
            let backlog = store.recentBacklogDays(
                days: 30,
                vaultURL: vaultURL,
                config: cfg,
                sessionStore: sStore
            )
            let dayEntries = store.calendarEntriesForDate(activeDate, sessionStore: sStore)
            let weeks = store.buildWeeklySummaries(
                weeks: 12,
                vaultURL: vaultURL,
                config: cfg,
                sessionStore: sStore
            )
            return (monthSummary, backlog, dayEntries, weeks)
        }.value

        guard calendarRequestToken == token, !Task.isCancelled else { return }
        calendarMonthCache = [calendarCacheKey(year: year, month: month): payload.monthSummary]
        calendarMonth = payload.monthSummary
        recentBacklogDays = payload.backlog
        selectedDayEntries = payload.dayEntries
        weeklySummaries = payload.weeks
    }

    private func refreshCalendarMonthOnly() {
        guard let store else { return }
        calendarTask?.cancel()
        dayEntriesTask?.cancel()
        dayEntriesTask = nil
        calendarRequestToken &+= 1
        dayEntriesRequestToken &+= 1
        let token = calendarRequestToken

        let cfg = configBox.get()
        let year = displayedCalendarYear
        let month = displayedCalendarMonth
        let activeDate = selectedCalendarDate ?? Self.todayDateKey()
        let cacheKey = calendarCacheKey(year: year, month: month)
        if let cached = calendarMonthCache[cacheKey] {
            calendarMonth = cached
        }
        isLoadingCalendar = true
        let provider = resolveSessionStoreProvider()

        calendarTask = Task { [weak self] in
            let payload = await Task.detached(priority: .userInitiated) { () -> (
                monthSummary: AIMemoryCalendarMonthSummary,
                dayEntries: [AIMemoryCalendarDaySessionItem]
            ) in
                let vaultURL = AIMemoryVaultEngine.vaultExists(cfg.vaultPath)
                    ? URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
                    : nil
                let sStore = provider()
                let monthSummary = store.buildCalendarMonth(
                    year: year,
                    month: month,
                    vaultURL: vaultURL,
                    config: cfg,
                    sessionStore: sStore
                )
                let dayEntries = store.calendarEntriesForDate(activeDate, sessionStore: sStore)
                return (monthSummary, dayEntries)
            }.value

            guard let self, self.calendarRequestToken == token, !Task.isCancelled else { return }
            self.calendarMonthCache[cacheKey] = payload.monthSummary
            self.calendarMonth = payload.monthSummary
            self.selectedDayEntries = payload.dayEntries
            self.isLoadingCalendar = false
        }
    }

    private func refreshSelectedDayEntriesOnly(for dateKey: String) {
        guard let store else { return }
        dayEntriesTask?.cancel()
        dayEntriesRequestToken &+= 1
        let token = dayEntriesRequestToken
        let provider = resolveSessionStoreProvider()

        dayEntriesTask = Task { [weak self] in
            let entries = await Task.detached(priority: .userInitiated) {
                store.calendarEntriesForDate(dateKey, sessionStore: provider())
            }.value
            guard let self, self.dayEntriesRequestToken == token, !Task.isCancelled else { return }
            self.selectedDayEntries = entries
        }
    }

    func shiftCalendarMonth(by delta: Int) {
        var comps = DateComponents()
        comps.year = displayedCalendarYear
        comps.month = displayedCalendarMonth
        comps.day = 1
        let cal = Calendar.current
        guard let base = cal.date(from: comps),
              let target = cal.date(byAdding: .month, value: delta, to: base) else { return }
        let next = cal.dateComponents([.year, .month], from: target)
        displayedCalendarYear = next.year ?? displayedCalendarYear
        displayedCalendarMonth = next.month ?? displayedCalendarMonth
        refreshCalendarMonthOnly()
    }

    func jumpCalendarToToday() {
        let now = Date()
        let comps = Calendar.current.dateComponents([.year, .month], from: now)
        let targetYear = comps.year ?? displayedCalendarYear
        let targetMonth = comps.month ?? displayedCalendarMonth
        let monthChanged = (targetYear != displayedCalendarYear || targetMonth != displayedCalendarMonth)
        let todayKey = AIMemoryStore.localDateKey(from: now)
        displayedCalendarYear = targetYear
        displayedCalendarMonth = targetMonth
        selectedCalendarDate = todayKey
        if monthChanged || calendarMonth?.year != targetYear || calendarMonth?.month != targetMonth {
            refreshCalendarMonthOnly()
        } else {
            refreshSelectedDayEntriesOnly(for: todayKey)
        }
    }

    func selectCalendarDate(_ dateKey: String?) {
        let previousYear = displayedCalendarYear
        let previousMonth = displayedCalendarMonth
        selectedCalendarDate = dateKey
        var monthChanged = false
        if let dateKey {
            let parts = dateKey.split(separator: "-")
            if parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]) {
                displayedCalendarYear = year
                displayedCalendarMonth = month
                monthChanged = (year != previousYear || month != previousMonth)
            }
        }
        if monthChanged {
            refreshCalendarMonthOnly()
        } else {
            let targetKey = dateKey ?? Self.todayDateKey()
            refreshSelectedDayEntriesOnly(for: targetKey)
        }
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
        indexingTaskCount += 1
        isIndexing = true
        defer {
            indexingTaskCount = max(0, indexingTaskCount - 1)
            isIndexing = indexingTaskCount > 0
        }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let result = await Task.detached(priority: .utility) { () -> Result<(indexed: Int, removed: Int, total: Int), Error> in
            do {
                let res = try store.reindexVault(vaultURL: vaultURL, forceFull: forceFull)
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value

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
            hasTracking: Bool,
            runs: [AIMemoryRunRecord],
            activity: [AIMemoryActivityItem]
        ) in
            guard let store else { return (nil, nil, [], [:], false, [], []) }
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
            let hasTracking = store.hasDistilledSessionTracking()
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
            return (summary, lint, inbox, links, hasTracking, runs, activity)
        }.value

        status = payload.summary
        lintReport = payload.lint
        inboxItems = payload.inbox
        hasDistilledTrackingCache = payload.hasTracking
        sessionMemoryLinks = payload.links
        recentRuns = payload.runs
        recentActivity = payload.activity
        await refreshCalendarAndBacklog()
    }

    func runLint() async {
        guard !isLinting else { return }
        isLinting = true
        defer { isLinting = false }
        await refreshStatusAndInbox()
        if let lint = lintReport {
            showToast(L("体检完成 · 发现 %ld 项", lint.issues.count), symbol: "stethoscope")
        }
    }

    // MARK: - Search & Navigation

    func beginNoteSelection(path: String) {
        noteSelectionToken &+= 1
        pendingSelectionPath = path
    }

    func runSearch() async {
        guard let store else { return }
        searchRequestToken &+= 1
        let mySearchToken = searchRequestToken
        isSearchingNotes = true
        defer {
            if mySearchToken == searchRequestToken {
                isSearchingNotes = false
            }
        }
        let selectionTokenBefore = noteSelectionToken
        let q = searchQuery
        let requestedLayer = selectedLayer
        let layer = requestedLayer == "all" ? nil : requestedLayer
        let useMultiHop = multiHopEnabled && !q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hops = useMultiHop ? 2 : 1
        let res = await Task.detached(priority: .userInitiated) {
            store.searchNotes(query: q, layer: layer, limit: 200, hops: hops, mode: "notes")
        }.value
        guard mySearchToken == searchRequestToken else { return }
        searchResults = res.items
        lastSearchActivatedTerms = res.activatedTerms ?? []
        loadedSearchLayer = requestedLayer
        searchRevision &+= 1
        if selectedNote == nil && pendingSelectionPath == nil && noteSelectionToken == selectionTokenBefore,
           let first = res.items.first {
            await selectNote(path: first.path)
        }
    }

    @discardableResult
    func selectNote(path: String) async -> AIMemoryNoteRecord? {
        guard let store else { return nil }
        noteSelectionToken &+= 1
        let myToken = noteSelectionToken
        pendingSelectionPath = path
        isLoadingNote = true
        defer {
            if myToken == noteSelectionToken {
                isLoadingNote = false
            }
        }
        let result = await Task.detached(priority: .userInitiated) { () -> (AIMemoryNoteRecord?, AIMemoryLinksResponse?) in
            let note = store.getNote(ref: path, maxChars: 60_000)
            let links = note.flatMap { store.getLinks(ref: $0.path) }
            return (note, links)
        }.value
        guard myToken == noteSelectionToken else { return selectedNote }
        pendingSelectionPath = nil
        selectedNote = result.0
        selectedNoteLinks = result.1
        return result.0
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
        diffRequestToken &+= 1
        let token = diffRequestToken
        isRefreshingDiff = true
        defer {
            if diffRequestToken == token {
                isRefreshingDiff = false
            }
        }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let report = await Task.detached(priority: .utility) {
            AIMemoryVaultEngine.buildDiffReport(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines)
        }.value
        diffReport = report
    }

    @discardableResult
    func commitDaily(message: String, push: Bool, markInboxApplied: Bool = true) async -> Bool {
        guard !isCommitting && !isDiscardingChanges && !isRunningAgent else { return false }
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath), let store else { return false }
        isCommitting = true
        isPushingCommit = push
        defer {
            isCommitting = false
            isPushingCommit = false
        }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let pendingRunID = lastAwaitingCommitRunID
        let commitCtx = pendingCommitContext
        let isWeeklyCommit = (awaitingCommitTargetWeek != nil || lastAgentTask == .weekly)
        let res = await Task.detached(priority: .userInitiated) { () -> Result<(String, Int, String), NSError> in
            switch AIMemoryVaultEngine.commitChanges(vaultURL: vaultURL, message: message, hotMaxLines: cfg.hotMaxLines, push: push) {
            case .success(let summary):
                let applied: Int
                if let ctx = commitCtx {
                    let targetDate = ctx.targetDate ?? Self.todayDateKey()
                    if !ctx.sessionSnapshots.isEmpty {
                        store.recordDistilledSessions(ctx.sessionSnapshots, targetDate: targetDate, runID: ctx.runID)
                        let maxSessionTs = ctx.sessionSnapshots.map(\.updatedAtMs).max() ?? 0
                        store.setLastDailyCursorMs(max(store.lastDailyCursorMs(), maxSessionTs))
                    } else if ctx.targetDate == nil {
                        store.setLastDailyCursorMs(max(store.lastDailyCursorMs(), Int64(Date().timeIntervalSince1970 * 1000)))
                    }
                    if markInboxApplied {
                        if let scopedIDs = ctx.scopedInboxIDs {
                            applied = store.markInboxApplied(ids: scopedIDs)
                        } else {
                            applied = store.markPendingInboxApplied()
                        }
                    } else {
                        applied = 0
                    }
                } else {
                    if isWeeklyCommit {
                        store.setLastWeeklyCursorMs(Int64(Date().timeIntervalSince1970 * 1000))
                    } else {
                        store.setLastDailyCursorMs(max(store.lastDailyCursorMs(), Int64(Date().timeIntervalSince1970 * 1000)))
                    }
                    applied = markInboxApplied ? store.markPendingInboxApplied() : 0
                }
                if isWeeklyCommit {
                    store.setLastWeeklyCursorMs(Int64(Date().timeIntervalSince1970 * 1000))
                }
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
        case .success(let (_, applied, commitHash)):
            lastCommittedHash = commitHash.isEmpty ? "HEAD" : commitHash
            lastAwaitingCommitRunID = nil
            pendingCommitContext = nil
            awaitingCommitTargetDate = nil
            awaitingCommitTargetWeek = nil
            await refreshAll()
            if applied > 0 {
                showToast(L("已提交并记录已整理会话（归档 %ld 条）", applied))
            } else {
                showToast(L("已提交并记录已整理会话"))
            }
            return true
        case .failure(let err):
            showToast(err.localizedDescription, symbol: "xmark.octagon", isError: true)
            return false
        }
    }

    func discardVaultChanges() async {
        guard !isDiscardingChanges && !isCommitting && !isRunningAgent else { return }
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else { return }
        isDiscardingChanges = true
        defer { isDiscardingChanges = false }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let res = await Task.detached(priority: .userInitiated) {
            AIMemoryVaultEngine.discardTrackedChanges(vaultURL: vaultURL)
        }.value
        switch res {
        case .success:
            lastAwaitingCommitRunID = nil
            pendingCommitContext = nil
            awaitingCommitTargetDate = nil
            awaitingCommitTargetWeek = nil
            await reindex(forceFull: false, quiet: true)
            showToast(L("已放弃未提交改动"))
        case .failure(let err):
            showToast(err.localizedDescription, symbol: "xmark.octagon", isError: true)
        }
    }

    // MARK: - External Agent Runner

    @discardableResult
    private func executeAgentTask(
        taskKind: AIMemoryAgentTaskKind,
        autoCommitAllowed: Bool,
        targetDate: String? = nil,
        buildPrompt: @escaping @Sendable (URL, AIMemoryConfig, AIMemoryStore) -> (prompt: String, extraEnv: [String: String]),
        evaluateSuccess: @escaping @MainActor (Int32, AIMemoryVerifyReport) -> (succeeded: Bool, errorSummary: String),
        onComplete: @escaping @MainActor (Int32, AIMemoryVerifyReport, AIMemoryRunRecord) async -> Void
    ) async -> (succeeded: Bool, exitCode: Int32, verify: AIMemoryVerifyReport, errorSummary: String, runID: String)? {
        guard !isRunningAgent else { return nil }
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath), let store else {
            showToast(L("请先配置有效的 Vault 目录"), symbol: "exclamationmark.triangle", isError: true)
            return nil
        }

        isRunningAgent = true
        activeAgentTask = taskKind
        lastAgentTask = taskKind
        activeDistillTargetDate = targetDate
        runnerLog = ""
        lastRunnerExitCode = nil
        lastRunSucceeded = false
        lastRunErrorSummary = ""

        let runStarted = Date()
        let runStartedMs = Int64(runStarted.timeIntervalSince1970 * 1000)
        let runID = AIMemoryAgentRunner.makeRunID(taskKind: taskKind, date: runStarted)
        let runsDir = AIMemoryConfigStore.defaultRunsDirectory
        let logURL = runsDir.appendingPathComponent("\(runID).log")
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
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
            let built = buildPrompt(vaultURL, cfg, store)
            return runner.run(
                config: cfg,
                taskKind: taskKind,
                vaultURL: vaultURL,
                prompt: built.prompt,
                extraEnv: built.extraEnv,
                onOutput: onChunk
            )
        }.value

        await reindex(forceFull: false, quiet: true)
        await refreshDiffAndVerify()

        let finishedMs = Int64(Date().timeIntervalSince1970 * 1000)
        let durationSec = max(0, Int((finishedMs - runStartedMs) / 1000))
        let verify: AIMemoryVerifyReport
        if let freshVerify = diffReport?.verifyReport {
            verify = freshVerify
        } else {
            verify = await Task.detached(priority: .utility) {
                AIMemoryVaultEngine.verifyVault(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines)
            }.value
        }

        let eval = evaluateSuccess(exitCode, verify)
        lastRunSucceeded = eval.succeeded
        lastRunErrorSummary = eval.errorSummary

        let logText = capturedLog.get()
        try? FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        try? logText.write(to: logURL, atomically: true, encoding: .utf8)

        let record = AIMemoryRunRecord(
            id: runID,
            startedAtMs: runStartedMs,
            finishedAtMs: finishedMs,
            durationSec: durationSec,
            kind: taskKind.rawValue,
            runner: cfg.runnerRecordName,
            exitCode: exitCode,
            succeeded: eval.succeeded,
            changedFileCount: verify.changedFiles.count,
            appliedInboxCount: 0,
            commitHash: "",
            errorSummary: eval.errorSummary,
            logPath: logURL.path
        )
        try? AIMemoryAgentRunner.saveRunRecord(record, runsDirectory: runsDir)
        if autoCommitAllowed {
            lastAwaitingCommitRunID = eval.succeeded ? runID : nil
        }

        isRunningAgent = false
        activeAgentTask = nil
        activeDistillTargetDate = nil
        lastRunnerExitCode = exitCode

        if autoCommitAllowed && cfg.autoCommitOnPass && eval.succeeded && !verify.changedFiles.isEmpty {
            let label = targetDate ?? (taskKind == .weekly ? Self.currentWeekKey() : Self.todayDateKey())
            let autoMsg = taskKind == .weekly ? "weekly: distill \(label)" : "daily: distill \(label)"
            _ = await commitDaily(message: autoMsg, push: cfg.autoPushOnCommit, markInboxApplied: true)
            return (eval.succeeded, exitCode, verify, eval.errorSummary, runID)
        }

        await onComplete(exitCode, verify, record)
        return (eval.succeeded, exitCode, verify, eval.errorSummary, runID)
    }

    nonisolated private static func defaultGuardrailEval(exitCode: Int32, verify: AIMemoryVerifyReport) -> (succeeded: Bool, errorSummary: String) {
        if exitCode != 0 {
            return (false, "exit \(exitCode)")
        }
        if !verify.passed {
            return (false, verify.violations.map { "[\($0.rule)] \($0.message)" }.joined(separator: "; "))
        }
        return (true, "")
    }

    func runAgentDistillation(
        weekly: Bool,
        targetDate: String? = nil,
        targetWeek: String? = nil,
        includeAlreadyDistilled: Bool = false
    ) async {
        let provider = self.sessionStoreProvider
        let resolvedTarget: String? = weekly ? targetWeek : targetDate
        let todayKey = Self.todayDateKey()
        let capturedCtx = Locked<PendingDistillCommitContext?>(nil)

        let outcome = await executeAgentTask(
            taskKind: weekly ? .weekly : .daily,
            autoCommitAllowed: true,
            targetDate: resolvedTarget,
            buildPrompt: { vaultURL, cfg, store in
                let bundleMarkdown: String
                if weekly {
                    bundleMarkdown = store.buildWeeklyBundle(
                        vaultURL: vaultURL,
                        config: cfg,
                        days: 7,
                        targetWeek: targetWeek,
                        sessionStore: provider()
                    ).markdownBrief
                } else {
                    let bundle = store.buildDailyBundle(
                        vaultURL: vaultURL,
                        config: cfg,
                        sessionStore: provider(),
                        targetDate: resolvedTarget,
                        includeAlreadyDistilled: includeAlreadyDistilled
                    )
                    let snaps = bundle.sessions.map { (globalID: $0.globalID, updatedAtMs: $0.updatedAtMs) }
                    let scopedInbox: [String]? = (resolvedTarget != nil && resolvedTarget != todayKey)
                        ? bundle.inboxItems.map(\.id)
                        : nil
                    capturedCtx.set(PendingDistillCommitContext(
                        runID: "",
                        targetDate: resolvedTarget,
                        sessionSnapshots: snaps,
                        scopedInboxIDs: scopedInbox
                    ))
                    bundleMarkdown = bundle.markdownBrief
                }
                let activeSkill = AIMemorySkillInstaller.resolveActiveWikiSkill(vaultURL: vaultURL, config: cfg)
                let skillContent = activeSkill.map { AIMemorySkillInstaller.readSkillContent(skill: $0) } ?? ""
                let prompt = AIMemoryAgentRunner.buildPrompt(
                    weekly: weekly,
                    vaultPath: vaultURL.path,
                    bundleMarkdown: bundleMarkdown,
                    activeSkill: activeSkill,
                    skillContent: skillContent
                )
                return (
                    prompt: prompt,
                    extraEnv: [
                        "PRISM_MEMORY_SKILL_PATH": activeSkill?.absolutePath ?? "",
                        "PRISM_MEMORY_SKILL_NAME": activeSkill?.name ?? "",
                    ]
                )
            },
            evaluateSuccess: { exitCode, verify in
                Self.defaultGuardrailEval(exitCode: exitCode, verify: verify)
            },
            onComplete: { [weak self] exitCode, verify, record in
                guard let self else { return }
                if weekly {
                    self.awaitingCommitTargetWeek = targetWeek
                    self.awaitingCommitTargetDate = nil
                } else if var ctx = capturedCtx.get() {
                    ctx.runID = record.id
                    self.pendingCommitContext = ctx
                    self.awaitingCommitTargetDate = resolvedTarget
                    self.awaitingCommitTargetWeek = nil
                }
                if exitCode != 0 {
                    self.showToast(L("外部 Agent 退出（代码 %ld）", exitCode), symbol: "exclamationmark.triangle", isError: true)
                } else if !verify.passed {
                    self.showToast(L("整理结束，但有 %ld 项红线违规，请修复后再提交", verify.violations.count), symbol: "exclamationmark.triangle", isError: true)
                } else {
                    self.showToast(L("外部 Agent 整理完成，请核对变更与红线"))
                }
            }
        )
        if outcome?.succeeded == true, !weekly {
            if let ctx = capturedCtx.get(), self.pendingCommitContext != nil {
                var updated = ctx
                updated.runID = outcome?.runID ?? ""
                self.pendingCommitContext = updated
                self.awaitingCommitTargetDate = resolvedTarget
            }
        }
    }

    // MARK: - Batch Backfill Queue (Parallel Worktrees + Deterministic Merge)

    private struct BatchWorkItem: Sendable {
        var key: String
        var bundleMarkdown: String
        var sessionSnapshots: [(globalID: String, updatedAtMs: Int64)]
        var scopedInboxIDs: [String]?
        var forceIncludeDistilled: Bool
    }

    private struct BatchWorkerResult: Sendable {
        var item: BatchWorkItem
        var runID: String
        var exitCode: Int32
        var verify: AIMemoryVerifyReport
        var delta: AIMemoryVaultEngine.WorktreeDelta?
        var errorSummary: String
        var cancelled: Bool
    }

    func selectBackfillLogDate(_ dateKey: String?) {
        backfillQueue.selectedLogDate = dateKey
        if let dateKey {
            runnerLog = backfillQueue.workerLogs[dateKey] ?? ""
        } else if let firstActive = backfillQueue.activeDates.first {
            runnerLog = backfillQueue.workerLogs[firstActive] ?? ""
        } else if let firstFailed = backfillQueue.failedDates.keys.sorted().first {
            runnerLog = backfillQueue.workerLogs[firstFailed] ?? ""
        }
    }

    private func appendBackfillWorkerLog(key: String, chunk: String) {
        let cap = 40_000
        let trimTo = 32_000
        var updated = backfillQueue.workerLogs[key] ?? ""
        updated += chunk
        if updated.count > cap {
            updated = String(updated.suffix(trimTo))
        }
        backfillQueue.workerLogs[key] = updated
        if backfillQueue.selectedLogDate == key
            || (backfillQueue.selectedLogDate == nil && backfillQueue.activeDates.first == key) {
            runnerLog = updated
        }
    }

    private static func sanitizeWorktreeSegment(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return cleaned.isEmpty ? "item" : cleaned
    }

    private func commitBatchItem(
        vaultURL: URL,
        store: AIMemoryStore,
        cfg: AIMemoryConfig,
        item: BatchWorkItem,
        isWeekly: Bool,
        currentWeekKey: String,
        runID: String
    ) async -> Result<(commitHash: String, applied: Int), NSError> {
        let message = isWeekly ? "weekly: distill \(item.key)" : "daily: distill \(item.key)"
        let markInbox = isWeekly ? (item.key == currentWeekKey) : true
        return await Task.detached(priority: .userInitiated) {
            switch AIMemoryVaultEngine.commitChanges(
                vaultURL: vaultURL,
                message: message,
                hotMaxLines: cfg.hotMaxLines,
                push: false
            ) {
            case .success:
                let applied: Int
                if isWeekly {
                    store.setLastWeeklyCursorMs(Int64(Date().timeIntervalSince1970 * 1000))
                    applied = markInbox ? store.markPendingInboxApplied() : 0
                } else {
                    if !item.sessionSnapshots.isEmpty {
                        store.recordDistilledSessions(item.sessionSnapshots, targetDate: item.key, runID: runID)
                        let maxSessionTs = item.sessionSnapshots.map(\.updatedAtMs).max() ?? 0
                        store.setLastDailyCursorMs(max(store.lastDailyCursorMs(), maxSessionTs))
                    }
                    if markInbox {
                        if let scopedIDs = item.scopedInboxIDs {
                            applied = store.markInboxApplied(ids: scopedIDs)
                        } else {
                            applied = store.markPendingInboxApplied()
                        }
                    } else {
                        applied = 0
                    }
                }
                let commitHash = AIMemoryVaultEngine.headCommitFullHash(vaultURL: vaultURL)
                    .map { String($0.prefix(7)) }
                    ?? AIMemoryVaultEngine.headCommitShortHash(vaultURL: vaultURL)
                if !runID.isEmpty,
                   var run = AIMemoryAgentRunner.loadRecentRuns(limit: 80).first(where: { $0.id == runID }) {
                    run.commitHash = commitHash
                    run.appliedInboxCount = applied
                    try? AIMemoryAgentRunner.saveRunRecord(run)
                }
                return .success((commitHash: commitHash, applied: applied))
            case .failure(let err):
                return .failure(err)
            }
        }.value
    }

    func startBatchBackfill(dates: [String], pushAtEnd: Bool) {
        guard !isRunningAgent && !backfillQueue.isRunning else { return }
        let todayKey = Self.todayDateKey()
        let sortedDates = Array(Set(dates.filter { !$0.isEmpty && $0 <= todayKey })).sorted()
        guard !sortedDates.isEmpty else {
            showToast(L("没有需要补齐的日期"), symbol: "checkmark.circle")
            return
        }
        batchBackfillTask?.cancel()
        batchBackfillTask = Task { @MainActor [weak self] in
            await self?.runBatchBackfillAndWait(keys: sortedDates, isWeekly: false, pushAtEnd: pushAtEnd)
        }
    }

    func startWeeklyBatchBackfill(weeks: [String], pushAtEnd: Bool) {
        guard !isRunningAgent && !backfillQueue.isRunning else { return }
        let sortedWeeks = Array(Set(weeks.filter { !$0.isEmpty })).sorted()
        guard !sortedWeeks.isEmpty else {
            showToast(L("没有需要补齐的周"), symbol: "checkmark.circle")
            return
        }
        batchBackfillTask?.cancel()
        batchBackfillTask = Task { @MainActor [weak self] in
            await self?.runBatchBackfillAndWait(keys: sortedWeeks, isWeekly: true, pushAtEnd: pushAtEnd)
        }
    }

    func runBatchBackfillAndWait(keys: [String], isWeekly: Bool, pushAtEnd: Bool) async {
        guard !isRunningAgent && !backfillQueue.isRunning else { return }
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath), let store else {
            showToast(L("请先配置有效的 Vault 目录"), symbol: "exclamationmark.triangle", isError: true)
            return
        }

        let todayKey = Self.todayDateKey()
        let currentWeekKey = Self.currentWeekKey()
        let sortedKeys = Array(Set(keys.filter { !$0.isEmpty && (isWeekly || $0 <= todayKey) })).sorted()
        guard !sortedKeys.isEmpty else {
            showToast(isWeekly ? L("没有需要补齐的周") : L("没有需要补齐的日期"), symbol: "checkmark.circle")
            return
        }

        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let provider = self.sessionStoreProvider
        let taskKind: AIMemoryAgentTaskKind = isWeekly ? .weekly : .daily

        backfillQueue = AIMemoryBackfillQueueState(
            isRunning: true,
            isWeekly: isWeekly,
            concurrency: 1,
            dates: sortedKeys,
            currentIndex: 0,
            currentDate: sortedKeys.first,
            activeDates: [],
            completedDates: [],
            skippedDates: [],
            failedDate: nil,
            failedDates: [:],
            failureReason: "",
            pushAtEnd: pushAtEnd,
            cancelRequested: false,
            workerLogs: [:],
            selectedLogDate: sortedKeys.first
        )

        let preflight = await Task.detached(priority: .userInitiated) { () -> (isGit: Bool, headCommit: String?, dirtyCount: Int, skill: AIWikiSkillSummary?, skillContent: String) in
            let isGit = AIMemoryVaultEngine.isGitRepository(vaultURL: vaultURL)
            let dirtyCount = isGit
                ? AIMemoryVaultEngine.verifyVault(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines).changedFiles.count
                : 0
            if dirtyCount > 0 {
                return (isGit, nil, dirtyCount, nil, "")
            }
            _ = try? store.reindexVault(vaultURL: vaultURL, forceFull: false)
            let headCommit = isGit ? AIMemoryVaultEngine.headCommitFullHash(vaultURL: vaultURL) : nil
            let skill = AIMemorySkillInstaller.resolveActiveWikiSkill(vaultURL: vaultURL, config: cfg)
            let skillContent = skill.map { AIMemorySkillInstaller.readSkillContent(skill: $0) } ?? ""
            return (isGit, headCommit, 0, skill, skillContent)
        }.value

        if preflight.dirtyCount > 0 {
            backfillQueue.isRunning = false
            backfillQueue.currentDate = nil
            showToast(
                isWeekly
                    ? L("请先提交或放弃当前未提交改动，再启动逐周补齐")
                    : L("请先提交或放弃当前未提交改动，再启动逐日补齐"),
                symbol: "exclamationmark.triangle",
                isError: true
            )
            return
        }

        // Pre-build all bundles once up front; empty items go straight to skippedDates.
        let prepared = await Task.detached(priority: .userInitiated) { () -> (items: [BatchWorkItem], skipped: [String]) in
            var items: [BatchWorkItem] = []
            var skipped: [String] = []
            for key in sortedKeys {
                if isWeekly {
                    let bundle = store.buildWeeklyBundle(
                        vaultURL: vaultURL,
                        config: cfg,
                        days: 7,
                        targetWeek: key,
                        sessionStore: provider()
                    )
                    if bundle.dailyNotes.isEmpty && bundle.fallbackSessions.isEmpty && bundle.inboxItems.isEmpty {
                        skipped.append(key)
                    } else {
                        items.append(BatchWorkItem(
                            key: key,
                            bundleMarkdown: bundle.markdownBrief,
                            sessionSnapshots: [],
                            scopedInboxIDs: nil,
                            forceIncludeDistilled: false
                        ))
                    }
                } else {
                    var forceInclude = false
                    var bundle = store.buildDailyBundle(
                        vaultURL: vaultURL,
                        config: cfg,
                        sessionStore: provider(),
                        targetDate: key
                    )
                    if bundle.sessionCount == 0 && bundle.inboxItems.isEmpty && !bundle.dailyNoteExists {
                        let anyEntries = store.calendarEntriesForDate(key, sessionStore: provider())
                        if !anyEntries.isEmpty {
                            bundle = store.buildDailyBundle(
                                vaultURL: vaultURL,
                                config: cfg,
                                sessionStore: provider(),
                                targetDate: key,
                                includeAlreadyDistilled: true
                            )
                            forceInclude = true
                        }
                    }
                    if bundle.sessionCount == 0 && bundle.inboxItems.isEmpty {
                        skipped.append(key)
                    } else {
                        let snaps = bundle.sessions.map { (globalID: $0.globalID, updatedAtMs: $0.updatedAtMs) }
                        let scopedInbox: [String]? = (key != todayKey)
                            ? bundle.inboxItems.map(\.id)
                            : nil
                        items.append(BatchWorkItem(
                            key: key,
                            bundleMarkdown: bundle.markdownBrief,
                            sessionSnapshots: snaps,
                            scopedInboxIDs: scopedInbox,
                            forceIncludeDistilled: forceInclude
                        ))
                    }
                }
            }
            return (items, skipped)
        }.value

        backfillQueue.skippedDates = prepared.skipped
        let runnableItems = prepared.items

        guard !runnableItems.isEmpty else {
            backfillQueue.isRunning = false
            backfillQueue.currentDate = nil
            await refreshAll()
            showToast(isWeekly ? L("没有需要补齐的周") : L("没有需要补齐的日期"), symbol: "checkmark.circle")
            return
        }

        let canRunParallel = preflight.isGit && preflight.headCommit != nil && cfg.batchConcurrency > 1 && runnableItems.count > 1
        let effectiveConcurrency = canRunParallel
            ? min(cfg.batchConcurrency, runnableItems.count)
            : 1
        backfillQueue.concurrency = effectiveConcurrency

        let activeSkill = preflight.skill
        let skillContent = preflight.skillContent
        let runsDir = AIMemoryConfigStore.defaultRunsDirectory
        let extraEnv: [String: String] = [
            "PRISM_MEMORY_SKILL_PATH": activeSkill?.absolutePath ?? "",
            "PRISM_MEMORY_SKILL_NAME": activeSkill?.name ?? "",
        ]

        // MARK: Serial Path (concurrency == 1)
        if effectiveConcurrency == 1 {
            for (index, item) in runnableItems.enumerated() {
                if backfillQueue.cancelRequested || Task.isCancelled { break }
                backfillQueue.currentIndex = index
                backfillQueue.currentDate = item.key
                backfillQueue.activeDates = [item.key]
                backfillQueue.selectedLogDate = item.key
                if isWeekly {
                    selectedWeekKey = item.key
                } else {
                    selectedCalendarDate = item.key
                    let parts = item.key.split(separator: "-")
                    if parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]) {
                        displayedCalendarYear = y
                        displayedCalendarMonth = m
                    }
                }

                let prompt = AIMemoryAgentRunner.buildPrompt(
                    weekly: isWeekly,
                    vaultPath: vaultURL.path,
                    bundleMarkdown: item.bundleMarkdown,
                    activeSkill: activeSkill,
                    skillContent: skillContent
                )
                let outcome = await executeAgentTask(
                    taskKind: taskKind,
                    autoCommitAllowed: false,
                    targetDate: item.key,
                    buildPrompt: { _, _, _ in (prompt: prompt, extraEnv: extraEnv) },
                    evaluateSuccess: { exitCode, verify in
                        Self.defaultGuardrailEval(exitCode: exitCode, verify: verify)
                    },
                    onComplete: { _, _, _ in }
                )

                backfillQueue.workerLogs[item.key] = runnerLog
                backfillQueue.activeDates = []

                guard let outcome else {
                    if backfillQueue.cancelRequested || Task.isCancelled { break }
                    let reason = L("无法启动整理执行器")
                    backfillQueue.failedDate = item.key
                    backfillQueue.failedDates[item.key] = reason
                    backfillQueue.failureReason = reason
                    backfillQueue.isRunning = false
                    backfillQueue.currentDate = nil
                    await refreshCalendarAndBacklog()
                    return
                }

                if backfillQueue.cancelRequested || Task.isCancelled { break }

                if !outcome.succeeded {
                    let reason = outcome.errorSummary.isEmpty ? L("退出码 %ld", outcome.exitCode) : outcome.errorSummary
                    if isWeekly {
                        awaitingCommitTargetWeek = item.key
                    } else {
                        pendingCommitContext = PendingDistillCommitContext(
                            runID: outcome.runID,
                            targetDate: item.key,
                            sessionSnapshots: item.sessionSnapshots,
                            scopedInboxIDs: item.scopedInboxIDs
                        )
                        awaitingCommitTargetDate = item.key
                    }
                    lastAwaitingCommitRunID = nil
                    backfillQueue.failedDate = item.key
                    backfillQueue.failedDates[item.key] = reason
                    backfillQueue.failureReason = reason
                    backfillQueue.isRunning = false
                    backfillQueue.currentDate = nil
                    showToast(L("%@ 补齐暂停：%@", item.key, reason), symbol: "exclamationmark.triangle", isError: true)
                    await refreshCalendarAndBacklog()
                    return
                }

                if outcome.verify.changedFiles.isEmpty {
                    let reason = L("Agent 未修改任何 Vault 文件，请检查日志后决定是否重试")
                    backfillQueue.failedDate = item.key
                    backfillQueue.failedDates[item.key] = reason
                    backfillQueue.failureReason = reason
                    backfillQueue.isRunning = false
                    backfillQueue.currentDate = nil
                    showToast(L("%@ 未产生文件改动，已暂停补齐", item.key), symbol: "exclamationmark.triangle", isError: true)
                    await refreshCalendarAndBacklog()
                    return
                }

                let commitRes = await commitBatchItem(
                    vaultURL: vaultURL,
                    store: store,
                    cfg: cfg,
                    item: item,
                    isWeekly: isWeekly,
                    currentWeekKey: currentWeekKey,
                    runID: outcome.runID
                )
                switch commitRes {
                case .success:
                    backfillQueue.completedDates.append(item.key)
                    await refreshCalendarAndBacklog()
                case .failure(let err):
                    let reason = err.localizedDescription.isEmpty ? L("Git 提交失败，请检查工作区改动") : err.localizedDescription
                    backfillQueue.failedDate = item.key
                    backfillQueue.failedDates[item.key] = reason
                    backfillQueue.failureReason = reason
                    backfillQueue.isRunning = false
                    backfillQueue.currentDate = nil
                    await refreshCalendarAndBacklog()
                    return
                }
            }
        } else {
            // MARK: Parallel Worktree Path (concurrency > 1)
            guard let baseCommit = preflight.headCommit else { return }
            let latestKey = runnableItems.last?.key
            let worktreesRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("PrismKit-MemoryWorktrees/\(UUID().uuidString.prefix(8))", isDirectory: true)
            let parentWorktreesDir = worktreesRoot.deletingLastPathComponent()

            await Task.detached(priority: .utility) {
                AIMemoryVaultEngine.pruneStaleWorktrees(vaultURL: vaultURL, worktreesRoot: parentWorktreesDir)
            }.value

            isRunningAgent = true
            activeAgentTask = taskKind
            lastAgentTask = taskKind
            runnerLog = ""
            lastRunnerExitCode = nil
            lastRunSucceeded = false
            lastRunErrorSummary = ""
            backfillQueue.selectedLogDate = runnableItems.first?.key

            let activeRunnersBox = self.activeBatchRunners
            var conflictRetryItems: [BatchWorkItem] = []

            let spawnWorker: (
                _ item: BatchWorkItem,
                _ group: inout TaskGroup<BatchWorkerResult>
            ) -> Void = { [weak self] item, group in
                guard let self else { return }
                let key = item.key
                let sanitized = Self.sanitizeWorktreeSegment(key)
                let worktreeURL = worktreesRoot.appendingPathComponent(sanitized, isDirectory: true)
                let runID = AIMemoryAgentRunner.makeRunID(taskKind: taskKind, qualifier: key)
                let logURL = runsDir.appendingPathComponent("\(runID).log")
                let isLatest = (key == latestKey)

                self.backfillQueue.activeDates.append(key)
                self.backfillQueue.activeDates.sort()
                self.backfillQueue.currentDate = self.backfillQueue.activeDates.first
                if self.backfillQueue.selectedLogDate == nil {
                    self.backfillQueue.selectedLogDate = key
                }

                group.addTask(priority: .userInitiated) { [weak self] in
                    let runStarted = Date()
                    let runStartedMs = Int64(runStarted.timeIntervalSince1970 * 1000)

                    switch AIMemoryVaultEngine.createDetachedWorktree(
                        vaultURL: vaultURL,
                        worktreeURL: worktreeURL,
                        baseCommit: baseCommit
                    ) {
                    case .success:
                        break
                    case .failure(let err):
                        return BatchWorkerResult(
                            item: item,
                            runID: runID,
                            exitCode: -1,
                            verify: AIMemoryVerifyReport(
                                ok: false,
                                passed: false,
                                vaultPath: worktreeURL.path,
                                hotLineCount: 0,
                                hotMaxLines: cfg.hotMaxLines,
                                changedFiles: [],
                                violations: []
                            ),
                            delta: nil,
                            errorSummary: err.localizedDescription,
                            cancelled: false
                        )
                    }
                    defer {
                        AIMemoryVaultEngine.removeWorktree(vaultURL: vaultURL, worktreeURL: worktreeURL)
                    }

                    let workerRunner = AIMemoryAgentRunner()
                    activeRunnersBox.update { $0[key] = workerRunner }
                    defer {
                        activeRunnersBox.update { $0.removeValue(forKey: key) }
                    }

                    let rewrittenBundle = item.bundleMarkdown.replacingOccurrences(of: vaultURL.path, with: worktreeURL.path)
                    let basePrompt = AIMemoryAgentRunner.buildPrompt(
                        weekly: isWeekly,
                        vaultPath: worktreeURL.path,
                        bundleMarkdown: rewrittenBundle,
                        activeSkill: activeSkill,
                        skillContent: skillContent
                    )
                    let fullPrompt = basePrompt + AIMemoryAgentRunner.buildParallelWorkerAddendum(
                        weekly: isWeekly,
                        targetKey: key,
                        isLatestInBatch: isLatest
                    )

                    let capturedLog = Locked<String>("")
                    let onChunk: @Sendable (String) -> Void = { [weak self] chunk in
                        capturedLog.update { current in
                            current += chunk
                            if current.count > 120_000 {
                                current = String(current.suffix(100_000))
                            }
                        }
                        Task { @MainActor [weak self] in
                            self?.appendBackfillWorkerLog(key: key, chunk: chunk)
                        }
                    }

                    var workerEnv = extraEnv
                    workerEnv["PRISM_MEMORY_VAULT"] = worktreeURL.path

                    let exitCode = workerRunner.run(
                        config: cfg,
                        taskKind: taskKind,
                        vaultURL: worktreeURL,
                        prompt: fullPrompt,
                        extraEnv: workerEnv,
                        runID: runID,
                        onOutput: onChunk
                    )

                    let verify = AIMemoryVaultEngine.verifyVault(vaultURL: worktreeURL, hotMaxLines: cfg.hotMaxLines)
                    let eval = Self.defaultGuardrailEval(exitCode: exitCode, verify: verify)
                    let finishedMs = Int64(Date().timeIntervalSince1970 * 1000)
                    let durationSec = max(0, Int((finishedMs - runStartedMs) / 1000))

                    try? FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
                    try? capturedLog.get().write(to: logURL, atomically: true, encoding: .utf8)

                    let record = AIMemoryRunRecord(
                        id: runID,
                        startedAtMs: runStartedMs,
                        finishedAtMs: finishedMs,
                        durationSec: durationSec,
                        kind: taskKind.rawValue,
                        runner: cfg.runnerRecordName,
                        exitCode: exitCode,
                        succeeded: eval.succeeded && !verify.changedFiles.isEmpty,
                        changedFileCount: verify.changedFiles.count,
                        appliedInboxCount: 0,
                        commitHash: "",
                        errorSummary: eval.errorSummary,
                        logPath: logURL.path
                    )
                    try? AIMemoryAgentRunner.saveRunRecord(record, runsDirectory: runsDir)

                    let wasCancelled = await MainActor.run { [weak self] in
                        self?.backfillQueue.cancelRequested == true
                    } || Task.isCancelled

                    var delta: AIMemoryVaultEngine.WorktreeDelta? = nil
                    if !wasCancelled && eval.succeeded && !verify.changedFiles.isEmpty {
                        delta = AIMemoryVaultEngine.extractWorktreeDelta(worktreeURL: worktreeURL, baseCommit: baseCommit)
                    }

                    return BatchWorkerResult(
                        item: item,
                        runID: runID,
                        exitCode: exitCode,
                        verify: verify,
                        delta: delta,
                        errorSummary: eval.errorSummary,
                        cancelled: wasCancelled
                    )
                }
            }

            await withTaskGroup(of: BatchWorkerResult.self) { group in
                var nextIdx = 0
                var inFlight = 0

                while inFlight < effectiveConcurrency && nextIdx < runnableItems.count && !backfillQueue.cancelRequested && !Task.isCancelled {
                    spawnWorker(runnableItems[nextIdx], &group)
                    nextIdx += 1
                    inFlight += 1
                }

                for await result in group {
                    inFlight -= 1
                    let key = result.item.key
                    backfillQueue.activeDates.removeAll { $0 == key }
                    backfillQueue.currentDate = backfillQueue.activeDates.first
                    backfillQueue.currentIndex = backfillQueue.finishedCount

                    if !result.cancelled && !backfillQueue.cancelRequested && !Task.isCancelled {
                        if result.exitCode != 0 || !result.verify.passed {
                            let reason = result.errorSummary.isEmpty ? L("退出码 %ld", result.exitCode) : result.errorSummary
                            backfillQueue.failedDates[key] = reason
                        } else if result.verify.changedFiles.isEmpty {
                            backfillQueue.failedDates[key] = L("Agent 未修改任何 Vault 文件，请检查日志后决定是否重试")
                        } else if let delta = result.delta, !delta.isEmpty {
                            let allowHot = (key == latestKey)
                            let mergeRes = await Task.detached(priority: .userInitiated) {
                                AIMemoryVaultEngine.mergeWorktreeDelta(delta, into: vaultURL, allowHotUpdate: allowHot)
                            }.value

                            switch mergeRes {
                            case .merged(let appliedPaths):
                                if appliedPaths.isEmpty {
                                    // Nothing left to apply (e.g., only non-latest hot.md was modified).
                                    backfillQueue.failedDates[key] = L("未产生可合并改动，已标记待重试")
                                    conflictRetryItems.append(result.item)
                                    backfillQueue.failedDates.removeValue(forKey: key)
                                } else {
                                    let commitRes = await commitBatchItem(
                                        vaultURL: vaultURL,
                                        store: store,
                                        cfg: cfg,
                                        item: result.item,
                                        isWeekly: isWeekly,
                                        currentWeekKey: currentWeekKey,
                                        runID: result.runID
                                    )
                                    switch commitRes {
                                    case .success:
                                        backfillQueue.completedDates.append(key)
                                        appendBackfillWorkerLog(key: key, chunk: "\n[merge] Merged & committed \(key) (\(appliedPaths.count) file(s))\n")
                                    case .failure(let err):
                                        appendBackfillWorkerLog(key: key, chunk: "\n[merge] Commit failed (\(err.localizedDescription)); rolling back for serial retry.\n")
                                        _ = await Task.detached(priority: .userInitiated) {
                                            AIMemoryVaultEngine.discardTrackedChanges(vaultURL: vaultURL)
                                        }.value
                                        conflictRetryItems.append(result.item)
                                    }
                                }
                            case .conflict(let paths):
                                appendBackfillWorkerLog(key: key, chunk: "\n[merge] Conflict in \(paths.joined(separator: ", ")); queued for automatic serial retry.\n")
                                conflictRetryItems.append(result.item)
                            case .failed(let message):
                                backfillQueue.failedDates[key] = message
                            }
                        } else {
                            backfillQueue.failedDates[key] = L("Agent 未修改任何 Vault 文件，请检查日志后决定是否重试")
                        }
                    }

                    while inFlight < effectiveConcurrency && nextIdx < runnableItems.count && !backfillQueue.cancelRequested && !Task.isCancelled {
                        spawnWorker(runnableItems[nextIdx], &group)
                        nextIdx += 1
                        inFlight += 1
                    }
                }
            }

            try? FileManager.default.removeItem(at: worktreesRoot)
            await Task.detached(priority: .utility) {
                AIMemoryVaultEngine.pruneStaleWorktrees(vaultURL: vaultURL, worktreesRoot: parentWorktreesDir)
            }.value

            isRunningAgent = false
            activeAgentTask = nil

            // Automatic serial retry for any items that hit merge conflicts against sibling workers
            if !conflictRetryItems.isEmpty && !backfillQueue.cancelRequested && !Task.isCancelled {
                let orderedRetries = conflictRetryItems.sorted { $0.key < $1.key }
                for item in orderedRetries {
                    if backfillQueue.cancelRequested || Task.isCancelled { break }
                    backfillQueue.activeDates = [item.key]
                    backfillQueue.currentDate = item.key
                    backfillQueue.selectedLogDate = item.key
                    appendBackfillWorkerLog(key: item.key, chunk: "\n[retry] Re-running \(item.key) serially against latest Vault HEAD…\n")

                    let rebuilt = await Task.detached(priority: .userInitiated) { () -> String in
                        if isWeekly {
                            return store.buildWeeklyBundle(
                                vaultURL: vaultURL,
                                config: cfg,
                                days: 7,
                                targetWeek: item.key,
                                sessionStore: provider()
                            ).markdownBrief
                        }
                        return store.buildDailyBundle(
                            vaultURL: vaultURL,
                            config: cfg,
                            sessionStore: provider(),
                            targetDate: item.key,
                            includeAlreadyDistilled: item.forceIncludeDistilled
                        ).markdownBrief
                    }.value

                    let prompt = AIMemoryAgentRunner.buildPrompt(
                        weekly: isWeekly,
                        vaultPath: vaultURL.path,
                        bundleMarkdown: rebuilt,
                        activeSkill: activeSkill,
                        skillContent: skillContent
                    )
                    let outcome = await executeAgentTask(
                        taskKind: taskKind,
                        autoCommitAllowed: false,
                        targetDate: item.key,
                        buildPrompt: { _, _, _ in (prompt: prompt, extraEnv: extraEnv) },
                        evaluateSuccess: { exitCode, verify in
                            Self.defaultGuardrailEval(exitCode: exitCode, verify: verify)
                        },
                        onComplete: { _, _, _ in }
                    )
                    backfillQueue.workerLogs[item.key] = runnerLog
                    backfillQueue.activeDates = []

                    guard let outcome else {
                        if backfillQueue.cancelRequested || Task.isCancelled { break }
                        backfillQueue.failedDates[item.key] = L("无法启动整理执行器")
                        continue
                    }
                    if backfillQueue.cancelRequested || Task.isCancelled { break }

                    if !outcome.succeeded {
                        backfillQueue.failedDates[item.key] = outcome.errorSummary.isEmpty ? L("退出码 %ld", outcome.exitCode) : outcome.errorSummary
                        continue
                    }
                    if outcome.verify.changedFiles.isEmpty {
                        backfillQueue.failedDates[item.key] = L("Agent 未修改任何 Vault 文件，请检查日志后决定是否重试")
                        continue
                    }

                    let commitRes = await commitBatchItem(
                        vaultURL: vaultURL,
                        store: store,
                        cfg: cfg,
                        item: item,
                        isWeekly: isWeekly,
                        currentWeekKey: currentWeekKey,
                        runID: outcome.runID
                    )
                    switch commitRes {
                    case .success:
                        backfillQueue.completedDates.append(item.key)
                        backfillQueue.failedDates.removeValue(forKey: item.key)
                    case .failure(let err):
                        backfillQueue.failedDates[item.key] = err.localizedDescription
                        _ = await Task.detached(priority: .userInitiated) {
                            AIMemoryVaultEngine.discardTrackedChanges(vaultURL: vaultURL)
                        }.value
                    }
                }
            }
        }

        // MARK: Finalize Batch
        let wasCancelled = backfillQueue.cancelRequested || Task.isCancelled
        let completedCount = backfillQueue.completedDates.count
        let totalCount = backfillQueue.totalCount
        let sortedFailedKeys = backfillQueue.failedDates.keys.sorted()

        if !wasCancelled && pushAtEnd && completedCount > 0 {
            let pushRes = await Task.detached(priority: .userInitiated) {
                AIMemoryVaultEngine.runGit(vaultURL: vaultURL, args: ["push"])
            }.value
            if pushRes.exitCode != 0 {
                showToast(
                    isWeekly
                        ? L("本地已补齐 %ld 周，但推送远端失败", completedCount)
                        : L("本地已补齐 %ld 天，但推送远端失败", completedCount),
                    symbol: "exclamationmark.triangle",
                    isError: true
                )
            }
        }

        backfillQueue.isRunning = false
        backfillQueue.activeDates = []
        backfillQueue.currentDate = nil
        if let firstFailed = sortedFailedKeys.first {
            backfillQueue.failedDate = firstFailed
            let firstReason = backfillQueue.failedDates[firstFailed] ?? ""
            backfillQueue.failureReason = sortedFailedKeys.count > 1
                ? L("%ld 项失败（首个：%@）", sortedFailedKeys.count, firstReason)
                : firstReason
        } else {
            backfillQueue.failedDate = nil
            backfillQueue.failureReason = ""
        }

        await refreshAll()

        if wasCancelled {
            showToast(
                isWeekly
                    ? L("已停止逐周补齐 · 已完成 %ld/%ld 周", completedCount, totalCount)
                    : L("已停止逐日补齐 · 已完成 %ld/%ld 天", completedCount, totalCount),
                symbol: "stop.circle"
            )
        } else if !sortedFailedKeys.isEmpty {
            showToast(
                isWeekly
                    ? L("批量补齐完成 · 成功 %ld 周 · 失败 %ld 周", completedCount, sortedFailedKeys.count)
                    : L("批量补齐完成 · 成功 %ld 天 · 失败 %ld 天", completedCount, sortedFailedKeys.count),
                symbol: "exclamationmark.triangle",
                isError: true
            )
        } else if effectiveConcurrency > 1 {
            showToast(
                isWeekly
                    ? L("并行补齐完成（%ld 线程）· 共完成 %ld 周", effectiveConcurrency, completedCount)
                    : L("并行补齐完成（%ld 线程）· 共完成 %ld 天", effectiveConcurrency, completedCount)
            )
        } else {
            showToast(
                isWeekly
                    ? L("逐周补齐完成 · 共完成 %ld 周", completedCount)
                    : L("逐日补齐完成 · 共完成 %ld 天", completedCount)
            )
        }
    }

    func cancelBatchBackfill() {
        backfillQueue.cancelRequested = true
        cancelAgentRun()
        let active = Array(activeBatchRunners.get().values)
        for worker in active {
            worker.cancel()
        }
    }

    func resumeBatchBackfillFromFailure() {
        let remaining = backfillQueue.remainingDates
        let push = backfillQueue.pushAtEnd
        let weekly = backfillQueue.isWeekly
        guard !remaining.isEmpty else {
            clearBackfillQueueStatus()
            return
        }
        if weekly {
            startWeeklyBatchBackfill(weeks: remaining, pushAtEnd: push)
        } else {
            startBatchBackfill(dates: remaining, pushAtEnd: push)
        }
    }

    func clearBackfillQueueStatus() {
        guard !backfillQueue.isRunning else { return }
        backfillQueue = AIMemoryBackfillQueueState()
    }

    func runAgentFixBrokenLinks(issues: [AIMemoryLintIssue]? = nil, includeHotOverLimit: Bool = false) async {
        guard !isRunningAgent else { return }
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath), let store else {
            showToast(L("请先配置有效的 Vault 目录"), symbol: "exclamationmark.triangle", isError: true)
            return
        }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let cachedBroken = lintReport?.brokenLinks
        let prepared = await Task.detached(priority: .userInitiated) { () -> (issues: [AIMemoryLintIssue], hotOverLimit: (lines: Int, max: Int)?) in
            let targetIssues: [AIMemoryLintIssue]
            if let issues {
                targetIssues = issues
            } else if let cachedBroken {
                targetIssues = cachedBroken
            } else {
                targetIssues = store.runLint(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines).brokenLinks
            }
            var hotOver: (lines: Int, max: Int)? = nil
            if includeHotOverLimit {
                let hotLines = AIMemoryVaultEngine.hotLineCount(vaultURL: vaultURL)
                if hotLines > cfg.hotMaxLines {
                    hotOver = (lines: hotLines, max: cfg.hotMaxLines)
                }
            }
            return (targetIssues, hotOver)
        }.value

        guard !prepared.issues.isEmpty || prepared.hotOverLimit != nil else {
            showToast(L("当前没有需要 AI 修复的问题"), symbol: "checkmark.circle")
            return
        }

        let targetIssues = prepared.issues
        let beforeCount = targetIssues.count
        let hotOverLimit = prepared.hotOverLimit
        await executeAgentTask(
            taskKind: .fixBrokenLinks,
            autoCommitAllowed: false,
            buildPrompt: { vaultURL, _, store in
                let existingNotes = store.allNotes(includeBody: false).map { (path: $0.path, title: $0.title) }
                let prompt = AIMemoryAgentRunner.buildBrokenLinksFixPrompt(
                    vaultPath: vaultURL.path,
                    issues: targetIssues,
                    existingNotes: existingNotes,
                    hotOverLimit: hotOverLimit
                )
                return (prompt: prompt, extraEnv: [:])
            },
            evaluateSuccess: { [weak self] exitCode, verify in
                let base = Self.defaultGuardrailEval(exitCode: exitCode, verify: verify)
                guard base.succeeded else { return base }
                let remaining = self?.lintReport?.brokenLinks.count ?? 0
                if remaining > 0 {
                    return (false, "\(remaining) broken link(s) remaining")
                }
                return (true, "")
            },
            onComplete: { [weak self] exitCode, verify, _ in
                guard let self else { return }
                if exitCode != 0 {
                    self.showToast(L("AI 修复失败（代码 %ld），请查看日志", exitCode), symbol: "exclamationmark.triangle", isError: true)
                    return
                }
                let remaining = self.lintReport?.brokenLinks.count ?? 0
                if remaining == 0 && verify.passed {
                    self.showToast(L("双向链接修复完成，体检已通过"))
                } else if remaining > 0 && remaining < beforeCount {
                    self.showToast(L("已修复 %ld 处失效链接，仍有 %ld 处未解决", beforeCount - remaining, remaining), symbol: "exclamationmark.triangle")
                } else if remaining == 0 && !verify.passed {
                    self.showToast(L("红线修复未完成，仍有 %ld 项违规，请查看日志", verify.violations.count), symbol: "exclamationmark.triangle", isError: true)
                } else {
                    self.showToast(L("双向链接未修复（仍有 %ld 处失效），请查看日志", remaining), symbol: "exclamationmark.triangle", isError: true)
                }
            }
        )
    }

    func runAgentFixGuardrails(violations: [AIMemoryVerifyViolation]? = nil) async {
        guard !isRunningAgent else { return }
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else {
            showToast(L("请先配置有效的 Vault 目录"), symbol: "exclamationmark.triangle", isError: true)
            return
        }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let diff = await Task.detached(priority: .userInitiated) {
            AIMemoryVaultEngine.buildDiffReport(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines)
        }.value

        let effectiveViolations: [AIMemoryVerifyViolation]
        if let violations, !violations.isEmpty {
            effectiveViolations = violations
        } else {
            effectiveViolations = diff.verifyReport.violations
        }

        guard !effectiveViolations.isEmpty else {
            showToast(L("当前没有需要 AI 修复的问题"), symbol: "checkmark.circle")
            return
        }

        let beforeCount = effectiveViolations.count
        var report = diff.verifyReport
        report.violations = effectiveViolations
        report.passed = false
        let statusShort = diff.statusShort
        let unifiedDiff = diff.unifiedDiff

        await executeAgentTask(
            taskKind: .fixGuardrails,
            autoCommitAllowed: false,
            buildPrompt: { vaultURL, _, _ in
                let prompt = AIMemoryAgentRunner.buildGuardrailFixPrompt(
                    vaultPath: vaultURL.path,
                    verifyReport: report,
                    statusShort: statusShort,
                    diffExcerpt: unifiedDiff
                )
                return (prompt: prompt, extraEnv: [:])
            },
            evaluateSuccess: { exitCode, verify in
                Self.defaultGuardrailEval(exitCode: exitCode, verify: verify)
            },
            onComplete: { [weak self] exitCode, verify, _ in
                guard let self else { return }
                if exitCode != 0 {
                    self.showToast(L("AI 修复失败（代码 %ld），请查看日志", exitCode), symbol: "exclamationmark.triangle", isError: true)
                } else if verify.passed {
                    self.showToast(L("红线问题已修复，校验通过"))
                } else if verify.violations.count < beforeCount {
                    self.showToast(L("已修复 %ld 项红线违规，仍有 %ld 项未解决", beforeCount - verify.violations.count, verify.violations.count), symbol: "exclamationmark.triangle")
                } else {
                    self.showToast(L("红线修复未完成，仍有 %ld 项违规，请查看日志", verify.violations.count), symbol: "exclamationmark.triangle", isError: true)
                }
            }
        )
    }

    func runAgentFixLintIssues(
        category: AIMemoryLintFixCategory? = nil,
        issues: [AIMemoryLintIssue]? = nil
    ) async {
        guard !isRunningAgent else { return }
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath), let store else {
            showToast(L("请先配置有效的 Vault 目录"), symbol: "exclamationmark.triangle", isError: true)
            return
        }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let targetIssues = await Task.detached(priority: .userInitiated) { () -> [AIMemoryLintIssue] in
            if let issues {
                return issues
            }
            let freshLint = store.runLint(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines)
            if let category {
                return freshLint.issues.filter { $0.category == category.rawValue }
            }
            return freshLint.issues
        }.value

        guard !targetIssues.isEmpty else {
            showToast(L("当前没有需要 AI 修复的问题"), symbol: "checkmark.circle")
            return
        }

        let beforeCount = targetIssues.count
        let taskKind: AIMemoryAgentTaskKind = (category == .brokenLink) ? .fixBrokenLinks : .fixLintIssues
        await executeAgentTask(
            taskKind: taskKind,
            autoCommitAllowed: false,
            buildPrompt: { vaultURL, cfg, store in
                let existingNotes = store.allNotes(includeBody: false).map { (path: $0.path, title: $0.title) }
                let prompt = AIMemoryAgentRunner.buildLintIssuesFixPrompt(
                    vaultPath: vaultURL.path,
                    issues: targetIssues,
                    existingNotes: existingNotes,
                    hotMaxLines: cfg.hotMaxLines
                )
                return (prompt: prompt, extraEnv: [:])
            },
            evaluateSuccess: { [weak self] exitCode, verify in
                let base = Self.defaultGuardrailEval(exitCode: exitCode, verify: verify)
                guard base.succeeded else { return base }
                let latestIssues = self?.lintReport?.issues ?? []
                let remainingTarget = category.map { cat in
                    latestIssues.filter { $0.category == cat.rawValue }.count
                } ?? latestIssues.count
                if remainingTarget > 0 {
                    return (false, "\(remainingTarget) lint issue(s) remaining")
                }
                return (true, "")
            },
            onComplete: { [weak self] exitCode, verify, _ in
                guard let self else { return }
                if exitCode != 0 {
                    self.showToast(L("AI 修复失败（代码 %ld），请查看日志", exitCode), symbol: "exclamationmark.triangle", isError: true)
                    return
                }
                let latestIssues = self.lintReport?.issues ?? []
                let remainingTotal = latestIssues.count
                let remainingInCategory = category.map { cat in
                    latestIssues.filter { $0.category == cat.rawValue }.count
                } ?? remainingTotal
                let remainingTarget = (category != nil) ? remainingInCategory : remainingTotal

                if remainingTotal == 0 && verify.passed {
                    self.showToast(L("全部体检问题已修复，知识库体检通过"))
                } else if category != nil && remainingInCategory == 0 && verify.passed {
                    self.showToast(L("该类体检问题已修复完成"))
                } else if remainingTarget > 0 && remainingTarget < beforeCount {
                    self.showToast(L("已处理 %ld 项体检问题，仍有 %ld 项未解决", beforeCount - remainingTarget, remainingTarget), symbol: "exclamationmark.triangle")
                } else if remainingTarget == 0 && !verify.passed {
                    self.showToast(L("红线修复未完成，仍有 %ld 项违规，请查看日志", verify.violations.count), symbol: "exclamationmark.triangle", isError: true)
                } else {
                    self.showToast(L("AI 未能修复体检问题（仍有 %ld 项），请查看日志", remainingTarget), symbol: "exclamationmark.triangle", isError: true)
                }
            }
        )
    }

    func runAgentFixAllHealthIssues() async {
        await runAgentFixLintIssues(category: nil, issues: nil)
    }

    func runAgentFixHealthErrors() async {
        guard !isRunningAgent else { return }
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath), let store else {
            showToast(L("请先配置有效的 Vault 目录"), symbol: "exclamationmark.triangle", isError: true)
            return
        }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let cachedLint = lintReport
        let lint = await Task.detached(priority: .userInitiated) { () -> AIMemoryLintReport in
            if let cachedLint { return cachedLint }
            return store.runLint(vaultURL: vaultURL, hotMaxLines: cfg.hotMaxLines)
        }.value

        let broken = lint.brokenLinks
        let hotOver = lint.hotLineCount > cfg.hotMaxLines
        guard !broken.isEmpty || hotOver else {
            showToast(L("当前没有需要 AI 修复的体检错误"), symbol: "checkmark.circle")
            return
        }
        if !broken.isEmpty {
            await runAgentFixBrokenLinks(issues: broken, includeHotOverLimit: hotOver)
        } else {
            await runAgentFixGuardrails()
        }
    }

    var discoveredModels: [AIMemoryDiscoveredModel] {
        guard let catalog = runnerCatalog, catalog.cacheKey == currentConfig.catalogCacheKey else {
            return []
        }
        return catalog.models
    }

    func activeThinkingOptions(for config: AIMemoryConfig) -> [AIMemoryThinkingOption] {
        var resolved: [AIMemoryThinkingOption] = []
        if let catalog = runnerCatalog, catalog.cacheKey == config.catalogCacheKey {
            let trimmedModel = config.agentModel
            if !trimmedModel.isEmpty,
               let match = catalog.models.first(where: { $0.id.caseInsensitiveCompare(trimmedModel) == .orderedSame }),
               !match.supportedThinkingLevels.isEmpty {
                resolved = match.supportedThinkingLevels
            } else if !catalog.defaultThinkingLevels.isEmpty {
                resolved = catalog.defaultThinkingLevels
            } else {
                var union: [AIMemoryThinkingOption] = []
                var seen = Set<String>()
                for model in catalog.models {
                    for opt in model.supportedThinkingLevels where seen.insert(opt.id.lowercased()).inserted {
                        union.append(opt)
                    }
                }
                resolved = union
            }
        }

        if resolved.isEmpty {
            resolved = config.agentRunnerPreset.fallbackThinkingOptions
        }

        let current = config.effectiveThinkingLevel
        if !current.isEmpty,
           !resolved.contains(where: { $0.id.caseInsensitiveCompare(current) == .orderedSame }) {
            resolved.append(AIMemoryThinkingOption.defaultOption(for: current))
        }
        return resolved
    }

    func refreshRunnerCatalog(force: Bool = false) {
        let cfg = configBox.get()
        let key = cfg.catalogCacheKey
        if !force, let cached = runnerCatalogCache[key] {
            runnerCatalog = cached
            return
        }

        catalogFetchTask?.cancel()
        isLoadingRunnerCatalog = true
        let vaultURL = cfg.vaultPath.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser
            : URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let provider = self.sessionStoreProvider

        catalogFetchTask = Task { [weak self] in
            let catalog = await Task.detached(priority: .userInitiated) { () -> AIMemoryRunnerCatalog in
                let sessionModels: [String]
                if cfg.agentRunnerPreset == .claude && cfg.agentRunnerTransport == .cli {
                    sessionModels = provider()?.distinctModels(forTools: ["claude", "claude-code"], limit: 30) ?? []
                } else {
                    sessionModels = []
                }
                return AIMemoryModelDiscovery.discover(
                    config: cfg,
                    vaultURL: vaultURL,
                    sessionModels: sessionModels
                )
            }.value
            guard !Task.isCancelled, let self else { return }
            self.runnerCatalogCache[key] = catalog
            if self.configBox.get().catalogCacheKey == key {
                self.runnerCatalog = catalog
                self.isLoadingRunnerCatalog = false
            }
        }
    }

    func testACPConnection() async {
        guard !isTestingACP else { return }
        let cfg = configBox.get()
        let vaultURL = cfg.vaultPath.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser
            : URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)

        isTestingACP = true
        acpTestResult = nil
        let result = await Task.detached(priority: .userInitiated) {
            AIMemoryACPClient.testConnection(config: cfg, vaultURL: vaultURL)
        }.value
        isTestingACP = false

        switch result {
        case .success(let info):
            let versionPart = info.agentVersion.isEmpty ? "" : " v\(info.agentVersion)"
            let message = L("已连接：%@%@ (ACP v%ld)", info.agentName, versionPart, info.protocolVersion)
            acpTestResult = message
            showToast(message)
        case .failure(let err):
            acpTestResult = err.localizedDescription
            showToast(err.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
        }
    }

    func cancelAgentRun() {
        runner.cancel()
    }

    func copyAgentPrompt(weekly: Bool) {
        let cfg = configBox.get()
        let vaultURL = AIMemoryVaultEngine.vaultExists(cfg.vaultPath)
            ? URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
            : nil
        let activeSkill = vaultURL.flatMap { AIMemorySkillInstaller.resolveActiveWikiSkill(vaultURL: $0, config: cfg) }
        let prompt = AIMemoryAgentRunner.buildCopyableAgentPrompt(
            weekly: weekly,
            vaultPath: cfg.vaultPath,
            activeSkill: activeSkill
        )
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(prompt, forType: .string)
        showToast(L("已复制整理指令到剪贴板"), symbol: "doc.on.doc")
    }

    // MARK: - CLI & Project-Scoped Wiki Skill Installation

    func installCLI() {
        do {
            _ = try AIMemorySkillInstaller.installCLI()
            refreshInstallStatus()
            showToast(L("已安装 prism-memory CLI"))
        } catch {
            showToast(L("安装失败：%@", error.localizedDescription), symbol: "xmark.octagon", isError: true)
        }
    }

    func syncWikiSkillFromRepo() async {
        guard wikiSkillOperation == nil else { return }
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else {
            showToast(L("请先配置有效的 Vault 目录"), symbol: "exclamationmark.triangle", isError: true)
            return
        }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        let source = cfg.wikiSkillSource.isEmpty ? AIMemoryConfig.defaultWikiSkillSource : cfg.wikiSkillSource
        let skillName = cfg.wikiSkillName

        wikiSkillOperation = .syncing
        defer { wikiSkillOperation = nil }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<AIWikiSkillSummary, Error> in
            do {
                let summary = try AIMemorySkillInstaller.syncWikiSkill(
                    vaultURL: vaultURL,
                    source: source,
                    skillName: skillName
                )
                return .success(summary)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let synced):
            if synced.name != cfg.wikiSkillName {
                var updated = cfg
                updated.wikiSkillName = synced.name
                applyConfig(updated)
                onConfigMutated?(updated)
                refreshWikiSkillStatus(config: updated)
            } else {
                refreshWikiSkillStatus()
            }
            showToast(L("已同步 Wiki Skill「%@」到 Vault", synced.name))
        case .failure(let err):
            wikiSkillStatus.errorMessage = err.localizedDescription
            showToast(L("同步失败：%@", err.localizedDescription), symbol: "xmark.octagon", isError: true)
        }
    }

    func discoverRepoSkills(source overrideSource: String? = nil) async {
        guard wikiSkillOperation == nil else { return }
        let cfg = configBox.get()
        let raw = (overrideSource ?? cfg.wikiSkillSource).trimmingCharacters(in: .whitespacesAndNewlines)
        let source = raw.isEmpty ? AIMemoryConfig.defaultWikiSkillSource : raw

        wikiSkillOperation = .discovering
        defer { wikiSkillOperation = nil }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<[AIWikiSkillSummary], Error> in
            do {
                let list = try AIMemorySkillInstaller.discoverRepoSkills(source: source)
                return .success(list)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let list):
            discoveredRepoSkills = list
            wikiSkillStatus.errorMessage = ""
            if list.isEmpty {
                showToast(L("未在仓库中发现 SKILL.md"), symbol: "exclamationmark.triangle")
            } else {
                showToast(L("扫描完成 · 发现 %ld 个 Skill", list.count))
            }
        case .failure(let err):
            wikiSkillStatus.errorMessage = err.localizedDescription
            showToast(L("扫描失败：%@", err.localizedDescription), symbol: "xmark.octagon", isError: true)
        }
    }

    func importCustomWikiSkillToVault(path: String, preferredName: String = "") async {
        guard wikiSkillOperation == nil else { return }
        let cfg = configBox.get()
        guard AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else {
            showToast(L("请先配置有效的 Vault 目录"), symbol: "exclamationmark.triangle", isError: true)
            return
        }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast(L("请先填写或选择本地 Wiki Skill 路径"), symbol: "exclamationmark.triangle", isError: true)
            return
        }
        let vaultURL = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        wikiSkillOperation = .importing
        defer { wikiSkillOperation = nil }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<AIWikiSkillSummary, Error> in
            do {
                let imported = try AIMemorySkillInstaller.importCustomWikiSkill(
                    vaultURL: vaultURL,
                    localPath: trimmed,
                    preferredName: preferredName
                )
                return .success(imported)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let imported):
            var updated = cfg
            updated.wikiSkillCustomPath = ""
            updated.wikiSkillName = imported.name
            applyConfig(updated)
            onConfigMutated?(updated)
            refreshWikiSkillStatus(config: updated)
            showToast(L("已导入自定义 Skill「%@」到 Vault", imported.name))
        case .failure(let err):
            wikiSkillStatus.errorMessage = err.localizedDescription
            showToast(L("导入失败：%@", err.localizedDescription), symbol: "xmark.octagon", isError: true)
        }
    }

    func installSkill() {
        Task { [weak self] in
            await self?.syncWikiSkillFromRepo()
        }
    }

    func installAllCLIAndSkill() {
        do {
            try AIMemorySkillInstaller.installAll()
            refreshInstallStatus()
            showToast(L("已安装 prism-memory CLI"))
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

    func installSessionSkillAsync() async {
        guard !isInstallingIntegrations else { return }
        installingIntegrationTarget = .sessionSkill
        defer { installingIntegrationTarget = nil }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
            do {
                _ = try AISessionSkillInstaller.installSkill()
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success:
            refreshInstallStatus()
            showToast(L("已更新 ai-session-digest Skill"))
        case .failure(let error):
            showToast(L("部署失败：%@", error.localizedDescription), symbol: "xmark.octagon", isError: true)
        }
    }

    func installAllSkillsAndCLIs() {
        do {
            try AISessionSkillInstaller.installAll()
            try AIMemorySkillInstaller.installAll()
            refreshInstallStatus()
            showToast(L("已安装全局 CLI 与会话 Skill"))
        } catch {
            showToast(L("安装失败：%@", error.localizedDescription), symbol: "xmark.octagon", isError: true)
        }
    }

    func installAllSkillsAndCLIsAsync() async {
        guard !isInstallingIntegrations else { return }
        installingIntegrationTarget = .all
        defer { installingIntegrationTarget = nil }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
            do {
                try AISessionSkillInstaller.installAll()
                try AIMemorySkillInstaller.installAll()
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success:
            refreshInstallStatus()
            showToast(L("已安装全局 CLI 与会话 Skill"))
        case .failure(let error):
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

    nonisolated func memoryGatewaySearch(query: String, layer: String?, noteType: String?, tag: String?, reviewed: Bool?, limit: Int, hops: Int? = nil, mode: String = "notes", rerank: String = "auto") -> AIMemorySearchResponse {
        guard let store else {
            return AIMemorySearchResponse(ok: false, query: query, totalMatched: 0, items: [], hops: (hops ?? 1) >= 2 ? 2 : 1, mode: AIMemoryStore.normalizeSearchMode(mode))
        }
        let cfg = configBox.get()
        return store.searchNotes(
            query: query,
            layer: layer,
            noteType: noteType,
            tag: tag,
            reviewed: reviewed,
            limit: limit,
            hops: hops,
            mode: mode,
            rerank: rerank,
            rerankSettings: AIMemoryRerankSettings.fromConfig(cfg)
        )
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

    nonisolated func memoryGatewayPrepareDaily(sinceCursorMs: Int64?, days: Int?, targetDate: String?, limit: Int) -> AIMemoryDailyBundle? {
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
            targetDate: targetDate,
            maxSessions: limit
        )
    }

    nonisolated func memoryGatewayPrepareWeekly(days: Int, targetWeek: String?) -> AIMemoryWeeklyBundle? {
        let cfg = configBox.get()
        guard let store, AIMemoryVaultEngine.vaultExists(cfg.vaultPath) else { return nil }
        let url = URL(fileURLWithPath: cfg.vaultPath, isDirectory: true)
        _ = try? store.reindexVault(vaultURL: url, forceFull: false)
        return store.buildWeeklyBundle(
            vaultURL: url,
            config: cfg,
            days: days,
            targetWeek: targetWeek,
            sessionStore: sessionStoreProvider()
        )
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
