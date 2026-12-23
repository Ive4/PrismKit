// SPDX-License-Identifier: MIT

import AppKit
import Foundation

/// 独立终端日志存储：节流合并 brew / mise 命令流式输出。
@MainActor
final class AppUpdateLogStore: ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var hasLogs = false

    private var pendingBuffer = ""
    private var flushWorkItem: DispatchWorkItem?

    func append(_ chunk: String) {
        let cleaned = MoleOutputParser.stripANSI(chunk)
        guard !cleaned.isEmpty else { return }
        pendingBuffer.append(cleaned)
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

struct PendingMigrationConfirmation: Identifiable, Equatable {
    var id: String { "\(app.id)->\(match.entry.token)" }
    let app: DiscoveredLocalApp
    let match: BrewCaskMatch
    let isRunning: Bool
    let isDowngrade: Bool
}

struct PendingRunningAppUpgradeConfirmation: Identifiable, Equatable {
    let id = UUID()
    let items: [UnifiedUpdateItem]
    let runningItems: [UnifiedUpdateItem]
    let runningAppNames: [String]
}

private struct QueuedUpgradeJob {
    let item: UnifiedUpdateItem
    let greedy: Bool
    let quitIfRunning: Bool
}

@MainActor
final class AppUpdateController: ObservableObject {
    static let shared = AppUpdateController()
    private(set) static var isInstantiated = false
    static let focusSearchNotification = Notification.Name("PrismKitAppUpdateFocusSearch")

    let bridge = AppUpdateCLIBridge()
    let logStore = AppUpdateLogStore()

    @Published var sidebarTab: AppUpdateSidebarTab = .updates
    @Published var manualCaskPickerApp: DiscoveredLocalApp?
    @Published var notice: String?
    @Published var noticeTint: Bool = false // false=info, true=error

    // MARK: - 工具链状态

    @Published var brewAvailability: ToolChainAvailability = .notFound
    @Published var miseAvailability: ToolChainAvailability = .notFound
    @Published var masAvailability: ToolChainAvailability = .notFound
    @Published var isProbingToolchains = false
    @Published var hasLoadedOnce = false
    @Published var toolchainInstallStates: [AppUpdateToolchainKind: ToolchainInstallState] = [:]

    // MARK: - 加载与执行状态

    @Published var isRefreshing = false
    @Published var isSyncingBrewIndex = false
    @Published var isUpgrading = false
    @Published var upgradeProgressText = ""
    @Published var upgradeCompleted = 0
    @Published var upgradeTotal = 0
    @Published var itemUpgradeStates: [String: AppUpgradeItemState] = [:]

    @Published var isMigrating = false
    @Published var migrationProgressText = ""
    @Published var migrationCompleted = 0
    @Published var migrationTotal = 0

    @Published var isRunningMaintenance = false

    // MARK: - 数据模型

    @Published var brewOutdated: [BrewOutdatedItem] = []
    @Published var brewInstalled: [BrewInstalledPackage] = []
    @Published var miseTools: [MiseToolItem] = []
    @Published var masOutdated: [MasOutdatedItem] = []
    @Published var localApps: [DiscoveredLocalApp] = []
    @Published var catalogEntries: [BrewCaskCatalogEntry] = []
    private var catalogIndex = BrewCaskIndex(entries: [])
    @Published var manualCaskOverrides: [String: String] = [:]

    // MARK: - 选择与筛选

    @Published var updatesSearchText = ""
    @Published var updatesSourceFilter: AppUpdateSourceFilter = .all
    @Published var selectedUpdateIDs: Set<String> = []
    @Published var pendingRunningAppUpgradeConfirm: PendingRunningAppUpgradeConfirmation?
    @Published var lastUpgradeSummary: AppUpdateRunSummary?

    @Published var migrateSearchText = ""
    @Published var migrateFilter: AppMigrateFilter = .convertible
    @Published var selectedMigrateAppIDs: Set<String> = []
    @Published var pendingMigrationConfirm: PendingMigrationConfirmation?
    @Published var pendingBatchMigrateConfirm = false
    @Published var pendingUpgradeAllConfirm = false
    @Published var pendingCleanAllOrphanedConfirm = false
    @Published var lastMigrationSummary: AppUpdateRunSummary?

    @Published var homebrewSearchText = ""
    @Published var homebrewFilter: BrewInstalledFilter = .all

    @Published var miseSearchText = ""
    @Published var miseOnlyOutdated = false

    private var tasks: [AppUpdateTaskSlot: Task<Void, Never>] = [:]
    private var toolchainTasks: [AppUpdateToolchainKind: Task<Void, Never>] = [:]
    private var terminalActivationObserver: NSObjectProtocol?
    private weak var terminalInstallConfigStore: ConfigStore?
    private var lastRefreshAt: CFAbsoluteTime = 0
    private var noticeTask: Task<Void, Never>?

    private var brewUpgradeQueue: [QueuedUpgradeJob] = []
    private var miseUpgradeQueue: [QueuedUpgradeJob] = []
    private var masUpgradeQueue: [QueuedUpgradeJob] = []
    private var brewUpgradeWorker: Task<Void, Never>?
    private var miseUpgradeWorker: Task<Void, Never>?
    private var masUpgradeWorker: Task<Void, Never>?
    private var brewPrefetchTasks: [String: Task<Void, Never>] = [:]
    private var prefetchedBrewIDs: Set<String> = []
    private var cancelledUpgradeItemIDs: Set<String> = []
    private var batchSucceededCount = 0
    private var batchFailedItems: [String] = []
    private var batchWasCancelled = false
    private weak var activeUpgradeConfigStore: ConfigStore?

    private init() {
        Self.isInstantiated = true
    }

    init(forTesting: Bool) {
        _ = forTesting
    }

    // MARK: - 计算属性

    var isAnyToolchainInstalling: Bool {
        toolchainInstallStates.values.contains(where: \.isInstalling)
    }

    func isInstallingToolchain(_ kind: AppUpdateToolchainKind) -> Bool {
        toolchainInstallStates[kind]?.isInstalling == true
    }

    var isBusy: Bool {
        isRefreshing || isSyncingBrewIndex || isUpgrading || isMigrating || isRunningMaintenance || isAnyToolchainInstalling
    }

    var isScanningOrMaintaining: Bool {
        isRefreshing || isSyncingBrewIndex || isMigrating || isRunningMaintenance || isAnyToolchainInstalling
    }

    var activeUpgradeCount: Int {
        itemUpgradeStates.values.filter(\.isActive).count
    }

    var queuedUpgradeCount: Int {
        itemUpgradeStates.values.filter {
            if case .queued = $0 { return true }
            return false
        }.count
    }

    func upgradeState(for id: String) -> AppUpgradeItemState? {
        itemUpgradeStates[id]
    }

    func isItemUpgradeActive(_ id: String) -> Bool {
        itemUpgradeStates[id]?.isActive == true
    }

    var ignoredCaskUpdates: [BrewOutdatedItem] {
        let ignored = ConfigStore.shared.config.appUpdate.ignoredCaskVersions
        return brewOutdated.filter { $0.kind == .cask && ignored[$0.name] == $0.currentVersion }
    }

    var unifiedUpdates: [UnifiedUpdateItem] {
        Self.buildUnifiedUpdates(
            brewOutdated: brewOutdated,
            brewInstalled: brewInstalled,
            miseTools: miseTools,
            catalogIndex: catalogIndex,
            includeBump: ConfigStore.shared.config.appUpdate.miseIncludeBump,
            masOutdated: masOutdated,
            ignoredCaskVersions: ConfigStore.shared.config.appUpdate.ignoredCaskVersions
        )
    }

    static func buildUnifiedUpdates(
        brewOutdated: [BrewOutdatedItem],
        brewInstalled: [BrewInstalledPackage],
        miseTools: [MiseToolItem],
        catalogIndex: BrewCaskIndex,
        includeBump: Bool,
        masOutdated: [MasOutdatedItem] = [],
        ignoredCaskVersions: [String: String] = [:]
    ) -> [UnifiedUpdateItem] {
        var brewByKey: [String: BrewInstalledPackage] = [:]
        for pkg in brewInstalled {
            brewByKey[pkg.id] = pkg
        }

        var items: [UnifiedUpdateItem] = []
        for item in brewOutdated {
            let pkg = brewByKey[item.id]
            // 跳过应用本体已从本机删除的残留 Cask，避免误升级并重新装回已删除软件
            if pkg?.isAppMissing == true {
                continue
            }
            // 跳过用户显式忽略的 Cask 目标版本；出现更新版本后自动重新显示。
            if item.kind == .cask, ignoredCaskVersions[item.name] == item.currentVersion {
                continue
            }
            let friendlyName: String = {
                if let pkg, !pkg.displayName.isEmpty { return pkg.displayName }
                if item.kind == .cask, let entry = catalogIndex.entry(forToken: item.name) {
                    return entry.primaryName
                }
                return item.displayName
            }()
            let appPath = pkg?.appPaths.first ?? item.appPath
            let autoUpdates = pkg?.autoUpdates ?? item.autoUpdates
            let desc = pkg?.desc ?? item.desc
            let homepage = pkg?.homepage ?? item.homepage

            items.append(UnifiedUpdateItem(
                id: item.id,
                source: item.kind == .cask ? .brewCask(name: item.name) : .brewFormula(name: item.name),
                title: friendlyName,
                identifier: item.name,
                currentVersion: item.installedVersionSummary,
                latestVersion: item.currentVersion,
                detail: desc,
                badgeText: item.kind.shortBadge,
                tint: item.kind == .cask ? .blue : .orange,
                pinned: item.pinned,
                autoUpdates: autoUpdates,
                appPath: appPath,
                homepage: homepage
            ))
        }

        var seenMiseKeys: Set<String> = []
        for tool in miseTools where tool.isOutdated {
            let targetVer = includeBump ? (tool.bumpVersion ?? tool.latestVersion) : tool.latestVersion
            guard let targetVer, !targetVer.isEmpty, targetVer != tool.version else { continue }
            let key = "mise:\(tool.name)"
            guard seenMiseKeys.insert(key).inserted else { continue }
            items.append(UnifiedUpdateItem(
                id: key,
                source: .mise(name: tool.name, useBump: includeBump && tool.bumpVersion != nil),
                title: tool.name,
                identifier: tool.requestedVersion.map { "mise · \($0)" } ?? "mise",
                currentVersion: tool.version,
                latestVersion: targetVer,
                detail: tool.sourceDisplay,
                badgeText: "mise",
                tint: .purple,
                pinned: false,
                autoUpdates: false,
                appPath: nil,
                homepage: nil
            ))
        }

        for app in masOutdated {
            items.append(UnifiedUpdateItem(
                id: app.id,
                source: .mas(appID: app.appID, name: app.name),
                title: app.name,
                identifier: "App Store · \(app.appID)",
                currentVersion: app.installedVersion,
                latestVersion: app.latestVersion,
                detail: L("Mac App Store 应用"),
                badgeText: "App Store",
                tint: .indigo,
                pinned: false,
                autoUpdates: false,
                appPath: nil,
                homepage: nil
            ))
        }
        return items
    }

    var orphanedBrewCasks: [BrewInstalledPackage] {
        brewInstalled.filter(\.isAppMissing)
    }

    var filteredUnifiedUpdates: [UnifiedUpdateItem] {
        let query = updatesSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return unifiedUpdates.filter { item in
            switch updatesSourceFilter {
            case .all:
                break
            case .brewCask:
                guard case .brewCask = item.source else { return false }
            case .brewFormula:
                guard case .brewFormula = item.source else { return false }
            case .mise:
                guard case .mise = item.source else { return false }
            case .mas:
                guard case .mas = item.source else { return false }
            }
            guard !query.isEmpty else { return true }
            return item.title.lowercased().contains(query)
                || item.identifier.lowercased().contains(query)
                || (item.detail ?? "").lowercased().contains(query)
        }
    }

    var upgradeableUpdateIDs: Set<String> {
        Set(unifiedUpdates.filter { !$0.pinned }.map(\.id))
    }

    var selectedUpgradeItems: [UnifiedUpdateItem] {
        let valid = selectedUpdateIDs
        return unifiedUpdates.filter { valid.contains($0.id) && !$0.pinned }
    }

    var actionableSelectedUpgradeItems: [UnifiedUpdateItem] {
        selectedUpgradeItems.filter { !isItemUpgradeActive($0.id) }
    }

    var convertibleApps: [DiscoveredLocalApp] {
        localApps.filter {
            if case .convertible = $0.origin { return true }
            return false
        }
    }

    var brewManagedAppsCount: Int {
        localApps.filter {
            if case .brewCask = $0.origin { return true }
            return false
        }.count
    }

    var appStoreAppsCount: Int {
        localApps.filter {
            if case .appStore = $0.origin { return true }
            return false
        }.count
    }

    var unmatchedAppsCount: Int {
        localApps.filter {
            if case .unmatched = $0.origin { return true }
            return false
        }.count
    }

    var filteredLocalApps: [DiscoveredLocalApp] {
        let query = migrateSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return localApps.filter { app in
            switch migrateFilter {
            case .convertible:
                guard case .convertible = app.origin else { return false }
            case .brewManaged:
                guard case .brewCask = app.origin else { return false }
            case .appStore:
                guard case .appStore = app.origin else { return false }
            case .unmatched:
                guard case .unmatched = app.origin else { return false }
            case .all:
                break
            }
            guard !query.isEmpty else { return true }
            if app.name.lowercased().contains(query)
                || app.bundleID.lowercased().contains(query)
                || app.bundleFilename.lowercased().contains(query) {
                return true
            }
            if case .convertible(let match) = app.origin,
               match.entry.token.lowercased().contains(query) {
                return true
            }
            if case .brewCask(let token, _, _) = app.origin,
               token.lowercased().contains(query) {
                return true
            }
            return false
        }
    }

    var filteredHomebrewPackages: [BrewInstalledPackage] {
        let query = homebrewSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return brewInstalled.filter { pkg in
            switch homebrewFilter {
            case .all:
                break
            case .cask:
                guard pkg.kind == .cask else { return false }
            case .formula:
                guard pkg.kind == .formula else { return false }
            case .missingApp:
                guard pkg.isAppMissing else { return false }
            }
            guard !query.isEmpty else { return true }
            return pkg.displayName.lowercased().contains(query)
                || pkg.name.lowercased().contains(query)
                || (pkg.desc ?? "").lowercased().contains(query)
        }
    }

    var filteredMiseTools: [MiseToolItem] {
        let query = miseSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return miseTools.filter { tool in
            if miseOnlyOutdated && !tool.isOutdated {
                return false
            }
            guard !query.isEmpty else { return true }
            return tool.name.lowercased().contains(query)
                || tool.version.lowercased().contains(query)
                || tool.sourceDisplay.lowercased().contains(query)
        }
    }

    var miseBrokenOrInactiveCount: Int {
        miseTools.filter { !$0.active || $0.broken || !$0.installed }.count
    }

    // MARK: - 生命周期与刷新

    func refreshIfNeeded(configStore: ConfigStore) {
        let now = CFAbsoluteTimeGetCurrent()
        if !hasLoadedOnce {
            refreshAll(configStore: configStore, syncBrewIndex: configStore.config.appUpdate.syncBrewBeforeCheck)
            return
        }
        if now - lastRefreshAt > 300 && !isBusy {
            refreshAll(configStore: configStore, syncBrewIndex: false)
        }
    }

    func probeToolchains(configStore: ConfigStore) {
        let cfg = configStore.config.appUpdate
        isProbingToolchains = true
        launchTask(slot: .probe) { [weak self] in
            guard let self else { return }
            async let brew = self.bridge.probeBrew(customPath: cfg.customBrewPath)
            async let mise = self.bridge.probeMise(customPath: cfg.customMisePath)
            async let mas = self.bridge.probeMas(customPath: cfg.customMasPath)
            let (brewRes, miseRes, masRes) = await (brew, mise, mas)
            guard !Task.isCancelled else { return }
            self.brewAvailability = brewRes
            self.miseAvailability = miseRes
            self.masAvailability = masRes
            self.isProbingToolchains = false
        }
    }

    // MARK: - 工具链一键安装（Homebrew / mise / mas）

    func installToolchain(
        _ kind: AppUpdateToolchainKind,
        configStore: ConfigStore,
        openTerminalHandler: ((URL) -> Bool)? = nil
    ) {
        guard !isInstallingToolchain(kind) else { return }
        switch kind {
        case .brew:
            do {
                let scriptURL = try AppUpdateCLIBridge.writeHomebrewLauncherScript()
                let opened: Bool
                if let openTerminalHandler {
                    opened = openTerminalHandler(scriptURL)
                } else {
                    opened = NSWorkspace.shared.open(scriptURL)
                }
                if opened {
                    toolchainInstallStates[.brew] = .waitingInTerminal(command: AppUpdateCLIBridge.homebrewOfficialInstallCommand)
                    installTerminalActivationObserver(configStore: configStore)
                    showNotice(L("已在「终端」中打开 Homebrew 安装脚本，完成后切回 PrismKit 将自动检测"))
                } else {
                    let cmd = AppUpdateCLIBridge.homebrewOfficialInstallCommand
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(cmd, forType: .string)
                    if openTerminalHandler == nil,
                       let termURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                        NSWorkspace.shared.openApplication(at: termURL, configuration: NSWorkspace.OpenConfiguration())
                    }
                    toolchainInstallStates[.brew] = .waitingInTerminal(command: cmd)
                    installTerminalActivationObserver(configStore: configStore)
                    showNotice(L("已复制 Homebrew 安装命令并打开终端，请粘贴执行"))
                }
            } catch {
                toolchainInstallStates[.brew] = .failed(
                    message: error.localizedDescription,
                    commandToCopy: AppUpdateCLIBridge.homebrewOfficialInstallCommand
                )
            }

        case .mise:
            let brewPath = brewAvailability.executablePath ?? AppUpdateCLIBridge.resolveBrewExecutable(customPath: configStore.config.appUpdate.customBrewPath)
            toolchainInstallStates[.mise] = .installing(status: brewPath != nil ? L("正在通过 Homebrew 安装 mise…") : L("正在下载官方 mise 安装脚本…"))
            toolchainTasks[.mise]?.cancel()
            toolchainTasks[.mise] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.toolchainTasks[.mise] = nil }
                do {
                    let avail = try await self.bridge.installMise(
                        brewPath: brewPath,
                        taskKey: "install-toolchain-mise",
                        onStatus: { [weak self] status in
                            Task { @MainActor [weak self] in
                                self?.toolchainInstallStates[.mise] = .installing(status: status)
                            }
                        },
                        onLogLine: { [weak self] line in
                            Task { @MainActor [weak self] in self?.logStore.append(line) }
                        }
                    )
                    guard !Task.isCancelled else { return }
                    self.miseAvailability = avail
                    self.toolchainInstallStates.removeValue(forKey: .mise)
                    self.showNotice(L("mise 安装完成，正在刷新工具列表…"))
                    self.refreshAll(configStore: configStore, syncBrewIndex: false)
                } catch AppUpdateCLIError.cancelled {
                    self.toolchainInstallStates.removeValue(forKey: .mise)
                } catch is CancellationError {
                    self.toolchainInstallStates.removeValue(forKey: .mise)
                } catch {
                    self.toolchainInstallStates[.mise] = .failed(
                        message: error.localizedDescription,
                        commandToCopy: brewPath != nil ? "brew install mise" : AppUpdateCLIBridge.miseOfficialInstallCommand
                    )
                    self.showNotice(error.localizedDescription, isError: true)
                }
            }

        case .mas:
            guard let brewPath = brewAvailability.executablePath ?? AppUpdateCLIBridge.resolveBrewExecutable(customPath: configStore.config.appUpdate.customBrewPath) else {
                let msg = AppUpdateCLIBridge.masMissingBrewErrorMessage()
                toolchainInstallStates[.mas] = .failed(
                    message: msg,
                    commandToCopy: AppUpdateCLIBridge.masBrewInstallCommand
                )
                showNotice(msg, isError: true)
                return
            }
            toolchainInstallStates[.mas] = .installing(status: L("正在通过 Homebrew 安装 mas…"))
            toolchainTasks[.mas]?.cancel()
            toolchainTasks[.mas] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.toolchainTasks[.mas] = nil }
                do {
                    let avail = try await self.bridge.installMas(
                        brewPath: brewPath,
                        taskKey: "install-toolchain-mas",
                        onStatus: { [weak self] status in
                            Task { @MainActor [weak self] in
                                self?.toolchainInstallStates[.mas] = .installing(status: status)
                            }
                        },
                        onLogLine: { [weak self] line in
                            Task { @MainActor [weak self] in self?.logStore.append(line) }
                        }
                    )
                    guard !Task.isCancelled else { return }
                    self.masAvailability = avail
                    self.toolchainInstallStates.removeValue(forKey: .mas)
                    self.showNotice(L("mas 安装完成，正在检查 App Store 更新…"))
                    self.refreshAll(configStore: configStore, syncBrewIndex: false)
                } catch AppUpdateCLIError.cancelled {
                    self.toolchainInstallStates.removeValue(forKey: .mas)
                } catch is CancellationError {
                    self.toolchainInstallStates.removeValue(forKey: .mas)
                } catch {
                    self.toolchainInstallStates[.mas] = .failed(
                        message: error.localizedDescription,
                        commandToCopy: AppUpdateCLIBridge.masBrewInstallCommand
                    )
                    self.showNotice(error.localizedDescription, isError: true)
                }
            }
        }
    }

    func cancelToolchainInstall(_ kind: AppUpdateToolchainKind) {
        toolchainTasks[kind]?.cancel()
        toolchainTasks[kind] = nil
        toolchainInstallStates.removeValue(forKey: kind)
        if kind == .brew {
            removeTerminalActivationObserver()
        }
        let taskKey = "install-toolchain-\(kind.rawValue)"
        Task { await bridge.cancel(taskKey: taskKey) }
    }

    func dismissToolchainInstallState(_ kind: AppUpdateToolchainKind) {
        toolchainInstallStates.removeValue(forKey: kind)
        if kind == .brew {
            removeTerminalActivationObserver()
        }
    }

    func reprobeAfterTerminalInstall(configStore: ConfigStore, userInitiated: Bool = false) {
        let cfg = configStore.config.appUpdate
        Task { @MainActor [weak self] in
            guard let self else { return }
            let brewRes = await self.bridge.probeBrew(customPath: cfg.customBrewPath)
            self.brewAvailability = brewRes
            if brewRes.isAvailable {
                self.toolchainInstallStates.removeValue(forKey: .brew)
                self.removeTerminalActivationObserver()
                self.showNotice(L("已检测到 Homebrew，正在刷新列表…"))
                self.refreshAll(configStore: configStore, syncBrewIndex: false)
            } else if userInitiated {
                self.showNotice(L("暂未检测到 Homebrew，请确认终端安装是否已完成"), isError: true)
            }
        }
    }

    private func installTerminalActivationObserver(configStore: ConfigStore) {
        removeTerminalActivationObserver()
        terminalInstallConfigStore = configStore
        terminalActivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let configStore = self.terminalInstallConfigStore else { return }
                if case .waitingInTerminal = self.toolchainInstallStates[.brew] {
                    self.reprobeAfterTerminalInstall(configStore: configStore, userInitiated: false)
                }
            }
        }
    }

    private func removeTerminalActivationObserver() {
        if let observer = terminalActivationObserver {
            NotificationCenter.default.removeObserver(observer)
            terminalActivationObserver = nil
        }
        terminalInstallConfigStore = nil
    }

    func refreshAll(
        configStore: ConfigStore,
        syncBrewIndex: Bool = false,
        forceRemoteCatalog: Bool = false
    ) {
        clearConfirmations()
        cancel(slot: .refreshAll)
        isRefreshing = true
        lastRefreshAt = CFAbsoluteTimeGetCurrent()
        let cfg = configStore.config.appUpdate

        var mergedOverrides = cfg.manualCaskOverrides
        for (path, token) in self.manualCaskOverrides {
            mergedOverrides[path] = token
        }
        self.manualCaskOverrides = mergedOverrides

        launchTask(slot: .refreshAll) { [weak self] in
            guard let self else { return }
            async let brewProbe = self.bridge.probeBrew(customPath: cfg.customBrewPath)
            async let miseProbe = self.bridge.probeMise(customPath: cfg.customMisePath)
            async let masProbe = self.bridge.probeMas(customPath: cfg.customMasPath)
            async let catalogTask = BrewCaskCatalogLoader.loadCatalog(forceRemoteRefresh: forceRemoteCatalog)

            let (brewAvail, miseAvail, masAvail, catalog) = await (brewProbe, miseProbe, masProbe, catalogTask)
            guard !Task.isCancelled else { return }
            self.brewAvailability = brewAvail
            self.miseAvailability = miseAvail
            self.masAvailability = masAvail
            self.catalogEntries = catalog
            self.catalogIndex = BrewCaskIndex(entries: catalog)

            if syncBrewIndex, case .available(let brewPath, _) = brewAvail {
                self.isSyncingBrewIndex = true
                self.logStore.append("\n$ brew update\n")
                _ = try? await self.bridge.runStreamingCommand(
                    executablePath: brewPath,
                    arguments: ["update"],
                    taskKey: "refresh-brew-update",
                    noAutoUpdate: false,
                    onLogLine: { [weak self] line in
                        Task { @MainActor [weak self] in self?.logStore.append(line) }
                    }
                )
                self.isSyncingBrewIndex = false
                if Task.isCancelled { return }
                let refreshedCatalog = await BrewCaskCatalogLoader.loadCatalog(forceRemoteRefresh: false)
                if !refreshedCatalog.isEmpty {
                    self.catalogEntries = refreshedCatalog
                    self.catalogIndex = BrewCaskIndex(entries: refreshedCatalog)
                }
            }

            var loadedOutdated: [BrewOutdatedItem] = []
            var loadedInstalled: [BrewInstalledPackage] = []
            var loadedMise: [MiseToolItem] = []
            var loadedMas: [MasOutdatedItem] = []

            await withTaskGroup(of: Void.self) { group in
                if case .available(let brewPath, _) = brewAvail {
                    group.addTask {
                        do {
                            let outdated = try await self.bridge.fetchBrewOutdated(
                                brewPath: brewPath,
                                greedy: cfg.includeGreedyCasks,
                                taskKey: "refresh-brew-outdated"
                            )
                            await MainActor.run { loadedOutdated = outdated }
                        } catch {
                            await MainActor.run {
                                self.logStore.append("[brew outdated] \(error.localizedDescription)\n")
                            }
                        }
                    }
                    group.addTask {
                        do {
                            let installed = try await self.bridge.fetchBrewInstalledPackages(
                                brewPath: brewPath,
                                taskKey: "refresh-brew-installed"
                            )
                            await MainActor.run { loadedInstalled = installed }
                        } catch {
                            await MainActor.run {
                                self.logStore.append("[brew info] \(error.localizedDescription)\n")
                            }
                        }
                    }
                }

                if case .available(let misePath, _) = miseAvail {
                    group.addTask {
                        do {
                            let tools = try await self.bridge.fetchMiseTools(
                                misePath: misePath,
                                includeBump: cfg.miseIncludeBump,
                                taskKey: "refresh-mise"
                            )
                            await MainActor.run { loadedMise = tools }
                        } catch {
                            await MainActor.run {
                                self.logStore.append("[mise] \(error.localizedDescription)\n")
                            }
                        }
                    }
                }

                if case .available(let masPath, _) = masAvail {
                    group.addTask {
                        do {
                            let outdated = try await self.bridge.fetchMasOutdated(
                                masPath: masPath,
                                taskKey: "refresh-mas"
                            )
                            await MainActor.run { loadedMas = outdated }
                        } catch {
                            await MainActor.run {
                                self.logStore.append("[mas] \(error.localizedDescription)\n")
                            }
                        }
                    }
                }
            }

            guard !Task.isCancelled else { return }

            let overrides = self.manualCaskOverrides
            let index = self.catalogIndex
            let discoveredApps = await LocalAppDiscovery.discover(
                installedBrewCasks: loadedInstalled,
                catalogIndex: index,
                manualOverrides: overrides,
                measureSize: true
            )

            guard !Task.isCancelled else { return }
            self.brewOutdated = loadedOutdated
            self.brewInstalled = loadedInstalled
            self.miseTools = loadedMise
            self.masOutdated = loadedMas
            self.localApps = discoveredApps
            self.hasLoadedOnce = true
            self.isRefreshing = false
            configStore.config.appUpdate.lastCheckedAt = Date()

            if self.homebrewFilter == .missingApp && self.orphanedBrewCasks.isEmpty {
                self.homebrewFilter = .all
            }
            if self.updatesSourceFilter == .mas && !masAvail.isAvailable && loadedMas.isEmpty {
                self.updatesSourceFilter = .all
            }

            // 自动勾选非锁定待升级项与可转换且高精度匹配的应用
            let validUpdateIDs = Set(self.unifiedUpdates.filter { !$0.pinned }.map(\.id))
            self.selectedUpdateIDs = validUpdateIDs

            let convertibleIDs = Set(discoveredApps.compactMap { app -> String? in
                if case .convertible(let match) = app.origin, match.confidence >= .exactAppName {
                    return app.id
                }
                return nil
            })
            self.selectedMigrateAppIDs = self.selectedMigrateAppIDs.intersection(Set(discoveredApps.map(\.id)))
            if self.selectedMigrateAppIDs.isEmpty {
                self.selectedMigrateAppIDs = convertibleIDs
            }

            Log.appUpdate.notice(
                "appUpdate.refresh done brewOutdated=\(loadedOutdated.count, privacy: .public) mise=\(loadedMise.count, privacy: .public) mas=\(loadedMas.count, privacy: .public) apps=\(discoveredApps.count, privacy: .public)"
            )
            if CleanerController.isInstantiated {
                CleanerController.shared.handleBrewPackagesRefreshed(
                    loadedInstalled,
                    appUpdateController: self,
                    configStore: configStore
                )
            }
        }
    }

    func runBrewUpdateAndRefresh(configStore: ConfigStore) {
        guard !isBusy else { return }
        refreshAll(configStore: configStore, syncBrewIndex: true, forceRemoteCatalog: true)
    }

    // MARK: - 忽略版本（Cask）

    func ignoreCaskVersion(token: String, version: String, configStore: ConfigStore) {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedVer = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty, !trimmedVer.isEmpty else { return }
        configStore.config.appUpdate.ignoredCaskVersions[trimmedToken] = trimmedVer
        selectedUpdateIDs.remove("cask:\(trimmedToken)")
        showNotice(L("已忽略 %@（%@），有新版本时会自动重新提醒", trimmedToken, trimmedVer))
    }

    func unignoreCaskVersion(token: String, configStore: ConfigStore) {
        configStore.config.appUpdate.ignoredCaskVersions.removeValue(forKey: token)
        showNotice(L("已恢复提醒 %@", token))
    }

    func clearIgnoredCaskVersions(configStore: ConfigStore) {
        configStore.config.appUpdate.ignoredCaskVersions.removeAll()
        showNotice(L("已恢复全部已忽略的 Cask 版本提醒"))
    }

    // MARK: - 升级队列操作（Brew / mise / mas 并行不锁死）

    func toggleUpdateSelection(_ item: UnifiedUpdateItem) {
        guard !item.pinned else { return }
        if selectedUpdateIDs.contains(item.id) {
            selectedUpdateIDs.remove(item.id)
        } else {
            selectedUpdateIDs.insert(item.id)
        }
    }

    func selectAllUpdates() {
        selectedUpdateIDs = upgradeableUpdateIDs
    }

    func deselectAllUpdates() {
        selectedUpdateIDs.removeAll()
    }

    func upgradeSingle(_ item: UnifiedUpdateItem, configStore: ConfigStore) {
        guard !item.pinned, !isScanningOrMaintaining, !isItemUpgradeActive(item.id) else { return }
        requestUpgrades([item], configStore: configStore)
    }

    func upgradeSelected(configStore: ConfigStore) {
        guard !isScanningOrMaintaining else { return }
        let items = actionableSelectedUpgradeItems
        guard !items.isEmpty else { return }
        requestUpgrades(items, configStore: configStore)
    }

    func retryUpgradeItem(_ item: UnifiedUpdateItem, configStore: ConfigStore) {
        itemUpgradeStates.removeValue(forKey: item.id)
        upgradeSingle(item, configStore: configStore)
    }

    private func requestUpgrades(_ items: [UnifiedUpdateItem], configStore: ConfigStore) {
        let runningMatches = items.filter { item in
            !runningApps(for: item).isEmpty
        }
        if !runningMatches.isEmpty {
            let names = runningMatches.map(\.title)
            pendingRunningAppUpgradeConfirm = PendingRunningAppUpgradeConfirmation(
                items: items,
                runningItems: runningMatches,
                runningAppNames: names
            )
            return
        }
        enqueueUpgrades(items, quitRunning: false, configStore: configStore)
    }

    func confirmRunningAppUpgrade(quitRunning: Bool, skipRunning: Bool, configStore: ConfigStore) {
        guard let confirm = pendingRunningAppUpgradeConfirm else { return }
        pendingRunningAppUpgradeConfirm = nil
        let targetItems: [UnifiedUpdateItem]
        if skipRunning {
            let runningIDs = Set(confirm.runningItems.map(\.id))
            targetItems = confirm.items.filter { !runningIDs.contains($0.id) }
        } else {
            targetItems = confirm.items
        }
        guard !targetItems.isEmpty else { return }
        enqueueUpgrades(targetItems, quitRunning: quitRunning, configStore: configStore)
    }

    func enqueueUpgrades(_ items: [UnifiedUpdateItem], quitRunning: Bool, configStore: ConfigStore) {
        let greedy = configStore.config.appUpdate.includeGreedyCasks
        var addedAny = false
        var addedBrew = false
        var addedMise = false
        var addedMas = false

        activeUpgradeConfigStore = configStore

        if !isUpgrading {
            batchSucceededCount = 0
            batchFailedItems = []
            batchWasCancelled = false
            upgradeCompleted = 0
            upgradeTotal = 0
            lastUpgradeSummary = nil
        }

        for item in items {
            guard !item.pinned, !isItemUpgradeActive(item.id) else { continue }
            cancelledUpgradeItemIDs.remove(item.id)
            itemUpgradeStates[item.id] = .queued
            upgradeTotal += 1
            addedAny = true

            let job = QueuedUpgradeJob(item: item, greedy: greedy, quitIfRunning: quitRunning)
            switch item.source {
            case .brewCask, .brewFormula:
                brewUpgradeQueue.append(job)
                addedBrew = true
            case .mise:
                miseUpgradeQueue.append(job)
                addedMise = true
            case .mas:
                masUpgradeQueue.append(job)
                addedMas = true
            }
        }

        guard addedAny else { return }
        syncUpgradeFlags()

        if addedBrew {
            scheduleBrewPrefetches()
            startBrewQueueWorkerIfNeeded()
        }
        if addedMise {
            startMiseQueueWorkerIfNeeded()
        }
        if addedMas {
            startMasQueueWorkerIfNeeded()
        }
    }

    func cancelUpgradeItem(id: String) {
        cancelledUpgradeItemIDs.insert(id)
        brewUpgradeQueue.removeAll { $0.item.id == id }
        miseUpgradeQueue.removeAll { $0.item.id == id }
        masUpgradeQueue.removeAll { $0.item.id == id }
        prefetchedBrewIDs.remove(id)
        if let fetchTask = brewPrefetchTasks.removeValue(forKey: id) {
            fetchTask.cancel()
        }
        itemUpgradeStates.removeValue(forKey: id)
        Task {
            await bridge.cancel(taskKey: "fetch:\(id)")
            await bridge.cancel(taskKey: "upgrade:\(id)")
        }
        scheduleBrewPrefetches()
        syncUpgradeFlags()
    }

    func cancelAllUpgrades() {
        batchWasCancelled = true
        for job in brewUpgradeQueue { cancelledUpgradeItemIDs.insert(job.item.id) }
        for job in miseUpgradeQueue { cancelledUpgradeItemIDs.insert(job.item.id) }
        for job in masUpgradeQueue { cancelledUpgradeItemIDs.insert(job.item.id) }
        brewUpgradeQueue.removeAll()
        miseUpgradeQueue.removeAll()
        masUpgradeQueue.removeAll()
        brewUpgradeWorker?.cancel()
        brewUpgradeWorker = nil
        miseUpgradeWorker?.cancel()
        miseUpgradeWorker = nil
        masUpgradeWorker?.cancel()
        masUpgradeWorker = nil
        for (_, task) in brewPrefetchTasks { task.cancel() }
        brewPrefetchTasks.removeAll()
        prefetchedBrewIDs.removeAll()

        for (id, state) in itemUpgradeStates where state.isActive {
            cancelledUpgradeItemIDs.insert(id)
            itemUpgradeStates.removeValue(forKey: id)
        }

        Task {
            await bridge.cancelMatching(prefix: "fetch:")
            await bridge.cancelMatching(prefix: "upgrade:")
        }
        syncUpgradeFlags()
        finalizeUpgradeBatchIfIdle()
    }

    private func syncUpgradeFlags() {
        let hasActiveWork = !brewUpgradeQueue.isEmpty
            || !miseUpgradeQueue.isEmpty
            || !masUpgradeQueue.isEmpty
            || brewUpgradeWorker != nil
            || miseUpgradeWorker != nil
            || masUpgradeWorker != nil
            || itemUpgradeStates.values.contains(where: \.isActive)
        isUpgrading = hasActiveWork
        if !hasActiveWork {
            upgradeProgressText = ""
        }
    }

    private func finalizeUpgradeBatchIfIdle() {
        syncUpgradeFlags()
        guard !isUpgrading else { return }
        guard batchSucceededCount > 0 || !batchFailedItems.isEmpty || batchWasCancelled else { return }
        lastUpgradeSummary = AppUpdateRunSummary(
            finishedAt: Date(),
            title: L("升级任务完成"),
            succeededCount: batchSucceededCount,
            failedItems: batchFailedItems,
            wasCancelled: batchWasCancelled
        )
        if batchWasCancelled {
            showNotice(L("已取消升级"), isError: false)
        } else if batchFailedItems.isEmpty && batchSucceededCount > 1 {
            showNotice(L("已完成 %ld 项升级", batchSucceededCount), isError: false)
        } else if !batchFailedItems.isEmpty {
            showNotice(L("升级完成：成功 %ld 项，失败 %ld 项", batchSucceededCount, batchFailedItems.count), isError: true)
        }
        batchSucceededCount = 0
        batchFailedItems = []
        batchWasCancelled = false
    }

    private func scheduleBrewPrefetches() {
        guard case .available(let brewPath, _) = brewAvailability else { return }
        let maxConcurrentPrefetch = 2
        while brewPrefetchTasks.count < maxConcurrentPrefetch {
            guard let nextJob = brewUpgradeQueue.first(where: { job in
                brewPrefetchTasks[job.item.id] == nil
                    && !prefetchedBrewIDs.contains(job.item.id)
                    && !cancelledUpgradeItemIDs.contains(job.item.id)
            }) else {
                break
            }
            let itemID = nextJob.item.id
            let args: [String]
            switch nextJob.item.source {
            case .brewCask(let name):
                args = ["fetch", "--cask", name]
            case .brewFormula(let name):
                args = ["fetch", "--formula", name]
            default:
                prefetchedBrewIDs.insert(itemID)
                continue
            }

            if case .queued = itemUpgradeStates[itemID] {
                itemUpgradeStates[itemID] = .fetching
            }
            prefetchedBrewIDs.insert(itemID)

            brewPrefetchTasks[itemID] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.brewPrefetchTasks.removeValue(forKey: itemID)
                    if case .fetching = self.itemUpgradeStates[itemID] {
                        self.itemUpgradeStates[itemID] = .queued
                    }
                    self.scheduleBrewPrefetches()
                }
                self.logStore.append("\n$ brew \(args.joined(separator: " "))\n")
                _ = try? await self.bridge.runStreamingCommand(
                    executablePath: brewPath,
                    arguments: args,
                    taskKey: "fetch:\(itemID)",
                    noAutoUpdate: true,
                    inactivityTimeout: 120,
                    onLogLine: { [weak self] line in
                        Task { @MainActor [weak self] in self?.logStore.append(line) }
                    }
                )
            }
        }
    }

    private func startBrewQueueWorkerIfNeeded() {
        guard brewUpgradeWorker == nil else { return }
        brewUpgradeWorker = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !self.brewUpgradeQueue.isEmpty {
                let job = self.brewUpgradeQueue.removeFirst()
                await self.processUpgradeJob(job)
                self.scheduleBrewPrefetches()
            }
            self.brewUpgradeWorker = nil
            self.finalizeUpgradeBatchIfIdle()
        }
    }

    private func startMiseQueueWorkerIfNeeded() {
        guard miseUpgradeWorker == nil else { return }
        miseUpgradeWorker = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !self.miseUpgradeQueue.isEmpty {
                let job = self.miseUpgradeQueue.removeFirst()
                await self.processUpgradeJob(job)
            }
            self.miseUpgradeWorker = nil
            self.finalizeUpgradeBatchIfIdle()
        }
    }

    private func startMasQueueWorkerIfNeeded() {
        guard masUpgradeWorker == nil else { return }
        masUpgradeWorker = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !self.masUpgradeQueue.isEmpty {
                let job = self.masUpgradeQueue.removeFirst()
                await self.processUpgradeJob(job)
            }
            self.masUpgradeWorker = nil
            self.finalizeUpgradeBatchIfIdle()
        }
    }

    private func processUpgradeJob(_ job: QueuedUpgradeJob) async {
        let item = job.item
        guard !cancelledUpgradeItemIDs.contains(item.id) else {
            itemUpgradeStates.removeValue(forKey: item.id)
            return
        }

        // 若该 Brew 包正在预下载，等待预下载完成以避免锁冲突。
        if let fetchTask = brewPrefetchTasks[item.id] {
            itemUpgradeStates[item.id] = .fetching
            await fetchTask.value
        }
        prefetchedBrewIDs.remove(item.id)

        guard !cancelledUpgradeItemIDs.contains(item.id), !Task.isCancelled else {
            itemUpgradeStates.removeValue(forKey: item.id)
            return
        }

        if case .brewCask = item.source, job.quitIfRunning {
            let matches = runningApps(for: item)
            if !matches.isEmpty {
                itemUpgradeStates[item.id] = .waitingAppQuit
                let exited = await terminateApplicationsGracefully(matches)
                if !exited {
                    itemUpgradeStates[item.id] = .failed(
                        message: L("应用未退出（可能存在未保存内容），已跳过"),
                        commandToCopy: nil
                    )
                    batchFailedItems.append(item.title)
                    upgradeCompleted += 1
                    return
                }
            }
        }

        guard !cancelledUpgradeItemIDs.contains(item.id), !Task.isCancelled else {
            itemUpgradeStates.removeValue(forKey: item.id)
            return
        }

        upgradeProgressText = "\(item.title) (\(item.currentVersion) → \(item.latestVersion))"
        itemUpgradeStates[item.id] = .installing(stage: nil)

        let outcome: SingleUpgradeOutcome
        switch item.source {
        case .brewCask(let name):
            outcome = await executeBrewUpgrade(itemID: item.id, name: name, isCask: true, greedy: job.greedy)
        case .brewFormula(let name):
            outcome = await executeBrewUpgrade(itemID: item.id, name: name, isCask: false, greedy: false)
        case .mise(let name, let useBump):
            outcome = await executeMiseUpgrade(itemID: item.id, name: name, useBump: useBump)
        case .mas(let appID, _):
            outcome = await executeMasUpgrade(itemID: item.id, appID: appID)
        }

        upgradeCompleted += 1
        switch outcome {
        case .success:
            batchSucceededCount += 1
            applyLocalUpgradeSuccess(for: item)
        case .cancelled:
            itemUpgradeStates.removeValue(forKey: item.id)
        case .failed(let message, let commandToCopy):
            batchFailedItems.append(item.title)
            itemUpgradeStates[item.id] = .failed(message: message, commandToCopy: commandToCopy)
        }
    }

    private enum SingleUpgradeOutcome {
        case success
        case cancelled
        case failed(message: String, commandToCopy: String?)
    }

    private func executeBrewUpgrade(itemID: String, name: String, isCask: Bool, greedy: Bool) async -> SingleUpgradeOutcome {
        guard case .available(let brewPath, _) = brewAvailability else {
            return .failed(message: L("未检测到 Homebrew"), commandToCopy: nil)
        }
        var args = ["upgrade"]
        if isCask {
            args.append("--cask")
            if greedy {
                args.append("--greedy")
            }
        } else {
            args.append("--formula")
        }
        args.append(name)
        let commandPreview = "brew \(args.joined(separator: " "))"
        return await executeUpgradeCommand(
            itemID: itemID,
            executablePath: brewPath,
            arguments: args,
            commandPreview: commandPreview
        )
    }

    private func executeMiseUpgrade(itemID: String, name: String, useBump: Bool) async -> SingleUpgradeOutcome {
        guard case .available(let misePath, _) = miseAvailability else {
            return .failed(message: L("未检测到 mise"), commandToCopy: nil)
        }
        var args = ["upgrade"]
        if useBump {
            args.append("--bump")
        }
        args.append(name)
        let commandPreview = "mise \(args.joined(separator: " "))"
        return await executeUpgradeCommand(
            itemID: itemID,
            executablePath: misePath,
            arguments: args,
            commandPreview: commandPreview
        )
    }

    private func executeMasUpgrade(itemID: String, appID: String) async -> SingleUpgradeOutcome {
        guard case .available(let masPath, _) = masAvailability else {
            return .failed(message: L("未检测到 mas"), commandToCopy: nil)
        }
        let args = ["upgrade", appID]
        let commandPreview = "mas upgrade \(appID)"
        return await executeUpgradeCommand(
            itemID: itemID,
            executablePath: masPath,
            arguments: args,
            commandPreview: commandPreview
        )
    }

    private func executeUpgradeCommand(
        itemID: String,
        executablePath: String,
        arguments: [String],
        commandPreview: String
    ) async -> SingleUpgradeOutcome {
        logStore.append("\n$ \(commandPreview)\n")
        do {
            let result = try await bridge.runStreamingCommand(
                executablePath: executablePath,
                arguments: arguments,
                taskKey: "upgrade:\(itemID)",
                noAutoUpdate: true,
                inactivityTimeout: 180,
                onLogLine: { [weak self] line in
                    let stage = AppUpdateCLIBridge.parseUpgradeStage(from: line)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.logStore.append(line)
                        if let stage, case .installing = self.itemUpgradeStates[itemID] {
                            self.itemUpgradeStates[itemID] = .installing(stage: stage)
                        }
                    }
                }
            )
            if cancelledUpgradeItemIDs.contains(itemID) {
                return .cancelled
            }
            if result.exitCode == 0 {
                return .success
            }
            if AppUpdateCLIBridge.detectsPasswordRequirement(stdout: result.stdout, stderr: result.stderr) {
                return .failed(message: L("需要管理员密码，请在终端执行升级"), commandToCopy: commandPreview)
            }
            let detail = AppUpdateCLIBridge.lastMeaningfulStderrLine(result.stderr)
            let message = detail.isEmpty ? L("命令执行失败（%ld）", Int(result.exitCode)) : detail
            return .failed(message: message, commandToCopy: commandPreview)
        } catch AppUpdateCLIError.cancelled {
            return .cancelled
        } catch AppUpdateCLIError.timedOut {
            return .failed(message: L("升级超时（长时间无输出）"), commandToCopy: commandPreview)
        } catch {
            if cancelledUpgradeItemIDs.contains(itemID) {
                return .cancelled
            }
            logStore.append("[error] \(error.localizedDescription)\n")
            return .failed(message: error.localizedDescription, commandToCopy: commandPreview)
        }
    }

    func applyLocalUpgradeSuccess(for item: UnifiedUpdateItem) {
        itemUpgradeStates.removeValue(forKey: item.id)
        selectedUpdateIDs.remove(item.id)

        switch item.source {
        case .brewCask(let name):
            brewOutdated.removeAll { $0.id == item.id }
            if let idx = brewInstalled.firstIndex(where: { $0.id == item.id }) {
                let old = brewInstalled[idx]
                for path in old.appPaths { AppBundleSizeCache.invalidate(path: path) }
                brewInstalled[idx] = BrewInstalledPackage(
                    name: old.name,
                    displayName: old.displayName,
                    kind: old.kind,
                    installedVersion: item.latestVersion,
                    latestVersion: item.latestVersion,
                    outdated: false,
                    pinned: old.pinned,
                    autoUpdates: old.autoUpdates,
                    tap: old.tap,
                    desc: old.desc,
                    homepage: old.homepage,
                    appBundleNames: old.appBundleNames,
                    appPaths: old.appPaths,
                    uninstallBundleIDs: old.uninstallBundleIDs
                )
            }
            if let appPath = item.appPath { AppBundleSizeCache.invalidate(path: appPath) }
            Log.appUpdate.notice("appUpdate.upgrade.cask done token=\(name, privacy: .public) ver=\(item.latestVersion, privacy: .public)")

        case .brewFormula(let name):
            brewOutdated.removeAll { $0.id == item.id }
            if let idx = brewInstalled.firstIndex(where: { $0.id == item.id }) {
                let old = brewInstalled[idx]
                brewInstalled[idx] = BrewInstalledPackage(
                    name: old.name,
                    displayName: old.displayName,
                    kind: old.kind,
                    installedVersion: item.latestVersion,
                    latestVersion: item.latestVersion,
                    outdated: false,
                    pinned: old.pinned,
                    autoUpdates: old.autoUpdates,
                    tap: old.tap,
                    desc: old.desc,
                    homepage: old.homepage,
                    appBundleNames: old.appBundleNames,
                    appPaths: old.appPaths,
                    uninstallBundleIDs: old.uninstallBundleIDs
                )
            }
            Log.appUpdate.notice("appUpdate.upgrade.formula done name=\(name, privacy: .public) ver=\(item.latestVersion, privacy: .public)")

        case .mise(let name, _):
            if let idx = miseTools.firstIndex(where: { $0.name == name && $0.isOutdated }) {
                let old = miseTools[idx]
                miseTools[idx] = MiseToolItem(
                    name: old.name,
                    version: item.latestVersion,
                    requestedVersion: old.requestedVersion,
                    installPath: old.installPath,
                    sourceType: old.sourceType,
                    sourcePath: old.sourcePath,
                    installed: old.installed,
                    active: old.active,
                    broken: old.broken,
                    latestVersion: item.latestVersion,
                    bumpVersion: nil,
                    isOutdated: false
                )
            }
            Log.appUpdate.notice("appUpdate.upgrade.mise done name=\(name, privacy: .public) ver=\(item.latestVersion, privacy: .public)")

        case .mas(let appID, _):
            masOutdated.removeAll { $0.appID == appID }
            Log.appUpdate.notice("appUpdate.upgrade.mas done appID=\(appID, privacy: .public) ver=\(item.latestVersion, privacy: .public)")
        }

        showNotice(L("已升级 %@（%@ → %@）", item.title, item.currentVersion, item.latestVersion))
    }

    // MARK: - Homebrew / mise 维护动作

    func togglePinFormula(_ pkg: BrewInstalledPackage, configStore: ConfigStore) {
        guard pkg.kind == .formula, case .available(let brewPath, _) = brewAvailability, !isBusy else { return }
        let verb = pkg.pinned ? "unpin" : "pin"
        isRunningMaintenance = true
        logStore.append("\n$ brew \(verb) \(pkg.name)\n")

        launchTask(slot: .brewAction) { [weak self] in
            guard let self else { return }
            defer { self.isRunningMaintenance = false }
            do {
                let res = try await self.bridge.runStreamingCommand(
                    executablePath: brewPath,
                    arguments: [verb, pkg.name],
                    taskKey: AppUpdateTaskSlot.brewAction.rawValue,
                    noAutoUpdate: true,
                    onLogLine: { [weak self] line in
                        Task { @MainActor [weak self] in self?.logStore.append(line) }
                    }
                )
                if res.exitCode == 0 {
                    self.showNotice(pkg.pinned ? L("已取消锁定 %@", pkg.name) : L("已锁定 %@ 版本", pkg.name))
                    self.refreshAll(configStore: configStore, syncBrewIndex: false)
                } else {
                    self.showNotice(L("操作失败（状态码 %ld）", Int(res.exitCode)), isError: true)
                }
            } catch {
                self.showNotice(error.localizedDescription, isError: true)
            }
        }
    }

    func runBrewCleanup(configStore: ConfigStore) {
        guard case .available(let brewPath, _) = brewAvailability, !isBusy else { return }
        isRunningMaintenance = true
        logStore.append("\n$ brew cleanup\n")

        launchTask(slot: .brewAction) { [weak self] in
            guard let self else { return }
            defer { self.isRunningMaintenance = false }
            do {
                let res = try await self.bridge.runStreamingCommand(
                    executablePath: brewPath,
                    arguments: ["cleanup"],
                    taskKey: AppUpdateTaskSlot.brewAction.rawValue,
                    noAutoUpdate: true,
                    onLogLine: { [weak self] line in
                        Task { @MainActor [weak self] in self?.logStore.append(line) }
                    }
                )
                if res.exitCode == 0 {
                    self.showNotice(L("Homebrew 旧版本与下载缓存清理完成"))
                    if CleanerController.isInstantiated {
                        CleanerController.shared.diskSummary = CleanerDiskSummary.current()
                    }
                } else {
                    self.showNotice(L("brew cleanup 失败（%ld）", Int(res.exitCode)), isError: true)
                }
            } catch {
                self.showNotice(error.localizedDescription, isError: true)
            }
        }
    }

    func brewUninstallTarget(for item: UnifiedUpdateItem) -> BrewUninstallTarget? {
        let kind: BrewPackageKind
        let name: String
        switch item.source {
        case .brewCask(let caskName):
            kind = .cask
            name = caskName
        case .brewFormula(let formulaName):
            kind = .formula
            name = formulaName
        case .mise, .mas:
            return nil
        }

        let packageID = "\(kind.rawValue):\(name)"
        if let pkg = brewInstalled.first(where: { $0.id == packageID }) {
            var paths = pkg.appPaths
            if let itemPath = item.appPath, !itemPath.isEmpty,
               !paths.contains(where: { CleanerByteCalculator.standardizedPath($0) == CleanerByteCalculator.standardizedPath(itemPath) }) {
                paths.insert(itemPath, at: 0)
            }
            return BrewUninstallTarget(
                name: pkg.name,
                displayName: pkg.displayName.isEmpty ? item.title : pkg.displayName,
                kind: pkg.kind,
                isAppMissing: pkg.isAppMissing,
                appPaths: paths,
                appBundleNames: pkg.appBundleNames,
                bundleIDs: pkg.uninstallBundleIDs
            )
        }

        let fallbackPaths = item.appPath.flatMap { $0.isEmpty ? nil : [$0] } ?? []
        return BrewUninstallTarget(
            name: name,
            displayName: item.title,
            kind: kind,
            isAppMissing: false,
            appPaths: fallbackPaths
        )
    }

    func removeInstalledBrewPackageLocally(id: String) {
        brewInstalled.removeAll { $0.id == id }
        brewOutdated.removeAll { $0.id == id }
        selectedUpdateIDs.remove(id)
        itemUpgradeStates.removeValue(forKey: id)
    }

    func confirmCleanAllOrphanedCasks(configStore: ConfigStore) {
        guard case .available(let brewPath, _) = brewAvailability, !isBusy else { return }
        let targets = orphanedBrewCasks
        guard !targets.isEmpty else { return }
        clearConfirmations()
        isRunningMaintenance = true

        launchTask(slot: .brewAction) { [weak self] in
            guard let self else { return }
            defer { self.isRunningMaintenance = false }
            var succeeded = 0
            var failed = 0
            for pkg in targets {
                if Task.isCancelled { break }
                let args = ["uninstall", "--cask", "--force", pkg.name]
                self.logStore.append("\n$ brew \(args.joined(separator: " "))\n")
                do {
                    let res = try await self.bridge.runStreamingCommand(
                        executablePath: brewPath,
                        arguments: args,
                        taskKey: AppUpdateTaskSlot.brewAction.rawValue,
                        noAutoUpdate: true,
                        onLogLine: { [weak self] line in
                            Task { @MainActor [weak self] in self?.logStore.append(line) }
                        }
                    )
                    if res.exitCode == 0 {
                        succeeded += 1
                    } else {
                        failed += 1
                    }
                } catch {
                    self.logStore.append("[error] \(error.localizedDescription)\n")
                    failed += 1
                }
            }
            if failed == 0 {
                self.showNotice(L("已清理 %ld 个 Brew 残留登记", succeeded))
            } else {
                self.showNotice(L("残留清理完成：成功 %ld 个，失败 %ld 个", succeeded, failed), isError: true)
            }
            if CleanerController.isInstantiated {
                CleanerController.shared.diskSummary = CleanerDiskSummary.current()
            }
            self.refreshAll(configStore: configStore, syncBrewIndex: false)
        }
    }

    /// 供系统清理「应用卸载」移除桌面 .app 后静默注销对应的 Homebrew Caskroom 登记，避免留下孤立升级提示。
    static func unregisterCaskIfNeeded(
        appPath: String,
        bundleID: String,
        isHomebrewHint: Bool,
        configStore: ConfigStore
    ) {
        let customBrewPath = configStore.config.appUpdate.customBrewPath
        guard let brewPath = AppUpdateCLIBridge.resolveBrewExecutable(customPath: customBrewPath) else {
            return
        }
        let targetFilename = (appPath as NSString).lastPathComponent.lowercased()
        let normalizedBundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let existingInstalled: [BrewInstalledPackage]? = isInstantiated && shared.hasLoadedOnce
            ? shared.brewInstalled
            : nil

        Task { @MainActor in
            let bridge = shared.bridge
            let installed: [BrewInstalledPackage]
            if let existingInstalled {
                installed = existingInstalled
            } else if isHomebrewHint {
                installed = (try? await bridge.fetchBrewInstalledPackages(
                    brewPath: brewPath,
                    taskKey: "unregister-lookup"
                )) ?? []
            } else {
                return
            }

            guard let matched = installed.first(where: { pkg in
                guard pkg.kind == .cask else { return false }
                if pkg.appBundleNames.contains(where: { $0.lowercased() == targetFilename }) {
                    return true
                }
                if !normalizedBundleID.isEmpty, normalizedBundleID != "unknown",
                   pkg.uninstallBundleIDs.contains(where: { $0.lowercased() == normalizedBundleID }) {
                    return true
                }
                return false
            }) else {
                return
            }

            shared.logStore.append("\n$ brew uninstall --cask --force \(matched.name)\n")
            let res = try? await bridge.runStreamingCommand(
                executablePath: brewPath,
                arguments: ["uninstall", "--cask", "--force", matched.name],
                taskKey: "unregister-cask-\(matched.name)",
                noAutoUpdate: true,
                onLogLine: { line in
                    Task { @MainActor in shared.logStore.append(line) }
                }
            )
            if res?.exitCode == 0 {
                Log.appUpdate.notice("appUpdate.unregisterCask done token=\(matched.name, privacy: .public)")
                if isInstantiated && shared.hasLoadedOnce && !shared.isBusy {
                    shared.refreshAll(configStore: configStore, syncBrewIndex: false)
                }
            }
        }
    }

    func runMisePrune(configStore: ConfigStore) {
        guard case .available(let misePath, _) = miseAvailability, !isBusy else { return }
        isRunningMaintenance = true
        logStore.append("\n$ mise prune -y\n")

        launchTask(slot: .miseAction) { [weak self] in
            guard let self else { return }
            defer { self.isRunningMaintenance = false }
            do {
                let res = try await self.bridge.runStreamingCommand(
                    executablePath: misePath,
                    arguments: ["prune", "-y"],
                    taskKey: AppUpdateTaskSlot.miseAction.rawValue,
                    noAutoUpdate: true,
                    onLogLine: { [weak self] line in
                        Task { @MainActor [weak self] in self?.logStore.append(line) }
                    }
                )
                if res.exitCode == 0 {
                    self.showNotice(L("已清理未使用的 mise 旧版本"))
                    if CleanerController.isInstantiated {
                        CleanerController.shared.diskSummary = CleanerDiskSummary.current()
                    }
                    self.refreshAll(configStore: configStore, syncBrewIndex: false)
                } else {
                    self.showNotice(L("mise prune 失败（%ld）", Int(res.exitCode)), isError: true)
                }
            } catch {
                self.showNotice(error.localizedDescription, isError: true)
            }
        }
    }

    // MARK: - 转为 Brew Cask 安装

    func toggleMigrateSelection(_ app: DiscoveredLocalApp) {
        guard case .convertible = app.origin else { return }
        if selectedMigrateAppIDs.contains(app.id) {
            selectedMigrateAppIDs.remove(app.id)
        } else {
            selectedMigrateAppIDs.insert(app.id)
        }
    }

    func selectAllConvertibleApps() {
        selectedMigrateAppIDs = Set(convertibleApps.map(\.id))
    }

    func deselectAllConvertibleApps() {
        selectedMigrateAppIDs.removeAll()
    }

    func searchCatalog(query: String) -> [BrewCaskCatalogEntry] {
        catalogIndex.search(query: query, limit: 40)
    }

    func assignManualCask(for app: DiscoveredLocalApp, entry: BrewCaskCatalogEntry, configStore: ConfigStore) {
        manualCaskOverrides[app.path] = entry.token
        configStore.config.appUpdate.manualCaskOverrides[app.path] = entry.token
        manualCaskPickerApp = nil
        localApps = localApps.map { item in
            guard item.id == app.id else { return item }
            return DiscoveredLocalApp(
                id: item.id,
                name: item.name,
                bundleFilename: item.bundleFilename,
                bundleID: item.bundleID,
                version: item.version,
                buildVersion: item.buildVersion,
                path: item.path,
                sizeBytes: item.sizeBytes,
                sizeText: item.sizeText,
                hasMASReceipt: item.hasMASReceipt,
                origin: .convertible(BrewCaskMatch(entry: entry, confidence: .manual))
            )
        }
        selectedMigrateAppIDs.insert(app.id)
        showNotice(L("已将 %@ 关联到 Cask：%@", app.name, entry.token))
        if migrateFilter == .unmatched || migrateFilter == .appStore {
            migrateFilter = .convertible
        }
    }

    func requestMigrateSingle(_ app: DiscoveredLocalApp, match: BrewCaskMatch) {
        guard !isBusy else { return }
        clearConfirmations()
        let running = isAppRunning(app)
        let downgrade = AppVersionComparator.isDowngrade(localVersion: app.version, targetVersion: match.entry.version)
        pendingMigrationConfirm = PendingMigrationConfirmation(
            app: app,
            match: match,
            isRunning: running,
            isDowngrade: downgrade
        )
    }

    func confirmAndRunSingleMigration(_ confirmation: PendingMigrationConfirmation, configStore: ConfigStore) {
        pendingMigrationConfirm = nil
        runMigrations([(confirmation.app, confirmation.match)], quitRunning: true, configStore: configStore)
    }

    func migrateSelectedApps(configStore: ConfigStore) {
        guard !isBusy else { return }
        let targets: [(DiscoveredLocalApp, BrewCaskMatch)] = localApps.compactMap { app in
            guard selectedMigrateAppIDs.contains(app.id),
                  case .convertible(let match) = app.origin
            else { return nil }
            return (app, match)
        }
        guard !targets.isEmpty else { return }
        clearConfirmations()
        runMigrations(targets, quitRunning: true, configStore: configStore)
    }

    private func runMigrations(
        _ targets: [(DiscoveredLocalApp, BrewCaskMatch)],
        quitRunning: Bool,
        configStore: ConfigStore
    ) {
        guard case .available(let brewPath, _) = brewAvailability else {
            showNotice(L("未检测到 Homebrew，无法执行转换"), isError: true)
            return
        }

        cancel(slot: .migrate)
        isMigrating = true
        lastMigrationSummary = nil
        migrationCompleted = 0
        migrationTotal = targets.count
        migrationProgressText = targets.first?.0.name ?? ""

        launchTask(slot: .migrate) { [weak self] in
            guard let self else { return }
            var succeeded = 0
            var failed: [String] = []
            var cancelled = false

            for (index, pair) in targets.enumerated() {
                if Task.isCancelled {
                    cancelled = true
                    break
                }
                let app = pair.0
                let match = pair.1
                let token = match.entry.token

                self.migrationCompleted = index
                self.migrationProgressText = "\(app.name) → brew install --cask \(token)"

                let outcome = await self.migrateSingleAppSafely(
                    app: app,
                    token: token,
                    brewPath: brewPath,
                    quitRunning: quitRunning
                )
                switch outcome {
                case .success:
                    succeeded += 1
                case .cancelled:
                    cancelled = true
                case .failed(let reason):
                    failed.append("\(app.name): \(reason)")
                }
                if cancelled { break }
            }

            self.migrationCompleted = targets.count
            self.isMigrating = false
            self.lastMigrationSummary = AppUpdateRunSummary(
                finishedAt: Date(),
                title: L("Brew 托管转换完成"),
                succeededCount: succeeded,
                failedItems: failed,
                wasCancelled: cancelled
            )

            if cancelled {
                self.showNotice(L("已取消转换"))
            } else if failed.isEmpty {
                self.showNotice(L("已成功将 %ld 个应用转为 Brew 管理（原包已备份至废纸篓）", succeeded))
            } else {
                self.showNotice(L("转换完成：成功 %ld 项，失败 %ld 项", succeeded, failed.count), isError: true)
            }

            if CleanerController.isInstantiated {
                CleanerController.shared.diskSummary = CleanerDiskSummary.current()
            }
            self.refreshAll(configStore: configStore, syncBrewIndex: false)
        }
    }

    private enum MigrationOutcome {
        case success
        case cancelled
        case failed(String)
    }

    /// 安全转换流水线：
    /// 1. 校验 Cask 元数据（brew info --cask --json=v2）
    /// 2. 预下载并校验 SHA-256（brew fetch --cask），确保安装包可用后再动原应用
    /// 3. 若应用正在运行则先温和退出
    /// 4. 将原 .app 安全移至废纸篓（记录废纸篓路径用于失败自动回滚）
    /// 5. 执行 brew install --cask（若原路径位于 ~/Applications 则附带 --appdir）
    /// 6. 若安装失败，自动从废纸篓恢复原 .app 到原位置
    private func migrateSingleAppSafely(
        app: DiscoveredLocalApp,
        token: String,
        brewPath: String,
        quitRunning: Bool
    ) async -> MigrationOutcome {
        logStore.append("\n=== \(app.name) → brew install --cask \(token) ===\n")

        do {
            _ = try await bridge.fetchBrewCaskInfo(
                brewPath: brewPath,
                token: token,
                taskKey: AppUpdateTaskSlot.migrate.rawValue
            )
        } catch is CancellationError {
            return .cancelled
        } catch {
            let msg = L("无法确认 Cask %@：%@", token, error.localizedDescription)
            logStore.append("[error] \(msg)\n")
            return .failed(msg)
        }

        if Task.isCancelled { return .cancelled }

        logStore.append("$ brew fetch --cask \(token)\n")
        do {
            let fetchRes = try await bridge.runStreamingCommand(
                executablePath: brewPath,
                arguments: ["fetch", "--cask", token],
                taskKey: AppUpdateTaskSlot.migrate.rawValue,
                noAutoUpdate: true,
                onLogLine: { [weak self] line in
                    Task { @MainActor [weak self] in self?.logStore.append(line) }
                }
            )
            guard fetchRes.exitCode == 0 else {
                let msg = L("预下载安装包失败（状态码 %ld），已保留原应用未做改动", Int(fetchRes.exitCode))
                logStore.append("[abort] \(msg)\n")
                return .failed(msg)
            }
        } catch AppUpdateCLIError.cancelled {
            return .cancelled
        } catch {
            return .failed(error.localizedDescription)
        }

        if Task.isCancelled { return .cancelled }

        if isAppRunning(app) {
            guard quitRunning else {
                return .failed(L("应用正在运行"))
            }
            let exited = await terminateAppGracefully(app)
            if !exited {
                let msg = L("未能关闭正在运行的 %@（可能存在未保存窗口），已中止转换", app.name)
                logStore.append("[abort] \(msg)\n")
                return .failed(msg)
            }
        }

        let sourceURL = URL(fileURLWithPath: app.path)
        let fm = FileManager.default
        var trashedURL: NSURL?
        do {
            try fm.trashItem(at: sourceURL, resultingItemURL: &trashedURL)
            logStore.append("[backup] \(app.path) -> \(trashedURL?.path ?? "Trash")\n")
        } catch {
            let msg = L("无法将原应用移入废纸篓：%@", error.localizedDescription)
            logStore.append("[error] \(msg)\n")
            return .failed(msg)
        }

        let parentDir = sourceURL.deletingLastPathComponent().path
        let homeApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        var installArgs = ["install", "--cask"]
        if CleanerByteCalculator.standardizedPath(parentDir) == CleanerByteCalculator.standardizedPath(homeApps) {
            installArgs.append("--appdir=\(homeApps)")
        }
        installArgs.append(token)

        logStore.append("$ brew \(installArgs.joined(separator: " "))\n")
        do {
            let installRes = try await bridge.runStreamingCommand(
                executablePath: brewPath,
                arguments: installArgs,
                taskKey: AppUpdateTaskSlot.migrate.rawValue,
                noAutoUpdate: true,
                onLogLine: { [weak self] line in
                    Task { @MainActor [weak self] in self?.logStore.append(line) }
                }
            )
            if installRes.exitCode == 0 {
                logStore.append(L("[done] %@ 已成功由 Brew Cask (%@) 接管。", app.name, token) + "\n")
                return .success
            }
            rollbackTrashedApp(trashedURL: trashedURL as URL?, originalURL: sourceURL)
            let msg = L("brew install 失败（状态码 %ld），已自动恢复原应用", Int(installRes.exitCode))
            logStore.append("[rollback] \(msg)\n")
            return .failed(msg)
        } catch AppUpdateCLIError.cancelled {
            rollbackTrashedApp(trashedURL: trashedURL as URL?, originalURL: sourceURL)
            return .cancelled
        } catch {
            rollbackTrashedApp(trashedURL: trashedURL as URL?, originalURL: sourceURL)
            return .failed(error.localizedDescription)
        }
    }

    private func rollbackTrashedApp(trashedURL: URL?, originalURL: URL) {
        guard let trashedURL else { return }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: originalURL.path), fm.fileExists(atPath: trashedURL.path) else {
            return
        }
        do {
            try fm.moveItem(at: trashedURL, to: originalURL)
            logStore.append(L("[rollback] 已将原应用恢复至 %@", originalURL.path) + "\n")
        } catch {
            logStore.append(L("[rollback-error] 自动恢复失败，请在废纸篓中还原：%@", trashedURL.path) + "\n")
        }
    }

    private func runningApps(for item: UnifiedUpdateItem) -> [NSRunningApplication] {
        guard case .brewCask = item.source else { return [] }
        let pkg = brewInstalled.first { $0.id == item.id }
        var appPaths = pkg?.appPaths ?? []
        if let path = item.appPath, !path.isEmpty {
            appPaths.append(path)
        }
        var bundleIDs = Set((pkg?.uninstallBundleIDs ?? []).map { $0.lowercased() })
        for rawPath in appPaths {
            let infoURL = URL(fileURLWithPath: rawPath).appendingPathComponent("Contents/Info.plist")
            if let data = try? Data(contentsOf: infoURL),
               let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
               let bid = plist["CFBundleIdentifier"] as? String, !bid.isEmpty {
                bundleIDs.insert(bid.lowercased())
            }
        }
        let stdPaths = Set(appPaths.map { CleanerByteCalculator.standardizedPath($0) })
        return NSWorkspace.shared.runningApplications.filter { running in
            if let bid = running.bundleIdentifier?.lowercased(), bundleIDs.contains(bid) {
                return true
            }
            if let url = running.bundleURL, stdPaths.contains(CleanerByteCalculator.standardizedPath(url.path)) {
                return true
            }
            return false
        }
    }

    private func terminateApplicationsGracefully(_ matches: [NSRunningApplication]) async -> Bool {
        guard !matches.isEmpty else { return true }
        for running in matches {
            running.terminate()
        }
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if matches.allSatisfy(\.isTerminated) {
                return true
            }
        }
        return matches.allSatisfy(\.isTerminated)
    }

    private func isAppRunning(_ app: DiscoveredLocalApp) -> Bool {
        let stdPath = CleanerByteCalculator.standardizedPath(app.path)
        return NSWorkspace.shared.runningApplications.contains { running in
            if app.bundleID != "unknown",
               let bid = running.bundleIdentifier,
               bid.caseInsensitiveCompare(app.bundleID) == .orderedSame {
                return true
            }
            if let url = running.bundleURL {
                return CleanerByteCalculator.standardizedPath(url.path) == stdPath
            }
            return false
        }
    }

    private func terminateAppGracefully(_ app: DiscoveredLocalApp) async -> Bool {
        let stdPath = CleanerByteCalculator.standardizedPath(app.path)
        let matches = NSWorkspace.shared.runningApplications.filter { running in
            if app.bundleID != "unknown",
               let bid = running.bundleIdentifier,
               bid.caseInsensitiveCompare(app.bundleID) == .orderedSame {
                return true
            }
            if let url = running.bundleURL {
                return CleanerByteCalculator.standardizedPath(url.path) == stdPath
            }
            return false
        }
        return await terminateApplicationsGracefully(matches)
    }

    // MARK: - 工具方法

    func clearConfirmations() {
        pendingMigrationConfirm = nil
        pendingBatchMigrateConfirm = false
        pendingUpgradeAllConfirm = false
        pendingCleanAllOrphanedConfirm = false
        pendingRunningAppUpgradeConfirm = nil
    }

    func showNotice(_ message: String, isError: Bool = false) {
        noticeTask?.cancel()
        notice = message
        noticeTint = isError
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func revealInFinder(_ path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openHomepage(_ urlString: String?) {
        guard let urlString, let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }

    func cancel(slot: AppUpdateTaskSlot) {
        if slot == .upgrade {
            cancelAllUpgrades()
            return
        }
        tasks[slot]?.cancel()
        tasks[slot] = nil
        Task {
            await bridge.cancel(taskKey: slot.rawValue)
            if slot == .refreshAll {
                await bridge.cancel(taskKey: "refresh-brew-outdated")
                await bridge.cancel(taskKey: "refresh-brew-installed")
                await bridge.cancel(taskKey: "refresh-mise")
                await bridge.cancel(taskKey: "refresh-mas")
                await bridge.cancel(taskKey: "refresh-brew-update")
            }
        }
        switch slot {
        case .probe:
            isProbingToolchains = false
        case .refreshAll, .brewUpdate:
            isRefreshing = false
            isSyncingBrewIndex = false
        case .upgrade:
            isUpgrading = false
        case .migrate:
            isMigrating = false
        case .brewAction, .miseAction:
            isRunningMaintenance = false
        case .installToolchain:
            for kind in Array(toolchainTasks.keys) {
                cancelToolchainInstall(kind)
            }
            toolchainInstallStates.removeAll()
            removeTerminalActivationObserver()
        }
    }

    func cancelAll() {
        cancelAllUpgrades()
        for kind in Array(toolchainTasks.keys) {
            cancelToolchainInstall(kind)
        }
        removeTerminalActivationObserver()
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
        clearConfirmations()
        isProbingToolchains = false
        isRefreshing = false
        isSyncingBrewIndex = false
        isMigrating = false
        isRunningMaintenance = false

        let keys: [String] = [
            "refresh-brew-outdated",
            "refresh-brew-installed",
            "refresh-mise",
            "refresh-mas",
            "refresh-brew-update",
            AppUpdateTaskSlot.probe.rawValue,
            AppUpdateTaskSlot.refreshAll.rawValue,
            AppUpdateTaskSlot.brewUpdate.rawValue,
            AppUpdateTaskSlot.upgrade.rawValue,
            AppUpdateTaskSlot.migrate.rawValue,
            AppUpdateTaskSlot.brewAction.rawValue,
            AppUpdateTaskSlot.miseAction.rawValue,
        ]
        Task {
            for key in keys {
                await bridge.cancel(taskKey: key)
            }
        }
    }

    private func launchTask(slot: AppUpdateTaskSlot, operation: @escaping @MainActor () async -> Void) {
        tasks[slot]?.cancel()
        tasks[slot] = Task { @MainActor [weak self] in
            await operation()
            self?.tasks[slot] = nil
        }
    }
}
