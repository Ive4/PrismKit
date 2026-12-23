// SPDX-License-Identifier: MIT

import AppKit
import Foundation

enum CleanerSidebarSelection: Hashable {
    case smartScan
    case module(CleanerModule)
    case history
    case whitelistAndSettings
}

struct BrewUninstallCommandRunner: Sendable {
    var inspectReverseDependents: @Sendable (_ brewPath: String, _ formulaName: String, _ taskKey: String) async throws -> [String]
    var executeUninstall: @Sendable (_ brewPath: String, _ arguments: [String], _ taskKey: String, _ onLogLine: @escaping @Sendable (String) -> Void) async throws -> AppUpdateCommandOutput
    var cancel: @Sendable (_ taskKey: String) async -> Void
    var measureBytes: @Sendable (_ paths: [String]) async -> Int64

    static func live(bridge: AppUpdateCLIBridge) -> BrewUninstallCommandRunner {
        BrewUninstallCommandRunner(
            inspectReverseDependents: { brewPath, formulaName, taskKey in
                try await bridge.fetchBrewReverseDependents(
                    brewPath: brewPath,
                    formulaName: formulaName,
                    taskKey: taskKey
                )
            },
            executeUninstall: { brewPath, arguments, taskKey, onLogLine in
                try await bridge.runStreamingCommand(
                    executablePath: brewPath,
                    arguments: arguments,
                    taskKey: taskKey,
                    noAutoUpdate: true,
                    onLogLine: onLogLine
                )
            },
            cancel: { taskKey in
                await bridge.cancel(taskKey: taskKey)
            },
            measureBytes: { paths in
                var total: Int64 = 0
                for path in paths {
                    total += await FastDirectorySizer.directorySize(path: path)
                }
                return total
            }
        )
    }
}

/// 独立终端日志存储：节流合并 CLI 流式输出，避免扫描期高频刷新触发整个主界面重绘。
@MainActor
final class CleanerLogStore: ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var hasLogs = false

    private var pendingBuffer = ""
    private var flushWorkItem: DispatchWorkItem?

    func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        guard !MoleModuleParsers.isSpinnerOnlyChunk(chunk) else { return }
        pendingBuffer.append(chunk)
        if !hasLogs {
            hasLogs = true
        }
        if pendingBuffer.count > 48_000 {
            pendingBuffer = String(pendingBuffer.suffix(32_000))
        }
        scheduleFlush()
    }

    func flushNow() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        guard !pendingBuffer.isEmpty else { return }
        text.append(pendingBuffer)
        pendingBuffer.removeAll(keepingCapacity: false)
        if text.count > 96_000 {
            text = String(text.suffix(64_000))
        }
        hasLogs = !text.isEmpty
    }

    func copy() {
        flushNow()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func clear() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        pendingBuffer.removeAll(keepingCapacity: false)
        text = ""
        hasLogs = false
    }

    private func scheduleFlush() {
        guard flushWorkItem == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            self?.flushNow()
        }
        flushWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
    }
}

@MainActor
final class CleanerController: ObservableObject {
    private(set) static var isInstantiated = false
    static let shared = CleanerController()

    let logStore = CleanerLogStore()
    @Published var isLogSheetPresented = false
    @Published var activeLogTab: CleanerTerminalLogTab = .cleaner
    @Published var inspectedPathTarget: CleanerPathInspectTarget?

    // MARK: - 全局环境状态

    @Published var phase: CleanerPhase = .idle
    @Published var diskSummary: CleanerDiskSummary?
    @Published var moleAvailability: MoleAvailability = .notFound
    @Published var moleProbing = false
    @Published var updatingMole = false
    @Published var sidebarSelection: CleanerSidebarSelection = .smartScan
    @Published var whitelist: [String] = []
    @Published var lastAddedWhitelistPath: String?
    @Published var hasFullDiskAccess = true
    @Published var notice: String?

    // 运行中应用状态缓存（O(1) 查询，监听 NSWorkspace 通知自动更新）
    @Published private(set) var runningAppPaths: Set<String> = []
    @Published private(set) var runningAppBundleIDs: Set<String> = []

    // MARK: - 智能扫描（Smart Scan）

    @Published var smartScanPhase: CleanerSmartScanPhase = .idle
    @Published var smartCleanState: CleanerSubScanState = .idle
    @Published var smartDevCacheState: CleanerSubScanState = .idle
    @Published var smartInstallerState: CleanerSubScanState = .idle
    @Published var smartOptimizeState: CleanerSubScanState = .idle
    @Published var smartIncludeClean = true
    @Published var smartIncludeDevCaches = true
    @Published var smartIncludeInstallers = true
    @Published var pendingSmartCleanConfirm = false
    @Published var lastSmartReport: CleanerRunReport?

    // MARK: - 编程语言与开发缓存（devCache）

    @Published var devCachePhase: CleanerDevCachePhase = .idle
    @Published var devCacheItems: [DevCacheItem] = []
    @Published var selectedDevCacheIDs: Set<String> = []
    @Published var devCacheEcosystemFilter: DevLanguageEcosystem?
    @Published var devCacheSearchText = ""
    @Published var devCacheOnlySelected = false
    @Published var devCacheHasScanned = false
    @Published var devCacheProgressDetail = ""
    @Published var devCacheDiscoveredBytes: Int64 = 0
    @Published var pendingDevCacheConfirm = false
    @Published var lastDevCacheReport: CleanerRunReport?

    // MARK: - 垃圾清理（clean）

    @Published var molePreview: MolePreviewResult? {
        didSet {
            guard !suppressCacheDidSet else { return }
            rebuildCleanCaches(rebuildGroups: true)
        }
    }
    @Published var selectedItemIDs: Set<String> = [] {
        didSet {
            guard !suppressCacheDidSet else { return }
            rebuildCleanCaches(rebuildGroups: cleanOnlySelected)
        }
    }
    @Published var cleanCategoryFilter: String? {
        didSet {
            guard !suppressCacheDidSet, cleanCategoryFilter != oldValue else { return }
            rebuildCleanCaches(rebuildGroups: true)
        }
    }
    @Published var cleanSearchText = "" {
        didSet {
            guard !suppressCacheDidSet, cleanSearchText != oldValue else { return }
            rebuildCleanCaches(rebuildGroups: true)
        }
    }
    @Published var cleanSortOrder: CleanerCleanSortOrder = .sizeDesc {
        didSet {
            guard !suppressCacheDidSet, cleanSortOrder != oldValue else { return }
            rebuildCleanCaches(rebuildGroups: true)
        }
    }
    @Published var cleanOnlySelected = false {
        didSet {
            guard !suppressCacheDidSet, cleanOnlySelected != oldValue else { return }
            rebuildCleanCaches(rebuildGroups: true)
        }
    }
    @Published var expandedCleanGroupIDs: Set<String> = []
    @Published var scanProgressDetail = ""
    @Published var scanDiscoveredBytes: Int64 = 0
    @Published var pendingCleanConfirm = false
    @Published var cleanSystemRunning = false

    @Published private(set) var cachedFilteredGroups: [CleanerItemGroup] = []
    @Published private(set) var cachedSelectionStats: CleanerCleanSelectionStats = .empty
    @Published private(set) var cachedRecommendedIDs: Set<String> = []

    // MARK: - 聊天软件清理（chat）

    @Published var chatPhase: CleanerChatPhase = .idle
    @Published var chatItems: [ChatCacheItem] = []
    @Published var chatRestrictedApps: [ChatAppKind] = []
    @Published var selectedChatItemIDs: Set<String> = []
    @Published var chatAppFilter: ChatAppKind?
    @Published var chatSearchText = ""
    @Published var chatOnlySelected = false
    @Published var chatHasScanned = false
    @Published var chatProgressDetail = ""
    @Published var chatDiscoveredBytes: Int64 = 0
    @Published var pendingChatConfirm = false
    @Published var lastChatReport: CleanerRunReport?

    // MARK: - 大文件定位（largeFiles）

    @Published var largeFilesPhase: CleanerLargeFilesPhase = .idle
    @Published var largeFileItems: [LargeFileItem] = []
    @Published var selectedLargeFileIDs: Set<String> = []
    @Published var largeFileThreshold: LargeFileSizeThreshold = .mb100
    @Published var largeFileCategoryFilter: LargeFileCategory = .all
    @Published var largeFileSortOrder: LargeFileSortOrder = .sizeDesc
    @Published var largeFileSearchText = ""
    @Published var largeFileOnlySelected = false
    @Published var largeFilesHasScanned = false
    @Published var largeFileProgressDetail = ""
    @Published var largeFileDiscoveredBytes: Int64 = 0
    @Published var pendingLargeFilesConfirm = false
    @Published var lastLargeFilesReport: CleanerRunReport?

    // MARK: - 应用卸载（uninstall & 卸载残留）

    @Published var uninstallTab: CleanerUninstallTab = .installed
    @Published var installedApps: [MoleInstalledApp] = []
    @Published var uninstallSearchText = ""
    @Published var uninstallLoadingList = false
    @Published var selectedAppForUninstall: MoleInstalledApp?
    @Published var uninstallPlan: MoleUninstallPlan?
    @Published var uninstallLoadingPlan = false
    @Published var selectedUninstallFileIDs: Set<String> = []
    @Published var includePersonalDataInUninstall = false
    @Published var pendingUninstallConfirm = false
    @Published var uninstallCleaning = false
    @Published var uninstallProgressText = ""
    @Published var lastUninstallReport: CleanerRunReport?

    @Published var pendingAppUninstallTarget: BrewUninstallTarget?
    @Published var pendingBrewUninstallPackageID: String?
    @Published var brewUninstallSearchText = ""
    @Published var selectedBrewPackageForUninstall: BrewInstalledPackage?
    @Published var brewUninstallInspection: BrewUninstallInspection?
    @Published var brewUninstallInspecting = false
    @Published var pendingBrewUninstallConfirm = false
    @Published var brewUninstallCleaning = false
    @Published var brewUninstallProgressText = ""
    @Published var lastBrewUninstallReport: CleanerRunReport?

    @Published var leftoverGroups: [AppLeftoverGroup] = []
    @Published var selectedLeftoverIDs: Set<String> = []
    @Published var selectedLeftoverGroupID: String?
    @Published var leftoverSearchText = ""
    @Published var leftoverHasScanned = false
    @Published var leftoverScanning = false
    @Published var leftoverCleaning = false
    @Published var leftoverProgressDetail = ""
    @Published var leftoverDiscoveredBytes: Int64 = 0
    @Published var leftoverCleanTarget = ""
    @Published var leftoverCleanCompleted = 0
    @Published var leftoverCleanTotal = 0
    @Published var leftoverCleanFreedBytes: Int64 = 0
    @Published var pendingLeftoverConfirm = false
    @Published var lastLeftoverReport: CleanerRunReport?

    // MARK: - 旧安装包清理（installer）

    @Published var installerItems: [MoleInstallerItem] = []
    @Published var selectedInstallerIDs: Set<String> = []
    @Published var installerSearchText = ""
    @Published var installerHasScanned = false
    @Published var installerScanning = false
    @Published var installerCleaning = false
    @Published var pendingInstallerConfirm = false
    @Published var lastInstallerReport: CleanerRunReport?

    // MARK: - 项目构建产物与 Git Worktree（purge & worktree）

    @Published var purgeTab: CleanerPurgeTab = .artifacts
    @Published var purgeItems: [MolePurgeItem] = []
    @Published var selectedPurgeIDs: Set<String> = []
    @Published var purgePaths: [String] = []
    @Published var purgePathsExpanded = false
    @Published var purgeEcosystemFilter: ProjectArtifactEcosystem?
    @Published var purgeSearchText = ""
    @Published var purgeOnlySelected = false
    @Published var purgeHasScanned = false
    @Published var purgeScanning = false
    @Published var purgeProgressDetail = ""
    @Published var purgeDiscoveredBytes: Int64 = 0
    @Published var purgeCleaning = false
    @Published var purgeCleanTarget = ""
    @Published var purgeCleanCompleted = 0
    @Published var purgeCleanTotal = 0
    @Published var purgeCleanFreedBytes: Int64 = 0
    @Published var pendingPurgeConfirm = false
    @Published var lastPurgeReport: CleanerRunReport?

    @Published var worktreeItems: [GitWorktreeItem] = []
    @Published var selectedWorktreeIDs: Set<String> = []
    @Published var worktreeSearchText = ""
    @Published var worktreeHasScanned = false
    @Published var worktreeScanning = false
    @Published var worktreeProgressDetail = ""
    @Published var worktreeDiscoveredBytes: Int64 = 0
    @Published var worktreeCleaning = false
    @Published var worktreeCleanTarget = ""
    @Published var worktreeCleanCompleted = 0
    @Published var worktreeCleanTotal = 0
    @Published var worktreeCleanFreedBytes: Int64 = 0
    @Published var pendingWorktreeConfirm = false
    @Published var lastWorktreeReport: CleanerRunReport?

    // MARK: - 空间透镜（analyze）

    @Published var analyzeResult: MoleAnalyzeResult?
    @Published var analyzeBreadcrumbs: [String] = []
    @Published var analyzeScanning = false
    @Published var analyzeError: String?
    @Published var pendingAnalyzeTrashPath: String?

    // MARK: - 系统维护优化与 Siri 控制中心（原生 Swift，无需 Mole）

    @Published var optimizePreview: MoleOptimizePreview?
    @Published var optimizeScanning = false
    @Published var optimizeRunning = false
    @Published var optimizeProgressDetail = ""
    @Published var optimizeFinishedMessage: String?
    @Published var systemMaintenanceSnapshot: SystemMaintenanceSnapshot?
    @Published var systemMaintenanceScanStep = ""
    @Published var systemMaintenanceTaskStatuses: [String: MaintenanceTaskRunStatus] = [:]
    @Published var systemMaintenanceTaskMessages: [String: String] = [:]
    @Published var systemMaintenanceLastReport: SystemMaintenanceRunReport?
    @Published var systemMaintenanceCompletedSteps = 0
    @Published var systemMaintenanceTotalSteps = 0
    @Published var lastSiriProcessRelease: SiriProcessReleaseResult?
    @Published var lastSiriLocaleReleaseNotice: String?
    @Published var siriActionBusy = false
    @Published var launchAgentBusyIDs: Set<String> = []
    private let maintenanceService = SystemMaintenanceService()

    // MARK: - 通用应用瘦身（slim）

    @Published var slimPreview: MoleSlimPreview?
    @Published var slimHasScanned = false
    @Published var slimScanning = false
    @Published var slimShowSkipped = false
    @Published var selectedSlimAppIDs: Set<String> = []
    @Published var slimRunning = false
    @Published var slimProgressTarget = ""
    @Published var slimProgressStage = ""
    @Published var slimCompletedCount = 0
    @Published var slimTotalCount = 0
    @Published var pendingSlimConfirm = false
    @Published var lastSlimReport: AppSlimBatchReport?

    // MARK: - 清理记录（history）

    @Published var moleHistorySessions: [MoleHistorySession] = []
    @Published var historyLoading = false
    @Published var historyShowDryRuns = false

    private let moleBridge = MoleCLIBridge()
    private let whitelistStore = MoleWhitelistStore()
    private let purgePathsStore = MolePurgePathsStore()

    private var tasks: [CleanerTaskSlot: Task<Void, Never>] = [:]
    private var uninstallPlanCache: [String: MoleUninstallPlan] = [:]
    private var uninstallPlanToken: UInt64 = 0
    private var brewUninstallInspectionCache: [String: BrewUninstallInspection] = [:]
    private var brewUninstallInspectToken: UInt64 = 0
    private let brewUninstallRunnerOverride: BrewUninstallCommandRunner?
    private weak var pendingUninstallAppUpdateController: AppUpdateController?
    private weak var pendingUninstallConfigStore: ConfigStore?
    private var analyzeCache: [String: MoleAnalyzeResult] = [:]
    private var analyzeToken: UInt64 = 0
    private var installerToken: UInt64 = 0
    private var devCacheToken: UInt64 = 0
    private var purgeToken: UInt64 = 0
    private var chatToken: UInt64 = 0
    private var largeFilesToken: UInt64 = 0
    private var worktreeToken: UInt64 = 0
    private var leftoverToken: UInt64 = 0
    private var suppressCacheDidSet = false
    private var lastEnvironmentRefreshAt: CFAbsoluteTime = 0
    private var idleReleaseWorkItem: DispatchWorkItem?
    private var confirmResetWorkItem: DispatchWorkItem?
    private var noticeWorkItem: DispatchWorkItem?
    private var workspaceObservers: [NSObjectProtocol] = []
    #if DEBUG
    private var isPreviewMode = false
    #endif

    private init() {
        brewUninstallRunnerOverride = nil
        Self.isInstantiated = true
        refreshRunningApplicationsCache()
        installRunningAppObservers()
    }

    init(forTesting: Bool, brewUninstallRunner: BrewUninstallCommandRunner? = nil) {
        _ = forTesting
        brewUninstallRunnerOverride = brewUninstallRunner
    }

