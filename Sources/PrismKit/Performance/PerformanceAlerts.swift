// SPDX-License-Identifier: MIT

import Foundation
import UserNotifications

/// 纯状态评估器：判断 CPU 持续高占用、内存压力紧张与蓝牙外设低电量是否达到提醒条件，并执行每类提醒 15 分钟冷却去重。
final class PerformanceAlertEvaluator {
    enum AlertKind: Hashable {
        case highCPU
        case memoryPressure
        case bluetoothLowBattery(id: String)
    }

    struct AlertPayload: Equatable {
        let kind: AlertKind
        let title: String
        let body: String
    }

    let sustainedCPUTicks: Int
    let sustainedMemoryTicks: Int
    let cooldownInterval: TimeInterval

    private var highCPUStreak = 0
    private var highMemoryStreak = 0
    private var lastAlertDates: [AlertKind: Date] = [:]

    init(
        sustainedCPUTicks: Int = 3,
        sustainedMemoryTicks: Int = 2,
        cooldownInterval: TimeInterval = 15 * 60
    ) {
        self.sustainedCPUTicks = max(1, sustainedCPUTicks)
        self.sustainedMemoryTicks = max(1, sustainedMemoryTicks)
        self.cooldownInterval = max(0, cooldownInterval)
    }

    func reset() {
        highCPUStreak = 0
        highMemoryStreak = 0
        lastAlertDates.removeAll()
    }

    func evaluate(
        snapshot: PerformanceSnapshot,
        detail: PerformanceDetailSnapshot? = nil,
        memoryPressure: MemoryPressureLevel? = nil,
        bluetoothBatteries: [BluetoothBatteryReading]? = nil,
        config: PerformanceConfig,
        now: Date = Date()
    ) -> [AlertPayload] {
        evaluate(
            cpuPercent: snapshot.cpu,
            memoryPercent: snapshot.memory?.percent,
            memoryPressure: memoryPressure ?? detail?.memory?.pressure,
            bluetoothBatteries: bluetoothBatteries ?? detail?.bluetoothBatteries ?? [],
            config: config,
            now: now
        )
    }

    func evaluate(
        cpuPercent: Double?,
        memoryPercent: Double?,
        memoryPressure: MemoryPressureLevel?,
        bluetoothBatteries: [BluetoothBatteryReading],
        config: PerformanceConfig,
        now: Date = Date()
    ) -> [AlertPayload] {
        guard config.alertsEnabled else {
            reset()
            return []
        }

        var triggered: [AlertPayload] = []

        // 1. 持续高 CPU 占用
        let cpuThreshold = Double(min(max(config.cpuAlertThreshold, 50), 99))
        if let cpuPercent, cpuPercent.isFinite, cpuPercent >= cpuThreshold {
            highCPUStreak += 1
            if highCPUStreak >= sustainedCPUTicks, canFire(.highCPU, now: now) {
                lastAlertDates[.highCPU] = now
                triggered.append(AlertPayload(
                    kind: .highCPU,
                    title: L("CPU 占用持续过高"),
                    body: L("当前 CPU 占用已达 %ld%%（阈值 %ld%%）", Int(cpuPercent.rounded()), Int(cpuThreshold))
                ))
            }
        } else {
            highCPUStreak = 0
        }

        // 2. 内存压力紧张或占用 >= 92%
        let isMemoryCritical = (memoryPressure == .critical)
            || (memoryPercent.map { $0.isFinite && $0 >= 92 } ?? false)
        if isMemoryCritical {
            highMemoryStreak += 1
            if highMemoryStreak >= sustainedMemoryTicks, canFire(.memoryPressure, now: now) {
                lastAlertDates[.memoryPressure] = now
                let body: String
                if let memoryPercent, memoryPercent.isFinite {
                    body = L("当前内存已用 %ld%%，系统内存压力紧张", Int(memoryPercent.rounded()))
                } else {
                    body = L("系统内存压力紧张，建议关闭不用的应用")
                }
                triggered.append(AlertPayload(
                    kind: .memoryPressure,
                    title: L("内存压力紧张"),
                    body: body
                ))
            }
        } else {
            highMemoryStreak = 0
        }

        // 3. 蓝牙外设低电量
        let btThreshold = min(max(config.bluetoothLowBatteryThreshold, 5), 40)
        for device in bluetoothBatteries {
            guard let percent = device.primaryPercent, percent <= btThreshold else { continue }
            let kind = AlertKind.bluetoothLowBattery(id: device.id)
            if canFire(kind, now: now) {
                lastAlertDates[kind] = now
                triggered.append(AlertPayload(
                    kind: kind,
                    title: L("蓝牙外设电量低"),
                    body: L("%@ 剩余电量 %ld%%", device.name, percent)
                ))
            }
        }

        return triggered
    }

    private func canFire(_ kind: AlertKind, now: Date) -> Bool {
        guard let last = lastAlertDates[kind] else { return true }
        return now.timeIntervalSince(last) >= cooldownInterval
    }
}

/// 系统通知发送器：仅在 `.app` 包且已获通知权限时调用 `UNUserNotificationCenter`，避免命令行测试二进制崩溃。
enum PerformanceAlertNotifier {
    private static var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    static func requestAuthorizationIfNeeded() {
        guard isAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    static func notify(_ alerts: [PerformanceAlertEvaluator.AlertPayload]) {
        guard !alerts.isEmpty, isAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            for alert in alerts {
                let content = UNMutableNotificationContent()
                content.title = alert.title
                content.body = alert.body
                content.sound = .default
                let request = UNNotificationRequest(
                    identifier: identifier(for: alert.kind),
                    content: content,
                    trigger: nil
                )
                center.add(request, withCompletionHandler: nil)
            }
        }
    }

    private static func identifier(for kind: PerformanceAlertEvaluator.AlertKind) -> String {
        switch kind {
        case .highCPU:
            return "prismkit.perf.alert.cpu"
        case .memoryPressure:
            return "prismkit.perf.alert.memory"
        case .bluetoothLowBattery(let id):
            return "prismkit.perf.alert.bt.\(id)"
        }
    }
}
