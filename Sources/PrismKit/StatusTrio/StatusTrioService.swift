// SPDX-License-Identifier: MIT

import Foundation

/// Status Trio 统一状态聚合与生命周期调度中心：协调音频、网络、蓝牙与电池控制器，并在停用或休眠时释放监听。
@MainActor
final class StatusTrioService: ObservableObject {
    private(set) static var isInstantiated = false
    static let shared = StatusTrioService()

    @Published private(set) var audio = StatusTrioAudioState()
    @Published private(set) var network = StatusTrioNetworkState()
    @Published private(set) var bluetooth = StatusTrioBluetoothState()
    @Published private(set) var battery: BatteryDetails?
    @Published private(set) var hasBattery = false
    @Published private(set) var chargingState: StatusTrioChargingVisualState = .system
    @Published private(set) var lastRefreshedAt: Date?

    let audioController = StatusTrioAudioController()
    let networkController = StatusTrioNetworkController()
    let bluetoothController = StatusTrioBluetoothController()
    let batteryController = StatusTrioBatteryController()

    private var enabled = false
    private var paused = false
    private var popoverVisible = false
    private var refreshTimer: Timer?
    private var refreshTimerInterval: TimeInterval = 0

    private init() {
        Self.isInstantiated = true

        audioController.onChange = { [weak self] next in
            self?.audio = next
            self?.lastRefreshedAt = Date()
        }
        networkController.onChange = { [weak self] next in
            self?.network = next
            self?.lastRefreshedAt = Date()
        }
        bluetoothController.onChange = { [weak self] next in
            self?.bluetooth = next
            self?.lastRefreshedAt = Date()
        }
        batteryController.onChange = { [weak self] next in
            self?.battery = next
            self?.hasBattery = (next != nil)
            self?.lastRefreshedAt = Date()
        }
        if ChargingManager.isInstantiated {
            chargingState = ChargingManager.shared.statusTrioVisualState
        }
    }

    func apply(enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        updateControllersState()
    }

    func setPaused(_ paused: Bool) {
        guard self.paused != paused else { return }
        self.paused = paused
        updateControllersState()
    }

    func setPopoverVisible(_ visible: Bool) {
        guard popoverVisible != visible else { return }
        popoverVisible = visible
        if visible && enabled && !paused {
            refreshAll(includeBluetooth: true)
        } else if !visible {
            networkController.clearTransientScanState()
        }
        scheduleRefreshTimer()
    }

    func stop() {
        enabled = false
        popoverVisible = false
        stopRefreshTimer()
        audioController.stop()
        networkController.stop()
        batteryController.stop()
    }

    func refreshAll(includeBluetooth: Bool = true) {
        guard enabled else { return }
        audioController.refresh()
        networkController.refresh()
        batteryController.refresh()
        if includeBluetooth {
            bluetoothController.refresh()
        }
        if ChargingManager.isInstantiated {
            chargingState = ChargingManager.shared.statusTrioVisualState
        }
        lastRefreshedAt = Date()
    }

    func updateChargingState(_ next: StatusTrioChargingVisualState) {
        guard chargingState != next else { return }
        chargingState = next
        lastRefreshedAt = Date()
    }

    func refreshBatteryAfterChargingChange() {
        guard enabled, !paused else { return }
        batteryController.refresh()
        for delay in [1.2, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.enabled, !self.paused else { return }
                self.batteryController.refresh()
            }
        }
    }

    func iconState(config: StatusTrioConfig) -> StatusTrioIconState {
        StatusTrioIconState(
            style: config.iconStyle,
            size: config.iconSize,
            colorMode: config.colorMode,
            hasBattery: hasBattery,
            batteryPercent: battery?.percent ?? 100,
            isCharging: battery?.isCharging ?? false,
            externalConnected: battery?.externalConnected ?? false,
            isLowPowerMode: battery?.isLowPowerMode ?? false,
            chargingState: chargingState,
            connectionKind: network.connectionKind,
            signalBars: network.signalBars,
            isBluetoothAudioActive: config.prioritizeBluetoothAudio && audio.isBluetoothOutputActive,
            volume: audio.outputVolume,
            isOutputMuted: audio.isOutputMuted
        )
    }

    // MARK: - Private Scheduling

    private func updateControllersState() {
        let shouldRun = enabled && !paused
        if shouldRun {
            audioController.start()
            networkController.start()
            batteryController.start()
            if ChargingManager.isInstantiated {
                chargingState = ChargingManager.shared.statusTrioVisualState
            }
            if popoverVisible {
                bluetoothController.refresh()
            }
        } else {
            audioController.stop()
            networkController.stop()
            batteryController.stop()
        }
        scheduleRefreshTimer()
    }

    nonisolated static func refreshCadence(popoverVisible: Bool) -> (interval: TimeInterval, tolerance: TimeInterval) {
        popoverVisible ? (4.0, 0.5) : (60.0, 15.0)
    }

    private func refreshBackgroundTick() {
        guard enabled, !paused else { return }
        networkController.refresh()
        if ChargingManager.isInstantiated {
            chargingState = ChargingManager.shared.statusTrioVisualState
        }
    }

    private func scheduleRefreshTimer() {
        guard enabled && !paused else {
            stopRefreshTimer()
            return
        }
        let cadence = Self.refreshCadence(popoverVisible: popoverVisible)
        guard refreshTimer == nil || refreshTimerInterval != cadence.interval else { return }
        stopRefreshTimer()
        refreshTimerInterval = cadence.interval
        let timer = Timer(timeInterval: cadence.interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.enabled, !self.paused else { return }
                if self.popoverVisible {
                    self.refreshAll(includeBluetooth: true)
                } else {
                    self.refreshBackgroundTick()
                }
            }
        }
        timer.tolerance = cadence.tolerance
        RunLoop.main.add(timer, forMode: popoverVisible ? .common : .default)
        refreshTimer = timer
    }

    private func stopRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        refreshTimerInterval = 0
    }

    #if DEBUG
    func showPreview(
        audio: StatusTrioAudioState,
        network: StatusTrioNetworkState,
        bluetooth: StatusTrioBluetoothState,
        battery: BatteryDetails?,
        chargingState: StatusTrioChargingVisualState = .system
    ) {
        self.audio = audio
        self.network = network
        self.bluetooth = bluetooth
        self.battery = battery
        self.hasBattery = (battery != nil)
        self.chargingState = chargingState
        self.lastRefreshedAt = Date()
    }
    #endif
}
