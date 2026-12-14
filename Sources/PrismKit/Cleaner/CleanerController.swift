// SPDX-License-Identifier: MIT

import AppKit
import Foundation

enum CleanerSidebarSelection: Hashable {
    case module(CleanerModule)
    case history
    case whitelistAndSettings
    case terminalLog
}

@MainActor
final class CleanerController: ObservableObject {
    private(set) static var isInstantiated = false
    static let shared = CleanerController()

    // MARK: - 全局环境状态

    @Published var phase: CleanerPhase = .idle
    @Published var diskSummary: CleanerDiskSummary?
    @Published var moleAvailability: MoleAvailability = .notFound
    @Published var moleProbing = false
    @Published var updatingMole = false
    @Published var sidebarSelection: CleanerSidebarSelection = .module(.clean)
    @Published var whitelist: [String] = []
    @Published var lastAddedWhitelistPath: String?
    @Published var moleLiveLog = ""
    @Published var hasFullDiskAccess = true
    @Published var notice: String?

    // MARK: - 垃圾清理（clean）

    @Published var molePreview: MolePreviewResult?
    @Published var selectedItemIDs: Set<String> = []
    @Published var cleanCategoryFilter: String?
    @Published var cleanSearchText = ""
    @Published var cleanSortOrder: CleanerCleanSortOrder = .sizeDesc
    @Published var cleanOnlySelected = false
    @Published var expandedCleanGroupIDs: Set<String> = []
    @Published var scanProgressDetail = ""
    @Published var pendingCleanConfirm = false
    @Published var pendingSystemCleanConfirm = false
    @Published var cleanSystemRunning = false

    // MARK: - 应用卸载（uninstall）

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

    // MARK: - 旧安装包清理（installer）

    @Published var installerItems: [MoleInstallerItem] = []
    @Published var selectedInstallerIDs: Set<String> = []
    @Published var installerSearchText = ""
    @Published var installerHasScanned = false
    @Published var installerScanning = false
    @Published var installerCleaning = false
    @Published var pendingInstallerConfirm = false
    @Published var lastInstallerReport: CleanerRunReport?

    // MARK: - 项目构建产物（purge）

    @Published var purgeItems: [MolePurgeItem] = []
    @Published var selectedPurgeIDs: Set<String> = []
    @Published var purgePaths: [String] = []
    @Published var purgePathsExpanded = false
    @Published var purgeSearchText = ""
    @Published var purgeHasScanned = false
    @Published var purgeScanning = false
    @Published var purgeCleaning = false
    @Published var pendingPurgeConfirm = false
    @Published var lastPurgeReport: CleanerRunReport?

    // MARK: - 磁盘空间分析（analyze）

    @Published var analyzeResult: MoleAnalyzeResult?
    @Published var analyzeBreadcrumbs: [String] = []
    @Published var analyzeScanning = false
    @Published var analyzeError: String?
    @Published var pendingAnalyzeTrashPath: String?

    // MARK: - 系统维护优化（optimize）

    @Published var optimizePreview: MoleOptimizePreview?
    @Published var optimizeScanning = false
    @Published var optimizeRunning = false
    @Published var optimizeProgressDetail = ""
    @Published var pendingOptimizeConfirm = false
    @Published var optimizeFinishedMessage: String?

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
    private var activeTask: Task<Void, Never>?
    private var confirmResetWorkItem: DispatchWorkItem?
    private var noticeWorkItem: DispatchWorkItem?

    private init() {
        Self.isInstantiated = true
    }

    func releaseUIStateIfIdle() {
        guard !isBusy else { return }
        phase = .idle
        molePreview = nil
        selectedItemIDs.removeAll()
        expandedCleanGroupIDs.removeAll()
        cleanCategoryFilter = nil
        cleanSearchText = ""
        scanProgressDetail = ""
        moleLiveLog = ""
        installedApps.removeAll()
        selectedAppForUninstall = nil
        uninstallPlan = nil
        selectedUninstallFileIDs.removeAll()
        uninstallSearchText = ""
        uninstallProgressText = ""
        lastUninstallReport = nil
        installerItems.removeAll()
        selectedInstallerIDs.removeAll()
        installerSearchText = ""
        installerHasScanned = false
        lastInstallerReport = nil
        purgeItems.removeAll()
        selectedPurgeIDs.removeAll()
        purgePaths.removeAll()
        purgeSearchText = ""
        purgeHasScanned = false
        lastPurgeReport = nil
        analyzeResult = nil
        analyzeBreadcrumbs.removeAll()
        analyzeError = nil
        optimizePreview = nil
        optimizeProgressDetail = ""
        optimizeFinishedMessage = nil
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
        noticeWorkItem?.cancel()
        noticeWorkItem = nil
        notice = nil
        clearAllConfirmations()
    }

