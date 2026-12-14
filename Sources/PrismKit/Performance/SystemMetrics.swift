// SPDX-License-Identifier: MIT
// GPU property names and memory accounting adapted from exelban/stats.
// Copyright (c) 2019 Serhiy Mytrovtsiy. See THIRD_PARTY_NOTICES.md.

import Darwin
import Foundation
import IOKit

enum PerformanceMetric: String, Codable, CaseIterable, Identifiable {
    case cpu, gpu, memory, temperature, network
    var id: Self { self }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: L("内存")
        case .temperature: L("芯片温度")
        case .network: L("网速")
        }
    }

    var barLabel: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "RAM"
        case .temperature: "TEMP"
        case .network: "NET"
        }
    }
}

struct CPUBreakdown: Equatable {
    let total: Double
    let user: Double
    let system: Double
    let idle: Double
}

struct CPUCounters {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32

    /// 首次采样只建立基线；UInt32 计数回绕后仍按区间差值计算。
    func breakdown(since previous: CPUCounters) -> CPUBreakdown? {
        let userTicks = Double(user &- previous.user) + Double(nice &- previous.nice)
        let systemTicks = Double(system &- previous.system)
        let idleTicks = Double(idle &- previous.idle)
        let totalTicks = userTicks + systemTicks + idleTicks
        guard totalTicks > 0 else { return nil }
        let userPercent = userTicks / totalTicks * 100
        let systemPercent = systemTicks / totalTicks * 100
        let busyPercent = min(100, userPercent + systemPercent)
        return CPUBreakdown(
            total: busyPercent,
            user: userPercent,
            system: systemPercent,
            idle: max(0, 100 - busyPercent)
        )
    }

    /// 首次采样只建立基线；UInt32 计数回绕后仍按区间差值计算。
    func usage(since previous: CPUCounters) -> Double? {
        breakdown(since: previous)?.total
    }
}

struct MemoryUsage: Equatable {
    let used: Double
    let total: Double
    let app: Double
    let wired: Double
    let compressed: Double
    let cached: Double
    var percent: Double { total > 0 ? used / total * 100 : 0 }

    init(
        used: Double,
        total: Double,
        app: Double = 0,
        wired: Double = 0,
        compressed: Double = 0,
        cached: Double = 0
    ) {
        self.used = used
        self.total = total
        self.app = app
        self.wired = wired
        self.compressed = compressed
        self.cached = cached
    }

    /// 与活动监视器相同的口径：应用、联动和压缩内存，不把可回收的文件缓存算作占用。
    static func calculate(total: Double, pageSize: Double, active: UInt32, inactive: UInt32,
                          speculative: UInt32, wired: UInt32, compressed: UInt32,
                          purgeable: UInt32, external: UInt32) -> MemoryUsage? {
        guard total.isFinite, total > 0, pageSize.isFinite, pageSize > 0 else { return nil }
        let occupied = Double(active) + Double(inactive) + Double(speculative) + Double(wired) + Double(compressed)
        let reclaimable = Double(purgeable) + Double(external)
        let usedBytes = min(total, max(0, (occupied - reclaimable) * pageSize))
        let appBytes = min(total, max(0, (Double(active) + Double(inactive) + Double(speculative) - reclaimable) * pageSize))
        let wiredBytes = min(total, max(0, Double(wired) * pageSize))
        let compressedBytes = min(total, max(0, Double(compressed) * pageSize))
        let cachedBytes = min(total, max(0, reclaimable * pageSize))
        return MemoryUsage(
            used: usedBytes,
            total: total,
            app: appBytes,
            wired: wiredBytes,
            compressed: compressedBytes,
            cached: cachedBytes
        )
    }

    private static let formatter = Locked<ByteCountFormatter>({
        let f = ByteCountFormatter()
        f.countStyle = .memory
        f.allowedUnits = [.useGB, .useMB]
        return f
    }())

    static func formatBytes(_ bytes: Double) -> String {
        guard bytes.isFinite, bytes >= 0 else { return "—" }
        return formatter.withLock { $0.string(fromByteCount: Int64(bytes.rounded())) }
    }

