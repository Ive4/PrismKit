// SPDX-License-Identifier: MIT

import AppKit
import Combine
import Foundation

typealias AISessionHealthProbe = @Sendable (_ node: PairedSessionNode, _ timeout: TimeInterval) async throws -> Void

struct AISessionDayGroup: Identifiable, Equatable, Sendable {
    var key: String
    var title: String
    var items: [CanonicalSession]
    var id: String { key }
}

@MainActor
final class AISessionController: ObservableObject {
    static let healthCheckTimeout: TimeInterval = 3.0
    static let healthFailureBackoffThreshold = 3
    static let healthFailureBackoffInterval: TimeInterval = 300.0
    static let startupOfflineSkipWindow: TimeInterval = 10.0
    static let fullReconcileInterval: TimeInterval = 30 * 60
    nonisolated static let initialVisibleTurnWindow = 25
    private static let maxCachedSessionPresentations = 12
    static private(set) var isInstantiated = false
    static let shared: AISessionController = {
        isInstantiated = true
        return AISessionController()
    }()

    @Published var sessions: [CanonicalSession] = []
    @Published private(set) var groupedSessions: [AISessionDayGroup] = []
    @Published var recentSessions: [CanonicalSession] = []
    @Published var selectedSessionID: String? = nil
    @Published var selectedSessionDetail: CanonicalSession? = nil
    @Published private(set) var selectedSessionRenderedTurns: [Int: [AISessionRenderedMarkdownBlock]] = [:]
    @Published var searchQuery: String = ""
    @Published var selectedNodeFilter: String = "all"
    @Published var selectedToolFilter: String = "all"
    @Published var selectedProjectFilter: String = "all"
    @Published var selectedDaysFilter: Int = 0
    @Published var availableProjects: [String] = []
    @Published var localSessionCount: Int = 0
    @Published var toolStats: [AISessionToolStat] = []
    @Published var nodeStates: [String: AISessionNodeRuntimeState] = [:]
    @Published var tailscalePeers: [TailscaleDiscoveredPeer] = []
    @Published var tailscaleAvailable: Bool = false
    @Published var isDiscoveryScanning: Bool = false
    @Published var discoveredNodes: [DiscoveredSessionNode] = []
    @Published var availableInterfaces: [AISessionNetworkInterface] = []
    @Published var pendingOpenDeviceManager: Bool = false
    @Published var pendingOpenMemory: Bool = false
    @Published var pendingOpenSettingsTab: AISessionInWindowSettingsTab? = nil
    @Published var isRebuildingIndex: Bool = false
    @Published var gatewayRunning: Bool = false
    @Published var gatewayBoundPort: Int = 0
    @Published var gatewayError: String? = nil
    @Published var workerServerRunning: Bool = false
    @Published var workerServerError: String? = nil
    @Published var workerBoundAddress: String? = nil
    @Published var activeWorkerPairURI: String? = nil
    @Published var activeWorkerPairCode: String? = nil
    @Published var cliInstalled: Bool = false
    @Published var skillInstalled: Bool = false
    @Published var isSyncing: Bool = false
    @Published var isQuerying: Bool = false
    @Published var isLoadingSessionDetail: Bool = false
    @Published var lastSyncAt: Date? = nil
    @Published var totalSessionCount: Int = 0
    @Published var toast: AISessionToast? = nil

    private let configBox: Locked<AISessionConfig>
    private let store: AISessionStore?
    private let adapters: AISessionAdapters
    private let nodeClient: AISessionNodeClient
    private let healthProbe: AISessionHealthProbe
    private let nowProvider: @Sendable () -> Date
    private let gatewayServer = AISessionGatewayServer()
    private var workerServer: AISessionWorkerServer?
    private var fileWatcher: AISessionFileWatcher?
    private lazy var discovery = AISessionDiscovery { [weak self] nodes in
        Task { @MainActor [weak self] in
            guard let self, self.isDiscoveryScanning else { return }
            self.discoveredNodes = nodes
        }
    }
    private var started = false
    private var hasCompletedInitialScan = false
    private var lastFullReconcileAt: Date? = nil
    private var isWindowVisible = false
    private var periodicSyncTask: Task<Void, Never>?
    private var startupSilentSyncTask: Task<Void, Never>?
    private var healthPollingTask: Task<Void, Never>?
    private var inFlightHealthTask: Task<Void, Never>?
    private var inFlightNodeSyncs: [String: Task<Void, Never>] = [:]
    private var wakeHealthTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var toastClearTask: Task<Void, Never>?
    private var inFlightScanTask: Task<Void, Never>?
    private var interfaceRefreshTask: Task<Void, Never>?
    private var workerPairExpiryTask: Task<Void, Never>?
    private var pendingForceRescan = false
    private var pendingDirtyPaths: Set<String> = []
    private struct CachedSessionPresentation {
        var updatedAtMs: Int64
        var turnCount: Int
        var detail: CanonicalSession
        var renderedTurns: [Int: [AISessionRenderedMarkdownBlock]]
    }

    private var sessionPresentationCache: [String: CachedSessionPresentation] = [:]
    private var sessionPresentationLRU: [String] = []
    private var selectSessionTask: Task<Void, Never>?
    private var renderMoreTask: Task<Void, Never>?
    private var queryRequestToken: UInt64 = 0
    var startupSilentSyncDelayNs: UInt64 = 4_000_000_000
    var healthPollIntervalNs: UInt64 = 60_000_000_000
    var wakeHealthDelayNs: UInt64 = 3_000_000_000
    var isHealthPollingActive: Bool { healthPollingTask != nil }
    var isStartupSilentSyncPending: Bool { startupSilentSyncTask != nil }
    var onConfigMutated: ((AISessionConfig) -> Void)?

    var currentConfig: AISessionConfig { configBox.get() }
    var localNodeID: String { adapters.nodeID }
    nonisolated var sessionStore: AISessionStore? { store }

