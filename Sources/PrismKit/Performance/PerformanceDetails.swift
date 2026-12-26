// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import IOKit
import SystemConfiguration

enum CoreCluster: String, Codable, Equatable {
    case performance
    case efficiency
    case standard

    var title: String {
        switch self {
        case .performance: L("性能核")
        case .efficiency: L("能效核")
        case .standard: L("逻辑核心")
        }
    }
}

struct CPUCoreUsage: Equatable, Identifiable {
    let id: Int
    let cluster: CoreCluster
    let usage: Double
}

/// 缓存本机静态 CPU 型号与 P/E 核心拓扑，启动后直接复用并在核心数变化时自动重探。
struct CPUHardwareProfile: Codable, Equatable {
    let machineTitle: String
    let logicalCPUCount: Int
    let coreClusters: [CoreCluster]

    var placeholderCores: [CPUCoreUsage] {
        coreClusters.enumerated().map { CPUCoreUsage(id: $0.offset, cluster: $0.element, usage: 0) }
    }

    static let cacheKey = "performance.cpuHardwareProfile.v1"
    static let shared: CPUHardwareProfile = loadOrDetect()

    static func loadOrDetect(
        defaults: UserDefaults = .standard,
        cacheKey: String = cacheKey,
        currentCoreCount: Int = max(1, ProcessInfo.processInfo.processorCount),
        detect: (Int) -> CPUHardwareProfile = detectCurrent
    ) -> CPUHardwareProfile {
        if let data = defaults.data(forKey: cacheKey),
           let cached = try? JSONDecoder().decode(CPUHardwareProfile.self, from: data),
           cached.logicalCPUCount == currentCoreCount,
           cached.coreClusters.count == currentCoreCount,
           !cached.machineTitle.isEmpty {
            return cached
        }
        let detected = detect(currentCoreCount)
        if let encoded = try? JSONEncoder().encode(detected) {
            defaults.set(encoded, forKey: cacheKey)
        }
        return detected
    }

    static func detectCurrent(totalCores: Int) -> CPUHardwareProfile {
        CPUHardwareProfile(
            machineTitle: SystemDetailSampler.readMachineTitle(),
            logicalCPUCount: totalCores,
            coreClusters: SystemDetailSampler.detectCoreClusters(totalCores: totalCores)
        )
    }
}

enum MemoryPressureLevel: Int, Equatable {
    case normal = 1
    case warning = 2
    case critical = 4

    var title: String {
        switch self {
        case .normal: L("正常")
        case .warning: L("偏高")
        case .critical: L("紧张")
        }
    }

    static func from(sysctlLevel: Int32?, usedPercent: Double, swapUsedBytes: UInt64) -> MemoryPressureLevel {
        if let sysctlLevel {
            if sysctlLevel >= 4 { return .critical }
            if sysctlLevel == 2 { return .warning }
            if sysctlLevel == 1 { return .normal }
        }
        if usedPercent >= 92 || swapUsedBytes >= 4_294_967_296 { return .critical }
        if usedPercent >= 80 || swapUsedBytes >= 1_073_741_824 { return .warning }
        return .normal
    }

    static func currentSystemLevel(usedPercent: Double = 0, swapUsedBytes: UInt64 = 0) -> MemoryPressureLevel {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let sysctlLevel: Int32? = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0
            ? level
            : nil
        return from(sysctlLevel: sysctlLevel, usedPercent: usedPercent, swapUsedBytes: swapUsedBytes)
    }
}

struct MemoryDetails: Equatable {
    let usage: MemoryUsage
    let swapUsed: UInt64
    let swapTotal: UInt64
    let pressure: MemoryPressureLevel
}

struct NetworkInterfaceDetail: Equatable, Identifiable {
    let id: String
    let displayName: String
    let isWiFi: Bool
    let isActive: Bool
    let ipv4: String?
    let ipv6: String?
    let downloadBytesPerSecond: Double
    let uploadBytesPerSecond: Double
}

struct DiskVolumeInfo: Equatable, Identifiable {
    let id: String
    let name: String
    let url: URL
    let totalBytes: Int64
    let availableBytes: Int64
    let isInternal: Bool
    let isEjectable: Bool
    let isNetwork: Bool

    var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
    var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, Double(usedBytes) / Double(totalBytes) * 100))
    }
}

struct DiskIOUsage: Equatable {
    let readBytesPerSecond: Double
    let writeBytesPerSecond: Double
}

struct BatteryDetails: Equatable {
    let percent: Int
    let isCharging: Bool
    let isFullyCharged: Bool
    let externalConnected: Bool
    let isLowPowerMode: Bool
    let powerWatts: Double?
    let inputPowerWatts: Double?
    let systemPowerWatts: Double?
    let adapterWatts: Int?
    let timeRemainingMinutes: Int?
    let cycleCount: Int?
    let healthPercent: Double?
    let temperatureCelsius: Double?

    var chargingPowerWatts: Double? {
        if let powerWatts, powerWatts >= 0.2 {
            return powerWatts
        }
        if isCharging, let inputPowerWatts, let systemPowerWatts {
            let delta = inputPowerWatts - systemPowerWatts
            if delta >= 0.2 { return delta }
        }
        return nil
    }