    deinit {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    // MARK: - 分槽忙状态与生命周期

    var isMoleInstalled: Bool {
        if case .available = moleAvailability { return true }
        return false
    }

    var isCleanBusy: Bool {
        if case .installing = phase { return true }
        if case .scanning = phase { return true }
        if case .cleaning = phase { return true }
        return cleanSystemRunning
    }

    var isDevCacheBusy: Bool {
        switch devCachePhase {
        case .scanning, .cleaning:
            return true
        case .idle, .ready, .completed:
            return false
        }
    }

    private var isDevCacheCleaning: Bool {
        if case .cleaning = devCachePhase { return true }
        return false
    }

    var isChatBusy: Bool {
        switch chatPhase {
        case .scanning, .cleaning:
            return true
        case .idle, .ready, .completed:
            return false
        }
    }

    private var isChatCleaning: Bool {
        if case .cleaning = chatPhase { return true }
        return false
    }

    var isLargeFilesBusy: Bool {
        switch largeFilesPhase {
        case .scanning, .cleaning:
            return true
        case .idle, .ready, .completed:
            return false
        }
    }

    private var isLargeFilesCleaning: Bool {
        if case .cleaning = largeFilesPhase { return true }
        return false
    }

    var isWorktreeBusy: Bool {
        worktreeScanning || worktreeCleaning
    }

    var isLeftoverBusy: Bool {
        leftoverScanning || leftoverCleaning
    }

    var isUninstallBusy: Bool {
        uninstallCleaning || brewUninstallCleaning
    }

    var isInstallerBusy: Bool {
        installerScanning || installerCleaning
    }

    var isPurgeBusy: Bool {
        purgeScanning || purgeCleaning
    }

    var isAnalyzeBusy: Bool {
        analyzeScanning
    }

    var isOptimizeBusy: Bool {
        optimizeScanning || optimizeRunning
    }

    var isSlimBusy: Bool {
        slimScanning || slimRunning
    }

    var isSmartScanBusy: Bool {
        switch smartScanPhase {
        case .scanning, .cleaning:
            return true
        case .idle, .ready, .completed:
            return false
        }
    }

    var isAnyCleaning: Bool {
        if case .cleaning = phase { return true }
        if case .cleaning = devCachePhase { return true }
        if case .cleaning = chatPhase { return true }
        if case .cleaning = largeFilesPhase { return true }
        if case .cleaning = smartScanPhase { return true }
        return cleanSystemRunning
            || uninstallCleaning
            || brewUninstallCleaning
            || leftoverCleaning
            || installerCleaning
            || purgeCleaning
            || worktreeCleaning
            || optimizeRunning
            || slimRunning
    }

    var isAnyTaskRunning: Bool {
        if !tasks.isEmpty { return true }
        return isCleanBusy
            || isDevCacheBusy
            || isChatBusy
            || isLargeFilesBusy
            || isWorktreeBusy
            || isLeftoverBusy
            || isUninstallBusy
            || uninstallLoadingList
            || uninstallLoadingPlan
            || brewUninstallInspecting
            || isInstallerBusy
            || isPurgeBusy
            || isAnalyzeBusy
            || isOptimizeBusy
            || isSlimBusy
            || isSmartScanBusy
            || updatingMole
            || historyLoading
    }

    func isModuleBusy(_ module: CleanerModule) -> Bool {
        switch module {
        case .clean: isCleanBusy
        case .devCache: isDevCacheBusy
        case .chat: isChatBusy
        case .largeFiles: isLargeFilesBusy
        case .uninstall:
            uninstallLoadingList || uninstallLoadingPlan || uninstallCleaning
                || brewUninstallInspecting || brewUninstallCleaning || isLeftoverBusy
        case .installer: isInstallerBusy
        case .appUpdate: AppUpdateController.isInstantiated ? AppUpdateController.shared.isBusy : false
        case .purge: isPurgeBusy || isWorktreeBusy
        case .analyze: isAnalyzeBusy
        case .optimize: isOptimizeBusy
        case .slim: isSlimBusy
        }
    }

    func scheduleIdleRelease() {
        idleReleaseWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.releaseUIStateIfIdle()
        }
        idleReleaseWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: item)
    }

    func cancelIdleRelease() {
        idleReleaseWorkItem?.cancel()
        idleReleaseWorkItem = nil
    }

    func releaseUIStateIfIdle() {
        idleReleaseWorkItem?.cancel()
        idleReleaseWorkItem = nil
        guard !isAnyTaskRunning else { return }

        suppressCacheDidSet = true
        phase = .idle
        molePreview = nil
        selectedItemIDs.removeAll()
        expandedCleanGroupIDs.removeAll()
        cleanCategoryFilter = nil
        cleanSearchText = ""
        scanProgressDetail = ""
        scanDiscoveredBytes = 0
        cachedFilteredGroups = []
        cachedSelectionStats = .empty
        cachedRecommendedIDs.removeAll()
        suppressCacheDidSet = false

        smartScanPhase = .idle
        smartCleanState = .idle
        smartDevCacheState = .idle
        smartInstallerState = .idle
        smartOptimizeState = .idle
        lastSmartReport = nil

        devCachePhase = .idle
        devCacheItems.removeAll()
        selectedDevCacheIDs.removeAll()
        devCacheEcosystemFilter = nil
        devCacheSearchText = ""
        devCacheOnlySelected = false
        devCacheHasScanned = false
        devCacheProgressDetail = ""
        devCacheDiscoveredBytes = 0
        lastDevCacheReport = nil

        chatPhase = .idle
        chatItems.removeAll()
        chatRestrictedApps.removeAll()
        selectedChatItemIDs.removeAll()
        chatAppFilter = nil
        chatSearchText = ""
        chatOnlySelected = false
        chatHasScanned = false
        chatProgressDetail = ""
        chatDiscoveredBytes = 0
        lastChatReport = nil

        largeFilesPhase = .idle
        largeFileItems.removeAll()
        selectedLargeFileIDs.removeAll()
        largeFileCategoryFilter = .all
        largeFileSortOrder = .sizeDesc
        largeFileSearchText = ""
        largeFileOnlySelected = false
        largeFilesHasScanned = false
        largeFileProgressDetail = ""
        largeFileDiscoveredBytes = 0
        lastLargeFilesReport = nil

        leftoverGroups.removeAll()
        selectedLeftoverIDs.removeAll()
        selectedLeftoverGroupID = nil
        leftoverSearchText = ""
        leftoverHasScanned = false
        leftoverProgressDetail = ""
        leftoverDiscoveredBytes = 0
        leftoverCleanTarget = ""
        leftoverCleanCompleted = 0
        leftoverCleanTotal = 0
        leftoverCleanFreedBytes = 0
        lastLeftoverReport = nil

        worktreeItems.removeAll()
        selectedWorktreeIDs.removeAll()
        worktreeSearchText = ""
        worktreeHasScanned = false
        worktreeProgressDetail = ""
        worktreeDiscoveredBytes = 0
        worktreeCleanTarget = ""
        worktreeCleanCompleted = 0
        worktreeCleanTotal = 0
        worktreeCleanFreedBytes = 0
        lastWorktreeReport = nil

        inspectedPathTarget = nil

        logStore.clear()
        installedApps.removeAll()
        selectedAppForUninstall = nil
        uninstallPlan = nil
        uninstallPlanCache.removeAll()
        selectedUninstallFileIDs.removeAll()
        uninstallSearchText = ""
        uninstallProgressText = ""
        lastUninstallReport = nil
        pendingAppUninstallTarget = nil
        pendingBrewUninstallPackageID = nil
        pendingUninstallAppUpdateController = nil
        pendingUninstallConfigStore = nil
        brewUninstallSearchText = ""
        selectedBrewPackageForUninstall = nil
        brewUninstallInspection = nil
        brewUninstallInspectionCache.removeAll()
        brewUninstallProgressText = ""
        lastBrewUninstallReport = nil

        installerItems.removeAll()
        selectedInstallerIDs.removeAll()
        installerSearchText = ""
        installerHasScanned = false
        lastInstallerReport = nil

        purgeItems.removeAll()
        selectedPurgeIDs.removeAll()
        purgePaths.removeAll()
        purgeEcosystemFilter = nil
        purgeSearchText = ""
        purgeOnlySelected = false
        purgeHasScanned = false
        purgeProgressDetail = ""
        purgeDiscoveredBytes = 0
        purgeCleanTarget = ""
        purgeCleanCompleted = 0
        purgeCleanTotal = 0
        purgeCleanFreedBytes = 0
        lastPurgeReport = nil

        analyzeResult = nil
        analyzeBreadcrumbs.removeAll()
        analyzeCache.removeAll()
        analyzeError = nil

        optimizePreview = nil
        optimizeProgressDetail = ""
        optimizeFinishedMessage = nil
        systemMaintenanceSnapshot = nil
        systemMaintenanceScanStep = ""
        systemMaintenanceTaskStatuses.removeAll()
        systemMaintenanceTaskMessages.removeAll()
        systemMaintenanceLastReport = nil
        systemMaintenanceCompletedSteps = 0
        systemMaintenanceTotalSteps = 0
        lastSiriProcessRelease = nil
        lastSiriLocaleReleaseNotice = nil
        siriActionBusy = false
        launchAgentBusyIDs.removeAll()

        slimPreview = nil
        slimHasScanned = false
        selectedSlimAppIDs.removeAll()
        slimProgressTarget = ""
        slimProgressStage = ""
        slimCompletedCount = 0
        slimTotalCount = 0
        lastSlimReport = nil

        moleHistorySessions.removeAll()
        whitelist.removeAll()
        lastEnvironmentRefreshAt = 0
        CleanerAppIconCache.shared.clear()

        noticeWorkItem?.cancel()
        noticeWorkItem = nil
        notice = nil
        clearAllConfirmations()
    }

    var isUsingDefaultPurgePaths: Bool {
        !purgePathsStore.exists
    }

    var effectivePurgePathsDisplay: [String] {
        purgePathsStore.exists ? purgePaths : MolePurgePathsStore.moleDefaultPaths
    }

    // MARK: - Clean 筛选、分组与缓存统计

    var sections: [MolePreviewSection] {
        molePreview?.sections ?? []
    }

    var selectableItems: [MolePreviewItem] {
        molePreview?.items.filter { $0.path != nil } ?? []
    }

    var selectedItems: [MolePreviewItem] {
        guard let preview = molePreview else { return [] }
        return preview.items.filter { $0.path != nil && selectedItemIDs.contains($0.id) }
    }

    var selectedCount: Int {
        cachedSelectionStats.selectedCount
    }

    var selectedCoveredIDs: Set<String> {
        cachedSelectionStats.coveredIDs
    }

    var selectedNonDuplicateBytes: Int64 {
        cachedSelectionStats.selectedNetBytes
    }

    var recommendedItemIDs: Set<String> {
        cachedRecommendedIDs
    }

    var activePreset: CleanerSelectionPreset? {
        cachedSelectionStats.activePreset
    }

    var filteredCleanItems: [MolePreviewItem] {
        Self.filterItems(
            molePreview?.items ?? [],
            categoryFilter: cleanCategoryFilter,
            searchText: cleanSearchText,
            onlySelected: cleanOnlySelected,
            selectedIDs: selectedItemIDs
        )
    }

    var filteredCleanGroups: [CleanerItemGroup] {
        cachedFilteredGroups
    }

    func selectedCount(in section: MolePreviewSection) -> Int {
        cachedSelectionStats.sectionSelectedCount[section.title] ?? 0
    }

    func selectedBytes(in section: MolePreviewSection) -> Int64 {
        cachedSelectionStats.sectionSelectedBytes[section.title] ?? 0
    }

    func selectedCount(in group: CleanerItemGroup) -> Int {
        group.items.filter { $0.path != nil && selectedItemIDs.contains($0.id) }.count
    }

    func selectableCount(in group: CleanerItemGroup) -> Int {
        group.items.filter { $0.path != nil }.count
    }

    func needsExplicitConfirm(mode: CleanerDeletionMode, includesTrashItems: Bool) -> Bool {
        mode == .permanent || includesTrashItems
    }

    private static func filterItems(
        _ items: [MolePreviewItem],
        categoryFilter: String?,
        searchText: String,
        onlySelected: Bool,
        selectedIDs: Set<String>
    ) -> [MolePreviewItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            if let filter = categoryFilter, item.section != filter {
                return false
            }
            if onlySelected && !selectedIDs.contains(item.id) {
                return false
            }
            if !query.isEmpty {
                let inTitle = item.title.lowercased().contains(query)
                let inPath = item.path?.lowercased().contains(query) ?? false
                let inSection = item.section.lowercased().contains(query)
                if !inTitle && !inPath && !inSection {
                    return false
                }
            }
            return true
        }
    }

    nonisolated private static func computeRecommendedIDs(from preview: MolePreviewResult?) -> Set<String> {
        guard let preview else { return [] }
        var ids: Set<String> = []
        for section in preview.sections where section.recommendation == .recommended {
            for item in section.selectableItems {
                ids.insert(item.id)
            }
        }
        return ids
    }

    private static func computeSelectionStats(
        preview: MolePreviewResult?,
        selectedIDs: Set<String>,
        recommendedIDs: Set<String>
    ) -> CleanerCleanSelectionStats {
        guard let preview else { return .empty }
        let selectable = preview.items.filter { $0.path != nil }
        let selected = selectable.filter { selectedIDs.contains($0.id) }
        if selected.isEmpty {
            return CleanerCleanSelectionStats(
                selectedCount: 0,
                selectedNetBytes: 0,
                coveredIDs: [],
                activePreset: selectable.isEmpty ? nil : CleanerSelectionPreset.none,
                sectionSelectedCount: [:],
                sectionSelectedBytes: [:],
                includesTrashItems: false
            )
        }

        let covered = CleanerByteCalculator.coveredItemIDs(in: selected)
        let netBytes: Int64
        if selected.count == selectable.count && preview.estimatedTotalBytes > 0 {
            netBytes = preview.estimatedTotalBytes
        } else {
            netBytes = selected.reduce(Int64(0)) { sum, item in
                if covered.contains(item.id) { return sum }
                if item.path == nil && item.isDuplicateUnderAncestor { return sum }
                return sum + max(0, item.estimatedBytes)
            }
        }

        var secCounts: [String: Int] = [:]
        var secItems: [String: [MolePreviewItem]] = [:]
        var hasTrash = false
        for item in selected {
            secCounts[item.section, default: 0] += 1
            secItems[item.section, default: []].append(item)
            if !hasTrash {
                if item.section == L("废纸篓（~/.Trash）") || item.section.lowercased().contains("trash") {
                    hasTrash = true
                } else if let path = item.path, (path.contains("/.Trash/") || path.hasSuffix("/.Trash")) {
                    hasTrash = true
                }
            }
        }
        var secBytes: [String: Int64] = [:]
        for (section, items) in secItems {
            secBytes[section] = CleanerByteCalculator.netBytes(for: items)
        }

        let allIDs = Set(selectable.map(\.id))
        let preset: CleanerSelectionPreset?
        if selectedIDs == allIDs {
            preset = .all
        } else if selectedIDs == recommendedIDs {
            preset = .recommended
        } else {
            preset = nil
        }

        return CleanerCleanSelectionStats(
            selectedCount: selected.count,
            selectedNetBytes: netBytes,
            coveredIDs: covered,
            activePreset: preset,
            sectionSelectedCount: secCounts,
            sectionSelectedBytes: secBytes,
            includesTrashItems: hasTrash
        )
    }

    private func rebuildCleanCaches(rebuildGroups: Bool) {
        let recommended = Self.computeRecommendedIDs(from: molePreview)
        cachedRecommendedIDs = recommended
        if rebuildGroups {
            let filtered = Self.filterItems(
                molePreview?.items ?? [],
                categoryFilter: cleanCategoryFilter,
                searchText: cleanSearchText,
                onlySelected: cleanOnlySelected,
                selectedIDs: selectedItemIDs
            )
            cachedFilteredGroups = CleanerItemGroup.build(from: filtered, sortOrder: cleanSortOrder)
        }
        cachedSelectionStats = Self.computeSelectionStats(
            preview: molePreview,
            selectedIDs: selectedItemIDs,
            recommendedIDs: recommended
        )
    }

    private func applyPreviewResult(
        _ parsed: MolePreviewResult,
        groups: [CleanerItemGroup],
        recommendedIDs: Set<String>
    ) {
        suppressCacheDidSet = true
        molePreview = parsed
        cleanCategoryFilter = nil
        selectedItemIDs = recommendedIDs
        cachedRecommendedIDs = recommendedIDs
        cachedFilteredGroups = groups
        cachedSelectionStats = Self.computeSelectionStats(
            preview: parsed,
            selectedIDs: recommendedIDs,
            recommendedIDs: recommendedIDs
        )
        suppressCacheDidSet = false
    }

    // MARK: - 智能扫描（Smart Scan）

    private static func deduplicatedPreviewItems(_ items: [MolePreviewItem]) -> [MolePreviewItem] {
        var seenPaths: Set<String> = []
        var seenIDs: Set<String> = []
        var result: [MolePreviewItem] = []
        result.reserveCapacity(items.count)
        for item in items {
            guard seenIDs.insert(item.id).inserted else { continue }
            if let rawPath = item.path {
                let std = CleanerByteCalculator.standardizedPath(rawPath)
                guard seenPaths.insert(std).inserted else { continue }
            }
            result.append(item)
        }
        return result
    }

    private func pruneOverlappingModules(
        succeededIDs: Set<String>,
        removedTargets: [MolePreviewItem]
    ) {
        let removedComponents: [[Substring]] = removedTargets.compactMap { target in
            guard succeededIDs.contains(target.id), let path = target.path else { return nil }
            return CleanerByteCalculator.standardizedPath(path).split(separator: "/")
        }
        guard !succeededIDs.isEmpty || !removedComponents.isEmpty else { return }

        func isRemovedPath(_ path: String?) -> Bool {
            guard let path, !removedComponents.isEmpty else { return false }
            let comps = CleanerByteCalculator.standardizedPath(path).split(separator: "/")
            return removedComponents.contains { comps.starts(with: $0) }
        }

        if let preview = molePreview {
            let remaining = preview.items.filter { item in
                !succeededIDs.contains(item.id) && !isRemovedPath(item.path)
            }
            let removedCleanIDs = Set(preview.items.map(\.id)).subtracting(remaining.map(\.id))
            if !removedCleanIDs.isEmpty {
                suppressCacheDidSet = true
                if remaining.isEmpty {
                    molePreview = nil
                } else {
                    molePreview = MolePreviewResult(
                        items: remaining,
                        estimatedTotalBytes: CleanerByteCalculator.netBytes(for: remaining),
                        rawOutput: preview.rawOutput,
                        skippedSystemCount: preview.skippedSystemCount
                    )
                }
                selectedItemIDs.subtract(removedCleanIDs)
                suppressCacheDidSet = false
                rebuildCleanCaches(rebuildGroups: true)
            }
        }

        if !devCacheItems.isEmpty {
            let remainingDev = devCacheItems.filter { item in
                !succeededIDs.contains(item.id)
                    && !succeededIDs.contains("dev:\(item.id)")
                    && !isRemovedPath(item.path)
            }
            if remainingDev.count != devCacheItems.count {
                let removedDevIDs = Set(devCacheItems.map(\.id)).subtracting(remainingDev.map(\.id))
                devCacheItems = remainingDev
                selectedDevCacheIDs.subtract(removedDevIDs)
                if let filter = devCacheEcosystemFilter, !remainingDev.contains(where: { $0.ecosystem == filter }) {
                    devCacheEcosystemFilter = nil
                }
            }
        }

        if !installerItems.isEmpty {
            let remainingInstallers = installerItems.filter { item in
                !succeededIDs.contains(item.id)
                    && !succeededIDs.contains("installer:\(item.id)")
                    && !isRemovedPath(item.path)
            }
            if remainingInstallers.count != installerItems.count {
                let removedInstIDs = Set(installerItems.map(\.id)).subtracting(remainingInstallers.map(\.id))
                installerItems = remainingInstallers
                selectedInstallerIDs.subtract(removedInstIDs)
            }
        }
    }

    var smartCleanTargetItems: [MolePreviewItem] {
        var targets: [MolePreviewItem] = []
        if smartIncludeClean {
            targets.append(contentsOf: selectedItems)
        }
        if smartIncludeDevCaches {
            targets.append(contentsOf: selectedDevCacheItems.map { $0.toPreviewItem(idPrefix: "dev:") })
        }
        if smartIncludeInstallers {
            let installerPreview = selectedInstallers.map {
                MolePreviewItem(
                    id: "installer:\($0.id)",
                    section: "installer",
                    title: $0.name,
                    path: $0.path,
                    sizeText: $0.sizeText,
                    estimatedBytes: $0.estimatedBytes
                )
            }
            targets.append(contentsOf: installerPreview)
        }
        return Self.deduplicatedPreviewItems(targets)
    }

    var smartCleanTotalBytes: Int64 {
        CleanerByteCalculator.netBytes(for: smartCleanTargetItems)
    }

    var smartTotalSelectedCount: Int {
        smartCleanTargetItems.count
    }

    var smartIncludesTrashItems: Bool {
        smartIncludeClean && cachedSelectionStats.includesTrashItems
    }

    var smartTotalDiscoverableBytes: Int64 {
        var all: [MolePreviewItem] = molePreview?.items ?? []
        all.append(contentsOf: devCacheItems.map { $0.toPreviewItem(idPrefix: "dev:") })
        all.append(contentsOf: installerItems.map {
            MolePreviewItem(
                id: "installer:\($0.id)",
                section: "installer",
                title: $0.name,
                path: $0.path,
                sizeText: $0.sizeText,
                estimatedBytes: $0.estimatedBytes
            )
        })
        return CleanerByteCalculator.netBytes(for: Self.deduplicatedPreviewItems(all))
    }

    func startSmartScan() {
        guard case .available = moleAvailability else { return }
        clearAllConfirmations()
        cancelSmartScan()
        lastSmartReport = nil
        smartIncludeClean = true
        smartIncludeDevCaches = true
        smartIncludeInstallers = true
        smartCleanState = .scanning
        smartDevCacheState = .scanning
        smartInstallerState = .scanning
        smartOptimizeState = .scanning
        smartScanPhase = .scanning

        startMoleDryRun(switchSidebar: false)
        scanDevCaches(switchSidebar: false)
        scanInstallers(switchSidebar: false)
        scanOptimize(switchSidebar: false)
        scanPurge(switchSidebar: false)
    }

    func cancelSmartScan() {
        cancel(slot: .smartClean)
        if case .scanning = smartCleanState {
            cancel(slot: .clean)
            smartCleanState = .idle
        }
        if case .scanning = smartDevCacheState {
            cancel(slot: .devCache)
            smartDevCacheState = .idle
        }
        if case .scanning = smartInstallerState {
            cancel(slot: .installer)
            smartInstallerState = .idle
        }
        if case .scanning = smartOptimizeState {
            cancel(slot: .optimize)
            smartOptimizeState = .idle
        }
        if case .scanning = smartScanPhase {
            smartScanPhase = hasAnySmartScanResult ? .ready : .idle
        } else if case .cleaning = smartScanPhase {
            smartScanPhase = hasAnySmartScanResult ? .ready : .idle
        }
    }

    private var hasAnySmartScanResult: Bool {
        molePreview != nil || devCacheHasScanned || installerHasScanned || optimizePreview != nil || systemMaintenanceSnapshot != nil
    }

    private func checkSmartScanCompletion() {
        guard case .scanning = smartScanPhase else { return }
        let stillScanning = smartCleanState == .scanning
            || smartDevCacheState == .scanning
            || smartInstallerState == .scanning
            || smartOptimizeState == .scanning
        if !stillScanning {
            diskSummary = CleanerDiskSummary.current()
            smartScanPhase = .ready
        }
    }

    func requestSmartClean(configStore: ConfigStore) {
        let targets = smartCleanTargetItems
        guard !targets.isEmpty, !isSmartScanBusy else { return }
        let mode = configStore.config.cleaner.deletionMode
        if needsExplicitConfirm(mode: mode, includesTrashItems: smartIncludesTrashItems), !pendingSmartCleanConfirm {
            armConfirmation { [weak self] in self?.pendingSmartCleanConfirm = true }
            return
        }
        confirmSmartClean(configStore: configStore)
    }

    func confirmSmartClean(configStore: ConfigStore) {
        let targets = smartCleanTargetItems
        guard !targets.isEmpty, !isSmartScanBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode

        smartScanPhase = .cleaning(
            currentTarget: targets.first?.title ?? "",
            completed: 0,
            total: targets.count,
            freedBytes: 0
        )
        Log.cleaner.notice("cleaner.smart.clean started count=\(targets.count, privacy: .public) mode=\(mode.rawValue, privacy: .public)")

        launchTask(slot: .smartClean) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int, Int, Int64) -> Void = { [weak self] target, completed, total, freed in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .cleaning = self.smartScanPhase {
                        self.smartScanPhase = .cleaning(
                            currentTarget: target,
                            completed: completed,
                            total: total,
                            freedBytes: freed
                        )
                    }
                }
            }

            let report = await Task.detached(priority: .userInitiated) {
                await MoleCLIBridge.removeSelectedItems(targets, mode: mode, onProgress: progress)
            }.value

            self.tasks[.smartClean] = nil
            self.pruneOverlappingModules(succeededIDs: report.succeededIDs, removedTargets: targets)

            if report.removedItems > 0 || report.freedBytes > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.clean.rawValue,
                    summary: L("智能清理（%ld 项）", report.removedItems),
                    removedItems: report.removedItems,
                    freedBytes: report.freedBytes,
                    failedCount: report.failedItems.count,
                    deletionMode: mode
                ))
            }

            self.diskSummary = CleanerDiskSummary.current()
            self.lastSmartReport = report
            self.smartScanPhase = .completed(report)
            Log.cleaner.notice("cleaner.smart.clean finished freed=\(report.freedBytes, privacy: .public) removed=\(report.removedItems, privacy: .public)")
        }
    }

    func returnToSmartOverview() {
        sidebarSelection = .smartScan
        smartScanPhase = hasAnySmartScanResult ? .ready : .idle
    }

    // MARK: - 导航与环境探测

    func selectSidebar(_ selection: CleanerSidebarSelection) {
        clearAllConfirmations()
        sidebarSelection = selection

        switch selection {
        case .module(.devCache):
            if !devCacheHasScanned && !isDevCacheBusy {
                scanDevCaches(switchSidebar: false)
            }
        case .module(.chat):
            if !chatHasScanned && !isChatBusy {
                scanChatCaches(switchSidebar: false)
            }
        case .module(.largeFiles):
            if !largeFilesHasScanned && !isLargeFilesBusy {
                scanLargeFiles(switchSidebar: false)
            }
        case .module(.uninstall):
            switch uninstallTab {
            case .installed:
                if installedApps.isEmpty && !uninstallLoadingList {
                    loadInstalledApps()
                }
            case .homebrew:
                AppUpdateController.shared.refreshIfNeeded(configStore: ConfigStore.shared)
            case .leftovers:
                if !leftoverHasScanned && !isLeftoverBusy {
                    scanLeftovers()
                }
            }
        case .module(.purge):
            loadPurgePaths()
            if purgeTab == .artifacts {
                if !purgeHasScanned && !isPurgeBusy {
                    scanPurge(switchSidebar: false)
                }
            } else {
                if !worktreeHasScanned && !isWorktreeBusy {
                    scanWorktrees()
                }
            }
        case .module(.appUpdate):
            AppUpdateController.shared.refreshIfNeeded(configStore: ConfigStore.shared)
        case .history:
            if isMoleInstalled && !historyLoading {
                loadHistory()
            }
        case .whitelistAndSettings:
            whitelist = whitelistStore.load()
            loadPurgePaths()
        case .smartScan, .module:
            break
        }
    }

    func setUninstallTab(_ tab: CleanerUninstallTab) {
        clearAllConfirmations()
        uninstallTab = tab
        switch tab {
        case .installed:
            if installedApps.isEmpty && !uninstallLoadingList {
                loadInstalledApps()
            }
        case .homebrew:
            let config = pendingUninstallConfigStore ?? ConfigStore.shared
            if let appUpdate = pendingUninstallAppUpdateController {
                appUpdate.refreshIfNeeded(configStore: config)
            } else if AppUpdateController.isInstantiated || brewUninstallRunnerOverride == nil {
                AppUpdateController.shared.refreshIfNeeded(configStore: config)
            }
        case .leftovers:
            if !leftoverHasScanned && !isLeftoverBusy {
                scanLeftovers()
            }
        }
    }

    func setPurgeTab(_ tab: CleanerPurgeTab) {
        clearAllConfirmations()
        purgeTab = tab
        if tab == .worktrees && !worktreeHasScanned && !isWorktreeBusy {
            scanWorktrees()
        } else if tab == .artifacts && !purgeHasScanned && !isPurgeBusy {
            scanPurge(switchSidebar: false)
        }
    }

    // MARK: - 路径用途查询与联网检索通道

    func inspectPath(
        title: String,
        path: String,
        sizeText: String,
        categoryHint: String? = nil,
        contextSummary: String? = nil
    ) {
        inspectedPathTarget = CleanerPathInspectTarget(
            title: title,
            path: path,
            sizeText: sizeText,
            categoryHint: categoryHint,
            contextSummary: contextSummary
        )
    }

    func openWebSearch(query: String, engine: CleanerWebSearchEngine) {
        guard let url = engine.url(for: query) else { return }
        NSWorkspace.shared.open(url)
    }

    func copyPathToClipboard(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        showNotice(L("已复制路径：%@", MoleModuleParsers.abbreviateHomePath(path)))
    }

    func copyAIPromptToClipboard(_ prompt: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        showNotice(L("已复制 AI 询问词，可直接粘贴询问"))
    }

    func refreshEnvironmentIfNeeded(configStore: ConfigStore) {
        #if DEBUG
        if isPreviewMode { return }
        #endif
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastEnvironmentRefreshAt < 2.0 && diskSummary != nil {
            return
        }
        refreshEnvironment(configStore: configStore)
    }

    func refreshEnvironment(configStore: ConfigStore) {
        lastEnvironmentRefreshAt = CFAbsoluteTimeGetCurrent()
        diskSummary = CleanerDiskSummary.current()
        hasFullDiskAccess = Permissions.hasFullDiskAccess
        whitelist = whitelistStore.load()
        purgePaths = purgePathsStore.load()
        probeMole(customPath: configStore.config.cleaner.customMolePath)
    }

    func probeMole(customPath: String) {
        moleProbing = true
        Task { [weak self] in
            guard let self else { return }
            let result = await self.moleBridge.probe(customPath: customPath)
            self.moleAvailability = result
            self.moleProbing = false
        }
    }

    func updateMole(configStore: ConfigStore) {
        guard case .available(let executablePath, _) = moleAvailability, !updatingMole else { return }
        cancel(slot: .updateMole)
        clearAllConfirmations()
        updatingMole = true
        logStore.append("\n$ mo update\n")

        launchTask(slot: .updateMole) { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.logStore.append(chunk)
                }
            }
            do {
                let result = try await self.moleBridge.runUpdate(
                    executablePath: executablePath,
                    taskKey: CleanerTaskSlot.updateMole.rawValue,
                    onLogLine: onLogLine
                )
                self.tasks[.updateMole] = nil
                guard !Task.isCancelled else { return }
                self.updatingMole = false
                if result.exitCode == 0 {
                    self.probeMole(customPath: configStore.config.cleaner.customMolePath)
                    self.showNotice(L("Mole 更新检查完成"))
                } else {
                    self.showNotice(L("更新 Mole 失败（状态码 %ld），请查看终端日志", Int(result.exitCode)))
                }
            } catch {
                self.tasks[.updateMole] = nil
                guard !Task.isCancelled else { return }
                self.updatingMole = false
                self.showNotice(L("无法执行 Mole：%@", error.localizedDescription))
            }
        }
    }

    // MARK: - 一键自动下载安装 Mole

    func installMoleAutomatically(configStore: ConfigStore, autoScanAfterInstall: Bool = true) {
        cancel(slot: .installMole)
        clearAllConfirmations()
        logStore.clear()
        phase = .installing(status: L("正在准备下载 Mole…"))
        Log.cleaner.notice("cleaner.mole.install started")

        launchTask(slot: .installMole) { [weak self] in
            guard let self else { return }
            let onStatus: @Sendable (String) -> Void = { [weak self] status in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .installing = self.phase {
                        self.phase = .installing(status: status)
                    }
                }
            }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.logStore.append(chunk)
                }
            }

            do {
                let availability = try await self.moleBridge.installMole(
                    onStatus: onStatus,
                    onLogLine: onLogLine
                )
                self.tasks[.installMole] = nil
                guard !Task.isCancelled else { return }
                self.moleAvailability = availability
                if case .available(let installedPath, _) = availability,
                   installedPath == MoleCLIBridge.defaultInstallPrefix().appendingPathComponent("mo").path
                {
                    configStore.config.cleaner.customMolePath = ""
                }
                self.whitelist = self.whitelistStore.load()
                self.purgePaths = self.purgePathsStore.load()
                self.diskSummary = CleanerDiskSummary.current()
                self.phase = .idle
                Log.cleaner.notice("cleaner.mole.install succeeded")
                if autoScanAfterInstall {
                    self.sidebarSelection = .smartScan
                    self.showNotice(L("Mole 安装完成，正在开始智能扫描…"))
                    self.startSmartScan()
                } else {
                    self.showNotice(L("Mole 安装完成"))
                }
            } catch {
                self.tasks[.installMole] = nil
                guard !Task.isCancelled else { return }
                self.phase = .idle
                if self.logStore.hasLogs {
                    self.isLogSheetPresented = true
                }
                self.showNotice(L("自动下载安装 Mole 失败：%@", error.localizedDescription))
                Log.cleaner.error("cleaner.mole.install failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - 系统垃圾清理（clean）

    func startMoleDryRun(switchSidebar: Bool = true) {
        guard case .available(let executablePath, _) = moleAvailability else { return }
        cancel(slot: .clean)
        clearAllConfirmations()
        if switchSidebar {
            sidebarSelection = .module(.clean)
        }
        suppressCacheDidSet = true
        molePreview = nil
        selectedItemIDs.removeAll()
        expandedCleanGroupIDs.removeAll()
        cleanCategoryFilter = nil
        cachedFilteredGroups = []
        cachedSelectionStats = .empty
        cachedRecommendedIDs.removeAll()
        suppressCacheDidSet = false

        scanProgressDetail = L("正在初始化扫描…")
        scanDiscoveredBytes = 0
        phase = .scanning
        if case .scanning = smartScanPhase {
            smartCleanState = .scanning
        }
        Log.cleaner.notice("cleaner.mole.dryRun started")

        launchTask(slot: .clean) { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                let update = MoleModuleParsers.parseCleanStreamUpdate(chunk)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.logStore.append(chunk)
                    if let hint = update.sectionHint {
                        self.scanProgressDetail = hint
                    }
                    if update.discoveredBytesDelta > 0 {
                        self.scanDiscoveredBytes += update.discoveredBytesDelta
                    }
                }
            }
            do {
                let result = try await self.moleBridge.runClean(
                    executablePath: executablePath,
                    dryRun: true,
                    taskKey: CleanerTaskSlot.clean.rawValue,
                    onLogLine: onLogLine
                )
                guard !Task.isCancelled else {
                    self.tasks[.clean] = nil
                    return
                }

                let sortOrder = self.cleanSortOrder
                let cleanListURL = MoleCLIBridge.defaultConfigDirectory()
                    .appendingPathComponent("clean-list.txt", isDirectory: false)
                let built = await Task.detached(priority: .userInitiated) {
                    let parsed = MoleOutputParser.parseDryRunWithExportFile(
                        stdout: result.output,
                        cleanListURL: cleanListURL
                    )
                    let recommended = Self.computeRecommendedIDs(from: parsed)
                    let groups = CleanerItemGroup.build(from: parsed.items, sortOrder: sortOrder)
                    return (parsed, recommended, groups)
                }.value

                self.tasks[.clean] = nil
                guard !Task.isCancelled else { return }

                self.applyPreviewResult(built.0, groups: built.2, recommendedIDs: built.1)
                self.scanDiscoveredBytes = built.0.estimatedTotalBytes
                self.diskSummary = CleanerDiskSummary.current()
                self.phase = .ready
                self.smartCleanState = .done
                self.checkSmartScanCompletion()

                if result.exitCode != 0 && built.0.items.isEmpty {
                    self.smartCleanState = .failed(L("扫描异常退出（%ld）", Int(result.exitCode)))
                    self.checkSmartScanCompletion()
                    self.showNotice(L("Mole 预扫描退出（状态码 %ld），请查看终端日志", Int(result.exitCode)))
                }
                Log.cleaner.notice("cleaner.mole.dryRun finished items=\(built.0.items.count, privacy: .public) bytes=\(built.0.estimatedTotalBytes, privacy: .public)")
            } catch {
                self.tasks[.clean] = nil
                guard !Task.isCancelled else { return }
                self.phase = .idle
                self.smartCleanState = .failed(error.localizedDescription)
                self.checkSmartScanCompletion()
                self.showNotice(L("无法执行 Mole：%@", error.localizedDescription))
            }
        }
    }

    func applyPreset(_ preset: CleanerSelectionPreset) {
        clearAllConfirmations()
        switch preset {
        case .recommended:
            selectedItemIDs = cachedRecommendedIDs
        case .all:
            selectedItemIDs = Set(selectableItems.map(\.id))
        case .none:
            selectedItemIDs.removeAll()
        }
    }

    func toggleItem(_ item: MolePreviewItem) {
        guard item.path != nil, !isCleanBusy else { return }
        clearAllConfirmations()
        if selectedItemIDs.contains(item.id) {
            selectedItemIDs.remove(item.id)
        } else {
            selectedItemIDs.insert(item.id)
        }
    }

    func toggleSectionSelection(_ section: MolePreviewSection) {
        guard !isCleanBusy else { return }
        clearAllConfirmations()
        let ids = Set(section.selectableItems.map(\.id))
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: selectedItemIDs) {
            selectedItemIDs.subtract(ids)
        } else {
            selectedItemIDs.formUnion(ids)
        }
    }

    func toggleGroupSelection(_ group: CleanerItemGroup) {
        guard !isCleanBusy else { return }
        clearAllConfirmations()
        let ids = Set(group.items.compactMap { $0.path != nil ? $0.id : nil })
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: selectedItemIDs) {
            selectedItemIDs.subtract(ids)
        } else {
            selectedItemIDs.formUnion(ids)
        }
    }

    func toggleGroupExpanded(_ groupID: String) {
        if expandedCleanGroupIDs.contains(groupID) {
            expandedCleanGroupIDs.remove(groupID)
        } else {
            expandedCleanGroupIDs.insert(groupID)
        }
    }

    func selectAllInCurrentFilter() {
        clearAllConfirmations()
        let ids = filteredCleanItems.compactMap { $0.path != nil ? $0.id : nil }
        selectedItemIDs.formUnion(ids)
    }

    func deselectAllInCurrentFilter() {
        clearAllConfirmations()
        let ids = filteredCleanItems.compactMap { $0.path != nil ? $0.id : nil }
        selectedItemIDs.subtract(ids)
    }

    func requestCleanSelected(configStore: ConfigStore) {
        guard !selectedItems.isEmpty, !isCleanBusy else { return }
        let mode = configStore.config.cleaner.deletionMode
        if needsExplicitConfirm(mode: mode, includesTrashItems: cachedSelectionStats.includesTrashItems), !pendingCleanConfirm {
            armConfirmation { [weak self] in self?.pendingCleanConfirm = true }
            return
        }
        confirmCleanSelected(configStore: configStore)
    }

    func confirmCleanSelected(configStore: ConfigStore) {
        let targets = selectedItems
        guard !targets.isEmpty, !isCleanBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode

        phase = .cleaning(
            currentTarget: targets.first?.title ?? "",
            completed: 0,
            total: targets.count,
            freedBytes: 0
        )
        Log.cleaner.notice("cleaner.selective.clean started count=\(targets.count, privacy: .public) mode=\(mode.rawValue, privacy: .public)")

        launchTask(slot: .clean) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int, Int, Int64) -> Void = { [weak self] target, completed, total, freed in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .cleaning = self.phase {
                        self.phase = .cleaning(
                            currentTarget: target,
                            completed: completed,
                            total: total,
                            freedBytes: freed
                        )
                    }
                }
            }

            let report = await Task.detached(priority: .userInitiated) {
                await MoleCLIBridge.removeSelectedItems(targets, mode: mode, onProgress: progress)
            }.value

            self.tasks[.clean] = nil

            if report.removedItems > 0 || report.freedBytes > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.clean.rawValue,
                    summary: L("垃圾与缓存清理（%ld 项）", report.removedItems),
                    removedItems: report.removedItems,
                    freedBytes: report.freedBytes,
                    failedCount: report.failedItems.count,
                    deletionMode: mode
                ))
            }

            self.pruneOverlappingModules(succeededIDs: report.succeededIDs, removedTargets: targets)
            self.diskSummary = CleanerDiskSummary.current()
            self.phase = .completed(report)
            Log.cleaner.notice("cleaner.selective.clean finished freed=\(report.freedBytes, privacy: .public) removed=\(report.removedItems, privacy: .public)")
        }
    }

    func requestPrivilegedSystemClean(configStore: ConfigStore) {
        confirmPrivilegedSystemClean(configStore: configStore)
    }

    func confirmPrivilegedSystemClean(configStore: ConfigStore) {
        guard case .available(let executablePath, _) = moleAvailability, !cleanSystemRunning else { return }
        clearAllConfirmations()
        cleanSystemRunning = true
        logStore.append("\n$ sudo mo clean\n")

        launchTask(slot: .cleanSystem) { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                let filtered = Self.stripAuthSentinels(chunk)
                guard !filtered.isEmpty else { return }
                Task { @MainActor [weak self] in
                    self?.logStore.append(filtered)
                }
            }
            do {
                let result = try await self.moleBridge.runPrivilegedMole(
                    executablePath: executablePath,
                    arguments: ["clean"],
                    promptMessage: L("请输入管理员密码以清理系统缓存"),
                    taskKey: CleanerTaskSlot.cleanSystem.rawValue,
                    timeoutSeconds: 300,
                    onLogLine: onLogLine
                )
                self.tasks[.cleanSystem] = nil
                guard !Task.isCancelled else { return }
                self.cleanSystemRunning = false

                if result.exitCode == 125 || result.output.contains("PRISMKIT_AUTH_CANCELED") {
                    self.showNotice(L("已取消管理员授权"))
                    return
                }
                if result.exitCode == 126 || result.output.contains("PRISMKIT_AUTH_FAILED") {
                    self.showNotice(L("管理员密码不正确，请重试"))
                    return
                }
                if result.exitCode != 0 {
                    let detail = Self.lastMeaningfulOutputLine(result.output)
                    self.showNotice(detail.isEmpty
                        ? L("系统清理未完成（状态码 %ld）", Int(result.exitCode))
                        : L("系统清理未完成：%@", detail))
                    return
                }

                let freed = MoleOutputParser.parseCleanSummary(result.output)
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: Date(),
                    module: CleanerModule.clean.rawValue,
                    summary: L("授权执行系统级清理"),
                    removedItems: 0,
                    freedBytes: freed,
                    failedCount: 0,
                    deletionMode: .permanent
                ))
                self.diskSummary = CleanerDiskSummary.current()
                if freed > 0 {
                    self.showNotice(L("系统级清理完成 · 已释放 %@", CleanerByteFormatter.format(freed)))
                } else {
                    self.showNotice(L("系统级清理执行完成"))
                }
                self.startMoleDryRun(switchSidebar: false)
            } catch {
                self.tasks[.cleanSystem] = nil
                guard !Task.isCancelled else { return }
                self.cleanSystemRunning = false
                self.showNotice(L("无法执行 Mole：%@", error.localizedDescription))
            }
        }
    }

    func returnToCategoryList() {
        sidebarSelection = .module(.clean)
        if molePreview != nil {
            phase = .ready
        } else {
            phase = .idle
        }
    }

    // MARK: - 编程语言与开发缓存（devCache）

    var devCacheEcosystemSummaries: [DevCacheEcosystemSummary] {
        DevCacheScanner.summarizeByEcosystem(devCacheItems)
    }

    var filteredDevCacheItems: [DevCacheItem] {
        let query = devCacheSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return devCacheItems.filter { item in
            if let filter = devCacheEcosystemFilter, item.ecosystem != filter {
                return false
            }
            if devCacheOnlySelected && !selectedDevCacheIDs.contains(item.id) {
                return false
            }
            if !query.isEmpty {
                let matchesText = item.title.lowercased().contains(query)
                    || item.subtitle.lowercased().contains(query)
                    || item.displayPath.lowercased().contains(query)
                    || item.path.lowercased().contains(query)
                    || item.ecosystem.title.lowercased().contains(query)
                if !matchesText {
                    return false
                }
            }
            return true
        }
    }

    var selectedDevCacheItems: [DevCacheItem] {
        devCacheItems.filter { selectedDevCacheIDs.contains($0.id) }
    }

    var selectedDevCacheBytes: Int64 {
        selectedDevCacheItems.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    var devCacheTotalBytes: Int64 {
        devCacheItems.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    var devCacheRecommendedIDs: Set<String> {
        Set(devCacheItems.compactMap { $0.recommendation == .recommended ? $0.id : nil })
    }

    var devCacheActivePreset: CleanerSelectionPreset? {
        guard !devCacheItems.isEmpty else { return nil }
        if selectedDevCacheIDs.isEmpty {
            return CleanerSelectionPreset.none
        }
        let allIDs = Set(devCacheItems.map(\.id))
        if selectedDevCacheIDs == allIDs {
            return .all
        }
        if selectedDevCacheIDs == devCacheRecommendedIDs {
            return .recommended
        }
        return nil
    }

    func selectedDevCacheCount(in summary: DevCacheEcosystemSummary) -> Int {
        summary.items.filter { selectedDevCacheIDs.contains($0.id) }.count
    }

    func selectedDevCacheBytes(in summary: DevCacheEcosystemSummary) -> Int64 {
        summary.items.reduce(0) { sum, item in
            selectedDevCacheIDs.contains(item.id) ? sum + max(0, item.estimatedBytes) : sum
        }
    }

    func scanDevCaches(switchSidebar: Bool = true) {
        guard !isDevCacheCleaning else { return }
        cancel(slot: .devCache)
        clearAllConfirmations()
        if switchSidebar {
            sidebarSelection = .module(.devCache)
        }
        devCacheToken &+= 1
        let expectedToken = devCacheToken
        devCacheProgressDetail = L("正在扫描多语言开发缓存…")
        devCacheDiscoveredBytes = 0
        devCachePhase = .scanning
        lastDevCacheReport = nil
        if case .scanning = smartScanPhase {
            smartDevCacheState = .scanning
        }
        let currentWhitelist = whitelist

        launchTask(slot: .devCache) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int64) -> Void = { [weak self] detail, discovered in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .scanning = self.devCachePhase {
                        if !detail.isEmpty {
                            self.devCacheProgressDetail = detail
                        }
                        self.devCacheDiscoveredBytes = discovered
                    }
                }
            }

            let items = await Task.detached(priority: .userInitiated) {
                await DevCacheScanner.scan(
                    whitelistPatterns: currentWhitelist,
                    onProgress: progress
                )
            }.value

            self.tasks[.devCache] = nil
            guard !Task.isCancelled, self.devCacheToken == expectedToken else { return }

            let previousAllIDs = Set(self.devCacheItems.map(\.id))
            let newAllIDs = Set(items.map(\.id))
            let recommended = Set(items.compactMap { $0.recommendation == .recommended ? $0.id : nil })

            self.devCacheItems = items
            if !self.devCacheHasScanned {
                self.selectedDevCacheIDs = recommended
            } else {
                let kept = self.selectedDevCacheIDs.intersection(newAllIDs)
                let newlyDiscoveredRecommended = recommended.subtracting(previousAllIDs)
                self.selectedDevCacheIDs = kept.union(newlyDiscoveredRecommended)
            }
            if let filter = self.devCacheEcosystemFilter, !items.contains(where: { $0.ecosystem == filter }) {
                self.devCacheEcosystemFilter = nil
            }

            self.devCacheDiscoveredBytes = items.reduce(0) { $0 + max(0, $1.estimatedBytes) }
            self.devCacheHasScanned = true
            self.devCachePhase = .ready
            self.smartDevCacheState = .done
            self.checkSmartScanCompletion()
            Log.cleaner.notice("cleaner.devCache.scan finished items=\(items.count, privacy: .public) bytes=\(self.devCacheDiscoveredBytes, privacy: .public)")
        }
    }

    func toggleDevCacheItem(_ item: DevCacheItem) {
        guard !isDevCacheBusy else { return }
        clearAllConfirmations()
        if selectedDevCacheIDs.contains(item.id) {
            selectedDevCacheIDs.remove(item.id)
        } else {
            selectedDevCacheIDs.insert(item.id)
        }
    }

    func toggleDevCacheEcosystem(_ summary: DevCacheEcosystemSummary) {
        guard !isDevCacheBusy else { return }
        clearAllConfirmations()
        let ids = Set(summary.items.map(\.id))
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: selectedDevCacheIDs) {
            selectedDevCacheIDs.subtract(ids)
        } else {
            selectedDevCacheIDs.formUnion(ids)
        }
    }

    func applyDevCachePreset(_ preset: CleanerSelectionPreset) {
        guard !isDevCacheBusy else { return }
        clearAllConfirmations()
        switch preset {
        case .recommended:
            selectedDevCacheIDs = devCacheRecommendedIDs
        case .all:
            selectedDevCacheIDs = Set(devCacheItems.map(\.id))
        case .none:
            selectedDevCacheIDs.removeAll()
        }
    }

    func selectAllDevCachesInCurrentFilter() {
        guard !isDevCacheBusy else { return }
        clearAllConfirmations()
        selectedDevCacheIDs.formUnion(filteredDevCacheItems.map(\.id))
    }

    func deselectAllDevCachesInCurrentFilter() {
        guard !isDevCacheBusy else { return }
        clearAllConfirmations()
        selectedDevCacheIDs.subtract(filteredDevCacheItems.map(\.id))
    }

    func requestCleanDevCaches(configStore: ConfigStore) {
        guard !selectedDevCacheItems.isEmpty, !isDevCacheBusy else { return }
        let mode = configStore.config.cleaner.deletionMode
        if needsExplicitConfirm(mode: mode, includesTrashItems: false), !pendingDevCacheConfirm {
            armConfirmation { [weak self] in self?.pendingDevCacheConfirm = true }
            return
        }
        confirmCleanDevCaches(configStore: configStore)
    }

    func confirmCleanDevCaches(configStore: ConfigStore) {
        let targets = selectedDevCacheItems
        guard !targets.isEmpty, !isDevCacheBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode
        let previewTargets = targets.map { $0.toPreviewItem() }

        devCachePhase = .cleaning(
            currentTarget: targets.first?.title ?? "",
            completed: 0,
            total: previewTargets.count,
            freedBytes: 0
        )
        Log.cleaner.notice("cleaner.devCache.clean started count=\(previewTargets.count, privacy: .public) mode=\(mode.rawValue, privacy: .public)")

        launchTask(slot: .devCache) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int, Int, Int64) -> Void = { [weak self] target, completed, total, freed in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .cleaning = self.devCachePhase {
                        self.devCachePhase = .cleaning(
                            currentTarget: target,
                            completed: completed,
                            total: total,
                            freedBytes: freed
                        )
                    }
                }
            }

            let report = await Task.detached(priority: .userInitiated) {
                await MoleCLIBridge.removeSelectedItems(previewTargets, mode: mode, onProgress: progress)
            }.value

            self.tasks[.devCache] = nil
            self.pruneOverlappingModules(succeededIDs: report.succeededIDs, removedTargets: previewTargets)

            if report.removedItems > 0 || report.freedBytes > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.devCache.rawValue,
                    summary: L("语言缓存清理（%ld 项）", report.removedItems),
                    removedItems: report.removedItems,
                    freedBytes: report.freedBytes,
                    failedCount: report.failedItems.count,
                    deletionMode: mode
                ))
            }

            self.diskSummary = CleanerDiskSummary.current()
            self.lastDevCacheReport = report
            self.devCachePhase = .completed(report)
            Log.cleaner.notice("cleaner.devCache.clean finished freed=\(report.freedBytes, privacy: .public) removed=\(report.removedItems, privacy: .public)")
        }
    }

    func returnToDevCacheList() {
        sidebarSelection = .module(.devCache)
        devCachePhase = devCacheHasScanned ? .ready : .idle
    }

    // MARK: - 应用彻底卸载（uninstall）

    var filteredInstalledApps: [MoleInstalledApp] {
        let query = uninstallSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return installedApps }
        return installedApps.filter {
            $0.name.lowercased().contains(query)
                || $0.bundleID.lowercased().contains(query)
                || $0.path.lowercased().contains(query)
        }
    }

    var selectedUninstallItems: [MoleUninstallFileItem] {
        guard let plan = uninstallPlan else { return [] }
        return plan.allItems.filter { selectedUninstallFileIDs.contains($0.id) }
    }

    var selectedUninstallBytes: Int64 {
        selectedUninstallItems.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    func loadInstalledApps(forceRefresh: Bool = false, preservePendingTarget: Bool = false) {
        guard !uninstallCleaning else { return }
        clearAllConfirmations()
        lastUninstallReport = nil
        if !preservePendingTarget {
            pendingAppUninstallTarget = nil
        }
        cancel(slot: .uninstallList)

        let hadApps = !installedApps.isEmpty
        if !hadApps || forceRefresh {
            uninstallLoadingList = true
        }

        launchTask(slot: .uninstallList) { [weak self] in
            guard let self else { return }

            // 1. 先用纯 Swift 极速扫描秒出本地应用列表（~20ms）
            if self.installedApps.isEmpty {
                let fastApps = await Task.detached(priority: .userInitiated) {
                    FastAppEnumerator.scan()
                }.value
                guard !Task.isCancelled else {
                    self.tasks[.uninstallList] = nil
                    return
                }
                if !fastApps.isEmpty {
                    self.installedApps = fastApps
                    self.resolvePendingAppUninstallTarget(isFinalPass: false)
                }
            }

            // 2. 后台调用 `mo uninstall --list` 补齐体积、Homebrew 来源与准确 uninstallName
            guard case .available(let executablePath, _) = self.moleAvailability else {
                self.uninstallLoadingList = false
                self.tasks[.uninstallList] = nil
                self.resolvePendingAppUninstallTarget(isFinalPass: true)
                return
            }

            do {
                let apps = try await self.moleBridge.runUninstallList(
                    executablePath: executablePath,
                    taskKey: CleanerTaskSlot.uninstallList.rawValue
                )
                self.tasks[.uninstallList] = nil
                guard !Task.isCancelled else { return }
                if !apps.isEmpty {
                    self.installedApps = apps
                    if let current = self.selectedAppForUninstall {
                        if let updated = apps.first(where: {
                            CleanerByteCalculator.standardizedPath($0.path) == CleanerByteCalculator.standardizedPath(current.path)
                        }) {
                            self.selectedAppForUninstall = updated
                        } else {
                            self.selectedAppForUninstall = nil
                            self.uninstallPlan = nil
                            self.selectedUninstallFileIDs.removeAll()
                        }
                    }
                }
                self.uninstallLoadingList = false
                self.resolvePendingAppUninstallTarget(isFinalPass: true)
            } catch {
                self.tasks[.uninstallList] = nil
                guard !Task.isCancelled else { return }
                self.uninstallLoadingList = false
                self.resolvePendingAppUninstallTarget(isFinalPass: true)
                if self.installedApps.isEmpty {
                    self.showNotice(L("加载已安装应用列表失败：%@", error.localizedDescription))
                }
            }
        }
    }

    func selectAppForUninstall(_ app: MoleInstalledApp) {
        guard !uninstallCleaning else { return }
        clearAllConfirmations()
        pendingAppUninstallTarget = nil

        let cacheKey = CleanerByteCalculator.standardizedPath(app.path)
        selectedAppForUninstall = app
        lastUninstallReport = nil

        if let cached = uninstallPlanCache[cacheKey] {
            cancel(slot: .uninstallPlan)
            uninstallLoadingPlan = false
            uninstallPlan = cached
            applyUninstallSelectionPreset()
            return
        }

        guard case .available(let executablePath, _) = moleAvailability else { return }

        cancel(slot: .uninstallPlan)
        uninstallPlanToken &+= 1
        let expectedToken = uninstallPlanToken
        uninstallPlan = nil
        selectedUninstallFileIDs.removeAll()
        uninstallLoadingPlan = true
        logStore.append("\n$ mo uninstall --dry-run --with-data \(app.uninstallName)\n")

        launchTask(slot: .uninstallPlan) { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.logStore.append(chunk)
                }
            }
            do {
                let plan = try await self.moleBridge.runUninstallDryRun(
                    executablePath: executablePath,
                    app: app,
                    taskKey: CleanerTaskSlot.uninstallPlan.rawValue,
                    onLogLine: onLogLine
                )
                self.tasks[.uninstallPlan] = nil
                guard !Task.isCancelled, self.uninstallPlanToken == expectedToken else { return }
                self.uninstallPlanCache[cacheKey] = plan
                self.uninstallPlan = plan
                self.applyUninstallSelectionPreset()
                self.uninstallLoadingPlan = false
            } catch {
                self.tasks[.uninstallPlan] = nil
                guard !Task.isCancelled, self.uninstallPlanToken == expectedToken else { return }
                self.uninstallLoadingPlan = false
                self.showNotice(L("扫描应用关联文件失败：%@", error.localizedDescription))
            }
        }
    }

    func toggleIncludePersonalData(_ include: Bool) {
        includePersonalDataInUninstall = include
        applyUninstallSelectionPreset()
    }

    private func applyUninstallSelectionPreset() {
        guard let plan = uninstallPlan else {
            selectedUninstallFileIDs.removeAll()
            return
        }
        var ids = Set(plan.coreItems.map(\.id))
        if includePersonalDataInUninstall {
            ids.formUnion(plan.personalDataItems.map(\.id))
        }
        selectedUninstallFileIDs = ids
    }

    func toggleUninstallFile(_ item: MoleUninstallFileItem) {
        guard !uninstallCleaning else { return }
        clearAllConfirmations()
        if selectedUninstallFileIDs.contains(item.id) {
            selectedUninstallFileIDs.remove(item.id)
        } else {
            selectedUninstallFileIDs.insert(item.id)
        }
    }

    func isAppRunning(_ app: MoleInstalledApp) -> Bool {
        isAppBundleRunning(path: app.path, bundleID: app.bundleID)
    }

    func quitRunningApp(_ app: MoleInstalledApp) {
        terminateApp(path: app.path, bundleID: app.bundleID, displayName: app.name)
    }

    func isAppBundleRunning(path: String, bundleID: String?) -> Bool {
        let stdPath = CleanerByteCalculator.standardizedPath(path)
        if runningAppPaths.contains(stdPath) {
            return true
        }
        if let bundleID, !bundleID.isEmpty, bundleID != "unknown" {
            return runningAppBundleIDs.contains(bundleID.lowercased())
        }
        return false
    }

    private func terminateApp(path: String, bundleID: String?, displayName: String) {
        let stdAppPath = CleanerByteCalculator.standardizedPath(path)
        let targetBundle = (bundleID?.isEmpty == false && bundleID != "unknown") ? bundleID?.lowercased() : nil
        for running in NSWorkspace.shared.runningApplications where !running.isTerminated {
            let idMatch = targetBundle != nil && running.bundleIdentifier?.lowercased() == targetBundle
            let pathMatch = running.bundleURL.map { CleanerByteCalculator.standardizedPath($0.path) == stdAppPath } ?? false
            if idMatch || pathMatch {
                running.terminate()
            }
        }
        showNotice(L("已向 %@ 发送退出请求", displayName))
    }

    func requestUninstallSelected(configStore: ConfigStore) {
        guard !selectedUninstallItems.isEmpty, !uninstallCleaning else { return }
        if !pendingUninstallConfirm {
            armConfirmation { [weak self] in self?.pendingUninstallConfirm = true }
            return
        }
        confirmUninstallSelected(configStore: configStore)
    }

    func confirmUninstallSelected(configStore: ConfigStore) {
        guard let app = selectedAppForUninstall else { return }
        let chosen = selectedUninstallItems
        guard !chosen.isEmpty, !uninstallCleaning else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode

        uninstallCleaning = true
        uninstallProgressText = app.name
        Log.cleaner.notice("cleaner.uninstall started app=\(app.name, privacy: .public) count=\(chosen.count, privacy: .public)")

        let previewTargets = chosen.map {
            MolePreviewItem(
                id: $0.id,
                section: "uninstall",
                title: $0.title,
                path: $0.path,
                sizeText: $0.sizeText,
                estimatedBytes: $0.estimatedBytes
            )
        }

        launchTask(slot: .uninstallClean) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int, Int, Int64) -> Void = { [weak self] target, _, _, _ in
                Task { @MainActor [weak self] in
                    self?.uninstallProgressText = target
                }
            }

            var report = await Task.detached(priority: .userInitiated) {
                await MoleCLIBridge.removeSelectedItems(
                    previewTargets,
                    mode: mode,
                    allowAppBundle: true,
                    onProgress: progress
                )
            }.value

            // 若 /Applications 下受权限保护的 .app 或辅助组件删除失败，按需请求管理员授权清理
            let failedTargets = chosen.filter { !report.succeededIDs.contains($0.id) }
            if !failedTargets.isEmpty && !Task.isCancelled {
                let candidatePaths = failedTargets.map(\.path)
                do {
                    try await MoleCLIBridge.removePathsPrivileged(candidatePaths, mode: mode)
                    let newlySucceeded = Set(failedTargets.map(\.id))
                    let extraFreed = failedTargets.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
                    report = CleanerRunReport(
                        finishedAt: Date(),
                        freedBytes: report.freedBytes + extraFreed,
                        removedItems: report.removedItems + failedTargets.count,
                        skippedSystemCount: 0,
                        failedItems: [],
                        wasCancelled: false,
                        succeededIDs: report.succeededIDs.union(newlySucceeded),
                        deletionMode: mode
                    )
                } catch {
                    // 保留原始失败信息
                }
            }

            self.tasks[.uninstallClean] = nil
            self.uninstallCleaning = false
            self.lastUninstallReport = report
            self.diskSummary = CleanerDiskSummary.current()
            self.uninstallPlanCache.removeValue(forKey: CleanerByteCalculator.standardizedPath(app.path))

            if report.removedItems > 0 || report.freedBytes > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.uninstall.rawValue,
                    summary: L("卸载 %@（%ld 项）", app.name, report.removedItems),
                    removedItems: report.removedItems,
                    freedBytes: report.freedBytes,
                    failedCount: report.failedItems.count,
                    deletionMode: mode
                ))
            }

            let removedAppBundle = chosen.contains { $0.isAppBundle && report.succeededIDs.contains($0.id) }
            if removedAppBundle {
                self.installedApps.removeAll { $0.path == app.path }
                self.selectedAppForUninstall = nil
                self.uninstallPlan = nil
                self.selectedUninstallFileIDs.removeAll()
                self.showNotice(L("已完成卸载 %@ · 已释放 %@", app.name, CleanerByteFormatter.format(report.freedBytes)))
                AppUpdateController.unregisterCaskIfNeeded(
                    appPath: app.path,
                    bundleID: app.bundleID,
                    isHomebrewHint: app.source.lowercased() == "homebrew",
                    configStore: configStore
                )
            } else if let plan = self.uninstallPlan {
                let remainingCore = plan.coreItems.filter { !report.succeededIDs.contains($0.id) }
                let remainingPersonal = plan.personalDataItems.filter { !report.succeededIDs.contains($0.id) }
                self.uninstallPlan = MoleUninstallPlan(
                    app: plan.app,
                    totalSizeText: plan.totalSizeText,
                    totalBytes: (remainingCore + remainingPersonal).reduce(0) { $0 + max(0, $1.estimatedBytes) },
                    coreItems: remainingCore,
                    personalDataItems: remainingPersonal,
                    rawOutput: plan.rawOutput
                )
                self.selectedUninstallFileIDs.subtract(report.succeededIDs)
            }
        }
    }

    // MARK: - 应用升级联动与原生 Homebrew 卸载

    static func matchInstalledApp(for target: BrewUninstallTarget, in apps: [MoleInstalledApp]) -> MoleInstalledApp? {
        guard target.prefersInstalledAppUninstaller, !apps.isEmpty else { return nil }

        let targetPaths = Set(target.appPaths.map { CleanerByteCalculator.standardizedPath($0) })
        if !targetPaths.isEmpty,
           let byPath = apps.first(where: { targetPaths.contains(CleanerByteCalculator.standardizedPath($0.path)) }) {
            return byPath
        }

        let targetBundleIDs = Set(
            target.bundleIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && $0 != "unknown" }
        )
        if !targetBundleIDs.isEmpty,
           let byBundleID = apps.first(where: {
               let candidate = $0.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
               return !candidate.isEmpty && candidate != "unknown" && targetBundleIDs.contains(candidate)
           }) {
            return byBundleID
        }

        let targetBundleFilenames = Set(target.appBundleNames.map { $0.lowercased() })
        if !targetBundleFilenames.isEmpty,
           let byFilename = apps.first(where: {
               let leaf = ($0.path as NSString).lastPathComponent.lowercased()
               return targetBundleFilenames.contains(leaf)
           }) {
            return byFilename
        }

        let rawNames = [target.displayName, target.name]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        if !rawNames.isEmpty {
            let exactNames = Set(rawNames)
            if let byExactName = apps.first(where: {
                exactNames.contains($0.name.lowercased()) || exactNames.contains($0.uninstallName.lowercased())
            }) {
                return byExactName
            }

            let compactTargets = Set(rawNames.map(Self.compactMatchToken).filter { $0.count >= 3 })
            if !compactTargets.isEmpty,
               let byCompactName = apps.first(where: {
                   compactTargets.contains(Self.compactMatchToken($0.name))
                       || compactTargets.contains(Self.compactMatchToken($0.uninstallName))
               }) {
                return byCompactName
            }
        }
        return nil
    }

    private static func compactMatchToken(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
    }

    func filteredBrewPackagesForUninstall(from packages: [BrewInstalledPackage]) -> [BrewInstalledPackage] {
        let query = brewUninstallSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return packages }
        let staleLabel = L("残留登记").lowercased()
        return packages.filter { pkg in
            if pkg.displayName.lowercased().contains(query)
                || pkg.name.lowercased().contains(query)
                || pkg.kind.shortBadge.lowercased().contains(query)
                || (pkg.desc ?? "").lowercased().contains(query) {
                return true
            }
            if pkg.isAppMissing && staleLabel.contains(query) {
                return true
            }
            return false
        }
    }

    func openUninstall(
        forBrewTarget target: BrewUninstallTarget,
        appUpdateController: AppUpdateController? = nil,
        configStore: ConfigStore? = nil
    ) {
        let appUpdateController = appUpdateController ?? .shared
        let configStore = configStore ?? .shared
        if uninstallCleaning || brewUninstallCleaning {
            showNotice(L("当前正在执行卸载，请等待完成或先停止"))
            return
        }
        clearAllConfirmations()
        lastUninstallReport = nil
        lastBrewUninstallReport = nil
        sidebarSelection = .module(.uninstall)
        pendingUninstallAppUpdateController = appUpdateController
        pendingUninstallConfigStore = configStore

        if target.prefersInstalledAppUninstaller && isMoleInstalled {
            uninstallTab = .installed
            uninstallSearchText = ""
            pendingBrewUninstallPackageID = nil

            if !installedApps.isEmpty {
                if let matched = Self.matchInstalledApp(for: target, in: installedApps) {
                    pendingAppUninstallTarget = nil
                    selectAppForUninstall(matched)
                } else if uninstallLoadingList {
                    pendingAppUninstallTarget = target
                } else {
                    routeToBrewUninstallTab(
                        target: target,
                        appUpdateController: appUpdateController,
                        configStore: configStore
                    )
                }
            } else {
                pendingAppUninstallTarget = target
                loadInstalledApps(forceRefresh: false, preservePendingTarget: true)
            }
            return
        }

        routeToBrewUninstallTab(
            target: target,
            appUpdateController: appUpdateController,
            configStore: configStore
        )
    }

    private func routeToBrewUninstallTab(
        target: BrewUninstallTarget,
        appUpdateController: AppUpdateController,
        configStore: ConfigStore
    ) {
        pendingAppUninstallTarget = nil
        uninstallTab = .homebrew
        brewUninstallSearchText = ""
        lastBrewUninstallReport = nil

        if let matched = appUpdateController.brewInstalled.first(where: {
            $0.id == target.packageID || ($0.kind == target.kind && $0.name == target.name)
        }) {
            pendingBrewUninstallPackageID = nil
            selectBrewPackageForUninstall(
                matched,
                appUpdateController: appUpdateController,
                configStore: configStore
            )
            return
        }

        if !appUpdateController.hasLoadedOnce {
            pendingBrewUninstallPackageID = target.packageID
            if !appUpdateController.isRefreshing {
                appUpdateController.refreshAll(configStore: configStore, syncBrewIndex: false)
            }
            return
        }

        pendingBrewUninstallPackageID = nil
        let fallback = BrewInstalledPackage(
            name: target.name,
            displayName: target.displayName,
            kind: target.kind,
            installedVersion: "—",
            latestVersion: "—",
            outdated: false,
            appBundleNames: target.appBundleNames,
            appPaths: target.appPaths,
            uninstallBundleIDs: target.bundleIDs
        )
        selectBrewPackageForUninstall(
            fallback,
            appUpdateController: appUpdateController,
            configStore: configStore
        )
    }

    func resolvePendingAppUninstallTarget(
        isFinalPass: Bool,
        appUpdateController: AppUpdateController? = nil,
        configStore: ConfigStore? = nil
    ) {
        guard let target = pendingAppUninstallTarget else { return }
        if let matched = Self.matchInstalledApp(for: target, in: installedApps) {
            pendingAppUninstallTarget = nil
            selectAppForUninstall(matched)
            return
        }
        guard isFinalPass else { return }
        pendingAppUninstallTarget = nil
        let updateCtrl = appUpdateController ?? pendingUninstallAppUpdateController ?? AppUpdateController.shared
        let cfgStore = configStore ?? pendingUninstallConfigStore ?? ConfigStore.shared
        routeToBrewUninstallTab(target: target, appUpdateController: updateCtrl, configStore: cfgStore)
    }

    func handleBrewPackagesRefreshed(
        _ packages: [BrewInstalledPackage],
        appUpdateController: AppUpdateController,
        configStore: ConfigStore
    ) {
        if let pendingID = pendingBrewUninstallPackageID,
           let matched = packages.first(where: { $0.id == pendingID }) {
            pendingBrewUninstallPackageID = nil
            selectBrewPackageForUninstall(
                matched,
                appUpdateController: appUpdateController,
                configStore: configStore
            )
            return
        }
        if let current = selectedBrewPackageForUninstall {
            if let updated = packages.first(where: { $0.id == current.id }) {
                selectedBrewPackageForUninstall = updated
            } else if !brewUninstallCleaning {
                selectedBrewPackageForUninstall = nil
                brewUninstallInspection = nil
            }
        }
    }

    func selectBrewPackageForUninstall(
        _ package: BrewInstalledPackage,
        appUpdateController: AppUpdateController? = nil,
        configStore: ConfigStore? = nil
    ) {
        let appUpdateController = appUpdateController ?? .shared
        let configStore = configStore ?? .shared
        guard !brewUninstallCleaning else { return }
        clearAllConfirmations()
        pendingBrewUninstallPackageID = nil
        pendingUninstallAppUpdateController = appUpdateController
        pendingUninstallConfigStore = configStore
        selectedBrewPackageForUninstall = package
        lastBrewUninstallReport = nil

        if let cached = brewUninstallInspectionCache[package.id] {
            cancel(slot: .brewUninstallInspect)
            brewUninstallInspecting = false
            brewUninstallInspection = cached
            return
        }

        cancel(slot: .brewUninstallInspect)
        brewUninstallInspectToken &+= 1
        let expectedToken = brewUninstallInspectToken
        brewUninstallInspection = nil
        brewUninstallInspecting = true

        let runner = brewUninstallRunnerOverride ?? .live(bridge: appUpdateController.bridge)
        let brewPath = appUpdateController.brewAvailability.executablePath
            ?? AppUpdateCLIBridge.resolveBrewExecutable(customPath: configStore.config.appUpdate.customBrewPath)
        let commandArgs = package.brewUninstallArguments

        launchTask(slot: .brewUninstallInspect) { [weak self] in
            guard let self else { return }
            let prefix = brewPath.map { AppUpdateCLIBridge.resolveBrewPrefix(brewPath: $0) } ?? "/opt/homebrew"
            let paths = await Task.detached(priority: .userInitiated) {
                AppUpdateCLIBridge.resolveBrewInstallPaths(for: package, brewPrefix: prefix)
            }.value
            let bytes = await runner.measureBytes(paths)

            var dependents: [String] = []
            var depsCheckFailed = false
            if package.kind == .formula, let brewPath {
                do {
                    dependents = try await runner.inspectReverseDependents(
                        brewPath,
                        package.name,
                        CleanerTaskSlot.brewUninstallInspect.rawValue
                    )
                } catch is CancellationError {
                    self.tasks[.brewUninstallInspect] = nil
                    return
                } catch AppUpdateCLIError.cancelled {
                    self.tasks[.brewUninstallInspect] = nil
                    return
                } catch {
                    depsCheckFailed = true
                }
            }

            self.tasks[.brewUninstallInspect] = nil
            guard !Task.isCancelled, self.brewUninstallInspectToken == expectedToken else { return }
            let inspection = BrewUninstallInspection(
                packageID: package.id,
                installPaths: paths,
                estimatedBytes: bytes,
                reverseDependents: dependents,
                reverseDepsCheckFailed: depsCheckFailed,
                commandArguments: commandArgs
            )
            self.brewUninstallInspectionCache[package.id] = inspection
            self.brewUninstallInspection = inspection
            self.brewUninstallInspecting = false
        }
    }

    func requestUninstallBrewPackage(
        appUpdateController: AppUpdateController? = nil,
        configStore: ConfigStore? = nil
    ) {
        let appUpdateController = appUpdateController ?? .shared
        let configStore = configStore ?? .shared
        guard selectedBrewPackageForUninstall != nil, !brewUninstallCleaning else { return }
        if !pendingBrewUninstallConfirm {
            armConfirmation { [weak self] in self?.pendingBrewUninstallConfirm = true }
            return
        }
        confirmUninstallBrewPackage(appUpdateController: appUpdateController, configStore: configStore)
    }

    func confirmUninstallBrewPackage(
        appUpdateController: AppUpdateController? = nil,
        configStore: ConfigStore? = nil
    ) {
        let appUpdateController = appUpdateController ?? .shared
        let configStore = configStore ?? .shared
        guard let package = selectedBrewPackageForUninstall, !brewUninstallCleaning else { return }
        let brewPath = appUpdateController.brewAvailability.executablePath
            ?? AppUpdateCLIBridge.resolveBrewExecutable(customPath: configStore.config.appUpdate.customBrewPath)
        guard let brewPath else {
            showNotice(L("未检测到 Homebrew，无法执行卸载"))
            return
        }

        clearAllConfirmations()
        brewUninstallCleaning = true
        lastBrewUninstallReport = nil
        brewUninstallProgressText = package.displayName

        let args = package.brewUninstallArguments
        let estimatedBytes = brewUninstallInspection?.packageID == package.id
            ? max(0, brewUninstallInspection?.estimatedBytes ?? 0)
            : 0
        let runner = brewUninstallRunnerOverride ?? .live(bridge: appUpdateController.bridge)
        logStore.append("\n$ brew \(args.joined(separator: " "))\n")

        launchTask(slot: .brewUninstallClean) { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] line in
                Task { @MainActor [weak self] in
                    self?.logStore.append(line)
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        self?.brewUninstallProgressText = String(trimmed.prefix(120))
                    }
                }
            }

            do {
                let res = try await runner.executeUninstall(
                    brewPath,
                    args,
                    CleanerTaskSlot.brewUninstallClean.rawValue,
                    onLogLine
                )
                self.tasks[.brewUninstallClean] = nil
                guard !Task.isCancelled else {
                    self.brewUninstallCleaning = false
                    return
                }
                self.brewUninstallCleaning = false

                if res.exitCode == 0 {
                    let report = CleanerRunReport(
                        finishedAt: Date(),
                        freedBytes: estimatedBytes,
                        removedItems: 1,
                        skippedSystemCount: 0,
                        failedItems: [],
                        wasCancelled: false,
                        succeededIDs: [package.id],
                        deletionMode: .permanent
                    )
                    self.lastBrewUninstallReport = report
                    self.brewUninstallInspectionCache.removeValue(forKey: package.id)
                    self.selectedBrewPackageForUninstall = nil
                    self.brewUninstallInspection = nil
                    self.diskSummary = CleanerDiskSummary.current()

                    let summary = package.isAppMissing
                        ? L("移除 Brew 残留登记 %@", package.displayName)
                        : L("通过 Homebrew 卸载 %@", package.displayName)
                    configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                        id: UUID().uuidString,
                        date: report.finishedAt,
                        module: CleanerModule.uninstall.rawValue,
                        summary: summary,
                        removedItems: 1,
                        freedBytes: estimatedBytes,
                        failedCount: 0,
                        deletionMode: .permanent
                    ))
                    self.showNotice(
                        package.isAppMissing
                            ? L("已移除 %@ 的 Brew 残留登记", package.displayName)
                            : L("已通过 Homebrew 卸载 %@", package.displayName)
                    )
                    appUpdateController.removeInstalledBrewPackageLocally(id: package.id)
                    if self.brewUninstallRunnerOverride == nil && !appUpdateController.isBusy {
                        appUpdateController.refreshAll(configStore: configStore, syncBrewIndex: false)
                    }
                } else {
                    let detail = AppUpdateCLIBridge.lastMeaningfulStderrLine(res.stderr)
                    let reason = detail.isEmpty
                        ? L("操作失败（状态码 %ld）", Int(res.exitCode))
                        : detail
                    self.lastBrewUninstallReport = CleanerRunReport(
                        finishedAt: Date(),
                        freedBytes: 0,
                        removedItems: 0,
                        skippedSystemCount: 0,
                        failedItems: [reason],
                        wasCancelled: false,
                        succeededIDs: [],
                        deletionMode: .permanent
                    )
                    self.showNotice(L("卸载失败：%@", reason))
                }
            } catch is CancellationError {
                self.tasks[.brewUninstallClean] = nil
                self.brewUninstallCleaning = false
            } catch AppUpdateCLIError.cancelled {
                self.tasks[.brewUninstallClean] = nil
                self.brewUninstallCleaning = false
            } catch {
                self.tasks[.brewUninstallClean] = nil
                self.brewUninstallCleaning = false
                let reason = error.localizedDescription
                self.lastBrewUninstallReport = CleanerRunReport(
                    finishedAt: Date(),
                    freedBytes: 0,
                    removedItems: 0,
                    skippedSystemCount: 0,
                    failedItems: [reason],
                    wasCancelled: false,
                    succeededIDs: [],
                    deletionMode: .permanent
                )
                self.showNotice(L("卸载失败：%@", reason))
            }
        }
    }

    // MARK: - 旧安装包清理（installer）

    var filteredInstallerItems: [MoleInstallerItem] {
        let query = installerSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return installerItems }
        return installerItems.filter {
            $0.name.lowercased().contains(query)
                || $0.sourceLabel.lowercased().contains(query)
                || $0.path.lowercased().contains(query)
        }
    }

    var selectedInstallers: [MoleInstallerItem] {
        installerItems.filter { selectedInstallerIDs.contains($0.id) }
    }

    var selectedInstallerBytes: Int64 {
        selectedInstallers.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    func scanInstallers(switchSidebar: Bool = true) {
        guard !installerCleaning else { return }
        cancel(slot: .installer)
        clearAllConfirmations()
        if switchSidebar {
            sidebarSelection = .module(.installer)
        }
        installerToken &+= 1
        let expectedToken = installerToken
        installerScanning = true
        lastInstallerReport = nil
        if case .scanning = smartScanPhase {
            smartInstallerState = .scanning
        }
        let currentWhitelist = whitelist

        launchTask(slot: .installer) { [weak self] in
            guard let self else { return }

            // 1. 先用原生并行扫描（~15ms）瞬间展示 .dmg / .pkg / .iso / .xip
            let fastItems = await FastInstallerScanner.scan(whitelistPatterns: currentWhitelist)
            guard !Task.isCancelled, self.installerToken == expectedToken else {
                self.tasks[.installer] = nil
                return
            }
            if !fastItems.isEmpty {
                self.installerItems = fastItems
                self.selectedInstallerIDs = Set(fastItems.map(\.id))
                self.installerHasScanned = true
            }

            // 2. 若 Mole 已安装，后台用 `mo installer --dry-run` 补充检查安装包型 .zip 并合并
            guard case .available(let executablePath, _) = self.moleAvailability else {
                self.installerHasScanned = true
                self.installerScanning = false
                self.smartInstallerState = .done
                self.checkSmartScanCompletion()
                self.tasks[.installer] = nil
                return
            }

            self.logStore.append("\n$ mo installer --dry-run --debug\n")
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.logStore.append(chunk)
                }
            }
            do {
                let moleItems = try await self.moleBridge.runInstallerDryRun(
                    executablePath: executablePath,
                    taskKey: CleanerTaskSlot.installer.rawValue,
                    onLogLine: onLogLine
                )
                self.tasks[.installer] = nil
                guard !Task.isCancelled, self.installerToken == expectedToken else { return }

                let merged = Self.mergeInstallerItems(fast: fastItems, mole: moleItems)
                let existingIDs = Set(self.installerItems.map(\.id))
                self.installerItems = merged
                if !self.installerHasScanned {
                    self.selectedInstallerIDs = Set(merged.map(\.id))
                } else {
                    let newlyDiscovered = Set(merged.map(\.id)).subtracting(existingIDs)
                    self.selectedInstallerIDs.formUnion(newlyDiscovered)
                    self.selectedInstallerIDs.formIntersection(Set(merged.map(\.id)))
                }
                self.installerHasScanned = true
                self.installerScanning = false
                self.smartInstallerState = .done
                self.checkSmartScanCompletion()
            } catch {
                self.tasks[.installer] = nil
                guard !Task.isCancelled, self.installerToken == expectedToken else { return }
                self.installerHasScanned = true
                self.installerScanning = false
                if !fastItems.isEmpty {
                    self.smartInstallerState = .done
                } else {
                    self.smartInstallerState = .failed(error.localizedDescription)
                    self.showNotice(L("扫描旧安装包失败：%@", error.localizedDescription))
                }
                self.checkSmartScanCompletion()
            }
        }
    }

    private static func mergeInstallerItems(fast: [MoleInstallerItem], mole: [MoleInstallerItem]) -> [MoleInstallerItem] {
        var byPath: [String: MoleInstallerItem] = [:]
        for item in fast {
            byPath[item.path] = item
        }
        for item in mole {
            byPath[item.path] = item
        }
        return byPath.values.sorted { lhs, rhs in
            if lhs.estimatedBytes != rhs.estimatedBytes {
                return lhs.estimatedBytes > rhs.estimatedBytes
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func toggleInstallerItem(_ item: MoleInstallerItem) {
        guard !installerCleaning else { return }
        clearAllConfirmations()
        if selectedInstallerIDs.contains(item.id) {
            selectedInstallerIDs.remove(item.id)
        } else {
            selectedInstallerIDs.insert(item.id)
        }
    }

    func selectAllInstallers() {
        clearAllConfirmations()
        selectedInstallerIDs.formUnion(filteredInstallerItems.map(\.id))
    }

    func deselectAllInstallers() {
        clearAllConfirmations()
        selectedInstallerIDs.subtract(filteredInstallerItems.map(\.id))
    }

    func requestCleanInstallers(configStore: ConfigStore) {
        guard !selectedInstallers.isEmpty, !isInstallerBusy else { return }
        let mode = configStore.config.cleaner.deletionMode
        if needsExplicitConfirm(mode: mode, includesTrashItems: false), !pendingInstallerConfirm {
            armConfirmation { [weak self] in self?.pendingInstallerConfirm = true }
            return
        }
        confirmCleanInstallers(configStore: configStore)
    }

    func confirmCleanInstallers(configStore: ConfigStore) {
        let targets = selectedInstallers
        guard !targets.isEmpty, !isInstallerBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode
        installerCleaning = true

        let previewTargets = targets.map {
            MolePreviewItem(id: $0.id, section: "installer", title: $0.name, path: $0.path, sizeText: $0.sizeText, estimatedBytes: $0.estimatedBytes)
        }

        launchTask(slot: .installer) { [weak self] in
            guard let self else { return }
            let report = await Task.detached(priority: .userInitiated) {
                await MoleCLIBridge.removeSelectedItems(
                    previewTargets,
                    mode: mode,
                    policy: .explicitUserFile
                )
            }.value

            self.tasks[.installer] = nil
            self.installerCleaning = false
            self.lastInstallerReport = report
            self.installerItems.removeAll { report.succeededIDs.contains($0.id) }
            self.selectedInstallerIDs.subtract(report.succeededIDs)
            self.diskSummary = CleanerDiskSummary.current()

            if report.removedItems > 0 || report.freedBytes > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.installer.rawValue,
                    summary: L("清理旧安装包（%ld 个）", report.removedItems),
                    removedItems: report.removedItems,
                    freedBytes: report.freedBytes,
                    failedCount: report.failedItems.count,
                    deletionMode: mode
                ))
            }
        }
    }

    // MARK: - 项目构建产物（purge）

    var purgeTotalBytes: Int64 {
        purgeItems.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    var purgeEcosystemCounts: [(ecosystem: ProjectArtifactEcosystem, count: Int, bytes: Int64)] {
        var bucket: [ProjectArtifactEcosystem: (count: Int, bytes: Int64)] = [:]
        for item in purgeItems {
            let current = bucket[item.ecosystem] ?? (0, 0)
            bucket[item.ecosystem] = (current.count + 1, current.bytes + max(0, item.estimatedBytes))
        }
        return bucket.map { ($0.key, $0.value.count, $0.value.bytes) }
            .sorted { lhs, rhs in
                if lhs.bytes != rhs.bytes {
                    return lhs.bytes > rhs.bytes
                }
                return lhs.ecosystem.title < rhs.ecosystem.title
            }
    }

    var purgeStaleItemIDs: Set<String> {
        Set(purgeItems.compactMap { ($0.ageDays ?? 0) >= 7 ? $0.id : nil })
    }

    var purgeWorktreeItemIDs: Set<String> {
        Set(purgeItems.compactMap { $0.isWorktree ? $0.id : nil })
    }

    var filteredPurgeItems: [MolePurgeItem] {
        let query = purgeSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return purgeItems.filter { item in
            if let filter = purgeEcosystemFilter, item.ecosystem != filter {
                return false
            }
            if purgeOnlySelected && !selectedPurgeIDs.contains(item.id) {
                return false
            }
            if !query.isEmpty {
                let matches = item.projectName.lowercased().contains(query)
                    || item.artifactKind.lowercased().contains(query)
                    || item.displayPath.lowercased().contains(query)
                    || item.ecosystem.title.lowercased().contains(query)
                if !matches {
                    return false
                }
            }
            return true
        }
    }

    var selectedPurgeTargets: [MolePurgeItem] {
        purgeItems.filter { selectedPurgeIDs.contains($0.id) }
    }

    var selectedPurgeBytes: Int64 {
        selectedPurgeTargets.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    func loadPurgePaths() {
        purgePaths = purgePathsStore.load()
    }

    func addPurgePath(_ path: String) {
        do {
            purgePaths = try purgePathsStore.add(path)
            showNotice(L("已添加项目扫描目录"))
        } catch {
            showNotice(L("保存扫描目录失败：%@", error.localizedDescription))
        }
    }

    func removePurgePath(_ path: String) {
        do {
            purgePaths = try purgePathsStore.remove(path)
        } catch {
            showNotice(L("保存扫描目录失败：%@", error.localizedDescription))
        }
    }

    func resetPurgePathsToDefaults() {
        do {
            try purgePathsStore.save([])
            purgePaths = []
            showNotice(L("已恢复 Mole 默认项目扫描目录"))
        } catch {
            showNotice(L("保存扫描目录失败：%@", error.localizedDescription))
        }
    }

    func scanPurge(switchSidebar: Bool = true) {
        guard !purgeCleaning else { return }
        cancel(slot: .purge)
        clearAllConfirmations()
        loadPurgePaths()
        if switchSidebar {
            sidebarSelection = .module(.purge)
        }
        purgeToken &+= 1
        let expectedToken = purgeToken
        purgeScanning = true
        purgeProgressDetail = L("正在搜索项目目录与 Git Worktree…")
        purgeDiscoveredBytes = 0
        lastPurgeReport = nil

        let scanRoots = effectivePurgePathsDisplay
        let currentWhitelist = whitelist

        launchTask(slot: .purge) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int64) -> Void = { [weak self] detail, discovered in
                Task { @MainActor [weak self] in
                    guard let self, self.purgeScanning else { return }
                    if !detail.isEmpty {
                        self.purgeProgressDetail = detail
                    }
                    self.purgeDiscoveredBytes = discovered
                }
            }

            let items = await Task.detached(priority: .userInitiated) {
                await ProjectArtifactScanner.scan(
                    roots: scanRoots,
                    whitelistPatterns: currentWhitelist,
                    minBytes: 256 * 1024,
                    onProgress: progress
                )
            }.value

            self.tasks[.purge] = nil
            guard !Task.isCancelled, self.purgeToken == expectedToken else { return }

            let validIDs = Set(items.map(\.id))
            self.purgeItems = items
            self.selectedPurgeIDs.formIntersection(validIDs)
            if let filter = self.purgeEcosystemFilter, !items.contains(where: { $0.ecosystem == filter }) {
                self.purgeEcosystemFilter = nil
            }
            self.purgeDiscoveredBytes = items.reduce(0) { $0 + max(0, $1.estimatedBytes) }
            self.purgeHasScanned = true
            self.purgeScanning = false
            Log.cleaner.notice("cleaner.purge.scan finished items=\(items.count, privacy: .public) bytes=\(self.purgeDiscoveredBytes, privacy: .public)")
        }
    }

    func togglePurgeItem(_ item: MolePurgeItem) {
        guard !isPurgeBusy else { return }
        clearAllConfirmations()
        if selectedPurgeIDs.contains(item.id) {
            selectedPurgeIDs.remove(item.id)
        } else {
            selectedPurgeIDs.insert(item.id)
        }
    }

    func selectAllPurge() {
        clearAllConfirmations()
        selectedPurgeIDs.formUnion(filteredPurgeItems.map(\.id))
    }

    func deselectAllPurge() {
        clearAllConfirmations()
        selectedPurgeIDs.subtract(filteredPurgeItems.map(\.id))
    }

    func selectStalePurgeItems() {
        clearAllConfirmations()
        let stale = purgeStaleItemIDs
        if selectedPurgeIDs == stale {
            selectedPurgeIDs.removeAll()
        } else {
            selectedPurgeIDs = stale
        }
    }

    func selectWorktreePurgeItems() {
        clearAllConfirmations()
        let worktrees = purgeWorktreeItemIDs
        if selectedPurgeIDs == worktrees {
            selectedPurgeIDs.removeAll()
        } else {
            selectedPurgeIDs = worktrees
        }
    }

    func requestCleanPurge(configStore: ConfigStore) {
        guard !selectedPurgeTargets.isEmpty, !isPurgeBusy else { return }
        let mode = configStore.config.cleaner.deletionMode
        if needsExplicitConfirm(mode: mode, includesTrashItems: false), !pendingPurgeConfirm {
            armConfirmation { [weak self] in self?.pendingPurgeConfirm = true }
            return
        }
        confirmCleanPurge(configStore: configStore)
    }

    func confirmCleanPurge(configStore: ConfigStore) {
        let targets = selectedPurgeTargets
        guard !targets.isEmpty, !isPurgeBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode
        let previewTargets = targets.map {
            MolePreviewItem(id: $0.id, section: "purge", title: "\($0.projectName)/\($0.artifactKind)", path: $0.path, sizeText: $0.sizeText, estimatedBytes: $0.estimatedBytes)
        }

        purgeCleaning = true
        purgeCleanTarget = previewTargets.first?.title ?? ""
        purgeCleanCompleted = 0
        purgeCleanTotal = previewTargets.count
        purgeCleanFreedBytes = 0
        Log.cleaner.notice("cleaner.purge.clean started count=\(previewTargets.count, privacy: .public) mode=\(mode.rawValue, privacy: .public)")

        launchTask(slot: .purge) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int, Int, Int64) -> Void = { [weak self] target, completed, total, freed in
                Task { @MainActor [weak self] in
                    guard let self, self.purgeCleaning else { return }
                    self.purgeCleanTarget = target
                    self.purgeCleanCompleted = completed
                    self.purgeCleanTotal = total
                    self.purgeCleanFreedBytes = freed
                }
            }

            let report = await Task.detached(priority: .userInitiated) {
                await MoleCLIBridge.removeSelectedItems(previewTargets, mode: mode, onProgress: progress)
            }.value

            self.tasks[.purge] = nil
            self.purgeCleaning = false
            self.purgeCleanTarget = ""
            self.purgeCleanCompleted = 0
            self.purgeCleanTotal = 0
            self.purgeCleanFreedBytes = 0
            self.lastPurgeReport = report
            self.purgeItems.removeAll { report.succeededIDs.contains($0.id) }
            self.selectedPurgeIDs.subtract(report.succeededIDs)
            if let filter = self.purgeEcosystemFilter, !self.purgeItems.contains(where: { $0.ecosystem == filter }) {
                self.purgeEcosystemFilter = nil
            }
            self.diskSummary = CleanerDiskSummary.current()

            if report.removedItems > 0 || report.freedBytes > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.purge.rawValue,
                    summary: L("清理项目产物（%ld 项）", report.removedItems),
                    removedItems: report.removedItems,
                    freedBytes: report.freedBytes,
                    failedCount: report.failedItems.count,
                    deletionMode: mode
                ))
            }
            Log.cleaner.notice("cleaner.purge.clean finished freed=\(report.freedBytes, privacy: .public) removed=\(report.removedItems, privacy: .public)")
        }
    }

    // MARK: - 聊天软件清理（chat）

    var chatTotalBytes: Int64 {
        chatItems.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    var chatAppSummaries: [ChatAppSummary] {
        ChatAppCleanerScanner.summarizeByApp(chatItems, restrictedApps: chatRestrictedApps)
    }

    var filteredChatItems: [ChatCacheItem] {
        let query = chatSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return chatItems.filter { item in
            if let filter = chatAppFilter, item.app != filter {
                return false
            }
            if chatOnlySelected && !selectedChatItemIDs.contains(item.id) {
                return false
            }
            if !query.isEmpty {
                let matches = item.title.lowercased().contains(query)
                    || item.subtitle.lowercased().contains(query)
                    || item.displayPath.lowercased().contains(query)
                    || item.app.title.lowercased().contains(query)
                if !matches {
                    return false
                }
            }
            return true
        }
    }

    var selectedChatItems: [ChatCacheItem] {
        chatItems.filter { selectedChatItemIDs.contains($0.id) }
    }

    var selectedChatBytes: Int64 {
        selectedChatItems.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    var chatRecommendedIDs: Set<String> {
        Set(chatItems.compactMap { $0.recommendation == .recommended ? $0.id : nil })
    }

    var chatActivePreset: CleanerSelectionPreset? {
        guard !chatItems.isEmpty else { return nil }
        if selectedChatItemIDs.isEmpty { return CleanerSelectionPreset.none }
        let allIDs = Set(chatItems.map(\.id))
        if selectedChatItemIDs == allIDs { return .all }
        if selectedChatItemIDs == chatRecommendedIDs { return .recommended }
        return nil
    }

    func selectedChatCount(in summary: ChatAppSummary) -> Int {
        summary.items.filter { selectedChatItemIDs.contains($0.id) }.count
    }

    func isChatAppRunning(_ app: ChatAppKind) -> Bool {
        app.bundleIDs.contains { runningAppBundleIDs.contains($0) }
    }

    func quitChatApp(_ app: ChatAppKind) {
        let targets = Set(app.bundleIDs)
        for running in NSWorkspace.shared.runningApplications where !running.isTerminated {
            if let bid = running.bundleIdentifier?.lowercased(), targets.contains(bid) {
                running.terminate()
            }
        }
        showNotice(L("已向 %@ 发送退出请求", app.title))
    }

    func scanChatCaches(switchSidebar: Bool = true) {
        guard !isChatCleaning else { return }
        cancel(slot: .chat)
        clearAllConfirmations()
        if switchSidebar {
            sidebarSelection = .module(.chat)
        }
        chatToken &+= 1
        let expectedToken = chatToken
        chatProgressDetail = L("正在扫描微信、企微、QQ、钉钉、飞书缓存…")
        chatDiscoveredBytes = 0
        chatPhase = .scanning
        lastChatReport = nil
        let currentWhitelist = whitelist

        launchTask(slot: .chat) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int64) -> Void = { [weak self] detail, bytes in
                Task { @MainActor [weak self] in
                    guard let self, case .scanning = self.chatPhase else { return }
                    if !detail.isEmpty { self.chatProgressDetail = detail }
                    self.chatDiscoveredBytes = bytes
                }
            }

            let result = await Task.detached(priority: .userInitiated) {
                await ChatAppCleanerScanner.scan(
                    whitelistPatterns: currentWhitelist,
                    onProgress: progress
                )
            }.value

            self.tasks[.chat] = nil
            guard !Task.isCancelled, self.chatToken == expectedToken else { return }

            let previousAllIDs = Set(self.chatItems.map(\.id))
            let newAllIDs = Set(result.items.map(\.id))
            let recommended = Set(result.items.compactMap { $0.recommendation == .recommended ? $0.id : nil })

            self.chatItems = result.items
            self.chatRestrictedApps = result.restrictedApps
            if !self.chatHasScanned {
                self.selectedChatItemIDs = recommended
            } else {
                let kept = self.selectedChatItemIDs.intersection(newAllIDs)
                let addedRecommended = recommended.subtracting(previousAllIDs)
                self.selectedChatItemIDs = kept.union(addedRecommended)
            }
            if let filter = self.chatAppFilter,
               !result.items.contains(where: { $0.app == filter }) && !result.restrictedApps.contains(filter)
            {
                self.chatAppFilter = nil
            }
            self.chatDiscoveredBytes = result.items.reduce(0) { $0 + max(0, $1.estimatedBytes) }
            self.chatHasScanned = true
            self.chatPhase = .ready
            self.hasFullDiskAccess = Permissions.hasFullDiskAccess
            Log.cleaner.notice("cleaner.chat.scan finished items=\(result.items.count, privacy: .public) restricted=\(result.restrictedApps.count, privacy: .public)")
        }
    }

    func toggleChatItem(_ item: ChatCacheItem) {
        guard !isChatBusy else { return }
        clearAllConfirmations()
        if selectedChatItemIDs.contains(item.id) {
            selectedChatItemIDs.remove(item.id)
        } else {
            selectedChatItemIDs.insert(item.id)
        }
    }

    func toggleChatApp(_ summary: ChatAppSummary) {
        guard !isChatBusy else { return }
        clearAllConfirmations()
        let ids = Set(summary.items.map(\.id))
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: selectedChatItemIDs) {
            selectedChatItemIDs.subtract(ids)
        } else {
            selectedChatItemIDs.formUnion(ids)
        }
    }

    func applyChatPreset(_ preset: CleanerSelectionPreset) {
        guard !isChatBusy else { return }
        clearAllConfirmations()
        switch preset {
        case .recommended: selectedChatItemIDs = chatRecommendedIDs
        case .all: selectedChatItemIDs = Set(chatItems.map(\.id))
        case .none: selectedChatItemIDs.removeAll()
        }
    }

    func selectAllChatInCurrentFilter() {
        guard !isChatBusy else { return }
        clearAllConfirmations()
        selectedChatItemIDs.formUnion(filteredChatItems.map(\.id))
    }

    func deselectAllChatInCurrentFilter() {
        guard !isChatBusy else { return }
        clearAllConfirmations()
        selectedChatItemIDs.subtract(filteredChatItems.map(\.id))
    }

    func requestCleanChat(configStore: ConfigStore) {
        guard !selectedChatItems.isEmpty, !isChatBusy else { return }
        let mode = configStore.config.cleaner.deletionMode
        if needsExplicitConfirm(mode: mode, includesTrashItems: false), !pendingChatConfirm {
            armConfirmation { [weak self] in self?.pendingChatConfirm = true }
            return
        }
        confirmCleanChat(configStore: configStore)
    }

    func confirmCleanChat(configStore: ConfigStore) {
        let targets = selectedChatItems
        guard !targets.isEmpty, !isChatBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode
        let previewTargets = targets.map { $0.toPreviewItem() }

        chatPhase = .cleaning(
            currentTarget: targets.first?.title ?? "",
            completed: 0,
            total: previewTargets.count,
            freedBytes: 0
        )
        Log.cleaner.notice("cleaner.chat.clean started count=\(previewTargets.count, privacy: .public) mode=\(mode.rawValue, privacy: .public)")

        launchTask(slot: .chat) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int, Int, Int64) -> Void = { [weak self] target, completed, total, freed in
                Task { @MainActor [weak self] in
                    guard let self, case .cleaning = self.chatPhase else { return }
                    self.chatPhase = .cleaning(currentTarget: target, completed: completed, total: total, freedBytes: freed)
                }
            }

            let report = await Task.detached(priority: .userInitiated) {
                await MoleCLIBridge.removeSelectedItems(previewTargets, mode: mode, onProgress: progress)
            }.value

            self.tasks[.chat] = nil
            self.chatItems.removeAll { report.succeededIDs.contains($0.id) }
            self.selectedChatItemIDs.subtract(report.succeededIDs)
            self.pruneOverlappingModules(succeededIDs: report.succeededIDs, removedTargets: previewTargets)
            if let filter = self.chatAppFilter,
               !self.chatItems.contains(where: { $0.app == filter }) && !self.chatRestrictedApps.contains(filter)
            {
                self.chatAppFilter = nil
            }

            if report.removedItems > 0 || report.freedBytes > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.chat.rawValue,
                    summary: L("聊天缓存清理（%ld 项）", report.removedItems),
                    removedItems: report.removedItems,
                    freedBytes: report.freedBytes,
                    failedCount: report.failedItems.count,
                    deletionMode: mode
                ))
            }

            self.diskSummary = CleanerDiskSummary.current()
            self.lastChatReport = report
            self.chatPhase = .completed(report)
            Log.cleaner.notice("cleaner.chat.clean finished freed=\(report.freedBytes, privacy: .public)")
        }
    }

    func returnToChatList() {
        sidebarSelection = .module(.chat)
        chatPhase = chatHasScanned ? .ready : .idle
    }

    // MARK: - 大文件定位（largeFiles）

    var largeFilesTotalBytes: Int64 {
        largeFileItems.reduce(0) { $0 + max(0, $1.sizeBytes) }
    }

    var largeFileCategoryCounts: [(category: LargeFileCategory, count: Int, bytes: Int64)] {
        var counts: [LargeFileCategory: (Int, Int64)] = [:]
        for item in largeFileItems {
            let cur = counts[item.category] ?? (0, 0)
            counts[item.category] = (cur.0 + 1, cur.1 + item.sizeBytes)
        }
        return LargeFileCategory.allCases.compactMap { cat in
            if cat == .all {
                return (cat, largeFileItems.count, largeFilesTotalBytes)
            }
            guard let entry = counts[cat], entry.0 > 0 else { return nil }
            return (cat, entry.0, entry.1)
        }
    }

    var filteredLargeFileItems: [LargeFileItem] {
        let query = largeFileSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = largeFileItems.filter { item in
            if largeFileCategoryFilter != .all && item.category != largeFileCategoryFilter {
                return false
            }
            if largeFileOnlySelected && !selectedLargeFileIDs.contains(item.id) {
                return false
            }
            if !query.isEmpty {
                let matches = item.name.lowercased().contains(query) || item.displayPath.lowercased().contains(query)
                if !matches { return false }
            }
            return true
        }

        switch largeFileSortOrder {
        case .sizeDesc:
            return filtered.sorted { lhs, rhs in
                if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        case .oldestFirst:
            return filtered.sorted { lhs, rhs in
                let lDate = lhs.modifiedAt ?? Date.distantFuture
                let rDate = rhs.modifiedAt ?? Date.distantFuture
                if lDate != rDate { return lDate < rDate }
                return lhs.sizeBytes > rhs.sizeBytes
            }
        }
    }

    var selectedLargeFiles: [LargeFileItem] {
        largeFileItems.filter { selectedLargeFileIDs.contains($0.id) }
    }

    var selectedLargeFilesBytes: Int64 {
        selectedLargeFiles.reduce(0) { $0 + max(0, $1.sizeBytes) }
    }

    func setLargeFileThreshold(_ threshold: LargeFileSizeThreshold) {
        guard threshold != largeFileThreshold, !isLargeFilesCleaning else { return }
        largeFileThreshold = threshold
        scanLargeFiles(switchSidebar: false)
    }

    func scanLargeFiles(switchSidebar: Bool = true) {
        guard !isLargeFilesCleaning else { return }
        cancel(slot: .largeFiles)
        clearAllConfirmations()
        if switchSidebar {
            sidebarSelection = .module(.largeFiles)
        }
        largeFilesToken &+= 1
        let expectedToken = largeFilesToken
        largeFileProgressDetail = L("正在扫描大文件…")
        largeFileDiscoveredBytes = 0
        largeFilesPhase = .scanning
        lastLargeFilesReport = nil

        let thresholdBytes = largeFileThreshold.bytes
        let currentWhitelist = whitelist

        launchTask(slot: .largeFiles) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int64) -> Void = { [weak self] detail, bytes in
                Task { @MainActor [weak self] in
                    guard let self, case .scanning = self.largeFilesPhase else { return }
                    if !detail.isEmpty { self.largeFileProgressDetail = detail }
                    self.largeFileDiscoveredBytes = bytes
                }
            }

            let items = await Task.detached(priority: .userInitiated) {
                await LargeFileScanner.scan(
                    thresholdBytes: thresholdBytes,
                    whitelistPatterns: currentWhitelist,
                    onProgress: progress
                )
            }.value

            self.tasks[.largeFiles] = nil
            guard !Task.isCancelled, self.largeFilesToken == expectedToken else { return }

            let validIDs = Set(items.map(\.id))
            self.largeFileItems = items
            self.selectedLargeFileIDs.formIntersection(validIDs)
            if self.largeFileCategoryFilter != .all && !items.contains(where: { $0.category == self.largeFileCategoryFilter }) {
                self.largeFileCategoryFilter = .all
            }
            self.largeFileDiscoveredBytes = items.reduce(0) { $0 + $1.sizeBytes }
            self.largeFilesHasScanned = true
            self.largeFilesPhase = .ready
            Log.cleaner.notice("cleaner.largeFiles.scan finished items=\(items.count, privacy: .public)")
        }
    }

    func toggleLargeFile(_ item: LargeFileItem) {
        guard !isLargeFilesBusy else { return }
        clearAllConfirmations()
        if selectedLargeFileIDs.contains(item.id) {
            selectedLargeFileIDs.remove(item.id)
        } else {
            selectedLargeFileIDs.insert(item.id)
        }
    }

    func selectAllLargeFiles() {
        guard !isLargeFilesBusy else { return }
        clearAllConfirmations()
        selectedLargeFileIDs.formUnion(filteredLargeFileItems.map(\.id))
    }

    func deselectAllLargeFiles() {
        guard !isLargeFilesBusy else { return }
        clearAllConfirmations()
        selectedLargeFileIDs.subtract(filteredLargeFileItems.map(\.id))
    }

    func requestCleanLargeFiles(configStore: ConfigStore) {
        guard !selectedLargeFiles.isEmpty, !isLargeFilesBusy else { return }
        let mode = configStore.config.cleaner.deletionMode
        if needsExplicitConfirm(mode: mode, includesTrashItems: false), !pendingLargeFilesConfirm {
            armConfirmation { [weak self] in self?.pendingLargeFilesConfirm = true }
            return
        }
        confirmCleanLargeFiles(configStore: configStore)
    }

    func confirmCleanLargeFiles(configStore: ConfigStore) {
        let targets = selectedLargeFiles
        guard !targets.isEmpty, !isLargeFilesBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode
        let previewTargets = targets.map { $0.toPreviewItem() }

        largeFilesPhase = .cleaning(
            currentTarget: targets.first?.name ?? "",
            completed: 0,
            total: previewTargets.count,
            freedBytes: 0
        )

        launchTask(slot: .largeFiles) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int, Int, Int64) -> Void = { [weak self] target, completed, total, freed in
                Task { @MainActor [weak self] in
                    guard let self, case .cleaning = self.largeFilesPhase else { return }
                    self.largeFilesPhase = .cleaning(currentTarget: target, completed: completed, total: total, freedBytes: freed)
                }
            }

            let report = await Task.detached(priority: .userInitiated) {
                await MoleCLIBridge.removeSelectedItems(
                    previewTargets,
                    mode: mode,
                    policy: .explicitUserFile,
                    onProgress: progress
                )
            }.value

            self.tasks[.largeFiles] = nil
            self.largeFileItems.removeAll { report.succeededIDs.contains($0.id) }
            self.selectedLargeFileIDs.subtract(report.succeededIDs)
            if self.largeFileCategoryFilter != .all && !self.largeFileItems.contains(where: { $0.category == self.largeFileCategoryFilter }) {
                self.largeFileCategoryFilter = .all
            }

            if report.removedItems > 0 || report.freedBytes > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.largeFiles.rawValue,
                    summary: L("大文件清理（%ld 个）", report.removedItems),
                    removedItems: report.removedItems,
                    freedBytes: report.freedBytes,
                    failedCount: report.failedItems.count,
                    deletionMode: mode
                ))
            }

            self.diskSummary = CleanerDiskSummary.current()
            self.lastLargeFilesReport = report
            self.largeFilesPhase = .completed(report)
        }
    }

    func returnToLargeFilesList() {
        sidebarSelection = .module(.largeFiles)
        largeFilesPhase = largeFilesHasScanned ? .ready : .idle
    }

    // MARK: - 已合并 Git Worktree（worktree）

    var worktreeTotalBytes: Int64 {
        worktreeItems.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    var worktreeSafeItemIDs: Set<String> {
        Set(worktreeItems.compactMap { $0.isSafeToRemove ? $0.id : nil })
    }

    var worktreeSafeTotalBytes: Int64 {
        worktreeItems.reduce(0) { $0 + ($1.isSafeToRemove ? max(0, $1.estimatedBytes) : 0) }
    }

    var filteredWorktreeItems: [GitWorktreeItem] {
        let query = worktreeSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return worktreeItems }
        return worktreeItems.filter {
            $0.repoName.lowercased().contains(query)
                || $0.worktreeName.lowercased().contains(query)
                || $0.branchName.lowercased().contains(query)
                || $0.displayPath.lowercased().contains(query)
        }
    }

    var selectedWorktreeTargets: [GitWorktreeItem] {
        worktreeItems.filter { selectedWorktreeIDs.contains($0.id) }
    }

    var selectedWorktreeBytes: Int64 {
        selectedWorktreeTargets.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    func scanWorktrees() {
        guard !worktreeCleaning else { return }
        cancel(slot: .worktree)
        clearAllConfirmations()
        loadPurgePaths()
        worktreeToken &+= 1
        let expectedToken = worktreeToken
        worktreeScanning = true
        worktreeProgressDetail = L("正在检查 Git 仓库与 Worktree 合并状态…")
        worktreeDiscoveredBytes = 0
        lastWorktreeReport = nil

        let scanRoots = effectivePurgePathsDisplay
        let currentWhitelist = whitelist

        launchTask(slot: .worktree) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int64) -> Void = { [weak self] detail, bytes in
                Task { @MainActor [weak self] in
                    guard let self, self.worktreeScanning else { return }
                    if !detail.isEmpty { self.worktreeProgressDetail = detail }
                    self.worktreeDiscoveredBytes = bytes
                }
            }

            let items = await Task.detached(priority: .userInitiated) {
                await GitWorktreeScanner.scan(
                    roots: scanRoots,
                    whitelistPatterns: currentWhitelist,
                    onProgress: progress
                )
            }.value

            self.tasks[.worktree] = nil
            guard !Task.isCancelled, self.worktreeToken == expectedToken else { return }

            let validIDs = Set(items.map(\.id))
            self.worktreeItems = items
            self.selectedWorktreeIDs.formIntersection(validIDs)
            self.worktreeDiscoveredBytes = items.reduce(0) { $0 + max(0, $1.estimatedBytes) }
            self.worktreeHasScanned = true
            self.worktreeScanning = false
        }
    }

    func toggleWorktreeItem(_ item: GitWorktreeItem) {
        guard !isWorktreeBusy else { return }
        clearAllConfirmations()
        if selectedWorktreeIDs.contains(item.id) {
            selectedWorktreeIDs.remove(item.id)
        } else {
            selectedWorktreeIDs.insert(item.id)
        }
    }

    func selectSafeWorktrees() {
        guard !isWorktreeBusy else { return }
        clearAllConfirmations()
        let safe = worktreeSafeItemIDs
        if selectedWorktreeIDs == safe {
            selectedWorktreeIDs.removeAll()
        } else {
            selectedWorktreeIDs = safe
        }
    }

    func selectAllWorktrees() {
        guard !isWorktreeBusy else { return }
        clearAllConfirmations()
        selectedWorktreeIDs.formUnion(filteredWorktreeItems.map(\.id))
    }

    func deselectAllWorktrees() {
        guard !isWorktreeBusy else { return }
        clearAllConfirmations()
        selectedWorktreeIDs.subtract(filteredWorktreeItems.map(\.id))
    }

    func requestCleanWorktrees(configStore: ConfigStore) {
        guard !selectedWorktreeTargets.isEmpty, !isWorktreeBusy else { return }
        let mode = configStore.config.cleaner.deletionMode
        let includesRisky = selectedWorktreeTargets.contains { !$0.isSafeToRemove }
        if (includesRisky || needsExplicitConfirm(mode: mode, includesTrashItems: false)), !pendingWorktreeConfirm {
            armConfirmation { [weak self] in self?.pendingWorktreeConfirm = true }
            return
        }
        confirmCleanWorktrees(configStore: configStore)
    }

    func confirmCleanWorktrees(configStore: ConfigStore) {
        let targets = selectedWorktreeTargets
        guard !targets.isEmpty, !isWorktreeBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode
        let previewTargets = targets.map { $0.toPreviewItem() }

        worktreeCleaning = true
        worktreeCleanTarget = previewTargets.first?.title ?? ""
        worktreeCleanCompleted = 0
        worktreeCleanTotal = previewTargets.count
        worktreeCleanFreedBytes = 0

        launchTask(slot: .worktree) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int, Int, Int64) -> Void = { [weak self] target, completed, total, freed in
                Task { @MainActor [weak self] in
                    guard let self, self.worktreeCleaning else { return }
                    self.worktreeCleanTarget = target
                    self.worktreeCleanCompleted = completed
                    self.worktreeCleanTotal = total
                    self.worktreeCleanFreedBytes = freed
                }
            }

            let report = await Task.detached(priority: .userInitiated) {
                let res = await MoleCLIBridge.removeSelectedItems(previewTargets, mode: mode, onProgress: progress)
                let touchedRepos = Set(targets.filter { res.succeededIDs.contains($0.id) }.map(\.repoPath))
                if !touchedRepos.isEmpty {
                    await GitWorktreeScanner.pruneWorktrees(in: touchedRepos)
                }
                return res
            }.value

            self.tasks[.worktree] = nil
            self.worktreeCleaning = false
            self.worktreeCleanTarget = ""
            self.worktreeCleanCompleted = 0
            self.worktreeCleanTotal = 0
            self.worktreeCleanFreedBytes = 0
            self.lastWorktreeReport = report
            self.worktreeItems.removeAll { report.succeededIDs.contains($0.id) }
            self.selectedWorktreeIDs.subtract(report.succeededIDs)
            self.pruneOverlappingModules(succeededIDs: report.succeededIDs, removedTargets: previewTargets)
            self.diskSummary = CleanerDiskSummary.current()

            if report.removedItems > 0 || report.freedBytes > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.purge.rawValue,
                    summary: L("清理 Git Worktree（%ld 个）", report.removedItems),
                    removedItems: report.removedItems,
                    freedBytes: report.freedBytes,
                    failedCount: report.failedItems.count,
                    deletionMode: mode
                ))
            }
        }
    }

    // MARK: - 已卸载软件残留（leftover）

    var leftoverTotalBytes: Int64 {
        leftoverGroups.reduce(0) { $0 + max(0, $1.totalBytes) }
    }

    var filteredLeftoverGroups: [AppLeftoverGroup] {
        let query = leftoverSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return leftoverGroups }
        return leftoverGroups.filter { group in
            group.displayName.lowercased().contains(query)
                || group.items.contains {
                    $0.title.lowercased().contains(query) || $0.displayPath.lowercased().contains(query)
                }
        }
    }

    var selectedLeftoverGroup: AppLeftoverGroup? {
        if let id = selectedLeftoverGroupID,
           let match = filteredLeftoverGroups.first(where: { $0.id == id })
        {
            return match
        }
        return filteredLeftoverGroups.first
    }

    var selectedLeftoverTargets: [AppLeftoverItem] {
        leftoverGroups.flatMap(\.items).filter { selectedLeftoverIDs.contains($0.id) }
    }

    var selectedLeftoverBytes: Int64 {
        selectedLeftoverTargets.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    func selectedLeftoverCount(in group: AppLeftoverGroup) -> Int {
        group.items.filter { selectedLeftoverIDs.contains($0.id) }.count
    }

    func scanLeftovers() {
        guard !leftoverCleaning else { return }
        cancel(slot: .leftover)
        clearAllConfirmations()
        leftoverToken &+= 1
        let expectedToken = leftoverToken
        leftoverScanning = true
        leftoverProgressDetail = L("正在比对已安装应用与系统目录…")
        leftoverDiscoveredBytes = 0
        lastLeftoverReport = nil
        let currentWhitelist = whitelist

        launchTask(slot: .leftover) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int64) -> Void = { [weak self] detail, bytes in
                Task { @MainActor [weak self] in
                    guard let self, self.leftoverScanning else { return }
                    if !detail.isEmpty { self.leftoverProgressDetail = detail }
                    self.leftoverDiscoveredBytes = bytes
                }
            }

            let groups = await Task.detached(priority: .userInitiated) {
                await AppLeftoverScanner.scan(
                    whitelistPatterns: currentWhitelist,
                    onProgress: progress
                )
            }.value

            self.tasks[.leftover] = nil
            guard !Task.isCancelled, self.leftoverToken == expectedToken else { return }

            let validIDs = Set(groups.flatMap(\.items).map(\.id))
            self.leftoverGroups = groups
            self.selectedLeftoverIDs.formIntersection(validIDs)
            if let currentID = self.selectedLeftoverGroupID,
               !groups.contains(where: { $0.id == currentID })
            {
                self.selectedLeftoverGroupID = groups.first?.id
            } else if self.selectedLeftoverGroupID == nil {
                self.selectedLeftoverGroupID = groups.first?.id
            }
            self.leftoverDiscoveredBytes = groups.reduce(0) { $0 + max(0, $1.totalBytes) }
            self.leftoverHasScanned = true
            self.leftoverScanning = false
        }
    }

    func toggleLeftoverItem(_ item: AppLeftoverItem) {
        guard !isLeftoverBusy else { return }
        clearAllConfirmations()
        if selectedLeftoverIDs.contains(item.id) {
            selectedLeftoverIDs.remove(item.id)
        } else {
            selectedLeftoverIDs.insert(item.id)
        }
    }

    func toggleLeftoverGroup(_ group: AppLeftoverGroup) {
        guard !isLeftoverBusy else { return }
        clearAllConfirmations()
        let ids = Set(group.items.map(\.id))
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: selectedLeftoverIDs) {
            selectedLeftoverIDs.subtract(ids)
        } else {
            selectedLeftoverIDs.formUnion(ids)
        }
    }

    func selectAllLeftovers() {
        guard !isLeftoverBusy else { return }
        clearAllConfirmations()
        selectedLeftoverIDs.formUnion(filteredLeftoverGroups.flatMap(\.items).map(\.id))
    }

    func deselectAllLeftovers() {
        guard !isLeftoverBusy else { return }
        clearAllConfirmations()
        selectedLeftoverIDs.subtract(filteredLeftoverGroups.flatMap(\.items).map(\.id))
    }

    func requestCleanLeftovers(configStore: ConfigStore) {
        guard !selectedLeftoverTargets.isEmpty, !isLeftoverBusy else { return }
        let mode = configStore.config.cleaner.deletionMode
        if needsExplicitConfirm(mode: mode, includesTrashItems: false), !pendingLeftoverConfirm {
            armConfirmation { [weak self] in self?.pendingLeftoverConfirm = true }
            return
        }
        confirmCleanLeftovers(configStore: configStore)
    }

    func confirmCleanLeftovers(configStore: ConfigStore) {
        let targets = selectedLeftoverTargets
        guard !targets.isEmpty, !isLeftoverBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode
        let previewTargets = targets.map { $0.toPreviewItem() }

        leftoverCleaning = true
        leftoverCleanTarget = previewTargets.first?.title ?? ""
        leftoverCleanCompleted = 0
        leftoverCleanTotal = previewTargets.count
        leftoverCleanFreedBytes = 0

        launchTask(slot: .leftover) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int, Int, Int64) -> Void = { [weak self] target, completed, total, freed in
                Task { @MainActor [weak self] in
                    guard let self, self.leftoverCleaning else { return }
                    self.leftoverCleanTarget = target
                    self.leftoverCleanCompleted = completed
                    self.leftoverCleanTotal = total
                    self.leftoverCleanFreedBytes = freed
                }
            }

            let report = await Task.detached(priority: .userInitiated) {
                await MoleCLIBridge.removeSelectedItems(
                    previewTargets,
                    mode: mode,
                    policy: .uninstallOrLeftover,
                    onProgress: progress
                )
            }.value

            self.tasks[.leftover] = nil
            self.leftoverCleaning = false
            self.leftoverCleanTarget = ""
            self.leftoverCleanCompleted = 0
            self.leftoverCleanTotal = 0
            self.leftoverCleanFreedBytes = 0
            self.lastLeftoverReport = report
            self.pruneLeftovers(matching: { report.succeededIDs.contains($0.id) })
            self.selectedLeftoverIDs.subtract(report.succeededIDs)
            self.diskSummary = CleanerDiskSummary.current()

            if report.removedItems > 0 || report.freedBytes > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.uninstall.rawValue,
                    summary: L("清理卸载残留（%ld 项）", report.removedItems),
                    removedItems: report.removedItems,
                    freedBytes: report.freedBytes,
                    failedCount: report.failedItems.count,
                    deletionMode: mode
                ))
            }
        }
    }

    private func pruneLeftovers(matching shouldRemove: (AppLeftoverItem) -> Bool) {
        guard !leftoverGroups.isEmpty else { return }
        var rebuilt: [AppLeftoverGroup] = []
        var removedIDs: Set<String> = []
        for group in leftoverGroups {
            var remainingItems: [AppLeftoverItem] = []
            for item in group.items {
                if shouldRemove(item) {
                    removedIDs.insert(item.id)
                } else {
                    remainingItems.append(item)
                }
            }
            if !remainingItems.isEmpty {
                let newTotal = remainingItems.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
                rebuilt.append(AppLeftoverGroup(
                    id: group.id,
                    displayName: group.displayName,
                    items: remainingItems,
                    totalBytes: newTotal
                ))
            }
        }
        leftoverGroups = rebuilt
        selectedLeftoverIDs.subtract(removedIDs)
        if let cur = selectedLeftoverGroupID, !rebuilt.contains(where: { $0.id == cur }) {
            selectedLeftoverGroupID = rebuilt.first?.id
        }
    }

    // MARK: - 空间透镜（analyze）

    func runAnalyzeOverview(bypassCache: Bool = false) {
        runAnalyze(path: nil, bypassCache: bypassCache)
    }

    func runAnalyze(path: String?, bypassCache: Bool = false) {
        guard case .available(let executablePath, _) = moleAvailability else { return }
        clearAllConfirmations()

        let cacheKey = path.map { CleanerByteCalculator.standardizedPath($0) } ?? "__overview__"
        if !bypassCache, let cached = analyzeCache[cacheKey] {
            cancel(slot: .analyze)
            analyzeScanning = false
            analyzeError = nil
            applyAnalyzeResult(cached, requestedPath: path)
            return
        }

        cancel(slot: .analyze)
        analyzeToken &+= 1
        let expectedToken = analyzeToken
        analyzeScanning = true
        analyzeError = nil

        launchTask(slot: .analyze) { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.moleBridge.runAnalyze(
                    executablePath: executablePath,
                    targetPath: path,
                    taskKey: CleanerTaskSlot.analyze.rawValue
                )
                self.tasks[.analyze] = nil
                guard !Task.isCancelled, self.analyzeToken == expectedToken else { return }
                self.analyzeCache[cacheKey] = result
                self.analyzeScanning = false
                self.applyAnalyzeResult(result, requestedPath: path)
            } catch {
                self.tasks[.analyze] = nil
                guard !Task.isCancelled, self.analyzeToken == expectedToken else { return }
                self.analyzeScanning = false
                self.analyzeError = error.localizedDescription
            }
        }
    }

    private func applyAnalyzeResult(_ result: MoleAnalyzeResult, requestedPath: String?) {
        analyzeResult = result
        if result.overview || requestedPath == nil {
            analyzeBreadcrumbs = []
        } else {
            let std = CleanerByteCalculator.standardizedPath(result.path)
            if let idx = analyzeBreadcrumbs.firstIndex(of: std) {
                analyzeBreadcrumbs = Array(analyzeBreadcrumbs.prefix(idx + 1))
            } else if let last = analyzeBreadcrumbs.last, std.hasPrefix(last + "/") {
                analyzeBreadcrumbs.append(std)
            } else {
                analyzeBreadcrumbs = [std]
            }
        }
    }

    func navigateAnalyzeBreadcrumb(index: Int) {
        guard index >= 0, index < analyzeBreadcrumbs.count else { return }
        let target = analyzeBreadcrumbs[index]
        analyzeBreadcrumbs = Array(analyzeBreadcrumbs.prefix(index + 1))
        runAnalyze(path: target)
    }

    func navigateAnalyzeUp() {
        if analyzeBreadcrumbs.count <= 1 {
            runAnalyzeOverview()
        } else {
            navigateAnalyzeBreadcrumb(index: analyzeBreadcrumbs.count - 2)
        }
    }

    func requestTrashAnalyzeEntry(_ entry: MoleAnalyzeEntry, configStore: ConfigStore) {
        let mode = configStore.config.cleaner.deletionMode
        if needsExplicitConfirm(mode: mode, includesTrashItems: false), pendingAnalyzeTrashPath != entry.path {
            armConfirmation { [weak self] in self?.pendingAnalyzeTrashPath = entry.path }
            return
        }
        confirmTrashAnalyzeEntry(entry, configStore: configStore)
    }

    func confirmTrashAnalyzeEntry(_ entry: MoleAnalyzeEntry, configStore: ConfigStore) {
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode
        let item = MolePreviewItem(
            id: entry.path,
            section: "analyze",
            title: entry.name,
            path: entry.path,
            sizeText: CleanerByteFormatter.format(entry.size),
            estimatedBytes: entry.size
        )

        Task { [weak self] in
            guard let self else { return }
            let report = await Task.detached(priority: .userInitiated) {
                await MoleCLIBridge.removeSelectedItems([item], mode: mode)
            }.value

            self.diskSummary = CleanerDiskSummary.current()
            if report.succeededIDs.contains(entry.path) {
                self.analyzeCache.removeValue(forKey: "__overview__")
                self.analyzeCache.removeValue(forKey: CleanerByteCalculator.standardizedPath(entry.path))
                if let current = self.analyzeResult {
                    let currentKey = current.overview ? "__overview__" : CleanerByteCalculator.standardizedPath(current.path)
                    let remaining = current.entries.filter { $0.path != entry.path }
                    let newTotal = current.totalSize.map { max(0, $0 - max(0, entry.size)) }
                    let updated = MoleAnalyzeResult(
                        scanStatus: current.scanStatus,
                        path: current.path,
                        overview: current.overview,
                        entries: remaining,
                        totalSize: newTotal,
                        totalFiles: current.totalFiles,
                        durationMs: current.durationMs
                    )
                    self.analyzeResult = updated
                    self.analyzeCache[currentKey] = updated
                }
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.analyze.rawValue,
                    summary: L("磁盘分析移除 %@", entry.name),
                    removedItems: 1,
                    freedBytes: report.freedBytes,
                    failedCount: 0,
                    deletionMode: mode
                ))
                self.showNotice(L("已移除 %@（%@）", entry.name, CleanerByteFormatter.format(report.freedBytes)))
            } else {
                let reason = report.failedItems.first ?? L("受保护或无权限路径，已跳过")
                self.showNotice(reason)
            }
        }
    }

    // MARK: - 系统维护优化与 Siri 控制中心（原生 Swift，无需 Mole）

    func scanOptimize(switchSidebar: Bool = true) {
        guard !optimizeRunning else { return }
        cancel(slot: .optimize)
        clearAllConfirmations()
        if switchSidebar {
            sidebarSelection = .module(.optimize)
        }
        optimizeScanning = true
        optimizeFinishedMessage = nil
        systemMaintenanceScanStep = L("SIP 与 Siri")
        if case .scanning = smartScanPhase {
            smartOptimizeState = .scanning
        }
        logStore.append("\n$ [native maintenance checkup]\n")

        let voiceConfig = ConfigStore.shared.config.voiceInput
        let service = maintenanceService

        launchTask(slot: .optimize) { [weak self] in
            guard let self else { return }
            let snapshot = await service.performFullCheckup(
                voiceInputConfig: voiceConfig,
                onStep: { [weak self] step in
                    Task { @MainActor [weak self] in
                        self?.systemMaintenanceScanStep = step
                    }
                }
            )
            self.tasks[.optimize] = nil
            guard !Task.isCancelled else { return }
            self.systemMaintenanceSnapshot = snapshot
            self.optimizePreview = Self.synthesizeOptimizePreview(from: snapshot)
            self.systemMaintenanceScanStep = ""
            self.optimizeScanning = false
            self.smartOptimizeState = .done
            self.checkSmartScanCompletion()
            self.logStore.append(
                "[native checkup] sip=\(snapshot.siri.sipEnabled) siriProcs=\(snapshot.siri.processes.count) "
                + "siriCache=\(snapshot.siri.userCacheTotalBytes) models=\(snapshot.siri.systemModels.count) "
                + "snapshots=\(snapshot.caches.timeMachineSnapshots.count) agents=\(snapshot.launchAgents.count) "
                + "orphans=\(snapshot.orphanLaunchAgentCount)\n"
            )
        }
    }

    private static func synthesizeOptimizePreview(from snapshot: SystemMaintenanceSnapshot) -> MoleOptimizePreview {
        let summary = L("纯原生体检（无需 Mole）：Siri 常驻 %@ · %ld 项免密修复 · %ld 个孤儿启动项。", CleanerByteFormatter.format(snapshot.siri.totalProcessRSSBytes), snapshot.passwordlessAvailableCount, snapshot.orphanLaunchAgentCount)
        let sections = [
            MoleOptimizeSection(
                title: L("免密即时维护（4 项）"),
                items: MaintenanceTaskID.passwordlessTasks.map(\.title)
            ),
            MoleOptimizeSection(
                title: L("按需提权维护（5 项）"),
                items: MaintenanceTaskID.elevatedTasks.map(\.title)
            ),
        ]
        return MoleOptimizePreview(
            systemSummary: summary,
            diagnosisLines: [],
            sections: sections,
            rawOutput: summary
        )
    }

    func requestRunOptimize(configStore: ConfigStore) {
        confirmRunOptimize(configStore: configStore)
    }

    func confirmRunOptimize(configStore: ConfigStore) {
        guard !optimizeRunning, !optimizeScanning else { return }
        guard let snapshot = systemMaintenanceSnapshot else {
            scanOptimize(switchSidebar: false)
            return
        }
        let plan = SystemMaintenanceBatchPlan.presetSelection(for: .dailyNoPassword, snapshot: snapshot)
        runSystemMaintenanceBatch(plan: plan, configStore: configStore)
    }

    func runSystemMaintenanceBatch(
        plan: SystemMaintenanceBatchPlan,
        configStore: ConfigStore
    ) {
        guard let snapshot = systemMaintenanceSnapshot, !optimizeRunning, !optimizeScanning else { return }
        let total = plan.selectedCount(snapshot: snapshot)
        guard total > 0 else { return }

        clearAllConfirmations()
        optimizeRunning = true
        optimizeProgressDetail = ""
        optimizeFinishedMessage = nil
        systemMaintenanceCompletedSteps = 0
        systemMaintenanceTotalSteps = total
        systemMaintenanceTaskStatuses.removeAll()
        systemMaintenanceTaskMessages.removeAll()

        for id in plan.selectedCacheIDs {
            systemMaintenanceTaskStatuses[id.rawValue] = .pending
        }
        if plan.includeAerialWallpaper {
            systemMaintenanceTaskStatuses["asset.aerialWallpaper"] = .pending
        }
        if plan.includeSiriSilence {
            systemMaintenanceTaskStatuses["siri.silence"] = .pending
        }
        if plan.includeSiriUserCache {
            systemMaintenanceTaskStatuses["siri.userCache"] = .pending
        }
        if plan.includeSiriProcessTrim {
            systemMaintenanceTaskStatuses["siri.processTrim"] = .pending
        }
        if !plan.selectedSystemModelIDs.isEmpty {
            systemMaintenanceTaskStatuses["siri.systemModels"] = .pending
        }

        let service = maintenanceService
        let voiceConfig = configStore.config.voiceInput
        let beforeProcs = snapshot.siri.processes
        let beforeRSS = snapshot.siri.totalProcessRSSBytes

        launchTask(slot: .optimize) { [weak self] in
            guard let self else { return }
            let report = await service.executeBatch(
                plan: plan,
                snapshot: snapshot,
                onStepStatus: { [weak self] stepID, status, detail in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.systemMaintenanceTaskStatuses[stepID] = status
                        if !detail.isEmpty {
                            self.systemMaintenanceTaskMessages[stepID] = detail
                        }
                        if status == .running {
                            self.optimizeProgressDetail = MaintenanceTaskID(rawValue: stepID)?.title ?? stepID
                        } else if status == .succeeded || status == .skipped || status == .failed {
                            self.systemMaintenanceCompletedSteps = min(
                                self.systemMaintenanceTotalSteps,
                                self.systemMaintenanceCompletedSteps + 1
                            )
                        }
                    }
                },
                onLog: { [weak self] chunk in
                    Task { @MainActor [weak self] in
                        self?.logStore.append(chunk)
                    }
                }
            )
            self.tasks[.optimize] = nil
            guard !Task.isCancelled else { return }

            self.systemMaintenanceLastReport = report
            self.optimizeRunning = false
            self.optimizeProgressDetail = ""

            let refreshed = await service.performFullCheckup(voiceInputConfig: voiceConfig)
            guard !Task.isCancelled else { return }
            self.systemMaintenanceSnapshot = refreshed
            self.optimizePreview = Self.synthesizeOptimizePreview(from: refreshed)
            self.diskSummary = CleanerDiskSummary.current()

            if plan.includeSiriProcessTrim {
                self.lastSiriProcessRelease = SiriProcessReleaseResult(
                    beforeCount: beforeProcs.count,
                    afterCount: refreshed.siri.processes.count,
                    beforeRSSBytes: beforeRSS,
                    afterRSSBytes: refreshed.siri.totalProcessRSSBytes,
                    reclaimedBytes: max(0, beforeRSS - refreshed.siri.totalProcessRSSBytes)
                )
            }

            if report.failedCount == 0 && report.skippedCount == 0 {
                self.optimizeFinishedMessage = L("系统维护完成 · 成功 %ld 项", report.succeededCount)
                self.showNotice(L("系统维护完成 · 成功 %ld 项", report.succeededCount))
            } else {
                self.optimizeFinishedMessage = L("部分完成 · 成功 %ld / 跳过 %ld / 失败 %ld", report.succeededCount, report.skippedCount, report.failedCount)
                self.showNotice(self.optimizeFinishedMessage ?? "")
            }

            configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                id: UUID().uuidString,
                date: report.finishedAt,
                module: CleanerModule.optimize.rawValue,
                summary: L("系统维护（成功 %ld 项）", report.succeededCount),
                removedItems: report.succeededCount,
                freedBytes: report.totalFreedBytes,
                failedCount: report.failedCount,
                deletionMode: .permanent
            ))
        }
    }

    func runSingleMaintenanceTask(_ taskID: MaintenanceTaskID, configStore: ConfigStore) {
        var plan = SystemMaintenanceBatchPlan.empty
        plan.selectedCacheIDs.insert(taskID)
        runSystemMaintenanceBatch(plan: plan, configStore: configStore)
    }

    func runCleanAerialWallpaper(configStore: ConfigStore) {
        var plan = SystemMaintenanceBatchPlan.empty
        plan.includeAerialWallpaper = true
        runSystemMaintenanceBatch(plan: plan, configStore: configStore)
    }

    func clearMaintenanceReport() {
        systemMaintenanceLastReport = nil
        optimizeFinishedMessage = nil
        systemMaintenanceTaskStatuses.removeAll()
        systemMaintenanceTaskMessages.removeAll()
    }

    func setSiriPreference(_ key: SiriPreferenceToggleKey, enabled: Bool) {
        guard !siriActionBusy else { return }
        siriActionBusy = true
        let service = maintenanceService.siriService
        let voiceConfig = ConfigStore.shared.config.voiceInput
        Task { [weak self] in
            guard let self else { return }
            let ok = await service.setPreference(key, enabled: enabled)
            let updatedSiri = await service.inspect(voiceInputConfig: voiceConfig)
            self.siriActionBusy = false
            if let current = self.systemMaintenanceSnapshot {
                self.systemMaintenanceSnapshot = SystemMaintenanceSnapshot(
                    scannedAt: Date(),
                    siri: updatedSiri,
                    caches: current.caches,
                    assets: current.assets,
                    launchAgents: current.launchAgents
                )
            }
            if !ok {
                self.showNotice(L("修改 Siri 偏好失败：%@", key.title))
            }
        }
    }

    func silenceSiriAndReleaseProcesses(configStore: ConfigStore) {
        guard !siriActionBusy, !optimizeRunning else { return }
        siriActionBusy = true
        let service = maintenanceService.siriService
        let voiceConfig = configStore.config.voiceInput
        Task { [weak self] in
            guard let self else { return }
            let prefRes = await service.silenceAllSiri()
            let procRes = await service.releaseIdleProcesses()
            let updatedSiri = await service.inspect(voiceInputConfig: voiceConfig)
            self.siriActionBusy = false
            self.lastSiriProcessRelease = procRes
            if let current = self.systemMaintenanceSnapshot {
                self.systemMaintenanceSnapshot = SystemMaintenanceSnapshot(
                    scannedAt: Date(),
                    siri: updatedSiri,
                    caches: current.caches,
                    assets: current.assets,
                    launchAgents: current.launchAgents
                )
            }
            if prefRes.succeeded {
                self.showNotice(L("已静默 Siri 并回收 %@", CleanerByteFormatter.format(procRes.reclaimedBytes)))
            } else {
                self.showNotice(L("部分 Siri 开关写入失败，已尝试释放空转进程"))
            }
        }
    }

    func restoreSiriDefaults() {
        guard !siriActionBusy else { return }
        siriActionBusy = true
        let service = maintenanceService.siriService
        let voiceConfig = ConfigStore.shared.config.voiceInput
        Task { [weak self] in
            guard let self else { return }
            let ok = await service.restoreDefaults()
            let updatedSiri = await service.inspect(voiceInputConfig: voiceConfig)
            self.siriActionBusy = false
            if let current = self.systemMaintenanceSnapshot {
                self.systemMaintenanceSnapshot = SystemMaintenanceSnapshot(
                    scannedAt: Date(),
                    siri: updatedSiri,
                    caches: current.caches,
                    assets: current.assets,
                    launchAgents: current.launchAgents
                )
            }
            self.showNotice(ok ? L("已恢复 Siri 默认设置") : L("恢复 Siri 默认设置失败"))
        }
    }

    func clearSiriUserCaches(configStore: ConfigStore) {
        guard !siriActionBusy, !optimizeRunning else { return }
        siriActionBusy = true
        let service = maintenanceService.siriService
        let voiceConfig = configStore.config.voiceInput
        Task { [weak self] in
            guard let self else { return }
            let res = await service.clearUserCaches()
            let updatedSiri = await service.inspect(voiceInputConfig: voiceConfig)
            self.siriActionBusy = false
            self.diskSummary = CleanerDiskSummary.current()
            if let current = self.systemMaintenanceSnapshot {
                self.systemMaintenanceSnapshot = SystemMaintenanceSnapshot(
                    scannedAt: Date(),
                    siri: updatedSiri,
                    caches: current.caches,
                    assets: current.assets,
                    launchAgents: current.launchAgents
                )
            }
            if res.freedBytes > 0 || res.removedCount > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: Date(),
                    module: CleanerModule.optimize.rawValue,
                    summary: L("清理用户态 Siri 缓存（%ld 项）", res.removedCount),
                    removedItems: res.removedCount,
                    freedBytes: res.freedBytes,
                    failedCount: res.failures.count,
                    deletionMode: .permanent
                ))
            }
            self.showNotice(L("已清理用户态 Siri 缓存（释放 %@）", CleanerByteFormatter.format(res.freedBytes)))
        }
    }

    func releaseIdleSpeechLocales(configStore: ConfigStore) {
        guard !siriActionBusy else { return }
        siriActionBusy = true
        let service = maintenanceService.siriService
        let voiceConfig = configStore.config.voiceInput
        Task { [weak self] in
            guard let self else { return }
            let res = await service.releaseIdleReservedLocales(voiceInputConfig: voiceConfig)
            let updatedSiri = await service.inspect(voiceInputConfig: voiceConfig)
            self.siriActionBusy = false
            if let current = self.systemMaintenanceSnapshot {
                self.systemMaintenanceSnapshot = SystemMaintenanceSnapshot(
                    scannedAt: Date(),
                    siri: updatedSiri,
                    caches: current.caches,
                    assets: current.assets,
                    launchAgents: current.launchAgents
                )
            }
            if let protected = res.skippedProtected.first {
                let label = Locale.current.localizedString(forIdentifier: protected) ?? protected
                self.lastSiriLocaleReleaseNotice = L("已保留当前语音输入法使用的语种：%@", label)
            } else if !res.released.isEmpty {
                self.lastSiriLocaleReleaseNotice = L("已释放 %ld 个空闲语音预约", res.released.count)
            } else {
                self.lastSiriLocaleReleaseNotice = L("当前没有可释放的空闲语音预约")
            }
            self.showNotice(self.lastSiriLocaleReleaseNotice ?? "")
        }
    }

    func deleteSelectedSiriSystemModels(_ modelIDs: Set<String>, configStore: ConfigStore) {
        guard !modelIDs.isEmpty else { return }
        var plan = SystemMaintenanceBatchPlan.empty
        plan.selectedSystemModelIDs = modelIDs
        runSystemMaintenanceBatch(plan: plan, configStore: configStore)
    }

    func toggleLaunchAgent(_ item: LaunchAgentItem, enabled: Bool) {
        guard !launchAgentBusyIDs.contains(item.id) else { return }
        launchAgentBusyIDs.insert(item.id)
        let inspector = maintenanceService.launchAgentInspector
        Task { [weak self] in
            guard let self else { return }
            do {
                try await inspector.setEnabled(item, enabled: enabled)
                let updated = await inspector.scan()
                self.launchAgentBusyIDs.remove(item.id)
                if let current = self.systemMaintenanceSnapshot {
                    self.systemMaintenanceSnapshot = SystemMaintenanceSnapshot(
                        scannedAt: Date(),
                        siri: current.siri,
                        caches: current.caches,
                        assets: current.assets,
                        launchAgents: updated
                    )
                }
                self.showNotice(enabled ? L("已启用 %@", item.label) : L("已停用 %@", item.label))
            } catch {
                self.launchAgentBusyIDs.remove(item.id)
                self.showNotice(error.localizedDescription)
            }
        }
    }

    func trashLaunchAgent(_ item: LaunchAgentItem, configStore: ConfigStore) {
        guard !launchAgentBusyIDs.contains(item.id) else { return }
        launchAgentBusyIDs.insert(item.id)
        let inspector = maintenanceService.launchAgentInspector
        Task { [weak self] in
            guard let self else { return }
            do {
                try await inspector.moveToTrash(item)
                let updated = await inspector.scan()
                self.launchAgentBusyIDs.remove(item.id)
                if let current = self.systemMaintenanceSnapshot {
                    self.systemMaintenanceSnapshot = SystemMaintenanceSnapshot(
                        scannedAt: Date(),
                        siri: current.siri,
                        caches: current.caches,
                        assets: current.assets,
                        launchAgents: updated
                    )
                }
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: Date(),
                    module: CleanerModule.optimize.rawValue,
                    summary: L("移除启动项 %@", item.label),
                    removedItems: 1,
                    freedBytes: 0,
                    failedCount: 0,
                    deletionMode: .trash
                ))
                self.showNotice(L("已停止并将 %@ 移入废纸篓", item.label))
            } catch {
                self.launchAgentBusyIDs.remove(item.id)
                self.showNotice(error.localizedDescription)
            }
        }
    }

    // MARK: - 通用应用瘦身（slim）

    var selectedSlimApps: [MoleSlimApp] {
        guard let preview = slimPreview else { return [] }
        return preview.apps.filter { selectedSlimAppIDs.contains($0.id) }
    }

    var selectedSlimBytes: Int64 {
        selectedSlimApps.reduce(0) { $0 + max(0, $1.estimatedBytes) }
    }

    func scanSlim() {
        guard CleanerPlatform.isAppleSilicon else { return }
        guard case .available(let executablePath, _) = moleAvailability, !slimRunning else { return }
        cancel(slot: .slim)
        clearAllConfirmations()
        slimScanning = true
        lastSlimReport = nil
        logStore.append("\n$ mo slim --dry-run --debug\n")

        launchTask(slot: .slim) { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.logStore.append(chunk)
                }
            }
            do {
                let preview = try await self.moleBridge.runSlimDryRun(
                    executablePath: executablePath,
                    taskKey: CleanerTaskSlot.slim.rawValue,
                    onLogLine: onLogLine
                )
                self.tasks[.slim] = nil
                guard !Task.isCancelled else { return }
                self.slimPreview = preview
                self.selectedSlimAppIDs = Set(preview.apps.filter { !self.isSlimAppRunning($0) }.map(\.id))
                self.slimHasScanned = true
                self.slimScanning = false
            } catch {
                self.tasks[.slim] = nil
                guard !Task.isCancelled else { return }
                self.slimScanning = false
                self.showNotice(L("扫描可瘦身应用失败：%@", error.localizedDescription))
            }
        }
    }

    func toggleSlimApp(_ app: MoleSlimApp) {
        guard !isSlimBusy else { return }
        clearAllConfirmations()
        if selectedSlimAppIDs.contains(app.id) {
            selectedSlimAppIDs.remove(app.id)
        } else {
            selectedSlimAppIDs.insert(app.id)
        }
    }

    func selectAllSlimApps() {
        guard let preview = slimPreview else { return }
        clearAllConfirmations()
        selectedSlimAppIDs = Set(preview.apps.map(\.id))
    }

    func deselectAllSlimApps() {
        clearAllConfirmations()
        selectedSlimAppIDs.removeAll()
    }

    func isSlimAppRunning(_ app: MoleSlimApp) -> Bool {
        isAppBundleRunning(path: app.appPath, bundleID: nil)
    }

    func quitSlimApp(_ app: MoleSlimApp) {
        terminateApp(path: app.appPath, bundleID: nil, displayName: app.name)
    }

    func whitelistSlimApp(_ app: MoleSlimApp) {
        do {
            whitelist = try whitelistStore.add(app.appPath)
            selectedSlimAppIDs.remove(app.id)
            if let current = slimPreview {
                let remaining = current.apps.filter { $0.id != app.id }
                let newTotal = remaining.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
                slimPreview = MoleSlimPreview(
                    apps: remaining,
                    skippedApps: current.skippedApps + [
                        MoleSlimSkippedApp(name: app.name, path: app.appPath, reason: L("已加入白名单"))
                    ],
                    totalBytes: newTotal,
                    rawOutput: current.rawOutput
                )
            }
            showNotice(L("已将 %@ 加入白名单", app.name))
        } catch {
            showNotice(L("保存白名单失败：%@", error.localizedDescription))
        }
    }

    func requestSlimSelected(configStore: ConfigStore) {
        guard !selectedSlimApps.isEmpty, !isSlimBusy else { return }
        if !pendingSlimConfirm {
            armConfirmation { [weak self] in self?.pendingSlimConfirm = true }
            return
        }
        confirmSlimSelected(configStore: configStore)
    }

    func confirmSlimSelected(configStore: ConfigStore) {
        let targets = selectedSlimApps
        guard !targets.isEmpty, !isSlimBusy else { return }
        clearAllConfirmations()
        slimRunning = true
        lastSlimReport = nil
        slimCompletedCount = 0
        slimTotalCount = targets.count
        slimProgressTarget = targets.first?.name ?? ""
        slimProgressStage = L("准备中…")
        Log.cleaner.notice("cleaner.slim started count=\(targets.count, privacy: .public)")

        launchTask(slot: .slim) { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, String, Int, Int, Int64) -> Void = { [weak self] appName, stage, completed, total, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.slimRunning else { return }
                    self.slimProgressTarget = appName
                    self.slimProgressStage = stage
                    self.slimCompletedCount = completed
                    self.slimTotalCount = total
                }
            }

            let report = await Task.detached(priority: .userInitiated) {
                await AppSlimmer.slimApps(targets, onProgress: progress)
            }.value

            self.tasks[.slim] = nil
            self.slimRunning = false
            self.lastSlimReport = report
            self.diskSummary = CleanerDiskSummary.current()

            if let current = self.slimPreview {
                let remaining = current.apps.filter { !report.succeededAppPaths.contains($0.appPath) }
                let newTotal = remaining.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
                self.slimPreview = MoleSlimPreview(
                    apps: remaining,
                    skippedApps: current.skippedApps,
                    totalBytes: newTotal,
                    rawOutput: current.rawOutput
                )
                self.selectedSlimAppIDs = self.selectedSlimAppIDs.filter { id in remaining.contains { $0.id == id } }
            }

            if report.slimmedApps > 0 || report.savedBytes > 0 {
                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: report.finishedAt,
                    module: CleanerModule.slim.rawValue,
                    summary: L("应用瘦身（%ld 个应用）", report.slimmedApps),
                    removedItems: report.slimmedApps,
                    freedBytes: report.savedBytes,
                    failedCount: report.failures.count,
                    deletionMode: .trash
                ))
            }

            Log.cleaner.notice("cleaner.slim finished slimmed=\(report.slimmedApps, privacy: .public) saved=\(report.savedBytes, privacy: .public)")
        }
    }

    // MARK: - 清理记录（history）

    func loadHistory() {
        guard case .available(let executablePath, _) = moleAvailability else { return }
        cancel(slot: .history)
        historyLoading = true
        launchTask(slot: .history) { [weak self] in
            guard let self else { return }
            do {
                let sessions = try await self.moleBridge.runHistory(
                    executablePath: executablePath,
                    limit: 80,
                    taskKey: CleanerTaskSlot.history.rawValue
                )
                self.tasks[.history] = nil
                guard !Task.isCancelled else { return }
                self.moleHistorySessions = sessions
                self.historyLoading = false
            } catch {
                self.tasks[.history] = nil
                guard !Task.isCancelled else { return }
                self.historyLoading = false
            }
        }
    }

    // MARK: - 分槽取消与白名单管理

    func cancel(slot: CleanerTaskSlot) {
        tasks[slot]?.cancel()
        tasks[slot] = nil
        moleBridge.cancel(taskKey: slot.rawValue)

        switch slot {
        case .installMole:
            if case .installing = phase { phase = .idle }
        case .updateMole:
            updatingMole = false
        case .clean:
            if case .scanning = phase {
                phase = molePreview != nil ? .ready : .idle
            } else if case .cleaning = phase {
                phase = molePreview != nil ? .ready : .idle
            }
            if smartCleanState == .scanning {
                smartCleanState = molePreview != nil ? .done : .idle
            }
        case .cleanSystem:
            cleanSystemRunning = false
        case .devCache:
            switch devCachePhase {
            case .scanning, .cleaning:
                devCachePhase = devCacheHasScanned ? .ready : .idle
            case .idle, .ready, .completed:
                break
            }
            if smartDevCacheState == .scanning {
                smartDevCacheState = devCacheHasScanned ? .done : .idle
            }
        case .chat:
            switch chatPhase {
            case .scanning, .cleaning:
                chatPhase = chatHasScanned ? .ready : .idle
            case .idle, .ready, .completed:
                break
            }
        case .largeFiles:
            switch largeFilesPhase {
            case .scanning, .cleaning:
                largeFilesPhase = largeFilesHasScanned ? .ready : .idle
            case .idle, .ready, .completed:
                break
            }
        case .worktree:
            worktreeScanning = false
            worktreeCleaning = false
            worktreeProgressDetail = ""
            worktreeCleanTarget = ""
            worktreeCleanCompleted = 0
            worktreeCleanTotal = 0
            worktreeCleanFreedBytes = 0
        case .leftover:
            leftoverScanning = false
            leftoverCleaning = false
            leftoverProgressDetail = ""
            leftoverCleanTarget = ""
            leftoverCleanCompleted = 0
            leftoverCleanTotal = 0
            leftoverCleanFreedBytes = 0
        case .uninstallList:
            uninstallLoadingList = false
        case .uninstallPlan:
            uninstallLoadingPlan = false
        case .uninstallClean:
            uninstallCleaning = false
        case .brewUninstallInspect:
            brewUninstallInspecting = false
            let cancelRunner = brewUninstallRunnerOverride
            let appUpdate = pendingUninstallAppUpdateController ?? (AppUpdateController.isInstantiated ? AppUpdateController.shared : nil)
            Task {
                if let cancelRunner {
                    await cancelRunner.cancel(CleanerTaskSlot.brewUninstallInspect.rawValue)
                } else if let appUpdate {
                    await appUpdate.bridge.cancel(taskKey: CleanerTaskSlot.brewUninstallInspect.rawValue)
                }
            }
        case .brewUninstallClean:
            brewUninstallCleaning = false
            let cancelRunner = brewUninstallRunnerOverride
            let appUpdate = pendingUninstallAppUpdateController ?? (AppUpdateController.isInstantiated ? AppUpdateController.shared : nil)
            Task {
                if let cancelRunner {
                    await cancelRunner.cancel(CleanerTaskSlot.brewUninstallClean.rawValue)
                } else if let appUpdate {
                    await appUpdate.bridge.cancel(taskKey: CleanerTaskSlot.brewUninstallClean.rawValue)
                }
            }
        case .installer:
            installerScanning = false
            installerCleaning = false
            if smartInstallerState == .scanning {
                smartInstallerState = installerHasScanned ? .done : .idle
            }
        case .purge:
            purgeScanning = false
            purgeCleaning = false
            purgeProgressDetail = ""
            purgeCleanTarget = ""
            purgeCleanCompleted = 0
            purgeCleanTotal = 0
            purgeCleanFreedBytes = 0
        case .analyze:
            analyzeScanning = false
        case .optimize:
            optimizeScanning = false
            optimizeRunning = false
            optimizeProgressDetail = ""
            systemMaintenanceScanStep = ""
            if smartOptimizeState == .scanning {
                smartOptimizeState = (systemMaintenanceSnapshot != nil || optimizePreview != nil) ? .done : .idle
            }
        case .slim:
            slimScanning = false
            slimRunning = false
        case .history:
            historyLoading = false
        case .smartClean:
            if case .cleaning = smartScanPhase {
                smartScanPhase = hasAnySmartScanResult ? .ready : .idle
            }
        }
    }

    func cancelAll() {
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
        moleBridge.cancelAll()
        if AppUpdateController.isInstantiated {
            AppUpdateController.shared.cancelAll()
        }
        clearAllConfirmations()

        updatingMole = false
        cleanSystemRunning = false
        uninstallLoadingList = false
        uninstallLoadingPlan = false
        uninstallCleaning = false
        brewUninstallInspecting = false
        brewUninstallCleaning = false
        if let cancelRunner = brewUninstallRunnerOverride {
            Task {
                await cancelRunner.cancel(CleanerTaskSlot.brewUninstallInspect.rawValue)
                await cancelRunner.cancel(CleanerTaskSlot.brewUninstallClean.rawValue)
            }
        }
        installerScanning = false
        installerCleaning = false
        purgeScanning = false
        purgeCleaning = false
        purgeProgressDetail = ""
        purgeCleanTarget = ""
        purgeCleanCompleted = 0
        purgeCleanTotal = 0
        purgeCleanFreedBytes = 0
        worktreeScanning = false
        worktreeCleaning = false
        worktreeProgressDetail = ""
        worktreeCleanTarget = ""
        worktreeCleanCompleted = 0
        worktreeCleanTotal = 0
        worktreeCleanFreedBytes = 0
        leftoverScanning = false
        leftoverCleaning = false
        leftoverProgressDetail = ""
        leftoverCleanTarget = ""
        leftoverCleanCompleted = 0
        leftoverCleanTotal = 0
        leftoverCleanFreedBytes = 0
        analyzeScanning = false
        optimizeScanning = false
        optimizeRunning = false
        optimizeProgressDetail = ""
        systemMaintenanceScanStep = ""
        siriActionBusy = false
        slimScanning = false
        slimRunning = false
        historyLoading = false

        switch phase {
        case .installing:
            phase = .idle
        case .scanning, .cleaning:
            phase = molePreview != nil ? .ready : .idle
        case .idle, .ready, .completed:
            break
        }

        switch devCachePhase {
        case .scanning, .cleaning:
            devCachePhase = devCacheHasScanned ? .ready : .idle
        case .idle, .ready, .completed:
            break
        }

        switch chatPhase {
        case .scanning, .cleaning:
            chatPhase = chatHasScanned ? .ready : .idle
        case .idle, .ready, .completed:
            break
        }

        switch largeFilesPhase {
        case .scanning, .cleaning:
            largeFilesPhase = largeFilesHasScanned ? .ready : .idle
        case .idle, .ready, .completed:
            break
        }

        switch smartScanPhase {
        case .scanning, .cleaning:
            smartScanPhase = hasAnySmartScanResult ? .ready : .idle
            if smartCleanState == .scanning { smartCleanState = .idle }
            if smartDevCacheState == .scanning { smartDevCacheState = .idle }
            if smartInstallerState == .scanning { smartInstallerState = .idle }
            if smartOptimizeState == .scanning { smartOptimizeState = .idle }
        case .idle, .ready, .completed:
            break
        }
    }

    private func launchTask(slot: CleanerTaskSlot, operation: @escaping @MainActor () async -> Void) {
        tasks[slot]?.cancel()
        tasks[slot] = Task { @MainActor in
            await operation()
        }
    }

    var isTrashProtected: Bool {
        MoleWhitelistStore.isTrashProtected(in: whitelist)
    }

    func setTrashProtected(_ protect: Bool) {
        do {
            if protect {
                whitelist = try whitelistStore.add("~/.Trash")
                filterPreviewByWhitelistPattern("~/.Trash")
                showNotice(L("已保护废纸篓，清理时将跳过 ~/.Trash"))
            } else {
                let absTrash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path
                let trashPatterns: Set<String> = [
                    "~/.Trash",
                    "~/.Trash/*",
                    "$HOME/.Trash",
                    "$HOME/.Trash/*",
                    absTrash,
                    absTrash + "/*",
                ]
                let remaining = whitelist.filter { raw in
                    var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    while trimmed.count > 1 && trimmed.hasSuffix("/") { trimmed.removeLast() }
                    return !trashPatterns.contains(trimmed)
                }
                try whitelistStore.save(remaining)
                whitelist = whitelistStore.load()
                showNotice(L("已取消废纸篓保护"))
            }
        } catch {
            showNotice(L("保存白名单失败：%@", error.localizedDescription))
        }
    }

    func addToWhitelist(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let normalized = MoleWhitelistStore.normalizeForStorage(trimmed)
            whitelist = try whitelistStore.add(normalized)
            lastAddedWhitelistPath = normalized
            filterPreviewByWhitelistPattern(normalized)
            showNotice(L("已加入 Mole 白名单：%@", normalized))
        } catch {
            showNotice(L("保存白名单失败：%@", error.localizedDescription))
        }
    }

    func undoLastWhitelistAdd() {
        guard let last = lastAddedWhitelistPath else { return }
        lastAddedWhitelistPath = nil
        removeFromWhitelist(last)
        showNotice(L("已撤销白名单条目：%@", last))
    }

    func removeFromWhitelist(_ path: String) {
        do {
            whitelist = try whitelistStore.remove(path)
            if lastAddedWhitelistPath == path {
                lastAddedWhitelistPath = nil
            }
        } catch {
            showNotice(L("保存白名单失败：%@", error.localizedDescription))
        }
    }

    func resetWhitelistToDefaults() {
        do {
            whitelist = try whitelistStore.resetToDefaults()
            lastAddedWhitelistPath = nil
            showNotice(L("已恢复 Mole 默认保护白名单"))
        } catch {
            showNotice(L("保存白名单失败：%@", error.localizedDescription))
        }
    }

    private func filterPreviewByWhitelistPattern(_ pattern: String) {
        if let preview = molePreview {
            let removed = preview.items.filter { item in
                guard let itemPath = item.path else { return false }
                return MoleWhitelistStore.matches(path: itemPath, pattern: pattern)
            }
            if !removed.isEmpty {
                let removedIDs = Set(removed.map(\.id))
                let remaining = preview.items.filter { !removedIDs.contains($0.id) }
                let newTotal = CleanerByteCalculator.netBytes(for: remaining)
                suppressCacheDidSet = true
                selectedItemIDs.subtract(removedIDs)
                molePreview = MolePreviewResult(
                    items: remaining,
                    estimatedTotalBytes: newTotal,
                    rawOutput: preview.rawOutput,
                    skippedSystemCount: preview.skippedSystemCount
                )
                suppressCacheDidSet = false
                rebuildCleanCaches(rebuildGroups: true)
            }
        }

        if !devCacheItems.isEmpty {
            let remainingDev = devCacheItems.filter { item in
                !MoleWhitelistStore.matches(path: item.path, pattern: pattern)
            }
            if remainingDev.count != devCacheItems.count {
                let removedDevIDs = Set(devCacheItems.map(\.id)).subtracting(remainingDev.map(\.id))
                devCacheItems = remainingDev
                selectedDevCacheIDs.subtract(removedDevIDs)
                if let filter = devCacheEcosystemFilter, !remainingDev.contains(where: { $0.ecosystem == filter }) {
                    devCacheEcosystemFilter = nil
                }
            }
        }
        if !purgeItems.isEmpty {
            let remainingPurge = purgeItems.filter { item in
                !MoleWhitelistStore.matches(path: item.path, pattern: pattern)
            }
            if remainingPurge.count != purgeItems.count {
                let removedPurgeIDs = Set(purgeItems.map(\.id)).subtracting(remainingPurge.map(\.id))
                purgeItems = remainingPurge
                selectedPurgeIDs.subtract(removedPurgeIDs)
                if let filter = purgeEcosystemFilter, !remainingPurge.contains(where: { $0.ecosystem == filter }) {
                    purgeEcosystemFilter = nil
                }
            }
        }

        if !chatItems.isEmpty {
            let remainingChat = chatItems.filter { !MoleWhitelistStore.matches(path: $0.path, pattern: pattern) }
            if remainingChat.count != chatItems.count {
                let removedIDs = Set(chatItems.map(\.id)).subtracting(remainingChat.map(\.id))
                chatItems = remainingChat
                selectedChatItemIDs.subtract(removedIDs)
            }
        }

        if !largeFileItems.isEmpty {
            let remainingLarge = largeFileItems.filter { !MoleWhitelistStore.matches(path: $0.path, pattern: pattern) }
            if remainingLarge.count != largeFileItems.count {
                let removedIDs = Set(largeFileItems.map(\.id)).subtracting(remainingLarge.map(\.id))
                largeFileItems = remainingLarge
                selectedLargeFileIDs.subtract(removedIDs)
            }
        }

        if !worktreeItems.isEmpty {
            let remainingWT = worktreeItems.filter { !MoleWhitelistStore.matches(path: $0.worktreePath, pattern: pattern) }
            if remainingWT.count != worktreeItems.count {
                let removedIDs = Set(worktreeItems.map(\.id)).subtracting(remainingWT.map(\.id))
                worktreeItems = remainingWT
                selectedWorktreeIDs.subtract(removedIDs)
            }
        }

        pruneLeftovers { MoleWhitelistStore.matches(path: $0.path, pattern: pattern) }
    }

    func revealInFinder(_ path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealWhitelistInFinder() {
        let url = whitelistStore.fileURL
        if whitelistStore.exists {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(dir)
        }
    }

    func revealPurgePathsInFinder() {
        let url = purgePathsStore.fileURL
        if purgePathsStore.exists {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(dir)
        }
    }

    func openMoleGitHub() {
        if let url = URL(string: "https://github.com/tw93/Mole") {
            NSWorkspace.shared.open(url)
        }
    }

    func copyTerminalLog() {
        logStore.copy()
        showNotice(L("已复制终端日志"))
    }

    func clearTerminalLog() {
        logStore.clear()
    }

    // MARK: - 内部状态辅助

    private func installRunningAppObservers() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshRunningApplicationsCache()
            }
        })
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshRunningApplicationsCache()
            }
        })
    }

    private func refreshRunningApplicationsCache() {
        var paths: Set<String> = []
        var bundleIDs: Set<String> = []
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let path = app.bundleURL?.path {
                paths.insert(CleanerByteCalculator.standardizedPath(path))
            }
            if let id = app.bundleIdentifier?.lowercased(), !id.isEmpty {
                bundleIDs.insert(id)
            }
        }
        runningAppPaths = paths
        runningAppBundleIDs = bundleIDs
    }

    private func armConfirmation(_ setFlag: () -> Void) {
        clearAllConfirmations()
        setFlag()
        let item = DispatchWorkItem { [weak self] in
            self?.clearAllConfirmations()
        }
        confirmResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: item)
    }

    func clearAllConfirmations() {
        confirmResetWorkItem?.cancel()
        confirmResetWorkItem = nil
        pendingCleanConfirm = false
        pendingDevCacheConfirm = false
        pendingChatConfirm = false
        pendingLargeFilesConfirm = false
        pendingWorktreeConfirm = false
        pendingLeftoverConfirm = false
        pendingSmartCleanConfirm = false
        pendingUninstallConfirm = false
        pendingBrewUninstallConfirm = false
        pendingInstallerConfirm = false
        pendingPurgeConfirm = false
        pendingAnalyzeTrashPath = nil
        pendingSlimConfirm = false
    }

    nonisolated private static func stripAuthSentinels(_ text: String) -> String {
        text.replacingOccurrences(of: "PRISMKIT_AUTH_CANCELED\n", with: "")
            .replacingOccurrences(of: "PRISMKIT_AUTH_CANCELED", with: "")
            .replacingOccurrences(of: "PRISMKIT_AUTH_FAILED\n", with: "")
            .replacingOccurrences(of: "PRISMKIT_AUTH_FAILED", with: "")
    }

    private static func lastMeaningfulOutputLine(_ output: String) -> String {
        let cleaned = stripAuthSentinels(MoleOutputParser.stripANSI(output))
        for raw in cleaned.components(separatedBy: .newlines).reversed() {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(120))
            }
        }
        return ""
    }

    private func showNotice(_ text: String) {
        notice = text
        noticeWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.notice = nil
        }
        noticeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: item)
    }

    #if DEBUG
    func showPreview(
        moleVersion: String,
        diskSummary: CleanerDiskSummary,
        molePreview: MolePreviewResult,
        devCacheItems: [DevCacheItem],
        installerItems: [MoleInstallerItem],
        optimizePreview: MoleOptimizePreview
    ) {
        isPreviewMode = true
        moleAvailability = .available(path: "/usr/local/bin/mo", version: moleVersion)
        self.diskSummary = diskSummary
        hasFullDiskAccess = true
        sidebarSelection = .smartScan

        self.molePreview = molePreview
        selectedItemIDs = Set(molePreview.items.map(\.id))

        self.devCacheItems = devCacheItems
        selectedDevCacheIDs = Set(devCacheItems.map(\.id))
        devCacheHasScanned = true
        devCachePhase = .ready

        self.installerItems = installerItems
        selectedInstallerIDs = Set(installerItems.map(\.id))
        installerHasScanned = true

        self.optimizePreview = optimizePreview

        smartCleanState = .done
        smartDevCacheState = .done
        smartInstallerState = .done
        smartOptimizeState = .done
        smartIncludeClean = true
        smartIncludeDevCaches = true
        smartIncludeInstallers = true
        phase = .ready
        smartScanPhase = .ready
    }
    #endif
}
