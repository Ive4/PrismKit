// SPDX-License-Identifier: MIT

import Combine
import Foundation

@MainActor
final class AISessionController: ObservableObject {
    static private(set) var isInstantiated = false
    static let shared: AISessionController = {
        isInstantiated = true
        return AISessionController()
    }()

    @Published var sessions: [CanonicalSession] = []
    @Published var selectedSessionID: String? = nil
    @Published var selectedSessionDetail: CanonicalSession? = nil
    @Published var searchQuery: String = ""
    @Published var selectedNodeFilter: String = "all"
    @Published var selectedToolFilter: String = "all"
    @Published var selectedProjectFilter: String = "all"
    @Published var selectedDaysFilter: Int = 0
    @Published var toolStats: [AISessionToolStat] = []
    @Published var nodeStates: [String: AISessionNodeRuntimeState] = [:]
    @Published var tailscalePeers: [TailscaleDiscoveredPeer] = []
    @Published var tailscaleAvailable: Bool = false
    @Published var gatewayRunning: Bool = false
    @Published var gatewayBoundPort: Int = 0
    @Published var gatewayError: String? = nil
    @Published var workerServerRunning: Bool = false
    @Published var activeWorkerPairURI: String? = nil
    @Published var activeWorkerPairCode: String? = nil
    @Published var cliInstalled: Bool = false
    @Published var skillInstalled: Bool = false
    @Published var isSyncing: Bool = false
    @Published var totalSessionCount: Int = 0
    @Published var toast: AISessionToast? = nil

    private let configBox: Locked<AISessionConfig>
    private let store: AISessionStore?
    private let adapters: AISessionAdapters
    private let nodeClient: AISessionNodeClient
    private let gatewayServer = AISessionGatewayServer()
    private var workerServer: AISessionWorkerServer?
    private var started = false
    private var periodicSyncTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?
    var onConfigMutated: ((AISessionConfig) -> Void)?

    var currentConfig: AISessionConfig { configBox.get() }

