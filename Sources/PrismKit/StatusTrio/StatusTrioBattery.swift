// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import IOKit
import IOKit.ps

/// 监听并读取内置电池实时状态（直接复用 BatteryDetails.parse，纯只读 IOKit，无电池台式机优雅降级）。
@MainActor
final class StatusTrioBatteryController {
    var onChange: ((BatteryDetails?) -> Void)?
    private(set) var battery: BatteryDetails?
    var hasBattery: Bool { battery != nil }

    private var active = false
    private var batteryService: io_service_t = 0
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var lowPowerObserver: NSObjectProtocol?

    deinit {
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        if let lowPowerObserver {
            NotificationCenter.default.removeObserver(lowPowerObserver)
        }
        if batteryService != 0 {
            IOObjectRelease(batteryService)
        }
    }

    // MARK: - Pure Helpers

    nonisolated static func formatRemainingTime(minutes: Int?) -> String? {
        guard let minutes, minutes > 0, minutes < 24 * 60 else { return nil }
        let hours = minutes / 60
        let mins = minutes % 60
        if hours > 0 {
            return L("%ld时 %ld分", hours, mins)
        }
        return L("%ld分", max(1, mins))
    }

    nonisolated static func statusSummary(for battery: BatteryDetails) -> String {
        if battery.isCharging {
            if let remaining = formatRemainingTime(minutes: battery.timeRemainingMinutes) {
                return L("正在充电 · 约 %@ 充满", remaining)
            }
            return L("正在充电")
        }
        if battery.externalConnected && (battery.isFullyCharged || battery.percent >= 99) {
            return L("已充满 · 电源适配器供电")
        }
        if battery.externalConnected {
            return L("已连接电源 · 未在充电")
        }
        if let remaining = formatRemainingTime(minutes: battery.timeRemainingMinutes) {
            return L("使用电池 · 预计可用 %@", remaining)
        }
        return L("使用电池供电")
    }

    // MARK: - Lifecycle

    func start() {
        guard !active else { return }
        active = true
        installPowerObserversIfNeeded()
        refresh()
    }

    func stop() {
        active = false
        removePowerObservers()
        if batteryService != 0 {
            IOObjectRelease(batteryService)
            batteryService = 0
        }
    }

    func refresh() {
        let next = readBatteryDetails()
        if next != battery {
            battery = next
            onChange?(next)
        }
    }

    static func openBatterySystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Observers & IOKit Read

    private func installPowerObserversIfNeeded() {
        if powerSourceRunLoopSource == nil {
            let opaqueSelf = Unmanaged.passUnretained(self).toOpaque()
            if let source = IOPSNotificationCreateRunLoopSource({ context in
                guard let context else { return }
                let controller = Unmanaged<StatusTrioBatteryController>.fromOpaque(context).takeUnretainedValue()
                Task { @MainActor in
                    controller.refresh()
                }
            }, opaqueSelf)?.takeRetainedValue() {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                powerSourceRunLoopSource = source
            }
        }

        if lowPowerObserver == nil {
            lowPowerObserver = NotificationCenter.default.addObserver(
                forName: NSNotification.Name.NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        }
    }

    private func removePowerObservers() {
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            powerSourceRunLoopSource = nil
        }
        if let lowPowerObserver {
            NotificationCenter.default.removeObserver(lowPowerObserver)
            self.lowPowerObserver = nil
        }
    }

    private func readBatteryDetails() -> BatteryDetails? {
        if batteryService != 0, IORegistryEntryInPlane(batteryService, kIOServicePlane) == 0 {
            IOObjectRelease(batteryService)
            batteryService = 0
        }
        if batteryService == 0 {
            let matched = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            guard matched != 0 else { return nil }
            batteryService = matched
        }

        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(batteryService, &unmanagedProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = unmanagedProps?.takeRetainedValue() as? [String: Any]
        else {
            IOObjectRelease(batteryService)
            batteryService = 0
            return nil
        }

        return BatteryDetails.parse(
            properties: props,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            smcBatteryTemp: nil,
            smcPower: nil
        )
    }
}
