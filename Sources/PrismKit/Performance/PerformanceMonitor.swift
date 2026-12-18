// SPDX-License-Identifier: MIT

import AppKit
import Combine

/// 主线程发布读数；硬件访问与菜单栏光栅化在串行低优先级队列。
/// 关掉、睡眠、息屏、锁屏、切用户或全屏/隐藏菜单栏时暂停采样；低电量与电池供电自动降频。
final class PerformanceMonitor: ObservableObject {
    struct Cadence: Equatable {
        let interval: DispatchTimeInterval
        let leeway: DispatchTimeInterval
        let temperatureInterval: TimeInterval
    }

    struct MenuBarRenderTarget {
        let config: PerformanceConfig
        let needsAttention: Bool
        let tint: PerformanceMenuBarImage.Tint
        let scale: CGFloat
        let brandCG: CGImage?
        var trioSlot: PerformanceMenuBarImage.MenuBarTrioSlot? = nil
    }

    struct MenuBarFrame {
        let update: PerformanceMenuBarImage.MenuBarIncrementalUpdate

        var visualKey: PerformanceMenuBarImage.VisualKey { update.visualKey }
        var tint: PerformanceMenuBarImage.Tint { update.tint }
    }

    static func samplingCadence(
        for refreshInterval: PerformanceRefreshInterval = PerformanceConfig().refreshInterval,
        lowPowerMode: Bool,
        onBattery: Bool = false
    ) -> Cadence {
        if lowPowerMode {
            switch refreshInterval {
            case .twoSeconds:
                return Cadence(interval: .seconds(5), leeway: .seconds(2), temperatureInterval: 10)
            case .fiveSeconds:
                return Cadence(interval: .seconds(10), leeway: .seconds(4), temperatureInterval: 20)
            case .tenSeconds:
                return Cadence(interval: .seconds(15), leeway: .seconds(6), temperatureInterval: 30)
            }
        }
        if onBattery {
            switch refreshInterval {
            case .twoSeconds:
                return Cadence(interval: .seconds(3), leeway: .milliseconds(1200), temperatureInterval: 9)
            case .fiveSeconds:
                return Cadence(interval: .seconds(8), leeway: .seconds(3), temperatureInterval: 16)
            case .tenSeconds:
                return Cadence(interval: .seconds(15), leeway: .seconds(5), temperatureInterval: 30)
            }
        }
        switch refreshInterval {
        case .twoSeconds:
            return Cadence(interval: .seconds(2), leeway: .milliseconds(800), temperatureInterval: 6)
        case .fiveSeconds:
            return Cadence(interval: .seconds(5), leeway: .seconds(2), temperatureInterval: 10)
        case .tenSeconds:
            return Cadence(interval: .seconds(10), leeway: .seconds(4), temperatureInterval: 20)
        }
    }

    static let shared = PerformanceMonitor()
    private(set) var snapshot = PerformanceSnapshot()
    private(set) var detailSnapshot = PerformanceDetailSnapshot()
    private(set) var detailHistory = PerformanceDetailHistory()
    @Published private(set) var effectLevel: PerformanceEffectLevel = .standard
    @Published private(set) var showListeningPorts = true
    private(set) var history = PerformanceHistory()

    /// 供状态栏悬停提示、旁白与非活跃页按需读取最新采样，无需在后台每轮唤醒主线程。
    var currentSnapshot: PerformanceSnapshot { latestState.get().snapshot }
    var currentState: (snapshot: PerformanceSnapshot, history: PerformanceHistory) { latestState.get() }

    var onMenuBarFrame: ((MenuBarFrame) -> Void)? {
        didSet {
            hasMenuBarFrameHandler.set(onMenuBarFrame != nil)
        }
    }

    struct SamplingPlan: Equatable {
        var metrics: [PerformanceMetric] = []
        var readsFans = false
        var keepsSMCAlive = false
        var readsDetails = false
        var detailScope: DetailSamplingScope = []
        var processMode: DetailProcessMode = .none
        var needsRunningApps: Bool {
            readsDetails && (processMode != .none || detailScope.contains(.listeningPorts) || detailScope.contains(.appNetworkTraffic))
        }
    }