    var description: String {
        Self.formatter.withLock { formatter in
            let usedText = formatter.string(fromByteCount: Int64(used))
            let totalText = formatter.string(fromByteCount: Int64(total))
            return "\(usedText) / \(totalText)"
        }
    }
}

struct GPUDeviceUsage: Equatable, Identifiable {
    let id: String
    let name: String
    let usage: Double?
}

struct NetworkInterfaceRate: Equatable {
    let name: String
    let active: Bool
    let downloadBytesPerSecond: Double
    let uploadBytesPerSecond: Double
}

struct NetworkInterfaceCounters: Equatable {
    let received: UInt64
    let sent: UInt64
}

struct NetworkCounters: Equatable {
    let interfaces: [String: NetworkInterfaceCounters]
    let uptime: TimeInterval

    /// 首次采样只建立基线；接口重置或热拔插时不出现回绕峰值。
    func rate(since previous: NetworkCounters) -> NetworkUsage? {
        let elapsed = uptime - previous.uptime
        guard elapsed.isFinite, elapsed > 0.05 else { return nil }
        var receivedBytes: Double = 0
        var sentBytes: Double = 0
        for (name, current) in interfaces {
            guard let prior = previous.interfaces[name] else { continue }
            if current.received >= prior.received {
                receivedBytes += Double(current.received - prior.received)
            }
            if current.sent >= prior.sent {
                sentBytes += Double(current.sent - prior.sent)
            }
        }
        return NetworkUsage(downloadBytesPerSecond: receivedBytes / elapsed,
                            uploadBytesPerSecond: sentBytes / elapsed)
    }
}

struct NetworkUsage: Equatable {
    static let menuBarNoiseFloorBytesPerSecond: Double = 1024

    let downloadBytesPerSecond: Double
    let uploadBytesPerSecond: Double

    var totalBytesPerSecond: Double { downloadBytesPerSecond + uploadBytesPerSecond }
    var compactUpload: String { Self.formatCompact(uploadBytesPerSecond) }
    var compactDownload: String { Self.formatCompact(downloadBytesPerSecond) }
    var menuBarCompactUpload: String { Self.formatMenuBarCompact(uploadBytesPerSecond) }
    var menuBarCompactDownload: String { Self.formatMenuBarCompact(downloadBytesPerSecond) }
    var fullUpload: String { Self.formatFull(uploadBytesPerSecond) }
    var fullDownload: String { Self.formatFull(downloadBytesPerSecond) }
    var description: String { "↑ \(fullUpload)  ↓ \(fullDownload)" }

    /// 菜单栏静噪紧凑格式：低于 1 KB/s 的后台底噪统一显示为 0B/s，避免空闲时频繁触发菜单栏重绘与合成器唤醒。
    static func formatMenuBarCompact(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond >= menuBarNoiseFloorBytesPerSecond else { return "0B/s" }
        return formatCompact(bytesPerSecond)
    }

    static func menuBarRate(_ bytesPerSecond: Double) -> Double {
        guard bytesPerSecond.isFinite, bytesPerSecond >= menuBarNoiseFloorBytesPerSecond else { return 0 }
        return bytesPerSecond
    }

