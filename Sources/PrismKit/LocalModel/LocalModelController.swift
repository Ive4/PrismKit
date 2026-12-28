// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import SwiftUI

struct LocalModelToastItem: Equatable, Identifiable {
    let id = UUID()
    let message: String
    let symbol: String
    let tint: Color
    let isError: Bool

    static func == (lhs: LocalModelToastItem, rhs: LocalModelToastItem) -> Bool {
        lhs.id == rhs.id && lhs.message == rhs.message && lhs.isError == rhs.isError
    }
}

@MainActor
final class LocalModelController: ObservableObject, @unchecked Sendable {
    private(set) static var isInstantiated = false
    static let shared: LocalModelController = {
        isInstantiated = true
        return LocalModelController()
    }()

    // Navigation & UI state
    @Published var selectedSection: LocalModelWorkbenchSection = .installed
    @Published var toast: LocalModelToastItem?
    @Published var countdownNow: Date = Date()

    // Gateway & Runtimes
    @Published var gatewayRunning = false
    @Published var gatewayPort = LocalModelConfig.defaultGatewayPort
    @Published var gatewayError: String?
    @Published var runtimeStatus = LocalRuntimeStatus() {
        didSet { gatewayRuntimeSnapshot.set(runtimeStatus) }
    }
    @Published var isInstallingRuntime = false
    @Published var installingRuntimeLabel = ""

    // Installed & Running Models
    @Published var installedModels: [LocalInstalledModel] = [] {
        didSet { gatewayInstalledSnapshot.set(installedModels) }
    }
    @Published var runningWorkers: [LocalRunningWorker] = []
    @Published var isScanning = false
    @Published var lastScanElapsedMs: Double = 0
    @Published var selectedModelID: String?
    @Published var pendingDeleteModel: LocalInstalledModel?
    @Published var busyModelIDs: Set<String> = []
    @Published var isComputingSHA = false

    // Discovery & Space Health
    @Published var unmanagedCandidates: [LocalUnmanagedCandidate] = []
    @Published var spaceHealth: LocalSpaceHealthReport?
    @Published var isAnalyzingHealth = false

    // Explore & Downloads
    @Published var exploreSource: LocalModelRegistrySource = .huggingface
    @Published var exploreFormat: LocalModelFormatFilter = .all
    @Published var exploreCapability: LocalModelCapabilityFilter = .all
    @Published var exploreSort: LocalModelSortOrder = .downloads
    @Published var exploreQuery = ""
    @Published var searchResults: [LocalRemoteModelCandidate] = []
    @Published var searchHasMore = false
    @Published var searchTotalCount = 0
    @Published var isSearching = false
    @Published var isLoadingMore = false
    @Published var searchError: String?
    @Published var loadingVariantIDs: Set<String> = []
    @Published var downloadJobs: [LocalModelDownloadJob] = []

    // Benchmark
    @Published var benchmarkSelectedModelID = ""
    @Published var benchmarkPreset: LocalBenchmarkPreset = .toolTitle
    @Published var benchmarkPrompt = LocalBenchmarkPreset.toolTitle.defaultPrompt
    @Published var benchmarkContextLength = 8192
    @Published var benchmarkDisableThinking = true
    @Published var benchmarkUnloadAfter = false
    @Published var benchmarkOutput = ""
    @Published var benchmarkIsRunning = false
    @Published var benchmarkIsColdLoading = false
    @Published var benchmarkMetrics: LocalBenchmarkMetrics?
    @Published var benchmarkError: String?

    // Alma Integration & Logs
    @Published var almaStatus = LocalAlmaConnectionStatus()
    @Published var isSyncingAlma = false
    @Published var diagnosticLogs: [LocalDiagnosticLogEntry] = []

    let scanner = LocalModelScanner()
    let registryClient = LocalModelRegistryClient()
    let runtimeManager: LocalModelRuntimeManager
    let gatewayServer = LocalModelGatewayServer()
    let almaIntegrator = LocalModelAlmaIntegrator()