    static func samplingPlan(
        enabled: Bool,
        barMetrics: [PerformanceMetric],
        menuVisible: Bool,
        tab: PerformancePopoverTab,
        processSort: ProcessSortMode,
        showBluetoothBattery: Bool,
        listeningPortsExpanded: Bool
    ) -> SamplingPlan {
        guard enabled else { return SamplingPlan() }
        guard menuVisible else {
            return SamplingPlan(metrics: barMetrics)
        }

        func mergedMetrics(_ required: [PerformanceMetric]) -> [PerformanceMetric] {
            var merged = barMetrics
            for metric in required where !merged.contains(metric) {
                merged.append(metric)
            }
            return merged
        }

        switch tab {
        case .overview:
            var scope: DetailSamplingScope = [.loadAverage, .gpus, .memoryPressure, .networkInterfaces, .fans, .smcPower, .primaryVolume, .battery, .trendHistory]
            let processMode: DetailProcessMode
            switch processSort {
            case .cpu:
                processMode = .cpuOnly
            case .memory:
                processMode = .memoryOnly
            case .network:
                processMode = .none
                scope.insert(.appNetworkTraffic)
            }
            return SamplingPlan(
                metrics: mergedMetrics(PerformanceMetric.allCases),
                readsFans: true,
                keepsSMCAlive: true,
                readsDetails: true,
                detailScope: scope,
                processMode: processMode
            )
        case .processor:
            return SamplingPlan(
                metrics: mergedMetrics([.cpu, .gpu]),
                readsFans: false,
                keepsSMCAlive: true,
                readsDetails: true,
                detailScope: [.loadAverage, .perCoreCPU, .gpus, .gpuTemperature, .trendHistory],
                processMode: .cpuOnly
            )
        case .memory:
            return SamplingPlan(
                metrics: mergedMetrics([.memory]),
                readsFans: false,
                keepsSMCAlive: false,
                readsDetails: true,
                detailScope: [.memoryPressure, .memorySwap, .trendHistory],
                processMode: .memoryOnly
            )
        case .network:
            var scope: DetailSamplingScope = [.networkInterfaces, .appNetworkTraffic, .trendHistory]
            if listeningPortsExpanded { scope.insert(.listeningPorts) }
            return SamplingPlan(
                metrics: mergedMetrics([.network]),
                readsFans: false,
                keepsSMCAlive: false,
                readsDetails: true,
                detailScope: scope,
                processMode: .none
            )
        case .hardware:
            var scope: DetailSamplingScope = [.detailedSensors, .fans, .smcPower, .allVolumes, .diskIO, .battery]
            if showBluetoothBattery { scope.insert(.bluetooth) }
            return SamplingPlan(
                metrics: mergedMetrics([.temperature]),
                readsFans: false,
                keepsSMCAlive: true,
                readsDetails: true,
                detailScope: scope,
                processMode: .none
            )
        }
    }

    private let worker = DispatchQueue(label: "com.prismkit.performance", qos: .utility)
    private struct SamplingRequest: Equatable {
        var metrics: [PerformanceMetric] = []
        var readsFans = false
        var keepsSMCAlive = false
        var readsDetails = false
        var detailScope: DetailSamplingScope = []
        var processMode: DetailProcessMode = .none

        init() {}

        init(plan: SamplingPlan) {
            self.metrics = plan.metrics
            self.readsFans = plan.readsFans
            self.keepsSMCAlive = plan.keepsSMCAlive
            self.readsDetails = plan.readsDetails
            self.detailScope = plan.detailScope
            self.processMode = plan.processMode
        }
    }
    private struct DeliveredVisual: Equatable {
        let key: PerformanceMenuBarImage.VisualKey
        let tint: PerformanceMenuBarImage.Tint
    }
    private struct RenderState {
        var target: MenuBarRenderTarget?
        var epoch: UInt64 = 0
        var lastDelivered: DeliveredVisual?
        var lastSlotKeys: [PerformanceMenuBarImage.MenuBarSlotKey]?
        var staticDelivered = false
    }

    private let activeRequest = Locked(SamplingRequest())
    private let temperatureMinInterval = Locked<TimeInterval>(6)
    private let latestState = Locked<(snapshot: PerformanceSnapshot, history: PerformanceHistory)>(
        (PerformanceSnapshot(), PerformanceHistory())
    )
    private let renderState = Locked(RenderState())
    private let runningApps = Locked<[pid_t: RunningAppMeta]>([:])
    private let settingsVisible = Locked(false)
    private let hasMenuBarFrameHandler = Locked(false)
    private let workerGeneration = Locked(0)
    private let alertConfig = Locked(PerformanceConfig())
    private let activeAppNetworkPID = Locked<pid_t>(0)

    private var timer: DispatchSourceTimer?
    private var sampler: SystemMetricsSampler? // 只在 worker 访问
    private var detailSampler: SystemDetailSampler? // 只在 worker 访问
    private var appNetworkTrafficStream: AppNetworkTrafficStream? // 只在 worker 访问
    private var workerAppNetworkAccumulator = AppNetworkTrafficWindowAccumulator() // 只在 worker 访问
    private var workerAppNetworkTraffic: [AppNetworkTrafficUsage] = [] // 只在 worker 访问
    private var workerAppNetworkTrafficPending = false // 只在 worker 访问
    private var workerHistory = PerformanceHistory() // 只在 worker 访问
    private var workerDetailHistory = PerformanceDetailHistory() // 只在 worker 访问
    private var workerLayerRenderer: PerformanceMenuBarLayerRenderer? // 只在 worker 访问
    private let alertEvaluator = PerformanceAlertEvaluator() // 只在 worker 访问
    private var cachedAlertBluetoothBatteries: [BluetoothBatteryReading] = [] // 只在 worker 访问
    private var lastAlertBluetoothScanAt: TimeInterval = 0 // 只在 worker 访问
    private var barMetrics: [PerformanceMetric] = []
    private var enabled = false
    private var showBluetoothBattery = true
    private var menuVisible = false
    private var detailTab: PerformancePopoverTab = .overview
    private var processSort: ProcessSortMode = .cpu
    private var listeningPortsExpanded = false
    private var appNetworkTrafficStreamActive = false
    private var appNetworkTrafficStreamEpoch = 0
    private var settingsVisibleMain = false
    private var menuBarOccluded = false
    private var menuBarHidden = false
    private var refreshInterval: PerformanceRefreshInterval = PerformanceConfig().refreshInterval
    private var generation = 0
    private var asleep = false
    private var screenAsleep = false
    private var screenLocked = false
    private var sessionInactive = false
    private var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var onBattery = false
    private var paused: Bool {
        Self.isSamplingPaused(
            asleep: asleep,
            screenAsleep: screenAsleep,
            screenLocked: screenLocked,
            sessionInactive: sessionInactive,
            menuBarOccluded: menuBarOccluded,
            menuBarHidden: menuBarHidden,
            settingsVisible: settingsVisibleMain,
            menuVisible: menuVisible
        )
    }
    private var wantsAppNetworkTrafficStream: Bool {
        enabled && menuVisible && !paused && (detailTab == .network || (detailTab == .overview && processSort == .network))
    }
    private var observers: [NSObjectProtocol] = []
    private var appWorkspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var powerObserver: NSObjectProtocol?
    private var powerSourceObserver: PowerSourceObserver?