    static func parse(
        properties: [String: Any],
        isLowPowerMode: Bool,
        smcBatteryTemp: Double?,
        smcPower: SMCPowerReading? = nil
    ) -> BatteryDetails? {
        let batteryData = properties["BatteryData"] as? [String: Any]
        guard let currentNum = (properties["CurrentCapacity"] as? NSNumber) ?? (batteryData?["CurrentCapacity"] as? NSNumber) else {
            return nil
        }
        let maxRaw = ((properties["MaxCapacity"] as? NSNumber) ?? (batteryData?["MaxCapacity"] as? NSNumber))?.doubleValue ?? 100
        let percent: Int
        if maxRaw > 0 && maxRaw <= 100 {
            percent = min(100, max(0, Int((currentNum.doubleValue / maxRaw * 100).rounded())))
        } else {
            percent = min(100, max(0, currentNum.intValue))
        }

        let externalConnected = (properties["ExternalConnected"] as? Bool) ?? false
        let isCharging = (properties["IsCharging"] as? Bool) ?? false
        let isFullyCharged = (properties["FullyCharged"] as? Bool) ?? false

        let voltageMV = ((properties["Voltage"] as? NSNumber)
            ?? (properties["AppleRawBatteryVoltage"] as? NSNumber))?.doubleValue
        let amperageMA: Double? = ((properties["InstantAmperage"] as? NSNumber) ?? (properties["Amperage"] as? NSNumber)).map {
            Double(Int64(bitPattern: $0.uint64Value))
        }
        let vaWatts: Double?
        if let voltageMV, voltageMV > 0, let amperageMA {
            let watts = (voltageMV / 1000.0) * (amperageMA / 1000.0)
            vaWatts = (watts.isFinite && abs(watts) < 1000) ? watts : nil
        } else {
            vaWatts = nil
        }

        let telemetry = properties["PowerTelemetryData"] as? [String: Any]
        func signedMilliwatts(_ key: String) -> Double? {
            guard let num = telemetry?[key] as? NSNumber else { return nil }
            let watts = Double(Int64(bitPattern: num.uint64Value)) / 1000.0
            return (watts.isFinite && abs(watts) < 1000) ? watts : nil
        }
        func positiveMilliwatts(_ key: String) -> Double? {
            signedMilliwatts(key).flatMap { $0 >= 0 ? $0 : nil }
        }

        let telemetryBatteryWatts = signedMilliwatts("BatteryPower")
        let telemetrySystemInDirect = positiveMilliwatts("SystemPowerIn")
        let telemetrySystemInComputed: Double? = {
            guard let vin = (telemetry?["SystemVoltageIn"] as? NSNumber)?.doubleValue,
                  let cin = (telemetry?["SystemCurrentIn"] as? NSNumber)?.doubleValue,
                  vin > 0, cin > 0 else { return nil }
            let watts = (vin / 1000.0) * (cin / 1000.0)
            return (watts.isFinite && watts >= 0 && watts < 1000) ? watts : nil
        }()
        let telemetrySystemInWatts = (telemetrySystemInDirect.flatMap { $0 > 0 ? $0 : nil })
            ?? telemetrySystemInComputed
            ?? telemetrySystemInDirect
        let telemetrySystemLoadWatts = positiveMilliwatts("SystemLoad")

        let powerWatts: Double?
        if let vaWatts, abs(vaWatts) >= 0.05 || telemetryBatteryWatts.map({ abs($0) < 0.05 }) ?? true {
            powerWatts = vaWatts
        } else {
            powerWatts = telemetryBatteryWatts ?? vaWatts
        }

        let smcDCIn = smcPower?.dcInWatts.flatMap { ($0.isFinite && $0 >= 0 && $0 < 1000) ? $0 : nil }
        let inputPowerWatts: Double?
        if externalConnected {
            inputPowerWatts = (smcDCIn.flatMap { $0 >= 0.1 ? $0 : nil })
                ?? (telemetrySystemInWatts.flatMap { $0 >= 0.1 ? $0 : nil })
                ?? smcDCIn
                ?? telemetrySystemInWatts
                ?? (powerWatts.flatMap { $0 > 0.1 ? $0 : nil })
        } else {
            inputPowerWatts = nil
        }

        let smcSystem = smcPower?.systemTotalWatts.flatMap { ($0.isFinite && $0 >= 0 && $0 < 1000) ? $0 : nil }
        let systemPowerWatts: Double?
        if let smcSystem, smcSystem >= 0.1 {
            systemPowerWatts = smcSystem
        } else if let telemetrySystemLoadWatts, telemetrySystemLoadWatts >= 0.1 {
            systemPowerWatts = telemetrySystemLoadWatts
        } else if !externalConnected, let powerWatts, powerWatts < -0.05 {
            systemPowerWatts = abs(powerWatts)
        } else if externalConnected, let inputPowerWatts, (inputPowerWatts - max(0, powerWatts ?? 0)) >= 0.1 {
            systemPowerWatts = inputPowerWatts - max(0, powerWatts ?? 0)
        } else {
            systemPowerWatts = smcSystem ?? telemetrySystemLoadWatts
        }

        let adapterWatts = ((properties["AdapterDetails"] as? [String: Any])?["Watts"] as? NSNumber)?.intValue

        let rawMinutes: Int?
        if isCharging {
            rawMinutes = ((properties["AvgTimeToFull"] as? NSNumber) ?? (batteryData?["AvgTimeToFull"] as? NSNumber))?.intValue
        } else if !externalConnected {
            rawMinutes = ((properties["AvgTimeToEmpty"] as? NSNumber)
                ?? (batteryData?["AvgTimeToEmpty"] as? NSNumber)
                ?? (properties["TimeRemaining"] as? NSNumber))?.intValue
        } else {
            rawMinutes = nil
        }
        let timeRemainingMinutes = rawMinutes.flatMap { ($0 > 0 && $0 < 65_535) ? $0 : nil }

        let cycleCount = (properties["CycleCount"] as? NSNumber)?.intValue

        let rawMaxCap = ((properties["AppleRawMaxCapacity"] as? NSNumber)
            ?? (batteryData?["AppleRawMaxCapacity"] as? NSNumber)
            ?? (properties["MaxCapacity"] as? NSNumber).flatMap { $0.doubleValue > 100 ? $0 : nil })?.doubleValue
        let designCap = ((properties["DesignCapacity"] as? NSNumber)
            ?? (batteryData?["DesignCapacity"] as? NSNumber))?.doubleValue
        let healthPercent: Double?
        if let rawMaxCap, let designCap, designCap > 0, rawMaxCap > 0 {
            healthPercent = min(100, max(0, rawMaxCap / designCap * 100))
        } else {
            healthPercent = nil
        }

        let propTemp = ((properties["Temperature"] as? NSNumber)?.doubleValue).flatMap { raw -> Double? in
            let celsius = raw > 150 ? raw / 100.0 : raw
            return (celsius.isFinite && celsius > 0 && celsius < 120) ? celsius : nil
        }
        let temperatureCelsius = propTemp ?? smcBatteryTemp

        return BatteryDetails(
            percent: percent,
            isCharging: isCharging,
            isFullyCharged: isFullyCharged,
            externalConnected: externalConnected,
            isLowPowerMode: isLowPowerMode,
            powerWatts: powerWatts,
            inputPowerWatts: inputPowerWatts,
            systemPowerWatts: systemPowerWatts,
            adapterWatts: adapterWatts,
            timeRemainingMinutes: timeRemainingMinutes,
            cycleCount: cycleCount,
            healthPercent: healthPercent,
            temperatureCelsius: temperatureCelsius
        )
    }
}

struct RunningAppMeta: Sendable, Equatable {
    let pid: pid_t
    let localizedName: String
    let bundleIdentifier: String?
    let bundlePath: String?
    let isRegularOrAccessory: Bool
}

struct ProcessGroupUsage: Equatable, Identifiable {
    let id: String
    let name: String
    let bundleIdentifier: String?
    let bundlePath: String?
    let executablePath: String?
    let primaryPID: pid_t
    let pids: [pid_t]
    let processCount: Int
    let cpuPercent: Double
    let memoryBytes: UInt64
    let canTerminate: Bool
}

struct SystemOverviewMeta: Equatable {
    let machineTitle: String
    let uptimeSeconds: TimeInterval
    let load1: Double
    let load5: Double
    let load15: Double
}

enum DetailProcessMode: Equatable {
    case none
    case cpuOnly
    case memoryOnly
}

struct DetailSamplingScope: OptionSet, Equatable {
    let rawValue: UInt32

    static let loadAverage       = DetailSamplingScope(rawValue: 1 << 0)
    static let perCoreCPU        = DetailSamplingScope(rawValue: 1 << 1)
    static let gpus              = DetailSamplingScope(rawValue: 1 << 2)
    static let gpuTemperature    = DetailSamplingScope(rawValue: 1 << 3)
    static let memoryPressure    = DetailSamplingScope(rawValue: 1 << 4)
    static let memorySwap        = DetailSamplingScope(rawValue: 1 << 5)
    static let networkInterfaces = DetailSamplingScope(rawValue: 1 << 6)
    static let listeningPorts    = DetailSamplingScope(rawValue: 1 << 7)
    static let detailedSensors   = DetailSamplingScope(rawValue: 1 << 8)
    static let fans              = DetailSamplingScope(rawValue: 1 << 9)
    static let smcPower          = DetailSamplingScope(rawValue: 1 << 10)
    static let primaryVolume     = DetailSamplingScope(rawValue: 1 << 11)
    static let allVolumes        = DetailSamplingScope(rawValue: 1 << 12)
    static let diskIO            = DetailSamplingScope(rawValue: 1 << 13)
    static let battery           = DetailSamplingScope(rawValue: 1 << 14)
    static let bluetooth         = DetailSamplingScope(rawValue: 1 << 15)
    static let trendHistory      = DetailSamplingScope(rawValue: 1 << 16)
    static let appNetworkTraffic = DetailSamplingScope(rawValue: 1 << 17)
}

struct PerformanceDetailSnapshot: Equatable {
    var sampledAt: Date?
    var overview: SystemOverviewMeta?
    var cpuBreakdown: CPUBreakdown?
    var cpuCores: [CPUCoreUsage] = []
    var cpuCoresPending = false
    var gpus: [GPUDeviceUsage] = []
    var gpuTemperature: Double?
    var memory: MemoryDetails?
    var networkInterfaces: [NetworkInterfaceDetail] = []
    var networkSessionDownloadBytes: UInt64 = 0
    var networkSessionUploadBytes: UInt64 = 0
    var listeningPorts: [ListeningPortEntry] = []
    var appNetworkTraffic: [AppNetworkTrafficUsage] = []
    var appNetworkTrafficPending = false
    var sensors: [ThermalSensorReading] = []
    var fans: [FanReading]?
    var volumes: [DiskVolumeInfo] = []
    var diskIO: DiskIOUsage?
    var diskIOPending = false
    var battery: BatteryDetails?
    var bluetoothBatteries: [BluetoothBatteryReading] = []
    var topCPUProcesses: [ProcessGroupUsage] = []
    var topMemoryProcesses: [ProcessGroupUsage] = []
    var processCPUPending = false