    private let configStore: ConfigStore
    private nonisolated let configSnapshot: Locked<AppConfig>
    private let gatewayInstalledSnapshot = Locked<[LocalInstalledModel]>([])
    private let gatewayRuntimeSnapshot = Locked<LocalRuntimeStatus>(LocalRuntimeStatus())
    private var downloadTasks: [String: Task<Void, Never>] = [:]
    private var benchmarkTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?
    private var countdownTimer: Timer?
    private var searchOffset = 0
    private let maxLogEntries = 400
    private let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var totalMemoryGB: Int {
        Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0).rounded())
    }

    var totalHotRSSBytes: Int64 {
        runningWorkers.reduce(0) { $0 + $1.rssBytes }
    }

    var activeDownloadJob: LocalModelDownloadJob? {
        downloadJobs.first { $0.state.isActive }
    }

    var hasActiveDownloads: Bool {
        activeDownloadJob != nil
    }

    init(configStore: ConfigStore = .shared) {
        self.configStore = configStore
        self.configSnapshot = configStore.snapshot
        self.runtimeManager = LocalModelRuntimeManager(configProvider: {
            configStore.snapshot.get().localModels
        })
        self.gatewayPort = configStore.config.localModels.gatewayPort

        gatewayServer.delegate = self
        gatewayServer.onStateChanged = { [weak self] running, port, err in
            Task { @MainActor in
                self?.gatewayRunning = running
                if port > 0 { self?.gatewayPort = port }
                self?.gatewayError = err
            }
        }
        runtimeManager.onWorkersChanged = { [weak self] workers in
            Task { @MainActor in
                self?.runningWorkers = workers
                self?.syncCountdownTimer()
            }
        }
        runtimeManager.onLogLine = { [weak self] source, level, msg in
            Task { @MainActor in
                self?.appendLog(source: source, level: level, message: msg)
            }
        }
    }

    // MARK: - Lifecycle & Gateway

    func startGatewayIfNeeded() {
        let cfg = configStore.config.localModels
        guard cfg.enabled && cfg.gatewayAutoStart else { return }
        if (gatewayRunning || gatewayServer.isRunning) && gatewayServer.boundPort == cfg.gatewayPort {
            return
        }
        startGatewayNow()
    }

    func startGatewayNow() {
        let port = configStore.config.localModels.gatewayPort
        do {
            try gatewayServer.start(port: port)
            gatewayRunning = gatewayServer.isRunning
            if gatewayServer.boundPort > 0 {
                gatewayPort = gatewayServer.boundPort
            }
            gatewayError = nil
            appendLog(source: "gateway", level: "INFO", message: "Gateway listening on http://127.0.0.1:\(gatewayServer.boundPort)/v1")
        } catch {
            gatewayRunning = false
            gatewayError = error.localizedDescription
            appendLog(source: "gateway", level: "ERROR", message: "Gateway failed to start on port \(port): \(error.localizedDescription)")
        }
    }

    func stopGateway() {
        gatewayServer.stop()
        gatewayRunning = false
        gatewayError = nil
    }

    func applyConfig(_ cfg: LocalModelConfig) {
        if !cfg.enabled {
            stopGateway()
            _ = runtimeManager.unloadAllWorkers()
            return
        }
        if cfg.gatewayAutoStart {
            if !gatewayRunning || gatewayPort != cfg.gatewayPort {
                startGatewayNow()
            }
        } else if gatewayRunning {
            stopGateway()
        }
    }

    func handleMemoryPressure(_ level: MemoryPressureResponder.Level) {
        runtimeManager.handleMemoryPressure(level)
    }

    func shutdownSync() {
        benchmarkTask?.cancel()
        downloadTasks.values.forEach { $0.cancel() }
        countdownTimer?.invalidate()
        countdownTimer = nil
        gatewayServer.stop()
        runtimeManager.shutdownSync()
    }

    func ensureInitializedAndRefresh() {
        startGatewayIfNeeded()
        Task { await refreshAll() }
    }

    // MARK: - Refresh & Disk Scan

    func refreshAll() async {
        let cfg = configStore.config.localModels
        isScanning = true
        let rt = await Task.detached(priority: .utility) {
            self.runtimeManager.detectRuntimes(config: cfg)
        }.value
        runtimeStatus = rt

        let scanRes = await Task.detached(priority: .utility) {
            self.scanner.scan(config: cfg)
        }.value
        installedModels = scanRes.installedModels
        unmanagedCandidates = scanRes.unmanagedCandidates
        lastScanElapsedMs = scanRes.elapsedMs
        runningWorkers = runtimeManager.currentWorkers()
        syncCountdownTimer()
        isScanning = false

        normalizeAndEnsureDefaultBindings()
        let latestCfg = configStore.config.localModels

        // Keep benchmark selection valid without pre-selecting arbitrary recommended models
        if !benchmarkSelectedModelID.isEmpty && !installedModels.contains(where: { $0.id == benchmarkSelectedModelID }) {
            benchmarkSelectedModelID = ""
        }
        if benchmarkSelectedModelID.isEmpty, let first = installedModels.first(where: { $0.id == latestCfg.activeToolModelID }) ?? installedModels.first {
            benchmarkSelectedModelID = first.id
        }

        await refreshAlmaStatus()
        if latestCfg.enabled && almaStatus.reachable && (!installedModels.filter(\.enabled).isEmpty || almaStatus.providerID != nil) {
            if (try? await almaIntegrator.syncProvider(config: latestCfg, installedModels: installedModels)) != nil {
                await refreshAlmaStatus()
            }
        }
    }

    func refreshRuntimesOnly() async {
        let cfg = configStore.config.localModels
        runtimeStatus = await Task.detached(priority: .utility) {
            self.runtimeManager.detectRuntimes(config: cfg)
        }.value
    }

    func refreshSpaceHealth() async {
        isAnalyzingHealth = true
        let cfg = configStore.config.localModels
        let activePaths = Set(downloadJobs.filter { $0.state.isActive }.map(\.targetPath))
        let report = await Task.detached(priority: .utility) {
            self.scanner.analyzeSpaceHealth(config: cfg, activeDownloadPaths: activePaths)
        }.value
        spaceHealth = report
        isAnalyzingHealth = false
    }

    func installLlamaCpp() async {
        guard !isInstallingRuntime else { return }
        isInstallingRuntime = true
        installingRuntimeLabel = "llama.cpp"
        defer { isInstallingRuntime = false; installingRuntimeLabel = "" }
        do {
            try await runtimeManager.installLlamaCpp()
            await refreshRuntimesOnly()
            showToast(L("llama.cpp 已安装就绪"), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func installMLXEnvironment(includeVLLM: Bool, clearExisting: Bool = false) async {
        guard !isInstallingRuntime else { return }
        isInstallingRuntime = true
        installingRuntimeLabel = includeVLLM ? "vllm-mlx + mlx-lm" : "mlx-lm + mlx-vlm"
        defer { isInstallingRuntime = false; installingRuntimeLabel = "" }
        do {
            try await runtimeManager.installMLXEnvironment(includeVLLM: includeVLLM, clearExisting: clearExisting)
            await refreshRuntimesOnly()
            showToast(L("MLX 运行环境已配置完成"), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    // MARK: - Model Lifecycle & Management

    func toggleModelEnabled(_ model: LocalInstalledModel, enabled: Bool) {
        scanner.setModelEnabled(model, enabled: enabled)
        if let idx = installedModels.firstIndex(where: { $0.id == model.id }) {
            installedModels[idx].enabled = enabled
        }
        if !enabled {
            _ = runtimeManager.unloadWorker(modelID: model.id)
        }
        Task { await syncAlmaProviderQuietly() }
    }

    func preloadModel(_ model: LocalInstalledModel) async {
        busyModelIDs.insert(model.id)
        defer { busyModelIDs.remove(model.id) }
        do {
            _ = try await runtimeManager.preload(model: model)
            runningWorkers = runtimeManager.currentWorkers()
            syncCountdownTimer()
            showToast(L("已预热加载：%@", model.displayName), symbol: "bolt.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func unloadModel(_ modelID: String) {
        _ = runtimeManager.unloadWorker(modelID: modelID)
        runningWorkers = runtimeManager.currentWorkers()
        syncCountdownTimer()
        showToast(L("已卸载常驻内存"), symbol: "memorychip", tint: .green)
    }

    func unloadAllModels() {
        let res = runtimeManager.unloadAllWorkers()
        runningWorkers = runtimeManager.currentWorkers()
        syncCountdownTimer()
        if res.count > 0 {
            showToast(L("已释放 %ld 个模型（约 %@）", res.count, PrismByteFormatter.format(res.freedBytes)), symbol: "memorychip", tint: .green)
        }
    }

    func computeSHA256(for model: LocalInstalledModel) async {
        guard model.backend == .llamaCpp else { return }
        isComputingSHA = true
        defer { isComputingSHA = false }
        let path = model.canonicalPath
        let sha = await Task.detached(priority: .utility) {
            LocalModelScanner.computeSHA256(of: URL(fileURLWithPath: path))
        }.value
        if let sha {
            scanner.updateModelSHA256(path: path, sha256: sha)
            if let idx = installedModels.firstIndex(where: { $0.id == model.id }) {
                installedModels[idx].sha256 = sha
            }
            showToast(L("已完成 SHA-256 核验"), symbol: "checkmark.shield.fill", tint: .green)
        }
    }

    func confirmDeleteModel(_ model: LocalInstalledModel) async {
        pendingDeleteModel = nil
        _ = runtimeManager.unloadWorker(modelID: model.id)
        if configStore.config.localModels.activeToolModelID == model.id {
            configStore.config.localModels.activeToolModelID = ""
        }
        if configStore.config.localModels.activeVisionModelID == model.id {
            configStore.config.localModels.activeVisionModelID = ""
        }
        do {
            try scanner.removeModel(model, moveManagedToTrash: !model.isReadonlyExternal)
            await refreshAll()
            showToast(model.isReadonlyExternal ? L("已解除引用") : L("已移入废纸篓"), symbol: "trash", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func importLocalURL(_ url: URL) async {
        do {
            let model = try scanner.importLocalPath(url)
            await refreshAll()
            selectedModelID = model.id
            showToast(L("已零拷贝挂载：%@", model.displayName), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func adoptCandidates(_ candidates: [LocalUnmanagedCandidate]) async {
        guard !candidates.isEmpty else { return }
        let added = scanner.adoptExternalModels(candidates: candidates)
        await refreshAll()
        showToast(L("已零拷贝纳管 %ld 个模型", added), symbol: "checkmark.circle.fill", tint: .green)
    }

    func ignoreCandidate(_ candidate: LocalUnmanagedCandidate) async {
        let key = LocalModelScanner.canonicalizedPath(candidate.canonicalPath)
        if !configStore.config.localModels.ignoredUnmanagedPaths.contains(key) {
            configStore.config.localModels.ignoredUnmanagedPaths.append(key)
        }
        unmanagedCandidates.removeAll { LocalModelScanner.canonicalizedPath($0.canonicalPath) == key }
    }

    func trashSpaceHealthPaths(_ paths: [String]) async {
        let res = await Task.detached(priority: .utility) {
            self.scanner.trashFiles(at: paths)
        }.value
        await refreshSpaceHealth()
        await refreshAll()
        if res.failed == 0 {
            showToast(L("已将 %ld 项移至废纸篓", res.trashed), symbol: "trash", tint: .green)
        } else {
            showToast(L("已移除 %ld 项，%ld 项失败", res.trashed, res.failed), symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
        }
    }

    // MARK: - Bindings (Alma & PrismKit Translation)

    func refreshAlmaStatus() async {
        let cfg = configStore.config.localModels
        almaStatus = await almaIntegrator.probeStatus(config: cfg)
        if let providerID = almaStatus.providerID,
           let current = almaStatus.currentToolModel,
           current.hasPrefix("\(providerID):") {
            let suffix = String(current.dropFirst(providerID.count + 1))
            if suffix != LocalModelConfig.toolAlias {
                let normalized = LocalModelConfig.normalizeModelID(suffix)
                if let matched = installedModels.first(where: { $0.enabled && LocalModelConfig.normalizeModelID($0.id) == normalized }),
                   configStore.config.localModels.activeToolModelID != matched.id {
                    configStore.config.localModels.activeToolModelID = matched.id
                }
            }
        }
    }

    private func normalizeAndEnsureDefaultBindings() {
        let normalizedTool = LocalModelConfig.normalizeModelID(configStore.config.localModels.activeToolModelID)
        if configStore.config.localModels.activeToolModelID != normalizedTool {
            configStore.config.localModels.activeToolModelID = normalizedTool
        }
        let normalizedVision = LocalModelConfig.normalizeModelID(configStore.config.localModels.activeVisionModelID)
        if configStore.config.localModels.activeVisionModelID != normalizedVision {
            configStore.config.localModels.activeVisionModelID = normalizedVision
        }
        let enabled = installedModels.filter(\.enabled)
        if !enabled.isEmpty {
            let currentTool = configStore.config.localModels.activeToolModelID
            if currentTool.isEmpty || !enabled.contains(where: { $0.id == currentTool }) {
                let preferred = enabled.first(where: \.supportsTools) ?? enabled[0]
                configStore.config.localModels.activeToolModelID = preferred.id
            }
        }
    }

    func syncAlmaProvider() async {
        guard !isSyncingAlma else { return }
        isSyncingAlma = true
        defer { isSyncingAlma = false }
        normalizeAndEnsureDefaultBindings()
        startGatewayIfNeeded()
        do {
            _ = try await almaIntegrator.syncProvider(config: configStore.config.localModels, installedModels: installedModels)
            await refreshAlmaStatus()
            showToast(L("已同步到 Alma（PrismKit Local）"), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
        }
    }

    func bindAsAlmaToolModel(_ model: LocalInstalledModel) async {
        configStore.config.localModels.activeToolModelID = model.id
        startGatewayIfNeeded()
        isSyncingAlma = true
        defer { isSyncingAlma = false }
        do {
            _ = try await almaIntegrator.bindRole(
                role: "tool",
                config: configStore.config.localModels,
                installedModels: installedModels
            )
            await refreshAlmaStatus()
            showToast(L("已将 %@ 设为 Alma 工具模型", model.displayName), symbol: "checkmark.circle.fill", tint: .green)
            if model.enabled {
                Task.detached { [runtimeManager] in
                    _ = try? await runtimeManager.preload(model: model)
                }
            }
        } catch {
            showToast(L("本地已切换；同步 Alma 失败：%@", error.localizedDescription), symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
        }
    }

    func bindAsAlmaVisionModel(_ model: LocalInstalledModel) async {
        configStore.config.localModels.activeVisionModelID = model.id
        startGatewayIfNeeded()
        isSyncingAlma = true
        defer { isSyncingAlma = false }
        do {
            _ = try await almaIntegrator.bindRole(
                role: "vision",
                config: configStore.config.localModels,
                installedModels: installedModels
            )
            await refreshAlmaStatus()
            showToast(L("已将 %@ 设为 Alma 视觉模型", model.displayName), symbol: "checkmark.circle.fill", tint: .green)
        } catch {
            showToast(L("本地已切换；同步 Alma 失败：%@", error.localizedDescription), symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
        }
    }

    func bindAsPrismTranslationModel(_ model: LocalInstalledModel) {
        startGatewayIfNeeded()
        configStore.config.translation.provider = .openAI
        configStore.config.translation.openAIBaseURL = configStore.config.localModels.resolvedGatewayBaseURL
        configStore.config.translation.openAIModel = model.id
        configStore.config.translation.openAIAPIKey = "prismkit-local"
        showToast(L("已将 %@ 设为 PrismKit 翻译模型", model.displayName), symbol: "checkmark.circle.fill", tint: .green)
    }

    private func syncAlmaProviderQuietly() async {
        let cfg = configStore.config.localModels
        guard cfg.enabled else { return }
        normalizeAndEnsureDefaultBindings()
        let models = installedModels
        guard !models.filter(\.enabled).isEmpty || almaStatus.providerID != nil else { return }
        _ = try? await almaIntegrator.syncProvider(config: configStore.config.localModels, installedModels: models)
        await refreshAlmaStatus()
    }

    // MARK: - Explore & Remote Search

    func performSearch(reset: Bool = true) async {
        if reset {
            searchOffset = 0
            isSearching = true
            searchError = nil
        } else {
            guard searchHasMore && !isLoadingMore && !isSearching else { return }
            isLoadingMore = true
        }
        defer {
            isSearching = false
            isLoadingMore = false
        }

        let cfg = configStore.config.localModels
        do {
            let result = try await registryClient.searchModels(
                query: exploreQuery,
                source: exploreSource,
                format: exploreFormat,
                capability: exploreCapability,
                sort: exploreSort,
                hfBaseURL: cfg.resolvedHFMirrorBaseURL,
                offset: searchOffset,
                limit: 24
            )
            if reset {
                searchResults = result.candidates
            } else {
                let existing = Set(searchResults.map(\.id))
                searchResults.append(contentsOf: result.candidates.filter { !existing.contains($0.id) })
            }
            searchOffset += result.candidates.count
            searchHasMore = result.hasMore
            searchTotalCount = result.totalCount
        } catch {
            searchError = error.localizedDescription
        }
    }

    func fetchRepoInspection(for repoID: String, source: LocalModelRegistrySource) async -> LocalRemoteRepoInspection? {
        loadingVariantIDs.insert(repoID)
        defer { loadingVariantIDs.remove(repoID) }
        let baseURL = configStore.config.localModels.resolvedHFMirrorBaseURL
        do {
            let inspection = try await registryClient.fetchRepoInspection(repoID: repoID, source: source, hfBaseURL: baseURL)
            if let idx = searchResults.firstIndex(where: { $0.repoID == repoID && $0.source == source }) {
                searchResults[idx].variants = inspection.variants
                if searchResults[idx].architecture == nil {
                    searchResults[idx].architecture = inspection.architecture
                }
                if searchResults[idx].architectures.isEmpty {
                    searchResults[idx].architectures = inspection.architectures
                }
            }
            return inspection
        } catch {
            showToast(error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red, isError: true)
            return nil
        }
    }

    func fetchVariants(for repoID: String, source: LocalModelRegistrySource) async -> [LocalRemoteVariant]? {
        await fetchRepoInspection(for: repoID, source: source)?.variants
    }

    func startDownload(variant: LocalRemoteVariant, source: LocalModelRegistrySource) {
        let cfg = configStore.config.localModels
        let taskUUID = UUID()
        let jobID = taskUUID.uuidString
        let safeSlug = variant.repoID.replacingOccurrences(of: "/", with: "--")
        let subdir = variant.backend == .mlx ? "mlx/\(safeSlug)" : "gguf/\(safeSlug)"
        let targetDir = cfg.resolvedModelsDirectoryURL.appendingPathComponent(subdir, isDirectory: true)

        let job = LocalModelDownloadJob(
            id: jobID,
            taskUUID: taskUUID,
            repoID: variant.repoID,
            displayTitle: "\(variant.repoID) · \(variant.label)",
            source: source,
            backend: variant.backend,
            variant: variant,
            targetPath: targetDir.path,
            state: .downloading,
            completedBytes: 0,
            totalBytes: variant.sizeBytes,
            bytesPerSec: 0,
            etaSeconds: nil,
            currentFileIndex: 1,
            totalFiles: variant.files.count,
            errorMessage: nil,
            statusText: L("准备下载…")
        )
        downloadJobs.insert(job, at: 0)

        if let firstFile = variant.files.first, let firstURL = URL(string: firstFile.downloadURL) {
            DownloadWorkbenchController.shared.beginExternalTask(
                taskID: taskUUID,
                originKind: .localModel,
                title: job.displayTitle,
                sourceLabel: source.shortBadge,
                url: firstURL,
                destinationPath: targetDir.path,
                expectedSize: variant.sizeBytes,
                expectedSHA256: nil
            )
        }

        let mirrorFallback: String? = (source == .huggingface && cfg.hfMirrorMode == .official) ? LocalModelConfig.defaultHFMirrorURL : nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let resultURL = try await self.registryClient.downloadVariant(
                    jobID: jobID,
                    taskUUID: taskUUID,
                    variant: variant,
                    source: source,
                    modelsDirectoryURL: cfg.resolvedModelsDirectoryURL,
                    hfMirrorFallbackURL: mirrorFallback
                ) { [weak self] completed, total, speed, eta, fileIndex, totalFiles, status in
                    Task { @MainActor [weak self] in
                        guard let self, let idx = self.downloadJobs.firstIndex(where: { $0.id == jobID }) else { return }
                        self.downloadJobs[idx].completedBytes = completed
                        self.downloadJobs[idx].totalBytes = max(total, completed)
                        self.downloadJobs[idx].bytesPerSec = speed
                        self.downloadJobs[idx].etaSeconds = eta
                        self.downloadJobs[idx].currentFileIndex = fileIndex
                        self.downloadJobs[idx].totalFiles = totalFiles
                        self.downloadJobs[idx].statusText = status
                        self.downloadJobs[idx].state = status.contains("SHA-256") ? .verifying : .downloading
                    }
                }
                if let idx = self.downloadJobs.firstIndex(where: { $0.id == jobID }) {
                    self.downloadJobs[idx].state = .completed
                    self.downloadJobs[idx].bytesPerSec = 0
                    self.downloadJobs[idx].completedBytes = self.downloadJobs[idx].totalBytes
                    self.downloadJobs[idx].statusText = L("完成")
                }
                DownloadWorkbenchController.shared.finishExternalTask(
                    taskID: taskUUID,
                    result: EngineDownloadResult(
                        fileURL: resultURL,
                        engineKind: DownloadEngineService.shared.canUseAria2() ? .aria2 : .nativeURLSession,
                        bytesWritten: variant.sizeBytes,
                        httpStatus: 200
                    )
                )
                self.downloadTasks.removeValue(forKey: jobID)
                await self.refreshAll()
                self.showToast(L("模型下载完成：%@", variant.repoID), symbol: "checkmark.circle.fill", tint: .green)
            } catch is CancellationError {
                if let idx = self.downloadJobs.firstIndex(where: { $0.id == jobID }) {
                    self.downloadJobs[idx].state = .cancelled
                    self.downloadJobs[idx].bytesPerSec = 0
                    self.downloadJobs[idx].statusText = L("已取消")
                }
                self.downloadTasks.removeValue(forKey: jobID)
            } catch {
                if let idx = self.downloadJobs.firstIndex(where: { $0.id == jobID }) {
                    self.downloadJobs[idx].state = .failed
                    self.downloadJobs[idx].bytesPerSec = 0
                    self.downloadJobs[idx].errorMessage = error.localizedDescription
                }
                DownloadWorkbenchController.shared.failExternalTask(taskID: taskUUID, error: error, cancelled: false)
                self.downloadTasks.removeValue(forKey: jobID)
            }
        }
        downloadTasks[jobID] = task
    }

    func cancelDownload(_ jobID: String) {
        downloadTasks[jobID]?.cancel()
        downloadTasks.removeValue(forKey: jobID)
        if let idx = downloadJobs.firstIndex(where: { $0.id == jobID }) {
            downloadJobs[idx].state = .cancelled
            downloadJobs[idx].bytesPerSec = 0
        }
    }

    func retryDownload(_ job: LocalModelDownloadJob) {
        downloadJobs.removeAll { $0.id == job.id }
        startDownload(variant: job.variant, source: job.source)
    }

    func clearFinishedDownloads() {
        downloadJobs.removeAll { $0.state.isTerminal }
    }

    // MARK: - Benchmark & Streaming Quick Chat

    func applyBenchmarkPreset(_ preset: LocalBenchmarkPreset) {
        benchmarkPreset = preset
        if preset != .custom {
            benchmarkPrompt = preset.defaultPrompt
        }
    }

    func openInBenchmark(_ modelID: String) {
        benchmarkSelectedModelID = modelID
        selectedSection = .benchmark
    }

    func runQuickBenchmark() {
        guard let model = installedModels.first(where: { $0.id == benchmarkSelectedModelID }) else { return }
        let prompt = benchmarkPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }

        benchmarkTask?.cancel()
        benchmarkOutput = ""
        benchmarkMetrics = nil
        benchmarkError = nil
        benchmarkIsRunning = true
        let wasCold = !runningWorkers.contains(where: { $0.modelID == model.id })
        benchmarkIsColdLoading = wasCold

        benchmarkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.benchmarkIsRunning = false
                self.benchmarkIsColdLoading = false
            }
            let overallStart = CFAbsoluteTimeGetCurrent()
            let lease: LocalWorkerLease
            do {
                lease = try await self.runtimeManager.acquireWorker(
                    for: model,
                    contextLengthOverride: self.benchmarkContextLength
                )
            } catch {
                self.benchmarkError = error.localizedDescription
                return
            }
            let loadMs = (CFAbsoluteTimeGetCurrent() - overallStart) * 1000.0
            self.benchmarkIsColdLoading = false
            self.runningWorkers = self.runtimeManager.currentWorkers()
            self.syncCountdownTimer()

            var measuredTPS = 0.0
            defer {
                self.runtimeManager.releaseLease(modelID: model.id, tokensPerSec: measuredTPS > 0 ? measuredTPS : nil)
                if self.benchmarkUnloadAfter {
                    _ = self.runtimeManager.unloadWorker(modelID: model.id)
                }
                self.runningWorkers = self.runtimeManager.currentWorkers()
            }

            var payload: [String: Any] = [
                "model": lease.upstreamModelID,
                "messages": [["role": "user", "content": prompt]],
                "stream": true,
                "max_tokens": 512,
            ]
            if self.benchmarkPreset == .toolCall {
                payload["tools"] = [
                    [
                        "type": "function",
                        "function": [
                            "name": "get_weather",
                            "description": "Query current weather for a city",
                            "parameters": [
                                "type": "object",
                                "properties": [
                                    "city": ["type": "string", "description": "City name"]
                                ],
                                "required": ["city"],
                            ],
                        ],
                    ]
                ]
            }
            if self.benchmarkDisableThinking {
                payload = LocalModelGatewayServer.injectDisableThinking(into: payload)
            }

            guard let url = URL(string: "http://127.0.0.1:\(lease.worker.port)/v1/chat/completions"),
                  let body = try? JSONSerialization.data(withJSONObject: payload) else {
                self.benchmarkError = L("请求参数构建失败。")
                return
            }

            let cfg = URLSessionConfiguration.ephemeral
            cfg.connectionProxyDictionary = [:]
            cfg.timeoutIntervalForRequest = 120
            let session = URLSession(configuration: cfg)
            defer { session.invalidateAndCancel() }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body

            let genStart = CFAbsoluteTimeGetCurrent()
            var firstTokenTime: CFAbsoluteTime?
            var approxOutputTokens = 0
            var toolCallBuffer = ""
            var inThinkingBlock = false

            do {
                let (bytes, resp) = try await session.bytes(for: req)
                if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    var bodyLines: [String] = []
                    for try await line in bytes.lines {
                        bodyLines.append(line)
                        if bodyLines.count >= 8 || bodyLines.joined().count > 600 { break }
                    }
                    let rawErr = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    var detail = rawErr
                    if let errData = rawErr.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: errData) as? [String: Any] {
                        if let errObj = obj["error"] as? [String: Any], let msg = errObj["message"] as? String, !msg.isEmpty {
                            detail = msg
                        } else if let detObj = obj["detail"] as? [String: Any], let msg = detObj["message"] as? String, !msg.isEmpty {
                            detail = msg
                        } else if let detStr = obj["detail"] as? String, !detStr.isEmpty {
                            detail = detStr
                        }
                    }
                    let suffix = detail.isEmpty ? "" : ": \(String(detail.prefix(240)))"
                    self.benchmarkError = L("推理接口返回 HTTP %ld", http.statusCode) + suffix
                    return
                }
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    guard line.hasPrefix("data:") else { continue }
                    let raw = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if raw == "[DONE]" { break }
                    guard let data = raw.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let choices = obj["choices"] as? [[String: Any]],
                          let delta = choices.first?["delta"] as? [String: Any] else { continue }

                    if let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !reasoning.isEmpty {
                        if firstTokenTime == nil { firstTokenTime = CFAbsoluteTimeGetCurrent() }
                        if !inThinkingBlock {
                            self.benchmarkOutput.append("<think>\n")
                            inThinkingBlock = true
                        }
                        self.benchmarkOutput.append(reasoning)
                        approxOutputTokens += max(1, reasoning.count / 2)
                    }
                    if let text = delta["content"] as? String, !text.isEmpty {
                        if firstTokenTime == nil { firstTokenTime = CFAbsoluteTimeGetCurrent() }
                        if inThinkingBlock {
                            self.benchmarkOutput.append("\n</think>\n\n")
                            inThinkingBlock = false
                        }
                        self.benchmarkOutput.append(text)
                        approxOutputTokens += max(1, text.count / 2)
                    }
                    if let tcs = delta["tool_calls"] as? [[String: Any]], !tcs.isEmpty {
                        if firstTokenTime == nil { firstTokenTime = CFAbsoluteTimeGetCurrent() }
                        if let tcData = try? JSONSerialization.data(withJSONObject: tcs),
                           let tcStr = String(data: tcData, encoding: .utf8) {
                            toolCallBuffer += tcStr
                        }
                    }
                }
                if inThinkingBlock {
                    self.benchmarkOutput.append("\n</think>\n\n")
                    inThinkingBlock = false
                }
                if !toolCallBuffer.isEmpty {
                    if !self.benchmarkOutput.isEmpty { self.benchmarkOutput += "\n\n" }
                    self.benchmarkOutput += "[tool_calls] \(toolCallBuffer)"
                    approxOutputTokens += max(1, toolCallBuffer.count / 4)
                }
                let end = CFAbsoluteTimeGetCurrent()
                let totalMs = (end - genStart) * 1000.0
                let ttftMs = ((firstTokenTime ?? end) - genStart) * 1000.0
                let decodeSec = max(0.05, end - (firstTokenTime ?? genStart))
                measuredTPS = Double(max(1, approxOutputTokens)) / decodeSec
                self.benchmarkMetrics = LocalBenchmarkMetrics(
                    ttftMs: ttftMs,
                    totalMs: totalMs,
                    loadDurationMs: wasCold ? loadMs : 0,
                    wasColdLoad: wasCold,
                    promptTokens: max(1, prompt.count / 2),
                    outputTokens: approxOutputTokens,
                    decodeTokensPerSec: measuredTPS
                )
            } catch is CancellationError {
                return
            } catch {
                self.benchmarkError = error.localizedDescription
            }
        }
    }

    func cancelBenchmark() {
        benchmarkTask?.cancel()
        benchmarkTask = nil
        benchmarkIsRunning = false
        benchmarkIsColdLoading = false
    }

    // MARK: - Helpers

    func showToast(_ message: String, symbol: String = "info.circle.fill", tint: Color = .secondary, isError: Bool = false) {
        toastClearTask?.cancel()
        let item = LocalModelToastItem(message: message, symbol: symbol, tint: tint, isError: isError)
        toast = item
        toastClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: isError ? 4_500_000_000 : 2_600_000_000)
            guard !Task.isCancelled, self?.toast?.id == item.id else { return }
            self?.toast = nil
        }
    }

    func appendLog(source: String, level: String, message: String) {
        let entry = LocalDiagnosticLogEntry(
            timestamp: logTimeFormatter.string(from: Date()),
            source: source,
            level: level,
            message: message
        )
        diagnosticLogs.append(entry)
        if diagnosticLogs.count > maxLogEntries {
            diagnosticLogs.removeFirst(diagnosticLogs.count - maxLogEntries)
        }
    }

    func clearLogs() {
        diagnosticLogs.removeAll()
    }

    private func syncCountdownTimer() {
        if runningWorkers.isEmpty {
            countdownTimer?.invalidate()
            countdownTimer = nil
        } else if countdownTimer == nil {
            countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.countdownNow = Date()
                    if let self, !self.runningWorkers.isEmpty {
                        self.runningWorkers = self.runtimeManager.currentWorkers()
                    }
                }
            }
        }
    }
}

// MARK: - Gateway Delegate Bridge

extension LocalModelController: LocalGatewayDelegate {
    nonisolated func gatewaySnapshot() -> LocalGatewaySnapshot {
        let cfg = configSnapshot.get().localModels
        let models = gatewayInstalledSnapshot.get()
        let workers = runtimeManager.currentWorkers()
        let rt = gatewayRuntimeSnapshot.get()
        return LocalGatewaySnapshot(config: cfg, installedModels: models, runningWorkers: workers, runtimes: rt)
    }

    nonisolated func gatewayAcquireWorker(for model: LocalInstalledModel) async throws -> LocalWorkerLease {
        try await runtimeManager.acquireWorker(for: model)
    }

    nonisolated func gatewayReleaseLease(modelID: String, tokensPerSec: Double?) {
        runtimeManager.releaseLease(modelID: modelID, tokensPerSec: tokensPerSec)
    }

    nonisolated func gatewayUnloadAll() -> (count: Int, freedBytes: Int64) {
        runtimeManager.unloadAllWorkers()
    }

    nonisolated func gatewayUpdateBinding(role: String, modelID: String) async throws {
        let normalizedID = LocalModelConfig.normalizeModelID(modelID)
        let models = await MainActor.run { self.installedModels }
        if !normalizedID.isEmpty && !models.contains(where: { LocalModelConfig.normalizeModelID($0.id) == normalizedID }) {
            throw NSError(domain: "LocalModelGateway", code: 404, userInfo: [NSLocalizedDescriptionKey: L("未找到对应模型：%@", modelID)])
        }
        let updatedConfig = await MainActor.run { () -> LocalModelConfig in
            if role == "tool" {
                self.configStore.config.localModels.activeToolModelID = normalizedID
            } else if role == "vision" {
                self.configStore.config.localModels.activeVisionModelID = normalizedID
            }
            return self.configStore.config.localModels
        }
        if !normalizedID.isEmpty {
            _ = try? await almaIntegrator.bindRole(role: role, config: updatedConfig, installedModels: models)
            await refreshAlmaStatus()
            if role == "tool",
               let targetModel = models.first(where: { $0.enabled && LocalModelConfig.normalizeModelID($0.id) == normalizedID }) {
                Task.detached { [runtimeManager] in
                    _ = try? await runtimeManager.preload(model: targetModel)
                }
            }
        } else {
            await syncAlmaProviderQuietly()
        }
    }

    nonisolated func gatewaySyncAlma() async throws {
        let (cfg, models) = await MainActor.run { () -> (LocalModelConfig, [LocalInstalledModel]) in
            self.normalizeAndEnsureDefaultBindings()
            return (self.configStore.config.localModels, self.installedModels)
        }
        _ = try await almaIntegrator.syncProvider(config: cfg, installedModels: models)
        await refreshAlmaStatus()
    }
}
