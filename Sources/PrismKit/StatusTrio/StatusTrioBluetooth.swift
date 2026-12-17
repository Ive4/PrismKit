// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import IOBluetooth

struct StatusTrioBluetoothDevice: Identifiable, Equatable {
    let id: String
    let address: String
    let name: String
    let kind: BluetoothDeviceKind
    let isConnected: Bool
    let isAudio: Bool
    let battery: BluetoothBatteryReading?
}

struct StatusTrioBluetoothState: Equatable {
    var isPoweredOn: Bool = true
    var devices: [StatusTrioBluetoothDevice] = []
    var busyDeviceIDs: Set<String> = []
    var lastError: String?
}

/// 按需读取已配对蓝牙设备与电量（合并 IOBluetooth 与 IOKit 蓝牙电量），并在后台串行队列执行连接/断开操作。
@MainActor
final class StatusTrioBluetoothController {
    var onChange: ((StatusTrioBluetoothState) -> Void)?
    private(set) var state = StatusTrioBluetoothState()

    private let btQueue = DispatchQueue(label: "io.github.lingcore.winshun.statustrio.bluetooth", qos: .utility)
    private var refreshToken: UInt64 = 0

    // MARK: - Pure Helpers

    nonisolated static func normalizeAddress(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
    }

    nonisolated static func matchBattery(
        address: String,
        name: String,
        readings: [BluetoothBatteryReading]
    ) -> BluetoothBatteryReading? {
        let normAddress = normalizeAddress(address)
        if !normAddress.isEmpty,
           let byAddress = readings.first(where: { normalizeAddress($0.id) == normAddress }) {
            return byAddress
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        return readings.first {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(trimmedName) == .orderedSame
        }
    }

    nonisolated static func inferDeviceKind(name: String, majorClass: UInt32, minorClass: UInt32) -> BluetoothDeviceKind {
        let inferredByName = BluetoothBatteryReading.inferKind(name: name, primaryUsage: nil)
        if inferredByName != .other {
            return inferredByName
        }
        if majorClass == UInt32(kBluetoothDeviceClassMajorAudio) {
            return .headphones
        }
        if majorClass == UInt32(kBluetoothDeviceClassMajorPeripheral) {
            let minor1 = minorClass & 0x30
            if minor1 == UInt32(kBluetoothDeviceClassMinorPeripheral1Keyboard) {
                return .keyboard
            }
            if minor1 == UInt32(kBluetoothDeviceClassMinorPeripheral1Pointing) {
                return .mouse
            }
            let minor2 = minorClass & 0x0F
            if minor2 == UInt32(kBluetoothDeviceClassMinorPeripheral2Gamepad)
                || minor2 == UInt32(kBluetoothDeviceClassMinorPeripheral2Joystick) {
                return .gamepad
            }
        }
        return .other
    }

    nonisolated static func sortDevices(_ devices: [StatusTrioBluetoothDevice]) -> [StatusTrioBluetoothDevice] {
        devices.sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            if lhs.isAudio != rhs.isAudio { return lhs.isAudio }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - Refresh & Connection

    func refresh() {
        refreshToken &+= 1
        let token = refreshToken

        btQueue.async { [weak self] in
            let hostOn = IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON
            let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
            let batteries = BluetoothBatteryReader.readConnectedDevices()

            var built: [StatusTrioBluetoothDevice] = []
            built.reserveCapacity(paired.count)
            var seenIDs: Set<String> = []

            for device in paired {
                let rawAddress = (device.addressString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let name = (device.name ?? rawAddress).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let norm = Self.normalizeAddress(rawAddress)
                let id = norm.isEmpty ? name.lowercased() : norm
                guard seenIDs.insert(id).inserted else { continue }

                let major = UInt32(device.deviceClassMajor)
                let minor = UInt32(device.deviceClassMinor)
                let kind = Self.inferDeviceKind(name: name, majorClass: major, minorClass: minor)
                let isAudio = major == UInt32(kBluetoothDeviceClassMajorAudio) || kind == .headphones
                let connected = device.isConnected()
                let battery = connected ? Self.matchBattery(address: rawAddress, name: name, readings: batteries) : nil

                built.append(StatusTrioBluetoothDevice(
                    id: id,
                    address: rawAddress,
                    name: name,
                    kind: kind,
                    isConnected: connected,
                    isAudio: isAudio,
                    battery: battery
                ))
            }

            let sorted = Self.sortDevices(built)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.refreshToken == token else { return }
                var next = self.state
                next.isPoweredOn = hostOn
                next.devices = sorted
                if next != self.state {
                    self.state = next
                    self.onChange?(next)
                }
            }
        }
    }

    func toggleConnection(deviceID: String) {
        guard let target = state.devices.first(where: { $0.id == deviceID }),
              !state.busyDeviceIDs.contains(deviceID) else { return }

        var next = state
        next.busyDeviceIDs.insert(deviceID)
        next.lastError = nil
        state = next
        onChange?(next)

        let shouldConnect = !target.isConnected
        let targetAddress = target.address

        btQueue.async { [weak self] in
            let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
            let matched = paired.first { device in
                let addr = Self.normalizeAddress(device.addressString ?? "")
                return (!addr.isEmpty && addr == deviceID)
                    || (!targetAddress.isEmpty && (device.addressString ?? "").caseInsensitiveCompare(targetAddress) == .orderedSame)
            }

            let result: IOReturn
            if let matched {
                result = shouldConnect ? matched.openConnection() : matched.closeConnection()
            } else {
                result = kIOReturnNotFound
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                var updated = self.state
                updated.busyDeviceIDs.remove(deviceID)
                if result != kIOReturnSuccess {
                    updated.lastError = shouldConnect
                        ? L("无法连接 %@", target.name)
                        : L("无法断开 %@", target.name)
                }
                self.state = updated
                self.onChange?(updated)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    self?.refresh()
                }
            }
        }
    }

    static func openBluetoothSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            NSWorkspace.shared.open(url)
        }
    }
}