    mutating func prune(to scope: DetailSamplingScope, processMode: DetailProcessMode) {
        if !scope.contains(.perCoreCPU) {
            cpuBreakdown = nil
            cpuCores.removeAll()
            cpuCoresPending = false
        }
        if !scope.contains(.gpus) {
            gpus.removeAll()
        }
        if !scope.contains(.gpuTemperature) {
            gpuTemperature = nil
        }
        if !scope.contains(.memoryPressure) && !scope.contains(.memorySwap) {
            memory = nil
        }
        if !scope.contains(.networkInterfaces) {
            networkInterfaces.removeAll()
            networkSessionDownloadBytes = 0
            networkSessionUploadBytes = 0
        }
        if !scope.contains(.listeningPorts) {
            listeningPorts.removeAll()
        }
        if !scope.contains(.appNetworkTraffic) {
            appNetworkTraffic.removeAll()
            appNetworkTrafficPending = false
        }
        if !scope.contains(.detailedSensors) {
            sensors.removeAll()
        }
        if !scope.contains(.fans) {
            fans = nil
        }
        if !scope.contains(.primaryVolume) && !scope.contains(.allVolumes) {
            volumes.removeAll()
        } else if !scope.contains(.allVolumes) && volumes.count > 1 {
            if let root = volumes.first(where: { $0.id == "/" }) {
                volumes = [root]
            } else {
                volumes = Array(volumes.prefix(1))
            }
        }
        if !scope.contains(.diskIO) {
            diskIO = nil
            diskIOPending = false
        }
        if !scope.contains(.battery) {
            battery = nil
        }
        if !scope.contains(.bluetooth) {
            bluetoothBatteries.removeAll()
        }
        if processMode != .cpuOnly {
            topCPUProcesses.removeAll()
            processCPUPending = false
        }
        if processMode != .memoryOnly {
            topMemoryProcesses.removeAll()
        }
    }

    /// 浮窗保持打开期间切页时保留未采样分页的已有缓存字段，避免切回已访问分页时先塌缩再跳回。
    func mergingUnselectedFields(
        from previous: PerformanceDetailSnapshot,
        scope: DetailSamplingScope,
        processMode: DetailProcessMode
    ) -> PerformanceDetailSnapshot {
        var merged = self
        if !scope.contains(.loadAverage), let prevOverview = previous.overview {
            merged.overview = prevOverview
        }
        if !scope.contains(.perCoreCPU) {
            merged.cpuBreakdown = previous.cpuBreakdown
            merged.cpuCores = previous.cpuCores
            merged.cpuCoresPending = previous.cpuCoresPending
        }
        if !scope.contains(.gpus) {
            merged.gpus = previous.gpus
        }
        if !scope.contains(.gpuTemperature) {
            merged.gpuTemperature = previous.gpuTemperature
        }
        if !scope.contains(.memoryPressure) && !scope.contains(.memorySwap) {
            merged.memory = previous.memory
        } else if !scope.contains(.memorySwap), let prevMem = previous.memory, let curMem = merged.memory {
            merged.memory = MemoryDetails(
                usage: curMem.usage,
                swapUsed: prevMem.swapUsed,
                swapTotal: prevMem.swapTotal,
                pressure: curMem.pressure
            )
        }
        if !scope.contains(.networkInterfaces) {
            merged.networkInterfaces = previous.networkInterfaces
            merged.networkSessionDownloadBytes = previous.networkSessionDownloadBytes
            merged.networkSessionUploadBytes = previous.networkSessionUploadBytes
        }
        if !scope.contains(.listeningPorts) {
            merged.listeningPorts = previous.listeningPorts
        }
        if !scope.contains(.appNetworkTraffic) {
            merged.appNetworkTraffic = previous.appNetworkTraffic
            merged.appNetworkTrafficPending = previous.appNetworkTrafficPending
        }
        if !scope.contains(.detailedSensors) {
            merged.sensors = previous.sensors
        }
        if !scope.contains(.fans) {
            merged.fans = previous.fans
        }
        if !scope.contains(.primaryVolume) && !scope.contains(.allVolumes) {
            merged.volumes = previous.volumes
        } else if !scope.contains(.allVolumes) && previous.volumes.count > 1 {
            var updated = previous.volumes
            if let freshRoot = merged.volumes.first(where: { $0.id == "/" }),
               let idx = updated.firstIndex(where: { $0.id == "/" }) {
                updated[idx] = freshRoot
            }
            merged.volumes = updated
        }
        if !scope.contains(.diskIO) {
            merged.diskIO = previous.diskIO
            merged.diskIOPending = previous.diskIOPending
        }
        if !scope.contains(.battery) {
            merged.battery = previous.battery
        }
        if !scope.contains(.bluetooth) {
            merged.bluetoothBatteries = previous.bluetoothBatteries
        }
        if processMode != .cpuOnly {
            merged.topCPUProcesses = previous.topCPUProcesses
            merged.processCPUPending = previous.processCPUPending
        }
        if processMode != .memoryOnly {
            merged.topMemoryProcesses = previous.topMemoryProcesses
        }
        return merged
    }
}

struct PerformanceDetailTrendPoint: Equatable {
    let cpuTotal: Double?
    let cpuUser: Double?
    let cpuSystem: Double?
    let gpu: Double?
    let memoryPercent: Double?
    let downloadBytesPerSecond: Double?
    let uploadBytesPerSecond: Double?
}

struct PerformanceDetailHistory: Equatable {
    static let capacity = 60
    private(set) var points: [PerformanceDetailTrendPoint] = []

    mutating func append(_ point: PerformanceDetailTrendPoint) {
        if points.count == Self.capacity {
            points.removeFirst()
        }
        points.append(point)
    }

    mutating func seed(from history: PerformanceHistory) {
        guard points.isEmpty else { return }
        let cpus = history.values(for: .cpu)
        let gpus = history.values(for: .gpu)
        let memories = history.values(for: .memory)
        let (downloads, uploads) = history.networkSeries()
        let count = max(cpus.count, max(gpus.count, max(memories.count, max(downloads.count, uploads.count))))
        guard count > 0 else { return }
        for index in 0..<count {
            let cpu = cpus.indices.contains(index) ? cpus[index] : nil
            let gpu = gpus.indices.contains(index) ? gpus[index] : nil
            let memory = memories.indices.contains(index) ? memories[index] : nil
            let download = downloads.indices.contains(index) ? downloads[index] : nil
            let upload = uploads.indices.contains(index) ? uploads[index] : nil
            append(PerformanceDetailTrendPoint(
                cpuTotal: cpu,
                cpuUser: cpu,
                cpuSystem: nil,
                gpu: gpu,
                memoryPercent: memory,
                downloadBytesPerSecond: download,
                uploadBytesPerSecond: upload
            ))
        }
    }
}

enum ProcessAggregator {
    struct RawProcessSample: Equatable {
        let pid: pid_t
        let executablePath: String?
        let cpuPercent: Double
        let memoryBytes: UInt64
    }

