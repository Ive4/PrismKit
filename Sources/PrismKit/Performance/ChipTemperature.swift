// SPDX-License-Identifier: MIT
// Read-only SMC protocol layout and sensor keys adapted from exelban/stats.
// Copyright (c) 2019 Serhiy Mytrovtsiy. See THIRD_PARTY_NOTICES.md.

import Darwin
import Foundation
import IOKit

/// AppleSMC 用户客户端的 80 字节 ABI。字段顺序和显式 padding 不能调整。
struct SMCReadPacket {
    struct Version {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }
    struct Limits {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpu: UInt32 = 0
        var gpu: UInt32 = 0
        var memory: UInt32 = 0
    }
    struct KeyInfo {
        var size: UInt32 = 0
        var type: UInt32 = 0
        var attributes: UInt8 = 0
    }

    var key: UInt32 = 0
    var version = Version()
    var limits = Limits()
    var info = KeyInfo()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var command: UInt8 = 0
    var data: UInt32 = 0
    var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
                (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}

enum ThermalSensorCategory: String, CaseIterable, Equatable {
    case cpu, gpu, battery, storage, system

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .battery: L("电池")
        case .storage: L("固态硬盘")
        case .system: L("主板与机身")
        }
    }
}

struct ThermalSensorReading: Equatable, Identifiable {
    let id: String
    let category: ThermalSensorCategory
    let label: String
    let celsius: Double
}

struct FanReading: Equatable, Identifiable {
    let id: Int
    let currentRPM: Int?
    let minRPM: Int?
    let maxRPM: Int?

    var percent: Double? {
        guard let currentRPM, let minRPM, let maxRPM, maxRPM > minRPM else { return nil }
        return min(100, max(0, Double(currentRPM - minRPM) / Double(maxRPM - minRPM) * 100))
    }
}

struct SMCPowerReading: Equatable {
    let dcInWatts: Double?
    let systemTotalWatts: Double?
}

final class ChipTemperatureReader {
    private struct KeyEntry {
        let code: UInt32
        let info: SMCReadPacket.KeyInfo
    }

    private var connection: io_connect_t = 0
    private var openRetryAfter: TimeInterval = 0
    private var openBackoff: TimeInterval = 5
    private var metadata: [String: KeyEntry] = [:]
    private var consecutiveFailures: [String: Int] = [:]
    private var availableKeys: [String]?
    private var availableExtraKeys: [ExtraSensorSpec]?
    private var hotKeys: [String]?
    private var fanLimits: [Int: (minRPM: Int?, maxRPM: Int?)] = [:]
    private var missingPowerKeys: Set<String> = []
    private var lastFullScanAt: TimeInterval = 0
    private var lastReadAt: TimeInterval = 0
    private var cachedValue: Double?
    private var hotGPUKeys: [String]?
    private var lastGPUTempReadAt: TimeInterval = 0
    private var lastGPUFullScanAt: TimeInterval = 0
    private var cachedGPUTemp: Double?
    private var lastDetailedReadAt: TimeInterval = 0
    private var cachedDetailedSensors: [ThermalSensorReading] = []
    private var retryAfter: TimeInterval = 0
    private var scanBackoff: TimeInterval = 30
    private var hidFallback: HIDThermalFallback?

    private static let sp78Code = code("sp78")
    private static let sp87Code = code("sp87")
    private static let sp96Code = code("sp96")
    private static let sp69Code = code("sp69")
    private static let fltCode = code("flt ")
    private static let ui8Code = code("ui8 ")
    private static let fpe2Code = code("fpe2")

    /// 定期全量校准所有传感器的间隔，用于跟踪负载在 CPU 核心簇与 GPU 之间的迁移。
    static let fullScanInterval: TimeInterval = 180
    /// 传感器超过该数量时启用热键子集采样，常规轮询只读每族最热的若干键以大幅减少 SMC IPC。
    static let hotSubsetThreshold = 6
    static let hotKeysPerFamily = 2
    /// Apple Silicon 上未接入或休眠供电域常返回 -4°C~5°C 哨兵值，主芯片读数过滤低于该阈值的异常值。
    static let minValidChipCelsius: Double = 10.0

    init() {
        openConnection()
    }

    deinit {
        hidFallback = nil
        if connection != 0 { IOServiceClose(connection) }
    }