    func attachMemoryGatewayDelegate(_ delegate: AIMemoryGatewayDelegate?) {
        gatewayServer.memoryDelegate = delegate
    }
    var databaseURL: URL { store?.databaseURL ?? AISessionConfigStore.defaultDatabaseURL }
    var databaseFileSizeBytes: Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: databaseURL.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return size.int64Value
    }
    var normalizedBindInterface: String {
        configBox.get().bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func refreshAvailableInterfaces(forceRefreshCLI: Bool = false) {
        let kernel = AISessionDiscovery.availableNetworkInterfaces(includeUserspaceTailscale: false)
        let cached = AISessionDiscovery.cachedUserspaceTailscaleInterfaces()
        availableInterfaces = AISessionDiscovery.mergeUserspaceTailscaleInterfaces(kernel: kernel, userspace: cached)

        interfaceRefreshTask?.cancel()
        interfaceRefreshTask = Task { [weak self] in
            let updated = await Task.detached(priority: .utility) {
                AISessionDiscovery.availableNetworkInterfaces(includeUserspaceTailscale: true, forceRefreshCLI: forceRefreshCLI)
            }.value
            guard !Task.isCancelled, let self else { return }
            let changed = self.availableInterfaces != updated
            self.availableInterfaces = updated
            if changed {
                let cfg = self.configBox.get()
                if self.started && cfg.enabled && cfg.roleMode.servesRemoteNodes && (!self.workerServerRunning || self.workerServerError != nil) {
                    self.applyRuntimeServices(cfg)
                }
            }
        }
    }

    func refreshAvailableInterfacesAndRebindIfNeeded() {
        refreshAvailableInterfaces(forceRefreshCLI: true)
    }

    func selectBindInterface(_ interfaceName: String, showFeedbackToast: Bool = true) {
        let trimmed = interfaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = configBox.get()
        let current = updated.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        if current == trimmed {
            return
        }
        updated.bindInterface = trimmed
        applyConfig(updated)
        onConfigMutated?(configBox.get())
        guard showFeedbackToast else { return }
        if trimmed.isEmpty {
            showToast(L("已切换为自动监听全部网卡 (0.0.0.0)"), symbol: "network")
            return
        }
        if configBox.get().roleMode.servesRemoteNodes, let error = workerServerError {
            showToast(error, symbol: "exclamationmark.triangle.fill", isError: true)
            return
        }
        switch AISessionDiscovery.resolveInterface(named: trimmed, in: availableInterfaces) {
        case .success(let info):
            if let info {
                showToast(L("已绑定网卡 %@ (%@)", info.name, info.ipv4), symbol: "network")
            } else {
                showToast(L("已切换为自动监听全部网卡 (0.0.0.0)"), symbol: "network")
            }
        case .failure(let error):
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", isError: true)
        }
    }

    init(
        config: AISessionConfig = AISessionConfigStore.load(),
        dataDirectory: URL = AISessionConfigStore.defaultDataDirectory,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        nodeIDOverride: String? = nil,
        healthProbe: AISessionHealthProbe? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        let clamped = config.clampedPorts()
        self.configBox = Locked(clamped)
        let resolvedNodeID = nodeIDOverride ?? AISessionAdapters.resolveLocalNodeID(dataDirectory: dataDirectory)
        self.adapters = AISessionAdapters(homeDirectory: homeDirectory, nodeID: resolvedNodeID)
        let client = AISessionNodeClient(dataDirectory: dataDirectory)
        self.nodeClient = client
        self.healthProbe = healthProbe ?? { node, timeout in
            _ = try await client.checkHealth(hostPort: node.hostPort, timeout: timeout)
        }
        self.nowProvider = nowProvider
        do {
            self.store = try AISessionStore(databaseURL: dataDirectory.appendingPathComponent("hub.sqlite"))
        } catch {
            Log.sync.error("AISessionStore init failed: \(error.localizedDescription, privacy: .public)")
            self.store = nil
        }
        if let store {
            let worker = AISessionWorkerServer(dataDirectory: dataDirectory, store: store)
            worker.onBeforeServeSessions = { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.performLocalScanOnly(forceFullRescan: false)
                }
            }
            worker.onPairingClosed = { [weak self] pairedMasterName in
                Task { @MainActor [weak self] in
                    self?.handleWorkerPairingClosed(pairedMasterName: pairedMasterName)
                }
            }
            self.workerServer = worker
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
        refreshAvailableInterfaces()
        applyRuntimeServices(cfg)
        startFileWatcherIfNeeded(config: cfg)
        registerWakeObserverIfNeeded()
        schedulePeriodicSync(minutes: cfg.autoSyncIntervalMinutes, enabled: cfg.enabled)
        Task { [weak self] in
            await self?.refreshLocalAndQuery()
        }
        if shouldRunRemoteHealthMonitoring(cfg) {
            Task { [weak self] in
                await self?.checkNodesHealthIfStale(minAge: 0, forceBypassBackoff: true)
            }
            scheduleStartupSilentSync()
        }
    }

    func applyConfig(_ config: AISessionConfig) {
        let clamped = config.clampedPorts()
        let previous = configBox.get()
        guard previous != clamped else { return }
        objectWillChange.send()
        configBox.set(clamped)
        AISessionConfigStore.save(clamped)

        let scanRelevantChanged =
            previous.enabledTools != clamped.enabledTools ||
            previous.excludedPathPrefixes != clamped.excludedPathPrefixes ||
            previous.deduplicateOrchestrators != clamped.deduplicateOrchestrators ||
            previous.redactSecrets != clamped.redactSecrets ||
            previous.customSources != clamped.customSources

        let bindChanged =
            previous.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
            != clamped.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        let workerPortChanged = previous.workerPort != clamped.workerPort
        let runtimeRelevantChanged =
            previous.enabled != clamped.enabled ||
            previous.gatewayAutoStart != clamped.gatewayAutoStart ||
            previous.gatewayPort != clamped.gatewayPort ||
            previous.roleMode != clamped.roleMode ||
            workerPortChanged ||
            bindChanged
        if bindChanged || workerPortChanged || previous.roleMode != clamped.roleMode {
            workerPairExpiryTask?.cancel()
            workerPairExpiryTask = nil
            activeWorkerPairURI = nil
            activeWorkerPairCode = nil
        }

        if started {
            if runtimeRelevantChanged {
                applyRuntimeServices(clamped)
            }
            if clamped.enabled {
                if scanRelevantChanged || fileWatcher == nil {
                    startFileWatcherIfNeeded(config: clamped)
                }
            } else {
                fileWatcher?.stop()
                fileWatcher = nil
            }
            if shouldRunRemoteHealthMonitoring(clamped) {
                if isWindowVisible {
                    startHealthPollingIfNeeded()
                }
            } else {
                startupSilentSyncTask?.cancel()
                startupSilentSyncTask = nil
                healthPollingTask?.cancel()
                healthPollingTask = nil
                wakeHealthTask?.cancel()
                wakeHealthTask = nil
            }
            schedulePeriodicSync(minutes: clamped.autoSyncIntervalMinutes, enabled: clamped.enabled)
            if isDiscoveryScanning && (bindChanged || workerPortChanged) {
                discovery.start(
                    workerPort: clamped.workerPort,
                    localNodeID: adapters.nodeID,
                    bindInterface: clamped.bindInterface
                )
            }
        }
        Task { [weak self] in
            await self?.refreshLocalAndQuery(forceFullRescan: scanRelevantChanged)
        }
    }

    private func persistConfig(_ config: AISessionConfig) {
        let clamped = config.clampedPorts()
        objectWillChange.send()
        configBox.set(clamped)
        if let onConfigMutated {
            onConfigMutated(clamped)
        } else {
            AISessionConfigStore.save(clamped)
        }
    }

    func shutdownSync() {
        periodicSyncTask?.cancel()
        periodicSyncTask = nil
        startupSilentSyncTask?.cancel()
        startupSilentSyncTask = nil
        healthPollingTask?.cancel()
        healthPollingTask = nil
        inFlightHealthTask?.cancel()
        inFlightHealthTask = nil
        for (_, task) in inFlightNodeSyncs {
            task.cancel()
        }
        inFlightNodeSyncs.removeAll()
        wakeHealthTask?.cancel()
        wakeHealthTask = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        toastClearTask?.cancel()
        toastClearTask = nil
        inFlightScanTask?.cancel()
        inFlightScanTask = nil
        pendingForceRescan = false
        pendingDirtyPaths.removeAll()
        interfaceRefreshTask?.cancel()
        interfaceRefreshTask = nil
        workerPairExpiryTask?.cancel()
        workerPairExpiryTask = nil
        activeWorkerPairURI = nil
        activeWorkerPairCode = nil
        fileWatcher?.stop()
        fileWatcher = nil
        gatewayServer.stop()
        workerServer?.stop()
        discovery.stop()
        isDiscoveryScanning = false
        discoveredNodes = []
        gatewayRunning = false
        gatewayBoundPort = 0
        workerServerRunning = false
        workerBoundAddress = nil
        workerServerError = nil
    }

    func setGatewayManuallyRunning(_ shouldRun: Bool) {
        if shouldRun {
            let port = configBox.get().gatewayPort
            do {
                try gatewayServer.start(port: port)
                gatewayRunning = gatewayServer.isRunning
                gatewayBoundPort = gatewayServer.boundPort
                gatewayError = nil
                let displayedPort = gatewayBoundPort > 0 ? gatewayBoundPort : port
                showToast(L("已启动本地检索网关 (:%ld)", displayedPort), symbol: "bolt.circle")
            } catch {
                gatewayRunning = false
                gatewayBoundPort = 0
                gatewayError = error.localizedDescription
                showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", isError: true)
            }
        } else {
            gatewayServer.stop()
            gatewayRunning = false
            gatewayBoundPort = 0
            gatewayError = nil
            showToast(L("已停止本地检索网关"), symbol: "stop.circle")
        }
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

        if config.enabled && config.roleMode.servesRemoteNodes, let workerServer {
            workerServer.roleMode = config.roleMode.rawValue
            workerServer.relayEnabled = (config.roleMode == .multiMaster && config.relayRemoteSessions)
            if availableInterfaces.isEmpty {
                let kernel = AISessionDiscovery.availableNetworkInterfaces(includeUserspaceTailscale: false)
                let cached = AISessionDiscovery.cachedUserspaceTailscaleInterfaces()
                availableInterfaces = AISessionDiscovery.mergeUserspaceTailscaleInterfaces(kernel: kernel, userspace: cached)
            }
            do {
                try workerServer.start(port: config.workerPort, bindInterface: config.bindInterface)
                workerServerRunning = workerServer.isRunning
                workerServerError = nil
                if workerServer.isRunning && workerServer.boundPort > 0 {
                    let host = workerServer.boundIP
                        ?? AISessionWorkerServer.resolveAdvertiseHost(
                            bindingInterface: config.bindInterface,
                            in: availableInterfaces
                        )
                    workerBoundAddress = host.map { "\($0):\(workerServer.boundPort)" }
                } else {
                    workerBoundAddress = nil
                }
            } catch {
                workerServerRunning = false
                workerBoundAddress = nil
                workerServerError = error.localizedDescription
                Log.sync.error("AI Sessions worker server start failed: \(error.localizedDescription, privacy: .public)")
            }
        } else {
            workerServer?.stop()
            workerServerRunning = false
            workerBoundAddress = nil
            workerServerError = nil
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

    // MARK: - Local Node Resolution

    nonisolated private func resolveNodeFilter(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw != "all" else { return nil }
        if raw == "local" { return adapters.nodeID }
        return raw
    }

    // MARK: - Health Monitoring, Startup Sync & Watcher

    private func shouldRunRemoteHealthMonitoring(_ config: AISessionConfig) -> Bool {
        config.enabled && config.roleMode != .workerNode && config.pairedNodes.contains(where: \.enabled)
    }

    private func startFileWatcherIfNeeded(config: AISessionConfig) {
        guard config.enabled else {
            fileWatcher?.stop()
            fileWatcher = nil
            return
        }
        let roots = adapters.watchedRootPaths(config: config)
        if let existing = fileWatcher {
            existing.updatePaths(roots)
            return
        }
        let watcher = AISessionFileWatcher(debounceSeconds: 1.5) { [weak self] dirtyPaths in
            guard !dirtyPaths.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self, self.started, self.currentConfig.enabled else { return }
                await self.performLocalScanOnly(forceFullRescan: false, dirtyPaths: dirtyPaths)
                if self.isWindowVisible {
                    await self.queryOnly()
                }
            }
        }
        watcher.start(paths: roots)
        fileWatcher = watcher
    }

    private func registerWakeObserverIfNeeded() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemDidWake()
            }
        }
    }

    private func handleSystemDidWake() {
        let cfg = configBox.get()
        guard shouldRunRemoteHealthMonitoring(cfg) else { return }
        wakeHealthTask?.cancel()
        wakeHealthTask = Task { [weak self] in
            guard let self else { return }
            let delay = self.wakeHealthDelayNs
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled else { return }
            self.wakeHealthTask = nil
            await self.checkNodesHealthIfStale(minAge: 5, forceBypassBackoff: true)
        }
    }

    private func scheduleStartupSilentSync() {
        startupSilentSyncTask?.cancel()
        startupSilentSyncTask = Task { [weak self] in
            guard let self else { return }
            let delay = self.startupSilentSyncDelayNs
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled else { return }
            self.startupSilentSyncTask = nil
            await self.performStartupSilentSync()
        }
    }

    private func performStartupSilentSync() async {
        let cfg = configBox.get()
        guard cfg.enabled,
              cfg.roleMode != .workerNode,
              cfg.syncMode == .incrementalMirror else {
            return
        }
        let now = nowProvider()
        let candidates = cfg.pairedNodes.filter { node in
            guard node.enabled else { return false }
            if let state = nodeStates[node.nodeID],
               let lastChecked = state.lastCheckedAt,
               !state.online,
               now.timeIntervalSince(lastChecked) < Self.startupOfflineSkipWindow {
                return false
            }
            return true
        }
        guard !candidates.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for node in candidates {
                group.addTask { [weak self] in
                    await self?.syncNode(node, silent: true)
                }
            }
        }
        await refreshLocalAndQuery(forceFullRescan: false)
        if candidates.contains(where: { nodeStates[$0.nodeID]?.online == true }) {
            lastSyncAt = nowProvider()
        }
    }

    func setWindowVisible(_ visible: Bool) {
        isWindowVisible = visible
        if visible {
            let cfg = configBox.get()
            guard shouldRunRemoteHealthMonitoring(cfg) else {
                healthPollingTask?.cancel()
                healthPollingTask = nil
                return
            }
            Task { [weak self] in
                await self?.checkNodesHealthIfStale(minAge: 10, forceBypassBackoff: true)
            }
            startHealthPollingIfNeeded()
        } else {
            healthPollingTask?.cancel()
            healthPollingTask = nil
        }
    }

    private func startHealthPollingIfNeeded() {
        guard isWindowVisible, shouldRunRemoteHealthMonitoring(configBox.get()) else {
            healthPollingTask?.cancel()
            healthPollingTask = nil
            return
        }
        guard healthPollingTask == nil else { return }
        healthPollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let interval = self.healthPollIntervalNs
                try? await Task.sleep(nanoseconds: max(1, interval))
                guard !Task.isCancelled, self.isWindowVisible else { break }
                await self.checkNodesHealthIfStale(minAge: 60, forceBypassBackoff: false)
            }
        }
    }

    func checkNodesHealthIfStale(minAge: TimeInterval = 10, forceBypassBackoff: Bool = false) async {
        let cfg = configBox.get()
        guard shouldRunRemoteHealthMonitoring(cfg) else { return }

        if let existing = inFlightHealthTask {
            await existing.value
            return
        }

        let now = nowProvider()
        let enabledNodes = cfg.pairedNodes.filter(\.enabled)
        let nodesToProbe = enabledNodes.filter { node in
            guard let state = nodeStates[node.nodeID], let lastChecked = state.lastCheckedAt else {
                return true
            }
            let age = now.timeIntervalSince(lastChecked)
            if age < minAge {
                return false
            }
            if !forceBypassBackoff
                && state.consecutiveFailures >= Self.healthFailureBackoffThreshold
                && age < Self.healthFailureBackoffInterval {
                return false
            }
            return true
        }
        guard !nodesToProbe.isEmpty else { return }

        let probe = self.healthProbe
        let nowFn = self.nowProvider
        let task = Task<Void, Never> { [weak self] in
            await withTaskGroup(of: (String, Result<Void, Error>).self) { group in
                for node in nodesToProbe {
                    group.addTask {
                        do {
                            try await probe(node, Self.healthCheckTimeout)
                            return (node.nodeID, .success(()))
                        } catch {
                            return (node.nodeID, .failure(error))
                        }
                    }
                }
                for await (nodeID, result) in group {
                    guard !Task.isCancelled else { continue }
                    await MainActor.run { [weak self] in
                        guard let self, !Task.isCancelled else { return }
                        var state = self.nodeStates[nodeID] ?? AISessionNodeRuntimeState()
                        state.lastCheckedAt = nowFn()
                        switch result {
                        case .success:
                            state.online = true
                            state.lastError = nil
                            state.consecutiveFailures = 0
                        case .failure(let error):
                            state.online = false
                            state.lastError = error.localizedDescription
                            state.consecutiveFailures += 1
                        }
                        self.nodeStates[nodeID] = state
                    }
                }
            }
        }
        inFlightHealthTask = task
        await task.value
        if inFlightHealthTask == task {
            inFlightHealthTask = nil
        }
    }

    // MARK: - Refresh & Query

    func performLocalScanOnly(forceFullRescan: Bool = false, dirtyPaths: Set<String>? = nil) async {
        guard let store else { return }
        if let existing = inFlightScanTask {
            if forceFullRescan {
                pendingForceRescan = true
            } else if let dirtyPaths {
                pendingDirtyPaths.formUnion(dirtyPaths)
            }
            await existing.value
            if pendingForceRescan {
                pendingForceRescan = false
                pendingDirtyPaths.removeAll()
                await performLocalScanOnly(forceFullRescan: true, dirtyPaths: nil)
            } else if !pendingDirtyPaths.isEmpty {
                let drained = pendingDirtyPaths
                pendingDirtyPaths.removeAll()
                await performLocalScanOnly(forceFullRescan: false, dirtyPaths: drained)
            }
            return
        }

        let now = nowProvider()
        var effectiveDirtyPaths = dirtyPaths
        if !forceFullRescan && effectiveDirtyPaths == nil && fileWatcher?.isActive == true && hasCompletedInitialScan {
            let drained = fileWatcher?.drainPendingDirtyPaths() ?? []
            let reconcileFresh = lastFullReconcileAt.map { now.timeIntervalSince($0) < Self.fullReconcileInterval } ?? false
            if drained.isEmpty && reconcileFresh {
                return
            }
            if !drained.isEmpty && reconcileFresh {
                effectiveDirtyPaths = drained
            }
        }

        let cfg = configBox.get()
        let adaptersRef = self.adapters
        let dirtySnapshot = effectiveDirtyPaths
        let task = Task<Void, Never> {
            await Task.detached(priority: .utility) {
                let storedVersion = store.getMeta("parser_version")
                let needsMigration = storedVersion != AISessionAdapters.parserVersion
                let effectiveForce = forceFullRescan || needsMigration

                if needsMigration {
                    store.clearScanCursors()
                    try? store.deleteNodeSessions(nodeID: adaptersRef.nodeID)
                    let legacyID = AISessionAdapters.defaultLocalNodeID()
                    if legacyID != adaptersRef.nodeID {
                        try? store.deleteNodeSessions(nodeID: legacyID)
                    }
                } else if forceFullRescan {
                    store.clearScanCursors()
                }

                let existingCursors = effectiveForce ? [:] : store.allScanCursors()
                let scan = adaptersRef.scanIncremental(
                    config: cfg,
                    existingCursors: existingCursors,
                    dirtyPaths: effectiveForce ? nil : dirtySnapshot,
                    store: store,
                    forceFullRescan: effectiveForce
                )

                if effectiveForce {
                    let finalSessions = cfg.deduplicateOrchestrators
                        ? AISessionDeduplicator.deduplicate(scan.sessions)
                        : scan.sessions
                    if !finalSessions.isEmpty {
                        try? store.upsertSessions(finalSessions)
                    }
                    try? store.pruneSessions(nodeID: adaptersRef.nodeID, keepingGlobalIDs: Set(finalSessions.map(\.globalID)))
                    if needsMigration {
                        store.setMeta("parser_version", value: AISessionAdapters.parserVersion)
                    }
                } else {
                    if !scan.tailAppends.isEmpty {
                        try? store.applyTailAppends(scan.tailAppends)
                    }
                    if !scan.sessions.isEmpty {
                        if cfg.deduplicateOrchestrators {
                            let existingCandidates = store.dedupCandidates(nodeID: adaptersRef.nodeID)
                            let reconciled = AISessionDeduplicator.reconcileIncremental(
                                scanned: scan.sessions,
                                existingCandidates: existingCandidates
                            )
                            if !reconciled.sessionsToUpsert.isEmpty {
                                try? store.upsertSessions(reconciled.sessionsToUpsert)
                            }
                            for tag in reconciled.orchestratorTagsToUpdate {
                                try? store.updateViaOrchestrator(globalID: tag.globalID, viaOrchestrator: tag.viaOrchestrator)
                            }
                            if !reconciled.absorbedGlobalIDs.isEmpty {
                                try? store.deleteSessions(globalIDs: Array(reconciled.absorbedGlobalIDs))
                            }
                        } else {
                            try? store.upsertSessions(scan.sessions)
                        }
                    }
                }

                if !scan.updatedCursors.isEmpty {
                    store.saveScanCursors(scan.updatedCursors)
                }
            }.value
        }

        inFlightScanTask = task
        await task.value
        if inFlightScanTask == task {
            inFlightScanTask = nil
        }
        hasCompletedInitialScan = true
        if forceFullRescan || dirtySnapshot == nil {
            lastFullReconcileAt = nowProvider()
        }
    }

    func refreshLocalAndQuery(forceFullRescan: Bool = false) async {
        await performLocalScanOnly(forceFullRescan: forceFullRescan)
        await queryOnly()
        if forceFullRescan {
            showToast(L("已重建本地索引（%ld 条会话）", localSessionCount), symbol: "arrow.triangle.2.circlepath")
        }
    }

    func rebuildLocalIndex() async {
        guard !isRebuildingIndex else { return }
        isRebuildingIndex = true
        defer { isRebuildingIndex = false }
        await refreshLocalAndQuery(forceFullRescan: true)
        showToast(L("已完成本地索引重建"), symbol: "arrow.triangle.2.circlepath")
    }

    func queryOnly() async {
        guard let store else { return }
        queryRequestToken &+= 1
        let token = queryRequestToken
        isQuerying = true
        defer {
            if queryRequestToken == token {
                isQuerying = false
            }
        }
        let cfg = configBox.get()
        let adaptersRef = self.adapters
        let rawNodeFilter = selectedNodeFilter
        let resolvedNodeFilter = resolveNodeFilter(rawNodeFilter)
        let toolFilter = selectedToolFilter
        let projectFilter = selectedProjectFilter
        let daysFilter = selectedDaysFilter
        let queryText = searchQuery
        let currentSelectedID = selectedSessionID

        let base = await Task.detached(priority: .utility) { () -> (
            sessions: [CanonicalSession],
            groups: [AISessionDayGroup],
            recent: [CanonicalSession],
            stats: [AISessionToolStat],
            projects: [String],
            total: Int,
            localCount: Int,
            selectedDetail: CanonicalSession?,
            selectedRendered: [Int: [AISessionRenderedMarkdownBlock]]
        ) in
            let detected = adaptersRef.detectAvailableTools(config: cfg)
            let counts = store.countsByTool()
            let stats = AISessionToolCatalog.entries.map { entry in
                AISessionToolStat(
                    tool: entry.id,
                    displayName: entry.displayName,
                    detected: detected[entry.id] ?? false,
                    sessionCount: counts[entry.id] ?? 0
                )
            }
            let tools = (toolFilter == "all" || toolFilter.isEmpty) ? [] : [toolFilter]
            let rows = store.querySessions(AISessionQueryFilter(
                query: queryText,
                nodeID: resolvedNodeFilter,
                tools: tools,
                project: projectFilter == "all" ? nil : projectFilter,
                days: daysFilter,
                limit: 100,
                includeTurns: false
            ))
            let groups = Self.groupSessionsByDay(rows)
            let recent = store.querySessions(AISessionQueryFilter(limit: 10, includeTurns: false))
            let projects = store.distinctProjects()
            let total = store.totalSessionCount()
            let localCount = store.totalSessionCount(nodeID: adaptersRef.nodeID)
            let detail = currentSelectedID.flatMap { store.sessionDetail(globalID: $0) }
            let rendered: [Int: [AISessionRenderedMarkdownBlock]]
            if let detail, cfg.defaultRenderMarkdown {
                rendered = Self.preRenderTurns(detail.turns, upTo: Self.initialVisibleTurnWindow)
            } else {
                rendered = [:]
            }
            return (rows, groups, recent, stats, projects, total, localCount, detail, rendered)
        }.value

        var mergedRows = base.sessions
        var mergedGroups = base.groups
        if cfg.syncMode == .liveQueryOnly && rawNodeFilter != "local" && resolvedNodeFilter != adapters.nodeID {
            let matchingNodes = cfg.pairedNodes.filter { node in
                node.enabled && (resolvedNodeFilter == nil || resolvedNodeFilter == node.nodeID)
            }
            if !matchingNodes.isEmpty {
                let tools = (toolFilter == "all" || toolFilter.isEmpty) ? [] : [toolFilter]
                let remoteRows = await fetchLiveRemoteSearch(
                    nodes: matchingNodes,
                    query: queryText,
                    tools: tools,
                    project: projectFilter == "all" ? nil : projectFilter,
                    days: daysFilter,
                    limit: 50
                )
                var byID = Dictionary(uniqueKeysWithValues: mergedRows.map { ($0.globalID, $0) })
                for r in remoteRows where byID[r.globalID] == nil {
                    byID[r.globalID] = r
                }
                mergedRows = byID.values.sorted { $0.updatedAtMs > $1.updatedAtMs }
                let rowsSnapshot = mergedRows
                mergedGroups = await Task.detached(priority: .utility) {
                    Self.groupSessionsByDay(rowsSnapshot)
                }.value
            }
        }

        self.sessions = mergedRows
        self.groupedSessions = mergedGroups
        self.recentSessions = base.recent
        self.toolStats = base.stats
        self.availableProjects = base.projects
        self.totalSessionCount = base.total
        self.localSessionCount = base.localCount

        if let currentSelectedID, self.selectedSessionID == currentSelectedID {
            if let localDetail = base.selectedDetail {
                let unchanged = self.selectedSessionDetail?.globalID == localDetail.globalID
                    && self.selectedSessionDetail?.updatedAtMs == localDetail.updatedAtMs
                    && self.selectedSessionDetail?.turns.count == localDetail.turns.count
                if !unchanged {
                    self.selectedSessionDetail = localDetail
                    self.selectedSessionRenderedTurns = base.selectedRendered
                    cachePresentation(detail: localDetail, renderedTurns: base.selectedRendered)
                }
            } else if cfg.syncMode == .liveQueryOnly,
                      let remoteDetail = await fetchLiveRemoteDetail(globalID: currentSelectedID) {
                guard self.selectedSessionID == currentSelectedID else { return }
                let rendered: [Int: [AISessionRenderedMarkdownBlock]]
                if cfg.defaultRenderMarkdown {
                    let turns = remoteDetail.turns
                    rendered = await Task.detached(priority: .userInitiated) {
                        Self.preRenderTurns(turns, upTo: Self.initialVisibleTurnWindow)
                    }.value
                } else {
                    rendered = [:]
                }
                guard self.selectedSessionID == currentSelectedID else { return }
                self.selectedSessionDetail = remoteDetail
                self.selectedSessionRenderedTurns = rendered
                cachePresentation(detail: remoteDetail, renderedTurns: rendered)
            } else {
                self.selectedSessionDetail = nil
                self.selectedSessionRenderedTurns = [:]
            }
        }
    }

    nonisolated private func fetchLiveRemoteSearch(
        nodes: [PairedSessionNode],
        query: String,
        tools: [String],
        project: String?,
        days: Int,
        limit: Int
    ) async -> [CanonicalSession] {
        enum Event {
            case result(String, Result<[CanonicalSession], Error>)
            case timeout
        }
        var collected: [CanonicalSession] = []
        var finished = 0
        await withTaskGroup(of: Event.self) { group in
            for node in nodes {
                group.addTask {
                    do {
                        let hits = try await self.nodeClient.searchRemote(node: node, query: query, tools: tools, days: days, limit: limit)
                        let filtered = hits.filter { sess in
                            guard let project, !project.isEmpty else { return true }
                            return sess.projectName == project || sess.projectPath.localizedCaseInsensitiveContains(project)
                        }
                        return .result(node.nodeID, .success(filtered))
                    } catch {
                        return .result(node.nodeID, .failure(error))
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                return .timeout
            }
            while let event = await group.next() {
                switch event {
                case .result(let nodeID, let res):
                    finished += 1
                    switch res {
                    case .success(let items):
                        collected.append(contentsOf: items)
                        await MainActor.run { [weak self] in
                            guard let self else { return }
                            self.nodeStates[nodeID] = AISessionNodeRuntimeState(
                                online: true,
                                syncing: false,
                                lastError: nil,
                                lastCheckedAt: self.nowProvider(),
                                consecutiveFailures: 0
                            )
                        }
                    case .failure(let err):
                        await MainActor.run { [weak self] in
                            guard let self else { return }
                            let prevFailures = self.nodeStates[nodeID]?.consecutiveFailures ?? 0
                            self.nodeStates[nodeID] = AISessionNodeRuntimeState(
                                online: false,
                                syncing: false,
                                lastError: err.localizedDescription,
                                lastCheckedAt: self.nowProvider(),
                                consecutiveFailures: prevFailures + 1
                            )
                        }
                    }
                    if finished >= nodes.count {
                        group.cancelAll()
                        return
                    }
                case .timeout:
                    group.cancelAll()
                    return
                }
            }
        }
        return collected
    }

    nonisolated private func fetchLiveRemoteDetail(globalID: String) async -> CanonicalSession? {
        let cfg = configBox.get()
        if let node = cfg.pairedNodes.first(where: { $0.enabled && globalID.hasPrefix("\($0.nodeID):") }) {
            return try? await nodeClient.fetchDetail(node: node, globalID: globalID)
        }
        for node in cfg.pairedNodes where node.enabled && (node.relayEnabled || node.roleMode == "multi_master") {
            if let det = try? await nodeClient.fetchDetail(node: node, globalID: globalID) {
                return det
            }
        }
        return nil
    }

    nonisolated private func hydrateRemoteSessionOnDemand(globalID: String, initialCursor: Int) async -> Bool {
        guard let store else { return false }
        let cfg = configBox.get()
        var candidates: [PairedSessionNode] = cfg.pairedNodes.filter { $0.enabled && globalID.hasPrefix("\($0.nodeID):") }
        for node in cfg.pairedNodes where node.enabled && !globalID.hasPrefix("\(node.nodeID):") && (node.relayEnabled || node.roleMode == "multi_master") {
            candidates.append(node)
        }
        let client = nodeClient
        let redactSecrets = cfg.redactSecrets
        for node in candidates {
            var budget = SyncAdaptiveBudget()
            var cursor = initialCursor
            while !Task.isCancelled {
                let afterTurn: Int? = cursor >= 0 ? cursor : nil
                do {
                    let resp = try await runSyncWithRetry(budget: &budget) { timeout, _, curMaxBytes in
                        let req = AISessionBatchTurnsRequest(
                            items: [AISessionBatchTurnItem(id: globalID, afterTurn: afterTurn)],
                            maxBytes: curMaxBytes
                        )
                        return try await client.fetchBatchTurns(from: node, request: req, timeout: timeout)
                    }
                    _ = try await Task.detached(priority: .userInitiated) {
                        try store.applyHydratedTurns(
                            response: resp,
                            requestedAfterTurn: [globalID: afterTurn],
                            viaNodeID: node.nodeID,
                            redactSecrets: redactSecrets
                        )
                    }.value
                    if let nextCursor = resp.partialAfterTurn?[globalID] {
                        if nextCursor <= cursor { break }
                        cursor = nextCursor
                        continue
                    }
                    return !(resp.sessions ?? []).isEmpty
                } catch {
                    let nsErr = error as NSError
                    if nsErr.domain == "AISessionNodeClient" && (nsErr.code == 404 || nsErr.code == 405) {
                        if let remote = try? await client.fetchDetail(node: node, globalID: globalID) {
                            let resp = AISessionBatchTurnsResponse(ok: true, nodeID: node.nodeID, nodeName: node.nodeName, sessions: [remote], partialAfterTurn: nil, missingIDs: nil)
                            _ = try? await Task.detached(priority: .userInitiated) {
                                try store.applyHydratedTurns(response: resp, requestedAfterTurn: [globalID: nil], viaNodeID: node.nodeID, redactSecrets: redactSecrets)
                            }.value
                            return true
                        }
                    }
                    break
                }
            }
        }
        return false
    }

    private struct SyncAdaptiveBudget {
        var maxBytes: Int = AISessionSyncLimits.defaultBatchMaxBytes
        var limit: Int = AISessionSyncLimits.batchMaxItems
        var maxLimit: Int = AISessionSyncLimits.batchMaxItems
        var minBytes: Int = AISessionSyncLimits.minBatchMaxBytes
        var maxCap: Int = AISessionSyncLimits.maxBatchMaxBytes

        mutating func onSuccess(elapsedSeconds: TimeInterval) {
            if elapsedSeconds < 1.5 {
                maxBytes = min(maxCap, maxBytes + 32 * 1024)
                limit = min(maxLimit, limit + 2)
            } else if elapsedSeconds > 6.0 {
                backoff()
            }
        }

        mutating func backoff() {
            maxBytes = max(minBytes, maxBytes / 2)
            limit = max(1, limit / 2)
        }
    }

    nonisolated private static func isTransientSyncError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        let nsErr = error as NSError
        if nsErr.domain == "AISessionNodeClient" {
            return nsErr.code == 429 || nsErr.code == 502 || nsErr.code == 503 || nsErr.code == 504
        }
        if nsErr.domain == NSURLErrorDomain {
            switch nsErr.code {
            case NSURLErrorTimedOut,
                 NSURLErrorNetworkConnectionLost,
                 NSURLErrorNotConnectedToInternet,
                 NSURLErrorDataNotAllowed,
                 NSURLErrorInternationalRoamingOff,
                 NSURLErrorDNSLookupFailed:
                return true
            default:
                return false
            }
        }
        let lower = error.localizedDescription.lowercased()
        return lower.contains("timeout") || lower.contains("timed out") || lower.contains("reset") || lower.contains("eof")
    }

    nonisolated private func runSyncWithRetry<T>(
        budget: inout SyncAdaptiveBudget,
        operation: (_ timeout: TimeInterval, _ limit: Int, _ maxBytes: Int) async throws -> T
    ) async throws -> T {
        let backoffsNs: [UInt64] = [350_000_000, 1_000_000_000, 2_500_000_000]
        var lastError: Error?
        for attempt in 0...backoffsNs.count {
            try Task.checkCancellation()
            let curLimit = budget.limit
            let curMaxBytes = budget.maxBytes
            let start = Date()
            do {
                let result = try await operation(25.0, curLimit, curMaxBytes)
                budget.onSuccess(elapsedSeconds: Date().timeIntervalSince(start))
                return result
            } catch {
                lastError = error
                if attempt >= backoffsNs.count || !Self.isTransientSyncError(error) || Task.isCancelled {
                    throw error
                }
                budget.backoff()
                let base = backoffsNs[attempt]
                let jitter = UInt64.random(in: 0...(base / 4 + 1))
                try? await Task.sleep(nanoseconds: base + jitter)
            }
        }
        throw lastError ?? CancellationError()
    }

    // MARK: - Remote Node Sync & Discovery

    func syncAllNodes(quickFlush: Bool = false, forceFullRescan: Bool = false) async {
        startupSilentSyncTask?.cancel()
        startupSilentSyncTask = nil
        let cfg = configBox.get()
        let enabledNodes = cfg.pairedNodes.filter(\.enabled)
        if !quickFlush {
            isSyncing = true
        }
        defer {
            if !quickFlush {
                isSyncing = false
            }
        }

        if forceFullRescan {
            await performLocalScanOnly(forceFullRescan: true)
        }

        guard !enabledNodes.isEmpty else {
            if !quickFlush {
                await refreshLocalAndQuery(forceFullRescan: false)
                lastSyncAt = Date()
                showToast(L("已刷新本机会话（%ld 条）", localSessionCount), symbol: "arrow.triangle.2.circlepath")
            }
            return
        }

        if cfg.syncMode == .liveQueryOnly {
            await checkNodesHealth(enabledNodes, quickBudget: quickFlush)
            if enabledNodes.contains(where: { nodeStates[$0.nodeID]?.online == true }) {
                lastSyncAt = Date()
            }
            if !quickFlush {
                await refreshLocalAndQuery(forceFullRescan: false)
            }
            return
        }

        if quickFlush {
            // Decouple quickFlush budget from background syncNode tasks so slow peers
            // are never cancelled or falsely marked offline on search/digest calls.
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            for node in enabledNodes {
                Task { [weak self] in
                    await self?.syncNode(node, silent: true)
                    continuation.yield()
                }
            }
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    var completed = 0
                    for await _ in stream {
                        completed += 1
                        if completed >= enabledNodes.count { break }
                    }
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
                _ = await group.next()
                group.cancelAll()
            }
            continuation.finish()
        } else {
            await withTaskGroup(of: Void.self) { group in
                for node in enabledNodes {
                    group.addTask { [weak self] in
                        await self?.syncNode(node)
                    }
                }
            }
        }
        await refreshLocalAndQuery(forceFullRescan: false)
        if enabledNodes.contains(where: { nodeStates[$0.nodeID]?.online == true }) {
            lastSyncAt = Date()
        }
    }

    private func checkNodesHealth(_ nodes: [PairedSessionNode], quickBudget: Bool) async {
        enum HealthEvent { case done, timeout }
        var finished = 0
        let probe = self.healthProbe
        let nowFn = self.nowProvider
        await withTaskGroup(of: HealthEvent.self) { group in
            for node in nodes {
                group.addTask { [weak self] in
                    guard let self else { return .done }
                    do {
                        try await probe(node, Self.healthCheckTimeout)
                        await MainActor.run {
                            self.nodeStates[node.nodeID] = AISessionNodeRuntimeState(
                                online: true,
                                syncing: false,
                                lastError: nil,
                                lastCheckedAt: nowFn(),
                                consecutiveFailures: 0
                            )
                        }
                    } catch {
                        await MainActor.run {
                            let prevFailures = self.nodeStates[node.nodeID]?.consecutiveFailures ?? 0
                            self.nodeStates[node.nodeID] = AISessionNodeRuntimeState(
                                online: false,
                                syncing: false,
                                lastError: error.localizedDescription,
                                lastCheckedAt: nowFn(),
                                consecutiveFailures: prevFailures + 1
                            )
                        }
                    }
                    return .done
                }
            }
            if quickBudget {
                group.addTask {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    return .timeout
                }
            }
            while let event = await group.next() {
                switch event {
                case .done:
                    finished += 1
                    if finished >= nodes.count {
                        group.cancelAll()
                        return
                    }
                case .timeout:
                    group.cancelAll()
                    return
                }
            }
        }
    }

    func syncNode(_ node: PairedSessionNode, silent: Bool = false) async {
        guard let store else { return }
        let nodeID = node.nodeID
        if let existing = inFlightNodeSyncs[nodeID] {
            await existing.value
            return
        }

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            let latestNode = self.configBox.get().pairedNodes.first(where: { $0.nodeID == nodeID }) ?? node
            self.nodeStates[nodeID] = AISessionNodeRuntimeState(
                online: self.nodeStates[nodeID]?.online ?? false,
                syncing: true,
                syncPhase: "summaries",
                syncedCount: 0,
                pendingTurns: 0,
                lastError: nil,
                lastCheckedAt: self.nodeStates[nodeID]?.lastCheckedAt,
                consecutiveFailures: self.nodeStates[nodeID]?.consecutiveFailures ?? 0
            )

            let client = self.nodeClient
            let selfNodeID = self.adapters.nodeID
            let includeRemote = latestNode.relayEnabled || latestNode.roleMode == "multi_master"
            let initialConfigCursor = latestNode.lastCursorMs
            let initialConfigCursorID = latestNode.lastCursorID
            let redactSecrets = self.configBox.get().redactSecrets

            do {
                let storedCursor = await Task.detached(priority: .utility) {
                    store.loadNodeCursor(nodeID: nodeID)
                }.value
                var cursorMs = initialConfigCursor
                var cursorID = initialConfigCursorID
                if let storedCursor {
                    if storedCursor.lastCursorMs > cursorMs ||
                        (storedCursor.lastCursorMs == cursorMs && storedCursor.lastCursorID > cursorID) {
                        cursorMs = storedCursor.lastCursorMs
                        cursorID = storedCursor.lastCursorID
                    }
                }

                let persistCursorSnapshot: @MainActor (Int64, String, Int64, Int) -> Void = { curMs, curID, nowMs, cachedCount in
                    var cfg = self.configBox.get()
                    if let idx = cfg.pairedNodes.firstIndex(where: { $0.nodeID == nodeID }) {
                        cfg.pairedNodes[idx].lastCursorMs = curMs
                        cfg.pairedNodes[idx].lastCursorID = curID
                        cfg.pairedNodes[idx].lastSyncedAtMs = nowMs
                        cfg.pairedNodes[idx].cachedSessionCount = cachedCount
                        self.persistConfig(cfg)
                    }
                }

                // Phase 1: Lightweight 2D-cursor summary stream (no 20-page cap).
                // Start conservatively with limit=20 so first probe is safe against legacy v1 peers.
                var summaryBudget = SyncAdaptiveBudget()
                summaryBudget.limit = 20
                summaryBudget.maxLimit = 20
                summaryBudget.maxBytes = AISessionSyncLimits.summaryMaxBytes
                var totalFetched = 0
                var syncedSummaries = 0

                while !Task.isCancelled {
                    let curMsSnap = cursorMs
                    let curIDSnap = cursorID
                    let page = try await self.runSyncWithRetry(budget: &summaryBudget) { timeout, curLimit, curMaxBytes in
                        try await client.fetchChangesV2(
                            from: latestNode,
                            sinceCursorMs: curMsSnap,
                            afterID: curIDSnap,
                            limit: curLimit,
                            maxBytes: curMaxBytes,
                            summaryOnly: true,
                            cursorV2: true,
                            includeRemote: includeRemote,
                            excludeNode: selfNodeID,
                            timeout: timeout
                        )
                    }
                    if page.summaryOnly && summaryBudget.maxLimit < 150 {
                        summaryBudget.maxLimit = 150
                        if summaryBudget.limit < AISessionSyncLimits.defaultSummaryPageLimit {
                            summaryBudget.limit = AISessionSyncLimits.defaultSummaryPageLimit
                        }
                    }

                    let prevMs = cursorMs
                    let prevID = cursorID
                    var nextMs = page.nextCursorMs
                    var nextID = page.nextCursorID
                    if !page.summaryOnly && nextID.isEmpty, let last = page.sessions.last {
                        if nextMs <= 0 { nextMs = last.updatedAtMs }
                        nextID = last.globalID
                    }
                    let advanced = nextMs > prevMs || (nextMs == prevMs && nextID > prevID)
                    if advanced {
                        cursorMs = nextMs
                        cursorID = nextID
                    }
                    let sessions = page.sessions.filter { $0.nodeID != selfNodeID }
                    let saveMs = cursorMs
                    let saveID = cursorID
                    let isSummary = page.summaryOnly

                    if !sessions.isEmpty || advanced {
                        let persisted = await Task.detached(priority: .utility) { () -> (Int, Int64, Int)? in
                            var changed = 0
                            if !sessions.isEmpty {
                                let sanitized = sessions.map {
                                    AISessionSanitizer.sanitizeSession($0, redactSecrets: redactSecrets)
                                }
                                do {
                                    if isSummary {
                                        changed = try store.upsertSessionSummaries(sanitized, viaNodeID: nodeID)
                                    } else {
                                        try store.upsertSessions(sanitized, viaNodeID: nodeID)
                                        changed = sanitized.count
                                    }
                                } catch {
                                    return nil
                                }
                            }
                            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                            let cachedCount = store.totalSessionCount(nodeID: nodeID)
                            store.saveNodeCursor(
                                nodeID: nodeID,
                                lastCursorMs: saveMs,
                                lastCursorID: saveID,
                                syncedAtMs: nowMs,
                                cachedCount: cachedCount
                            )
                            return (changed, nowMs, cachedCount)
                        }.value

                        guard let (changed, nowMs, cachedCount) = persisted else {
                            throw NSError(
                                domain: "AISessionController",
                                code: -20,
                                userInfo: [NSLocalizedDescriptionKey: L("写入本地会话库失败。")]
                            )
                        }
                        totalFetched += changed
                        syncedSummaries += sessions.count
                        persistCursorSnapshot(saveMs, saveID, nowMs, cachedCount)
                        if changed > 0 {
                            await self.queryOnly()
                        }
                    }

                    self.nodeStates[nodeID] = AISessionNodeRuntimeState(
                        online: true,
                        syncing: true,
                        syncPhase: "summaries",
                        syncedCount: syncedSummaries,
                        pendingTurns: 0,
                        lastError: nil,
                        lastCheckedAt: self.nowProvider(),
                        consecutiveFailures: 0
                    )

                    if !page.hasMore || page.sessions.isEmpty || !advanced {
                        break
                    }
                }

                // Phase 2: Newest-first byte-budgeted turn hydration with per-session resume.
                var turnBudget = SyncAdaptiveBudget()
                var batchSupported = true

                while !Task.isCancelled {
                    let limitSnap = turnBudget.limit
                    let pendingInfo = await Task.detached(priority: .utility) {
                        (store.pendingTurnHydrations(nodeID: nodeID, limit: limitSnap),
                         store.countPendingTurnHydrations(nodeID: nodeID))
                    }.value
                    let pending = pendingInfo.0
                    let remaining = pendingInfo.1
                    guard !pending.isEmpty else { break }

                    self.nodeStates[nodeID] = AISessionNodeRuntimeState(
                        online: true,
                        syncing: true,
                        syncPhase: "turns",
                        syncedCount: syncedSummaries,
                        pendingTurns: remaining,
                        lastError: nil,
                        lastCheckedAt: self.nowProvider(),
                        consecutiveFailures: 0
                    )

                    if !batchSupported {
                        let item = pending[0]
                        do {
                            if let det = try await self.runSyncWithRetry(budget: &turnBudget, operation: { timeout, _, _ in
                                _ = timeout
                                return try await client.fetchDetail(node: latestNode, globalID: item.globalID)
                            }) {
                                let resp = AISessionBatchTurnsResponse(ok: true, nodeID: nodeID, nodeName: latestNode.nodeName, sessions: [det], partialAfterTurn: nil, missingIDs: nil)
                                let completed = (try? await Task.detached(priority: .utility) {
                                    try store.applyHydratedTurns(response: resp, requestedAfterTurn: [item.globalID: nil], viaNodeID: nodeID, redactSecrets: redactSecrets)
                                }.value) ?? 0
                                totalFetched += completed
                            }
                        } catch {
                            let nsErr = error as NSError
                            if nsErr.domain == "AISessionNodeClient" && nsErr.code == 404 {
                                let missingResp = AISessionBatchTurnsResponse(ok: true, nodeID: nodeID, nodeName: latestNode.nodeName, sessions: [], partialAfterTurn: nil, missingIDs: [item.globalID])
                                _ = try? await Task.detached(priority: .utility) {
                                    try store.applyHydratedTurns(response: missingResp, requestedAfterTurn: [:], viaNodeID: nodeID, redactSecrets: redactSecrets)
                                }.value
                                continue
                            }
                            throw error
                        }
                        continue
                    }

                    var reqItems: [AISessionBatchTurnItem] = []
                    var reqMap: [String: Int?] = [:]
                    for p in pending {
                        let afterTurn: Int? = (p.turnsCursor >= 0 && p.turnsTargetMs == p.updatedAtMs) ? p.turnsCursor : nil
                        reqItems.append(AISessionBatchTurnItem(id: p.globalID, afterTurn: afterTurn))
                        reqMap[p.globalID] = afterTurn
                    }
                    let itemsSnapshot = reqItems
                    let batchResp: AISessionBatchTurnsResponse
                    do {
                        batchResp = try await self.runSyncWithRetry(budget: &turnBudget) { timeout, curLimit, curMaxBytes in
                            let sliceLen = max(1, min(itemsSnapshot.count, curLimit))
                            let reqPayload = AISessionBatchTurnsRequest(
                                items: Array(itemsSnapshot.prefix(sliceLen)),
                                maxBytes: curMaxBytes
                            )
                            return try await client.fetchBatchTurns(from: latestNode, request: reqPayload, timeout: timeout)
                        }
                    } catch {
                        let nsErr = error as NSError
                        if nsErr.domain == "AISessionNodeClient" && (nsErr.code == 404 || nsErr.code == 405) {
                            batchSupported = false
                            continue
                        }
                        throw error
                    }

                    let completed = try await Task.detached(priority: .utility) {
                        try store.applyHydratedTurns(
                            response: batchResp,
                            requestedAfterTurn: reqMap,
                            viaNodeID: nodeID,
                            redactSecrets: redactSecrets
                        )
                    }.value
                    totalFetched += completed
                    if completed > 0 {
                        await self.queryOnly()
                    }
                    if (batchResp.sessions ?? []).isEmpty && (batchResp.missingIDs ?? []).isEmpty {
                        break
                    }
                }

                if Task.isCancelled {
                    var cancelledState = self.nodeStates[nodeID] ?? AISessionNodeRuntimeState()
                    cancelledState.syncing = false
                    cancelledState.syncPhase = ""
                    self.nodeStates[nodeID] = cancelledState
                    return
                }

                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                let finalCursorMs = cursorMs
                let finalCursorID = cursorID
                let cachedCount = await Task.detached(priority: .utility) {
                    let count = store.totalSessionCount(nodeID: nodeID)
                    store.saveNodeCursor(
                        nodeID: nodeID,
                        lastCursorMs: finalCursorMs,
                        lastCursorID: finalCursorID,
                        syncedAtMs: nowMs,
                        cachedCount: count
                    )
                    return count
                }.value

                persistCursorSnapshot(finalCursorMs, finalCursorID, nowMs, cachedCount)

                self.nodeStates[nodeID] = AISessionNodeRuntimeState(
                    online: true,
                    syncing: false,
                    syncPhase: "",
                    syncedCount: syncedSummaries,
                    pendingTurns: 0,
                    lastError: nil,
                    lastCheckedAt: self.nowProvider(),
                    consecutiveFailures: 0
                )
                self.lastSyncAt = self.nowProvider()
                if totalFetched > 0 {
                    await self.queryOnly()
                }
                if !silent && totalFetched > 0 {
                    self.showToast(L("已同步 %ld 条会话", totalFetched), symbol: "arrow.triangle.2.circlepath")
                }
            } catch {
                let prevFailures = self.nodeStates[nodeID]?.consecutiveFailures ?? 0
                self.nodeStates[nodeID] = AISessionNodeRuntimeState(
                    online: false,
                    syncing: false,
                    syncPhase: "",
                    lastError: error.localizedDescription,
                    lastCheckedAt: self.nowProvider(),
                    consecutiveFailures: prevFailures + 1
                )
                if !silent {
                    self.showToast(
                        L("同步 %@ 失败：%@", latestNode.nodeName, error.localizedDescription),
                        symbol: "exclamationmark.triangle.fill",
                        isError: true
                    )
                }
            }
        }
        inFlightNodeSyncs[nodeID] = task
        await task.value
        if inFlightNodeSyncs[nodeID] == task {
            inFlightNodeSyncs.removeValue(forKey: nodeID)
        }
    }

    func setDiscoveryScanning(_ enabled: Bool) {
        if enabled {
            isDiscoveryScanning = true
            let cfg = configBox.get()
            discovery.start(
                workerPort: cfg.workerPort,
                localNodeID: adapters.nodeID,
                bindInterface: cfg.bindInterface
            )
        } else {
            isDiscoveryScanning = false
            discovery.stop()
            discoveredNodes = []
        }
    }

    func triggerDiscoveryRescan() {
        guard isDiscoveryScanning else { return }
        discovery.triggerRescan()
    }

    var nearbyUnpairedNodes: [DiscoveredSessionNode] {
        let pairedIDs = Set(configBox.get().pairedNodes.map(\.nodeID))
        let pairedHosts = Set(configBox.get().pairedNodes.map(\.hostPort))
        return discoveredNodes.filter { node in
            if let nid = node.nodeID, pairedIDs.contains(nid) { return false }
            if pairedHosts.contains(node.hostPort) { return false }
            return true
        }
    }

    func pairDiscoveredNode(_ node: DiscoveredSessionNode, code: String) async throws -> PairedSessionNode {
        let uriOrHost: String
        if let nid = node.nodeID, let fp = node.fingerprint, !nid.isEmpty, !fp.isEmpty {
            uriOrHost = PrismSessionCrypto.buildPairingURI(
                hostPort: node.hostPort,
                nodeID: nid,
                nodeName: node.nodeName,
                platform: node.platform,
                fingerprint: fp,
                code: code
            )
        } else {
            uriOrHost = node.hostPort
        }
        return try await pairNode(uriOrHostPort: uriOrHost, code: code)
    }

    func refreshTailscalePeers() async {
        guard isDiscoveryScanning else { return }
        let port = configBox.get().workerPort
        let discovered = await AISessionNodeClient.discoverTailscalePeers(workerPort: port)
        tailscaleAvailable = discovered.available
        tailscalePeers = discovered.peers
        triggerDiscoveryRescan()
    }

    func pairNode(uriOrHostPort: String, code: String? = nil) async throws -> PairedSessionNode {
        let paired = try await nodeClient.pairNode(uriOrHostPort: uriOrHostPort, code: code)
        var cfg = configBox.get()
        cfg.pairedNodes.removeAll { $0.nodeID == paired.nodeID }
        cfg.pairedNodes.append(paired)
        persistConfig(cfg)
        let shouldAutoSync = cfg.syncMode == .incrementalMirror
        nodeStates[paired.nodeID] = AISessionNodeRuntimeState(
            online: true,
            syncing: shouldAutoSync,
            lastError: nil,
            lastCheckedAt: nowProvider(),
            consecutiveFailures: 0
        )
        showToast(L("已配对节点：%@", paired.nodeName), symbol: "checkmark.shield")
        if shouldAutoSync {
            Task { [weak self] in
                await self?.syncNode(paired)
            }
        }
        return paired
    }

    func setNodeEnabled(_ nodeID: String, enabled: Bool) {
        var cfg = configBox.get()
        guard let idx = cfg.pairedNodes.firstIndex(where: { $0.nodeID == nodeID }) else { return }
        cfg.pairedNodes[idx].enabled = enabled
        let nodeName = cfg.pairedNodes[idx].nodeName
        persistConfig(cfg)
        if enabled {
            showToast(L("已启用节点：%@", nodeName), symbol: "checkmark.circle")
        } else {
            showToast(L("已暂停节点：%@", nodeName), symbol: "pause.circle")
        }
        Task { [weak self] in
            await self?.queryOnly()
        }
    }

    func removePairedNode(_ nodeID: String) {
        inFlightNodeSyncs.removeValue(forKey: nodeID)?.cancel()
        var cfg = configBox.get()
        cfg.pairedNodes.removeAll { $0.nodeID == nodeID }
        persistConfig(cfg)
        nodeStates.removeValue(forKey: nodeID)
        try? store?.deleteNodeSessions(nodeID: nodeID)
        if selectedNodeFilter == nodeID {
            selectedNodeFilter = "all"
        }
        showToast(L("已移除节点。"), symbol: "trash")
        Task { [weak self] in
            await self?.queryOnly()
        }
    }

    func generateWorkerPairingTicket() throws {
        guard let workerServer else {
            throw NSError(domain: "AISessionController", code: -1, userInfo: [NSLocalizedDescriptionKey: L("工作节点服务未就绪。")])
        }
        let cfg = configBox.get()
        let port = cfg.workerPort
        do {
            try workerServer.start(port: port, bindInterface: cfg.bindInterface)
            workerServerRunning = workerServer.isRunning
            workerServerError = nil
            if workerServer.isRunning && workerServer.boundPort > 0 {
                let host = workerServer.boundIP
                    ?? AISessionWorkerServer.resolveAdvertiseHost(
                        bindingInterface: cfg.bindInterface,
                        in: availableInterfaces
                    )
                workerBoundAddress = host.map { "\($0):\(workerServer.boundPort)" }
            } else {
                workerBoundAddress = nil
            }
        } catch {
            workerServerRunning = false
            workerBoundAddress = nil
            workerServerError = error.localizedDescription
            throw error
        }
        let ticket = try workerServer.generatePairingTicket(port: port, bindInterface: cfg.bindInterface)
        let expectedCode = ticket.code
        activeWorkerPairURI = ticket.uri
        activeWorkerPairCode = expectedCode
        workerPairExpiryTask?.cancel()
        workerPairExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(PrismSessionCrypto.pairTicketTTLMs) * 1_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.activeWorkerPairCode == expectedCode, self.workerServer?.isPairingOpen() != true {
                self.activeWorkerPairURI = nil
                self.activeWorkerPairCode = nil
                self.workerPairExpiryTask = nil
            }
        }
        showToast(L("已生成 5 分钟有效的配对码。"), symbol: "qrcode")
    }

    private func handleWorkerPairingClosed(pairedMasterName: String?) {
        if workerServer?.isPairingOpen() != true {
            workerPairExpiryTask?.cancel()
            workerPairExpiryTask = nil
            activeWorkerPairURI = nil
            activeWorkerPairCode = nil
        }
        if let name = pairedMasterName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            showToast(L("已与 %@ 完成配对，已自动关闭配对", name), symbol: "checkmark.circle.fill")
        } else if pairedMasterName != nil {
            showToast(L("配对完成，已自动关闭配对"), symbol: "checkmark.circle.fill")
        }
    }

    // MARK: - Selection & Export

    nonisolated static func groupSessionsByDay(_ sessions: [CanonicalSession]) -> [AISessionDayGroup] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var buckets: [String: [CanonicalSession]] = [:]
        for session in sessions {
            let key = AIHubFormatter.dayBucketKey(fromMs: session.updatedAtMs)
            if buckets[key] == nil {
                order.append(key)
                titles[key] = AIHubFormatter.dayBucketTitle(fromMs: session.updatedAtMs)
            }
            buckets[key, default: []].append(session)
        }
        return order.map { AISessionDayGroup(key: $0, title: titles[$0] ?? $0, items: buckets[$0] ?? []) }
    }

    nonisolated private static func preRenderTurns(
        _ turns: [CanonicalTurn],
        upTo count: Int,
        existing: [Int: [AISessionRenderedMarkdownBlock]] = [:]
    ) -> [Int: [AISessionRenderedMarkdownBlock]] {
        guard count > 0 else { return [:] }
        var result: [Int: [AISessionRenderedMarkdownBlock]] = [:]
        for turn in turns.prefix(count) {
            if existing[turn.turnIndex] != nil { continue }
            guard !turn.assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            result[turn.turnIndex] = AISessionMarkdownParser.renderBlocks(turn.assistantText)
        }
        return result
    }

    private func cachePresentation(detail: CanonicalSession, renderedTurns: [Int: [AISessionRenderedMarkdownBlock]]) {
        let id = detail.globalID
        guard !id.isEmpty else { return }
        sessionPresentationCache[id] = CachedSessionPresentation(
            updatedAtMs: detail.updatedAtMs,
            turnCount: max(detail.turnCount, detail.turns.count),
            detail: detail,
            renderedTurns: renderedTurns
        )
        sessionPresentationLRU.removeAll { $0 == id }
        sessionPresentationLRU.append(id)
        while sessionPresentationLRU.count > Self.maxCachedSessionPresentations {
            let evicted = sessionPresentationLRU.removeFirst()
            sessionPresentationCache.removeValue(forKey: evicted)
        }
    }

    private func touchPresentationCache(globalID: String) {
        sessionPresentationLRU.removeAll { $0 == globalID }
        sessionPresentationLRU.append(globalID)
    }

    func selectSession(_ globalID: String?) {
        selectSessionTask?.cancel()
        selectSessionTask = nil
        renderMoreTask?.cancel()
        renderMoreTask = nil

        selectedSessionID = globalID
        guard let globalID, let store else {
            selectedSessionDetail = nil
            selectedSessionRenderedTurns = [:]
            isLoadingSessionDetail = false
            return
        }

        let summary = sessions.first { $0.globalID == globalID }
        if let cached = sessionPresentationCache[globalID],
           (summary == nil || (cached.updatedAtMs == summary!.updatedAtMs && cached.turnCount >= summary!.turnCount)) {
            touchPresentationCache(globalID: globalID)
            selectedSessionDetail = cached.detail
            selectedSessionRenderedTurns = cached.renderedTurns
            isLoadingSessionDetail = false
            return
        }

        selectedSessionDetail = nil
        selectedSessionRenderedTurns = [:]
        isLoadingSessionDetail = true

        let cfg = configBox.get()
        let isLiveOnly = cfg.syncMode == .liveQueryOnly
        let shouldRenderMarkdown = cfg.defaultRenderMarkdown
        let localNodeID = adapters.nodeID

        selectSessionTask = Task { [weak self] in
            let initial = await Task.detached(priority: .userInitiated) { () -> (
                session: CanonicalSession?,
                hydrated: Bool,
                turnsCursor: Int,
                rendered: [Int: [AISessionRenderedMarkdownBlock]]
            ) in
                let snapshot = store.loadSessionDetailSnapshot(globalID: globalID)
                let rendered: [Int: [AISessionRenderedMarkdownBlock]]
                if let session = snapshot.session, shouldRenderMarkdown {
                    rendered = Self.preRenderTurns(session.turns, upTo: Self.initialVisibleTurnWindow)
                } else {
                    rendered = [:]
                }
                return (snapshot.session, snapshot.hydrated, snapshot.turnsCursor, rendered)
            }.value

            guard let self, !Task.isCancelled, self.selectedSessionID == globalID else { return }
            let isLocalSession = initial.session?.nodeID == localNodeID
                || initial.session?.nodeID == "local"
                || globalID.hasPrefix("\(localNodeID):")

            if let localDetail = initial.session, (isLocalSession || initial.hydrated || !localDetail.turns.isEmpty) {
                self.selectedSessionDetail = localDetail
                self.selectedSessionRenderedTurns = initial.rendered
                self.cachePresentation(detail: localDetail, renderedTurns: initial.rendered)
                self.isLoadingSessionDetail = false

                if !isLocalSession && !initial.hydrated {
                    let didHydrate = await self.hydrateRemoteSessionOnDemand(globalID: globalID, initialCursor: initial.turnsCursor)
                    guard didHydrate, !Task.isCancelled, self.selectedSessionID == globalID else { return }
                    let refreshed = await Task.detached(priority: .userInitiated) { () -> (CanonicalSession?, [Int: [AISessionRenderedMarkdownBlock]]) in
                        guard let det = store.sessionDetail(globalID: globalID) else { return (nil, [:]) }
                        let rendered = shouldRenderMarkdown ? Self.preRenderTurns(det.turns, upTo: Self.initialVisibleTurnWindow) : [:]
                        return (det, rendered)
                    }.value
                    guard !Task.isCancelled, self.selectedSessionID == globalID, let det = refreshed.0 else { return }
                    self.selectedSessionDetail = det
                    self.selectedSessionRenderedTurns = refreshed.1
                    self.cachePresentation(detail: det, renderedTurns: refreshed.1)
                }
                return
            }

            if !isLocalSession && initial.session != nil && !initial.hydrated {
                _ = await self.hydrateRemoteSessionOnDemand(globalID: globalID, initialCursor: initial.turnsCursor)
                guard !Task.isCancelled, self.selectedSessionID == globalID else { return }
                let refreshed = await Task.detached(priority: .userInitiated) { () -> (CanonicalSession?, [Int: [AISessionRenderedMarkdownBlock]]) in
                    guard let det = store.sessionDetail(globalID: globalID) else { return (nil, [:]) }
                    let rendered = shouldRenderMarkdown ? Self.preRenderTurns(det.turns, upTo: Self.initialVisibleTurnWindow) : [:]
                    return (det, rendered)
                }.value
                guard !Task.isCancelled, self.selectedSessionID == globalID else { return }
                if let det = refreshed.0 {
                    self.selectedSessionDetail = det
                    self.selectedSessionRenderedTurns = refreshed.1
                    self.cachePresentation(detail: det, renderedTurns: refreshed.1)
                } else {
                    self.selectedSessionDetail = initial.session
                    self.selectedSessionRenderedTurns = initial.rendered
                }
                self.isLoadingSessionDetail = false
                return
            }

            if isLiveOnly, let remoteDetail = await self.fetchLiveRemoteDetail(globalID: globalID) {
                guard !Task.isCancelled, self.selectedSessionID == globalID else { return }
                let rendered: [Int: [AISessionRenderedMarkdownBlock]]
                if shouldRenderMarkdown {
                    let turns = remoteDetail.turns
                    rendered = await Task.detached(priority: .userInitiated) {
                        Self.preRenderTurns(turns, upTo: Self.initialVisibleTurnWindow)
                    }.value
                } else {
                    rendered = [:]
                }
                guard !Task.isCancelled, self.selectedSessionID == globalID else { return }
                self.selectedSessionDetail = remoteDetail
                self.selectedSessionRenderedTurns = rendered
                self.cachePresentation(detail: remoteDetail, renderedTurns: rendered)
            } else {
                self.selectedSessionDetail = initial.session
                self.selectedSessionRenderedTurns = initial.rendered
            }
            if self.selectedSessionID == globalID {
                self.isLoadingSessionDetail = false
            }
        }
    }

    func ensureRenderedMarkdown(for globalID: String, upToTurnCount count: Int) {
        guard configBox.get().defaultRenderMarkdown,
              selectedSessionID == globalID,
              let detail = selectedSessionDetail,
              detail.globalID == globalID,
              !detail.turns.isEmpty else {
            return
        }
        let existing = selectedSessionRenderedTurns
        let slice = Array(detail.turns.prefix(max(0, count)))
        let needsWork = slice.contains { turn in
            existing[turn.turnIndex] == nil && !turn.assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard needsWork else { return }

        renderMoreTask?.cancel()
        renderMoreTask = Task { [weak self] in
            let renderedDelta = await Task.detached(priority: .userInitiated) {
                Self.preRenderTurns(slice, upTo: slice.count, existing: existing)
            }.value
            guard let self, !Task.isCancelled, self.selectedSessionID == globalID, !renderedDelta.isEmpty else { return }
            var merged = self.selectedSessionRenderedTurns
            for (k, v) in renderedDelta {
                merged[k] = v
            }
            self.selectedSessionRenderedTurns = merged
            if let current = self.selectedSessionDetail, current.globalID == globalID {
                self.cachePresentation(detail: current, renderedTurns: merged)
            }
        }
    }

    func outline(for globalID: String) async -> AISessionOutlineResponse? {
        await sessionsGatewayOutline(globalID: globalID)
    }

    func exportMarkdown(for session: CanonicalSession) -> String {
        let hydrated = (session.turns.isEmpty ? store?.sessionDetail(globalID: session.globalID) : nil) ?? session
        let cfg = configBox.get()
        return AISessionStore.formatMarkdown(
            session: hydrated,
            includeMetadataHeader: cfg.exportIncludeMetadataHeader,
            includeToolSummary: cfg.exportIncludeToolSummary
        )
    }

    func exportHandoffMarkdown(for session: CanonicalSession, lastTurns: Int? = nil) -> String {
        let hydrated = (session.turns.isEmpty ? store?.sessionDetail(globalID: session.globalID) : nil) ?? session
        let effectiveTurns = lastTurns ?? configBox.get().handoffDefaultTurns
        return AISessionStore.formatHandoffMarkdown(session: hydrated, lastTurns: effectiveTurns)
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

    func showToast(_ message: String, symbol: String = "checkmark.circle", isError: Bool = false) {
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
            "bindInterface": cfg.bindInterface,
            "localNodeID": adapters.nodeID,
            "totalSessionCount": total,
            "countsByTool": counts,
            "pairedNodeCount": cfg.pairedNodes.count,
        ]
    }

    nonisolated func sessionsGatewaySync(quickFlush: Bool, forceFullRescan: Bool) async -> Bool {
        await syncAllNodes(quickFlush: quickFlush, forceFullRescan: forceFullRescan)
        return true
    }

    nonisolated func sessionsGatewayDigest(filter: AISessionQueryFilter, quickFlush: Bool) async -> AISessionDigestResponse {
        let cfg = configBox.get()
        var flushed = false
        var resolvedFilter = filter
        let rawNode = filter.nodeID
        resolvedFilter.nodeID = resolveNodeFilter(filter.nodeID)

        if quickFlush {
            await syncAllNodes(quickFlush: true)
            flushed = true
        }
        guard let store else {
            return AISessionDigestResponse(ok: false, query: filter.query, totalMatched: 0, flushedNodes: flushed, items: [])
        }
        var localDigest = store.buildDigest(filter: resolvedFilter, flushedNodes: flushed)

        if cfg.syncMode == .liveQueryOnly && rawNode != "local" && resolvedFilter.nodeID != adapters.nodeID {
            let matchingNodes = cfg.pairedNodes.filter { node in
                node.enabled && (resolvedFilter.nodeID == nil || resolvedFilter.nodeID == node.nodeID)
            }
            if !matchingNodes.isEmpty {
                let remoteSessions = await fetchLiveRemoteSearch(
                    nodes: matchingNodes,
                    query: resolvedFilter.query,
                    tools: resolvedFilter.tools,
                    project: resolvedFilter.project,
                    days: resolvedFilter.days,
                    limit: resolvedFilter.limit
                )
                var existing = Set(localDigest.items.map(\.globalID))
                for s in remoteSessions where existing.insert(s.globalID).inserted {
                    localDigest.items.append(AISessionDigestItem(
                        globalID: s.globalID,
                        nodeID: s.nodeID,
                        nodeName: s.nodeName,
                        tool: s.tool,
                        viaOrchestrator: s.viaOrchestrator,
                        projectName: s.projectName,
                        projectPath: s.projectPath,
                        title: s.title,
                        turnCount: s.turnCount,
                        updatedAtMs: s.updatedAtMs,
                        models: s.models,
                        snippet: AISessionSanitizer.previewText(s.title, maxChars: 140)
                    ))
                }
                localDigest.items.sort { $0.updatedAtMs > $1.updatedAtMs }
                localDigest.totalMatched = max(localDigest.totalMatched, localDigest.items.count)
                if localDigest.items.count > resolvedFilter.limit {
                    localDigest.items = Array(localDigest.items.prefix(resolvedFilter.limit))
                }
            }
        }
        return localDigest
    }

    nonisolated func sessionsGatewayOutline(globalID: String) async -> AISessionOutlineResponse? {
        if let store {
            let status = store.isSessionTurnsHydrated(globalID: globalID)
            if status.exists && !status.hydrated {
                _ = await hydrateRemoteSessionOnDemand(globalID: globalID, initialCursor: status.turnsCursor)
            }
            if let local = store.buildOutline(globalID: globalID) {
                return local
            }
        }
        guard configBox.get().syncMode == .liveQueryOnly,
              let remote = await fetchLiveRemoteDetail(globalID: globalID) else {
            return nil
        }
        let outlineTurns = remote.turns.map { t in
            AISessionOutlineTurn(
                turnIndex: t.turnIndex,
                timestampMs: t.timestampMs,
                userPreview: AISessionSanitizer.previewText(t.userText, maxChars: 120),
                assistantPreview: AISessionSanitizer.previewText(t.assistantText, maxChars: 160),
                toolCount: t.toolSummary.count,
                approxChars: t.userText.count + t.assistantText.count
            )
        }
        return AISessionOutlineResponse(
            ok: true,
            globalID: remote.globalID,
            nodeID: remote.nodeID,
            nodeName: remote.nodeName,
            tool: remote.tool,
            viaOrchestrator: remote.viaOrchestrator,
            projectName: remote.projectName,
            projectPath: remote.projectPath,
            gitBranch: remote.gitBranch,
            title: remote.title,
            models: remote.models,
            touchedFiles: remote.touchedFiles,
            startedAtMs: remote.startedAtMs,
            updatedAtMs: remote.updatedAtMs,
            turnCount: max(remote.turnCount, remote.turns.count),
            outline: outlineTurns
        )
    }

    nonisolated func sessionsGatewayExcerpt(globalID: String, fromTurn: Int, toTurn: Int, maxChars: Int) async -> AISessionExcerptResponse? {
        if let store {
            let status = store.isSessionTurnsHydrated(globalID: globalID)
            if status.exists && !status.hydrated {
                _ = await hydrateRemoteSessionOnDemand(globalID: globalID, initialCursor: status.turnsCursor)
            }
            if let local = store.buildExcerpt(globalID: globalID, fromTurn: fromTurn, toTurn: toTurn, maxChars: maxChars) {
                return local
            }
        }
        guard configBox.get().syncMode == .liveQueryOnly,
              let remote = await fetchLiveRemoteDetail(globalID: globalID),
              let store else {
            return nil
        }
        // Build excerpt using same budget logic without persisting into local DB
        let safeFrom = max(1, fromTurn)
        let safeTo = max(safeFrom, toTurn)
        let safeMax = max(200, min(maxChars, 100_000))
        _ = store
        let filtered = remote.turns.filter { $0.turnIndex >= safeFrom && $0.turnIndex <= safeTo }
        var acc = 0
        var truncated = false
        var chosen: [CanonicalTurn] = []
        for var turn in filtered {
            let cost = turn.userText.count + turn.assistantText.count + turn.toolSummary.joined(separator: " ").count
            if acc + cost <= safeMax {
                chosen.append(turn)
                acc += cost
            } else {
                let remaining = max(0, safeMax - acc)
                if remaining > 60 {
                    let half = remaining / 2
                    if turn.userText.count > half { turn.userText = String(turn.userText.prefix(half)) + "..." }
                    let asstBudget = max(20, remaining - turn.userText.count)
                    if turn.assistantText.count > asstBudget { turn.assistantText = String(turn.assistantText.prefix(asstBudget)) + "..." }
                    chosen.append(turn)
                }
                truncated = true
                break
            }
        }
        return AISessionExcerptResponse(
            ok: true,
            globalID: remote.globalID,
            title: remote.title,
            tool: remote.tool,
            nodeName: remote.nodeName,
            fromTurn: safeFrom,
            toTurn: safeTo,
            maxChars: safeMax,
            truncated: truncated,
            turns: chosen
        )
    }

    nonisolated func sessionsGatewayHandoff(globalID: String, lastTurns: Int) async -> String? {
        if let store {
            let status = store.isSessionTurnsHydrated(globalID: globalID)
            if status.exists && !status.hydrated {
                _ = await hydrateRemoteSessionOnDemand(globalID: globalID, initialCursor: status.turnsCursor)
            }
            if let local = store.buildHandoff(globalID: globalID, lastTurns: lastTurns) {
                return local
            }
        }
        guard configBox.get().syncMode == .liveQueryOnly,
              let remote = await fetchLiveRemoteDetail(globalID: globalID) else {
            return nil
        }
        return AISessionStore.formatHandoffMarkdown(session: remote, lastTurns: lastTurns)
    }
}