    static let protectedBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.loginwindow",
        "com.apple.WindowServer",
        "com.apple.SystemUIServer",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
    ]

    /// 将嵌套 Helper（例如 `Chrome.app/.../Chrome Helper.app/...`）归并到最外层 `.app` 路径。
    static func outermostAppBundlePath(forExecutablePath path: String) -> String? {
        let utf8 = path.utf8
        guard !utf8.isEmpty else { return nil }
        var idx = utf8.startIndex
        if utf8[idx] == 0x2F {
            idx = utf8.index(after: idx)
        }
        while idx < utf8.endIndex {
            while idx < utf8.endIndex && utf8[idx] == 0x2F {
                idx = utf8.index(after: idx)
            }
            guard idx < utf8.endIndex else { break }
            var end = idx
            while end < utf8.endIndex && utf8[end] != 0x2F {
                end = utf8.index(after: end)
            }
            let component = utf8[idx..<end]
            if component.count >= 4, component.suffix(4).elementsEqual(".app".utf8) {
                return String(path[..<end])
            }
            idx = end
        }
        return nil
    }

    static let defaultLimit = 6

    static func aggregate(
        samples: [RawProcessSample],
        runningApps: [pid_t: RunningAppMeta],
        currentPID: pid_t,
        logicalCPUCount: Int,
        limit: Int = defaultLimit,
        mode: DetailProcessMode? = nil
    ) -> (topCPU: [ProcessGroupUsage], topMemory: [ProcessGroupUsage]) {
        guard !samples.isEmpty, limit > 0, mode != DetailProcessMode.none else { return ([], []) }

        var bundlePathToApp: [String: RunningAppMeta] = [:]
        bundlePathToApp.reserveCapacity(runningApps.count)
        for app in runningApps.values {
            if let path = app.bundlePath {
                if let existing = bundlePathToApp[path] {
                    if !existing.isRegularOrAccessory && app.isRegularOrAccessory {
                        bundlePathToApp[path] = app
                    }
                } else {
                    bundlePathToApp[path] = app
                }
            }
        }

        struct Bucket {
            let id: String
            var name: String
            var bundleIdentifier: String?
            var bundlePath: String?
            var executablePath: String?
            var primaryPID: pid_t
            var primaryFromRunningApp: Bool
            var pids: [pid_t] = []
            var totalCPU: Double = 0
            var totalMemory: UInt64 = 0
            var canTerminate = false
        }

        let cpuDivisor = Double(max(1, logicalCPUCount))
        var buckets: [String: Bucket] = [:]
        buckets.reserveCapacity(samples.count)

        for sample in samples {
            let directApp = runningApps[sample.pid]
            let outermostAppPath = sample.executablePath.flatMap(outermostAppBundlePath(forExecutablePath:))
            let matchedApp = directApp ?? outermostAppPath.flatMap { bundlePathToApp[$0] }

            let key: String
            let displayName: String
            let bundlePath = matchedApp?.bundlePath ?? outermostAppPath
            let bundleID = matchedApp?.bundleIdentifier

            if let bundlePath {
                key = "app:\(bundlePath)"
                if let appName = matchedApp?.localizedName, !appName.isEmpty {
                    displayName = appName
                } else {
                    let rawName = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
                    displayName = rawName.isEmpty ? "PID \(sample.pid)" : rawName
                }
            } else if let bundleID, !bundleID.isEmpty {
                key = "bid:\(bundleID)"
                displayName = matchedApp?.localizedName ?? bundleID
            } else if let exe = sample.executablePath, !exe.isEmpty {
                let exeName = URL(fileURLWithPath: exe).lastPathComponent
                key = "exe:\(exeName)"
                displayName = exeName
            } else {
                key = "pid:\(sample.pid)"
                displayName = "PID \(sample.pid)"
            }

            let normalizedCPU = max(0, sample.cpuPercent / cpuDivisor)
            let isMainMatched = (directApp != nil)
            let terminableApp = matchedApp.map {
                $0.isRegularOrAccessory
                    && $0.pid > 1
                    && $0.pid != currentPID
                    && !($0.bundleIdentifier.map(protectedBundleIDs.contains) ?? false)
            } ?? false

            if var existing = buckets[key] {
                existing.pids.append(sample.pid)
                existing.totalCPU += normalizedCPU
                existing.totalMemory &+= sample.memoryBytes
                if isMainMatched && !existing.primaryFromRunningApp {
                    existing.primaryPID = sample.pid
                    existing.primaryFromRunningApp = true
                }
                if existing.executablePath == nil {
                    existing.executablePath = sample.executablePath
                }
                if let app = matchedApp, existing.bundleIdentifier == nil {
                    existing.bundleIdentifier = app.bundleIdentifier
                }
                if terminableApp, let app = matchedApp {
                    existing.primaryPID = app.pid
                    existing.canTerminate = true
                }
                buckets[key] = existing
            } else {
                let primaryPID = (terminableApp ? matchedApp?.pid : nil) ?? sample.pid
                buckets[key] = Bucket(
                    id: key,
                    name: displayName,
                    bundleIdentifier: bundleID,
                    bundlePath: bundlePath,
                    executablePath: sample.executablePath,
                    primaryPID: primaryPID,
                    primaryFromRunningApp: isMainMatched,
                    pids: [sample.pid],
                    totalCPU: normalizedCPU,
                    totalMemory: sample.memoryBytes,
                    canTerminate: terminableApp
                )
            }
        }

        func makeGroup(_ bucket: Bucket) -> ProcessGroupUsage {
            ProcessGroupUsage(
                id: bucket.id,
                name: bucket.name,
                bundleIdentifier: bucket.bundleIdentifier,
                bundlePath: bucket.bundlePath,
                executablePath: bucket.executablePath,
                primaryPID: bucket.primaryPID,
                pids: bucket.pids,
                processCount: bucket.pids.count,
                cpuPercent: min(100, bucket.totalCPU),
                memoryBytes: bucket.totalMemory,
                canTerminate: bucket.canTerminate
            )
        }

        let topCPU: [ProcessGroupUsage]
        if mode == nil || mode == .cpuOnly {
            topCPU = Array(
                buckets.values
                    .lazy
                    .map(makeGroup)
                    .sorted {
                        if $0.cpuPercent != $1.cpuPercent { return $0.cpuPercent > $1.cpuPercent }
                        if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
                        return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                    }
                    .prefix(limit)
            )
        } else {
            topCPU = []
        }

        let topMemory: [ProcessGroupUsage]
        if mode == nil || mode == .memoryOnly {
            topMemory = Array(
                buckets.values
                    .lazy
                    .map(makeGroup)
                    .sorted {
                        if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
                        if $0.cpuPercent != $1.cpuPercent { return $0.cpuPercent > $1.cpuPercent }
                        return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                    }
                    .prefix(limit)
            )
        } else {
            topMemory = []
        }

        return (topCPU, topMemory)
    }
}

/// 仅在 PerformanceMonitor 的串行工作队列使用，按需采集展开监控浮窗所需的全部硬件与进程细节。
final class SystemDetailSampler {
    private struct ProcessIdentity: Hashable {
        let pid: pid_t
        let startAbstime: UInt64
    }

    private struct PreviousProcessSample {
        let cpuTicks: UInt64
        let memoryBytes: UInt64
    }

    private struct InterfaceMeta {
        let displayName: String
        let isWiFi: Bool
    }

    private struct CachedProcessPath {
        let exePath: String?
        let outermostAppPath: String?
    }

    private let host = mach_host_self()
    private let logicalCPUCount = max(1, ProcessInfo.processInfo.processorCount)
    private let machineTitle: String
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64
    private let coreClusters: [CoreCluster]
    private let bootTimestamp: TimeInterval?

    private struct InterfaceAddressEntry {
        let ipv4: String?
        let ipv6Global: String?
        let ipv6LinkLocal: String?
    }

    private struct InterfaceSignature: Equatable {
        let name: String
        let active: Bool
    }

    private var previousCoreCounters: [CPUCounters]?
    static let maxMemoryProcessCandidates = 96

    static func selectMemoryProcessCandidates<T>(
        _ sorted: [T],
        limit: Int = maxMemoryProcessCandidates
    ) -> ArraySlice<T> {
        sorted.prefix(max(0, limit))
    }

    private var previousProcessSamples: [ProcessIdentity: PreviousProcessSample] = [:]
    private var previousProcessSampleUptime: TimeInterval?
    private var pathCache: [ProcessIdentity: CachedProcessPath] = [:]
    private var pids: [pid_t] = []
    private var pathBuffer: [CChar] = []
    private var liveIdentities: Set<ProcessIdentity> = []

    private var interfaceMetaCache: [String: InterfaceMeta] = [:]
    private var lastInterfaceMetaAt: TimeInterval = 0
    private var interfaceAddressesCache: [String: InterfaceAddressEntry] = [:]
    private var lastInterfaceSignature: [InterfaceSignature] = []
    private var lastInterfaceAddressesAt: TimeInterval = 0
    private var cachedVolumes: [DiskVolumeInfo] = []
    private var cachedVolumesWereAll = false
    private var lastVolumeScanAt: TimeInterval = 0
    private var cachedBluetoothBatteries: [BluetoothBatteryReading] = []
    private var lastBluetoothScanAt: TimeInterval = 0
    private var cachedListeningPorts: [ListeningPortEntry] = []
    private var lastListeningPortsScanAt: TimeInterval = 0