    private func resetConnectionState() {
        availableKeys = nil
        availableExtraKeys = nil
        hotKeys = nil
        hotGPUKeys = nil
        fanLimits.removeAll()
        missingPowerKeys.removeAll()
        lastFullScanAt = 0
        lastReadAt = 0
        cachedValue = nil
        lastGPUTempReadAt = 0
        lastGPUFullScanAt = 0
        cachedGPUTemp = nil
        lastDetailedReadAt = 0
        cachedDetailedSensors.removeAll()
        metadata.removeAll()
        consecutiveFailures.removeAll()
        hidFallback = nil
    }

    private func openConnection() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else {
            connection = 0
            openRetryAfter = ProcessInfo.processInfo.systemUptime + openBackoff
            openBackoff = min(openBackoff * 3, 300)
            return
        }
        defer { IOObjectRelease(service) }
        if IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS {
            openBackoff = 5
            openRetryAfter = 0
            resetConnectionState()
        } else {
            connection = 0
            openRetryAfter = ProcessInfo.processInfo.systemUptime + openBackoff
            openBackoff = min(openBackoff * 3, 300)
        }
    }

    private func discoverPrimaryKeysIfNeeded(now: TimeInterval) {
        guard availableKeys == nil || (availableKeys?.isEmpty == true && now >= retryAfter) else { return }
        var retired: [String] = []
        let discovered = Self.sensorKeys.filter { key in
            guard let entry = keyInfo(key),
                  (entry.info.type == Self.sp78Code && entry.info.size == 2) ||
                  (entry.info.type == Self.fltCode && entry.info.size == 4),
                  let celsius = readValue(key, retired: &retired) else { return false }
            return celsius >= Self.minValidChipCelsius
        }
        availableKeys = discovered
        hotKeys = nil
        lastFullScanAt = 0
        if discovered.isEmpty {
            retryAfter = now + scanBackoff
            scanBackoff = min(scanBackoff * 2, 600)
        } else {
            scanBackoff = 30
        }
    }

    private func aggregateCPUKey(in allKeys: [String]) -> String? {
        if allKeys.contains("TCMz") { return "TCMz" }
        if allKeys.contains("TC0D"),
           !allKeys.contains(where: { $0.hasPrefix("Tp") || $0.hasPrefix("Te") || $0.hasPrefix("Tf") || $0 == "TCMb" }) {
            return "TC0D"
        }
        return nil
    }

    private func ensureHIDFallback() -> HIDThermalFallback {
        if let hidFallback { return hidFallback }
        let created = HIDThermalFallback()
        hidFallback = created
        return created
    }

    func read(minInterval: TimeInterval = 0) -> Double? {
        let now = ProcessInfo.processInfo.systemUptime
        if minInterval > 0, lastReadAt > 0, now - lastReadAt < minInterval {
            return cachedValue
        }
        if ensureConnection(now: now) {
            discoverPrimaryKeysIfNeeded(now: now)
            if let allKeys = availableKeys, !allKeys.isEmpty {
                // M 系列固件汇总键（TCMz）直接给出全核最高温，搭配最多 2 个活跃 GPU 键即可，避免每轮几十次 SMC IPC 与 180s 全扫。
                if let aggKey = aggregateCPUKey(in: allKeys) {
                    let gpuKeys = allKeys.filter { $0.hasPrefix("TG") || $0.hasPrefix("Tg") }
                    var aggRetired: [String] = []
                    if gpuKeys.count > 2, hotGPUKeys == nil {
                        var gpuReadings: [(key: String, value: Double)] = []
                        gpuReadings.reserveCapacity(gpuKeys.count)
                        for key in gpuKeys {
                            if let value = readValue(key, retired: &aggRetired), value >= Self.minValidChipCelsius {
                                gpuReadings.append((key, value))
                            }
                        }
                        lastGPUFullScanAt = now
                        let selected = Self.selectHotKeys(from: gpuReadings, perFamily: Self.hotKeysPerFamily)
                        if !selected.isEmpty { hotGPUKeys = Array(selected.prefix(2)) }
                    }
                    let sampledGPUKeys = Array((hotGPUKeys ?? gpuKeys).prefix(2))
                    var warmestAgg: Double?
                    if let aggValue = readValue(aggKey, retired: &aggRetired), aggValue >= Self.minValidChipCelsius {
                        var warmest = aggValue
                        for key in sampledGPUKeys {
                            if let value = readValue(key, retired: &aggRetired), value >= Self.minValidChipCelsius {
                                warmest = max(warmest, value)
                            }
                        }
                        warmestAgg = warmest
                    }
                    if !aggRetired.isEmpty {
                        let drop = Set(aggRetired)
                        availableKeys?.removeAll { drop.contains($0) }
                        hotKeys?.removeAll { drop.contains($0) }
                        hotGPUKeys?.removeAll { drop.contains($0) }
                        if hotGPUKeys?.isEmpty == true { hotGPUKeys = nil }
                    }
                    if let warmestAgg {
                        lastReadAt = now
                        cachedValue = warmestAgg
                        return warmestAgg
                    }
                }

                let remainingKeys = availableKeys ?? []
                if !remainingKeys.isEmpty {
                    let useFullScan = remainingKeys.count <= Self.hotSubsetThreshold
                        || hotKeys == nil
                        || hotKeys?.isEmpty == true
                        || (now - lastFullScanAt) >= Self.fullScanInterval
                    let targetKeys = useFullScan ? remainingKeys : (hotKeys ?? remainingKeys)

                    // 只用已识别的 CPU/GPU 芯片传感器，不用电池、硬盘或机身温度代替。
                    var warmest: Double?
                    var readings: [(key: String, value: Double)] = []
                    if useFullScan && remainingKeys.count > Self.hotSubsetThreshold {
                        readings.reserveCapacity(remainingKeys.count)
                    }
                    var retired: [String] = []
                    for key in targetKeys {
                        if let value = readValue(key, retired: &retired), value >= Self.minValidChipCelsius {
                            warmest = warmest.map { max($0, value) } ?? value
                            if useFullScan && remainingKeys.count > Self.hotSubsetThreshold {
                                readings.append((key, value))
                            }
                        }
                    }
                    if !retired.isEmpty {
                        let drop = Set(retired)
                        availableKeys?.removeAll { drop.contains($0) }
                        hotKeys?.removeAll { drop.contains($0) }
                        if !useFullScan {
                            // 热键子集中有键退役时下次触发全量校准，避免漏掉同族其他传感器。
                            hotKeys = nil
                        }
                        if availableKeys?.isEmpty == true {
                            // 全部传感器键连续失效，说明 SMC 连接可能已失效，关闭并退避重连而不是立即对死连接重扫。
                            IOServiceClose(connection)
                            connection = 0
                            resetConnectionState()
                            openRetryAfter = now + openBackoff
                            openBackoff = min(openBackoff * 3, 300)
                            return fallbackRead(now: now)
                        }
                    }
                    if useFullScan {
                        lastFullScanAt = now
                        if remainingKeys.count > Self.hotSubsetThreshold {
                            let selected = Self.selectHotKeys(from: readings, perFamily: Self.hotKeysPerFamily)
                            hotKeys = selected.isEmpty ? nil : selected
                        }
                    } else if warmest == nil {
                        // 仅读子集全部无有效读数时立即清空子集，下一轮全量扫描。
                        hotKeys = nil
                    }
                    if let warmest {
                        lastReadAt = now
                        cachedValue = warmest
                        return warmest
                    }
                }
            }
        }
        return fallbackRead(now: now)
    }

    private func fallbackRead(now: TimeInterval) -> Double? {
        let fallback = ensureHIDFallback().readPrimaryChipCelsius()
        lastReadAt = now
        cachedValue = fallback
        return fallback
    }

    /// 按传感器前两字符分族（如 Tp/Tg/Te/Tf/TC/TG）保留每族最热的若干键，
    /// 既覆盖 CPU/GPU 各自热点，又将单次轮询的 SMC 调用从几十次降到个位数。
    static func selectHotKeys(
        from readings: [(key: String, value: Double)],
        perFamily: Int = hotKeysPerFamily
    ) -> [String] {
        guard perFamily > 0, !readings.isEmpty else { return [] }
        var familyOrder: [String] = []
        var grouped: [String: [(index: Int, key: String, value: Double)]] = [:]
        for (index, item) in readings.enumerated() {
            let family = String(item.key.prefix(2))
            if grouped[family] == nil { familyOrder.append(family) }
            grouped[family, default: []].append((index, item.key, item.value))
        }
        var selected: [String] = []
        for family in familyOrder {
            guard let list = grouped[family] else { continue }
            let hottest = list.sorted { a, b in
                if a.value != b.value { return a.value > b.value }
                return a.index < b.index
            }.prefix(perFamily)
            selected.append(contentsOf: hottest.map(\.key))
        }
        return selected
    }

    static func code(_ key: String) -> UInt32 {
        key.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private func ensureConnection(now: TimeInterval) -> Bool {
        if connection == 0 && now >= openRetryAfter { openConnection() }
        return connection != 0
    }

    /// 仅在处理器分页读取 GPU 热点温度，避免全量扫描其它模块传感器。
    func readGPUTemperature(minInterval: TimeInterval = 4) -> Double? {
        let now = ProcessInfo.processInfo.systemUptime
        if minInterval > 0, lastGPUTempReadAt > 0, now - lastGPUTempReadAt < minInterval {
            return cachedGPUTemp
        }
        if ensureConnection(now: now) {
            discoverPrimaryKeysIfNeeded(now: now)
            let gpuKeys = (availableKeys ?? []).filter { $0.hasPrefix("TG") || $0.hasPrefix("Tg") }
            if !gpuKeys.isEmpty {
                let useFullScan = gpuKeys.count <= 4
                    || hotGPUKeys == nil
                    || hotGPUKeys?.isEmpty == true
                    || (now - lastGPUFullScanAt) >= Self.fullScanInterval
                let targetKeys = useFullScan ? gpuKeys : (hotGPUKeys ?? gpuKeys)

                var warmest: Double?
                var readings: [(key: String, value: Double)] = []
                var retired: [String] = []
                for key in targetKeys {
                    if let value = readValue(key, retired: &retired), value >= Self.minValidChipCelsius {
                        warmest = warmest.map { max($0, value) } ?? value
                        if useFullScan && gpuKeys.count > 4 {
                            readings.append((key, value))
                        }
                    }
                }
                if !retired.isEmpty {
                    let drop = Set(retired)
                    availableKeys?.removeAll { drop.contains($0) }
                    hotKeys?.removeAll { drop.contains($0) }
                    hotGPUKeys?.removeAll { drop.contains($0) }
                    if !useFullScan { hotGPUKeys = nil }
                }
                if useFullScan {
                    lastGPUFullScanAt = now
                    if gpuKeys.count > 4 {
                        let selected = Self.selectHotKeys(from: readings, perFamily: Self.hotKeysPerFamily)
                        hotGPUKeys = selected.isEmpty ? nil : selected
                    }
                } else if warmest == nil {
                    hotGPUKeys = nil
                }
                if let warmest {
                    lastGPUTempReadAt = now
                    cachedGPUTemp = warmest
                    return warmest
                }
            }
        }
        let fallback = ensureHIDFallback().readGPUTemperature()
        lastGPUTempReadAt = now
        cachedGPUTemp = fallback
        return fallback
    }

    func clearDetailedSensorCache() {
        availableExtraKeys = nil
        cachedDetailedSensors.removeAll()
        lastDetailedReadAt = 0
        fanLimits.removeAll()
        hidFallback = nil
    }

    /// 仅在监控浮窗打开时读取已探测到的 CPU/GPU 以及电池/存储/主板扩展只读传感器明细。
    func readDetailedSensors(minInterval: TimeInterval = 0) -> [ThermalSensorReading] {
        let now = ProcessInfo.processInfo.systemUptime
        if minInterval > 0, lastDetailedReadAt > 0, now - lastDetailedReadAt < minInterval {
            return cachedDetailedSensors
        }
        var readings: [ThermalSensorReading] = []
        if ensureConnection(now: now) {
            discoverPrimaryKeysIfNeeded(now: now)
            if availableExtraKeys == nil {
                availableExtraKeys = Self.extraDetailSensors.filter { spec in
                    guard let entry = keyInfo(spec.key) else { return false }
                    return (entry.info.type == Self.sp78Code && entry.info.size == 2) ||
                        (entry.info.type == Self.fltCode && entry.info.size == 4)
                }
            }

            var retired: [String] = []
            for key in availableKeys ?? [] {
                guard let celsius = readValue(key, retired: &retired), celsius >= Self.minValidChipCelsius else { continue }
                let category: ThermalSensorCategory = (key.hasPrefix("TG") || key.hasPrefix("Tg")) ? .gpu : .cpu
                let label = category == .gpu ? "GPU (\(key))" : "CPU (\(key))"
                readings.append(ThermalSensorReading(id: key, category: category, label: label, celsius: celsius))
            }

            var retiredExtra: [String] = []
            for spec in availableExtraKeys ?? [] {
                guard let celsius = readValue(spec.key, retired: &retiredExtra) else { continue }
                readings.append(ThermalSensorReading(id: spec.key, category: spec.category, label: spec.label, celsius: celsius))
            }

            if !retired.isEmpty {
                let drop = Set(retired)
                availableKeys?.removeAll { drop.contains($0) }
                hotKeys?.removeAll { drop.contains($0) }
            }
            if !retiredExtra.isEmpty {
                let drop = Set(retiredExtra)
                availableExtraKeys?.removeAll { drop.contains($0.key) }
            }
        }
        if readings.isEmpty {
            readings = ensureHIDFallback().readDetailedSensors()
        } else if !readings.contains(where: { $0.category == .cpu || $0.category == .gpu }) {
            let hidChip = ensureHIDFallback().readDetailedSensors().filter { $0.category == .cpu || $0.category == .gpu }
            readings.append(contentsOf: hidChip)
        }

        let order = Dictionary(uniqueKeysWithValues: ThermalSensorCategory.allCases.enumerated().map { ($1, $0) })
        let sorted = readings.sorted { lhs, rhs in
            let lo = order[lhs.category] ?? 0
            let ro = order[rhs.category] ?? 0
            if lo != ro { return lo < ro }
            if lhs.celsius != rhs.celsius { return lhs.celsius > rhs.celsius }
            return lhs.id < rhs.id
        }
        lastDetailedReadAt = now
        cachedDetailedSensors = sorted
        return sorted
    }

    /// FNum 是硬件报告的风扇数，F0Ac 等是实测转速。保留停止、无风扇和读取失败三种状态。
    func readFanSpeeds() -> [Int?]? {
        guard ensureConnection(now: ProcessInfo.processInfo.systemUptime),
              let countEntry = keyInfo("FNum"), countEntry.info.type == Self.ui8Code, countEntry.info.size == 1,
              let count = readBytes(countEntry, decode: { Int($0[0]) }), count <= 16 else { return nil }
        return (0..<count).map { index in
            let key = String(format: "F%XAc", index)
            guard let entry = keyInfo(key) else { return nil }
            return readBytes(entry) { Self.decodeFanRPM(type: entry.info.type, bytes: $0) } ?? nil
        }
    }

    func readFanReadings() -> [FanReading]? {
        guard let speeds = readFanSpeeds() else { return nil }
        return speeds.enumerated().map { index, currentRPM in
            let limits = fanLimits[index] ?? {
                let minKey = String(format: "F%XMn", index)
                let maxKey = String(format: "F%XMx", index)
                let minRPM = keyInfo(minKey).flatMap { entry in
                    readBytes(entry) { Self.decodeFanRPM(type: entry.info.type, bytes: $0) } ?? nil
                }
                let maxRPM = keyInfo(maxKey).flatMap { entry in
                    readBytes(entry) { Self.decodeFanRPM(type: entry.info.type, bytes: $0) } ?? nil
                }
                let resolved = (minRPM: minRPM, maxRPM: maxRPM)
                fanLimits[index] = resolved
                return resolved
            }()
            return FanReading(id: index, currentRPM: currentRPM, minRPM: limits.minRPM, maxRPM: limits.maxRPM)
        }
    }

    static func decodeFanRPM(type: UInt32, bytes: UnsafeRawBufferPointer) -> Int? {
        let rpm: Double
        if type == fpe2Code, bytes.count == 2 {
            rpm = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        } else if type == fltCode, bytes.count == 4 {
            rpm = Double(Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(as: UInt32.self))))
        } else { return nil }
        guard rpm.isFinite, (0...32767).contains(rpm) else { return nil }
        return Int(rpm.rounded())
    }

    func readPowerReading() -> SMCPowerReading {
        guard ensureConnection(now: ProcessInfo.processInfo.systemUptime) else {
            return SMCPowerReading(dcInWatts: nil, systemTotalWatts: nil)
        }
        let pdtr = readPowerKey("PDTR")
        let dcIn = (pdtr.flatMap { $0 > 0 ? $0 : nil }) ?? readPowerKey("PD0R") ?? pdtr
        let systemTotal = readPowerKey("PSTR")
        return SMCPowerReading(dcInWatts: dcIn, systemTotalWatts: systemTotal)
    }

    private func readPowerKey(_ key: String) -> Double? {
        guard !missingPowerKeys.contains(key) else { return nil }
        guard let entry = keyInfo(key) else {
            missingPowerKeys.insert(key)
            return nil
        }
        return readBytes(entry) { Self.decodePower(type: entry.info.type, bytes: $0) } ?? nil
    }

    static func decodePower(type: UInt32, bytes: [UInt8]) -> Double? {
        bytes.withUnsafeBytes { decodePower(type: type, bytes: $0) }
    }

    static func decodePower(type: UInt32, bytes: UnsafeRawBufferPointer) -> Double? {
        let value: Double
        if type == fltCode, bytes.count == 4 {
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            value = Double(Float(bitPattern: bits))
        } else if bytes.count == 2 {
            let raw = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
            switch type {
            case sp78Code: value = Double(Int16(bitPattern: raw)) / 256
            case sp87Code: value = Double(Int16(bitPattern: raw)) / 128
            case sp96Code: value = Double(Int16(bitPattern: raw)) / 64
            case sp69Code: value = Double(Int16(bitPattern: raw)) / 512
            case fpe2Code: value = Double(raw) / 4
            default: return nil
            }
        } else {
            return nil
        }
        guard value.isFinite, value > -0.05, value < 1000 else { return nil }
        return max(0, value)
    }

    private func keyInfo(_ key: String) -> KeyEntry? {
        if let entry = metadata[key] { return entry }
        let keyCode = Self.code(key)
        var input = SMCReadPacket()
        input.key = keyCode
        input.command = 9 // readKeyInfo
        guard let output = call(&input), output.info.size > 0, output.info.size <= 32 else { return nil }
        let entry = KeyEntry(code: keyCode, info: output.info)
        metadata[key] = entry
        return entry
    }

    private func readBytes<T>(_ entry: KeyEntry, decode: (UnsafeRawBufferPointer) -> T) -> T? {
        var input = SMCReadPacket()
        input.key = entry.code
        input.command = 5 // readBytes
        input.info.size = entry.info.size
        guard var output = call(&input) else { return nil }
        return withUnsafeBytes(of: &output.bytes) { raw in
            decode(UnsafeRawBufferPointer(rebasing: raw.prefix(Int(entry.info.size))))
        }
    }

    private func readValue(_ key: String, retired: inout [String]) -> Double? {
        guard let entry = keyInfo(key) else { return nil }
        guard let value = readBytes(entry, decode: { Self.decode(type: entry.info.type, bytes: $0) }) else {
            let failures = (consecutiveFailures[key] ?? 0) + 1
            consecutiveFailures[key] = failures
            // 单次瞬时读取失败不立即清空元数据，连续 3 次失败再退役该键。
            if failures >= 3 {
                metadata.removeValue(forKey: key)
                consecutiveFailures.removeValue(forKey: key)
                retired.append(key)
            }
            return nil
        }
        consecutiveFailures[key] = 0
        return value
    }

    static func decode(type: UInt32, bytes: [UInt8]) -> Double? {
        bytes.withUnsafeBytes { decode(type: type, bytes: $0) }
    }

    static func decode(type: UInt32, bytes: UnsafeRawBufferPointer) -> Double? {
        let value: Double
        if type == sp78Code, bytes.count == 2 {
            value = Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        } else if type == fltCode, bytes.count == 4 {
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            value = Double(Float(bitPattern: bits))
        } else {
            return nil
        }
        // 无效、未就绪和断开的传感器不能变成 0°C 或荒谬的温度。
        return value.isFinite && value > 0 && value < 150 ? value : nil
    }

    private func call(_ input: inout SMCReadPacket) -> SMCReadPacket? {
        var output = SMCReadPacket()
        var size = MemoryLayout<SMCReadPacket>.stride
        let result = IOConnectCallStructMethod(connection, 2, &input, size, &output, &size)
        guard result == KERN_SUCCESS, output.result == 0, size == MemoryLayout<SMCReadPacket>.stride else { return nil }
        return output
    }

    private struct ExtraSensorSpec {
        let key: String
        let category: ThermalSensorCategory
        let label: String
    }

    private static let extraDetailSensors: [ExtraSensorSpec] = [
        ExtraSensorSpec(key: "TB0T", category: .battery, label: L("电池 1")),
        ExtraSensorSpec(key: "TB1T", category: .battery, label: L("电池 2")),
        ExtraSensorSpec(key: "TB2T", category: .battery, label: L("电池 3")),
        ExtraSensorSpec(key: "TH0a", category: .storage, label: L("固态硬盘 1")),
        ExtraSensorSpec(key: "TH0b", category: .storage, label: L("固态硬盘 2")),
        ExtraSensorSpec(key: "TH0x", category: .storage, label: L("固态硬盘 3")),
        ExtraSensorSpec(key: "TH0A", category: .storage, label: L("固态硬盘 4")),
        ExtraSensorSpec(key: "TH0B", category: .storage, label: L("固态硬盘 5")),
        ExtraSensorSpec(key: "Ts0P", category: .system, label: L("掌托传感器")),
        ExtraSensorSpec(key: "Ts0S", category: .system, label: L("机身传感器")),
        ExtraSensorSpec(key: "Tm0P", category: .system, label: L("主板传感器")),
        ExtraSensorSpec(key: "TaLP", category: .system, label: L("左侧进风口")),
        ExtraSensorSpec(key: "TaRF", category: .system, label: L("右侧进风口")),
        ExtraSensorSpec(key: "TW0P", category: .system, label: L("无线模块")),
    ]

    // 已知 Intel 与 Apple Silicon CPU/GPU 传感器；仅探测存在的键，缓存其类型。
    // 来源：Stats Modules/Sensors/values.swift，后续机型在此维护，无需给用户增加兼容开关。
    static let sensorKeys: [String] = [
        "TCMz", "TCMb",
        "TC0D", "TC0E", "TC0F", "TCAD", "TCAC", "TCBC", "TC0c", "TC1c", "TC2c", "TC3c",
        "TC4c", "TC5c", "TC6c", "TC7c", "TC8c", "TC9c", "TC0C", "TC1C", "TC2C", "TC3C",
        "TC4C", "TC5C", "TC6C", "TC7C", "TC8C", "TC9C", "TCGC", "TG0D", "TGDD", "Tp09",
        "Tp0T", "Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b", "Tg05",
        "Tg0D", "Tg0L", "Tg0T", "Tp1h", "Tp1t", "Tp1p", "Tp1l", "Tp0f", "Tp0j", "Tg0f",
        "Tg0j", "Te05", "Te0L", "Te0P", "Te0S", "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D",
        "Tf0E", "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E", "Tf14", "Tf18", "Tf19",
        "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A", "Te09", "Te0H", "Tp0V", "Tp0Y", "Tp0e",
        "Tg0G", "Tg0H", "Tg1U", "Tg1k", "Tg0K", "Tg0d", "Tg0e", "Tg0k", "Tp00", "Tp04",
        "Tp08", "Tp0C", "Tp0G", "Tp0K", "Tp0O", "Tp0R", "Tp0U", "Tp0a", "Tp0d", "Tp0g",
        "Tp0m", "Tp0p", "Tp0u", "Tp0y", "Tg0U", "Tg0X", "Tg0g", "Tg1Y", "Tg1c", "Tg1g",
        "Tp07", "Tp0I", "Tp0E", "Te07", "Te08", "Te0c", "Te0h", "Te0i", "Tg1e", "Tg0c",
        "Tg0b", "Tg1d", "Tg07", "Tg1f", "Tg09", "Tg0a", "Tg1h",
        // Apple Silicon M4 / M4 Pro P-core, E-core, Fabric, GPU & SoC clusters
        "Tp1i", "Tp1j", "Tp1k", "Tp1m", "Tp1n", "Tp1o", "Tp1q", "Tp1u", "Tp1v", "Tp1w",
        "Tp1x", "Tp1y", "Tp1z", "Tp20", "Tp21", "Tp22", "Tp23", "Tp24", "Tp25", "Tp26",
        "Tp27", "Tp28", "Tp29", "Tp2A", "Tp2B", "Tp2C", "Tp2D", "Tp2E", "Tp2G", "Tp2I",
        "Tp2J", "Tp2K", "Tp2L", "Tp2M", "Tp2N", "Tp2O", "Tp2Q", "Tp2R", "Tp2S", "Tp2T",
        "Tp2U", "Tp2V", "Tp2W", "Tp2X", "Tpx0", "Tpx1", "Tpx2", "Tpx3", "Tpx4", "Tpx5",
        "Tpx8", "Tpx9", "TpxA", "TpxB", "TpxC", "TpxD", "Te04", "Te06", "Te0R", "Te0T",
        "Tex0", "Tex1", "Tex2", "Tex3", "TfC0", "TfC1", "TfC2", "TfC3", "TfC4", "Tg04",
        "Tg0R", "Tg0S", "Tg0Y", "Tg0y", "Tg0z", "Tg1E", "Tg1F", "Tg1V", "Tg1l",
    ]
}