    var isMoleInstalled: Bool {
        if case .available = moleAvailability { return true }
        return false
    }

    var isBusy: Bool {
        switch phase {
        case .installing, .scanning, .cleaning:
            return true
        case .idle, .ready, .completed:
            break
        }
        return updatingMole
            || cleanSystemRunning
            || uninstallLoadingList
            || uninstallLoadingPlan
            || uninstallCleaning
            || installerScanning
            || installerCleaning
            || purgeScanning
            || purgeCleaning
            || analyzeScanning
            || optimizeScanning
            || optimizeRunning
            || slimScanning
            || slimRunning
    }

    var isUsingDefaultPurgePaths: Bool {
        !purgePathsStore.exists
    }

    var effectivePurgePathsDisplay: [String] {
        purgePathsStore.exists ? purgePaths : MolePurgePathsStore.moleDefaultPaths
    }

    // MARK: - Clean 筛选、分组与动态体积计算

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
        selectedItems.count
    }

    var selectedCoveredIDs: Set<String> {
        CleanerByteCalculator.coveredItemIDs(in: selectedItems)
    }

    var selectedNonDuplicateBytes: Int64 {
        guard let preview = molePreview else { return 0 }
        let selected = selectedItems
        if selected.isEmpty { return 0 }
        let allSelectable = selectableItems
        if selected.count == allSelectable.count && preview.estimatedTotalBytes > 0 {
            return preview.estimatedTotalBytes
        }
        return CleanerByteCalculator.netBytes(for: selected)
    }

    var recommendedItemIDs: Set<String> {
        var ids: Set<String> = []
        for section in sections where section.recommendation == .recommended {
            for item in section.selectableItems {
                ids.insert(item.id)
            }
        }
        return ids
    }

    var activePreset: CleanerSelectionPreset? {
        let allIDs = Set(selectableItems.map(\.id))
        guard !allIDs.isEmpty else { return nil }
        if selectedItemIDs.isEmpty { return CleanerSelectionPreset.none }
        if selectedItemIDs == allIDs { return .all }
        if selectedItemIDs == recommendedItemIDs { return .recommended }
        return nil
    }

    var filteredCleanItems: [MolePreviewItem] {
        guard let preview = molePreview else { return [] }
        let query = cleanSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return preview.items.filter { item in
            if let filter = cleanCategoryFilter, item.section != filter {
                return false
            }
            if cleanOnlySelected && !selectedItemIDs.contains(item.id) {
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

    var filteredCleanGroups: [CleanerItemGroup] {
        CleanerItemGroup.build(from: filteredCleanItems, sortOrder: cleanSortOrder)
    }

    func selectedCount(in section: MolePreviewSection) -> Int {
        section.selectableItems.filter { selectedItemIDs.contains($0.id) }.count
    }

    func selectedBytes(in section: MolePreviewSection) -> Int64 {
        let selectedInSection = section.selectableItems.filter { selectedItemIDs.contains($0.id) }
        return CleanerByteCalculator.netBytes(for: selectedInSection)
    }

    func selectedCount(in group: CleanerItemGroup) -> Int {
        group.items.filter { $0.path != nil && selectedItemIDs.contains($0.id) }.count
    }

    func selectableCount(in group: CleanerItemGroup) -> Int {
        group.items.filter { $0.path != nil }.count
    }

    // MARK: - 导航与环境探测

    func selectSidebar(_ selection: CleanerSidebarSelection) {
        clearAllConfirmations()
        sidebarSelection = selection

        switch selection {
        case .module(.uninstall):
            if installedApps.isEmpty && !uninstallLoadingList && isMoleInstalled {
                loadInstalledApps()
            }
        case .module(.purge):
            loadPurgePaths()
        case .history:
            if isMoleInstalled && !historyLoading {
                loadHistory()
            }
        case .whitelistAndSettings:
            whitelist = whitelistStore.load()
            loadPurgePaths()
        case .module, .terminalLog:
            break
        }
    }

    func refreshEnvironment(configStore: ConfigStore) {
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
        guard case .available(let executablePath, _) = moleAvailability, !isBusy else { return }
        cancelAll()
        clearAllConfirmations()
        updatingMole = true
        appendMoleLog("\n$ mo update\n")

        activeTask = Task { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.appendMoleLog(chunk)
                }
            }
            do {
                let result = try await self.moleBridge.runUpdate(executablePath: executablePath, onLogLine: onLogLine)
                guard !Task.isCancelled else { return }
                self.updatingMole = false
                if result.exitCode == 0 {
                    self.probeMole(customPath: configStore.config.cleaner.customMolePath)
                    self.showNotice(L("Mole 更新检查完成"))
                } else {
                    self.showNotice(L("更新 Mole 失败（状态码 %ld），请查看终端日志", Int(result.exitCode)))
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.updatingMole = false
                self.showNotice(L("无法执行 Mole：%@", error.localizedDescription))
            }
        }
    }

    // MARK: - 一键自动下载安装 Mole

    func installMoleAutomatically(configStore: ConfigStore, autoScanAfterInstall: Bool = true) {
        cancelAll()
        clearAllConfirmations()
        moleLiveLog = ""
        phase = .installing(status: L("正在准备下载 Mole…"))
        Log.cleaner.notice("cleaner.mole.install started")

        activeTask = Task { [weak self] in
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
                    self?.appendMoleLog(chunk)
                }
            }

            do {
                let availability = try await self.moleBridge.installMole(
                    onStatus: onStatus,
                    onLogLine: onLogLine
                )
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
                self.sidebarSelection = .module(.clean)
                Log.cleaner.notice("cleaner.mole.install succeeded")
                if autoScanAfterInstall {
                    self.showNotice(L("Mole 安装完成，正在预扫描可清理项…"))
                    self.startMoleDryRun()
                } else {
                    self.phase = .idle
                    self.showNotice(L("Mole 安装完成"))
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.phase = .idle
                if !self.moleLiveLog.isEmpty {
                    self.sidebarSelection = .terminalLog
                }
                self.showNotice(L("自动下载安装 Mole 失败：%@", error.localizedDescription))
                Log.cleaner.error("cleaner.mole.install failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - 垃圾与缓存清理（clean）

    func startMoleDryRun() {
        guard case .available(let executablePath, _) = moleAvailability else { return }
        cancelAll()
        clearAllConfirmations()
        sidebarSelection = .module(.clean)
        moleLiveLog = ""
        molePreview = nil
        selectedItemIDs.removeAll()
        expandedCleanGroupIDs.removeAll()
        cleanCategoryFilter = nil
        scanProgressDetail = L("正在初始化扫描…")
        phase = .scanning
        Log.cleaner.notice("cleaner.mole.dryRun started")

        activeTask = Task { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.appendMoleLog(chunk)
                    if let hint = MoleModuleParsers.parseCleanProgressHint(chunk) {
                        self.scanProgressDetail = hint
                    }
                }
            }
            do {
                let result = try await self.moleBridge.runClean(
                    executablePath: executablePath,
                    dryRun: true,
                    onLogLine: onLogLine
                )
                guard !Task.isCancelled else { return }
                let cleanListURL = MoleCLIBridge.defaultConfigDirectory()
                    .appendingPathComponent("clean-list.txt", isDirectory: false)
                let parsed = MoleOutputParser.parseDryRunWithExportFile(
                    stdout: result.output,
                    cleanListURL: cleanListURL
                )
                self.molePreview = parsed
                self.applyPreset(.recommended)
                self.cleanCategoryFilter = nil
                self.diskSummary = CleanerDiskSummary.current()
                self.phase = .ready
                if result.exitCode != 0 && parsed.items.isEmpty {
                    self.sidebarSelection = .terminalLog
                    self.showNotice(L("Mole 预扫描退出（状态码 %ld），请查看终端日志", Int(result.exitCode)))
                }
                Log.cleaner.notice("cleaner.mole.dryRun finished items=\(parsed.items.count, privacy: .public) bytes=\(parsed.estimatedTotalBytes, privacy: .public)")
            } catch {
                guard !Task.isCancelled else { return }
                self.phase = .idle
                self.showNotice(L("无法执行 Mole：%@", error.localizedDescription))
            }
        }
    }

    func applyPreset(_ preset: CleanerSelectionPreset) {
        clearAllConfirmations()
        switch preset {
        case .recommended:
            selectedItemIDs = recommendedItemIDs
        case .all:
            selectedItemIDs = Set(selectableItems.map(\.id))
        case .none:
            selectedItemIDs.removeAll()
        }
    }

    func toggleItem(_ item: MolePreviewItem) {
        guard item.path != nil, !isBusy else { return }
        clearAllConfirmations()
        if selectedItemIDs.contains(item.id) {
            selectedItemIDs.remove(item.id)
        } else {
            selectedItemIDs.insert(item.id)
        }
    }

    func toggleGroupSelection(_ group: CleanerItemGroup) {
        guard !isBusy else { return }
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
        guard !selectedItems.isEmpty, !isBusy else { return }
        if !pendingCleanConfirm {
            armConfirmation { [weak self] in self?.pendingCleanConfirm = true }
            return
        }
        confirmCleanSelected(configStore: configStore)
    }

    func confirmCleanSelected(configStore: ConfigStore) {
        let targets = selectedItems
        guard !targets.isEmpty, !isBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode

        phase = .cleaning(
            currentTarget: targets.first?.title ?? "",
            completed: 0,
            total: targets.count,
            freedBytes: 0
        )
        Log.cleaner.notice("cleaner.selective.clean started count=\(targets.count, privacy: .public) mode=\(mode.rawValue, privacy: .public)")

        activeTask = Task { [weak self] in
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

            let report = await Task.detached(priority: .utility) {
                await MoleCLIBridge.removeSelectedItems(targets, mode: mode, onProgress: progress)
            }.value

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

            // 仅从列表中移除真正删除成功的条目，失败或受保护项保留在列表中便于用户查看或处理
            let succeededIDs = report.succeededIDs
            if let preview = self.molePreview {
                let remaining = preview.items.filter { !succeededIDs.contains($0.id) }
                let remainingBytes = CleanerByteCalculator.netBytes(for: remaining)
                if remaining.isEmpty {
                    self.molePreview = nil
                } else {
                    self.molePreview = MolePreviewResult(
                        items: remaining,
                        estimatedTotalBytes: remainingBytes,
                        rawOutput: preview.rawOutput,
                        skippedSystemCount: preview.skippedSystemCount
                    )
                }
            }
            self.selectedItemIDs.subtract(succeededIDs)
            self.diskSummary = CleanerDiskSummary.current()
            self.phase = .completed(report)
            Log.cleaner.notice("cleaner.selective.clean finished freed=\(report.freedBytes, privacy: .public) removed=\(report.removedItems, privacy: .public)")
        }
    }

    func requestPrivilegedSystemClean(configStore: ConfigStore) {
        guard case .available = moleAvailability, !isBusy else { return }
        if !pendingSystemCleanConfirm {
            armConfirmation { [weak self] in self?.pendingSystemCleanConfirm = true }
            return
        }
        confirmPrivilegedSystemClean(configStore: configStore)
    }

    func confirmPrivilegedSystemClean(configStore: ConfigStore) {
        guard case .available(let executablePath, _) = moleAvailability, !isBusy else { return }
        clearAllConfirmations()
        cleanSystemRunning = true
        appendMoleLog("\n$ sudo mo clean\n")

        activeTask = Task { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                let filtered = Self.stripAuthSentinels(chunk)
                guard !filtered.isEmpty else { return }
                Task { @MainActor [weak self] in
                    self?.appendMoleLog(filtered)
                }
            }
            do {
                let result = try await self.moleBridge.runPrivilegedMole(
                    executablePath: executablePath,
                    arguments: ["clean"],
                    promptMessage: L("请输入管理员密码以清理系统缓存"),
                    timeoutSeconds: 300,
                    onLogLine: onLogLine
                )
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
                self.startMoleDryRun()
            } catch {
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

    func loadInstalledApps() {
        guard case .available(let executablePath, _) = moleAvailability, !isBusy else { return }
        clearAllConfirmations()
        uninstallLoadingList = true
        lastUninstallReport = nil

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let apps = try await self.moleBridge.runUninstallList(executablePath: executablePath)
                guard !Task.isCancelled else { return }
                self.installedApps = apps
                self.uninstallLoadingList = false
                if let current = self.selectedAppForUninstall,
                   !apps.contains(where: { $0.path == current.path })
                {
                    self.selectedAppForUninstall = nil
                    self.uninstallPlan = nil
                    self.selectedUninstallFileIDs.removeAll()
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.uninstallLoadingList = false
                self.showNotice(L("加载已安装应用列表失败：%@", error.localizedDescription))
            }
        }
    }

    func selectAppForUninstall(_ app: MoleInstalledApp) {
        guard case .available(let executablePath, _) = moleAvailability, !isBusy else { return }
        clearAllConfirmations()
        selectedAppForUninstall = app
        uninstallPlan = nil
        selectedUninstallFileIDs.removeAll()
        lastUninstallReport = nil
        uninstallLoadingPlan = true
        appendMoleLog("\n$ mo uninstall --dry-run --with-data \(app.uninstallName)\n")

        activeTask = Task { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.appendMoleLog(chunk)
                }
            }
            do {
                let plan = try await self.moleBridge.runUninstallDryRun(
                    executablePath: executablePath,
                    app: app,
                    onLogLine: onLogLine
                )
                guard !Task.isCancelled else { return }
                self.uninstallPlan = plan
                self.applyUninstallSelectionPreset()
                self.uninstallLoadingPlan = false
            } catch {
                guard !Task.isCancelled else { return }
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
        guard !isBusy else { return }
        clearAllConfirmations()
        if selectedUninstallFileIDs.contains(item.id) {
            selectedUninstallFileIDs.remove(item.id)
        } else {
            selectedUninstallFileIDs.insert(item.id)
        }
    }

    func isAppRunning(_ app: MoleInstalledApp) -> Bool {
        runningApplications(for: app).contains { !$0.isTerminated }
    }

    func quitRunningApp(_ app: MoleInstalledApp) {
        let running = runningApplications(for: app)
        for instance in running {
            instance.terminate()
        }
        showNotice(L("已向 %@ 发送退出请求", app.name))
    }

    private func runningApplications(for app: MoleInstalledApp) -> [NSRunningApplication] {
        let stdAppPath = CleanerByteCalculator.standardizedPath(app.path)
        return NSWorkspace.shared.runningApplications.filter { running in
            if !app.bundleID.isEmpty, app.bundleID != "unknown",
               running.bundleIdentifier?.caseInsensitiveCompare(app.bundleID) == .orderedSame
            {
                return true
            }
            if let bundlePath = running.bundleURL?.path {
                return CleanerByteCalculator.standardizedPath(bundlePath) == stdAppPath
            }
            return false
        }
    }

    func requestUninstallSelected(configStore: ConfigStore) {
        guard !selectedUninstallItems.isEmpty, !isBusy else { return }
        if !pendingUninstallConfirm {
            armConfirmation { [weak self] in self?.pendingUninstallConfirm = true }
            return
        }
        confirmUninstallSelected(configStore: configStore)
    }

    func confirmUninstallSelected(configStore: ConfigStore) {
        guard let app = selectedAppForUninstall else { return }
        let chosen = selectedUninstallItems
        guard !chosen.isEmpty, !isBusy else { return }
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

        activeTask = Task { [weak self] in
            guard let self else { return }
            let progress: @Sendable (String, Int, Int, Int64) -> Void = { [weak self] target, _, _, _ in
                Task { @MainActor [weak self] in
                    self?.uninstallProgressText = target
                }
            }

            var report = await Task.detached(priority: .utility) {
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
                    // 保留原始失败信息（用户取消或系统拒绝时如实反馈）
                }
            }

            self.uninstallCleaning = false
            self.lastUninstallReport = report
            self.diskSummary = CleanerDiskSummary.current()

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

    func scanInstallers() {
        guard case .available(let executablePath, _) = moleAvailability, !isBusy else { return }
        cancelAll()
        clearAllConfirmations()
        installerScanning = true
        lastInstallerReport = nil
        appendMoleLog("\n$ mo installer --dry-run --debug\n")

        activeTask = Task { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.appendMoleLog(chunk)
                }
            }
            do {
                let items = try await self.moleBridge.runInstallerDryRun(
                    executablePath: executablePath,
                    onLogLine: onLogLine
                )
                guard !Task.isCancelled else { return }
                self.installerItems = items
                self.selectedInstallerIDs = Set(items.map(\.id))
                self.installerHasScanned = true
                self.installerScanning = false
            } catch {
                guard !Task.isCancelled else { return }
                self.installerScanning = false
                self.showNotice(L("扫描旧安装包失败：%@", error.localizedDescription))
            }
        }
    }

    func toggleInstallerItem(_ item: MoleInstallerItem) {
        guard !isBusy else { return }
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
        guard !selectedInstallers.isEmpty, !isBusy else { return }
        if !pendingInstallerConfirm {
            armConfirmation { [weak self] in self?.pendingInstallerConfirm = true }
            return
        }
        confirmCleanInstallers(configStore: configStore)
    }

    func confirmCleanInstallers(configStore: ConfigStore) {
        let targets = selectedInstallers
        guard !targets.isEmpty, !isBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode
        installerCleaning = true

        let previewTargets = targets.map {
            MolePreviewItem(id: $0.id, section: "installer", title: $0.name, path: $0.path, sizeText: $0.sizeText, estimatedBytes: $0.estimatedBytes)
        }

        activeTask = Task { [weak self] in
            guard let self else { return }
            let report = await Task.detached(priority: .utility) {
                await MoleCLIBridge.removeSelectedItems(previewTargets, mode: mode)
            }.value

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

    var filteredPurgeItems: [MolePurgeItem] {
        let query = purgeSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return purgeItems }
        return purgeItems.filter {
            $0.projectName.lowercased().contains(query)
                || $0.artifactKind.lowercased().contains(query)
                || $0.displayPath.lowercased().contains(query)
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

    func scanPurge() {
        guard case .available(let executablePath, _) = moleAvailability, !isBusy else { return }
        cancelAll()
        clearAllConfirmations()
        purgeScanning = true
        lastPurgeReport = nil
        appendMoleLog("\n$ mo purge --dry-run\n")

        activeTask = Task { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.appendMoleLog(chunk)
                }
            }
            do {
                let items = try await self.moleBridge.runPurgeDryRun(
                    executablePath: executablePath,
                    onLogLine: onLogLine
                )
                guard !Task.isCancelled else { return }
                self.purgeItems = items
                self.selectedPurgeIDs.removeAll()
                self.purgeHasScanned = true
                self.purgeScanning = false
            } catch {
                guard !Task.isCancelled else { return }
                self.purgeScanning = false
                self.showNotice(L("扫描项目构建产物失败：%@", error.localizedDescription))
            }
        }
    }

    func togglePurgeItem(_ item: MolePurgeItem) {
        guard !isBusy else { return }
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

    func requestCleanPurge(configStore: ConfigStore) {
        guard !selectedPurgeTargets.isEmpty, !isBusy else { return }
        if !pendingPurgeConfirm {
            armConfirmation { [weak self] in self?.pendingPurgeConfirm = true }
            return
        }
        confirmCleanPurge(configStore: configStore)
    }

    func confirmCleanPurge(configStore: ConfigStore) {
        let targets = selectedPurgeTargets
        guard !targets.isEmpty, !isBusy else { return }
        clearAllConfirmations()
        let mode = configStore.config.cleaner.deletionMode
        purgeCleaning = true

        let previewTargets = targets.map {
            MolePreviewItem(id: $0.id, section: "purge", title: "\($0.projectName)/\($0.artifactKind)", path: $0.path, sizeText: $0.sizeText, estimatedBytes: $0.estimatedBytes)
        }

        activeTask = Task { [weak self] in
            guard let self else { return }
            let report = await Task.detached(priority: .utility) {
                await MoleCLIBridge.removeSelectedItems(previewTargets, mode: mode)
            }.value

            self.purgeCleaning = false
            self.lastPurgeReport = report
            self.purgeItems.removeAll { report.succeededIDs.contains($0.id) }
            self.selectedPurgeIDs.subtract(report.succeededIDs)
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
        }
    }

    // MARK: - 磁盘空间分析（analyze）

    func runAnalyzeOverview() {
        runAnalyze(path: nil)
    }

    func runAnalyze(path: String?) {
        guard case .available(let executablePath, _) = moleAvailability, !isBusy else { return }
        cancelAll()
        clearAllConfirmations()
        analyzeScanning = true
        analyzeError = nil

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.moleBridge.runAnalyze(executablePath: executablePath, targetPath: path)
                guard !Task.isCancelled else { return }
                self.analyzeResult = result
                self.analyzeScanning = false
                if result.overview || path == nil {
                    self.analyzeBreadcrumbs = []
                } else {
                    let std = CleanerByteCalculator.standardizedPath(result.path)
                    if let idx = self.analyzeBreadcrumbs.firstIndex(of: std) {
                        self.analyzeBreadcrumbs = Array(self.analyzeBreadcrumbs.prefix(idx + 1))
                    } else if let last = self.analyzeBreadcrumbs.last, std.hasPrefix(last + "/") {
                        self.analyzeBreadcrumbs.append(std)
                    } else {
                        self.analyzeBreadcrumbs = [std]
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.analyzeScanning = false
                self.analyzeError = error.localizedDescription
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
        guard !isBusy else { return }
        if pendingAnalyzeTrashPath != entry.path {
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

        activeTask = Task { [weak self] in
            guard let self else { return }
            let report = await Task.detached(priority: .utility) {
                await MoleCLIBridge.removeSelectedItems([item], mode: mode)
            }.value

            self.diskSummary = CleanerDiskSummary.current()
            if report.succeededIDs.contains(entry.path) {
                if let current = self.analyzeResult {
                    let remaining = current.entries.filter { $0.path != entry.path }
                    let newTotal = current.totalSize.map { max(0, $0 - max(0, entry.size)) }
                    self.analyzeResult = MoleAnalyzeResult(
                        scanStatus: current.scanStatus,
                        path: current.path,
                        overview: current.overview,
                        entries: remaining,
                        totalSize: newTotal,
                        totalFiles: current.totalFiles,
                        durationMs: current.durationMs
                    )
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

    // MARK: - 系统维护优化（optimize）

    func scanOptimize() {
        guard case .available(let executablePath, _) = moleAvailability, !isBusy else { return }
        cancelAll()
        clearAllConfirmations()
        optimizeScanning = true
        optimizeFinishedMessage = nil
        appendMoleLog("\n$ mo optimize --dry-run\n")

        activeTask = Task { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.appendMoleLog(chunk)
                }
            }
            do {
                let preview = try await self.moleBridge.runOptimizeDryRun(
                    executablePath: executablePath,
                    onLogLine: onLogLine
                )
                guard !Task.isCancelled else { return }
                self.optimizePreview = preview
                self.optimizeScanning = false
            } catch {
                guard !Task.isCancelled else { return }
                self.optimizeScanning = false
                self.showNotice(L("获取优化项目预览失败：%@", error.localizedDescription))
            }
        }
    }

    func requestRunOptimize(configStore: ConfigStore) {
        guard optimizePreview != nil, !isBusy else { return }
        if !pendingOptimizeConfirm {
            armConfirmation { [weak self] in self?.pendingOptimizeConfirm = true }
            return
        }
        confirmRunOptimize(configStore: configStore)
    }

    func confirmRunOptimize(configStore: ConfigStore) {
        guard case .available(let executablePath, _) = moleAvailability, !isBusy else { return }
        clearAllConfirmations()
        optimizeRunning = true
        optimizeProgressDetail = ""
        optimizeFinishedMessage = nil
        appendMoleLog("\n$ sudo mo optimize\n")

        activeTask = Task { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                let filtered = Self.stripAuthSentinels(chunk)
                guard !filtered.isEmpty else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.appendMoleLog(filtered)
                    if let hint = MoleModuleParsers.parseCleanProgressHint(filtered) {
                        self.optimizeProgressDetail = hint
                    }
                }
            }
            do {
                let result = try await self.moleBridge.runPrivilegedMole(
                    executablePath: executablePath,
                    arguments: ["optimize"],
                    promptMessage: L("请输入管理员密码以执行系统优化"),
                    timeoutSeconds: 240,
                    onLogLine: onLogLine
                )
                guard !Task.isCancelled else { return }
                self.optimizeRunning = false
                self.optimizeProgressDetail = ""

                if result.exitCode == 125 || result.output.contains("PRISMKIT_AUTH_CANCELED") {
                    self.showNotice(L("已取消管理员授权"))
                    return
                }
                if result.exitCode == 126 || result.output.contains("PRISMKIT_AUTH_FAILED") {
                    self.showNotice(L("管理员密码不正确，请重试"))
                    return
                }

                let cleanedOutput = MoleOutputParser.stripANSI(result.output)
                let executedTasks = cleanedOutput.contains("➤")
                    || cleanedOutput.lowercased().contains("applied")
                    || cleanedOutput.lowercased().contains("unchanged")

                if result.exitCode != 0 && !executedTasks {
                    let detail = Self.lastMeaningfulOutputLine(cleanedOutput)
                    self.showNotice(detail.isEmpty
                        ? L("系统优化未完成（状态码 %ld）", Int(result.exitCode))
                        : L("系统优化未完成：%@", detail))
                    return
                }

                if result.exitCode != 0 {
                    self.optimizeFinishedMessage = L("优化已执行，部分项目未完成，可查看终端日志")
                    self.showNotice(L("优化已执行，部分项目未能修改"))
                } else {
                    self.optimizeFinishedMessage = L("系统优化已完成")
                    self.showNotice(L("系统优化已完成"))
                }

                configStore.config.cleaner.recordRun(CleanerHistoryEntry(
                    id: UUID().uuidString,
                    date: Date(),
                    module: CleanerModule.optimize.rawValue,
                    summary: L("执行系统优化"),
                    removedItems: self.optimizePreview?.sections.count ?? 0,
                    freedBytes: 0,
                    failedCount: result.exitCode == 0 ? 0 : 1,
                    deletionMode: .permanent
                ))
            } catch {
                guard !Task.isCancelled else { return }
                self.optimizeRunning = false
                self.optimizeProgressDetail = ""
                self.showNotice(L("无法执行 Mole：%@", error.localizedDescription))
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
        guard case .available(let executablePath, _) = moleAvailability, !isBusy else { return }
        cancelAll()
        clearAllConfirmations()
        slimScanning = true
        lastSlimReport = nil
        appendMoleLog("\n$ mo slim --dry-run --debug\n")

        activeTask = Task { [weak self] in
            guard let self else { return }
            let onLogLine: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor [weak self] in
                    self?.appendMoleLog(chunk)
                }
            }
            do {
                let preview = try await self.moleBridge.runSlimDryRun(
                    executablePath: executablePath,
                    onLogLine: onLogLine
                )
                guard !Task.isCancelled else { return }
                self.slimPreview = preview
                self.selectedSlimAppIDs = Set(preview.apps.filter { !self.isSlimAppRunning($0) }.map(\.id))
                self.slimHasScanned = true
                self.slimScanning = false
            } catch {
                guard !Task.isCancelled else { return }
                self.slimScanning = false
                self.showNotice(L("扫描可瘦身应用失败：%@", error.localizedDescription))
            }
        }
    }

    func toggleSlimApp(_ app: MoleSlimApp) {
        guard !isBusy else { return }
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
        let target = CleanerByteCalculator.standardizedPath(app.appPath)
        let bundleID = Bundle(path: target)?.bundleIdentifier?.lowercased()
        return NSWorkspace.shared.runningApplications.contains { running in
            guard !running.isTerminated else { return false }
            if let bundlePath = running.bundleURL?.path,
               CleanerByteCalculator.standardizedPath(bundlePath) == target
            {
                return true
            }
            if let bundleID,
               let runningID = running.bundleIdentifier?.lowercased(),
               runningID == bundleID
            {
                return true
            }
            return false
        }
    }

    func quitSlimApp(_ app: MoleSlimApp) {
        let target = CleanerByteCalculator.standardizedPath(app.appPath)
        let bundleID = Bundle(path: target)?.bundleIdentifier?.lowercased()
        for running in NSWorkspace.shared.runningApplications where !running.isTerminated {
            let pathMatch = running.bundleURL.map { CleanerByteCalculator.standardizedPath($0.path) == target } ?? false
            let idMatch = bundleID != nil && running.bundleIdentifier?.lowercased() == bundleID
            if pathMatch || idMatch {
                running.terminate()
            }
        }
        showNotice(L("已向 %@ 发送退出请求", app.name))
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
        guard !selectedSlimApps.isEmpty, !isBusy else { return }
        if !pendingSlimConfirm {
            armConfirmation { [weak self] in self?.pendingSlimConfirm = true }
            return
        }
        confirmSlimSelected(configStore: configStore)
    }

    func confirmSlimSelected(configStore: ConfigStore) {
        let targets = selectedSlimApps
        guard !targets.isEmpty, !isBusy else { return }
        clearAllConfirmations()
        slimRunning = true
        lastSlimReport = nil
        slimCompletedCount = 0
        slimTotalCount = targets.count
        slimProgressTarget = targets.first?.name ?? ""
        slimProgressStage = L("准备中…")
        Log.cleaner.notice("cleaner.slim started count=\(targets.count, privacy: .public)")

        activeTask = Task { [weak self] in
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

            let report = await Task.detached(priority: .utility) {
                await AppSlimmer.slimApps(targets, onProgress: progress)
            }.value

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
        historyLoading = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let sessions = try await self.moleBridge.runHistory(executablePath: executablePath, limit: 80)
                self.moleHistorySessions = sessions
                self.historyLoading = false
            } catch {
                self.historyLoading = false
            }
        }
    }

    // MARK: - 取消与白名单管理

    func cancelAll() {
        activeTask?.cancel()
        activeTask = nil
        moleBridge.cancel()
        clearAllConfirmations()

        updatingMole = false
        cleanSystemRunning = false
        uninstallLoadingList = false
        uninstallLoadingPlan = false
        uninstallCleaning = false
        installerScanning = false
        installerCleaning = false
        purgeScanning = false
        purgeCleaning = false
        analyzeScanning = false
        optimizeScanning = false
        optimizeRunning = false
        optimizeProgressDetail = ""
        slimScanning = false
        slimRunning = false

        switch phase {
        case .installing:
            phase = .idle
        case .scanning, .cleaning:
            phase = molePreview != nil ? .ready : .idle
        case .idle, .ready, .completed:
            break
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
        guard let preview = molePreview else { return }
        let removed = preview.items.filter { item in
            guard let itemPath = item.path else { return false }
            return MoleWhitelistStore.matches(path: itemPath, pattern: pattern)
        }
        guard !removed.isEmpty else { return }
        let removedIDs = Set(removed.map(\.id))
        let remaining = preview.items.filter { !removedIDs.contains($0.id) }
        selectedItemIDs.subtract(removedIDs)
        let newTotal = CleanerByteCalculator.netBytes(for: remaining)
        molePreview = MolePreviewResult(
            items: remaining,
            estimatedTotalBytes: newTotal,
            rawOutput: preview.rawOutput,
            skippedSystemCount: preview.skippedSystemCount
        )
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
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(moleLiveLog, forType: .string)
        showNotice(L("已复制终端日志"))
    }

    func clearTerminalLog() {
        moleLiveLog = ""
    }

    // MARK: - 内部状态辅助

    private func appendMoleLog(_ chunk: String) {
        moleLiveLog.append(chunk)
        if moleLiveLog.count > 96_000 {
            moleLiveLog = String(moleLiveLog.suffix(64_000))
        }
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
        pendingSystemCleanConfirm = false
        pendingUninstallConfirm = false
        pendingInstallerConfirm = false
        pendingPurgeConfirm = false
        pendingAnalyzeTrashPath = nil
        pendingOptimizeConfirm = false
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: item)
    }
}