    /// 菜单栏紧凑格式（最多 6 个字符，如 0B/s、9.8K/s、999M/s）。
    static func formatCompact(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "0B/s" }
        if bytesPerSecond < 999.5 {
            return "\(Int(bytesPerSecond.rounded()))B/s"
        }
        let kb = bytesPerSecond / 1024
        if kb < 9.95 {
            return String(format: "%.1fK/s", max(1.0, kb))
        }
        if kb < 999.5 {
            return String(format: "%.0fK/s", kb)
        }
        let mb = kb / 1024
        if mb < 9.95 {
            return String(format: "%.1fM/s", max(1.0, mb))
        }
        if mb < 999.5 {
            return String(format: "%.0fM/s", mb)
        }
        let gb = mb / 1024
        if gb < 9.95 {
            return String(format: "%.1fG/s", max(1.0, gb))
        }
        return String(format: "%.0fG/s", gb)
    }

    /// 下拉面板和设置详情里的完整网速格式。
    static func formatFull(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "0 B/s" }
        if bytesPerSecond < 1023.5 {
            return "\(Int(bytesPerSecond.rounded())) B/s"
        }
        let kb = bytesPerSecond / 1024
        if kb < 9.95 {
            return String(format: "%.1f KB/s", max(1.0, kb))
        }
        if kb < 999.5 {
            return String(format: "%.0f KB/s", kb)
        }
        let mb = kb / 1024
        if mb < 99.95 {
            return String(format: "%.1f MB/s", max(1.0, mb))
        }
        if mb < 999.5 {
            return String(format: "%.0f MB/s", mb)
        }
        let gb = mb / 1024
        if gb < 9.995 {
            return String(format: "%.2f GB/s", max(1.0, gb))
        }
        if gb < 99.95 {
            return String(format: "%.1f GB/s", gb)
        }
        return String(format: "%.0f GB/s", gb)
    }

    /// 纯图标模式下的对数刻度百分比（约 128 B/s 起亮，100 MB/s 满格）。
    static func gaugePercent(_ bytesPerSecond: Double) -> Double {
        guard bytesPerSecond.isFinite, bytesPerSecond >= 128 else { return 0 }
        let normalized = (log10(bytesPerSecond) - 2.0) / 6.0
        return min(100, max(0, normalized * 100))
    }
}

struct PerformanceSnapshot {
    var cpu: Double?
    var gpu: Double?
    var gpuCount = 0
    var memory: MemoryUsage?
    var temperature: Double?
    var network: NetworkUsage?
    var sampledAt: Date?
    var cpuPending = false
    var networkPending = false
    /// nil 表示无法读取，空数组表示硬件报告零个风扇；单个缺失值表示对应转速不可用。
    var fanSpeeds: [Int?]?
    var sampledForMenu = false

    func value(_ metric: PerformanceMetric) -> Double? {
        switch metric {
        case .cpu: cpu
        case .gpu: gpu
        case .memory: memory?.percent
        case .temperature: temperature
        case .network: network?.totalBytesPerSecond
        }
    }

    func text(_ metric: PerformanceMetric, compact: Bool = false) -> String {
        if metric == .network {
            if let network, network.downloadBytesPerSecond.isFinite, network.uploadBytesPerSecond.isFinite {
                return compact ? "↑\(network.compactUpload) ↓\(network.compactDownload)" : network.description
            }
            if compact { return "—" }
            return sampledAt == nil || networkPending ? L("正在读取…") : L("暂不可用")
        }
        guard let value = value(metric), value.isFinite else {
            if compact { return "—" }
            return sampledAt == nil || (metric == .cpu && cpuPending) ? L("正在读取…") : L("暂不可用")
        }
        return String(format: metric == .temperature ? "%.0f°C" : "%.0f%%", value)
    }
}

struct PerformanceHistory {
    static let capacity = 10
    private var samples: [PerformanceSnapshot] = []

    mutating func append(_ snapshot: PerformanceSnapshot) {
        if samples.count == Self.capacity { samples.removeFirst() }
        samples.append(snapshot)
    }

    func values(for metric: PerformanceMetric) -> [Double?] {
        samples.map { $0.value(metric) }
    }

    func networkSeries() -> (download: [Double?], upload: [Double?]) {
        (samples.map { $0.network?.downloadBytesPerSecond },
         samples.map { $0.network?.uploadBytesPerSecond })
    }
}

/// 仅在 PerformanceMonitor 的串行工作队列使用，不启动进程，不写硬件，也不请求管理员权限。
final class SystemMetricsSampler {
    private struct NetworkSlot {
        let index: Int32
        let name: String
        let utf8WithNul: [UInt8]
        var active: Bool
        var received: UInt64
        var sent: UInt64
        var downloadBytesPerSecond: Double
        var uploadBytesPerSecond: Double
    }