/// 仅在 SMC 无可用传感器或被限制时按需打开系统 IOHIDEventSystemClient 温度接口，释放后立即销毁连接。
private final class HIDThermalFallback {
    private typealias CreateClientFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary?) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double

    private var dlHandle: UnsafeMutableRawPointer?
    private var client: CFTypeRef?
    private var copyServicesFn: CopyServicesFn?
    private var copyPropertyFn: CopyPropertyFn?
    private var copyEventFn: CopyEventFn?
    private var getFloatFn: GetFloatFn?
    private var retryAfter: TimeInterval = 0

    deinit {
        client = nil
        if let dlHandle {
            dlclose(dlHandle)
        }
    }

    func readPrimaryChipCelsius() -> Double? {
        var warmest: Double?
        for reading in readAll(filterMinChipCelsius: true) {
            if reading.category == .cpu || reading.category == .gpu {
                warmest = warmest.map { max($0, reading.celsius) } ?? reading.celsius
            }
        }
        return warmest
    }

    func readGPUTemperature() -> Double? {
        var warmest: Double?
        for reading in readAll(filterMinChipCelsius: true) where reading.category == .gpu {
            warmest = warmest.map { max($0, reading.celsius) } ?? reading.celsius
        }
        return warmest
    }

    func readDetailedSensors() -> [ThermalSensorReading] {
        readAll(filterMinChipCelsius: false)
    }

    private func ensureClient() -> Bool {
        if client != nil { return true }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= retryAfter else { return false }

        if dlHandle == nil {
            dlHandle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        }
        guard let handle = dlHandle,
              let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let matchingSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let servicesSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let propertySym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
              let eventSym = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let floatSym = dlsym(handle, "IOHIDEventGetFloatValue") else {
            retryAfter = now + 300
            return false
        }

        let createClient = unsafeBitCast(createSym, to: CreateClientFn.self)
        let setMatching = unsafeBitCast(matchingSym, to: SetMatchingFn.self)
        copyServicesFn = unsafeBitCast(servicesSym, to: CopyServicesFn.self)
        copyPropertyFn = unsafeBitCast(propertySym, to: CopyPropertyFn.self)
        copyEventFn = unsafeBitCast(eventSym, to: CopyEventFn.self)
        getFloatFn = unsafeBitCast(floatSym, to: GetFloatFn.self)

        guard let created = createClient(kCFAllocatorDefault)?.takeRetainedValue() else {
            retryAfter = now + 60
            return false
        }
        let matching = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary
        setMatching(created, matching)
        client = created
        return true
    }

    private func readAll(filterMinChipCelsius: Bool) -> [ThermalSensorReading] {
        guard ensureClient(),
              let client,
              let copyServicesFn,
              let copyPropertyFn,
              let copyEventFn,
              let getFloatFn,
              let rawServices = copyServicesFn(client)?.takeRetainedValue() else {
            return []
        }

        let services = rawServices as [AnyObject]
        var readings: [ThermalSensorReading] = []
        readings.reserveCapacity(services.count)
        let productKey = "Product" as CFString

        for (index, serviceObj) in services.enumerated() {
            let service = serviceObj as CFTypeRef
            let rawName = (copyPropertyFn(service, productKey)?.takeRetainedValue() as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (rawName?.isEmpty == false ? rawName! : "HID-\(index)")
            let lower = name.lowercased()
            guard !lower.contains("tcal") else { continue }
            guard let event = copyEventFn(service, 15, 0, 0, 0)?.takeRetainedValue() else { continue }
            let celsius = getFloatFn(event, 15 << 16)
            guard celsius.isFinite, celsius > 0, celsius < 150 else { continue }
            let category = categorize(lowerName: lower)
            if filterMinChipCelsius, (category == .cpu || category == .gpu), celsius < ChipTemperatureReader.minValidChipCelsius {
                continue
            }
            readings.append(ThermalSensorReading(
                id: "hid-\(index)-\(name)",
                category: category,
                label: name,
                celsius: celsius
            ))
        }
        return readings
    }

    private func categorize(lowerName: String) -> ThermalSensorCategory {
        if lowerName.contains("nand") || lowerName.contains("ssd") || lowerName.contains("nvme") || lowerName.contains("drive") {
            return .storage
        }
        if lowerName.contains("batt") || lowerName.contains("gas gauge") || lowerName.contains("charger") {
            return .battery
        }
        if lowerName.contains("gpu") {
            return .gpu
        }
        if lowerName.contains("cpu") || lowerName.contains("tdie") || lowerName.contains("pacc")
            || lowerName.contains("eacc") || lowerName.contains("soc") || lowerName.contains("die")
            || lowerName.contains("ane") {
            return .cpu
        }
        return .system
    }
}
