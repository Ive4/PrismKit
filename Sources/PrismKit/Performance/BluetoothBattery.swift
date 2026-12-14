// SPDX-License-Identifier: MIT

import Foundation
import IOKit

enum BluetoothDeviceKind: String, Equatable {
    case headphones
    case keyboard
    case mouse
    case trackpad
    case gamepad
    case other

    var symbol: String {
        switch self {
        case .headphones: "headphones"
        case .keyboard: "keyboard"
        case .mouse: "computermouse"
        case .trackpad: "trackpad"
        case .gamepad: "gamecontroller"
        case .other: "dot.radiowaves.left.and.right"
        }
    }
}

struct BluetoothBatteryReading: Equatable, Identifiable {
    let id: String
    let name: String
    let kind: BluetoothDeviceKind
    let percent: Int?
    let leftPercent: Int?
    let rightPercent: Int?
    let casePercent: Int?

    var primaryPercent: Int? {
        if let percent { return percent }
        let parts = [leftPercent, rightPercent].compactMap { $0 }
        return parts.min() ?? casePercent
    }

    static func inferKind(name: String, primaryUsage: Int?) -> BluetoothDeviceKind {
        let lower = name.lowercased()
        if lower.contains("airpod") || lower.contains("beats") || lower.contains("headphone")
            || lower.contains("earbud") || lower.contains("buds") || lower.contains("wh-")
            || lower.contains("wf-") || lower.contains("耳机") {
            return .headphones
        }
        if lower.contains("trackpad") || lower.contains("触控板") {
            return .trackpad
        }
        if lower.contains("keyboard") || lower.contains("键盘") || primaryUsage == 6 {
            return .keyboard
        }
        if lower.contains("mouse") || lower.contains("鼠标") || primaryUsage == 2 {
            return .mouse
        }
        if lower.contains("controller") || lower.contains("gamepad") || lower.contains("dualsense")
            || lower.contains("xbox") || lower.contains("手柄") || primaryUsage == 5 {
            return .gamepad
        }
        return .other
    }

    static func parse(properties: [String: Any]) -> BluetoothBatteryReading? {
        let transport = (properties["Transport"] as? String)?.lowercased() ?? ""
        let isBluetooth = transport.contains("bluetooth")
        // 仅展示蓝牙/无线外设，跳过内置触控板或有线 HID
        guard isBluetooth || properties["BatteryPercentLeft"] != nil || properties["BatteryPercentRight"] != nil else {
            return nil
        }

        let single = clampPercent((properties["BatteryPercent"] as? NSNumber)?.intValue
            ?? (properties["BatteryPercentSingle"] as? NSNumber)?.intValue)
        let left = clampPercent((properties["BatteryPercentLeft"] as? NSNumber)?.intValue)
        let right = clampPercent((properties["BatteryPercentRight"] as? NSNumber)?.intValue)
        let caseLevel = clampPercent((properties["BatteryPercentCase"] as? NSNumber)?.intValue)
        guard single != nil || left != nil || right != nil || caseLevel != nil else { return nil }

        let rawName = (properties["Product"] as? String)
            ?? (properties["DeviceName"] as? String)
            ?? (properties["BluetoothDeviceName"] as? String)
            ?? ""
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        let address = ((properties["DeviceAddress"] as? String)
            ?? (properties["SerialNumber"] as? String)
            ?? name).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let usage = (properties["PrimaryUsage"] as? NSNumber)?.intValue
        let kind = inferKind(name: name, primaryUsage: usage)

        return BluetoothBatteryReading(
            id: address,
            name: name,
            kind: kind,
            percent: single,
            leftPercent: left,
            rightPercent: right,
            casePercent: caseLevel
        )
    }

    private static func clampPercent(_ raw: Int?) -> Int? {
        guard let raw, raw >= 0, raw <= 100 else { return nil }
        return raw
    }
}

/// 只读枚举 IOKit 中已连接的蓝牙外设电量（键盘、鼠标、触控板、耳机、手柄等），无需蓝牙权限弹窗。
enum BluetoothBatteryReader {
    static func readConnectedDevices() -> [BluetoothBatteryReading] {
        var byID: [String: BluetoothBatteryReading] = [:]
        for serviceName in ["AppleDeviceManagementHIDEventService", "IOBluetoothHIDDriver"] {
            scanService(named: serviceName, into: &byID)
        }
        return byID.values.sorted { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func scanService(named serviceName: String, into result: inout [String: BluetoothBatteryReading]) {
        guard let matching = IOServiceMatching(serviceName) else { return }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            var unmanagedProps: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &unmanagedProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = unmanagedProps?.takeRetainedValue() as? [String: Any],
                  let reading = BluetoothBatteryReading.parse(properties: dict)
            else { continue }

            // 同一设备若出现多个 HID 节点，优先保留信息更完整的一条
            if let existing = result[reading.id] {
                let existingParts = [existing.percent, existing.leftPercent, existing.rightPercent, existing.casePercent].compactMap { $0 }.count
                let newParts = [reading.percent, reading.leftPercent, reading.rightPercent, reading.casePercent].compactMap { $0 }.count
                if newParts > existingParts {
                    result[reading.id] = reading
                }
            } else {
                result[reading.id] = reading
            }
        }
    }
}