    private let host = mach_host_self()
    private let pageSize: Double
    private let totalMemory = Double(ProcessInfo.processInfo.physicalMemory)
    private var previousCPU: CPUCounters?
    private(set) var lastCPUBreakdown: CPUBreakdown?
    private var networkSlots: [NetworkSlot] = []
    private var previousNetworkUptime: TimeInterval?
    private var cachedInterfaceCount: Int32 = 0
    private var lastNetworkScanAt: TimeInterval = 0
    private static let networkRescanInterval: TimeInterval = 30
    private var sessionDownloadBytes: UInt64 = 0
    private var sessionUploadBytes: UInt64 = 0
    private var temperatureReader: ChipTemperatureReader?
    private var gpuServices: [io_service_t] = []
    private var gpuNames: [String] = []
    private(set) var lastGPUDevices: [GPUDeviceUsage] = []
    private var gpuServicesLoaded = false
    private var gpuRetryAfter: TimeInterval = 0

    init() {
        var hostPageSize: vm_size_t = vm_page_size
        _ = host_page_size(host, &hostPageSize)
        self.pageSize = Double(hostPageSize)
    }

    deinit {
        clearGPUServices()
        mach_port_deallocate(mach_task_self_, host)
    }

    func sample(
        metrics: [PerformanceMetric],
        temperatureMinInterval: TimeInterval = 6,
        readsFans: Bool = false,
        keepsSMCAlive: Bool = false,
        sampledForMenu: Bool? = nil
    ) -> PerformanceSnapshot {
        var snapshot = PerformanceSnapshot()
        if metrics.contains(.cpu) {
            if let counters = readCPU() {
                snapshot.cpuPending = previousCPU == nil
                let breakdown = previousCPU.flatMap { counters.breakdown(since: $0) }
                lastCPUBreakdown = breakdown
                snapshot.cpu = breakdown?.total
                previousCPU = counters
            } else {
                previousCPU = nil
                lastCPUBreakdown = nil
            }
        } else {
            previousCPU = nil
            lastCPUBreakdown = nil
        }
        if metrics.contains(.memory) { snapshot.memory = readMemory() }
        if metrics.contains(.gpu) {
            let values = readGPU()
            snapshot.gpu = values.max()
            snapshot.gpuCount = values.count
        } else if gpuServicesLoaded {
            clearGPUServices()
        }
        if metrics.contains(.temperature) || readsFans || keepsSMCAlive {
            if temperatureReader == nil { temperatureReader = ChipTemperatureReader() }
            if metrics.contains(.temperature) { snapshot.temperature = temperatureReader?.read(minInterval: temperatureMinInterval) }
            if readsFans { snapshot.fanSpeeds = temperatureReader?.readFanSpeeds() }
        } else {
            temperatureReader = nil
        }
        if metrics.contains(.network) {
            if let sample = readNetworkSample() {
                snapshot.networkPending = sample.pending
                snapshot.network = sample.usage
            }
        } else {
            networkSlots.removeAll()
            previousNetworkUptime = nil
            cachedInterfaceCount = 0
            lastNetworkScanAt = 0
        }
        snapshot.sampledAt = Date()
        snapshot.sampledForMenu = sampledForMenu ?? readsFans
        return snapshot
    }

    func readGPUTemperature(minInterval: TimeInterval = 4) -> Double? {
        if temperatureReader == nil { temperatureReader = ChipTemperatureReader() }
        return temperatureReader?.readGPUTemperature(minInterval: minInterval)
    }

    func readDetailedTemperatureAndFans(
        sensorMinInterval: TimeInterval = 4,
        includeSensors: Bool = true,
        includeFans: Bool = true
    ) -> (sensors: [ThermalSensorReading], fans: [FanReading]?) {
        guard includeSensors || includeFans else { return ([], nil) }
        if temperatureReader == nil { temperatureReader = ChipTemperatureReader() }
        let sensors = includeSensors ? (temperatureReader?.readDetailedSensors(minInterval: sensorMinInterval) ?? []) : []
        let fans = includeFans ? temperatureReader?.readFanReadings() : nil
        return (sensors, fans)
    }

    func clearDetailedSensorCache() {
        temperatureReader?.clearDetailedSensorCache()
    }

    func readPowerReading() -> SMCPowerReading {
        if temperatureReader == nil { temperatureReader = ChipTemperatureReader() }
        return temperatureReader?.readPowerReading() ?? SMCPowerReading(dcInWatts: nil, systemTotalWatts: nil)
    }

