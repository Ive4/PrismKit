// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import SwiftUI

@MainActor
final class AIWorkbenchController: ObservableObject {
    static var isInstantiated = false
    static let shared: AIWorkbenchController = {
        isInstantiated = true
        return AIWorkbenchController()
    }()

    @Published var coreState: AICoreConnectionState = .starting
    @Published var showBootingIndicator = false
    @Published var runtimeStatus: AIRuntimeStatus?
    @Published var hardwareInfo: AIHardwareInfo?
    @Published var installedModels: [AIInstalledModel] = []
    @Published var isOfflineReadOnly = false
    @Published var runningModels: [AIRunningModelState] = []
    @Published var downloadJobs: [AIModelDownloadJob] = []
    @Published var searchResults: [AIRemoteModelCandidate] = []
    @Published var searchTotalCount = 0
    @Published var searchPage = 1
    @Published var searchHasMore = false
    @Published var searchIsFallback = false
    @Published var isSearching = false
    @Published var isLoadingMore = false
    @Published var loadingVariantCandidateIDs: Set<String> = []
    @Published var loadedFullVariantCandidateIDs: Set<String> = []
    @Published var searchError: String?
    @Published var isStartingOrStopping = false
    @Published var isRefreshing = false

    // Logs
    @Published var coreLogs: [AILogLine] = []
    @Published var ollamaLogs: [AILogLine] = []

    // Quick benchmark state
    @Published var benchmarkPreset: AIBenchmarkPreset = .voicePolish
    @Published var benchmarkSelectedModel = ""
    @Published var benchmarkPrompt = AIBenchmarkPreset.voicePolish.sampleInput
    @Published var benchmarkNumCtx = 4096
    @Published var benchmarkDisableThinking = true
    @Published var benchmarkUnloadAfter = false
    @Published var benchmarkOutput = ""
    @Published var benchmarkIsRunning = false
    @Published var benchmarkIsColdLoading = false
    @Published var benchmarkMetrics: AIBenchmarkResult?
    @Published var benchmarkError: String?

    // UI selection & toast
    @Published var selectedSegment: AILocalModelsSegment = .hub
    @Published var exploreSource: AIModelRegistrySource = .ollama
    @Published var exploreSort: AIModelSortOrder = .popular
    @Published var exploreQuery = ""
    @Published var exploreScenario: AIModelScenarioFilter = .all
    @Published var detailModelInfo: AIModelShowInfo?
    @Published var isLoadingDetail = false
    @Published var pendingDeleteModel: AIInstalledModel?
    @Published var toast: AIToastMessage?
    @Published var countdownNow = Date()

    // Phase 2: Skills state
    @Published var skillsMatrix: AISkillsMatrixResponse?
    @Published var skillsConflicts: [AISkillConflictItem] = []
    @Published var selectedSkillID: String?
    @Published var selectedSkillDetail: AISkillDetail?
    @Published var isLoadingSkills = false
    @Published var isApplyingSkills = false
    @Published var stagedSkillChanges: [String: AISkillStagedChange] = [:]

    // Find-Skill discovery & lightweight version state
    @Published var discoverTab: AIDiscoverTab = .allTime
    @Published var discoverQuery = ""
    @Published var discoverItems: [AIDiscoverSkillItem] = []
    @Published var discoverTotal = 0
    @Published var discoverPage = 0
    @Published var discoverHasMore = false
    @Published var discoverExpandedQuery: String?
    @Published var isLoadingDiscover = false
    @Published var isLoadingMoreDiscover = false
    @Published var discoverError: String?
    @Published var installingRemoteSkillKeys: Set<String> = []

    @Published var selectedSkillVersions: AISkillVersionsResponse?
    @Published var isLoadingSkillVersions = false
    @Published var isCheckingSkillUpdates = false
    @Published var switchingSkillIDs: Set<String> = []

    // Phase 2: MCP state
    @Published var mcpServers: [AIMCPServerRecord] = []
    @Published var mcpDiscovered: [AIMCPDiscoveredServer] = []
    @Published var mcpConfigWarnings: [AIMCPConfigWarning] = []
    @Published var mcpSecretBackend: String = "keychain"
    @Published var mcpBackups: [AIMCPBackupEntry] = []
    @Published var mcpSyncDiffs: [AIMCPTargetDiff] = []
    @Published var mcpOpenBotExport: AIMCPOpenBotExport?
    @Published var isLoadingMCP = false
    @Published var isRunningMCPBatch = false
    @Published var probingMCPServerIDs: Set<String> = []
    @Published var isSyncingMCP = false

    // Unified Agents state & per-cell busy states
    @Published var agents: [AIUnifiedAgentInfo] = []
    @Published var centralSkillsDir = ""
    @Published var isLoadingAgents = false
    @Published var busySkillCells: Set<String> = []
    @Published var busySkillRows: Set<String> = []
    @Published var busyMCPCells: Set<String> = []
    @Published var busyMCPRows: Set<String> = []
    @Published var isRunningOneClickSetup = false

    // Unified Local Model Hub state
    @Published var hubAssets: [AIModelHubAsset] = []
    @Published var hubUnmanaged: [AIModelHubAsset] = []
    @Published var hubHealth: AIModelHubHealthResponse?
    @Published var hubSettings: AIModelHubSettings?
    @Published var hubLastSummary: AIModelHubScanSummary?
    @Published var selectedHubAssetID: String?
    @Published var selectedHubAssetDetail: AIModelHubAssetDetail?
    @Published var isLoadingHub = false
    @Published var isScanningHub = false
    @Published var isLoadingHubDetail = false
    @Published var busyHubAssetIDs: Set<String> = []
    @Published var busyHubShareCells: Set<String> = []
    @Published var pendingDedupePreview: AIModelHubDedupePreview?
    @Published var pendingHubDelete: AIPendingHubDelete?
    @Published var pendingCrossVolumeAdopt: AIPendingCrossVolumeAdopt?
    @Published var isStorageSheetPresented = false
    @Published var isScanRootsSheetPresented = false
    @Published var hubMigrationPlan: AIModelHubMigrationPlan?
    @Published var hubMigrationStatus: String?
    @Published var isMigratingHub = false

    // Memory & Sessions v2.0 state
    @Published var selectedMemorySegment: AIMemorySegment = .vault
    @Published var coreBlocksResponse: AICoreBlocksResponse?
    @Published var memoryEntries: [AIMemoryEntry] = []
    @Published var selectedMemoryID: String?
    @Published var selectedMemoryDetail: AIMemoryDetail?
    @Published var memoryConflicts: [AIMemoryConflictPair] = []
    @Published var memoryStagingItems: [AIMemoryStagingItem] = []
    @Published var memorySyncBatches: [AIMemorySyncBatch] = []
    @Published var sessionSources: [AISessionSource] = []
    @Published var sessionHits: [AISessionSearchHit] = []
    @Published var selectedSessionID: String?
    @Published var selectedSessionDetail: AISessionDetail?
    @Published var selectedSessionHandoff: AISessionHandoff?
    @Published var ruleBridgeTargets: [AIRuleBridgeTarget] = []
    @Published var pendingRulePreview: AIRuleBridgePreviewResponse?
    @Published var ruleIncludeWhy = false
    @Published var memoryMCPTargets: [AIMemoryMCPTargetStatus] = []
    @Published var memoryMCPSnippets: AIMemoryMCPSnippets?
    @Published var wikiBridgeStatus: AIWikiBridgeStatus?
    @Published var phase4Hint: AIPhase4HintStatus?
    @Published var isLoadingMemory = false
    @Published var isScanningSessions = false
    @Published var isGeneratingHandoff = false
    @Published var isLanSyncSheetPresented = false
    private var activeSessionQuery = ""
    private var activeSessionDays: Int? = nil

    // Wave 2B: LAN Secure Sync state
    @Published var syncStatus: AISyncStatus?
    @Published var syncPeers: [AISyncPeer] = []
    @Published var syncAuditEntries: [AISyncAuditEntry] = []
    @Published var syncHeldItems: [AISyncHeldItem] = []
    @Published var syncActivePairingHost: AISyncPairingHostResponse?
    @Published var syncActivePairingJoin: AISyncPairingJoinResponse?
    @Published var syncPairingPhase: String?
    @Published var syncPairingSASCode: String?
    @Published var syncPairingSASWords: [String] = []
    @Published var syncPairingPeerName: String?
    @Published var syncPairingError: String?
    @Published var syncProgressText: String?
    @Published var isStartingSyncPairingHost = false
    @Published var isSyncingLan = false

    var syncOnlinePeerCount: Int {
        syncStatus?.onlinePeersCount ?? syncPeers.filter { $0.status == "online" }.count
    }

    var syncMicroStripInfo: AILanSyncMicroStripInfo? {
        if let progress = syncProgressText {
            return AILanSyncMicroStripInfo(symbol: "arrow.left.arrow.right", text: progress, isWarning: false)
        }
        guard let st = syncStatus, st.enabled else { return nil }
        if st.pendingHeldCount > 0 {
            return AILanSyncMicroStripInfo(
                symbol: "exclamationmark.shield.fill",
                text: L("挂起脱敏 %ld 条", st.pendingHeldCount),
                isWarning: true
            )
        }
        if st.recentSanitizedCount > 0 {
            return AILanSyncMicroStripInfo(
                symbol: "checkmark.shield.fill",
                text: L("已脱敏 %ld 条", st.recentSanitizedCount),
                isWarning: false
            )
        }
        return nil
    }

    func syncPeerDisplayName(for peerRef: String) -> String {
        if let hit = syncPeers.first(where: { $0.peerID == peerRef || $0.peerID.hasPrefix(peerRef) }) {
            return hit.deviceName
        }
        return String(peerRef.prefix(8))
    }

    var memoryStagingPendingCount: Int {
        memoryStagingItems.count
    }

    var memoryConflictCount: Int {
        memoryConflicts.count
    }

    var memoryHasAlert: Bool {
        memoryStagingPendingCount > 0 || memoryConflictCount > 0
    }

    var hubManagedCount: Int {
        max(hubAssets.count, installedModels.count)
    }

    var hubUnmanagedCount: Int {
        hubUnmanaged.count
    }

    var hubHealthIssueCount: Int {
        hubHealth?.issueCount ?? 0
    }

    var enabledAgentsCount: Int {
        agents.filter(\.enabled).count
    }

    var enabledWritableSkillAgents: [AISkillAgentInfo] {
        (skillsMatrix?.agents ?? []).filter { $0.enabled && !$0.isSSOT && !$0.readonly }
    }

    var enabledWritableMCPAgents: [AIUnifiedAgentInfo] {
        agents.filter { $0.enabled && $0.supportsMCP && !$0.mcpReadonly }
    }

    var mcpWritableAgents: [AIUnifiedAgentInfo] {
        agents.filter { $0.supportsMCP && !$0.mcpReadonly }
    }

    func openDomain(_ domain: AIWorkbenchDomain) {
        NotificationCenter.default.post(name: AIWorkbenchWindowController.selectDomainNotification, object: domain)
    }

    private(set) var userManuallySelectedSegment = false
    private(set) var hasCompletedInitialSync = false

    var skillsBadgeCount: Int {
        skillsMatrix?.skills.count ?? 0
    }

    var skillsHasAlert: Bool {
        guard let m = skillsMatrix else { return false }
        return m.conflictCount > 0 || m.brokenCount > 0 || m.riskCount > 0 || m.skills.contains { $0.updateAvailable || $0.hasLocalEdits }
    }

    var mcpBadgeCount: Int {
        mcpServers.count
    }

    var mcpHasAlert: Bool {
        let hasPlaintext = mcpDiscovered.contains { !$0.alreadyManaged && !$0.plaintextSecretKeys.isEmpty }
        let hasFailedProbe = mcpServers.contains { $0.lastProbe?.ok == false }
        let hasWarnings = !mcpConfigWarnings.isEmpty
        return hasPlaintext || hasFailedProbe || hasWarnings
    }

    // Window visibility for adaptive refresh
    var isWindowVisible = false {
        didSet {
            updateCountdownTimer()
        }
    }

    let sidecar = AISidecarManager()
    private var client: PrismAIClient?
    private var eventsTask: Task<Void, Never>?
    private var benchmarkTask: Task<Void, Never>?
    private var bootingDelayTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var countdownTimer: Timer?
    private var hasStarted = false
    private var searchGeneration = 0
    private var exploreCache: [String: AIModelSearchPage] = [:]
    private var lastPullSpecs: [String: (pullRef: String, source: AIModelRegistrySource, mode: AIDownloadMode?, estimatedBytes: Int64?, urls: [String], mirror: String?)] = [:]

    func selectSegmentByUser(_ segment: AILocalModelsSegment) {
        userManuallySelectedSegment = true
        selectedSegment = segment
    }