    init(
        config: AISessionConfig = AISessionConfigStore.load(),
        dataDirectory: URL = AISessionConfigStore.defaultDataDirectory,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.configBox = Locked(config)
        self.adapters = AISessionAdapters(homeDirectory: homeDirectory)
        self.nodeClient = AISessionNodeClient(dataDirectory: dataDirectory)
        self.store = try? AISessionStore(databaseURL: dataDirectory.appendingPathComponent("hub.sqlite"))
        if let store {
            self.workerServer = AISessionWorkerServer(dataDirectory: dataDirectory, store: store)
        }
        self.gatewayServer.delegate = self
        self.gatewayServer.onStateChanged = { [weak self] running, port, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.gatewayRunning = running
                self.gatewayBoundPort = port
                self.gatewayError = error
            }
        }
        refreshInstallStatus()
    }

    // MARK: - Lifecycle

    func startIfNeeded() {
        guard !started else { return }
        started = true
        let cfg = configBox.get()
        applyRuntimeServices(cfg)
        schedulePeriodicSync(minutes: cfg.autoSyncIntervalMinutes, enabled: cfg.enabled)
        Task { [weak self] in
            await self?.refreshLocalAndQuery()
            await self?.refreshTailscalePeers()
        }
    }

    func applyConfig(_ config: AISessionConfig) {
        guard configBox.get() != config else { return }
        configBox.set(config)
        AISessionConfigStore.save(config)
        if started {
            applyRuntimeServices(config)
            schedulePeriodicSync(minutes: config.autoSyncIntervalMinutes, enabled: config.enabled)
        }
        Task { [weak self] in
            await self?.refreshLocalAndQuery()
        }
    }

    private func persistConfig(_ config: AISessionConfig) {
        configBox.set(config)
        if let onConfigMutated {
            onConfigMutated(config)
        } else {
            AISessionConfigStore.save(config)
        }
    }

    func shutdownSync() {
        periodicSyncTask?.cancel()
        periodicSyncTask = nil
        toastClearTask?.cancel()
        toastClearTask = nil
        gatewayServer.stop()
        workerServer?.stop()
        gatewayRunning = false
        gatewayBoundPort = 0
        workerServerRunning = false
    }

    private func applyRuntimeServices(_ config: AISessionConfig) {
        if config.enabled && config.gatewayAutoStart {
            do {
                try gatewayServer.start(port: config.gatewayPort)
                gatewayRunning = gatewayServer.isRunning
                gatewayBoundPort = gatewayServer.boundPort
                gatewayError = nil
            } catch {
                gatewayRunning = false
                gatewayBoundPort = 0
                gatewayError = error.localizedDescription
                Log.sync.error("AI Sessions gateway start failed: \(error.localizedDescription, privacy: .public)")
            }
        } else {
            gatewayServer.stop()
            gatewayRunning = false
            gatewayBoundPort = 0
            gatewayError = nil
        }

        if config.enabled && config.roleMode == .workerNode, let workerServer {
            do {
                try workerServer.start(port: config.workerPort)
                workerServerRunning = workerServer.isRunning
            } catch {
                workerServerRunning = false
                Log.sync.error("AI Sessions worker server start failed: \(error.localizedDescription, privacy: .public)")
            }
        } else {
            workerServer?.stop()
            workerServerRunning = false
        }
    }

    private func schedulePeriodicSync(minutes: Int, enabled: Bool) {
        periodicSyncTask?.cancel()
        periodicSyncTask = nil
        guard enabled, minutes > 0 else { return }
        periodicSyncTask = Task { [weak self] in
            let intervalNs = UInt64(max(1, minutes)) * 60 * 1_000_000_000
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNs)
                guard !Task.isCancelled, let self else { break }
                await self.syncAllNodes(quickFlush: false)
            }
        }
    }

    // MARK: - Refresh & Query

    func refreshLocalAndQuery() async {
        guard let store else { return }
        let cfg = configBox.get()
        let adaptersRef = self.adapters
        let nodeFilter = selectedNodeFilter
        let toolFilter = selectedToolFilter
        let projectFilter = selectedProjectFilter
        let daysFilter = selectedDaysFilter
        let queryText = searchQuery

        let result = await Task.detached(priority: .utility) { () -> (
            sessions: [CanonicalSession],
            stats: [AISessionToolStat],
            total: Int
        ) in
            let existingCursors = store.allScanCursors()
            let scan = adaptersRef.scan(config: cfg, existingCursors: existingCursors)
            if !scan.sessions.isEmpty {
                try? store.upsertSessions(scan.sessions)
            }
            if !scan.updatedCursors.isEmpty {
                store.saveScanCursors(scan.updatedCursors)
            }
            let counts = store.countsByTool()
            let stats = AISessionToolCatalog.entries.map { entry in
                AISessionToolStat(
                    tool: entry.id,
                    displayName: entry.displayName,
                    detected: scan.detectedTools[entry.id] ?? false,
                    sessionCount: counts[entry.id] ?? 0
                )
            }
            let tools = (toolFilter == "all" || toolFilter.isEmpty) ? [] : [toolFilter]
            let rows = store.querySessions(AISessionQueryFilter(
                query: queryText,
                nodeID: nodeFilter == "all" ? nil : nodeFilter,
                tools: tools,
                project: projectFilter == "all" ? nil : projectFilter,
                days: daysFilter,
                limit: 100,
                includeTurns: false
            ))
            let total = store.totalSessionCount()
            return (rows, stats, total)
        }.value

        self.sessions = result.sessions
        self.toolStats = result.stats
        self.totalSessionCount = result.total

        if let sid = selectedSessionID {
            self.selectedSessionDetail = store.sessionDetail(globalID: sid)
        }
    }

    // MARK: - Remote Node Sync & Discovery

    func syncAllNodes(quickFlush: Bool = false) async {
        let cfg = configBox.get()
        let enabledNodes = cfg.pairedNodes.filter(\.enabled)
        guard !enabledNodes.isEmpty else {
            await refreshLocalAndQuery()
            return
        }
        isSyncing = true
        defer { isSyncing = false }

        if quickFlush {
            await withTaskGroup(of: Void.self) { group in
                for node in enabledNodes {
                    group.addTask { [weak self] in
                        await self?.syncNode(node)
                    }
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
                // Wait up to 1.5s budget for quick flush
                await group.next()
                group.cancelAll()
            }
        } else {
            await withTaskGroup(of: Void.self) { group in
                for node in enabledNodes {
                    group.addTask { [weak self] in
                        await self?.syncNode(node)
                    }
                }
            }
        }
        await refreshLocalAndQuery()
    }

    func syncNode(_ node: PairedSessionNode) async {
        guard let store else { return }
        var state = nodeStates[node.nodeID] ?? AISessionNodeRuntimeState()
        state.syncing = true
        state.lastError = nil
        nodeStates[node.nodeID] = state

        do {
            var cursor = node.lastCursorMs
            var totalFetched = 0
            var hasMore = true
            var safetyPages = 0
            while hasMore && safetyPages < 20 && !Task.isCancelled {
                let page = try await nodeClient.fetchChanges(from: node, sinceCursorMs: cursor, limit: 50)
                if !page.sessions.isEmpty {
                    let sanitized = page.sessions.map { AISessionSanitizer.sanitizeSession($0, redactSecrets: configBox.get().redactSecrets) }
                    try store.upsertSessions(sanitized)
                    totalFetched += sanitized.count
                }
                cursor = page.nextCursorMs
                hasMore = page.hasMore && !page.sessions.isEmpty
                safetyPages += 1
            }

            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let cachedCount = store.totalSessionCount(nodeID: node.nodeID)
            store.saveNodeCursor(nodeID: node.nodeID, lastCursorMs: cursor, syncedAtMs: nowMs, cachedCount: cachedCount)

            var cfg = configBox.get()
            if let idx = cfg.pairedNodes.firstIndex(where: { $0.nodeID == node.nodeID }) {
                cfg.pairedNodes[idx].lastCursorMs = cursor
                cfg.pairedNodes[idx].lastSyncedAtMs = nowMs
                cfg.pairedNodes[idx].cachedSessionCount = cachedCount
                persistConfig(cfg)
            }

            nodeStates[node.nodeID] = AISessionNodeRuntimeState(
                online: true,
                syncing: false,
                lastError: nil,
                lastCheckedAt: Date()
            )
            if totalFetched > 0 {
                showToast(L("已同步 %ld 条会话", totalFetched), symbol: "arrow.triangle.2.circlepath")
            }
        } catch {
            nodeStates[node.nodeID] = AISessionNodeRuntimeState(
                online: false,
                syncing: false,
                lastError: error.localizedDescription,
                lastCheckedAt: Date()
            )
        }
    }

    func refreshTailscalePeers() async {
        let port = configBox.get().workerPort
        let discovered = await AISessionNodeClient.discoverTailscalePeers(workerPort: port)
        tailscaleAvailable = discovered.available
        tailscalePeers = discovered.peers
    }

    func pairNode(uriOrHostPort: String, code: String? = nil) async throws -> PairedSessionNode {
        let paired = try await nodeClient.pairNode(uriOrHostPort: uriOrHostPort, code: code)
        var cfg = configBox.get()
        cfg.pairedNodes.removeAll { $0.nodeID == paired.nodeID }
        cfg.pairedNodes.append(paired)
        persistConfig(cfg)
        nodeStates[paired.nodeID] = AISessionNodeRuntimeState(online: true, syncing: false, lastError: nil, lastCheckedAt: Date())
        showToast(L("已配对节点：%@", paired.nodeName), symbol: "checkmark.shield")
        await syncNode(paired)
        return paired
    }

    func removePairedNode(_ nodeID: String) {
        var cfg = configBox.get()
        cfg.pairedNodes.removeAll { $0.nodeID == nodeID }
        persistConfig(cfg)
        nodeStates.removeValue(forKey: nodeID)
        try? store?.deleteNodeSessions(nodeID: nodeID)
        showToast(L("已移除节点。"), symbol: "trash")
        Task { [weak self] in
            await self?.refreshLocalAndQuery()
        }
    }

    func generateWorkerPairingTicket() throws {
        guard let workerServer else {
            throw NSError(domain: "AISessionController", code: -1, userInfo: [NSLocalizedDescriptionKey: L("工作节点服务未就绪。")])
        }
        let port = configBox.get().workerPort
        if !workerServer.isRunning {
            try workerServer.start(port: port)
            workerServerRunning = workerServer.isRunning
        }
        let ticket = try workerServer.generatePairingTicket(port: port)
        activeWorkerPairURI = ticket.uri
        activeWorkerPairCode = ticket.code
        showToast(L("已生成 5 分钟有效的配对码。"), symbol: "qrcode")
    }

    // MARK: - Selection & Export

    func selectSession(_ globalID: String?) {
        selectedSessionID = globalID
        guard let globalID, let store else {
            selectedSessionDetail = nil
            return
        }
        selectedSessionDetail = store.sessionDetail(globalID: globalID)
    }

    func exportMarkdown(for session: CanonicalSession) -> String {
        let hydrated = (session.turns.isEmpty ? store?.sessionDetail(globalID: session.globalID) : nil) ?? session
        return AISessionStore.formatMarkdown(session: hydrated)
    }

    func exportHandoffMarkdown(for session: CanonicalSession, lastTurns: Int = 4) -> String {
        let hydrated = (session.turns.isEmpty ? store?.sessionDetail(globalID: session.globalID) : nil) ?? session
        return AISessionStore.formatHandoffMarkdown(session: hydrated, lastTurns: lastTurns)
    }

    // MARK: - CLI & Skill Installation

    func installCLIAndSkill() throws {
        try AISessionSkillInstaller.installAll()
        refreshInstallStatus()
        showToast(L("已安装 prism-sessions CLI 与 Skill。"), symbol: "terminal")
    }

    func refreshInstallStatus() {
        cliInstalled = AISessionSkillInstaller.isCLIInstalled()
        skillInstalled = AISessionSkillInstaller.isSkillInstalled()
    }

    private func showToast(_ message: String, symbol: String = "checkmark.circle", isError: Bool = false) {
        toast = AISessionToast(message: message, symbol: symbol, isError: isError)
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}

// MARK: - Gateway Delegate

extension AISessionController: AISessionGatewayDelegate {
    nonisolated func sessionsGatewayStatus() -> [String: Any] {
        let cfg = configBox.get()
        let counts = store?.countsByTool() ?? [:]
        let total = store?.totalSessionCount() ?? 0
        return [
            "enabled": cfg.enabled,
            "roleMode": cfg.roleMode.rawValue,
            "syncMode": cfg.syncMode.rawValue,
            "gatewayPort": cfg.gatewayPort,
            "totalSessionCount": total,
            "countsByTool": counts,
            "pairedNodeCount": cfg.pairedNodes.count,
        ]
    }

    nonisolated func sessionsGatewaySync(quickFlush: Bool) async -> Bool {
        await MainActor.run { [weak self] in
            guard let self else { return }
            Task { await self.syncAllNodes(quickFlush: quickFlush) }
        }
        return true
    }

    nonisolated func sessionsGatewayDigest(filter: AISessionQueryFilter, quickFlush: Bool) async -> AISessionDigestResponse {
        var flushed = false
        if quickFlush {
            await syncAllNodes(quickFlush: true)
            flushed = true
        }
        guard let store else {
            return AISessionDigestResponse(ok: false, query: filter.query, totalMatched: 0, flushedNodes: flushed, items: [])
        }
        return store.buildDigest(filter: filter, flushedNodes: flushed)
    }

    nonisolated func sessionsGatewayOutline(globalID: String) -> AISessionOutlineResponse? {
        store?.buildOutline(globalID: globalID)
    }

    nonisolated func sessionsGatewayExcerpt(globalID: String, fromTurn: Int, toTurn: Int, maxChars: Int) -> AISessionExcerptResponse? {
        store?.buildExcerpt(globalID: globalID, fromTurn: fromTurn, toTurn: toTurn, maxChars: maxChars)
    }

    nonisolated func sessionsGatewayHandoff(globalID: String, lastTurns: Int) -> String? {
        store?.buildHandoff(globalID: globalID, lastTurns: lastTurns)
    }
}