    func resetNetworkSessionTotals() {
        sessionDownloadBytes = 0
        sessionUploadBytes = 0
    }

    var networkInterfaceRates: [NetworkInterfaceRate] {
        networkSlots.map {
            NetworkInterfaceRate(
                name: $0.name,
                active: $0.active,
                downloadBytesPerSecond: $0.downloadBytesPerSecond,
                uploadBytesPerSecond: $0.uploadBytesPerSecond
            )
        }
    }

    var networkSessionTotals: (downloadBytes: UInt64, uploadBytes: UInt64) {
        (sessionDownloadBytes, sessionUploadBytes)
    }

    private func readCPU() -> CPUCounters? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return CPUCounters(user: info.cpu_ticks.0, system: info.cpu_ticks.1, idle: info.cpu_ticks.2, nice: info.cpu_ticks.3)
    }

    private func readMemory() -> MemoryUsage? {
        var info = vm_statistics64()
        // 使用已支持的 REV1 字段范围，兼容 SDK 比当前系统新时的结构体扩展。
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.offset(of: \.total_uncompressed_pages_in_compressor)! /
                                          MemoryLayout<integer_t>.stride + MemoryLayout<UInt64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return MemoryUsage.calculate(total: totalMemory, pageSize: pageSize,
                                     active: info.active_count, inactive: info.inactive_count, speculative: info.speculative_count,
                                     wired: info.wire_count, compressed: info.compressor_page_count,
                                     purgeable: info.purgeable_count, external: info.external_page_count)
    }

    private func clearGPUServices() {
        for service in gpuServices { IOObjectRelease(service) }
        gpuServices.removeAll()
        gpuNames.removeAll()
        lastGPUDevices.removeAll()
        gpuServicesLoaded = false
        gpuRetryAfter = 0
    }

    private static func gpuModelName(for service: io_service_t, fallbackIndex: Int, totalCount: Int) -> String {
        if let raw = IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
            let decoded: String?
            if let text = raw as? String {
                decoded = text
            } else if let data = raw as? Data {
                let trimmed = data.prefix { $0 != 0 }
                decoded = String(data: trimmed, encoding: .utf8)
            } else {
                decoded = nil
            }
            if let clean = decoded?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty {
                return clean
            }
        }
        return totalCount > 1 ? "GPU \(fallbackIndex + 1)" : "GPU"
    }

    private func reloadGPUServices() {
        for service in gpuServices { IOObjectRelease(service) }
        gpuServices.removeAll()
        gpuNames.removeAll()
        gpuServicesLoaded = true
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            gpuRetryAfter = ProcessInfo.processInfo.systemUptime + 60
            return
        }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            gpuServices.append(service)
        }
        let count = gpuServices.count
        gpuNames = gpuServices.enumerated().map { index, service in
            Self.gpuModelName(for: service, fallbackIndex: index, totalCount: count)
        }
        if gpuServices.isEmpty {
            gpuRetryAfter = ProcessInfo.processInfo.systemUptime + 60
        }
    }

    private func readGPU() -> [Double] {
        let devices = readGPUDevices()
        lastGPUDevices = devices
        return devices.compactMap(\.usage)
    }

    func readGPUDevices() -> [GPUDeviceUsage] {
        let now = ProcessInfo.processInfo.systemUptime
        if !gpuServicesLoaded || (gpuServices.isEmpty && now >= gpuRetryAfter) {
            reloadGPUServices()
        }
        guard !gpuServices.isEmpty else {
            lastGPUDevices = []
            return []
        }
        let result = readCachedGPUDevices()
        if !result.hasStaleService {
            lastGPUDevices = result.devices
            return result.devices
        }
        reloadGPUServices()
        let refreshed = readCachedGPUDevices().devices
        lastGPUDevices = refreshed
        return refreshed
    }

    private func readCachedGPUDevices() -> (devices: [GPUDeviceUsage], hasStaleService: Bool) {
        var devices: [GPUDeviceUsage] = []
        devices.reserveCapacity(gpuServices.count)
        var hasStaleService = false
        for (index, service) in gpuServices.enumerated() {
            let name = gpuNames.indices.contains(index) ? gpuNames[index] : "GPU \(index + 1)"
            guard let statistics = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else {
                if IORegistryEntryInPlane(service, kIOServicePlane) == 0 {
                    hasStaleService = true
                }
                devices.append(GPUDeviceUsage(id: "gpu-\(index)-\(name)", name: name, usage: nil))
                continue
            }
            devices.append(GPUDeviceUsage(id: "gpu-\(index)-\(name)", name: name, usage: Self.gpuUsage(statistics)))
        }
        return (devices, hasStaleService)
    }

    static func gpuUsage(_ statistics: [String: Any]) -> Double? {
        for key in ["Device Utilization %", "GPU Activity(%)"] {
            if let value = (statistics[key] as? NSNumber)?.doubleValue, value.isFinite, (0...100).contains(value) {
                return value
            }
        }
        return nil
    }

    /// 仅统计物理以太网 / Wi-Fi / USB / 蜂窝网络接口，避免和 VPN 隧道（utun*）、桥接或本地回环重复累计。
    static func isCountedNetworkInterface(_ name: String) -> Bool {
        name.hasPrefix("en") || name.hasPrefix("pdp_ip")
    }

    private static func interfaceName(_ raw: ifmibdata) -> String {
        withUnsafePointer(to: raw.ifmd_name) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(IFNAMSIZ)) {
                String(cString: $0)
            }
        }
    }

    private static func matchesInterfaceName(_ raw: ifmibdata, utf8WithNul: [UInt8]) -> Bool {
        withUnsafeBytes(of: raw.ifmd_name) { bytes in
            guard bytes.count >= utf8WithNul.count else { return false }
            for index in utf8WithNul.indices where bytes[index] != utf8WithNul[index] {
                return false
            }
            return true
        }
    }

    private func readNetworkSample() -> (pending: Bool, usage: NetworkUsage?)? {
        var countMib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_SYSTEM, IFMIB_IFCOUNT]
        var ifCount: Int32 = 0
        var countLength = MemoryLayout<Int32>.size
        guard sysctl(&countMib, UInt32(countMib.count), &ifCount, &countLength, nil, 0) == 0, ifCount >= 0 else {
            previousNetworkUptime = nil
            return nil
        }
        let now = ProcessInfo.processInfo.systemUptime

        // 快路径：仅按缓存索引调用 IFMIB_IFDATA 并直接比对原始字节名，零字典与零 String 堆分配。
        if !networkSlots.isEmpty,
           ifCount == cachedInterfaceCount,
           (now - lastNetworkScanAt) < Self.networkRescanInterval {
            let slotCount = networkSlots.count
            let fastResult: (pending: Bool, usage: NetworkUsage?)? = withUnsafeTemporaryAllocation(
                of: (active: Bool, received: UInt64, sent: UInt64).self,
                capacity: slotCount
            ) { readings in
                var data = ifmibdata()
                var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, 0, IFDATA_GENERAL]
                for idx in 0..<slotCount {
                    mib[4] = networkSlots[idx].index
                    var dlen = MemoryLayout<ifmibdata>.size
                    guard sysctl(&mib, UInt32(mib.count), &data, &dlen, nil, 0) == 0,
                          Self.matchesInterfaceName(data, utf8WithNul: networkSlots[idx].utf8WithNul) else {
                        return nil
                    }
                    let flags = Int32(bitPattern: data.ifmd_flags)
                    let active = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0 && (flags & IFF_LOOPBACK) == 0
                    readings[idx] = (active, UInt64(data.ifmd_data.ifi_ibytes), UInt64(data.ifmd_data.ifi_obytes))
                }

                let priorUptime = previousNetworkUptime
                let pending = priorUptime == nil
                let usage: NetworkUsage?
                if let priorUptime, (now - priorUptime).isFinite, (now - priorUptime) > 0.05 {
                    let elapsed = now - priorUptime
                    var receivedBytes: Double = 0
                    var sentBytes: Double = 0
                    for idx in 0..<slotCount {
                        let current = readings[idx]
                        let prior = networkSlots[idx]
                        var slotRxRate: Double = 0
                        var slotTxRate: Double = 0
                        if current.active && prior.active {
                            if current.received >= prior.received {
                                let deltaRx = current.received - prior.received
                                receivedBytes += Double(deltaRx)
                                sessionDownloadBytes &+= deltaRx
                                slotRxRate = Double(deltaRx) / elapsed
                            }
                            if current.sent >= prior.sent {
                                let deltaTx = current.sent - prior.sent
                                sentBytes += Double(deltaTx)
                                sessionUploadBytes &+= deltaTx
                                slotTxRate = Double(deltaTx) / elapsed
                            }
                        }
                        networkSlots[idx].downloadBytesPerSecond = slotRxRate
                        networkSlots[idx].uploadBytesPerSecond = slotTxRate
                    }
                    usage = NetworkUsage(downloadBytesPerSecond: receivedBytes / elapsed,
                                         uploadBytesPerSecond: sentBytes / elapsed)
                } else {
                    for idx in 0..<slotCount {
                        networkSlots[idx].downloadBytesPerSecond = 0
                        networkSlots[idx].uploadBytesPerSecond = 0
                    }
                    usage = nil
                }

                for idx in 0..<slotCount {
                    networkSlots[idx].active = readings[idx].active
                    networkSlots[idx].received = readings[idx].received
                    networkSlots[idx].sent = readings[idx].sent
                }
                previousNetworkUptime = now
                return (pending, usage)
            }
            if let fastResult {
                return fastResult
            }
        }

        // 全量扫描物理接口并对齐旧槽位基线。
        let priorSlots = networkSlots
        let priorUptime = previousNetworkUptime
        let pending = priorUptime == nil
        let canComputeRate = priorUptime.map { (now - $0).isFinite && (now - $0) > 0.05 } ?? false
        var receivedBytes: Double = 0
        var sentBytes: Double = 0
        var scanned: [NetworkSlot] = []

        if ifCount > 0 {
            var data = ifmibdata()
            var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, 0, IFDATA_GENERAL]
            for idx in 1...ifCount {
                mib[4] = idx
                var dlen = MemoryLayout<ifmibdata>.size
                guard sysctl(&mib, UInt32(mib.count), &data, &dlen, nil, 0) == 0 else { continue }
                let name = Self.interfaceName(data)
                guard Self.isCountedNetworkInterface(name) else { continue }
                let flags = Int32(bitPattern: data.ifmd_flags)
                let active = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0 && (flags & IFF_LOOPBACK) == 0
                let rx = UInt64(data.ifmd_data.ifi_ibytes)
                let tx = UInt64(data.ifmd_data.ifi_obytes)
                var slotRxRate: Double = 0
                var slotTxRate: Double = 0
                if canComputeRate, active, let prior = priorSlots.first(where: { $0.name == name }), prior.active {
                    let elapsed = now - (priorUptime ?? now)
                    if rx >= prior.received {
                        let deltaRx = rx - prior.received
                        receivedBytes += Double(deltaRx)
                        sessionDownloadBytes &+= deltaRx
                        slotRxRate = elapsed > 0 ? Double(deltaRx) / elapsed : 0
                    }
                    if tx >= prior.sent {
                        let deltaTx = tx - prior.sent
                        sentBytes += Double(deltaTx)
                        sessionUploadBytes &+= deltaTx
                        slotTxRate = elapsed > 0 ? Double(deltaTx) / elapsed : 0
                    }
                }
                var utf8WithNul = Array(name.utf8)
                utf8WithNul.append(0)
                scanned.append(NetworkSlot(index: idx, name: name, utf8WithNul: utf8WithNul,
                                           active: active, received: rx, sent: tx,
                                           downloadBytesPerSecond: slotRxRate, uploadBytesPerSecond: slotTxRate))
            }
        }

        let usage: NetworkUsage?
        if let priorUptime, canComputeRate {
            let elapsed = now - priorUptime
            usage = NetworkUsage(downloadBytesPerSecond: receivedBytes / elapsed,
                                 uploadBytesPerSecond: sentBytes / elapsed)
        } else {
            usage = nil
        }

        networkSlots = scanned
        cachedInterfaceCount = ifCount
        lastNetworkScanAt = now
        previousNetworkUptime = now
        return (pending, usage)
    }
}