    private func exploreCacheKey(
        source: AIModelRegistrySource,
        sort: AIModelSortOrder,
        category: String?,
        query: String,
        mirror: String?
    ) -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(source.rawValue)|\(sort.rawValue)|\(category ?? "all")|\(mirror ?? "")|\(q)"
    }

    var unifiedStatus: AIUnifiedServiceStatus {
        AIUnifiedServiceStatus.resolve(
            core: coreState,
            runtime: runtimeStatus,
            runningModels: runningModels,
            offlineCount: installedModels.count
        )
    }

    var activeDownloadJob: AIModelDownloadJob? {
        downloadJobs.first(where: { $0.state.isActive })
    }

    var hasActiveDownloads: Bool {
        activeDownloadJob != nil
    }

    var sidebarSubtitle: String {
        if let ver = runtimeStatus?.version, !ver.isEmpty {
            return "ollama \(ver)"
        }
        switch coreState {
        case .connected: return L("本地控制平面")
        case .starting: return L("准备中…")
        case .missing, .crashed, .ipcRefused: return L("核心未就绪")
        }
    }

    var totalMemoryGB: Int {
        if let gb = hardwareInfo?.totalMemoryGB, gb > 0 { return gb }
        return Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0).rounded())
    }

    var sidecarPathSummary: String {
        sidecar.resolvedBinaryPath ?? L("未找到")
    }

    var sidecarSHASummary: String {
        guard let sha = sidecar.resolvedBinarySHA256 else { return "-" }
        return String(sha.prefix(12)) + "…"
    }

    private init() {
        sidecar.onStderrLine = { [weak self] line in
            Task { @MainActor in
                self?.appendLocalLog(source: .core, level: "stderr", message: line)
            }
        }
        sidecar.onUnexpectedExit = { [weak self] code, attempt in
            Task { @MainActor in
                self?.handleSidecarUnexpectedExit(code: code, attempt: attempt)
            }
        }
    }

    static func makeForTesting() -> AIWorkbenchController {
        AIWorkbenchController()
    }

    static func resolveInstalledModelName(_ candidate: String, in models: [AIInstalledModel]) -> String? {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = models.first(where: { $0.name == trimmed })?.name {
            return exact
        }
        let lower = trimmed.lowercased()
        let swapped: String?
        if lower.hasPrefix("hf.co/") {
            swapped = "hf-mirror/" + trimmed.dropFirst("hf.co/".count)
        } else if lower.hasPrefix("hf-mirror/") {
            swapped = "hf.co/" + trimmed.dropFirst("hf-mirror/".count)
        } else {
            swapped = nil
        }
        if let swapped,
           let matched = models.first(where: { $0.name == swapped || $0.name.caseInsensitiveCompare(swapped) == .orderedSame })?.name {
            return matched
        }
        let suffix = "/\(trimmed)"
        if let suffixMatch = models.first(where: { $0.name.hasSuffix(suffix) })?.name {
            return suffixMatch
        }
        return nil
    }

    func resolveInstalledModelName(_ candidate: String) -> String? {
        Self.resolveInstalledModelName(candidate, in: installedModels)
    }

    func syncBenchmarkSelectedModel() {
        let current = benchmarkSelectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty, installedModels.contains(where: { $0.name == current }) {
            return
        }
        if !current.isEmpty, let resolved = resolveInstalledModelName(current) {
            benchmarkSelectedModel = resolved
        } else {
            benchmarkSelectedModel = installedModels.first?.name ?? ""
        }
    }

    func ensureStarted() {
        guard !hasStarted else { return }
        hasStarted = true
        Task { await connectSidecarAndSync() }
    }

    func restartCoreEngine() {
        eventsTask?.cancel()
        eventsTask = nil
        sidecar.shutdownSync(stopManagedOllama: false)
        client = nil
        sidecar.resetRestartBudget()
        hasStarted = true
        Task { await connectSidecarAndSync() }
    }

    private func scheduleBootingIndicator() {
        bootingDelayTask?.cancel()
        showBootingIndicator = false
        bootingDelayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            if case .starting = self.coreState {
                self.showBootingIndicator = true
            }
        }
    }

    private func connectSidecarAndSync() async {
        coreState = .starting
        scheduleBootingIndicator()
        do {
            let ep = try await sidecar.start()
            let api = PrismAIClient(endpoint: ep)
            let hello = try await api.hello()
            client = api
            bootingDelayTask?.cancel()
            showBootingIndicator = false
            sidecar.resetRestartBudget()
            coreState = .connected(pid: ep.pid, port: ep.port, version: hello.coreVersion)
            // Start SSE immediately without blocking on remote catalog fetch (<100ms exit from bootingCore).
            startEventSubscription(api: api)
            wireDownloadBridgeIfNeeded()

            if let ep = DownloadEngineService.shared.sidecar.currentEndpoint {
                _ = try? await api.attachAria2(rpcURL: ep.rpcURL, secret: ep.secret)
            }

            await pushRuntimeConfigToCore()
            await refreshAll()

            if ConfigStore.shared.config.aiCenter.autoStartOllama,
               runtimeStatus?.ownership == .stopped {
                await startOllama()
            }
        } catch let err as AISidecarError {
            bootingDelayTask?.cancel()
            showBootingIndicator = false
            switch err {
            case .binaryNotFound:
                coreState = .missing
            case .invalidHandshake(let msg):
                coreState = .ipcRefused(reason: msg)
            case .handshakeTimeout, .processExited:
                coreState = .crashed(reason: err.localizedDescription)
            }
            appendLocalLog(source: .core, level: "error", message: err.localizedDescription)
        } catch {
            bootingDelayTask?.cancel()
            showBootingIndicator = false
            coreState = .crashed(reason: AIHostBindingHelper.redactTokens(error.localizedDescription))
            appendLocalLog(source: .core, level: "error", message: error.localizedDescription)
        }
    }

    private func handleSidecarUnexpectedExit(code: Int32, attempt: Int) {
        eventsTask?.cancel()
        eventsTask = nil
        client = nil
        appendLocalLog(source: .core, level: "error", message: L("AI 核心引擎意外退出（代码 %ld，第 %ld 次）。", Int(code), attempt))
        if attempt <= AISidecarManager.maxAutoRestarts {
            let delay = AISidecarManager.restartBackoffSeconds[min(attempt - 1, AISidecarManager.restartBackoffSeconds.count - 1)]
            coreState = .starting
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                await self?.connectSidecarAndSync()
            }
        } else {
            coreState = .crashed(reason: L("AI 核心引擎连续崩溃（代码 %ld），请点击重启。", Int(code)))
        }
    }

    private func startEventSubscription(api: PrismAIClient) {
        eventsTask?.cancel()
        eventsTask = Task { @MainActor [weak self] in
            var isReconnect = false
            while !Task.isCancelled {
                guard let self else { break }
                do {
                    let bytes = try await api.eventsStream()
                    if isReconnect {
                        await self.refreshAll()
                    }
                    isReconnect = true
                    for try await line in bytes.lines {
                        guard !Task.isCancelled else { break }
                        if let event = AISSEEventParser.parse(dataLine: line) {
                            self.applySSEEvent(event)
                        }
                    }
                } catch {
                    if Task.isCancelled { break }
                    isReconnect = true
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
    }

    private func applySSEEvent(_ event: AISSEEvent) {
        switch event {
        case .runtimeStatus(let status):
            runtimeStatus = status
        case .runningModels(let models):
            runningModels = models
            countdownNow = Date()
        case .installedModelsChanged:
            Task { await refreshModelsOnly() }
        case .downloadJob(let job):
            upsertDownloadJob(job)
            if job.state == .completed {
                showToast(L("已下载完成：%@", job.pullRef), symbol: "checkmark.circle.fill", tint: .green)
                Task { await refreshModelsOnly() }
            }
        case .logLine(let line):
            switch line.source {
            case .core:
                coreLogs.append(line)
                if coreLogs.count > 500 { coreLogs.removeFirst() }
            case .ollama:
                ollamaLogs.append(line)
                if ollamaLogs.count > 500 { ollamaLogs.removeFirst() }
            }
        case .warning(let msg):
            showToast(msg, symbol: "exclamationmark.triangle.fill", tint: .orange)
        case .hubScanProgress:
            isScanningHub = true
        case .hubScanCompleted(let managed, let unmanaged, let dups, let partials, _):
            isScanningHub = false
            hubLastSummary = AIModelHubScanSummary(
                managedCount: managed,
                unmanagedCount: unmanaged,
                logicalTotalBytes: hubLastSummary?.logicalTotalBytes ?? 0,
                dedupedDiskBytes: hubLastSummary?.dedupedDiskBytes ?? 0,
                duplicateGroups: dups,
                partialCount: partials,
                offlineVolumeCount: hubLastSummary?.offlineVolumeCount ?? 0,
                elapsedMs: 0
            )
            Task { await refreshModelHub(runScan: false) }
        case .hubShareChanged(let assetID, _, _, _):
            Task {
                await refreshModelHub(runScan: false)
                if selectedHubAssetID == assetID {
                    await selectHubAsset(assetID)
                }
            }
        case .hubDedupeProgress(_, let completed, let total, _):
            if completed >= total {
                Task { await refreshModelHub(runScan: false) }
            }
        case .hubMigrateProgress(let phase, let done, let total, _):
            if phase == "completed" {
                isMigratingHub = false
                hubMigrationStatus = nil
                Task { await refreshModelHub(runScan: true) }
            } else {
                isMigratingHub = true
                hubMigrationStatus = "\(CleanerByteFormatter.format(done)) / \(CleanerByteFormatter.format(total))"
            }
        case .hubVolumeOffline(let rootPath, let count):
            showToast(L("检测到离线卷（%ld 项模型受影响）：%@", count, rootPath), symbol: "externaldrive.badge.xmark", tint: .orange)
        case .memoryStagingUpdated:
            Task { await refreshMemoryStagingOnly() }
        case .memoryConflictDetected:
            Task { await refreshMemoryConflictsOnly() }
        case .memoryCoreBudgetChanged:
            Task { await refreshCoreBlocksOnly() }
        case .memorySyncBatchApplied(let batchID, let fromPeer, let itemCount):
            Task { await refreshMemoryAndSessions() }
            showToast(
                L("已合并同步批次（%ld 条 · %@）", itemCount, String(fromPeer.prefix(8))),
                symbol: "arrow.triangle.2.circlepath",
                tint: .blue,
                actionTitle: L("撤销本批"),
                action: { [weak self] in
                    Task { await self?.rollbackSyncBatch(batchID) }
                }
            )
        case .memorySyncBatchRolledBack:
            Task { await refreshMemoryAndSessions() }
        case .memoryDlpBlocked(let category, let source):
            showToast(L("已拦截敏感内容（%@ · %@）", category, source), symbol: "shield.slash.fill", tint: .red, isError: true)
        case .sessionsScanProgress:
            isScanningSessions = true
        case .sessionsScanCompleted(_, let totalSessions, _):
            isScanningSessions = false
            Task { await refreshSessionsOnly() }
            showToast(L("会话扫描完成（%ld 个会话）", totalSessions), symbol: "checkmark.circle.fill", tint: .green)
        case .sessionsScanWarning(let toolID, let message):
            showToast(L("[%@] %@", toolID, message), symbol: "exclamationmark.triangle.fill", tint: .orange)
        case .syncNetworkChanged:
            Task { await refreshLanSync() }
        case .syncPeerPresence:
            Task { await refreshLanSyncPeersOnly() }
        case .syncPairingState(_, let phase, let peerName, let sasCode, let sasWords, _, _, let error):
            syncPairingPhase = phase
            if let peerName { syncPairingPeerName = peerName }
            if let sasCode { syncPairingSASCode = sasCode }
            if !sasWords.isEmpty { syncPairingSASWords = sasWords }
            syncPairingError = error.map(AILanSyncValidator.friendlyPairingError)
            if phase == "completed" {
                syncActivePairingHost = nil
                syncActivePairingJoin = nil
                Task { await refreshLanSync() }
                if let peerName {
                    showToast(L("已配对「%@」，正在后台同步…", peerName), symbol: "checkmark.shield.fill", tint: .green)
                }
            }
        case .syncProgress(_, _, _, let completed, let total, let bytes):
            isSyncingLan = total > 0 && completed < total
            if total > 0 && completed < total {
                syncProgressText = L("同步中 %ld/%ld · %@", completed, total, CleanerByteFormatter.format(bytes))
            } else {
                syncProgressText = nil
            }
        case .syncBatchCompleted(_, let peerName, _, let batchID, let applied, let staged, _, let sanitizedCount, let blockedCount, _, let rollbackable):
            isSyncingLan = false
            syncProgressText = nil
            Task {
                await refreshLanSync()
                await refreshMemoryAndSessions()
            }
            if rollbackable, let batchID {
                showToast(
                    L("已合并「%@」批次（%ld 条）", peerName, applied),
                    symbol: "arrow.left.arrow.right",
                    tint: .blue,
                    actionTitle: L("撤销本批"),
                    action: { [weak self] in
                        Task { await self?.rollbackLanSyncBatch(batchID) }
                    }
                )
            } else if blockedCount > 0 {
                showToast(L("已拦截 %ld 条含私钥或凭证引用的记录，未离开本机", blockedCount), symbol: "exclamationmark.shield.fill", tint: .red, isError: true)
            } else if sanitizedCount > 0 {
                showToast(L("已脱敏 %ld 处疑似密钥后同步", sanitizedCount), symbol: "checkmark.shield.fill", tint: .orange)
            } else if staged > 0 {
                showToast(L("来自「%@」的 %ld 条记忆已进入待审收件箱", peerName, staged), symbol: "tray.full.fill", tint: .blue)
            }
        case .syncOutboundSanitized(_, _, let action, _, let count):
            Task { await refreshLanSync() }
            if action == "blocked" {
                showToast(L("已拦截 %ld 条含私钥或凭证引用的记录，未离开本机", count), symbol: "exclamationmark.shield.fill", tint: .red, isError: true)
            }
        case .syncInboundStaged(_, let peerName, _, let count):
            Task {
                await refreshMemoryStagingOnly()
                await refreshLanSync()
            }
            showToast(L("来自「%@」的 %ld 条记忆已进入待审收件箱", peerName, count), symbol: "tray.full.fill", tint: .blue)
        case .syncPeerRevoked(_, let peerName, let initiatedBy, _):
            Task { await refreshLanSync() }
            if initiatedBy == "remote" {
                showToast(L("已被「%@」解除配对并吊销信任", peerName), symbol: "xmark.shield.fill", tint: .orange)
            } else {
                showToast(L("已吊销「%@」的信任（本机历史数据已保留）", peerName), symbol: "checkmark.shield.fill", tint: .secondary)
            }
        }
    }

    private func upsertDownloadJob(_ job: AIModelDownloadJob) {
        if let idx = downloadJobs.firstIndex(where: { $0.id == job.id }) {
            downloadJobs[idx] = job
        } else {
            downloadJobs.insert(job, at: 0)
        }
        if DownloadWorkbenchController.isInstantiated {
            DownloadWorkbenchController.shared.syncModelJobs(downloadJobs)
        }
    }

    private func appendLocalLog(source: AILogSource, level: String, message: String) {
        let line = AILogLine(
            timestamp: ISO8601DateFormatter().string(from: Date()),
            source: source,
            level: level,
            message: AIHostBindingHelper.redactTokens(message)
        )
        switch source {
        case .core:
            coreLogs.append(line)
            if coreLogs.count > 500 { coreLogs.removeFirst() }
        case .ollama:
            ollamaLogs.append(line)
            if ollamaLogs.count > 500 { ollamaLogs.removeFirst() }
        }
    }

    func pushRuntimeConfigToCore() async {
        guard let client else { return }
        let ai = ConfigStore.shared.config.aiCenter
        let dl = ConfigStore.shared.config.downloads
        var patch: [String: Any] = [
            "host_url": ai.hostURL.trimmingCharacters(in: .whitespacesAndNewlines),
            "keep_alive": ai.keepAlive.rawValue,
            "auto_start": ai.autoStartOllama,
            "stop_on_exit": ai.stopManagedOnQuit,
            "aria2_enabled": dl.enabled,
            "aria2_max_connections": dl.maxConnectionsPerServer,
            "aria2_max_concurrent": dl.maxConcurrentDownloads,
        ]
        patch["ollama_path"] = ai.customOllamaPath.isEmpty ? NSNull() : ai.customOllamaPath
        patch["models_dir"] = ai.customModelsDir.isEmpty ? NSNull() : ai.customModelsDir
        patch["http_proxy"] = ai.httpProxy.isEmpty ? NSNull() : ai.httpProxy
        patch["hf_mirror_url"] = ai.resolvedHFMirrorURL ?? NSNull()
        patch["aria2_path"] = dl.customAria2Path.isEmpty ? NSNull() : dl.customAria2Path
        patch["aria2_speed_limit"] = dl.aria2SpeedLimitString ?? NSNull()
        try? await client.patchRuntimeConfig(patch)
    }

    private func wireDownloadBridgeIfNeeded() {
        let dl = DownloadWorkbenchController.shared
        dl.onAttachAria2ToCore = { [weak self] ep in
            guard let self else { return }
            let api = await MainActor.run { self.client }
            guard let api else { return }
            _ = try? await api.attachAria2(rpcURL: ep.rpcURL, secret: ep.secret)
        }
        dl.onDetachAria2FromCore = { [weak self] in
            guard let self else { return }
            let api = await MainActor.run { self.client }
            guard let api else { return }
            _ = try? await api.detachAria2()
        }
        dl.onPauseModelJob = { [weak self] jobID in
            guard let self, let job = self.downloadJobs.first(where: { $0.id == jobID }) else { return }
            await self.pauseJob(job)
        }
        dl.onResumeModelJob = { [weak self] jobID in
            guard let self, let job = self.downloadJobs.first(where: { $0.id == jobID }) else { return }
            await self.resumeJob(job)
        }
        dl.onCancelModelJob = { [weak self] jobID in
            guard let self, let job = self.downloadJobs.first(where: { $0.id == jobID }) else { return }
            await self.cancelJob(job)
        }
    }

    func refreshAll() async {
        guard let client else {
            switch coreState {
            case .missing, .crashed, .ipcRefused:
                return
            default:
                ensureStarted()
                return
            }
        }
        isRefreshing = true
        defer { isRefreshing = false }

        async let hwTask = try? client.hardware()
        async let rtTask = try? client.detectRuntime()
        async let instTask = try? client.installedModels()
        async let runTask = try? client.runningModels()
        async let jobsTask = try? client.listJobs()
        async let logsTask = try? client.logs()

        if let hw = await hwTask { hardwareInfo = hw }
        if let rt = await rtTask { runtimeStatus = rt }
        if let (models, offline) = await instTask {
            installedModels = models
            isOfflineReadOnly = offline
        } else {
            let offline = LocalLLMDetector.scanOllamaOfflineManifests(at: LocalLLMDetector.defaultOllamaModelsDirectory())
            installedModels = offline.map {
                AIInstalledModel(
                    id: $0.id,
                    name: $0.modelID,
                    source: .ollama,
                    sizeBytes: $0.sizeBytes ?? 0,
                    parameterSize: nil,
                    quantization: nil,
                    family: nil,
                    contextLength: nil,
                    capabilities: [],
                    modifiedAt: nil,
                    offlineReadOnly: true
                )
            }
            isOfflineReadOnly = true
        }
        if let running = await runTask { runningModels = running }
        if let jobs = await jobsTask {
            downloadJobs = jobs
            if DownloadWorkbenchController.isInstantiated {
                DownloadWorkbenchController.shared.syncModelJobs(downloadJobs)
            }
        }
        if let logs = await logsTask {
            coreLogs = logs.filter { $0.source == .core }
            ollamaLogs = logs.filter { $0.source == .ollama }
        }
        syncBenchmarkSelectedModel()
        let targetSeg = AIHostBindingHelper.resolveInitialSegment(
            current: selectedSegment,
            userManuallySelected: userManuallySelectedSegment,
            hasCompletedInitialSync: hasCompletedInitialSync,
            installedCount: max(installedModels.count, hubAssets.count),
            unmanagedCount: hubUnmanaged.count
        )
        hasCompletedInitialSync = true
        if targetSeg != selectedSegment {
            selectedSegment = targetSeg
        }
        // Kick off slower remote catalog and Phase 2 scans asynchronously so local runtime status paints instantly.
        if searchResults.isEmpty && !isSearching {
            Task { @MainActor [weak self] in
                await self?.performSearch(reset: true)
            }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshModelHub(runScan: self.hubLastSummary == nil)
            await self.refreshSkills()
            await self.refreshMCP()
            await self.refreshAgents()
            await self.refreshMemoryAndSessions()
            await self.refreshLanSync()
        }
    }

    private func refreshModelsOnly() async {
        guard let client else { return }
        if let (models, offline) = try? await client.installedModels() {
            installedModels = models
            isOfflineReadOnly = offline
            syncBenchmarkSelectedModel()
        }
        if let running = try? await client.runningModels() {
            runningModels = running
        }
    }

    func startOllama() async {
        guard let client, !isStartingOrStopping else { return }
        isStartingOrStopping = true
        defer { isStartingOrStopping = false }
        await pushRuntimeConfigToCore()
        do {
            runtimeStatus = try await client.startRuntime()
            await refreshModelsOnly()
            showToast(L("Ollama 服务已就绪"), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            runtimeStatus = try? await client.runtimeStatus()
        }
    }

    func stopOllama() async {
        guard let client, !isStartingOrStopping else { return }
        isStartingOrStopping = true
        defer { isStartingOrStopping = false }
        do {
            runtimeStatus = try await client.stopRuntime()
            runningModels = []
            showToast(L("已停止托管的 Ollama 服务"), symbol: "stop.circle.fill", tint: .secondary)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
        }
    }

    func unloadModel(_ name: String) async {
        guard let client else { return }
        let freed = runningModels.first(where: { $0.name == name })?.sizeVramBytes ?? 0
        do {
            try await client.unloadModel(name: name)
            runningModels.removeAll { $0.name == name }
            if freed > 0 {
                showToast(L("已卸载 %@，释放 %@", name, CleanerByteFormatter.format(freed)), symbol: "eject.fill", tint: .green)
            } else {
                showToast(L("已卸载 %@", name), symbol: "eject.fill", tint: .green)
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func unloadAllModels() async {
        guard let client else { return }
        do {
            let count = try await client.unloadAllModels()
            runningModels = []
            showToast(L("已卸载全部 %ld 个常驻模型", count), symbol: "eject.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func loadModelDetail(_ name: String) async {
        guard let client else { return }
        isLoadingDetail = true
        detailModelInfo = nil
        defer { isLoadingDetail = false }
        do {
            detailModelInfo = try await client.showModel(name: name)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func confirmDeleteModel(_ model: AIInstalledModel) async {
        guard let client else { return }
        do {
            try await client.deleteModel(name: model.name)
            installedModels.removeAll { $0.name == model.name }
            runningModels.removeAll { $0.name == model.name }
            var cfg = ConfigStore.shared.config
            let unbound = AIHostBindingHelper.unbindIfDeleted(modelName: model.name, config: &cfg)
            if !unbound.isEmpty {
                ConfigStore.shared.config = cfg
            }
            syncBenchmarkSelectedModel()
            pendingDeleteModel = nil
            if unbound.isEmpty {
                showToast(L("已删除 %@", model.name), symbol: "trash.fill", tint: .secondary)
            } else {
                showToast(L("已删除 %@，并解绑 %@", model.name, unbound.joined(separator: "、")), symbol: "checkmark.circle.fill", tint: .orange)
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func performSearch(reset: Bool = true, forceRefresh: Bool = false) async {
        guard let client else { return }
        let source = exploreSource
        let sort = exploreSort
        let query = exploreQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let category = source == .ollama ? exploreScenario.apiValue : nil
        let mirror = source == .huggingface ? ConfigStore.shared.config.aiCenter.resolvedHFMirrorURL : nil
        let key = exploreCacheKey(source: source, sort: sort, category: category, query: query, mirror: mirror)

        if reset && !forceRefresh, let cached = exploreCache[key] {
            searchGeneration += 1
            searchError = nil
            searchResults = cached.items
            searchTotalCount = cached.totalCount
            searchPage = cached.page
            searchHasMore = cached.hasMore
            searchIsFallback = cached.isFallback
            return
        }

        if reset {
            searchGeneration += 1
        }
        let gen = searchGeneration
        let targetPage = reset ? 1 : (searchPage + 1)

        if reset {
            isSearching = true
            searchError = nil
        } else {
            isLoadingMore = true
        }
        defer {
            if gen == searchGeneration {
                if reset {
                    isSearching = false
                } else {
                    isLoadingMore = false
                }
            }
        }

        do {
            let pageSize = (source == .ollama) ? 300 : 30
            let pageData = try await client.searchModels(
                source: source,
                query: query,
                mirror: mirror,
                page: targetPage,
                pageSize: pageSize,
                sort: sort,
                category: category,
                forceRefresh: forceRefresh
            )
            guard gen == searchGeneration else { return }
            if reset {
                searchResults = pageData.items
            } else {
                var existing = Set(searchResults.map(\.id))
                let appended = pageData.items.filter { existing.insert($0.id).inserted }
                searchResults.append(contentsOf: appended)
            }
            searchTotalCount = pageData.totalCount
            searchPage = pageData.page
            searchHasMore = pageData.hasMore
            searchIsFallback = pageData.isFallback
            exploreCache[key] = AIModelSearchPage(
                items: searchResults,
                totalCount: searchTotalCount,
                page: searchPage,
                pageSize: pageData.pageSize,
                hasMore: searchHasMore,
                isFallback: searchIsFallback
            )
        } catch {
            guard gen == searchGeneration else { return }
            searchError = error.localizedDescription
        }
    }

    func loadMoreSearchResults() async {
        guard client != nil, !isSearching, !isLoadingMore, searchHasMore else { return }
        await performSearch(reset: false, forceRefresh: false)
    }

    @discardableResult
    func loadVariants(for candidate: AIRemoteModelCandidate) async -> [AIQuantizationVariant]? {
        guard let client else { return nil }
        loadingVariantCandidateIDs.insert(candidate.id)
        defer { loadingVariantCandidateIDs.remove(candidate.id) }
        let mirror = candidate.source == .huggingface ? ConfigStore.shared.config.aiCenter.resolvedHFMirrorURL : nil
        do {
            let variants = try await client.fetchVariants(source: candidate.source, repoID: candidate.repoID, mirror: mirror)
            if let idx = searchResults.firstIndex(where: { $0.id == candidate.id }) {
                searchResults[idx].variants = variants
            }
            for (k, var cached) in exploreCache {
                if let idx = cached.items.firstIndex(where: { $0.id == candidate.id }) {
                    var copy = cached.items
                    copy[idx].variants = variants
                    cached = AIModelSearchPage(
                        items: copy,
                        totalCount: cached.totalCount,
                        page: cached.page,
                        pageSize: cached.pageSize,
                        hasMore: cached.hasMore,
                        isFallback: cached.isFallback
                    )
                    exploreCache[k] = cached
                }
            }
            loadedFullVariantCandidateIDs.insert(candidate.id)
            return variants
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return nil
        }
    }

    static func resolvedEstimatedBytes(for variant: AIQuantizationVariant?, useDirect: Bool) -> Int64? {
        guard let variant else { return nil }
        if useDirect {
            let filesSum = variant.files.reduce(Int64(0)) { acc, file in
                let sz = max(Int64(0), file.sizeBytes)
                let (sum, overflow) = acc.addingReportingOverflow(sz)
                return overflow ? Int64.max : sum
            }
            if filesSum > 0 {
                return filesSum
            }
        }
        return variant.sizeBytes
    }

    func pullModel(
        pullRef: String,
        source: AIModelRegistrySource,
        variant: AIQuantizationVariant? = nil,
        forceMirrorURL: String? = nil
    ) async {
        guard let client else { return }
        let ai = ConfigStore.shared.config.aiCenter
        let mirror = forceMirrorURL ?? (source == .huggingface ? ai.resolvedHFMirrorURL : nil)
        let hasDirectFiles = !(variant?.files.isEmpty ?? true) || !(variant?.downloadURLs.isEmpty ?? true)
        // D3: Ollama official stays ollamaNative; HF (official & mirror) and ModelScope direct GGUFs use aria2/reqwest + /api/blobs + /api/create.
        let useDirect = hasDirectFiles && (source == .huggingface || source == .modelscope)
        let mode: AIDownloadMode? = useDirect ? .mirrorDirectImport : .ollamaNative

        if useDirect, DownloadEngineService.shared.canUseAria2() {
            if let ep = try? await DownloadEngineService.shared.ensureAria2Ready() {
                _ = try? await client.attachAria2(rpcURL: ep.rpcURL, secret: ep.secret)
            }
        }

        let estimatedBytes = Self.resolvedEstimatedBytes(for: variant, useDirect: useDirect)
        do {
            let job = try await client.pullModel(
                pullRef: pullRef,
                source: source,
                mode: mode,
                estimatedBytes: estimatedBytes,
                downloadURLs: useDirect ? (variant?.downloadURLs ?? []) : [],
                files: useDirect ? (variant?.files ?? []) : [],
                mirrorURL: mirror,
                localTag: useDirect ? pullRef.replacingOccurrences(of: "hf.co/", with: "hf-mirror/") : nil
            )
            lastPullSpecs[job.id] = (pullRef, source, mode, estimatedBytes, variant?.downloadURLs ?? [], mirror)
            upsertDownloadJob(job)
            showToast(L("已加入下载队列：%@", pullRef), symbol: "arrow.down.circle.fill", tint: .blue)
        } catch let err as PrismAIClientError where err.isInsufficientDisk {
            showToast(
                err.localizedDescription,
                symbol: "internaldrive.fill",
                tint: .red,
                isError: true,
                actionTitle: L("前往清理与升级"),
                action: { CleanerWindowController.shared.show() }
            )
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func resumeJob(_ job: AIModelDownloadJob) async {
        guard let client else { return }
        if DownloadEngineService.shared.canUseAria2() {
            if let ep = try? await DownloadEngineService.shared.ensureAria2Ready() {
                _ = try? await client.attachAria2(rpcURL: ep.rpcURL, secret: ep.secret)
            }
        }
        do {
            let updated = try await client.resumeJob(id: job.id)
            upsertDownloadJob(updated)
            showToast(L("已恢复下载：%@", job.pullRef), symbol: "play.circle.fill", tint: .blue)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func pauseJob(_ job: AIModelDownloadJob) async {
        guard let client else { return }
        if let updated = try? await client.cancelJob(id: job.id, deletePartial: false) {
            upsertDownloadJob(updated)
        }
    }

    func cancelJob(_ job: AIModelDownloadJob) async {
        guard let client else { return }
        if let updated = try? await client.cancelJob(id: job.id, deletePartial: true) {
            upsertDownloadJob(updated)
        }
    }

    func retryJob(_ job: AIModelDownloadJob, switchToHFMirror: Bool = false) async {
        let spec = lastPullSpecs[job.id]
        let ref = spec?.pullRef ?? job.pullRef
        let src = spec?.source ?? job.source
        let mirror = switchToHFMirror ? HuggingFaceDownloader.mirrorChinaEndpoint : spec?.mirror
        downloadJobs.removeAll { $0.id == job.id }
        await pullModel(pullRef: ref, source: src, forceMirrorURL: mirror)
    }

    func clearFinishedJobs() {
        downloadJobs.removeAll { $0.state.isTerminal }
        if DownloadWorkbenchController.isInstantiated {
            DownloadWorkbenchController.shared.syncModelJobs(downloadJobs)
        }
    }

    func bindAsVoicePolishDefault(_ modelName: String) {
        let host = runtimeStatus?.hostURL ?? ConfigStore.shared.config.aiCenter.hostURL
        var cfg = ConfigStore.shared.config
        AIHostBindingHelper.bindVoicePolish(modelName: modelName, hostURL: host, config: &cfg)
        ConfigStore.shared.config = cfg
        showToast(L("已设为语音润色默认模型：%@", modelName), symbol: "waveform.and.mic", tint: .teal)
    }

    func bindAsTranslationDefault(_ model: AIInstalledModel) {
        let host = runtimeStatus?.hostURL ?? ConfigStore.shared.config.aiCenter.hostURL
        var cfg = ConfigStore.shared.config
        let needsOCRFallback = AIHostBindingHelper.bindTranslation(
            modelName: model.name,
            hostURL: host,
            hasVision: model.hasVision,
            config: &cfg
        )
        ConfigStore.shared.config = cfg
        if needsOCRFallback {
            showToast(L("已绑定翻译默认（纯文本模型，截图翻译将自动回退 OCR）"), symbol: "character.book.closed.fill", tint: .blue)
        } else {
            showToast(L("已设为翻译默认模型：%@", model.name), symbol: "character.book.closed.fill", tint: .blue)
        }
    }

    func openInBenchmark(_ modelName: String) {
        benchmarkSelectedModel = resolveInstalledModelName(modelName) ?? modelName
        selectedSegment = .benchmark
    }

    func applyBenchmarkPreset(_ preset: AIBenchmarkPreset) {
        benchmarkPreset = preset
        benchmarkPrompt = preset.sampleInput
    }

    func runQuickBenchmark() {
        guard let client, !benchmarkIsRunning else { return }
        let rawModel = benchmarkSelectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = resolveInstalledModelName(rawModel) ?? rawModel
        if model != benchmarkSelectedModel {
            benchmarkSelectedModel = model
        }
        let prompt = benchmarkPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, !prompt.isEmpty else { return }

        benchmarkIsRunning = true
        benchmarkIsColdLoading = true
        benchmarkOutput = ""
        benchmarkMetrics = nil
        benchmarkError = nil

        let req = AIBenchmarkRequest(
            modelName: model,
            systemPrompt: benchmarkPreset.systemPrompt,
            prompt: prompt,
            promptPreset: benchmarkPreset.rawValue,
            numCtx: benchmarkNumCtx,
            thinkingEnabled: !benchmarkDisableThinking,
            unloadAfter: benchmarkUnloadAfter
        )

        benchmarkTask?.cancel()
        benchmarkTask = Task { @MainActor [weak self] in
            defer {
                self?.benchmarkIsRunning = false
                self?.benchmarkIsColdLoading = false
            }
            do {
                let bytes = try await client.quickTestStream(req)
                for try await line in bytes.lines {
                    guard !Task.isCancelled else { break }
                    guard let ev = AISSEEventParser.parseBenchmarkEvent(dataLine: line) else { continue }
                    switch ev {
                    case .loading:
                        self?.benchmarkIsColdLoading = true
                    case .delta(let text):
                        self?.benchmarkIsColdLoading = false
                        self?.benchmarkOutput.append(text)
                    case .done(let result):
                        self?.benchmarkIsColdLoading = false
                        self?.benchmarkMetrics = result
                        await self?.refreshModelsOnly()
                    case .error(let msg):
                        self?.benchmarkError = msg
                    }
                }
            } catch {
                if !Task.isCancelled {
                    self?.benchmarkError = error.localizedDescription
                }
            }
        }
    }

    func cancelActiveGenerationIfRunning() {
        benchmarkTask?.cancel()
        benchmarkTask = nil
        benchmarkIsRunning = false
        benchmarkIsColdLoading = false
    }

    func clearLogs(_ source: AILogSource) async {
        switch source {
        case .core: coreLogs.removeAll()
        case .ollama: ollamaLogs.removeAll()
        }
        try? await client?.clearLogs(source: source)
    }

    func showToast(
        _ message: String,
        symbol: String = "info.circle.fill",
        tint: Color = .purple,
        isError: Bool = false,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        toastDismissTask?.cancel()
        toast = AIToastMessage(
            message: message,
            symbol: symbol,
            tint: tint,
            isError: isError,
            actionTitle: actionTitle,
            action: action
        )
        let delay: UInt64 = isError ? 5_500_000_000 : 3_200_000_000
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    private func updateCountdownTimer() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        guard isWindowVisible else { return }
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.runningModels.isEmpty else { return }
                self.countdownNow = Date()
            }
        }
    }

    func shutdownSync() {
        eventsTask?.cancel()
        eventsTask = nil
        benchmarkTask?.cancel()
        benchmarkTask = nil
        bootingDelayTask?.cancel()
        countdownTimer?.invalidate()
        countdownTimer = nil
        let stopManaged = ConfigStore.shared.config.aiCenter.stopManagedOnQuit
        sidecar.shutdownSync(stopManagedOllama: stopManaged)
        client = nil
    }

    // MARK: - Phase 2: Skills Actions

    func refreshSkills() async {
        guard let client else { return }
        isLoadingSkills = true
        defer { isLoadingSkills = false }
        async let matrixTask = try? client.fetchSkillsMatrix()
        async let conflictsTask = try? client.fetchSkillConflicts()
        if let m = await matrixTask { skillsMatrix = m }
        if let c = await conflictsTask { skillsConflicts = c }
        if let sel = selectedSkillID {
            await loadSkillDetail(id: sel)
        }
    }

    func loadSkillDetail(id: String) async {
        selectedSkillID = id
        guard let client else { return }
        do {
            selectedSkillDetail = try await client.fetchSkillDetail(id: id)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func stageSkillToggle(skillID: String, agentID: String, currentlyDeployed: Bool) {
        let key = "\(skillID)|\(agentID)"
        if stagedSkillChanges[key] != nil {
            stagedSkillChanges.removeValue(forKey: key)
        } else {
            stagedSkillChanges[key] = AISkillStagedChange(
                skillID: skillID,
                agentID: agentID,
                deploy: !currentlyDeployed
            )
        }
    }

    func discardStagedSkillChanges() {
        stagedSkillChanges.removeAll()
    }

    func applyStagedSkillChanges() async {
        guard let client, !stagedSkillChanges.isEmpty else { return }
        isApplyingSkills = true
        defer { isApplyingSkills = false }
        let changes = Array(stagedSkillChanges.values)
        var byDeployAgent: [String: [String]] = [:]
        var byUndeployAgent: [String: [String]] = [:]
        for ch in changes {
            if ch.deploy {
                byDeployAgent[ch.agentID, default: []].append(ch.skillID)
            } else {
                byUndeployAgent[ch.agentID, default: []].append(ch.skillID)
            }
        }
        do {
            var totalOk = 0
            var totalSkipped = 0
            var allErrors: [String] = []
            for (aid, sids) in byDeployAgent {
                let res = try await client.deploySkills(skillIDs: sids, agentIDs: [aid])
                totalOk += res.okCount
                totalSkipped += res.skipped.count
                allErrors.append(contentsOf: res.errors)
            }
            for (aid, sids) in byUndeployAgent {
                let res = try await client.undeploySkills(skillIDs: sids, agentIDs: [aid])
                totalOk += res.okCount
                totalSkipped += res.skipped.count
                allErrors.append(contentsOf: res.errors)
            }
            stagedSkillChanges.removeAll()
            await refreshSkills()
            await refreshAgents()
            if !allErrors.isEmpty {
                showToast(allErrors.first ?? L("部分变更失败"), symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            } else if totalOk == 0 && totalSkipped > 0 {
                showToast(L("未应用任何变更（已跳过 %ld 项受保护或未纳管条目）", totalSkipped), symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
            } else {
                showToast(L("已应用 %ld 项 Skill 部署变更", totalOk), symbol: "checkmark.circle.fill", tint: .green)
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func adoptSkill(_ item: AIUnmanagedSkill, relink: Bool) async {
        guard let client else { return }
        do {
            let adopted = try await client.adoptSkill(
                sourcePath: item.path,
                slug: item.slug,
                agentID: item.agentID,
                relink: relink && !item.readonlySource
            )
            await refreshSkills()
            showToast(L("已纳管到中央库：%@", adopted.name), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func syncAllSkills(agentID: String? = nil, mode: AISkillDeployMode? = nil) async {
        guard let client else { return }
        isApplyingSkills = true
        defer { isApplyingSkills = false }
        do {
            let (repaired, refreshed) = try await client.syncSkills(agentID: agentID, mode: mode)
            await refreshSkills()
            showToast(L("同步完成：修复 %ld 条链接，更新 %ld 个副本", repaired, refreshed), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func toggleSkillPause(_ skill: AISkillSummary) async {
        guard let client else { return }
        do {
            let updated = try await client.pauseSkill(skillID: skill.id, pausedHere: !skill.pausedHere, localOnly: nil)
            await refreshSkills()
            let msg = updated.pausedHere ? L("已在本机暂停 %@", updated.name) : L("已恢复部署 %@", updated.name)
            showToast(msg, symbol: updated.pausedHere ? "pause.circle.fill" : "play.circle.fill", tint: .blue)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func resolveSkillConflict(_ conflict: AISkillConflictItem, resolution: AISkillConflictResolution) async {
        guard let client else { return }
        do {
            try await client.resolveSkillConflict(skillID: conflict.skillID, agentID: conflict.agentID, resolution: resolution)
            await refreshSkills()
            showToast(L("已解决冲突：%@", conflict.skillID), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func createSkill(slug: String, name: String, description: String, body: String) async -> Bool {
        guard let client else { return false }
        do {
            let created = try await client.createSkill(slug: slug, name: name, description: description, body: body, tags: [])
            await refreshSkills()
            selectedSkillID = created.id
            await loadSkillDetail(id: created.id)
            showToast(L("已创建 Skill：%@", created.name), symbol: "checkmark.circle.fill", tint: .green)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func importSkill(source: String, slug: String?, subpath: String?) async -> Bool {
        guard let client else { return false }
        do {
            let imported = try await client.importSkill(source: source, slug: slug, subpath: subpath)
            await refreshSkills()
            selectedSkillID = imported.id
            await loadSkillDetail(id: imported.id)
            showToast(L("已导入 Skill：%@", imported.name), symbol: "checkmark.circle.fill", tint: .green)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func addSkillProject(name: String, path: String, mode: AISkillDeployMode) async {
        guard let client else { return }
        do {
            _ = try await client.addSkillProject(name: name, path: path, mode: mode)
            await refreshSkills()
            showToast(L("已添加项目目录：%@", name), symbol: "folder.badge.plus", tint: .blue)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func removeSkillProject(id: String) async {
        guard let client else { return }
        do {
            try await client.removeSkillProject(id: id)
            await refreshSkills()
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func setSkillPaused(_ skill: AISkillSummary, paused: Bool) async {
        guard let client else { return }
        do {
            let updated = try await client.pauseSkill(skillID: skill.id, pausedHere: paused, localOnly: nil)
            await refreshSkills()
            let msg = updated.pausedHere ? L("已在本机暂停 %@", updated.name) : L("已恢复部署 %@", updated.name)
            showToast(msg, symbol: updated.pausedHere ? "pause.circle.fill" : "play.circle.fill", tint: .blue)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func setSkillAgentDeployed(skillID: String, agentID: String, deploy: Bool) async {
        guard let client else { return }
        let key = "\(skillID)|\(agentID)"
        guard !busySkillCells.contains(key) else { return }
        busySkillCells.insert(key)
        defer { busySkillCells.remove(key) }
        do {
            let res: AIBatchSkillOpResult
            if deploy {
                res = try await client.deploySkills(skillIDs: [skillID], agentIDs: [agentID])
            } else {
                res = try await client.undeploySkills(skillIDs: [skillID], agentIDs: [agentID])
            }
            stagedSkillChanges.removeValue(forKey: key)
            await refreshSkills()
            await refreshAgents()
            if !res.errors.isEmpty {
                showToast(res.errors.first ?? L("操作失败"), symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            } else if res.okCount == 0 && !res.skipped.isEmpty {
                showToast(L("未执行：%@（受保护或与中央库不同）", res.skipped.joined(separator: ", ")), symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func deploySkillToEnabledAgents(_ skill: AISkillSummary) async {
        guard let client else { return }
        let targets = enabledWritableSkillAgents.map(\.id)
        guard !targets.isEmpty else {
            showToast(L("暂无已启用的可写 Skill Agent，请前往「Agent 设置」开启"), symbol: "exclamationmark.triangle.fill", tint: .orange)
            return
        }
        busySkillRows.insert(skill.id)
        defer { busySkillRows.remove(skill.id) }
        do {
            let res = try await client.deployEnabledSkills(skillIDs: [skill.id], agentIDs: targets)
            await refreshSkills()
            await refreshAgents()
            if !res.errors.isEmpty {
                showToast(res.errors.first ?? L("部署失败"), symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            } else {
                showToast(L("已将 %@ 一键部署到 %ld 个 Agent", skill.name, res.okCount), symbol: "checkmark.circle.fill", tint: .green)
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func undeploySkillFromEnabledAgents(_ skill: AISkillSummary) async {
        guard let client else { return }
        let targets = enabledWritableSkillAgents.map(\.id)
        guard !targets.isEmpty else { return }
        busySkillRows.insert(skill.id)
        defer { busySkillRows.remove(skill.id) }
        do {
            let res = try await client.undeploySkills(skillIDs: [skill.id], agentIDs: targets)
            await refreshSkills()
            await refreshAgents()
            if !res.errors.isEmpty {
                showToast(res.errors.first ?? L("取消部署失败"), symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            } else if res.okCount == 0 && !res.skipped.isEmpty {
                showToast(L("未移除任何部署（跳过 %ld 项受保护条目）", res.skipped.count), symbol: "exclamationmark.triangle.fill", tint: .orange)
            } else {
                showToast(L("已从 %ld 个 Agent 取消部署 %@", res.okCount, skill.name), symbol: "checkmark.circle.fill", tint: .blue)
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func deployAllSkillsToEnabledAgents() async {
        guard let client else { return }
        let targets = enabledWritableSkillAgents.map(\.id)
        guard !targets.isEmpty else {
            showToast(L("暂无已启用的可写 Skill Agent，请前往「Agent 设置」开启"), symbol: "exclamationmark.triangle.fill", tint: .orange)
            return
        }
        isApplyingSkills = true
        defer { isApplyingSkills = false }
        do {
            let res = try await client.deployEnabledSkills(skillIDs: [], agentIDs: targets)
            await refreshSkills()
            await refreshAgents()
            let msg = L("已一键部署 %ld 项（跳过 %ld，失败 %ld）", res.okCount, res.skipped.count, res.errors.count)
            showToast(msg, symbol: res.errors.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", tint: res.errors.isEmpty ? .green : .orange, isError: !res.errors.isEmpty)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func deleteSkill(_ skill: AISkillSummary) async -> Bool {
        guard let client else { return false }
        busySkillRows.insert(skill.id)
        defer { busySkillRows.remove(skill.id) }
        do {
            let res = try await client.deleteSkill(id: skill.id)
            if selectedSkillID == skill.id {
                selectedSkillID = nil
                selectedSkillDetail = nil
            }
            await refreshSkills()
            await refreshAgents()
            var msg = L("已删除 Skill：%@（清理 %ld 个 Agent）", skill.name, res.removedFromAgents.count)
            if !res.readonlySources.isEmpty {
                msg += L(" · 只读源仍保留：%@", res.readonlySources.joined(separator: ", "))
            }
            if !res.skippedAgents.isEmpty {
                msg += L(" · 已跳过本地修改目录：%ld", res.skippedAgents.count)
            }
            showToast(msg, symbol: "trash.fill", tint: res.skippedAgents.isEmpty ? .green : .orange)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func deleteUnmanagedSkill(_ item: AIUnmanagedSkill) async -> Bool {
        guard let client else { return false }
        do {
            _ = try await client.deleteUnmanagedSkill(agentID: item.agentID, slug: item.slug, path: item.path)
            await refreshSkills()
            await refreshAgents()
            showToast(L("已备份并删除未纳管 Skill：%@", item.name), symbol: "trash.fill", tint: .secondary)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func adoptAllUnmanagedSkills() async {
        guard let client else { return }
        isApplyingSkills = true
        defer { isApplyingSkills = false }
        do {
            let res = try await client.adoptSkillsBatch(allUnmanaged: true, skipExisting: true, relinkWritable: true)
            await refreshSkills()
            let msg = L("批量纳管完成：新增 %ld，跳过 %ld，失败 %ld", res.adoptedCount, res.skippedCount, res.failed.count)
            showToast(msg, symbol: res.failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", tint: res.failed.isEmpty ? .green : .orange, isError: !res.failed.isEmpty)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func resolveAllSkillConflicts(onlyBroken: Bool) async {
        guard let client else { return }
        isApplyingSkills = true
        defer { isApplyingSkills = false }
        do {
            let res = try await client.resolveSkillsBatch(resolution: .useLibrary, onlyBroken: onlyBroken)
            await refreshSkills()
            let msg = L("批量修复完成：修复 %ld，跳过 %ld，失败 %ld", res.resolvedCount, res.skippedCount, res.failed.count)
            showToast(msg, symbol: res.failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", tint: res.failed.isEmpty ? .green : .orange, isError: !res.failed.isEmpty)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func setAllSkillsPaused(_ paused: Bool) async {
        guard let client else { return }
        isApplyingSkills = true
        defer { isApplyingSkills = false }
        do {
            let res = try await client.pauseSkillsBatch(skillIDs: [], pausedHere: paused)
            await refreshSkills()
            let msg = paused
                ? L("已批量暂停 %ld 个技能", res.updatedCount)
                : L("已批量启用 %ld 个技能", res.updatedCount)
            showToast(msg, symbol: "checkmark.circle.fill", tint: .blue)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func loadDiscoverSkills(reset: Bool = true, forceRefresh: Bool = false) async {
        guard let client else { return }
        if reset {
            discoverPage = 0
            isLoadingDiscover = true
            discoverError = nil
        } else {
            guard discoverHasMore, !isLoadingMoreDiscover, !isLoadingDiscover else { return }
            isLoadingMoreDiscover = true
        }
        defer {
            isLoadingDiscover = false
            isLoadingMoreDiscover = false
        }
        let targetPage = reset ? 0 : (discoverPage + 1)
        do {
            let res = try await client.discoverSkills(
                tab: discoverTab,
                query: discoverQuery,
                page: targetPage,
                limit: 30,
                refresh: forceRefresh
            )
            if reset {
                discoverItems = res.items
            } else {
                let existing = Set(discoverItems.map(\.id))
                discoverItems.append(contentsOf: res.items.filter { !existing.contains($0.id) })
            }
            discoverTotal = res.total
            discoverPage = res.page
            discoverHasMore = res.hasMore
            discoverExpandedQuery = res.expandedQuery
        } catch {
            discoverError = error.localizedDescription
        }
    }

    func loadMoreDiscoverSkills() async {
        await loadDiscoverSkills(reset: false, forceRefresh: false)
    }

    func installRemoteSkill(_ item: AIDiscoverSkillItem) async {
        guard let client else { return }
        installingRemoteSkillKeys.insert(item.id)
        defer { installingRemoteSkillKeys.remove(item.id) }
        do {
            let installed = try await client.installRemoteSkill(source: item.source, skillID: item.skillID)
            await refreshSkills()
            discoverItems = discoverItems.map { cur in
                if cur.id == item.id {
                    return AIDiscoverSkillItem(
                        source: cur.source,
                        skillID: cur.skillID,
                        name: cur.name,
                        installs: cur.installs,
                        weeklyInstalls: cur.weeklyInstalls,
                        isOfficial: cur.isOfficial,
                        reputationTier: cur.reputationTier,
                        skillsShURL: cur.skillsShURL,
                        alreadyInstalled: true,
                        installedSlug: installed.id
                    )
                }
                return cur
            }
            showToast(L("已安装远程技能：%@", installed.name), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func checkSkillUpdates(skillIDs: [String] = []) async {
        guard let client else { return }
        isCheckingSkillUpdates = true
        defer { isCheckingSkillUpdates = false }
        do {
            let res = try await client.checkSkillUpdates(skillIDs: skillIDs)
            await refreshSkills()
            if res.rateLimited {
                showToast(res.rateLimitMessage ?? L("GitHub 速率受限，请稍后重试。"), symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
            } else {
                showToast(L("已检查 %ld 个技能，发现 %ld 个可更新", res.checkedCount, res.updatesAvailableCount), symbol: "checkmark.circle.fill", tint: res.updatesAvailableCount > 0 ? .blue : .green)
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func loadSkillVersions(id: String) async {
        guard let client else { return }
        isLoadingSkillVersions = true
        defer { isLoadingSkillVersions = false }
        do {
            selectedSkillVersions = try await client.fetchSkillVersions(id: id)
        } catch {
            selectedSkillVersions = nil
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    enum SwitchVersionOutcome {
        case succeeded
        case needsLocalEditsConfirmation
        case failed
    }

    func switchSkillVersion(id: String, targetRef: String, forceReplaceEdits: Bool) async -> SwitchVersionOutcome {
        guard let client else { return .failed }
        switchingSkillIDs.insert(id)
        defer { switchingSkillIDs.remove(id) }
        do {
            let updated = try await client.switchSkillVersion(id: id, targetRef: targetRef, forceReplaceEdits: forceReplaceEdits)
            await refreshSkills()
            await loadSkillVersions(id: id)
            let label = updated.shortVersionBadge ?? String(targetRef.prefix(7))
            showToast(L("已切换 %@ 到版本 %@", updated.name, label), symbol: "checkmark.circle.fill", tint: .green)
            return .succeeded
        } catch let err as PrismAIClientError where err.isLocalEditsConflict {
            return .needsLocalEditsConfirmation
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return .failed
        }
    }

    func updateAllSkills(forceReplaceEdits: Bool = false) async {
        guard let client else { return }
        isApplyingSkills = true
        defer { isApplyingSkills = false }
        do {
            let res = try await client.updateAllSkills(forceReplaceEdits: forceReplaceEdits)
            await refreshSkills()
            let msg = L("批量更新完成：已升级 %ld，跳过本地修改 %ld，失败 %ld", res.updatedIDs.count, res.skippedLocalEdits.count, res.failed.count)
            showToast(msg, symbol: res.failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", tint: res.failed.isEmpty ? .green : .orange, isError: !res.failed.isEmpty)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    // MARK: - Phase 2: MCP Actions

    func refreshMCP() async {
        guard let client else { return }
        isLoadingMCP = true
        defer { isLoadingMCP = false }
        async let srvTask = try? client.fetchMCPServers()
        async let discTask = try? client.fetchMCPDiscovered()
        async let bakTask = try? client.fetchMCPBackups()
        if let (servers, backend) = await srvTask {
            mcpServers = servers
            mcpSecretBackend = backend
        }
        if let disc = await discTask {
            mcpDiscovered = disc.servers
            mcpConfigWarnings = disc.configWarnings
            mcpSecretBackend = disc.secretBackend
        }
        if let backups = await bakTask {
            mcpBackups = backups
        }
    }

    func saveMCPServer(existingID: String?, payload: [String: Any], secretUpdates: [(key: String, value: String, scope: String)]) async -> Bool {
        guard let client else { return false }
        do {
            let record: AIMCPServerRecord
            if let existingID {
                record = try await client.patchMCPServer(id: existingID, payload: payload)
            } else {
                record = try await client.createMCPServer(payload)
            }
            for item in secretUpdates where !item.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = try await client.setMCPSecret(serverID: record.id, key: item.key, value: item.value, scope: item.scope)
            }
            await refreshMCP()
            showToast(L("已保存 MCP 服务：%@", record.name), symbol: "checkmark.circle.fill", tint: .green)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func toggleMCPEnabled(_ srv: AIMCPServerRecord) async {
        await setMCPEnabled(srv, enabled: !srv.enabled)
    }

    func setMCPEnabled(_ srv: AIMCPServerRecord, enabled: Bool) async {
        guard let client else { return }
        do {
            _ = try await client.patchMCPServer(id: srv.id, payload: ["enabled": enabled])
            await refreshMCP()
            showToast(enabled ? L("已启用 %@", srv.name) : L("已暂停 %@", srv.name), symbol: "checkmark.circle.fill", tint: .blue)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func importAllDiscoveredMCP(migratePlaintext: Bool = true) async -> Bool {
        guard let client else { return false }
        isRunningMCPBatch = true
        defer { isRunningMCPBatch = false }
        do {
            let res = try await client.importMCPBatch(migratePlaintext: migratePlaintext)
            await refreshMCP()
            let msg = L("批量导入完成：新增 %ld，合并 %ld，迁入密钥 %ld", res.importedCount, res.mergedCount, res.migratedSecretsCount)
            showToast(msg, symbol: res.errors.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", tint: res.errors.isEmpty ? .green : .orange, isError: !res.errors.isEmpty)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func setAllMCPEnabled(_ enabled: Bool) async {
        guard let client else { return }
        isRunningMCPBatch = true
        defer { isRunningMCPBatch = false }
        do {
            let res = try await client.toggleMCPBatch(serverIDs: [], enabled: enabled)
            await refreshMCP()
            let msg = enabled
                ? L("已批量启用 %ld 个 MCP 服务", res.updatedCount)
                : L("已批量暂停 %ld 个 MCP 服务", res.updatedCount)
            showToast(msg, symbol: "checkmark.circle.fill", tint: .blue)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func probeAllMCPServers() async {
        guard let client else { return }
        isRunningMCPBatch = true
        defer { isRunningMCPBatch = false }
        do {
            let res = try await client.probeAllMCPServers()
            await refreshMCP()
            let msg = L("全量探测完成：在线 %ld，失败 %ld", res.okCount, res.failedCount)
            showToast(msg, symbol: res.failedCount == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", tint: res.failedCount == 0 ? .green : .orange, isError: res.failedCount > 0)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func deleteMCPServer(_ srv: AIMCPServerRecord, removeFromAgents: Bool = true) async -> Bool {
        guard let client else { return false }
        busyMCPRows.insert(srv.id)
        defer { busyMCPRows.remove(srv.id) }
        do {
            let res = try await client.deleteMCPServer(id: srv.id, removeFromAgents: removeFromAgents)
            await refreshMCP()
            await refreshAgents()
            var msg = L("已删除 MCP 服务：%@", srv.name)
            if removeFromAgents && !res.removedFromAgents.isEmpty {
                msg += L("（已从 %ld 个工具移除）", res.removedFromAgents.count)
            }
            if !res.readonlySources.isEmpty {
                msg += L(" · 只读源仍保留：%@", res.readonlySources.joined(separator: ", "))
            }
            if !res.errors.isEmpty {
                showToast(L("%@ · %ld 个配置清理失败", msg, res.errors.count), symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
            } else {
                showToast(msg, symbol: "trash.fill", tint: .secondary)
            }
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func toggleMCPServerAgent(_ srv: AIMCPServerRecord, agentID: String, enabled: Bool) async {
        guard let client else { return }
        let key = "\(srv.id)|\(agentID)"
        guard !busyMCPCells.contains(key) else { return }
        busyMCPCells.insert(key)
        defer { busyMCPCells.remove(key) }
        do {
            let res = try await client.setMCPServerAgent(id: srv.id, agentID: agentID, enabled: enabled, syncNow: true)
            await refreshMCP()
            await refreshAgents()
            if !res.errors.isEmpty {
                showToast(res.errors[0].message, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            } else {
                showToast(enabled ? L("已同步 %@ 到 %@", srv.name, agentID) : L("已从 %@ 移除 %@", agentID, srv.name), symbol: "checkmark.circle.fill", tint: enabled ? .green : .blue)
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func setMCPServerEnabledAgents(_ srv: AIMCPServerRecord, assignAll: Bool) async {
        guard let client else { return }
        let enabledIDs = enabledWritableMCPAgents.map(\.id)
        guard !enabledIDs.isEmpty else {
            showToast(L("暂无已启用的可写 MCP Agent，请前往「Agent 设置」开启"), symbol: "exclamationmark.triangle.fill", tint: .orange)
            return
        }
        let enabledSet = Set(enabledIDs)
        let disabledAssigned = srv.agents.filter { !enabledSet.contains($0) }
        let nextList = assignAll ? Array(Set(srv.agents).union(enabledSet)).sorted() : disabledAssigned
        busyMCPRows.insert(srv.id)
        defer { busyMCPRows.remove(srv.id) }
        do {
            let res = try await client.setMCPServerAgentsList(id: srv.id, agentIDs: nextList, syncNow: true)
            await refreshMCP()
            await refreshAgents()
            if !res.errors.isEmpty {
                showToast(res.errors[0].message, symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
            } else {
                showToast(
                    assignAll
                        ? L("已将 %@ 一键同步到 %ld 个工具", srv.name, res.writtenAgents.count)
                        : L("已从 %ld 个工具移除 %@", enabledIDs.count, srv.name),
                    symbol: "checkmark.circle.fill",
                    tint: assignAll ? .green : .blue
                )
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func applyAllMCPToEnabledAgents() async {
        guard let client else { return }
        let targets = enabledWritableMCPAgents.map(\.id)
        guard !targets.isEmpty else {
            showToast(L("暂无已启用的可写 MCP Agent，请前往「Agent 设置」开启"), symbol: "exclamationmark.triangle.fill", tint: .orange)
            return
        }
        isRunningMCPBatch = true
        defer { isRunningMCPBatch = false }
        do {
            let res = try await client.applyEnabledMCP(serverIDs: [], agentIDs: targets)
            await refreshMCP()
            await refreshAgents()
            let msg = L("一键配置 MCP 完成：写入 %ld 个工具，备份 %ld 份，异常 %ld", res.writtenAgents.count, res.backups.count, res.errors.count)
            showToast(msg, symbol: res.errors.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", tint: res.errors.isEmpty ? .green : .orange, isError: !res.errors.isEmpty)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func deleteDiscoveredMCP(_ disc: AIMCPDiscoveredServer) async -> Bool {
        guard let client else { return false }
        do {
            _ = try await client.deleteDiscoveredMCP(sourceAgent: disc.sourceAgent, name: disc.name)
            await refreshMCP()
            await refreshAgents()
            showToast(L("已备份并从 %@ 删除 %@", disc.sourceLabel, disc.name), symbol: "trash.fill", tint: .secondary)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func importDiscoveredMCP(_ disc: AIMCPDiscoveredServer) async {
        guard let client else { return }
        var agents: [String] = []
        if !disc.readonlySource {
            agents.append(disc.sourceAgent)
        }
        var payload: [String: Any] = [
            "name": disc.name,
            "transport": disc.transport.rawValue,
            "enabled": disc.enabled,
            "args": disc.args,
            "env": disc.nonSecretEnv,
            "headers": disc.nonSecretHeaders,
            "agents": agents,
        ]
        if let cmd = disc.command { payload["command"] = cmd }
        if let wd = disc.workingDirectory { payload["working_directory"] = wd }
        if let url = disc.url { payload["url"] = url }
        do {
            let created = try await client.createMCPServer(payload)
            await refreshMCP()
            showToast(L("已导入统一库：%@", created.name), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func migrateMCPPlaintext(_ disc: AIMCPDiscoveredServer) async {
        guard let client else { return }
        do {
            let (srv, keys) = try await client.migrateMCPPlaintext(sourceAgent: disc.sourceAgent, name: disc.name)
            await refreshMCP()
            showToast(L("已将 %@ 的 %ld 个密钥迁入钥匙串", srv.name, keys.count), symbol: "lock.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func probeMCPServer(_ srv: AIMCPServerRecord) async -> AIMCPProbeResult? {
        guard let client else { return nil }
        probingMCPServerIDs.insert(srv.id)
        defer { probingMCPServerIDs.remove(srv.id) }
        do {
            let res = try await client.probeMCPServer(id: srv.id)
            await refreshMCP()
            if res.ok {
                showToast(L("%@ 在线 · %ld ms · %ld 工具", srv.name, res.latencyMs, res.toolCount), symbol: "checkmark.circle.fill", tint: .green)
            } else {
                showToast(res.error ?? L("探测失败"), symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            }
            return res
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return nil
        }
    }

    func loadMCPSyncPreview() async -> Bool {
        guard let client else { return false }
        do {
            mcpSyncDiffs = try await client.previewMCPSync()
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func applyMCPSync() async -> Bool {
        guard let client else { return false }
        isSyncingMCP = true
        defer { isSyncingMCP = false }
        do {
            let res = try await client.applyMCPSync()
            await refreshMCP()
            if res.errors.isEmpty {
                showToast(L("已备份并同步 %ld 个工具配置", res.writtenAgents.count), symbol: "checkmark.circle.fill", tint: .green)
            } else {
                showToast(L("同步完成 %ld 个，跳过异常 %ld 个", res.writtenAgents.count, res.errors.count), symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
            }
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func rollbackMCPBackup(_ backup: AIMCPBackupEntry) async -> Bool {
        guard let client else { return false }
        do {
            let restored = try await client.rollbackMCPBackup(id: backup.id)
            await refreshMCP()
            showToast(L("已回滚 %@", restored.targetPath), symbol: "arrow.uturn.backward.circle.fill", tint: .green)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func loadMCPOpenBotExport(serverID: String) async -> AIMCPOpenBotExport? {
        guard let client else { return nil }
        do {
            let exp = try await client.fetchMCPOpenBotExport(serverID: serverID)
            mcpOpenBotExport = exp
            return exp
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return nil
        }
    }

    // MARK: - Unified Agents Settings Actions

    func refreshAgents() async {
        guard let client else { return }
        isLoadingAgents = true
        defer { isLoadingAgents = false }
        do {
            let resp = try await client.fetchAgents()
            agents = resp.agents
            centralSkillsDir = resp.centralSkillsDir
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func setAgentEnabled(_ agent: AIUnifiedAgentInfo, enabled: Bool) async {
        guard let client else { return }
        do {
            _ = try await client.patchAgent(id: agent.id, enabled: enabled)
            await refreshAgents()
            await refreshSkills()
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func setAgentSkillsMode(_ agent: AIUnifiedAgentInfo, mode: AISkillDeployMode) async {
        guard let client else { return }
        do {
            _ = try await client.patchAgent(id: agent.id, skillsMode: mode)
            await refreshAgents()
            await refreshSkills()
            showToast(L("已将 %@ 部署模式设为%@", agent.name, mode.title), symbol: "checkmark.circle.fill", tint: .blue)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func updateAgentCustomPaths(
        _ agent: AIUnifiedAgentInfo,
        skillsDir: String?,
        mcpConfigPath: String?
    ) async -> Bool {
        guard let client else { return false }
        do {
            let normSkills: String? = skillsDir?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? skillsDir?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            let normMCP: String? = mcpConfigPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? mcpConfigPath?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            _ = try await client.patchAgent(
                id: agent.id,
                customSkillsDir: agent.supportsSkills ? .some(normSkills) : nil,
                customMCPConfigPath: agent.supportsMCP ? .some(normMCP) : nil
            )
            await refreshAgents()
            await refreshSkills()
            await refreshMCP()
            showToast(L("已更新 %@ 路径配置", agent.name), symbol: "checkmark.circle.fill", tint: .green)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func applyAgentsPreset(_ preset: String) async {
        guard let client else { return }
        do {
            let resp = try await client.batchUpdateAgents(preset: preset)
            agents = resp.agents
            await refreshSkills()
            showToast(L("已更新 Agent 启用状态（当前启用 %ld）", enabledAgentsCount), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func createCustomAgent(
        name: String,
        skillsDir: String?,
        mcpConfigPath: String?,
        mcpFormat: String,
        deployMode: AISkillDeployMode
    ) async -> Bool {
        guard let client else { return false }
        do {
            let created = try await client.createCustomAgent(
                name: name,
                enabled: true,
                skillsDir: skillsDir,
                mcpConfigPath: mcpConfigPath,
                mcpFormat: mcpFormat,
                deployMode: deployMode
            )
            await refreshAgents()
            await refreshSkills()
            await refreshMCP()
            showToast(L("已添加自定义 Agent：%@", created.name), symbol: "checkmark.circle.fill", tint: .green)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func deleteCustomAgent(_ agent: AIUnifiedAgentInfo) async -> Bool {
        guard let client else { return false }
        do {
            try await client.deleteCustomAgent(id: agent.id)
            await refreshAgents()
            await refreshSkills()
            await refreshMCP()
            showToast(L("已移除自定义 Agent 记录：%@（未删除磁盘文件）", agent.name), symbol: "trash.fill", tint: .secondary)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func runOneClickSetup(agentIDs: [String] = [], applySkills: Bool, applyMCP: Bool) async -> Bool {
        guard let client else { return false }
        isRunningOneClickSetup = true
        defer { isRunningOneClickSetup = false }
        do {
            let res = try await client.setupAllAgents(agentIDs: agentIDs, applySkills: applySkills, applyMCP: applyMCP)
            await refreshAgents()
            await refreshSkills()
            await refreshMCP()
            let msg = L("一键配置完成：部署 Skill %ld 项，写入 MCP %ld 个工具，备份 %ld 份，错误 %ld", res.skillsDeployedCount, res.mcpWrittenAgents.count, res.mcpBackupCount, res.errors.count)
            showToast(msg, symbol: res.errors.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", tint: res.errors.isEmpty ? .green : .orange, isError: !res.errors.isEmpty)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    // MARK: - Unified Local Model Hub Actions

    func refreshModelHub(runScan: Bool = false) async {
        guard let client else { return }
        if runScan {
            isScanningHub = true
        } else {
            isLoadingHub = true
        }
        defer {
            isLoadingHub = false
            isScanningHub = false
        }
        if runScan {
            do {
                let summary = try await client.scanModelHub()
                hubLastSummary = summary
            } catch {
                showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            }
        }
        async let assetsTask = try? client.fetchModelHubAssets()
        async let unmanagedTask = try? client.fetchModelHubUnmanaged()
        async let healthTask = try? client.fetchModelHubHealth()
        async let settingsTask = try? client.fetchModelHubSettings()

        if let assets = await assetsTask { hubAssets = assets }
        if let unmanaged = await unmanagedTask { hubUnmanaged = unmanaged }
        if let health = await healthTask { hubHealth = health }
        if let settings = await settingsTask { hubSettings = settings }
    }

    func scanModelHubWithToast() async {
        guard let client else { return }
        isScanningHub = true
        defer { isScanningHub = false }
        do {
            let summary = try await client.scanModelHub()
            hubLastSummary = summary
            await refreshModelHub(runScan: false)
            showToast(L("扫描完成：中央库 %ld 项，未纳管 %ld 项，重复 %ld 组", summary.managedCount, summary.unmanagedCount, summary.duplicateGroups), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func selectHubAsset(_ id: String?) async {
        selectedHubAssetID = id
        guard let id, let client else {
            selectedHubAssetDetail = nil
            return
        }
        isLoadingHubDetail = true
        defer { isLoadingHubDetail = false }
        do {
            selectedHubAssetDetail = try await client.fetchModelHubAssetDetail(id: id)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func adoptHubAssets(paths: [String], mode: String? = nil, allowCrossVolumeCopy: Bool = false) async {
        guard let client, !paths.isEmpty else { return }
        do {
            let res = try await client.adoptModelHubAssets(paths: paths, mode: mode, allowCrossVolumeCopy: allowCrossVolumeCopy)
            await refreshModelHub(runScan: false)
            let msg = L("已纳管 %ld 项模型（跳过 %ld）", res.adopted.count, res.skipped.count)
            showToast(msg, symbol: "checkmark.circle.fill", tint: .green)
        } catch let err as PrismAIClientError where err.isCrossVolumeCopy {
            pendingCrossVolumeAdopt = AIPendingCrossVolumeAdopt(paths: paths, mode: mode ?? "clone_zero_copy")
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func adoptAllUnmanaged() async {
        let paths = hubUnmanaged.map(\.canonicalPath)
        guard !paths.isEmpty else {
            showToast(L("当前没有未纳管的模型"), symbol: "info.circle.fill", tint: .secondary)
            return
        }
        await adoptHubAssets(paths: paths, mode: nil, allowCrossVolumeCopy: false)
    }

    func ignoreHubUnmanaged(path: String) async {
        guard let client else { return }
        do {
            try await client.ignoreModelHubUnmanaged(path: path)
            hubUnmanaged.removeAll { $0.canonicalPath == path }
            showToast(L("已忽略该未纳管模型"), symbol: "eye.slash", tint: .secondary)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func toggleHubAsset(_ asset: AIModelHubAsset, enabled: Bool) async {
        guard let client else { return }
        busyHubAssetIDs.insert(asset.id)
        defer { busyHubAssetIDs.remove(asset.id) }
        do {
            let updated = try await client.toggleModelHubAsset(id: asset.id, enabled: enabled)
            if let idx = hubAssets.firstIndex(where: { $0.id == updated.id }) {
                hubAssets[idx] = updated
            }
            if selectedHubAssetID == updated.id {
                await selectHubAsset(updated.id)
            }
            showToast(enabled ? L("已启用共享（物理文件未改动）") : L("已暂停对外共享（物理文件保留完好）"), symbol: enabled ? "checkmark.circle.fill" : "pause.circle", tint: enabled ? .green : .secondary)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func setHubShare(assetID: String, toolID: String, shared: Bool, allowCrossVolumeCopy: Bool = false) async {
        guard let client else { return }
        let cellKey = "\(assetID)::\(toolID)"
        busyHubShareCells.insert(cellKey)
        defer { busyHubShareCells.remove(cellKey) }
        do {
            if shared {
                _ = try await client.shareModelHubAsset(id: assetID, toolID: toolID, allowCrossVolumeCopy: allowCrossVolumeCopy)
                showToast(L("已开启零拷贝共享：%@", AIModelHubAsset.toolDisplayName(toolID)), symbol: "checkmark.circle.fill", tint: .green)
            } else {
                try await client.unshareModelHubAsset(id: assetID, toolID: toolID)
                showToast(L("已解除工具共享：%@", AIModelHubAsset.toolDisplayName(toolID)), symbol: "link.badge.minus", tint: .secondary)
            }
            await refreshModelHub(runScan: false)
            if selectedHubAssetID == assetID {
                await selectHubAsset(assetID)
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func openDedupePreview() async {
        guard let client else { return }
        do {
            let preview = try await client.previewModelHubDedupe()
            if preview.groups.isEmpty {
                showToast(L("未发现可去重的重复权重文件"), symbol: "checkmark.circle.fill", tint: .green)
            } else {
                pendingDedupePreview = preview
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func confirmApplyDedupe(planID: String) async {
        guard let client else { return }
        pendingDedupePreview = nil
        do {
            let res = try await client.applyModelHubDedupe(planID: planID)
            await refreshModelHub(runScan: false)
            showToast(L("去重完成：替换 %ld 处，预计节省 %@", res.replacedCount, CleanerByteFormatter.format(res.freedBytes)), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func cleanupHubPartials(paths: [String] = [], ignoreQuietWindow: Bool = false) async {
        guard let client else { return }
        do {
            let res = try await client.cleanupModelHubPartials(paths: paths, ignoreQuietWindow: ignoreQuietWindow)
            await refreshModelHub(runScan: false)
            let msg = L("已将 %ld 个残余分片移入废纸篓（释放 %@，跳过 %ld）", res.trashedPaths.count, CleanerByteFormatter.format(res.freedBytes), res.skipped.count)
            showToast(msg, symbol: res.trashedPaths.isEmpty ? "info.circle.fill" : "trash", tint: res.trashedPaths.isEmpty ? .secondary : .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func requestDeleteHubAsset(_ asset: AIModelHubAsset) async {
        guard let client else { return }
        do {
            let detail = try await client.fetchModelHubAssetDetail(id: asset.id)
            pendingHubDelete = AIPendingHubDelete(asset: detail.asset, preview: detail.deletePreview)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func confirmDeleteHubAsset(_ pending: AIPendingHubDelete, unlinkOnly: Bool) async {
        guard let client else { return }
        pendingHubDelete = nil
        do {
            let res = try await client.deleteModelHubAsset(id: pending.asset.id, confirmToken: pending.preview.confirmToken, unlinkOnly: unlinkOnly)
            if selectedHubAssetID == pending.asset.id {
                selectedHubAssetID = nil
                selectedHubAssetDetail = nil
            }
            await refreshModelHub(runScan: false)
            await refreshModelsOnly()
            showToast(res.freedHint, symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func addCustomScanDir(path: String, readonly: Bool) async {
        guard let client else { return }
        var dirs = hubSettings?.customScanDirs ?? []
        if !dirs.contains(where: { $0.path == path }) {
            dirs.append(AIModelHubCustomScanDir(path: path, readonly: readonly, enabled: true))
        }
        let encoded: [[String: Any]] = dirs.map { ["path": $0.path, "readonly": $0.readonly, "enabled": $0.enabled] }
        do {
            hubSettings = try await client.patchModelHubSettings(["custom_scan_dirs": encoded])
            await scanModelHubWithToast()
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func removeCustomScanDir(path: String) async {
        guard let client else { return }
        let dirs = (hubSettings?.customScanDirs ?? []).filter { $0.path != path }
        let encoded: [[String: Any]] = dirs.map { ["path": $0.path, "readonly": $0.readonly, "enabled": $0.enabled] }
        do {
            hubSettings = try await client.patchModelHubSettings(["custom_scan_dirs": encoded])
            await refreshModelHub(runScan: false)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func updateHubOfflinePolicy(_ policy: String) async {
        guard let client else { return }
        do {
            hubSettings = try await client.patchModelHubSettings(["offline_volume_policy": policy])
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func previewHubMigration(targetRoot: String) async {
        guard let client else { return }
        do {
            hubMigrationPlan = try await client.previewModelHubMigration(targetRoot: targetRoot)
        } catch {
            hubMigrationPlan = nil
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func applyHubMigration(targetRoot: String) async -> Bool {
        guard let client else { return false }
        isMigratingHub = true
        defer { isMigratingHub = false }
        do {
            let res = try await client.applyModelHubMigration(targetRoot: targetRoot)
            hubMigrationPlan = nil
            await refreshModelHub(runScan: true)
            showToast(L("迁移完成：已校验 %@（%ld 项）", CleanerByteFormatter.format(res.verifiedBytes), res.movedAssets), symbol: "checkmark.circle.fill", tint: .green)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    // MARK: - Memory & Sessions v2.0 Actions

    func refreshMemoryAndSessions() async {
        guard let client else { return }
        isLoadingMemory = true
        defer { isLoadingMemory = false }
        async let blocksTask = try? client.fetchCoreBlocks()
        async let entriesTask = try? client.fetchMemoryEntries()
        async let conflictsTask = try? client.fetchMemoryConflicts()
        async let stagingTask = try? client.fetchMemoryStaging()
        async let batchesTask = try? client.fetchMemorySyncBatches()
        async let sourcesTask = try? client.fetchSessionSources()
        async let hitsTask = try? client.searchSessions()
        async let rulesTask = try? client.fetchRuleBridgeTargets(includeWhy: ruleIncludeWhy)
        async let mcpTask = try? client.fetchMemoryMCPTargets()
        async let snipTask = try? client.fetchMemoryMCPSnippets()
        async let wikiTask = try? client.fetchWikiBridgeStatus()
        async let hintTask = try? client.fetchPhase4Hint()

        if let b = await blocksTask { coreBlocksResponse = b }
        if let e = await entriesTask { memoryEntries = e }
        if let c = await conflictsTask { memoryConflicts = c }
        if let s = await stagingTask { memoryStagingItems = s }
        if let sb = await batchesTask { memorySyncBatches = sb }
        if let ss = await sourcesTask { sessionSources = ss }
        if let sh = await hitsTask { sessionHits = sh }
        if let r = await rulesTask { ruleBridgeTargets = r }
        if let m = await mcpTask { memoryMCPTargets = m }
        if let sn = await snipTask { memoryMCPSnippets = sn }
        if let w = await wikiTask { wikiBridgeStatus = w }
        if let h = await hintTask { phase4Hint = h }
    }

    private func refreshCoreBlocksOnly() async {
        guard let client, let b = try? await client.fetchCoreBlocks() else { return }
        coreBlocksResponse = b
    }

    private func refreshMemoryStagingOnly() async {
        guard let client, let s = try? await client.fetchMemoryStaging() else { return }
        memoryStagingItems = s
    }

    private func refreshMemoryConflictsOnly() async {
        guard let client, let c = try? await client.fetchMemoryConflicts() else { return }
        memoryConflicts = c
    }

    private func refreshSessionsOnly() async {
        guard let client else { return }
        if let ss = try? await client.fetchSessionSources() { sessionSources = ss }
        if let sh = try? await client.searchSessions(query: activeSessionQuery, days: activeSessionDays) { sessionHits = sh }
    }

    static func hasPendingInitialSessionScan(in sources: [AISessionSource]) -> Bool {
        sources.contains { src in
            guard src.enabled else { return false }
            if src.isExportOnly && src.exportPaths.isEmpty { return false }
            return src.lastScanAt == nil
        }
    }

    func createCoreBlock(label: String, content: String, scopeKind: String = "global", scopeKey: String = "", userLocked: Bool = false, privacyTag: String = "syncable") async {
        guard let client else { return }
        do {
            _ = try await client.createCoreBlock(label: label, scopeKind: scopeKind, scopeKey: scopeKey, content: content, byteLimit: 1536, userLocked: userLocked, privacyTag: privacyTag)
            await refreshCoreBlocksOnly()
            showToast(L("已保存核心记忆块：%@", label), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func patchCoreBlock(id: String, patch: [String: Any]) async {
        guard let client else { return }
        do {
            _ = try await client.patchCoreBlock(id: id, patch: patch)
            await refreshCoreBlocksOnly()
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func deleteCoreBlock(id: String, promoteToTier1: Bool) async {
        guard let client else { return }
        do {
            try await client.deleteCoreBlock(id: id, promoteToTier1: promoteToTier1)
            await refreshCoreBlocksOnly()
            if promoteToTier1 {
                await searchMemoryVault()
                showToast(L("已转存至记忆库"), symbol: "arrow.right.circle.fill", tint: .green)
            } else {
                showToast(L("已删除核心记忆块"), symbol: "trash.fill", tint: .secondary)
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func searchMemoryVault(query: String = "", scopeKind: String? = nil, kind: String? = nil, asOf: String? = nil) async {
        guard let client else { return }
        do {
            memoryEntries = try await client.fetchMemoryEntries(query: query, scopeKind: scopeKind, kind: kind, asOf: asOf)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func selectMemoryEntry(_ id: String) async {
        guard let client else { return }
        selectedMemoryID = id
        do {
            selectedMemoryDetail = try await client.fetchMemoryDetail(id: id)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func createMemoryEntry(title: String, content: String, why: String, kind: String, scopeKind: String, scopeKey: String, pinned: Bool, privacyTag: String) async -> Bool {
        guard let client else { return false }
        do {
            let res = try await client.createMemoryEntry(payload: [
                "title": title,
                "content": content,
                "why": why,
                "kind": kind,
                "scope_kind": scopeKind,
                "scope_key": scopeKey,
                "pinned": pinned,
                "privacy_tag": privacyTag,
                "origin": "manual",
            ])
            if res.staged {
                await refreshMemoryStagingOnly()
                showToast(L("命中风险提示，已转入待审收件箱"), symbol: "shield.lefthalf.filled", tint: .orange)
            } else {
                await searchMemoryVault()
                if let e = res.entry { selectedMemoryID = e.id }
                showToast(L("已新增记忆：%@", title), symbol: "checkmark.circle.fill", tint: .green)
            }
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func supersedeMemoryEntry(oldID: String, title: String, content: String, why: String) async -> Bool {
        guard let client else { return false }
        do {
            let next = try await client.supersedeMemoryEntry(id: oldID, payload: [
                "title": title,
                "content": content,
                "why": why,
            ])
            await searchMemoryVault()
            await selectMemoryEntry(next.id)
            showToast(L("已生成演化新版本，旧版保留历史"), symbol: "clock.arrow.circlepath", tint: .green)
            return true
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func patchMemoryEntry(id: String, patch: [String: Any]) async {
        guard let client else { return }
        do {
            let updated = try await client.patchMemoryEntry(id: id, patch: patch)
            if let idx = memoryEntries.firstIndex(where: { $0.id == id }) {
                memoryEntries[idx] = updated
            }
            if selectedMemoryID == id {
                await selectMemoryEntry(id)
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func deleteMemoryEntry(id: String) async {
        guard let client else { return }
        do {
            try await client.deleteMemoryEntry(id: id)
            memoryEntries.removeAll { $0.id == id }
            if selectedMemoryID == id {
                selectedMemoryID = nil
                selectedMemoryDetail = nil
            }
            showToast(L("已软删除记忆（90 天墓碑保留）"), symbol: "trash.fill", tint: .secondary)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func resolveMemoryConflict(conflictID: String, action: String, mergedTitle: String? = nil, mergedContent: String? = nil) async {
        guard let client else { return }
        do {
            let resolved = try await client.resolveMemoryConflict(conflictID: conflictID, action: action, mergedTitle: mergedTitle, mergedContent: mergedContent)
            await refreshMemoryConflictsOnly()
            await searchMemoryVault()
            await selectMemoryEntry(resolved.id)
            showToast(L("已解决并发冲突"), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func decideStaging(id: String, action: String, editedTitle: String? = nil, editedContent: String? = nil) async {
        guard let client else { return }
        var obj: [String: Any] = ["action": action]
        if let editedTitle { obj["edited_title"] = editedTitle }
        if let editedContent { obj["edited_content"] = editedContent }
        do {
            _ = try await client.decideMemoryStaging(stagingID: id, payload: obj)
            await refreshMemoryStagingOnly()
            if action != "reject" {
                await searchMemoryVault()
                await refreshCoreBlocksOnly()
            }
            showToast(action == "reject" ? L("已拒绝提案") : L("已批准并入库"), symbol: "checkmark.circle.fill", tint: action == "reject" ? .secondary : .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func approveSafeStagingBatch() async {
        guard let client else { return }
        do {
            let res = try await client.approveSafeMemoryStagingBatch()
            await refreshMemoryStagingOnly()
            await searchMemoryVault()
            showToast(L("已通过 %ld 条零风险提案，跳过 %ld 条含风险提示项", res.approvedCount, res.skippedCount), symbol: "checkmark.shield.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func rollbackSyncBatch(_ batchID: String) async {
        guard let client else { return }
        do {
            _ = try await client.rollbackMemorySyncBatch(batchID: batchID)
            await refreshMemoryAndSessions()
            showToast(L("已回滚该同步批次至合入前状态"), symbol: "arrow.uturn.backward.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func toggleSessionSource(toolID: String, enabled: Bool, clearCache: Bool = false, exportPaths: [String]? = nil) async {
        guard let client else { return }
        var patch: [String: Any] = ["enabled": enabled, "clear_cache_on_disable": clearCache]
        if let exportPaths { patch["export_paths"] = exportPaths }
        do {
            let updated = try await client.patchSessionSource(toolID: toolID, patch: patch)
            await refreshSessionsOnly()
            if enabled && (!updated.isExportOnly || !updated.exportPaths.isEmpty) {
                await scanAuthorizedSessions()
            }
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func scanAuthorizedSessionsIfNeeded() async {
        guard !isScanningSessions else { return }
        if sessionSources.isEmpty {
            await refreshSessionsOnly()
        }
        guard Self.hasPendingInitialSessionScan(in: sessionSources) else { return }
        await scanAuthorizedSessions()
    }

    func scanAuthorizedSessions() async {
        guard let client else { return }
        isScanningSessions = true
        defer { isScanningSessions = false }
        do {
            let rep = try await client.scanSessions()
            await refreshSessionsOnly()
            showToast(L("扫描完成：%ld 工具 / %ld 会话（跳过 %ld 项黑名单）", rep.scannedTools, rep.indexedSessions, rep.skippedBlacklisted), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func rebuildSessionsCache() async {
        guard let client else { return }
        do {
            try await client.rebuildSessionsCache()
            selectedSessionID = nil
            selectedSessionDetail = nil
            selectedSessionHandoff = nil
            activeSessionQuery = ""
            activeSessionDays = nil
            await refreshSessionsOnly()
            showToast(L("已重建会话索引缓存（原工具日志与记忆库零影响）"), symbol: "arrow.clockwise.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func searchSessions(query: String = "", days: Int? = nil) async {
        guard let client else { return }
        activeSessionQuery = query
        activeSessionDays = days
        do {
            sessionHits = try await client.searchSessions(query: query, days: days)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func selectSession(_ id: String) async {
        guard let client else { return }
        selectedSessionID = id
        selectedSessionHandoff = nil
        do {
            selectedSessionDetail = try await client.fetchSessionDetail(id: id)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func generateSessionHandoff(id: String, mode: String = "deterministic") async {
        guard let client else { return }
        isGeneratingHandoff = true
        defer { isGeneratingHandoff = false }
        do {
            selectedSessionHandoff = try await client.generateSessionHandoff(id: id, mode: mode, redactPaths: true)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func promoteSessionToStaging(id: String) async {
        guard let client else { return }
        do {
            _ = try await client.promoteSessionToStaging(id: id)
            await refreshMemoryStagingOnly()
            showToast(L("已将关键决策投递至待审收件箱"), symbol: "tray.and.arrow.down.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func refreshRuleBridgeTargets() async {
        guard let client, let r = try? await client.fetchRuleBridgeTargets(includeWhy: ruleIncludeWhy) else { return }
        ruleBridgeTargets = r
    }

    func previewRuleBridge(paths: [String]) async {
        guard let client else { return }
        do {
            pendingRulePreview = try await client.previewRuleBridge(targetPaths: paths, includeWhy: ruleIncludeWhy)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func applyRuleBridge(_ preview: AIRuleBridgePreviewResponse) async {
        guard let client else { return }
        do {
            try await client.applyRuleBridge(targetPaths: preview.diffs.map(\.path), confirmToken: preview.confirmToken, includeWhy: preview.includeWhy)
            pendingRulePreview = nil
            await refreshRuleBridgeTargets()
            showToast(L("已备份并原子写回托管记忆块"), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func toggleMemoryMCPInstall(agentID: String, remove: Bool) async {
        guard let client else { return }
        do {
            try await client.installMemoryMCP(agentID: agentID, remove: remove)
            if let m = try? await client.fetchMemoryMCPTargets() {
                memoryMCPTargets = m
            }
            showToast(remove ? L("已从 %@ 移除 Memory MCP", agentID) : L("已为 %@ 接入 Memory MCP", agentID), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    // MARK: - Wave 2B LAN Secure Sync Actions

    func refreshLanSync() async {
        guard let client else { return }
        async let stTask = try? client.fetchSyncStatus()
        async let peersTask = try? client.fetchSyncPeers()
        async let heldTask = try? client.fetchSyncHeldItems()
        async let auditTask = try? client.fetchSyncAudit(limit: 100)
        if let st = await stTask { syncStatus = st }
        if let peers = await peersTask { syncPeers = peers }
        if let held = await heldTask { syncHeldItems = held }
        if let audit = await auditTask { syncAuditEntries = audit }
    }

    func refreshLanSyncPeersOnly() async {
        guard let client else { return }
        if let peers = try? await client.fetchSyncPeers() { syncPeers = peers }
        if let st = try? await client.fetchSyncStatus() { syncStatus = st }
    }

    func updateSyncSettings(_ patch: [String: Any]) async {
        guard let client else { return }
        do {
            syncStatus = try await client.patchSyncSettings(patch)
            await refreshLanSyncPeersOnly()
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func panicLockLanSync() async {
        guard let client else { return }
        do {
            syncStatus = try await client.panicLockSync()
            syncActivePairingHost = nil
            syncActivePairingJoin = nil
            syncPairingPhase = nil
            syncPairingSASCode = nil
            syncPairingSASWords = []
            syncPairingError = nil
            await refreshLanSync()
            showToast(L("已紧急冻结局域网同步并断开全部连接"), symbol: "hand.raised.shield.fill", tint: .red)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func hostSyncPairing() async {
        guard let client else { return }
        isStartingSyncPairingHost = true
        defer { isStartingSyncPairingHost = false }
        syncPairingError = nil
        syncPairingSASCode = nil
        syncPairingSASWords = []
        syncPairingPeerName = nil
        do {
            syncActivePairingHost = try await client.hostSyncPairing()
            syncPairingPhase = "hosting"
        } catch {
            syncActivePairingHost = nil
            let friendly = AILanSyncValidator.friendlyPairingError(error.localizedDescription)
            syncPairingError = friendly
            showToast(friendly, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func joinSyncPairing(
        endpoint: String,
        pin: String,
        qrSecret: String
    ) async {
        guard let client else { return }
        syncPairingError = nil
        do {
            let resp = try await client.joinSyncPairing(
                endpoint: endpoint,
                pin: pin,
                qrSecret: qrSecret
            )
            syncActivePairingJoin = resp
            syncPairingPhase = "awaiting_confirmation"
            syncPairingSASCode = resp.sasCode
            syncPairingSASWords = resp.sasWords
            syncPairingPeerName = resp.peerName
        } catch {
            let friendly = AILanSyncValidator.friendlyPairingError(error.localizedDescription)
            syncPairingError = friendly
            showToast(friendly, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func confirmSyncPairing(
        sessionID: String,
        sasConfirmed: Bool,
        preset: String
    ) async -> Bool {
        guard let client else { return false }
        do {
            let resp = try await client.confirmSyncPairing(
                sessionID: sessionID,
                sasConfirmed: sasConfirmed,
                preset: preset
            )
            syncActivePairingHost = nil
            syncActivePairingJoin = nil
            syncPairingPhase = nil
            syncPairingSASCode = nil
            syncPairingSASWords = []
            await refreshLanSync()
            if resp.confirmed {
                showToast(L("已完成零信任配对，正在后台同步…"), symbol: "checkmark.shield.fill", tint: .green)
            }
            return resp.confirmed
        } catch {
            let friendly = AILanSyncValidator.friendlyPairingError(error.localizedDescription)
            syncPairingError = friendly
            showToast(friendly, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return false
        }
    }

    func cancelSyncPairing() async {
        guard let client else { return }
        try? await client.cancelSyncPairing()
        isStartingSyncPairingHost = false
        syncActivePairingHost = nil
        syncActivePairingJoin = nil
        syncPairingPhase = nil
        syncPairingSASCode = nil
        syncPairingSASWords = []
        syncPairingError = nil
    }

    func updateSyncPeerPolicy(peerID: String, memoryDirection: String? = nil, sessionsDirection: String? = nil, inboundMemoryMode: String? = nil) async {
        guard let client else { return }
        var patch: [String: Any] = [:]
        if let memoryDirection { patch["memory_direction"] = memoryDirection }
        if let sessionsDirection { patch["sessions_direction"] = sessionsDirection }
        if let inboundMemoryMode { patch["inbound_memory_mode"] = inboundMemoryMode }
        do {
            try await client.patchSyncPeer(id: peerID, patch: patch)
            await refreshLanSyncPeersOnly()
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func syncPeerNow(id: String) async {
        guard let client else { return }
        isSyncingLan = true
        defer { isSyncingLan = false }
        do {
            try await client.syncPeerNow(id: id)
            await refreshLanSync()
            await refreshMemoryAndSessions()
            showToast(L("增量加密同步已完成"), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
        }
    }

    func syncAllPeersNow() async {
        guard let client else { return }
        isSyncingLan = true
        defer { isSyncingLan = false }
        do {
            let count = try await client.syncAllPeersNow()
            await refreshLanSync()
            await refreshMemoryAndSessions()
            showToast(L("已触发 %ld 台在线设备增量同步", count), symbol: "arrow.left.arrow.right", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
        }
    }

    func setSyncPeerPaused(id: String, paused: Bool) async {
        guard let client else { return }
        do {
            if paused {
                try await client.pauseSyncPeer(id: id)
            } else {
                try await client.resumeSyncPeer(id: id)
            }
            await refreshLanSyncPeersOnly()
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func revokeSyncPeer(id: String) async {
        guard let client else { return }
        do {
            try await client.revokeSyncPeer(id: id)
            await refreshLanSync()
            showToast(L("已解除配对并吊销信任（本机历史数据已保留）"), symbol: "checkmark.shield.fill", tint: .secondary)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func rollbackLanSyncBatch(_ batchID: String) async {
        guard let client else { return }
        do {
            try await client.rollbackLanSyncBatch(id: batchID)
            await refreshLanSync()
            await refreshMemoryAndSessions()
            showToast(L("已撤销该直接合并同步批次"), symbol: "arrow.uturn.backward.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func resolveSyncHeldItem(id: String, action: String) async {
        guard let client else { return }
        do {
            _ = try await client.resolveSyncHeldItem(id: id, action: action)
            await refreshLanSync()
            showToast(
                action == "send_redacted" ? L("已脱敏并发送给对端") : L("已标记为仅本机，不再同步"),
                symbol: "checkmark.shield.fill",
                tint: .green
            )
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }
}