    private var previousDiskIO: (readBytes: UInt64, writeBytes: UInt64, uptime: TimeInterval)?
    private var diskStorageServices: [io_service_t] = []
    private var diskStorageLoaded = false
    private var diskStorageRetryAfter: TimeInterval = 0
    private var batteryService: io_service_t = 0
    private var batteryRetryAfter: TimeInterval = 0
    private var cachedBattery: BatteryDetails?
    private var lastBatteryReadAt: TimeInterval = 0

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        self.timebaseNumer = UInt64(max(1, timebase.numer))
        self.timebaseDenom = UInt64(max(1, timebase.denom))
        let profile = CPUHardwareProfile.shared
        self.machineTitle = profile.machineTitle
        self.coreClusters = profile.coreClusters.count == logicalCPUCount
            ? profile.coreClusters
            : Self.detectCoreClusters(totalCores: logicalCPUCount)
        var bootTime = timeval()
        var bootSize = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &bootTime, &bootSize, nil, 0) == 0, bootTime.tv_sec > 0 {
            self.bootTimestamp = Double(bootTime.tv_sec) + Double(bootTime.tv_usec) / 1_000_000.0
        } else {
            self.bootTimestamp = nil
        }
    }

    deinit {
        releaseDiskStorageServices()
        releaseBatteryState()
        mach_port_deallocate(mach_task_self_, host)
    }

    private func releaseDiskStorageServices() {
        for service in diskStorageServices where service != 0 {
            IOObjectRelease(service)
        }
        diskStorageServices.removeAll()
        diskStorageLoaded = false
        diskStorageRetryAfter = 0
    }

    private func releaseBatteryState() {
        if batteryService != 0 {
            IOObjectRelease(batteryService)
            batteryService = 0
        }
        batteryRetryAfter = 0
        cachedBattery = nil
        lastBatteryReadAt = 0
    }

    func invalidateVolumesCache() {
        lastVolumeScanAt = 0
        cachedVolumesWereAll = false
    }

    func invalidateListeningPortsCache() {
        lastListeningPortsScanAt = 0
    }

    private func pruneUnusedState(scope: DetailSamplingScope, processMode: DetailProcessMode) {
        if !scope.contains(.perCoreCPU) {
            previousCoreCounters = nil
        }
        if !scope.contains(.networkInterfaces) {
            interfaceMetaCache.removeAll()
            lastInterfaceMetaAt = 0
            interfaceAddressesCache.removeAll()
            lastInterfaceSignature.removeAll()
            lastInterfaceAddressesAt = 0
        }
        if !scope.contains(.listeningPorts) {
            cachedListeningPorts.removeAll()
            lastListeningPortsScanAt = 0
        }
        if !scope.contains(.primaryVolume) && !scope.contains(.allVolumes) {
            cachedVolumes.removeAll()
            cachedVolumesWereAll = false
            lastVolumeScanAt = 0
        }
        if !scope.contains(.diskIO) {
            previousDiskIO = nil
            releaseDiskStorageServices()
        }
        if !scope.contains(.battery) {
            releaseBatteryState()
        }
        if !scope.contains(.bluetooth) {
            cachedBluetoothBatteries.removeAll()
            lastBluetoothScanAt = 0
        }
        if processMode == .none || processMode == .memoryOnly {
            previousProcessSamples.removeAll()
            previousProcessSampleUptime = nil
        }
        if processMode == .none {
            pids.removeAll(keepingCapacity: false)
            pathBuffer.removeAll(keepingCapacity: false)
            liveIdentities.removeAll(keepingCapacity: false)
        }
    }

    func sample(
        baseSnapshot: PerformanceSnapshot,
        metricsSampler: SystemMetricsSampler,
        runningApps: [pid_t: RunningAppMeta],
        isLowPowerMode: Bool,
        scope: DetailSamplingScope,
        processMode: DetailProcessMode
    ) -> PerformanceDetailSnapshot {
        pruneUnusedState(scope: scope, processMode: processMode)
        let nowUptime = ProcessInfo.processInfo.systemUptime

        let overview = readOverview(nowUptime: nowUptime, includeLoadAverage: scope.contains(.loadAverage))
        let coreResult = scope.contains(.perCoreCPU) ? readPerCoreCPU() : (cores: [CPUCoreUsage](), pending: false)
        let gpus: [GPUDeviceUsage] = scope.contains(.gpus)
            ? (metricsSampler.lastGPUDevices.isEmpty ? metricsSampler.readGPUDevices() : metricsSampler.lastGPUDevices)
            : []
        let gpuTemperature = scope.contains(.gpuTemperature) ? metricsSampler.readGPUTemperature(minInterval: 4) : nil
        let memoryDetails: MemoryDetails? = (scope.contains(.memoryPressure) || scope.contains(.memorySwap))
            ? readMemoryDetails(baseMemory: baseSnapshot.memory, includeSwap: scope.contains(.memorySwap))
            : nil
        let networkInterfaces = scope.contains(.networkInterfaces)
            ? readNetworkInterfaces(rates: metricsSampler.networkInterfaceRates, nowUptime: nowUptime)
            : []
        let sessionTotals = scope.contains(.networkInterfaces)
            ? metricsSampler.networkSessionTotals
            : (downloadBytes: UInt64(0), uploadBytes: UInt64(0))
        let listeningPorts = readListeningPorts(
            nowUptime: nowUptime,
            enabled: scope.contains(.listeningPorts),
            runningApps: runningApps
        )

        let sensors: [ThermalSensorReading]
        let fans: [FanReading]?
        if scope.contains(.detailedSensors) {
            let detailed = metricsSampler.readDetailedTemperatureAndFans(
                sensorMinInterval: 4,
                includeSensors: true,
                includeFans: scope.contains(.fans)
            )
            sensors = detailed.sensors
            fans = scope.contains(.fans) ? detailed.fans : nil
        } else {
            metricsSampler.clearDetailedSensorCache()
            sensors = []
            if scope.contains(.fans) {
                if let barFans = baseSnapshot.fanSpeeds {
                    fans = barFans.enumerated().map { FanReading(id: $0.offset, currentRPM: $0.element, minRPM: nil, maxRPM: nil) }
                } else {
                    fans = metricsSampler.readDetailedTemperatureAndFans(sensorMinInterval: 0, includeSensors: false, includeFans: true).fans
                }
            } else {
                fans = nil
            }
        }

        let smcPower = scope.contains(.smcPower)
            ? metricsSampler.readPowerReading()
            : SMCPowerReading(dcInWatts: nil, systemTotalWatts: nil)

        let volumes: [DiskVolumeInfo]
        if scope.contains(.allVolumes) {
            volumes = readVolumes(nowUptime: nowUptime)
        } else if scope.contains(.primaryVolume) {
            volumes = readPrimaryVolume(nowUptime: nowUptime)
        } else {
            volumes = []
        }

        let diskIOResult = scope.contains(.diskIO) ? readDiskIO(nowUptime: nowUptime) : (usage: nil, pending: false)
        let battery: BatteryDetails?
        if scope.contains(.battery) {
            let smcBatteryTemp = sensors.filter { $0.category == .battery }.map(\.celsius).max()
            battery = readBattery(
                nowUptime: nowUptime,
                isLowPowerMode: isLowPowerMode,
                smcBatteryTemp: smcBatteryTemp,
                smcPower: smcPower
            )
        } else {
            battery = nil
        }
        let bluetoothBatteries = readBluetoothBatteries(nowUptime: nowUptime, enabled: scope.contains(.bluetooth))
        let procResult = readProcesses(nowUptime: nowUptime, runningApps: runningApps, mode: processMode)

        return PerformanceDetailSnapshot(
            sampledAt: Date(),
            overview: overview,
            cpuBreakdown: scope.contains(.perCoreCPU) ? metricsSampler.lastCPUBreakdown : nil,
            cpuCores: coreResult.cores,
            cpuCoresPending: coreResult.pending,
            gpus: gpus,
            gpuTemperature: gpuTemperature,
            memory: memoryDetails,
            networkInterfaces: networkInterfaces,
            networkSessionDownloadBytes: sessionTotals.downloadBytes,
            networkSessionUploadBytes: sessionTotals.uploadBytes,
            listeningPorts: listeningPorts,
            sensors: sensors,
            fans: fans,
            volumes: volumes,
            diskIO: diskIOResult.usage,
            diskIOPending: diskIOResult.pending,
            battery: battery,
            bluetoothBatteries: bluetoothBatteries,
            topCPUProcesses: procResult.topCPU,
            topMemoryProcesses: procResult.topMemory,
            processCPUPending: procResult.cpuPending
        )
    }

    private func readListeningPorts(
        nowUptime: TimeInterval,
        enabled: Bool,
        runningApps: [pid_t: RunningAppMeta]
    ) -> [ListeningPortEntry] {
        guard enabled else {
            cachedListeningPorts = []
            lastListeningPortsScanAt = 0
            return []
        }
        if lastListeningPortsScanAt > 0, nowUptime - lastListeningPortsScanAt < 4 {
            return cachedListeningPorts
        }
        lastListeningPortsScanAt = nowUptime
        cachedListeningPorts = ListeningPortScanner.scan(runningApps: runningApps)
        return cachedListeningPorts
    }

    private func readBluetoothBatteries(nowUptime: TimeInterval, enabled: Bool) -> [BluetoothBatteryReading] {
        guard enabled else {
            cachedBluetoothBatteries = []
            lastBluetoothScanAt = 0
            return []
        }
        if lastBluetoothScanAt > 0, nowUptime - lastBluetoothScanAt < 15 {
            return cachedBluetoothBatteries
        }
        lastBluetoothScanAt = nowUptime
        cachedBluetoothBatteries = BluetoothBatteryReader.readConnectedDevices()
        return cachedBluetoothBatteries
    }

    // MARK: - Overview & CPU

    private static func readSysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func readSysctlInt32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    static func readMachineTitle() -> String {
        if let cpuBrand = readSysctlString("machdep.cpu.brand_string"), !cpuBrand.isEmpty {
            return cpuBrand
                .replacingOccurrences(of: "(R)", with: "")
                .replacingOccurrences(of: "(TM)", with: "")
                .replacingOccurrences(of: "  ", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return readSysctlString("hw.model") ?? "Mac"
    }

    static func detectCoreClusters(totalCores: Int) -> [CoreCluster] {
        guard totalCores > 0 else { return [] }
        guard let levels = readSysctlInt32("hw.nperflevels"), levels >= 2,
              let level0Name = readSysctlString("hw.perflevel0.name"),
              let level0Count = readSysctlInt32("hw.perflevel0.logicalcpu"),
              let level1Name = readSysctlString("hw.perflevel1.name"),
              let level1Count = readSysctlInt32("hw.perflevel1.logicalcpu")
        else {
            return Array(repeating: .standard, count: totalCores)
        }
        let eCount: Int
        let pCount: Int
        if level0Name.localizedCaseInsensitiveContains("Efficiency") {
            eCount = Int(level0Count)
            pCount = Int(level1Count)
        } else if level1Name.localizedCaseInsensitiveContains("Efficiency") {
            eCount = Int(level1Count)
            pCount = Int(level0Count)
        } else {
            return Array(repeating: .standard, count: totalCores)
        }
        guard eCount > 0, pCount > 0, eCount + pCount == totalCores else {
            return Array(repeating: .standard, count: totalCores)
        }
        // Apple Silicon 的 host_processor_info 先列能效核 (E)，再列性能核 (P)。
        return Array(repeating: .efficiency, count: eCount) + Array(repeating: .performance, count: pCount)
    }

    private func readOverview(nowUptime: TimeInterval, includeLoadAverage: Bool) -> SystemOverviewMeta {
        var l1 = 0.0
        var l5 = 0.0
        var l15 = 0.0
        if includeLoadAverage {
            var loads = [Double](repeating: 0, count: 3)
            let loadCount = getloadavg(&loads, 3)
            l1 = loadCount >= 1 ? loads[0] : 0
            l5 = loadCount >= 2 ? loads[1] : 0
            l15 = loadCount >= 3 ? loads[2] : 0
        }

        let uptime = bootTimestamp.map { max(0, Date().timeIntervalSince1970 - $0) } ?? nowUptime

        return SystemOverviewMeta(
            machineTitle: machineTitle,
            uptimeSeconds: uptime,
            load1: l1,
            load5: l5,
            load15: l15
        )
    }

    private func readPerCoreCPU() -> (cores: [CPUCoreUsage], pending: Bool) {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        let result = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &numCPUs, &cpuInfo, &numCPUInfo)
        guard result == KERN_SUCCESS, let cpuInfo, numCPUs > 0 else {
            previousCoreCounters = nil
            return ([], false)
        }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(bitPattern: cpuInfo),
                vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            )
        }

        let coreCount = Int(numCPUs)
        var current: [CPUCounters] = []
        current.reserveCapacity(coreCount)
        for index in 0..<coreCount {
            let base = index * Int(CPU_STATE_MAX)
            current.append(CPUCounters(
                user: UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_USER)]),
                system: UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_SYSTEM)]),
                idle: UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_IDLE)]),
                nice: UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_NICE)])
            ))
        }

        guard let previous = previousCoreCounters, previous.count == coreCount else {
            previousCoreCounters = current
            let placeholders: [CPUCoreUsage] = (0..<coreCount).map { index in
                let cluster = coreClusters.indices.contains(index) ? coreClusters[index] : .standard
                return CPUCoreUsage(id: index, cluster: cluster, usage: 0)
            }
            return (placeholders, true)
        }

        let cores: [CPUCoreUsage] = current.enumerated().map { index, counter in
            let cluster = coreClusters.indices.contains(index) ? coreClusters[index] : .standard
            let usage = counter.usage(since: previous[index]) ?? 0
            return CPUCoreUsage(id: index, cluster: cluster, usage: usage)
        }
        previousCoreCounters = current
        return (cores, false)
    }

    // MARK: - Memory

    private func readMemoryDetails(baseMemory: MemoryUsage?, includeSwap: Bool) -> MemoryDetails? {
        guard let baseMemory else { return nil }
        var swapUsed: UInt64 = 0
        var swapTotal: UInt64 = 0
        if includeSwap {
            var swap = xsw_usage()
            var swapSize = MemoryLayout<xsw_usage>.size
            if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
                swapUsed = swap.xsu_used
                swapTotal = swap.xsu_total
            }
        }

        let pressureRaw = Self.readSysctlInt32("kern.memorystatus_vm_pressure_level")
        let pressure = MemoryPressureLevel.from(
            sysctlLevel: pressureRaw,
            usedPercent: baseMemory.percent,
            swapUsedBytes: swapUsed
        )
        return MemoryDetails(usage: baseMemory, swapUsed: swapUsed, swapTotal: swapTotal, pressure: pressure)
    }

    // MARK: - Network

    private func refreshInterfaceMetadataIfNeeded(nowUptime: TimeInterval) {
        guard interfaceMetaCache.isEmpty || (nowUptime - lastInterfaceMetaAt) >= 30 else { return }
        lastInterfaceMetaAt = nowUptime
        var next: [String: InterfaceMeta] = [:]
        let cfArray = SCNetworkInterfaceCopyAll() as NSArray
        for item in cfArray {
            let ref = item as CFTypeRef
            guard CFGetTypeID(ref) == SCNetworkInterfaceGetTypeID() else { continue }
            let iface = unsafeBitCast(ref, to: SCNetworkInterface.self)
            guard let bsd = SCNetworkInterfaceGetBSDName(iface) as String?,
                  SystemMetricsSampler.isCountedNetworkInterface(bsd) else { continue }
            let type = (SCNetworkInterfaceGetInterfaceType(iface) as String?) ?? ""
            let isWiFi = (type == (kSCNetworkInterfaceTypeIEEE80211 as String))
            let localized = (SCNetworkInterfaceGetLocalizedDisplayName(iface) as String?)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = (localized?.isEmpty == false ? localized! : (isWiFi ? "Wi-Fi" : L("以太网")))
            next[bsd] = InterfaceMeta(displayName: displayName, isWiFi: isWiFi)
        }
        interfaceMetaCache = next
    }

    private func readNetworkInterfaces(rates: [NetworkInterfaceRate], nowUptime: TimeInterval) -> [NetworkInterfaceDetail] {
        refreshInterfaceMetadataIfNeeded(nowUptime: nowUptime)

        let signature = rates
            .map { InterfaceSignature(name: $0.name, active: $0.active) }
            .sorted { $0.name < $1.name }

        let addresses: [String: InterfaceAddressEntry]
        if lastInterfaceAddressesAt > 0,
           nowUptime - lastInterfaceAddressesAt < 10.0,
           signature == lastInterfaceSignature {
            addresses = interfaceAddressesCache
        } else {
            var scanned: [String: (ipv4: String?, ipv6Global: String?, ipv6LinkLocal: String?)] = [:]
            var ifaPtr: UnsafeMutablePointer<ifaddrs>?
            if getifaddrs(&ifaPtr) == 0, let first = ifaPtr {
                defer { freeifaddrs(first) }
                var cursor: UnsafeMutablePointer<ifaddrs>? = first
                while let current = cursor {
                    let name = String(cString: current.pointee.ifa_name)
                    if SystemMetricsSampler.isCountedNetworkInterface(name), let addr = current.pointee.ifa_addr {
                        let family = Int32(addr.pointee.sa_family)
                        if family == AF_INET || family == AF_INET6 {
                            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                            let len = socklen_t(addr.pointee.sa_len)
                            if getnameinfo(addr, len, &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                                var ip = String(cString: hostBuffer)
                                if let zoneIndex = ip.firstIndex(of: "%") {
                                    ip = String(ip[..<zoneIndex])
                                }
                                var entry = scanned[name] ?? (nil, nil, nil)
                                if family == AF_INET {
                                    if entry.ipv4 == nil { entry.ipv4 = ip }
                                } else {
                                    if ip.hasPrefix("fe80:") {
                                        if entry.ipv6LinkLocal == nil { entry.ipv6LinkLocal = ip }
                                    } else if entry.ipv6Global == nil {
                                        entry.ipv6Global = ip
                                    }
                                }
                                scanned[name] = entry
                            }
                        }
                    }
                    cursor = current.pointee.ifa_next
                }
            }
            addresses = scanned.mapValues {
                InterfaceAddressEntry(ipv4: $0.ipv4, ipv6Global: $0.ipv6Global, ipv6LinkLocal: $0.ipv6LinkLocal)
            }
            interfaceAddressesCache = addresses
            lastInterfaceSignature = signature
            lastInterfaceAddressesAt = nowUptime
        }

        let rateByName = Dictionary(uniqueKeysWithValues: rates.map { ($0.name, $0) })
        let allNames = Set(rateByName.keys).union(addresses.keys)

        return allNames.compactMap { name -> NetworkInterfaceDetail? in
            let rate = rateByName[name]
            let addr = addresses[name]
            let hasAddress = addr?.ipv4 != nil || addr?.ipv6Global != nil || addr?.ipv6LinkLocal != nil
            let isActive = (rate?.active ?? false) && hasAddress
            guard isActive || hasAddress || (rate?.downloadBytesPerSecond ?? 0) > 0 || (rate?.uploadBytesPerSecond ?? 0) > 0 else {
                return nil
            }
            let meta = interfaceMetaCache[name]
            let isWiFi = meta?.isWiFi ?? false
            let displayName = meta?.displayName ?? name
            return NetworkInterfaceDetail(
                id: name,
                displayName: displayName,
                isWiFi: isWiFi,
                isActive: isActive,
                ipv4: addr?.ipv4,
                ipv6: addr?.ipv6Global ?? addr?.ipv6LinkLocal,
                downloadBytesPerSecond: rate?.downloadBytesPerSecond ?? 0,
                uploadBytesPerSecond: rate?.uploadBytesPerSecond ?? 0
            )
        }
        .sorted { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive && !rhs.isActive }
            let lhsHasV4 = lhs.ipv4 != nil
            let rhsHasV4 = rhs.ipv4 != nil
            if lhsHasV4 != rhsHasV4 { return lhsHasV4 && !rhsHasV4 }
            if lhs.isWiFi != rhs.isWiFi { return lhs.isWiFi && !rhs.isWiFi }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Storage & Disk I/O

    private func readPrimaryVolume(nowUptime: TimeInterval) -> [DiskVolumeInfo] {
        if lastVolumeScanAt > 0, (nowUptime - lastVolumeScanAt) < 6, !cachedVolumes.isEmpty {
            if let root = cachedVolumes.first(where: { $0.id == "/" }) {
                return [root]
            }
            return Array(cachedVolumes.prefix(1))
        }
        lastVolumeScanAt = nowUptime
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeIsInternalKey,
            .volumeIsLocalKey,
        ]
        let url = URL(fileURLWithPath: "/")
        guard let rv = try? url.resourceValues(forKeys: keys),
              let total = rv.volumeTotalCapacity, total > 0 else {
            return cachedVolumes.first.map { [$0] } ?? []
        }
        let totalBytes = Int64(total)
        let isLocal = rv.volumeIsLocal ?? true
        let importantAvail = rv.volumeAvailableCapacityForImportantUsage ?? 0
        let fallbackAvail = Int64(rv.volumeAvailableCapacity ?? 0)
        let availableBytes = min(totalBytes, max(0, (isLocal && importantAvail > 0) ? importantAvail : fallbackAvail))
        let isInternal = rv.volumeIsInternal ?? true
        let rawName = rv.volumeName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (rawName?.isEmpty == false ? rawName! : "Macintosh HD")
        let info = DiskVolumeInfo(
            id: "/",
            name: name,
            url: url,
            totalBytes: totalBytes,
            availableBytes: availableBytes,
            isInternal: isInternal,
            isEjectable: false,
            isNetwork: !isLocal
        )
        cachedVolumes = [info]
        cachedVolumesWereAll = false
        return [info]
    }

    private func readVolumes(nowUptime: TimeInterval) -> [DiskVolumeInfo] {
        guard !cachedVolumesWereAll || lastVolumeScanAt == 0 || (nowUptime - lastVolumeScanAt) >= 6 else {
            return cachedVolumes
        }
        lastVolumeScanAt = nowUptime
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeIsInternalKey,
            .volumeIsEjectableKey,
            .volumeIsRemovableKey,
            .volumeIsLocalKey,
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) else {
            return cachedVolumes
        }

        var result: [DiskVolumeInfo] = []
        for url in urls {
            let path = url.path
            if path.hasPrefix("/System/Volumes/") { continue }
            guard let rv = try? url.resourceValues(forKeys: keys),
                  let total = rv.volumeTotalCapacity, total > 0 else { continue }
            let totalBytes = Int64(total)
            let isLocal = rv.volumeIsLocal ?? true
            let importantAvail = rv.volumeAvailableCapacityForImportantUsage ?? 0
            let fallbackAvail = Int64(rv.volumeAvailableCapacity ?? 0)
            let availableBytes = min(totalBytes, max(0, (isLocal && importantAvail > 0) ? importantAvail : fallbackAvail))
            let isInternal = rv.volumeIsInternal ?? (path == "/")
            let isNetwork = !isLocal
            let isEjectable = (rv.volumeIsEjectable ?? false) || (rv.volumeIsRemovable ?? false) || (!isInternal && path != "/")
            let rawName = rv.volumeName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (rawName?.isEmpty == false ? rawName! : url.lastPathComponent)
            result.append(DiskVolumeInfo(
                id: path,
                name: name,
                url: url,
                totalBytes: totalBytes,
                availableBytes: availableBytes,
                isInternal: isInternal,
                isEjectable: isEjectable,
                isNetwork: isNetwork
            ))
        }

        result.sort { lhs, rhs in
            if (lhs.id == "/") != (rhs.id == "/") { return lhs.id == "/" }
            if lhs.isInternal != rhs.isInternal { return lhs.isInternal && !rhs.isInternal }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        cachedVolumes = result
        cachedVolumesWereAll = true
        return result
    }

    private func readDiskIO(nowUptime: TimeInterval) -> (usage: DiskIOUsage?, pending: Bool) {
        if diskStorageLoaded, diskStorageServices.contains(where: { IORegistryEntryInPlane($0, kIOServicePlane) == 0 }) {
            releaseDiskStorageServices()
        }
        if !diskStorageLoaded {
            guard nowUptime >= diskStorageRetryAfter else { return (nil, false) }
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
                diskStorageRetryAfter = nowUptime + 30
                return (nil, false)
            }
            defer { IOObjectRelease(iterator) }
            var loaded: [io_service_t] = []
            while case let service = IOIteratorNext(iterator), service != 0 {
                loaded.append(service)
            }
            diskStorageServices = loaded
            diskStorageLoaded = true
            if loaded.isEmpty {
                diskStorageRetryAfter = nowUptime + 30
            }
        }

        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        for service in diskStorageServices {
            guard let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            if let readBytes = (stats["Bytes (Read)"] as? NSNumber)?.uint64Value {
                totalRead &+= readBytes
            }
            if let writeBytes = (stats["Bytes (Write)"] as? NSNumber)?.uint64Value {
                totalWrite &+= writeBytes
            }
        }

        guard let prior = previousDiskIO else {
            previousDiskIO = (totalRead, totalWrite, nowUptime)
            return (nil, true)
        }
        let elapsed = nowUptime - prior.uptime
        guard elapsed.isFinite, elapsed > 0.05 else {
            return (nil, false)
        }
        let readDelta = totalRead >= prior.readBytes ? Double(totalRead - prior.readBytes) : 0
        let writeDelta = totalWrite >= prior.writeBytes ? Double(totalWrite - prior.writeBytes) : 0
        previousDiskIO = (totalRead, totalWrite, nowUptime)
        return (DiskIOUsage(readBytesPerSecond: readDelta / elapsed, writeBytesPerSecond: writeDelta / elapsed), false)
    }

    // MARK: - Battery

    private func readBattery(
        nowUptime: TimeInterval,
        isLowPowerMode: Bool,
        smcBatteryTemp: Double?,
        smcPower: SMCPowerReading
    ) -> BatteryDetails? {
        if lastBatteryReadAt > 0, nowUptime - lastBatteryReadAt < 5.0 {
            return cachedBattery
        }
        if batteryService != 0, IORegistryEntryInPlane(batteryService, kIOServicePlane) == 0 {
            IOObjectRelease(batteryService)
            batteryService = 0
        }
        if batteryService == 0 {
            guard nowUptime >= batteryRetryAfter else { return nil }
            let matched = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            guard matched != 0 else {
                batteryRetryAfter = nowUptime + 60
                lastBatteryReadAt = nowUptime
                cachedBattery = nil
                return nil
            }
            batteryService = matched
        }
        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(batteryService, &unmanagedProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = unmanagedProps?.takeRetainedValue() as? [String: Any] else {
            IOObjectRelease(batteryService)
            batteryService = 0
            return nil
        }
        let parsed = BatteryDetails.parse(
            properties: props,
            isLowPowerMode: isLowPowerMode,
            smcBatteryTemp: smcBatteryTemp,
            smcPower: smcPower
        )
        cachedBattery = parsed
        lastBatteryReadAt = nowUptime
        return parsed
    }

    // MARK: - Processes

    private func readProcesses(
        nowUptime: TimeInterval,
        runningApps: [pid_t: RunningAppMeta],
        mode: DetailProcessMode
    ) -> (topCPU: [ProcessGroupUsage], topMemory: [ProcessGroupUsage], cpuPending: Bool) {
        guard mode != .none else { return ([], [], false) }
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return ([], [], false) }

        let requiredPIDCount = Int(estimatedCount) + 64
        if pids.count < requiredPIDCount {
            pids = [pid_t](repeating: 0, count: requiredPIDCount)
        }
        let bufferBytes = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let actualCount = pids.withUnsafeMutableBytes { raw in
            proc_listallpids(raw.baseAddress, bufferBytes)
        }
        guard actualCount > 0 else { return ([], [], false) }

        let count = min(Int(actualCount), pids.count)
        let priorUptime = previousProcessSampleUptime
        let elapsed = priorUptime.map { nowUptime - $0 }
        let canComputeCPU = mode == .cpuOnly && (elapsed.map { $0.isFinite && $0 > 0.05 } ?? false)

        var nextSamples: [ProcessIdentity: PreviousProcessSample] = [:]
        if mode == .cpuOnly {
            nextSamples.reserveCapacity(count)
        }
        struct PendingProcessSample {
            let pid: pid_t
            let identity: ProcessIdentity
            let cpuPercent: Double
            let memoryBytes: UInt64
        }
        var candidates: [PendingProcessSample] = []
        if mode == .memoryOnly || canComputeCPU {
            candidates.reserveCapacity(min(count, 256))
        }
        liveIdentities.removeAll(keepingCapacity: true)
        liveIdentities.reserveCapacity(count)

        let maxPathLength = Int(MAXPATHLEN)
        if pathBuffer.count < maxPathLength {
            pathBuffer = [CChar](repeating: 0, count: maxPathLength)
        }

        func resolveCachedPath(pid: pid_t, identity: ProcessIdentity) -> String? {
            if let cached = pathCache[identity] {
                return cached.exePath
            }
            let len = pathBuffer.withUnsafeMutableBytes { buf in
                proc_pidpath(pid, buf.baseAddress, UInt32(buf.count))
            }
            if len > 0 {
                pathBuffer[min(Int(len), pathBuffer.count - 1)] = 0
                let resolved = String(cString: pathBuffer)
                pathCache[identity] = CachedProcessPath(
                    exePath: resolved,
                    outermostAppPath: ProcessAggregator.outermostAppBundlePath(forExecutablePath: resolved)
                )
                return resolved
            } else {
                pathCache[identity] = CachedProcessPath(exePath: nil, outermostAppPath: nil)
                return nil
            }
        }

        for index in 0..<count {
            let pid = pids[index]
            guard pid > 0 else { continue }
            var rusage = rusage_info_v4()
            let rusageResult = withUnsafeMutablePointer(to: &rusage) { pointer -> Int32 in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            guard rusageResult == 0 else { continue }

            let memoryBytes = rusage.ri_phys_footprint
            if mode == .memoryOnly {
                guard memoryBytes >= 262_144 else { continue }
                let identity = ProcessIdentity(pid: pid, startAbstime: rusage.ri_proc_start_abstime)
                liveIdentities.insert(identity)
                candidates.append(PendingProcessSample(
                    pid: pid,
                    identity: identity,
                    cpuPercent: 0,
                    memoryBytes: memoryBytes
                ))
                continue
            }

            let identity = ProcessIdentity(pid: pid, startAbstime: rusage.ri_proc_start_abstime)
            liveIdentities.insert(identity)

            let rawTicks = rusage.ri_user_time &+ rusage.ri_system_time
            var cpuPercent: Double = 0
            if canComputeCPU, let elapsed, let prior = previousProcessSamples[identity], rawTicks >= prior.cpuTicks {
                let deltaTicks = Double(rawTicks - prior.cpuTicks)
                let deltaSeconds = (deltaTicks * Double(timebaseNumer) / Double(timebaseDenom)) / 1_000_000_000.0
                cpuPercent = max(0, (deltaSeconds / elapsed) * 100.0)
            }
            nextSamples[identity] = PreviousProcessSample(cpuTicks: rawTicks, memoryBytes: memoryBytes)

            if canComputeCPU {
                candidates.append(PendingProcessSample(
                    pid: pid,
                    identity: identity,
                    cpuPercent: cpuPercent,
                    memoryBytes: memoryBytes
                ))
            }
        }

        var rawList: [ProcessAggregator.RawProcessSample] = []
        if mode == .memoryOnly {
            let sorted = candidates.sorted { $0.memoryBytes > $1.memoryBytes }
            let selected = Self.selectMemoryProcessCandidates(sorted)
            rawList.reserveCapacity(selected.count)
            for item in selected {
                let exePath = runningApps[item.pid]?.bundlePath != nil
                    ? nil
                    : resolveCachedPath(pid: item.pid, identity: item.identity)
                rawList.append(ProcessAggregator.RawProcessSample(
                    pid: item.pid,
                    executablePath: exePath,
                    cpuPercent: 0,
                    memoryBytes: item.memoryBytes
                ))
            }
        } else if canComputeCPU {
            let active = candidates.filter { $0.cpuPercent >= 0.01 }
            let fallback = candidates
                .filter { $0.cpuPercent < 0.01 }
                .sorted { $0.memoryBytes > $1.memoryBytes }
                .prefix(32)
            let selected = active + fallback
            rawList.reserveCapacity(selected.count)
            for item in selected {
                let exePath = runningApps[item.pid]?.bundlePath != nil
                    ? nil
                    : resolveCachedPath(pid: item.pid, identity: item.identity)
                rawList.append(ProcessAggregator.RawProcessSample(
                    pid: item.pid,
                    executablePath: exePath,
                    cpuPercent: item.cpuPercent,
                    memoryBytes: item.memoryBytes
                ))
            }
        }

        if pathCache.count > 512 {
            pathCache = pathCache.filter { liveIdentities.contains($0.key) }
            if pathCache.count > 512 {
                pathCache = Dictionary(uniqueKeysWithValues: Array(pathCache.prefix(512)))
            }
        }
        if mode == .cpuOnly {
            previousProcessSamples = nextSamples
            previousProcessSampleUptime = nowUptime
        } else {
            previousProcessSamples.removeAll()
            previousProcessSampleUptime = nil
        }

        guard !rawList.isEmpty else {
            return ([], [], mode == .cpuOnly && !canComputeCPU)
        }
        let aggregated = ProcessAggregator.aggregate(
            samples: rawList,
            runningApps: runningApps,
            currentPID: ProcessInfo.processInfo.processIdentifier,
            logicalCPUCount: logicalCPUCount,
            limit: ProcessAggregator.defaultLimit,
            mode: mode
        )
        return (aggregated.topCPU, aggregated.topMemory, mode == .cpuOnly && !canComputeCPU)
    }
}