    private var lifecycleObserversInstalled = false

    init(snapshot: PerformanceSnapshot = PerformanceSnapshot()) {
        self.snapshot = snapshot
        latestState.set((snapshot, PerformanceHistory()))
    }

    deinit {
        timer?.cancel()
        powerSourceObserver?.stop()
        AppNetworkTrafficStream.terminateTrackedProcess(activeAppNetworkPID)
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        for observer in appWorkspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        for observer in distributedObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        if let powerObserver { NotificationCenter.default.removeObserver(powerObserver) }
    }

    private func installLifecycleObserversIfNeeded() {
        guard !lifecycleObserversInstalled else { return }
        lifecycleObserversInstalled = true
        lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        onBattery = PowerSource.isOnBattery()

        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setPausedState { $0.asleep = true }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setPausedState { $0.asleep = false }
        })
        observers.append(center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setPausedState { $0.screenAsleep = true }
        })
        observers.append(center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setPausedState { $0.screenAsleep = false }
        })
        observers.append(center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setPausedState { $0.sessionInactive = true }
        })
        observers.append(center.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setPausedState { $0.sessionInactive = false }
        })
        let distributed = DistributedNotificationCenter.default()
        distributedObservers.append(distributed.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.setPausedState { $0.screenLocked = true }
        })
        distributedObservers.append(distributed.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.setPausedState { $0.screenLocked = false }
        })
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.handlePowerStateChange()
        }
        let installPowerSource: () -> Void = { [weak self] in
            guard let self, self.lifecycleObserversInstalled else { return }
            self.powerSourceObserver = PowerSourceObserver { [weak self] battery in
                self?.handlePowerSourceChange(battery)
            }
        }
        if Thread.isMainThread {
            installPowerSource()
        } else {
            DispatchQueue.main.async(execute: installPowerSource)
        }
    }

    private func removeLifecycleObservers() {
        guard lifecycleObserversInstalled else { return }
        lifecycleObserversInstalled = false
        powerSourceObserver?.stop()
        powerSourceObserver = nil
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        for observer in distributedObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        distributedObservers.removeAll()
        if let powerObserver {
            NotificationCenter.default.removeObserver(powerObserver)
            self.powerObserver = nil
        }
    }

    static func isSamplingPaused(
        asleep: Bool = false,
        screenAsleep: Bool = false,
        screenLocked: Bool = false,
        sessionInactive: Bool = false,
        menuBarOccluded: Bool = false,
        menuBarHidden: Bool = false,
        settingsVisible: Bool = false,
        menuVisible: Bool = false
    ) -> Bool {
        asleep || screenAsleep || screenLocked || sessionInactive
            || ((menuBarOccluded || menuBarHidden) && !settingsVisible && !menuVisible)
    }

    func apply(_ config: PerformanceConfig, menuBarHidden: Bool = false) {
        precondition(Thread.isMainThread)
        let intervalChanged = refreshInterval != config.refreshInterval
        let wasPaused = paused
        enabled = config.enabled
        showBluetoothBattery = config.showBluetoothBattery
        showListeningPorts = config.showListeningPorts
        if !showBluetoothBattery && !detailSnapshot.bluetoothBatteries.isEmpty {
            objectWillChange.send()
            detailSnapshot.bluetoothBatteries.removeAll()
        }
        if !showListeningPorts {
            listeningPortsExpanded = false
            if !detailSnapshot.listeningPorts.isEmpty {
                objectWillChange.send()
                detailSnapshot.listeningPorts.removeAll()
            }
        }
        if effectLevel != config.effectLevel {
            effectLevel = config.effectLevel
        }
        self.menuBarHidden = menuBarHidden
        alertConfig.set(config)
        if enabled {
            installLifecycleObserversIfNeeded()
        } else {
            removeLifecycleObservers()
        }
        if !config.alertsEnabled {
            let currentGen = generation
            worker.async { [weak self] in
                guard let self, self.workerGeneration.get() == currentGen else { return }
                self.alertEvaluator.reset()
                self.lastAlertBluetoothScanAt = 0
                self.cachedAlertBluetoothBatteries = []
            }
        }
        barMetrics = config.enabled ? config.metrics : []
        refreshInterval = config.refreshInterval
        let nowPaused = paused
        refreshSampling(intervalChanged: intervalChanged, pausedChanged: wasPaused != nowPaused)
    }

    func configureDetailView(
        tab: PerformancePopoverTab,
        processSort: ProcessSortMode,
        listeningPortsExpanded: Bool
    ) {
        precondition(Thread.isMainThread)
        detailTab = tab
        self.processSort = processSort
        self.listeningPortsExpanded = showListeningPorts && listeningPortsExpanded
    }

    func setDetailTab(_ tab: PerformancePopoverTab) {
        precondition(Thread.isMainThread)
        guard tab != detailTab else { return }
        detailTab = tab
        applyDetailScopeChange()
    }

    func setProcessSort(_ sort: ProcessSortMode) {
        precondition(Thread.isMainThread)
        guard sort != processSort else { return }
        processSort = sort
        applyDetailScopeChange()
    }

    func setListeningPortsExpanded(_ expanded: Bool) {
        precondition(Thread.isMainThread)
        let effective = showListeningPorts && expanded
        guard effective != listeningPortsExpanded else { return }
        listeningPortsExpanded = effective
        applyDetailScopeChange()
    }

    private func applyDetailScopeChange() {
        let plan = Self.samplingPlan(
            enabled: enabled,
            barMetrics: barMetrics,
            menuVisible: menuVisible,
            tab: detailTab,
            processSort: processSort,
            showBluetoothBattery: showBluetoothBattery,
            listeningPortsExpanded: showListeningPorts && listeningPortsExpanded
        )
        if menuVisible {
            var changed = false
            if plan.processMode == .cpuOnly && detailSnapshot.topCPUProcesses.isEmpty && !detailSnapshot.processCPUPending {
                if !changed { objectWillChange.send(); changed = true }
                detailSnapshot.processCPUPending = true
            }
            if plan.detailScope.contains(.perCoreCPU) && detailSnapshot.cpuCores.isEmpty && !detailSnapshot.cpuCoresPending {
                if !changed { objectWillChange.send(); changed = true }
                detailSnapshot.cpuCoresPending = true
            }
            if plan.detailScope.contains(.diskIO) && detailSnapshot.diskIO == nil && !detailSnapshot.diskIOPending {
                if !changed { objectWillChange.send(); changed = true }
                detailSnapshot.diskIOPending = true
            }
            if plan.detailScope.contains(.trendHistory) && detailHistory.points.isEmpty {
                if !changed { objectWillChange.send(); changed = true }
                var seeded = PerformanceDetailHistory()
                seeded.seed(from: latestState.get().history)
                detailHistory = seeded
            }
            syncRunningAppsTracking(needed: plan.needsRunningApps)
        }
        syncAppNetworkTrafficStream()
        if menuVisible && !paused {
            refreshSampling(intervalChanged: false)
        }
    }

    private func syncRunningAppsTracking(needed: Bool) {
        if needed {
            if runningApps.get().isEmpty {
                refreshRunningAppsCache()
            }
            installAppWorkspaceObservers()
        } else {
            removeAppWorkspaceObservers()
            runningApps.set([:])
        }
    }

    func setMenuVisible(_ visible: Bool) {
        precondition(Thread.isMainThread)
        guard visible != menuVisible else { return }
        let wasPaused = paused
        menuVisible = visible
        let plan = Self.samplingPlan(
            enabled: enabled,
            barMetrics: barMetrics,
            menuVisible: visible,
            tab: detailTab,
            processSort: processSort,
            showBluetoothBattery: showBluetoothBattery,
            listeningPortsExpanded: showListeningPorts && listeningPortsExpanded
        )
        if visible {
            syncRunningAppsTracking(needed: plan.needsRunningApps)
            if plan.detailScope.contains(.trendHistory), detailHistory.points.isEmpty {
                var seeded = PerformanceDetailHistory()
                seeded.seed(from: latestState.get().history)
                objectWillChange.send()
                detailHistory = seeded
            }
        } else {
            removeAppWorkspaceObservers()
            runningApps.set([:])
            listeningPortsExpanded = false
            if processSort == .network {
                processSort = .cpu
            }
            objectWillChange.send()
            detailSnapshot = PerformanceDetailSnapshot()
            detailHistory = PerformanceDetailHistory()
        }
        syncAppNetworkTrafficStream()
        if paused {
            tearDown(resetData: false)
            return
        }
        refreshSampling(intervalChanged: false, pausedChanged: wasPaused != paused)
    }

    private func aggregateAppNetworkWindow(
        _ window: AppNetworkTrafficWindowAccumulator.Window
    ) -> [AppNetworkTrafficUsage] {
        let rawSamples = window.rows.map { row in
            AppNetworkTrafficAggregator.RawProcessTrafficSample(
                pid: row.pid,
                fallbackName: row.fallbackName,
                executablePath: AppNetworkTrafficAggregator.executablePath(forPID: row.pid),
                downloadBytesPerSecond: Double(row.bytesIn) / window.elapsed,
                uploadBytesPerSecond: Double(row.bytesOut) / window.elapsed
            )
        }
        return AppNetworkTrafficAggregator.aggregate(
            samples: rawSamples,
            runningApps: runningApps.get()
        )
    }

    private func syncAppNetworkTrafficStream() {
        precondition(Thread.isMainThread)
        if wantsAppNetworkTrafficStream {
            guard !appNetworkTrafficStreamActive else { return }
            appNetworkTrafficStreamActive = true
            appNetworkTrafficStreamEpoch += 1
            let epoch = appNetworkTrafficStreamEpoch
            objectWillChange.send()
            detailSnapshot.appNetworkTraffic.removeAll()
            detailSnapshot.appNetworkTrafficPending = true

            worker.async { [weak self] in
                guard let self else { return }
                self.appNetworkTrafficStream?.stop()
                self.workerAppNetworkAccumulator.reset()
                self.workerAppNetworkTraffic = []
                self.workerAppNetworkTrafficPending = true

                let stream = AppNetworkTrafficStream(
                    queue: self.worker,
                    intervalSeconds: 1,
                    pidTracker: self.activeAppNetworkPID,
                    onSample: { [weak self] completed in
                        guard let self else { return }
                        self.workerAppNetworkAccumulator.add(completed)
                        // 仅首次冷启动尚处于等待态时立即推送首帧，之后严格跟随全局刷新间隔在 sampleOnce 中统一刷新。
                        guard self.workerAppNetworkTrafficPending,
                              let initialWindow = self.workerAppNetworkAccumulator.consume() else {
                            return
                        }
                        let aggregated = self.aggregateAppNetworkWindow(initialWindow)
                        self.workerAppNetworkTraffic = aggregated
                        self.workerAppNetworkTrafficPending = false
                        DispatchQueue.main.async { [weak self] in
                            guard let self,
                                  self.appNetworkTrafficStreamEpoch == epoch,
                                  self.wantsAppNetworkTrafficStream else { return }
                            self.objectWillChange.send()
                            self.detailSnapshot.appNetworkTraffic = aggregated
                            self.detailSnapshot.appNetworkTrafficPending = false
                        }
                    },
                    onFailure: { [weak self] in
                        guard let self else { return }
                        self.workerAppNetworkAccumulator.reset()
                        self.workerAppNetworkTraffic = []
                        self.workerAppNetworkTrafficPending = false
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.appNetworkTrafficStreamEpoch == epoch else { return }
                            self.objectWillChange.send()
                            self.detailSnapshot.appNetworkTraffic = []
                            self.detailSnapshot.appNetworkTrafficPending = false
                        }
                    }
                )
                self.appNetworkTrafficStream = stream
                stream.start()
            }
        } else if appNetworkTrafficStreamActive {
            stopAppNetworkTrafficStream(clearSnapshot: true)
        }
    }

    private func stopAppNetworkTrafficStream(clearSnapshot: Bool) {
        precondition(Thread.isMainThread)
        appNetworkTrafficStreamActive = false
        appNetworkTrafficStreamEpoch += 1
        if clearSnapshot && (!detailSnapshot.appNetworkTraffic.isEmpty || detailSnapshot.appNetworkTrafficPending) {
            objectWillChange.send()
            detailSnapshot.appNetworkTraffic.removeAll()
            detailSnapshot.appNetworkTrafficPending = false
        }
        worker.async { [weak self] in
            guard let self else { return }
            self.appNetworkTrafficStream?.stop()
            self.appNetworkTrafficStream = nil
            self.workerAppNetworkAccumulator.reset()
            self.workerAppNetworkTraffic = []
            self.workerAppNetworkTrafficPending = false
        }
    }

    func resetNetworkSessionTotals() {
        precondition(Thread.isMainThread)
        objectWillChange.send()
        detailSnapshot.networkSessionDownloadBytes = 0
        detailSnapshot.networkSessionUploadBytes = 0
        let currentGen = generation
        worker.async { [weak self] in
            guard let self, self.workerGeneration.get() == currentGen else { return }
            self.sampler?.resetNetworkSessionTotals()
        }
    }

    func refreshDisksNow() {
        precondition(Thread.isMainThread)
        let currentGen = generation
        worker.async { [weak self] in
            guard let self, self.workerGeneration.get() == currentGen else { return }
            self.detailSampler?.invalidateVolumesCache()
            self.sampleOnce(generation: currentGen)
        }
    }

    func refreshListeningPortsNow() {
        precondition(Thread.isMainThread)
        let currentGen = generation
        worker.async { [weak self] in
            guard let self, self.workerGeneration.get() == currentGen else { return }
            self.detailSampler?.invalidateListeningPortsCache()
            self.sampleOnce(generation: currentGen)
        }
    }

    func refreshAfterFanChange() {
        precondition(Thread.isMainThread)
        guard menuVisible, !paused else { return }
        let currentGen = generation
        for delay in [1.2, 3.2] {
            worker.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self,
                      self.workerGeneration.get() == currentGen,
                      self.activeRequest.get().readsDetails else { return }
                self.sampleOnce(generation: currentGen, forceTemperatureAndFans: true)
            }
        }
    }

    func refreshAfterChargingChange() {
        precondition(Thread.isMainThread)
        guard menuVisible, !paused else { return }
        let currentGen = generation
        for delay in [1.2, 3.0] {
            worker.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self,
                      self.workerGeneration.get() == currentGen,
                      self.activeRequest.get().readsDetails else { return }
                self.sampleOnce(generation: currentGen)
            }
        }
    }

    func runningAppsSnapshot() -> [pid_t: RunningAppMeta] {
        let cached = runningApps.get()
        if !cached.isEmpty || !Thread.isMainThread {
            return cached
        }
        refreshRunningAppsCache()
        return runningApps.get()
    }

    private func refreshRunningAppsCache() {
        precondition(Thread.isMainThread)
        var map: [pid_t: RunningAppMeta] = [:]
        let apps = NSWorkspace.shared.runningApplications
        map.reserveCapacity(apps.count)
        for app in apps {
            let pid = app.processIdentifier
            guard pid > 0 else { continue }
            let policy = app.activationPolicy
            map[pid] = RunningAppMeta(
                pid: pid,
                localizedName: app.localizedName ?? "",
                bundleIdentifier: app.bundleIdentifier,
                bundlePath: app.bundleURL?.path,
                isRegularOrAccessory: policy == .regular || policy == .accessory
            )
        }
        runningApps.set(map)
    }

    private func installAppWorkspaceObservers() {
        guard appWorkspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        appWorkspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshRunningAppsCache()
        })
        appWorkspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshRunningAppsCache()
        })
    }

    private func removeAppWorkspaceObservers() {
        guard !appWorkspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for observer in appWorkspaceObservers {
            center.removeObserver(observer)
        }
        appWorkspaceObservers.removeAll()
    }

    func setMenuBarOccluded(_ occluded: Bool) {
        precondition(Thread.isMainThread)
        setPausedState { $0.menuBarOccluded = occluded }
    }

    func setSettingsVisible(_ visible: Bool) {
        precondition(Thread.isMainThread)
        settingsVisible.set(visible)
        setPausedState { $0.settingsVisibleMain = visible }
        if visible {
            let latest = latestState.get()
            if latest.snapshot.sampledAt != snapshot.sampledAt {
                history = latest.history
                snapshot = latest.snapshot
            }
        }
    }

    func updateMenuBarTarget(
        _ target: MenuBarRenderTarget?,
        renderedVisual: PerformanceMenuBarImage.VisualKey? = nil,
        renderedSlotKeys: [PerformanceMenuBarImage.MenuBarSlotKey]? = nil,
        renderedTint: PerformanceMenuBarImage.Tint? = nil,
        renderedStatic: Bool = false
    ) {
        precondition(Thread.isMainThread)
        if target != nil {
            PerformanceMenuBarImage.prepareForBackgroundRendering()
        }
        renderState.update { state in
            state.target = target
            state.epoch &+= 1
            if let renderedVisual, let renderedTint {
                state.lastDelivered = DeliveredVisual(key: renderedVisual, tint: renderedTint)
                state.lastSlotKeys = renderedSlotKeys
                state.staticDelivered = renderedStatic
            } else {
                state.lastDelivered = nil
                state.lastSlotKeys = nil
                state.staticDelivered = false
            }
        }
    }

    private func refreshSampling(intervalChanged: Bool, pausedChanged: Bool = false) {
        let plan = Self.samplingPlan(
            enabled: enabled,
            barMetrics: barMetrics,
            menuVisible: menuVisible,
            tab: detailTab,
            processSort: processSort,
            showBluetoothBattery: showBluetoothBattery,
            listeningPortsExpanded: showListeningPorts && listeningPortsExpanded
        )
        let request = SamplingRequest(plan: plan)
        let previous = activeRequest.get()
        let requestChanged = previous != request
        guard requestChanged || intervalChanged || pausedChanged else { return }
        activeRequest.set(request)
        if request.metrics.isEmpty {
            tearDown(resetData: true)
            return
        }
        if !request.readsDetails {
            worker.async { [weak self] in
                guard let self, !self.activeRequest.get().readsDetails else { return }
                self.detailSampler = nil
                self.workerDetailHistory = PerformanceDetailHistory()
                self.sampler?.clearDetailedSensorCache()
            }
        }
        if paused {
            tearDown(resetData: false)
            return
        }
        syncAppNetworkTrafficStream()
        // 复用同一个采样器与 CPU 基线。菜单收起后按原间隔继续采集菜单栏勾选的项目。
        let closingMenu = previous.readsDetails && !request.readsDetails
        startTimer(immediate: timer == nil || (requestChanged && !closingMenu))
    }

    func stop() {
        precondition(Thread.isMainThread)
        enabled = false
        menuVisible = false
        listeningPortsExpanded = false
        if processSort == .network {
            processSort = .cpu
        }
        stopAppNetworkTrafficStream(clearSnapshot: false)
        AppNetworkTrafficStream.terminateTrackedProcess(activeAppNetworkPID)
        removeLifecycleObservers()
        removeAppWorkspaceObservers()
        runningApps.set([:])
        settingsVisibleMain = false
        menuBarOccluded = false
        menuBarHidden = false
        settingsVisible.set(false)
        barMetrics = []
        activeRequest.set(SamplingRequest())
        renderState.update { state in
            state.target = nil
            state.epoch &+= 1
            state.lastDelivered = nil
            state.lastSlotKeys = nil
            state.staticDelivered = false
        }
        tearDown(resetData: true)
    }

    private func handlePowerStateChange() {
        let nowLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard nowLowPower != lowPowerMode else { return }
        lowPowerMode = nowLowPower
        updateSamplingCadence()
    }

    private func handlePowerSourceChange(_ nowOnBattery: Bool) {
        guard nowOnBattery != onBattery else { return }
        onBattery = nowOnBattery
        updateSamplingCadence()
    }

    private func updateSamplingCadence() {
        let request = activeRequest.get()
        let cadence = effectiveCadence(readsDetails: request.readsDetails)
        temperatureMinInterval.set(cadence.temperatureInterval)
        if timer != nil {
            // 电源或低电量模式切换时仅更新定时器频率，不重置历史或硬件连接。
            startTimer(immediate: false)
        }
    }

    func effectiveCadence(readsDetails _: Bool) -> Cadence {
        Self.samplingCadence(for: refreshInterval, lowPowerMode: lowPowerMode, onBattery: onBattery)
    }

    private func setPausedState(_ update: (PerformanceMonitor) -> Void) {
        let wasPaused = paused
        update(self)
        let nowPaused = paused
        guard wasPaused != nowPaused else { return }
        if nowPaused {
            tearDown(resetData: false)
        } else if !activeRequest.get().metrics.isEmpty {
            syncAppNetworkTrafficStream()
            startTimer()
        }
    }

    func releaseIdleMemory() {
        precondition(Thread.isMainThread)
        guard !menuVisible else { return }
        MainActor.assumeIsolated {
            AppIconCache.shared.removeAll()
        }
        worker.async { [weak self] in
            guard let self, !self.activeRequest.get().readsDetails else { return }
            self.detailSampler = nil
            self.workerDetailHistory = PerformanceDetailHistory()
            self.sampler?.clearDetailedSensorCache()
        }
    }

    private func tearDown(resetData: Bool) {
        stopAppNetworkTrafficStream(clearSnapshot: false)
        generation += 1
        workerGeneration.set(generation)
        timer?.cancel()
        timer = nil
        let clearDetails = !menuVisible
        if resetData {
            objectWillChange.send()
            history = PerformanceHistory()
            snapshot = PerformanceSnapshot()
            detailSnapshot = PerformanceDetailSnapshot()
            detailHistory = PerformanceDetailHistory()
            latestState.set((PerformanceSnapshot(), PerformanceHistory()))
            renderState.update { state in
                state.epoch &+= 1
                state.lastDelivered = nil
                state.lastSlotKeys = nil
                state.staticDelivered = false
            }
        } else if clearDetails {
            objectWillChange.send()
            detailSnapshot = PerformanceDetailSnapshot()
            detailHistory = PerformanceDetailHistory()
        }
        worker.async { [weak self] in
            self?.sampler = nil
            self?.detailSampler = nil
            self?.workerLayerRenderer = nil
            if resetData {
                self?.workerHistory = PerformanceHistory()
                self?.workerDetailHistory = PerformanceDetailHistory()
                self?.alertEvaluator.reset()
                self?.cachedAlertBluetoothBatteries = []
                self?.lastAlertBluetoothScanAt = 0
            } else if clearDetails {
                self?.workerDetailHistory = PerformanceDetailHistory()
            }
        }
    }

    private func startTimer(immediate: Bool = true) {
        generation += 1
        let currentGeneration = generation
        workerGeneration.set(currentGeneration)
        timer?.cancel()
        timer = nil
        let request = activeRequest.get()
        guard !request.metrics.isEmpty, !paused else { return }

        let cadence = effectiveCadence(readsDetails: request.readsDetails)
        temperatureMinInterval.set(cadence.temperatureInterval)
        let source = DispatchSource.makeTimerSource(queue: worker)
        let deadline: DispatchTime = immediate ? .now() : .now() + cadence.interval
        source.schedule(deadline: deadline, repeating: cadence.interval, leeway: cadence.leeway)
        source.setEventHandler { [weak self] in
            self?.sampleOnce(generation: currentGeneration)
        }
        timer = source
        source.resume()
    }

    private func sampleOnce(generation currentGeneration: Int, forceTemperatureAndFans: Bool = false) {
        guard workerGeneration.get() == currentGeneration else { return }
        let request = activeRequest.get()
        guard !request.metrics.isEmpty else { return }
        if sampler == nil { sampler = SystemMetricsSampler() }
        guard let activeSampler = sampler else { return }
        let sample = activeSampler.sample(
            metrics: request.metrics,
            temperatureMinInterval: forceTemperatureAndFans ? 0 : temperatureMinInterval.get(),
            readsFans: request.readsFans,
            keepsSMCAlive: request.keepsSMCAlive,
            sampledForMenu: request.readsDetails
        )
        guard workerGeneration.get() == currentGeneration else { return }

        workerHistory.append(sample)
        latestState.set((sample, workerHistory))

        var detailSample: PerformanceDetailSnapshot?
        if request.readsDetails {
            if detailSampler == nil { detailSampler = SystemDetailSampler() }
            if let activeDetailSampler = detailSampler {
                let sampledDetail = activeDetailSampler.sample(
                    baseSnapshot: sample,
                    metricsSampler: activeSampler,
                    runningApps: runningApps.get(),
                    isLowPowerMode: lowPowerMode,
                    scope: request.detailScope,
                    processMode: request.processMode
                )
                guard workerGeneration.get() == currentGeneration else { return }
                detailSample = sampledDetail
                if request.detailScope.contains(.appNetworkTraffic) {
                    if let window = workerAppNetworkAccumulator.consume() {
                        workerAppNetworkTraffic = aggregateAppNetworkWindow(window)
                        workerAppNetworkTrafficPending = false
                    }
                    detailSample?.appNetworkTraffic = workerAppNetworkTraffic
                    detailSample?.appNetworkTrafficPending = workerAppNetworkTrafficPending
                }
                if request.detailScope.contains(.trendHistory) {
                    workerDetailHistory.append(PerformanceDetailTrendPoint(
                        cpuTotal: sampledDetail.cpuBreakdown?.total ?? sample.cpu,
                        cpuUser: sampledDetail.cpuBreakdown?.user ?? sample.cpu,
                        cpuSystem: sampledDetail.cpuBreakdown?.system,
                        gpu: sample.gpu,
                        memoryPercent: sample.memory?.percent,
                        downloadBytesPerSecond: sample.network?.downloadBytesPerSecond,
                        uploadBytesPerSecond: sample.network?.uploadBytesPerSecond
                    ))
                } else {
                    workerDetailHistory = PerformanceDetailHistory()
                }
            }
        } else {
            detailSampler = nil
            workerDetailHistory = PerformanceDetailHistory()
        }

        let needsFollowUp = sample.cpuPending
            || sample.networkPending
            || (detailSample.map { $0.cpuCoresPending || $0.diskIOPending || $0.processCPUPending } ?? false)
        if needsFollowUp {
            // 首次启用或展开浮窗时在后台延迟补采一次以尽快呈现首屏读数，无需经主线程跳转。
            let delay: DispatchTimeInterval = request.readsDetails ? .milliseconds(400) : .seconds(1)
            worker.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.sampleOnce(generation: currentGeneration)
            }
        }

        let currentAlertConfig = alertConfig.get()
        if currentAlertConfig.alertsEnabled {
            let nowUptime = ProcessInfo.processInfo.systemUptime
            let pressure = detailSample?.memory?.pressure
                ?? MemoryPressureLevel.currentSystemLevel(usedPercent: sample.memory?.percent ?? 0)
            let bluetoothReadings: [BluetoothBatteryReading]
            if let detailSample, request.detailScope.contains(.bluetooth) {
                bluetoothReadings = detailSample.bluetoothBatteries
                cachedAlertBluetoothBatteries = bluetoothReadings
                lastAlertBluetoothScanAt = nowUptime
            } else if lastAlertBluetoothScanAt == 0 || (nowUptime - lastAlertBluetoothScanAt) >= 60 {
                lastAlertBluetoothScanAt = nowUptime
                cachedAlertBluetoothBatteries = BluetoothBatteryReader.readConnectedDevices()
                bluetoothReadings = cachedAlertBluetoothBatteries
            } else {
                bluetoothReadings = cachedAlertBluetoothBatteries
            }
            let alerts = alertEvaluator.evaluate(
                snapshot: sample,
                detail: detailSample,
                memoryPressure: pressure,
                bluetoothBatteries: bluetoothReadings,
                config: currentAlertConfig,
                now: Date()
            )
            if !alerts.isEmpty {
                PerformanceAlertNotifier.notify(alerts)
            }
        }

        var renderedFrame: MenuBarFrame?
        let renderSnapshot = renderState.get()
        if let target = renderSnapshot.target, target.config.isActive {
            let visualKey = PerformanceMenuBarImage.visualKey(
                snapshot: sample,
                history: workerHistory,
                configuration: target.config,
                needsAttention: target.needsAttention,
                scale: target.scale,
                trioSlot: target.trioSlot
            )
            let candidate = DeliveredVisual(key: visualKey, tint: target.tint)
            if !renderSnapshot.staticDelivered || renderSnapshot.lastDelivered != candidate {
                if workerLayerRenderer == nil { workerLayerRenderer = PerformanceMenuBarLayerRenderer() }
                if let update = workerLayerRenderer?.renderIncremental(
                    snapshot: sample,
                    history: workerHistory,
                    configuration: target.config,
                    needsAttention: target.needsAttention,
                    tint: target.tint,
                    scale: target.scale,
                    brandCG: target.brandCG,
                    emitStatic: !renderSnapshot.staticDelivered,
                    trioSlot: target.trioSlot,
                    previousVisual: renderSnapshot.lastDelivered?.key,
                    previousTint: renderSnapshot.lastDelivered?.tint,
                    previousSlotKeys: renderSnapshot.lastSlotKeys
                ) {
                    let committed = renderState.update { state -> Bool in
                        guard state.epoch == renderSnapshot.epoch else { return false }
                        state.lastDelivered = candidate
                        state.lastSlotKeys = update.slotKeys
                        if update.staticLayer != nil {
                            state.staticDelivered = true
                        }
                        return true
                    }
                    if committed {
                        renderedFrame = MenuBarFrame(update: update)
                    }
                }
            }
        }

        let shouldPublish = settingsVisible.get() || request.readsDetails || !hasMenuBarFrameHandler.get()
        guard renderedFrame != nil || shouldPublish else { return }

        let historySnapshot = shouldPublish ? workerHistory : nil
        let detailHistorySnapshot = (shouldPublish && detailSample != nil && request.detailScope.contains(.trendHistory))
            ? workerDetailHistory
            : nil
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == currentGeneration else { return }
            let clearsDetailHistory = detailSample != nil && detailHistorySnapshot == nil && !self.detailHistory.points.isEmpty
            if historySnapshot != nil || detailSample != nil || detailHistorySnapshot != nil || clearsDetailHistory {
                self.objectWillChange.send()
            }
            if let historySnapshot {
                self.history = historySnapshot
                self.snapshot = sample
            }
            if let detailSample {
                self.detailSnapshot = self.menuVisible
                    ? detailSample.mergingUnselectedFields(
                        from: self.detailSnapshot,
                        scope: request.detailScope,
                        processMode: request.processMode
                    )
                    : detailSample
            }
            if let detailHistorySnapshot {
                self.detailHistory = detailHistorySnapshot
            } else if clearsDetailHistory {
                self.detailHistory = PerformanceDetailHistory()
            }
            if let renderedFrame, self.renderState.withLock({ $0.epoch == renderSnapshot.epoch }) {
                self.onMenuBarFrame?(renderedFrame)
            }
        }
    }

    #if DEBUG
    func showPreview(
        snapshot: PerformanceSnapshot,
        history: PerformanceHistory,
        detailSnapshot: PerformanceDetailSnapshot,
        detailHistory: PerformanceDetailHistory
    ) {
        self.effectLevel = .off
        self.objectWillChange.send()
        self.snapshot = snapshot
        self.history = history
        self.detailSnapshot = detailSnapshot
        self.detailHistory = detailHistory
    }
    #endif
}
