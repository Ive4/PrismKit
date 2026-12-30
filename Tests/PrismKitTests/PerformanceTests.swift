// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import IOSurface
import Testing
@testable import PrismKit

@Suite("性能监控")
struct PerformanceTests {
    @Test func cpuUsesIntervalInsteadOfLifetime() throws {
        let previous = CPUCounters(user: 500, system: 200, idle: 1000, nice: 10)
        let current = CPUCounters(user: 510, system: 205, idle: 1060, nice: 15)
        #expect(try #require(current.usage(since: previous)) == 25)
        #expect(previous.usage(since: previous) == nil)
    }

    @Test func cpuCounterWrap() throws {
        let previous = CPUCounters(user: .max - 4, system: 0, idle: 0, nice: 0)
        let current = CPUCounters(user: 5, system: 0, idle: 30, nice: 0)
        #expect(try #require(current.usage(since: previous)) == 25)
    }

    @Test func memoryExcludesReclaimableCache() throws {
        let usage = try #require(MemoryUsage.calculate(total: 1000, pageSize: 10, active: 20, inactive: 15,
                                                       speculative: 5, wired: 10, compressed: 5, purgeable: 4, external: 6))
        #expect(usage.used == 450)
        #expect(usage.percent == 45)
        #expect(MemoryUsage.calculate(total: 0, pageSize: 10, active: 0, inactive: 0,
                                     speculative: 0, wired: 0, compressed: 0, purgeable: 0, external: 0) == nil)
    }

    @Test func memoryHandlesInconsistentCountersWithoutOverflow() throws {
        let over = try #require(MemoryUsage.calculate(total: 1000, pageSize: 16384, active: .max, inactive: .max,
                                                      speculative: .max, wired: .max, compressed: .max, purgeable: 0, external: 0))
        let under = try #require(MemoryUsage.calculate(total: 1000, pageSize: 16384, active: 0, inactive: 0,
                                                       speculative: 0, wired: 0, compressed: 0, purgeable: .max, external: .max))
        #expect(over.percent == 100)
        #expect(under.percent == 0)
    }

    @Test func gpuDistinguishesIdleFromUnavailable() {
        #expect(SystemMetricsSampler.gpuUsage(["Device Utilization %": 0]) == 0)
        #expect(SystemMetricsSampler.gpuUsage([:]) == nil)
        #expect(SystemMetricsSampler.gpuUsage(["Renderer Utilization %": 10]) == nil)
        #expect(SystemMetricsSampler.gpuUsage(["Device Utilization %": -1, "GPU Activity(%)": 23]) == 23)
        #expect(SystemMetricsSampler.gpuUsage(["Device Utilization %": Double.nan]) == nil)
        #expect(SystemMetricsSampler.gpuUsage(["GPU Activity(%)": 101]) == nil)
    }

    @Test func cpuBaselineIsPendingRatherThanUnavailable() {
        let snapshot = PerformanceSnapshot(sampledAt: Date(), cpuPending: true)
        #expect(snapshot.text(.cpu) == L("正在读取…"))
        #expect(snapshot.text(.cpu, compact: true) == "—")
        #expect(snapshot.text(.gpu) == L("暂不可用"))
    }

    @Test func smcABIMatchesKernelProtocol() {
        #expect(MemoryLayout<SMCReadPacket>.stride == 80)
        #expect(MemoryLayout<SMCReadPacket>.offset(of: \.info) == 28)
        #expect(MemoryLayout<SMCReadPacket>.offset(of: \.command) == 42)
        #expect(MemoryLayout<SMCReadPacket>.offset(of: \.bytes) == 48)
    }

    @Test func smcDecodesBothTemperatureFormats() {
        #expect(ChipTemperatureReader.decode(type: ChipTemperatureReader.code("sp78"), bytes: [42, 128]) == 42.5)
        let bits = Float(54.25).bitPattern
        let bytes = (0..<4).map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) }
        #expect(ChipTemperatureReader.decode(type: ChipTemperatureReader.code("flt "), bytes: bytes) == 54.25)
    }

    @Test func fanRPMUsesTheSMCEncodingAndPreservesZero() {
        func rpm(_ type: String, _ bytes: [UInt8]) -> Int? {
            bytes.withUnsafeBytes { ChipTemperatureReader.decodeFanRPM(type: ChipTemperatureReader.code(type), bytes: $0) }
        }
        #expect(rpm("fpe2", [0x13, 0x88]) == 1250)
        #expect(rpm("fpe2", [0, 0]) == 0)
        let bits = Float(1002.4).bitPattern
        #expect(rpm("flt ", (0..<4).map { UInt8(truncatingIfNeeded: bits >> (8 * $0)) }) == 1002)
        #expect(rpm("flt ", [0, 0, 192, 127]) == nil)
        #expect(rpm("fpe2", [0]) == nil)
        #expect(rpm("sp78", [0, 0]) == nil)
    }

    @Test @MainActor func dashboardSamplesOnlyWhileRequestedWhenBarMetricsAreOff() async throws {
        var config = PerformanceConfig()
        config.cpu = false
        config.memory = false
        let monitor = PerformanceMonitor()
        defer { monitor.stop() }
        monitor.apply(config)
        #expect(monitor.snapshot.sampledAt == nil)
        monitor.setMenuVisible(true)
        let deadline = ContinuousClock.now + .seconds(3)
        while !monitor.snapshot.sampledForMenu, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(monitor.snapshot.sampledForMenu)
        monitor.setMenuVisible(false)
        #expect(monitor.snapshot.sampledAt == nil)
        config.enabled = false
        monitor.apply(config)
        monitor.setMenuVisible(true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(monitor.snapshot.sampledAt == nil)
    }

    @Test func smcRejectsInvalidTemperatures() {
        let type = ChipTemperatureReader.code("sp78")
        #expect(ChipTemperatureReader.decode(type: type, bytes: [0, 0]) == nil)
        #expect(ChipTemperatureReader.decode(type: type, bytes: [255, 0]) == nil)
        #expect(ChipTemperatureReader.decode(type: type, bytes: [42]) == nil)
        #expect(ChipTemperatureReader.decode(type: ChipTemperatureReader.code("flt "), bytes: [0, 0, 192, 127]) == nil)
        #expect(ChipTemperatureReader.decode(type: ChipTemperatureReader.code("ui16"), bytes: [42, 0]) == nil)
        #expect(ChipTemperatureReader.sensorKeys.allSatisfy { $0.utf8.count == 4 })
        #expect(Set(ChipTemperatureReader.sensorKeys).count == ChipTemperatureReader.sensorKeys.count)
        #expect(!ChipTemperatureReader.sensorKeys.contains("TB0T")) // 不以电池温度冒充芯片温度
        for expectedKey in ["TCMz", "TCMb", "Tp1x", "Tp2X", "Tpx9", "Te04", "Tex0", "TfC0", "Tg1l"] {
            #expect(ChipTemperatureReader.sensorKeys.contains(expectedKey))
        }
        #expect(ChipTemperatureReader.minValidChipCelsius == 10.0)
    }

    private static func allMetricsConfig(
        style: PerformanceMenuBarStyle = .text,
        combineProcessors: Bool = true,
        network: Bool = false,
        hideBrandIcon: Bool = false
    ) -> PerformanceConfig {
        var config = PerformanceConfig()
        config.cpu = true
        config.gpu = true
        config.memory = true
        config.temperature = true
        config.network = network
        config.menuBarStyle = style
        config.combineProcessors = combineProcessors
        config.hideBrandIcon = hideBrandIcon
        return config
    }

    @Test func olderConfigAndPartialPreferencesSurvive() throws {
        let old = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"keyboard":{"enabled":false}}"#.utf8))
        #expect(old.keyboard == KeyboardConfig())
        #expect(old.general == GeneralConfig())
        #expect(old.performance == PerformanceConfig())
        #expect(old.performance.metrics == [.cpu, .memory])
        #expect(!old.performance.network)
        #expect(old.performance.hideBrandIcon)
        #expect(old.performance.order == PerformanceMetric.allCases)
        #expect(old.performance.refreshInterval == .fiveSeconds)
        // 老版本已显式保存四项全开的配置文件时，升级后保留原选择，同时刷新间隔落到默认省电档位。
        let legacyAllOn = try JSONDecoder().decode(
            AppConfig.self,
            from: Data(#"{"performance":{"cpu":true,"gpu":true,"memory":true,"temperature":true}}"#.utf8)
        )
        #expect(legacyAllOn.performance.metrics == [.cpu, .gpu, .memory, .temperature])
        #expect(legacyAllOn.performance.refreshInterval == .fiveSeconds)
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"performance":{"gpu":false,"temperature":false}}"#.utf8))
        #expect(config.performance.metrics == [.cpu, .memory])
        #expect(config.performance.menuBarStyle == .text)
        var updated = config
        updated.performance.network = true
        updated.performance.hideBrandIcon = true
        updated.performance.order = [.network, .memory, .cpu, .temperature, .gpu]
        updated.performance.menuBarStyle = .trend
        updated.performance.combineProcessors = false
        updated.performance.refreshInterval = .tenSeconds
        #expect(try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(updated)) == updated)
        let future = try JSONDecoder().decode(
            PerformanceConfig.self,
            from: Data(#"{"menuBarStyle":"unknown","refreshInterval":999,"cpu":false,"hideBrandIcon":false,"order":["network","unknownMetric","cpu"]}"#.utf8)
        )
        #expect(future.menuBarStyle == .text)
        #expect(future.refreshInterval == .fiveSeconds)
        #expect(!future.cpu)
        #expect(!future.network)
        #expect(future.hideBrandIcon)
        #expect(future.order == [.network, .cpu, .gpu, .memory, .temperature])
    }

    @Test func disablingEveryMetricStopsSampling() {
        var config = PerformanceConfig()
        config.enabled = false
        #expect(!config.isActive)
        config.enabled = true
        config.cpu = false
        config.gpu = false
        config.memory = false
        config.temperature = false
        config.network = false
        #expect(!config.isActive)
        config.network = true
        #expect(config.isActive)
    }

    @Test func historyKeepsTheLatestTenSamplesAndMissingReadings() {
        var history = PerformanceHistory()
        for index in 0..<15 {
            history.append(PerformanceSnapshot(cpu: Double(index), gpu: index == 10 ? nil : Double(index)))
        }
        #expect(history.values(for: .cpu) == (5..<15).map { Double($0) as Double? })
        #expect(history.values(for: .gpu) == (5..<15).map { $0 == 10 ? nil : Double($0) })
    }

    @Test @MainActor func barKeepsWidthWhenValuesChange() {
        let loaded = PerformanceSnapshot(cpu: 100, gpu: 0, memory: MemoryUsage(used: 100, total: 100), temperature: 110)
        let variants: [(PerformanceMenuBarStyle, Bool, CGFloat)] = [
            (.text, true, 141), (.icons, true, 74), (.icons, false, 93), (.trend, true, 151), (.trend, false, 163),
        ]
        for (style, combined, width) in variants {
            let config = Self.allMetricsConfig(style: style, combineProcessors: combined)
            let pending = PerformanceMenuBarImage.make(snapshot: PerformanceSnapshot(), configuration: config, needsAttention: false)
            let full = PerformanceMenuBarImage.make(snapshot: loaded, configuration: config, needsAttention: true)
            #expect(pending.size == NSSize(width: width, height: 22))
            #expect(pending.size == full.size)
            #expect(full.isTemplate)
        }
        let loadedWithNetwork = PerformanceSnapshot(
            cpu: 100, gpu: 0, memory: MemoryUsage(used: 100, total: 100), temperature: 110,
            network: NetworkUsage(downloadBytesPerSecond: 104_857_600, uploadBytesPerSecond: 52_428_800)
        )
        let networkVariants: [(PerformanceMenuBarStyle, Bool, Bool, CGFloat)] = [
            (.text, true, false, 183), (.text, true, true, 164),
            (.icons, true, false, 93), (.icons, true, true, 74),
            (.icons, false, false, 112), (.icons, false, true, 93),
            (.trend, true, false, 218), (.trend, true, true, 199),
            (.trend, false, false, 230), (.trend, false, true, 211),
        ]
        for (style, combined, hideBrand, width) in networkVariants {
            let config = Self.allMetricsConfig(
                style: style, combineProcessors: combined, network: true, hideBrandIcon: hideBrand
            )
            let pending = PerformanceMenuBarImage.make(snapshot: PerformanceSnapshot(), configuration: config, needsAttention: false)
            let full = PerformanceMenuBarImage.make(snapshot: loadedWithNetwork, configuration: config, needsAttention: true)
            #expect(PerformanceMenuBarImage.width(for: config) == width)
            #expect(pending.size == NSSize(width: width, height: 22))
            #expect(pending.size == full.size)
            #expect(full.isTemplate)
        }
        // 默认只开 CPU + 内存且隐藏品牌图标时宽度更紧凑（29 + 1 + 29 = 59）。
        #expect(PerformanceMenuBarImage.width(for: PerformanceConfig()) == 59)
        #expect(loaded.text(.gpu, compact: true) == "0%")
        #expect(PerformanceSnapshot().text(.gpu, compact: true) == "—")
    }

    @Test @MainActor func disablingEitherProcessorLeavesTheOtherAsAnIndividualMetric() {
        let snapshot = PerformanceSnapshot(cpu: 17, gpu: 28)
        for style in [PerformanceMenuBarStyle.icons, .trend] {
            for cpuEnabled in [true, false] {
                var config = PerformanceConfig()
                config.menuBarStyle = style
                config.cpu = cpuEnabled
                config.gpu = !cpuEnabled
                #expect(!config.canCombineProcessors)
                let combined = PerformanceMenuBarImage.make(snapshot: snapshot, configuration: config, needsAttention: false)
                config.combineProcessors = false
                let separate = PerformanceMenuBarImage.make(snapshot: snapshot, configuration: config, needsAttention: false)
                #expect(combined.size == separate.size)
            }
        }
    }

    @Test func smcDecodesRawBufferWithoutAllocation() {
        let sp78: [UInt8] = [55, 64]
        let decodedSP78 = sp78.withUnsafeBytes {
            ChipTemperatureReader.decode(type: ChipTemperatureReader.code("sp78"), bytes: $0)
        }
        #expect(decodedSP78 == 55.25)
        var flt = Float(68.5).bitPattern.littleEndian
        let decodedFlt = withUnsafeBytes(of: &flt) {
            ChipTemperatureReader.decode(type: ChipTemperatureReader.code("flt "), bytes: $0)
        }
        #expect(decodedFlt == 68.5)
    }

    @Test @MainActor func menuBarImageRasterizesAcrossAllStyles() throws {
        var history = PerformanceHistory()
        for step in 1...6 {
            history.append(PerformanceSnapshot(
                cpu: Double(step * 12),
                gpu: Double(step * 8),
                memory: MemoryUsage(used: Double(step) * 2_000_000_000, total: 16_000_000_000),
                temperature: 45 + Double(step * 3),
                network: NetworkUsage(downloadBytesPerSecond: Double(step) * 512_000, uploadBytesPerSecond: Double(step) * 128_000)
            ))
        }
        let latest = PerformanceSnapshot(
            cpu: 72, gpu: 48,
            memory: MemoryUsage(used: 12_000_000_000, total: 16_000_000_000),
            temperature: 63,
            network: NetworkUsage(downloadBytesPerSecond: 3_145_728, uploadBytesPerSecond: 640_000)
        )
        for style in [PerformanceMenuBarStyle.text, .icons, .trend] {
            for combined in [true, false] {
                for hideBrand in [false, true] {
                    let config = Self.allMetricsConfig(
                        style: style, combineProcessors: combined, network: true, hideBrandIcon: hideBrand
                    )
                    let image = PerformanceMenuBarImage.make(
                        snapshot: latest, history: history, configuration: config, needsAttention: !combined
                    )
                    let w = Int(image.size.width * 2)
                    let h = Int(image.size.height * 2)
                    let rep = try #require(NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                    ))
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                    image.draw(in: NSRect(origin: .zero, size: NSSize(width: w, height: h)))
                    NSGraphicsContext.restoreGraphicsState()
                    // 确认实际绘制出了非空模板像素
                    let data = try #require(rep.bitmapData)
                    let count = rep.bytesPerRow * h
                    let hasInk = UnsafeBufferPointer(start: data, count: count).contains(where: { $0 != 0 })
                    #expect(hasInk)
                }
            }
        }
    }

    @Test func smcHotKeySelectionCoversEachFamilyAndCapsCount() {
        let readings: [(key: String, value: Double)] = [
            ("Tp00", 68.4), ("Tp04", 63.7), ("Tp0C", 69.9), ("Tp0G", 63.8),
            ("Tg0U", 47.0), ("Tg0X", 47.3), ("Tg1Y", 47.6), ("Tg0a", 47.6),
            ("Tf04", 50.4), ("Tf14", 55.5), ("Tf19", 55.5),
        ]
        let selected = ChipTemperatureReader.selectHotKeys(from: readings, perFamily: 2)
        #expect(selected == ["Tp0C", "Tp00", "Tg1Y", "Tg0a", "Tf14", "Tf19"])
        #expect(ChipTemperatureReader.selectHotKeys(from: [], perFamily: 2).isEmpty)
    }

    @Test @MainActor func visualKeySkipsRedrawWhenRenderedPixelsMatch() {
        let textConfig = Self.allMetricsConfig(style: .text)
        var textConfigSlow = textConfig
        textConfigSlow.refreshInterval = .tenSeconds
        let first = PerformanceSnapshot(
            cpu: 12.1, gpu: 3.2,
            memory: MemoryUsage(used: 50, total: 100),
            temperature: 48.1,
            sampledAt: Date(timeIntervalSince1970: 100)
        )
        let second = PerformanceSnapshot(
            cpu: 12.4, gpu: 3.1,
            memory: MemoryUsage(used: 50, total: 100),
            temperature: 48.4,
            sampledAt: Date(timeIntervalSince1970: 102)
        )
        let changed = PerformanceSnapshot(
            cpu: 14.0, gpu: 3.1,
            memory: MemoryUsage(used: 50, total: 100),
            temperature: 48.4,
            sampledAt: Date(timeIntervalSince1970: 104)
        )
        #expect(PerformanceMenuBarImage.visualKey(snapshot: first, configuration: textConfig, needsAttention: false, scale: 2)
                == PerformanceMenuBarImage.visualKey(snapshot: second, configuration: textConfig, needsAttention: false, scale: 2))
        // 仅切换刷新间隔不改变菜单栏视觉输出，VisualKey 保持一致。
        #expect(PerformanceMenuBarImage.visualKey(snapshot: first, configuration: textConfig, needsAttention: false, scale: 2)
                == PerformanceMenuBarImage.visualKey(snapshot: first, configuration: textConfigSlow, needsAttention: false, scale: 2))
        #expect(PerformanceMenuBarImage.visualKey(snapshot: first, configuration: textConfig, needsAttention: false, scale: 2)
                != PerformanceMenuBarImage.visualKey(snapshot: changed, configuration: textConfig, needsAttention: false, scale: 2))

        let iconConfig = Self.allMetricsConfig(style: .icons)
        let iconA = PerformanceSnapshot(cpu: 12.0, gpu: 10.0, memory: MemoryUsage(used: 50, total: 100), temperature: 48.0)
        let iconB = PerformanceSnapshot(cpu: 13.0, gpu: 10.0, memory: MemoryUsage(used: 50, total: 100), temperature: 48.0)
        let iconJump = PerformanceSnapshot(cpu: 35.0, gpu: 10.0, memory: MemoryUsage(used: 50, total: 100), temperature: 48.0)
        #expect(PerformanceMenuBarImage.visualKey(snapshot: iconA, configuration: iconConfig, needsAttention: false, scale: 2)
                == PerformanceMenuBarImage.visualKey(snapshot: iconB, configuration: iconConfig, needsAttention: false, scale: 2))
        #expect(PerformanceMenuBarImage.visualKey(snapshot: iconA, configuration: iconConfig, needsAttention: false, scale: 2)
                != PerformanceMenuBarImage.visualKey(snapshot: iconJump, configuration: iconConfig, needsAttention: false, scale: 2))
        #expect(PerformanceMenuBarImage.width(for: iconConfig) == 74)
        #expect(PerformanceMenuBarImage.width(for: textConfig) == 141)
    }

    @Test func networkCountersCalculateDeltasAndHandleResetsAndHotplug() throws {
        let prev = NetworkCounters(
            interfaces: [
                "en0": NetworkInterfaceCounters(received: 1_000, sent: 500),
                "en1": NetworkInterfaceCounters(received: 2_000, sent: 1_000),
                "en2": NetworkInterfaceCounters(received: 9_000, sent: 9_000), // 下线不溢出
            ],
            uptime: 100.0
        )
        let curr = NetworkCounters(
            interfaces: [
                "en0": NetworkInterfaceCounters(received: 3_000, sent: 1_500),
                "en1": NetworkInterfaceCounters(received: 1_000, sent: 2_000), // received 计数重置，仅取 sent 差值
                "pdp_ip0": NetworkInterfaceCounters(received: 50_000, sent: 50_000), // 新上线接口首轮不计入
            ],
            uptime: 102.0
        )
        let usage = try #require(curr.rate(since: prev))
        #expect(usage.downloadBytesPerSecond == 1_000)
        #expect(usage.uploadBytesPerSecond == 1_000)

        let tooFast = NetworkCounters(interfaces: curr.interfaces, uptime: 100.01)
        #expect(tooFast.rate(since: prev) == nil)
        #expect(prev.rate(since: prev) == nil)
    }

    @Test func networkInterfaceFilterCoversPhysicalOnly() {
        #expect(SystemMetricsSampler.isCountedNetworkInterface("en0"))
        #expect(SystemMetricsSampler.isCountedNetworkInterface("en12"))
        #expect(SystemMetricsSampler.isCountedNetworkInterface("pdp_ip0"))
        for excluded in ["lo0", "utun0", "utun4", "awdl0", "llw0", "bridge0", "anpi0", "ap1", "gif0", "stf0", "nan0"] {
            #expect(!SystemMetricsSampler.isCountedNetworkInterface(excluded))
        }
    }

    @Test func networkFormattingAndGaugeAndPending() {
        #expect(NetworkUsage.formatCompact(0) == "0B/s")
        #expect(NetworkUsage.formatCompact(-5) == "0B/s")
        #expect(NetworkUsage.formatCompact(.nan) == "0B/s")
        #expect(NetworkUsage.formatCompact(512) == "512B/s")
        #expect(NetworkUsage.formatCompact(999) == "999B/s")
        #expect(NetworkUsage.formatCompact(1_000) == "1.0K/s")
        #expect(NetworkUsage.formatCompact(1_024) == "1.0K/s")
        #expect(NetworkUsage.formatCompact(9.9 * 1024) == "9.9K/s")
        #expect(NetworkUsage.formatCompact(9.96 * 1024) == "10K/s")
        #expect(NetworkUsage.formatCompact(999 * 1024) == "999K/s")
        #expect(NetworkUsage.formatCompact(1_024 * 1024) == "1.0M/s")
        #expect(NetworkUsage.formatCompact(1_024 * 1_024 * 1_024) == "1.0G/s")
        let boundarySamples: [Double] = [0, 512, 999, 1_000, 1_024, 10_200, 999 * 1024, 1_048_576, 999 * 1_048_576, 1_073_741_824]
        for value in boundarySamples {
            let text = NetworkUsage.formatCompact(value)
            #expect(text.count <= 6)
            #expect(text != "1000B/s")
            #expect(text != "10.0K/s")
        }

        #expect(NetworkUsage.formatFull(0) == "0 B/s")
        #expect(NetworkUsage.formatFull(512) == "512 B/s")
        #expect(NetworkUsage.formatFull(1_024) == "1.0 KB/s")
        #expect(NetworkUsage.formatFull(1_048_576) == "1.0 MB/s")
        #expect(NetworkUsage.formatFull(1_073_741_824) == "1.00 GB/s")

        #expect(NetworkUsage.gaugePercent(0) == 0)
        #expect(NetworkUsage.gaugePercent(100) == 0)
        #expect(NetworkUsage.gaugePercent(128) > 0)
        #expect(NetworkUsage.gaugePercent(1_000_000) > NetworkUsage.gaugePercent(10_000))
        #expect(NetworkUsage.gaugePercent(100_000_000) == 100)

        let pending = PerformanceSnapshot(sampledAt: Date(), networkPending: true)
        #expect(pending.text(.network) == L("正在读取…"))
        #expect(pending.text(.network, compact: true) == "—")
    }

    @Test @MainActor func hideBrandIconFallsBackWhenNoMetricsAreActive() {
        var active = PerformanceConfig()
        active.hideBrandIcon = true
        #expect(PerformanceMenuBarImage.width(for: active) == 59)
        let activeImage = PerformanceMenuBarImage.make(snapshot: PerformanceSnapshot(cpu: 10), configuration: active, needsAttention: false)
        #expect(activeImage.size == NSSize(width: 59, height: 22))

        var visibleBrand = active
        visibleBrand.hideBrandIcon = false
        #expect(PerformanceMenuBarImage.visualKey(snapshot: PerformanceSnapshot(cpu: 10), configuration: active, needsAttention: false, scale: 2)
                != PerformanceMenuBarImage.visualKey(snapshot: PerformanceSnapshot(cpu: 10), configuration: visibleBrand, needsAttention: false, scale: 2))

        var noMetrics = active
        noMetrics.cpu = false
        noMetrics.memory = false
        #expect(PerformanceMenuBarImage.width(for: noMetrics) == 18)
        let fallback = PerformanceMenuBarImage.make(snapshot: PerformanceSnapshot(), configuration: noMetrics, needsAttention: false)
        #expect(fallback.size == NSSize(width: 18, height: 18))
    }

    @Test func statusItemLengthEliminatesCapsulePadding() {
        #expect(StatusMenu.statusItemLength(for: 89, active: true) == 89)
        #expect(StatusMenu.statusItemLength(for: 68.2, active: true) == 69)
        #expect(StatusMenu.statusItemLength(for: 89, active: false) == NSStatusItem.squareLength)
    }

    @Test @MainActor func metricOrderUpdatesMetricsVisualKeyAndRenderingAcrossStyles() throws {
        var config = Self.allMetricsConfig(style: .trend, combineProcessors: false, network: true)
        let defaultSnapshot = PerformanceSnapshot(
            cpu: 35, gpu: 20,
            memory: MemoryUsage(used: 8_000_000_000, total: 16_000_000_000),
            temperature: 52,
            network: NetworkUsage(downloadBytesPerSecond: 2_000_000, uploadBytesPerSecond: 400_000)
        )
        let defaultKey = PerformanceMenuBarImage.visualKey(snapshot: defaultSnapshot, configuration: config, needsAttention: false, scale: 2)

        #expect(PerformanceConfig.normalizedOrder([.network, .cpu, .network]) == [.network, .cpu, .gpu, .memory, .temperature])

        config.moveMetric(.network, offset: -1)
        #expect(config.order == [.cpu, .gpu, .memory, .network, .temperature])
        config.moveMetrics(from: IndexSet(integer: 3), to: 0)
        #expect(config.order == [.network, .cpu, .gpu, .memory, .temperature])
        #expect(config.metrics == [.network, .cpu, .gpu, .memory, .temperature])

        for style in [PerformanceMenuBarStyle.text, .icons, .trend] {
            config.menuBarStyle = style
            config.combineProcessors = (style != .text)
            let reorderedKey = PerformanceMenuBarImage.visualKey(snapshot: defaultSnapshot, configuration: config, needsAttention: false, scale: 2)
            let image = PerformanceMenuBarImage.make(snapshot: defaultSnapshot, configuration: config, needsAttention: false)
            #expect(image.size.width == PerformanceMenuBarImage.width(for: config))
            #expect(image.size.height == 22)
            if style == .trend {
                #expect(reorderedKey != defaultKey)
            }
        }
    }

    @Test @MainActor func lowPowerModeAndBackgroundPermissionPollingThrottleWakeups() {
        let fastNormal = PerformanceMonitor.samplingCadence(for: .twoSeconds, lowPowerMode: false)
        let fastLowPower = PerformanceMonitor.samplingCadence(for: .twoSeconds, lowPowerMode: true)
        #expect(fastNormal.interval == .seconds(2) && fastNormal.temperatureInterval == 6)
        #expect(fastLowPower.interval == .seconds(5) && fastLowPower.temperatureInterval == 10)

        let defaultNormal = PerformanceMonitor.samplingCadence(lowPowerMode: false)
        let defaultLowPower = PerformanceMonitor.samplingCadence(lowPowerMode: true)
        #expect(defaultNormal.interval == .seconds(5) && defaultNormal.temperatureInterval == 10)
        #expect(defaultLowPower.interval == .seconds(10) && defaultLowPower.temperatureInterval == 20)

        let slowNormal = PerformanceMonitor.samplingCadence(for: .tenSeconds, lowPowerMode: false)
        let slowLowPower = PerformanceMonitor.samplingCadence(for: .tenSeconds, lowPowerMode: true)
        #expect(slowNormal.interval == .seconds(10) && slowNormal.temperatureInterval == 20)
        #expect(slowLowPower.interval == .seconds(15) && slowLowPower.temperatureInterval == 30)

        let normalClip = ClipboardWatcher.pollCadence(lowPowerMode: false)
        let lowPowerClip = ClipboardWatcher.pollCadence(lowPowerMode: true)
        #expect(normalClip.interval >= 1.5 && normalClip.tolerance >= 0.5)
        #expect(lowPowerClip.interval > normalClip.interval)

        let steadyBeacon = SyncDiscovery.beaconCadence(highFrequency: false)
        let pairingBeacon = SyncDiscovery.beaconCadence(highFrequency: true)
        #expect(steadyBeacon.interval == .seconds(15))
        #expect(pairingBeacon.interval == .seconds(5))

        // 剪贴板未授权但设置窗口关闭时，不能陷入永久 1 秒轮询。
        #expect(AppDelegate.permissionPollingInterval(
            allGood: true, clipboardNeedsPermission: true, settingsVisible: false,
            guideActive: false, selfTest: false, uptimeSinceLaunch: 600
        ) == 60)
        #expect(AppDelegate.permissionPollingInterval(
            allGood: true, clipboardNeedsPermission: true, settingsVisible: true,
            guideActive: false, selfTest: false, uptimeSinceLaunch: 600
        ) == 1)
        #expect(AppDelegate.permissionPollingInterval(
            allGood: false, clipboardNeedsPermission: false, settingsVisible: false,
            guideActive: false, selfTest: false, uptimeSinceLaunch: 600
        ) == 15)
        #expect(AppDelegate.permissionPollingInterval(
            allGood: false, clipboardNeedsPermission: false, settingsVisible: false,
            guideActive: true, selfTest: false, uptimeSinceLaunch: 600
        ) == 1)
        #expect(AppDelegate.permissionPollingInterval(
            allGood: true, clipboardNeedsPermission: false, settingsVisible: false,
            guideActive: false, selfTest: false, uptimeSinceLaunch: 600
        ) == 300)
    }

    @Test func ifmibNetworkSamplingEstablishesBaselineAndCleansUpState() throws {
        let sampler = SystemMetricsSampler()
        let first = sampler.sample(metrics: [.network])
        #expect(first.sampledAt != nil)
        #expect(first.networkPending)
        #expect(first.network == nil)

        Thread.sleep(forTimeInterval: 0.08)
        let second = sampler.sample(metrics: [.network])
        #expect(!second.networkPending)
        let usage = try #require(second.network)
        #expect(usage.downloadBytesPerSecond >= 0)
        #expect(usage.uploadBytesPerSecond >= 0)

        // 关闭网络监控再重新开启，应重建基线与索引缓存。
        _ = sampler.sample(metrics: [.cpu])
        let reset = sampler.sample(metrics: [.network])
        #expect(reset.networkPending)
        #expect(reset.network == nil)
    }

    @Test @MainActor func menuBarImageMakeCGImageAndRendererSupportAllTintsAndSizeChanges() throws {
        PerformanceMenuBarImage.prepareForBackgroundRendering()
        let renderer = PerformanceMenuBarRenderer()
        let snapshot = PerformanceSnapshot(
            cpu: 42, gpu: 18,
            memory: MemoryUsage(used: 8_000_000_000, total: 16_000_000_000),
            temperature: 56,
            network: NetworkUsage(downloadBytesPerSecond: 1_500_000, uploadBytesPerSecond: 250_000)
        )
        var history = PerformanceHistory()
        history.append(snapshot)
        let brandCG = BrandMark.menuBarCGImage(needsAttention: true)

        for tint in [PerformanceMenuBarImage.Tint.template, .darkMenuBar, .lightMenuBar] {
            for style in [PerformanceMenuBarStyle.text, .icons, .trend] {
                for hideBrand in [false, true] {
                    let config = Self.allMetricsConfig(style: style, combineProcessors: true, network: true, hideBrandIcon: hideBrand)
                    let rendered = try #require(PerformanceMenuBarImage.makeCGImage(
                        snapshot: snapshot,
                        history: history,
                        configuration: config,
                        needsAttention: true,
                        tint: tint,
                        scale: 2,
                        brandCG: brandCG,
                        renderer: renderer
                    ))
                    let expectedWidth = PerformanceMenuBarImage.width(for: config)
                    #expect(rendered.size == NSSize(width: expectedWidth, height: 22))
                    #expect(rendered.image.width == Int((expectedWidth * 2).rounded()))
                    #expect(rendered.image.height == 44)

                    let data = try #require(rendered.image.dataProvider?.data as Data?)
                    if tint == .template {
                        #expect(rendered.image.bitsPerPixel == 8)
                        #expect(data.contains(where: { $0 != 0 }))
                    } else {
                        #expect(rendered.image.bitsPerPixel == 32)
                        var hasNonZeroAlpha = false
                        var sawWhite = false
                        for offset in stride(from: 0, to: data.count - 3, by: 4) {
                            let b = data[offset], g = data[offset + 1], r = data[offset + 2], a = data[offset + 3]
                            if a > 0 {
                                hasNonZeroAlpha = true
                                if r > 128 && g > 128 && b > 128 { sawWhite = true }
                            }
                        }
                        #expect(hasNonZeroAlpha)
                        #expect(sawWhite == (tint == .darkMenuBar))
                    }
                }
            }
        }

        var empty = PerformanceConfig()
        empty.cpu = false
        empty.memory = false
        let fallback = try #require(PerformanceMenuBarImage.makeCGImage(
            snapshot: snapshot, configuration: empty, needsAttention: false,
            tint: .darkMenuBar, scale: 2, brandCG: brandCG, renderer: renderer
        ))
        #expect(fallback.size == NSSize(width: 18, height: 18))
        #expect(PerformanceMenuBarImage.makeCGImage(
            snapshot: snapshot, configuration: empty, needsAttention: false,
            tint: .darkMenuBar, scale: 2, brandCG: nil, renderer: renderer
        ) == nil)
    }

    @Test @MainActor func monitorBackgroundRenderingSkipsPublishUntilSettingsVisible() async throws {
        var config = PerformanceConfig()
        config.cpu = false
        config.memory = true
        config.refreshInterval = .twoSeconds

        let monitor = PerformanceMonitor()
        defer { monitor.stop() }
        var frames: [PerformanceMonitor.MenuBarFrame] = []
        monitor.onMenuBarFrame = { frames.append($0) }
        monitor.updateMenuBarTarget(PerformanceMonitor.MenuBarRenderTarget(
            config: config,
            needsAttention: false,
            tint: .darkMenuBar,
            scale: 2,
            brandCG: BrandMark.menuBarCGImage(needsAttention: false)
        ))
        monitor.apply(config)

        let deadline = ContinuousClock.now + .seconds(3)
        while frames.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let first = try #require(frames.first)
        #expect(first.tint == .darkMenuBar)
        #expect(first.update.staticLayer != nil)
        #expect(!first.update.patches.isEmpty)
        #expect(monitor.currentSnapshot.sampledAt != nil)
        // 设置窗口不可见且菜单未展开时，后台帧推送不应触发 SwiftUI @Published snapshot 更新。
        #expect(monitor.snapshot.sampledAt == nil)

        monitor.setSettingsVisible(true)
        #expect(monitor.snapshot.sampledAt == monitor.currentSnapshot.sampledAt)

        monitor.stop()
        #expect(monitor.currentSnapshot.sampledAt == nil)
        #expect(monitor.snapshot.sampledAt == nil)
    }

    @Test @MainActor func menuBarNetworkNoiseFloorSuppressesIdleJitterWhileKeepingExactFormatting() {
        #expect(NetworkUsage.formatCompact(512) == "512B/s")
        #expect(NetworkUsage.formatMenuBarCompact(512) == "0B/s")
        #expect(NetworkUsage.formatMenuBarCompact(1023.9) == "0B/s")
        #expect(NetworkUsage.formatMenuBarCompact(1024) == "1.0K/s")
        #expect(NetworkUsage.formatMenuBarCompact(.nan) == "0B/s")

        let quiet = PerformanceSnapshot(
            cpu: 10, memory: MemoryUsage(used: 4_000_000_000, total: 16_000_000_000),
            network: NetworkUsage(downloadBytesPerSecond: 0, uploadBytesPerSecond: 0)
        )
        let idleNoise = PerformanceSnapshot(
            cpu: 10, memory: MemoryUsage(used: 4_000_000_000, total: 16_000_000_000),
            network: NetworkUsage(downloadBytesPerSecond: 800, uploadBytesPerSecond: 300)
        )
        let activeTraffic = PerformanceSnapshot(
            cpu: 10, memory: MemoryUsage(used: 4_000_000_000, total: 16_000_000_000),
            network: NetworkUsage(downloadBytesPerSecond: 4096, uploadBytesPerSecond: 0)
        )

        for style in [PerformanceMenuBarStyle.text, .icons, .trend] {
            let cfg = Self.allMetricsConfig(style: style, combineProcessors: true, network: true)
            let quietKey = PerformanceMenuBarImage.visualKey(snapshot: quiet, configuration: cfg, needsAttention: false, scale: 2)
            let noiseKey = PerformanceMenuBarImage.visualKey(snapshot: idleNoise, configuration: cfg, needsAttention: false, scale: 2)
            let activeKey = PerformanceMenuBarImage.visualKey(snapshot: activeTraffic, configuration: cfg, needsAttention: false, scale: 2)
            #expect(quietKey == noiseKey)
            #expect(quietKey != activeKey)
        }
    }

    @Test @MainActor func layerRendererUsesIOSurfaceAndOnlyPatchesChangedSlots() throws {
        PerformanceMenuBarImage.prepareForBackgroundRendering()
        let renderer = PerformanceMenuBarLayerRenderer()
        let brandCG = BrandMark.menuBarCGImage(needsAttention: false)
        let textConfig = Self.allMetricsConfig(style: .text, combineProcessors: true, network: true)

        let baseSnapshot = PerformanceSnapshot(
            cpu: 12, gpu: 4,
            memory: MemoryUsage(used: 8_000_000_000, total: 16_000_000_000),
            temperature: 50,
            network: NetworkUsage(downloadBytesPerSecond: 2_000_000, uploadBytesPerSecond: 400_000)
        )
        let first = try #require(renderer.renderIncremental(
            snapshot: baseSnapshot,
            configuration: textConfig,
            needsAttention: false,
            tint: .darkMenuBar,
            scale: 2,
            brandCG: brandCG,
            emitStatic: true
        ))
        #expect(first.staticLayer != nil)
        #expect(first.patches.count == 5)
        #expect(first.patches.first?.contents is IOSurface)

        // 仅 CPU 变化时，只重绘第 0 个槽位，不重绘静态层与其余 4 列。
        var cpuChanged = baseSnapshot
        cpuChanged.cpu = 38
        let second = try #require(renderer.renderIncremental(
            snapshot: cpuChanged,
            configuration: textConfig,
            needsAttention: false,
            tint: .darkMenuBar,
            scale: 2,
            brandCG: brandCG,
            emitStatic: false,
            previousVisual: first.visualKey,
            previousTint: .darkMenuBar,
            previousSlotKeys: first.slotKeys
        ))
        #expect(second.staticLayer == nil)
        #expect(second.patches.count == 1)
        #expect(second.patches[0].slotIndex == 0)

        // 读数未变时返回 nil，完全跳过更新。
        #expect(renderer.renderIncremental(
            snapshot: cpuChanged,
            configuration: textConfig,
            needsAttention: false,
            tint: .darkMenuBar,
            scale: 2,
            brandCG: brandCG,
            emitStatic: false,
            previousVisual: second.visualKey,
            previousTint: .darkMenuBar,
            previousSlotKeys: second.slotKeys
        ) == nil)

        // 图表与折线样式在浅色模式下也能生成对应槽位 IOSurface。
        for style in [PerformanceMenuBarStyle.icons, .trend] {
            let styleConfig = Self.allMetricsConfig(style: style, combineProcessors: true, network: true)
            let rendered = try #require(renderer.renderIncremental(
                snapshot: cpuChanged,
                configuration: styleConfig,
                needsAttention: false,
                tint: .lightMenuBar,
                scale: 2,
                brandCG: brandCG,
                emitStatic: true
            ))
            #expect(rendered.staticLayer != nil)
            #expect(!rendered.patches.isEmpty)
            #expect(rendered.patches.allSatisfy { $0.contents is IOSurface })
        }
    }

    @Test @MainActor func batteryCadenceAndMenuBarOcclusionThrottling() async throws {
        let fastBattery = PerformanceMonitor.samplingCadence(for: .twoSeconds, lowPowerMode: false, onBattery: true)
        let defaultBattery = PerformanceMonitor.samplingCadence(for: .fiveSeconds, lowPowerMode: false, onBattery: true)
        #expect(fastBattery.interval == .seconds(3) && fastBattery.temperatureInterval == 9)
        #expect(defaultBattery.interval == .seconds(8) && defaultBattery.temperatureInterval == 16)

        let acClip = ClipboardWatcher.pollCadence(lowPowerMode: false, onBattery: false)
        let batteryClip = ClipboardWatcher.pollCadence(lowPowerMode: false, onBattery: true)
        let lowPowerClip = ClipboardWatcher.pollCadence(lowPowerMode: true, onBattery: false)
        #expect(acClip.interval == 4.0 && acClip.tolerance == 1.6)
        #expect(batteryClip.interval == 5.0 && batteryClip.tolerance == 2.0)
        #expect(lowPowerClip.interval == 6.0 && lowPowerClip.tolerance == 2.5)

        var config = PerformanceConfig()
        config.cpu = false
        config.memory = true
        config.refreshInterval = .twoSeconds
        let monitor = PerformanceMonitor()
        defer { monitor.stop() }
        monitor.setMenuBarOccluded(true)
        monitor.apply(config)
        try await Task.sleep(for: .milliseconds(250))
        #expect(monitor.currentSnapshot.sampledAt == nil)

        // 即使菜单栏被遮挡，打开设置页也应立即恢复采样。
        monitor.setSettingsVisible(true)
        let deadline = ContinuousClock.now + .seconds(3)
        while monitor.currentSnapshot.sampledAt == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(monitor.currentSnapshot.sampledAt != nil)
    }

    @Test func generalConfigRoundTripAndLegacyDefaults() throws {
        var config = AppConfig()
        config.general.hideMenuBarIcon = true
        config.general.openSettingsShortcut = WinShortcut(keyCode: KeyCode.comma, modifiers: [.ctrl, .alt])
        let decoded = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.general == config.general)

        let partial = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"general":{"hideMenuBarIcon":true}}"#.utf8))
        #expect(partial.general.hideMenuBarIcon)
        #expect(partial.general.openSettingsShortcut == nil)
    }

    @Test @MainActor func hiddenMenuBarIconPausesSamplingUntilSettingsVisibleOrRestored() async throws {
        #expect(PerformanceMonitor.isSamplingPaused(menuBarHidden: true))
        #expect(!PerformanceMonitor.isSamplingPaused(menuBarHidden: true, settingsVisible: true))
        #expect(!PerformanceMonitor.isSamplingPaused(menuBarHidden: true, menuVisible: true))
        #expect(!PerformanceMonitor.isSamplingPaused(menuBarHidden: false))
        #expect(PerformanceMonitor.isSamplingPaused(asleep: true, settingsVisible: true))

        var config = PerformanceConfig()
        config.cpu = false
        config.memory = true
        config.refreshInterval = .twoSeconds
        let monitor = PerformanceMonitor()
        defer { monitor.stop() }

        monitor.apply(config, menuBarHidden: true)
        try await Task.sleep(for: .milliseconds(250))
        #expect(monitor.currentSnapshot.sampledAt == nil)

        monitor.setSettingsVisible(true)
        let deadline1 = ContinuousClock.now + .seconds(3)
        while monitor.currentSnapshot.sampledAt == nil, ContinuousClock.now < deadline1 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(monitor.currentSnapshot.sampledAt != nil)

        monitor.setSettingsVisible(false)
        var disabled = config
        disabled.enabled = false
        monitor.apply(disabled, menuBarHidden: true)
        #expect(monitor.currentSnapshot.sampledAt == nil)

        monitor.apply(config, menuBarHidden: false)
        let deadline2 = ContinuousClock.now + .seconds(3)
        while monitor.currentSnapshot.sampledAt == nil, ContinuousClock.now < deadline2 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(monitor.currentSnapshot.sampledAt != nil)
    }

    @Test func cpuBreakdownSplitsUserSystemAndIdleWithCounterWrap() throws {
        let prev = CPUCounters(user: 500, system: 200, idle: 1000, nice: 10)
        let curr = CPUCounters(user: 515, system: 205, idle: 1075, nice: 15)
        let breakdown = try #require(curr.breakdown(since: prev))
        #expect(breakdown.user == 20)
        #expect(breakdown.system == 5)
        #expect(breakdown.total == 25)
        #expect(breakdown.idle == 75)

        let wrappedPrev = CPUCounters(user: .max - 2, system: .max - 1, idle: 0, nice: 0)
        let wrappedCurr = CPUCounters(user: 2, system: 3, idle: 10, nice: 0)
        let wrapped = try #require(wrappedCurr.breakdown(since: wrappedPrev))
        #expect(wrapped.user == 25)
        #expect(wrapped.system == 25)
        #expect(wrapped.total == 50)
        #expect(wrapped.idle == 50)
    }

    @Test func memoryBreakdownAndPressureLevels() throws {
        let usage = try #require(MemoryUsage.calculate(
            total: 1000, pageSize: 10,
            active: 30, inactive: 15, speculative: 5,
            wired: 12, compressed: 8,
            purgeable: 4, external: 6
        ))
        #expect(usage.app == 400)
        #expect(usage.wired == 120)
        #expect(usage.compressed == 80)
        #expect(usage.cached == 100)
        #expect(usage.used == 600)

        #expect(MemoryPressureLevel.from(sysctlLevel: 1, usedPercent: 95, swapUsedBytes: 5_000_000_000) == .normal)
        #expect(MemoryPressureLevel.from(sysctlLevel: 2, usedPercent: 40, swapUsedBytes: 0) == .warning)
        #expect(MemoryPressureLevel.from(sysctlLevel: 4, usedPercent: 40, swapUsedBytes: 0) == .critical)
        #expect(MemoryPressureLevel.from(sysctlLevel: nil, usedPercent: 85, swapUsedBytes: 0) == .warning)
        #expect(MemoryPressureLevel.from(sysctlLevel: nil, usedPercent: 50, swapUsedBytes: 5_000_000_000) == .critical)
    }

    @Test func batteryParserHandlesNegativeUInt64AmperageAndNestedBatteryData() throws {
        let discharging = try #require(BatteryDetails.parse(
            properties: [
                "CurrentCapacity": 82,
                "MaxCapacity": 100,
                "ExternalConnected": false,
                "IsCharging": false,
                "FullyCharged": false,
                "Voltage": 12_000,
                "InstantAmperage": NSNumber(value: UInt64(bitPattern: Int64(-1_000))),
                "AvgTimeToEmpty": 125,
                "CycleCount": 18,
                "Temperature": 3120,
                "BatteryData": [
                    "AppleRawMaxCapacity": 8_600,
                    "DesignCapacity": 8_579,
                ],
            ],
            isLowPowerMode: true,
            smcBatteryTemp: nil
        ))
        #expect(discharging.percent == 82)
        #expect(discharging.isLowPowerMode)
        #expect(discharging.powerWatts == -12.0)
        #expect(discharging.timeRemainingMinutes == 125)
        #expect(discharging.cycleCount == 18)
        #expect(discharging.healthPercent == 100.0)
        #expect(discharging.temperatureCelsius == 31.2)
        #expect(discharging.systemPowerWatts == 12.0)
        #expect(discharging.inputPowerWatts == nil)
        #expect(discharging.chargingPowerWatts == nil)

        let charging = try #require(BatteryDetails.parse(
            properties: [
                "CurrentCapacity": 50,
                "MaxCapacity": 100,
                "ExternalConnected": true,
                "IsCharging": true,
                "Voltage": 12_500,
                "InstantAmperage": 2_000,
                "AvgTimeToFull": 65_535,
                "AppleRawMaxCapacity": 4_500,
                "DesignCapacity": 5_000,
                "AdapterDetails": ["Watts": 140],
            ],
            isLowPowerMode: false,
            smcBatteryTemp: 33.5
        ))
        #expect(charging.powerWatts == 25.0)
        #expect(charging.chargingPowerWatts == 25.0)
        #expect(charging.inputPowerWatts == 25.0)
        #expect(charging.timeRemainingMinutes == nil)
        #expect(charging.adapterWatts == 140)
        #expect(charging.healthPercent == 90.0)
        #expect(charging.temperatureCelsius == 33.5)

        #expect(BatteryDetails.parse(properties: [:], isLowPowerMode: false, smcBatteryTemp: nil) == nil)
    }

    @Test func processAggregatorGroupsHelpersAndProtectsSystemApps() throws {
        let chromeHelper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/130/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        #expect(ProcessAggregator.outermostAppBundlePath(forExecutablePath: chromeHelper) == "/Applications/Google Chrome.app")
        #expect(ProcessAggregator.outermostAppBundlePath(forExecutablePath: "/usr/libexec/logd") == nil)

        let running: [pid_t: RunningAppMeta] = [
            100: RunningAppMeta(
                pid: 100, localizedName: "Google Chrome",
                bundleIdentifier: "com.google.Chrome",
                bundlePath: "/Applications/Google Chrome.app",
                isRegularOrAccessory: true
            ),
            200: RunningAppMeta(
                pid: 200, localizedName: "Finder",
                bundleIdentifier: "com.apple.finder",
                bundlePath: "/System/Library/CoreServices/Finder.app",
                isRegularOrAccessory: true
            ),
            300: RunningAppMeta(
                pid: 300, localizedName: "PrismKit",
                bundleIdentifier: "io.github.lingcore.winshun",
                bundlePath: "/Applications/PrismKit.app",
                isRegularOrAccessory: true
            ),
        ]

        let samples = [
            ProcessAggregator.RawProcessSample(
                pid: 101, executablePath: chromeHelper,
                cpuPercent: 120, memoryBytes: 300_000_000
            ),
            ProcessAggregator.RawProcessSample(
                pid: 100, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                cpuPercent: 40, memoryBytes: 200_000_000
            ),
            ProcessAggregator.RawProcessSample(
                pid: 200, executablePath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
                cpuPercent: 20, memoryBytes: 100_000_000
            ),
            ProcessAggregator.RawProcessSample(
                pid: 300, executablePath: "/Applications/PrismKit.app/Contents/MacOS/PrismKit",
                cpuPercent: 16, memoryBytes: 80_000_000
            ),
            ProcessAggregator.RawProcessSample(
                pid: 400, executablePath: "/usr/sbin/mDNSResponder",
                cpuPercent: 8, memoryBytes: 40_000_000
            ),
        ]

        let result = ProcessAggregator.aggregate(
            samples: samples,
            runningApps: running,
            currentPID: 300,
            logicalCPUCount: 8,
            limit: 5
        )

        #expect(result.topCPU.count == 4)
        let chrome = try #require(result.topCPU.first)
        #expect(chrome.name == "Google Chrome")
        #expect(chrome.processCount == 2)
        #expect(chrome.primaryPID == 100)
        #expect(chrome.cpuPercent == 20.0)
        #expect(chrome.memoryBytes == 500_000_000)
        #expect(chrome.canTerminate)

        let finder = try #require(result.topCPU.first { $0.bundleIdentifier == "com.apple.finder" })
        #expect(!finder.canTerminate)

        let own = try #require(result.topCPU.first { $0.primaryPID == 300 })
        #expect(!own.canTerminate)

        let daemon = try #require(result.topCPU.first { $0.primaryPID == 400 })
        #expect(!daemon.canTerminate)
    }

    @Test @MainActor func menuBarHitTestingMapsColumnsAndRowsToPopoverTabs() {
        var textConfig = Self.allMetricsConfig(style: .text, network: true)
        #expect(PerformanceMenuBarImage.metric(atX: 10, configuration: textConfig) == nil)
        #expect(PerformanceMenuBarImage.metric(atX: 25, configuration: textConfig) == .cpu)
        #expect(PerformanceMenuBarImage.metric(atX: 60, configuration: textConfig) == .gpu)
        #expect(PerformanceMenuBarImage.metric(atX: 95, configuration: textConfig) == .memory)
        #expect(PerformanceMenuBarImage.metric(atX: 132, configuration: textConfig) == .temperature)
        #expect(PerformanceMenuBarImage.metric(atX: 165, configuration: textConfig) == .network)
        #expect(PerformanceMenuBarImage.metric(atX: 250, configuration: textConfig) == nil)

        textConfig.hideBrandIcon = true
        #expect(PerformanceMenuBarImage.metric(atX: 5, configuration: textConfig) == .cpu)

        let trendConfig = Self.allMetricsConfig(style: .trend, combineProcessors: true, network: true)
        // [brand 19] + [processors 55 (19..74)] + gap 3 + [trend(memory, temperature) 74 (77..151)] + gap 3 + [network 64 (154..218)]
        #expect(PerformanceMenuBarImage.metric(at: CGPoint(x: 45, y: 12), inHeight: 22, configuration: trendConfig) == .cpu)
        #expect(PerformanceMenuBarImage.metric(at: CGPoint(x: 110, y: 17), inHeight: 22, configuration: trendConfig) == .memory)
        #expect(PerformanceMenuBarImage.metric(at: CGPoint(x: 110, y: 5), inHeight: 22, configuration: trendConfig) == .temperature)
        #expect(PerformanceMenuBarImage.metric(at: CGPoint(x: 190, y: 12), inHeight: 22, configuration: trendConfig) == .network)

        #expect(PerformancePopoverTab.preferredTab(for: nil) == .overview)
        #expect(PerformancePopoverTab.preferredTab(for: .cpu) == .processor)
        #expect(PerformancePopoverTab.preferredTab(for: .gpu) == .processor)
        #expect(PerformancePopoverTab.preferredTab(for: .memory) == .memory)
        #expect(PerformancePopoverTab.preferredTab(for: .network) == .network)
        #expect(PerformancePopoverTab.preferredTab(for: .temperature) == .hardware)
    }

    @Test func detailHistoryRingBufferAndSeeding() {
        var barHistory = PerformanceHistory()
        barHistory.append(PerformanceSnapshot(
            cpu: 24, gpu: 12,
            memory: MemoryUsage(used: 8, total: 16),
            network: NetworkUsage(downloadBytesPerSecond: 1024, uploadBytesPerSecond: 512)
        ))

        var detailHistory = PerformanceDetailHistory()
        detailHistory.seed(from: barHistory)
        #expect(detailHistory.points.count == 1)
        #expect(detailHistory.points.first?.cpuTotal == 24)
        #expect(detailHistory.points.first?.memoryPercent == 50)

        for idx in 0..<70 {
            detailHistory.append(PerformanceDetailTrendPoint(
                cpuTotal: Double(idx), cpuUser: Double(idx), cpuSystem: 0,
                gpu: nil, memoryPercent: nil, downloadBytesPerSecond: nil, uploadBytesPerSecond: nil
            ))
        }
        #expect(detailHistory.points.count == PerformanceDetailHistory.capacity)
        #expect(detailHistory.points.first?.cpuTotal == 10)
        #expect(detailHistory.points.last?.cpuTotal == 69)
    }

    @Test @MainActor func detailSamplingLifecycleRunsOnlyWhilePopoverOpen() async throws {
        let config = PerformanceConfig()
        let monitor = PerformanceMonitor()
        defer { monitor.stop() }
        monitor.apply(config)
        #expect(monitor.detailSnapshot.sampledAt == nil)

        monitor.setMenuVisible(true)
        let deadline = ContinuousClock.now + .seconds(3)
        while monitor.detailSnapshot.sampledAt == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(monitor.detailSnapshot.sampledAt != nil)
        #expect(monitor.detailSnapshot.overview != nil)
        #expect(!monitor.detailSnapshot.volumes.isEmpty)
        #expect(!monitor.detailHistory.points.isEmpty)

        monitor.setMenuVisible(false)
        #expect(monitor.detailSnapshot.sampledAt == nil)
    }

    @Test func batteryPowerCombinesSMCAndPowerTelemetryData() throws {
        let holdingOnAC = try #require(BatteryDetails.parse(
            properties: [
                "CurrentCapacity": 80,
                "MaxCapacity": 100,
                "ExternalConnected": true,
                "IsCharging": false,
                "Voltage": 12_275,
                "InstantAmperage": 0,
                "AdapterDetails": ["Watts": 140],
                "PowerTelemetryData": [
                    "SystemPowerIn": 67_760,
                    "SystemLoad": 67_760,
                    "BatteryPower": 0,
                ],
            ],
            isLowPowerMode: false,
            smcBatteryTemp: nil
        ))
        #expect(holdingOnAC.inputPowerWatts == 67.76)
        #expect(holdingOnAC.systemPowerWatts == 67.76)
        #expect(holdingOnAC.chargingPowerWatts == nil)

        let liveSMC = try #require(BatteryDetails.parse(
            properties: [
                "CurrentCapacity": 65,
                "MaxCapacity": 100,
                "ExternalConnected": true,
                "IsCharging": true,
                "Voltage": 12_000,
                "InstantAmperage": 5_000,
                "PowerTelemetryData": [
                    "SystemPowerIn": 67_760,
                    "SystemLoad": 67_760,
                    "BatteryPower": 0,
                ],
            ],
            isLowPowerMode: false,
            smcBatteryTemp: nil,
            smcPower: SMCPowerReading(dcInWatts: 88.5, systemTotalWatts: 24.5)
        ))
        #expect(liveSMC.inputPowerWatts == 88.5)
        #expect(liveSMC.systemPowerWatts == 24.5)
        #expect(liveSMC.chargingPowerWatts == 60.0)

        let zeroSMCFallback = try #require(BatteryDetails.parse(
            properties: [
                "CurrentCapacity": 55,
                "MaxCapacity": 100,
                "ExternalConnected": true,
                "IsCharging": true,
                "Voltage": 12_000,
                "InstantAmperage": 0,
                "PowerTelemetryData": [
                    "SystemPowerIn": 0,
                    "SystemVoltageIn": 20_000,
                    "SystemCurrentIn": 3_000,
                    "SystemLoad": 25_000,
                ],
            ],
            isLowPowerMode: false,
            smcBatteryTemp: nil,
            smcPower: SMCPowerReading(dcInWatts: 0, systemTotalWatts: 0)
        ))
        #expect(zeroSMCFallback.inputPowerWatts == 60.0)
        #expect(zeroSMCFallback.systemPowerWatts == 25.0)
        #expect(zeroSMCFallback.chargingPowerWatts == 35.0)

        func floatBytes(_ value: Float) -> [UInt8] {
            let bits = value.bitPattern
            return (0..<4).map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) }
        }
        #expect(ChipTemperatureReader.decodePower(type: ChipTemperatureReader.code("flt "), bytes: floatBytes(67.75)) == 67.75)
        #expect(ChipTemperatureReader.decodePower(type: ChipTemperatureReader.code("sp78"), bytes: [42, 128]) == 42.5)
        #expect(ChipTemperatureReader.decodePower(type: ChipTemperatureReader.code("sp87"), bytes: [0x14, 0x40]) == 40.5)
        #expect(ChipTemperatureReader.decodePower(type: ChipTemperatureReader.code("sp96"), bytes: [0x0A, 0x20]) == 40.5)
        #expect(ChipTemperatureReader.decodePower(type: ChipTemperatureReader.code("sp69"), bytes: [0x28, 0x00]) == 20.0)
        #expect(ChipTemperatureReader.decodePower(type: ChipTemperatureReader.code("fpe2"), bytes: [0x00, 0xA2]) == 40.5)
        #expect(ChipTemperatureReader.decodePower(type: ChipTemperatureReader.code("sp78"), bytes: [0, 0]) == 0)
        #expect(ChipTemperatureReader.decodePower(type: ChipTemperatureReader.code("flt "), bytes: floatBytes(-0.01)) == 0)
        #expect(ChipTemperatureReader.decodePower(type: ChipTemperatureReader.code("flt "), bytes: floatBytes(1000.0)) == nil)
        #expect(ChipTemperatureReader.decodePower(type: ChipTemperatureReader.code("flt "), bytes: floatBytes(-1.0)) == nil)
        #expect(ChipTemperatureReader.decodePower(type: ChipTemperatureReader.code("flt "), bytes: [0, 0, 192, 127]) == nil)
    }

    @Test @MainActor func coreGridColumnCountCompressesCoresWithinTwoRows() {
        #expect(PerformancePopoverView.coreGridColumnCount(for: 4) == 4)
        #expect(PerformancePopoverView.coreGridColumnCount(for: 8) == 8)
        #expect(PerformancePopoverView.coreGridColumnCount(for: 10) == 5)
        #expect(PerformancePopoverView.coreGridColumnCount(for: 12) == 6)
        #expect(PerformancePopoverView.coreGridColumnCount(for: 14) == 7)
        #expect(PerformancePopoverView.coreGridColumnCount(for: 16) == 8)
        #expect(PerformancePopoverView.coreGridColumnCount(for: 20) == 10)
        #expect(PerformancePopoverView.coreGridColumnCount(for: 24) == 12)
        #expect(PerformancePopoverView.coreGridColumnCount(for: 32) == 16)
    }

    @Test @MainActor func popoverMeasuresContentHeightInsteadOfCollapsingToMinimum() {
        _ = NSApplication.shared
        let controller = PerformancePopoverController(
            monitor: PerformanceMonitor(),
            state: AppState(),
            onOpenSettings: { _ in }
        )
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer {
            controller.close()
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        guard let button = statusItem.button else {
            Issue.record("statusItem.button unavailable")
            return
        }

        controller.show(relativeTo: button, initialTab: .overview)
        guard let panel = NSApp.windows.first(where: { $0 is PerformancePopoverPanel }) else {
            Issue.record("PerformancePopoverPanel was not created")
            return
        }
        // 默认 measuredContentHeight = 360，加上 headerBar + tabBar 后完整高度应显著大于 400pt，不能被压成 180pt。
        #expect(panel.frame.width == PerformancePopoverView.panelWidth)
        #expect(panel.frame.height > 400)
        if let contentView = panel.contentView {
            #expect(abs(contentView.bounds.height - panel.frame.height) <= 1)
        }
    }

    @Test @MainActor func popoverColdStartUsesMeasuredHeightOnFirstShow() async throws {
        _ = NSApplication.shared
        for level in [PerformanceEffectLevel.off, .standard] {
            let monitor = PerformanceMonitor()
            var cfg = PerformanceConfig()
            cfg.effectLevel = level
            monitor.apply(cfg)
            let controller = PerformancePopoverController(
                monitor: monitor,
                state: AppState(),
                onOpenSettings: { _ in }
            )
            let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            defer {
                controller.close(animated: false)
                NSStatusBar.system.removeStatusItem(statusItem)
            }
            guard let button = statusItem.button else {
                Issue.record("statusItem.button unavailable")
                continue
            }

            controller.show(relativeTo: button, initialTab: .overview)
            guard let panel = NSApp.windows.first(where: { $0 is PerformancePopoverPanel && $0.isVisible }) else {
                Issue.record("PerformancePopoverPanel was not visible for level \(level)")
                continue
            }
            let immediateHeight = panel.frame.height
            #expect(controller.model.measuredContentHeight > 360)
            let expectedMinHeight = ceil(controller.model.measuredHeaderHeight) + ceil(controller.model.measuredContentHeight) - 1
            #expect(immediateHeight >= expectedMinHeight)

            try await Task.sleep(nanoseconds: 100_000_000)
            let settledHeight = panel.frame.height
            #expect(settledHeight >= expectedMinHeight)

            controller.close(animated: false)
            try await Task.sleep(nanoseconds: 50_000_000)
            controller.show(relativeTo: button, initialTab: .overview)
            #expect(abs(panel.frame.height - settledHeight) <= 1)
        }
    }

    @Test @MainActor func popoverTabSelectionDirectionAndHeaderActions() {
        _ = NSApplication.shared
        #expect(PerformancePopoverView.headerActions(downloadsEnabled: true) == [.launcher, .activityMonitor, .settings])
        #expect(PerformancePopoverView.headerActions(downloadsEnabled: false) == [.launcher, .activityMonitor, .settings])

        let controller = PerformancePopoverController(
            monitor: PerformanceMonitor(),
            state: AppState(),
            onOpenSettings: { _ in }
        )

        controller.model.selectTab(.hardware, animated: false)
        #expect(controller.model.selectedTab == .hardware)
        #expect(controller.model.tabTransitionForward)

        controller.model.selectTab(.processor, animated: false)
        #expect(controller.model.selectedTab == .processor)
        #expect(!controller.model.tabTransitionForward)

        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer {
            controller.close()
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        if let button = statusItem.button {
            controller.show(relativeTo: button, initialTab: .overview)
            #expect(controller.isVisible)
            controller.close(animated: false)
            #expect(!controller.isVisible)
            #expect(!controller.model.isPresented)
        }
    }

    @Test func popoverLauncherOrderNormalizationAndConfigPersistence() throws {
        let primaryDefaults = PopoverLauncherTool.defaultPrimaryTools
        let screenDefaults = PopoverLauncherTool.defaultScreenTools
        #expect(primaryDefaults.count == 9)
        #expect(screenDefaults.count == 9)
        #expect(Set(primaryDefaults).intersection(Set(screenDefaults)).isEmpty)
        #expect(Set(primaryDefaults).union(Set(screenDefaults)) == Set(PopoverLauncherTool.allCases))

        let normalized = PopoverLauncherTool.normalizedOrder(
            raw: ["downloads", "clipboard", "invalid_id", "downloads", "captureText", "capture"],
            defaults: primaryDefaults
        )
        #expect(normalized.count == 9)
        #expect(normalized.first == .downloads)
        #expect(normalized[1] == .capture)
        #expect(Set(normalized) == Set(primaryDefaults))

        var cfg = PerformanceConfig()
        cfg.launcherPrimaryOrder = primaryDefaults.reversed().map(\.rawValue)
        cfg.launcherScreenOrder = [PopoverLauncherTool.openSettings.rawValue]
        let encoded = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(PerformanceConfig.self, from: encoded)
        #expect(decoded.launcherPrimaryOrder == cfg.launcherPrimaryOrder)
        #expect(decoded.launcherScreenOrder == cfg.launcherScreenOrder)

        let legacy = try JSONDecoder().decode(PerformanceConfig.self, from: Data("{}".utf8))
        #expect(legacy.launcherPrimaryOrder.isEmpty)
        #expect(legacy.launcherScreenOrder.isEmpty)
        #expect(PopoverLauncherTool.resolvedTools(for: .primary, in: legacy) == primaryDefaults)
        #expect(PopoverLauncherTool.resolvedTools(for: .screen, in: legacy) == screenDefaults)
    }

    @Test @MainActor func popoverLauncherEscapeSteppingAndWidth() {
        _ = NSApplication.shared
        let controller = PerformancePopoverController(
            monitor: PerformanceMonitor(),
            state: AppState(),
            onOpenSettings: { _ in }
        )
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer {
            controller.close(animated: false)
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        guard let button = statusItem.button else {
            Issue.record("statusItem.button unavailable")
            return
        }

        controller.show(relativeTo: button, initialTab: .overview)
        controller.model.setLauncherVisible(true, animated: false)
        controller.model.isKeepAwakePickerPresented = true
        controller.model.isEditingLauncher = true
        controller.model.selectedSwapIndex = 2

        // 1st Esc dismisses keep-awake duration picker while keeping launcher and editing state intact
        controller.handleEscape()
        #expect(!controller.model.isKeepAwakePickerPresented)
        #expect(controller.model.isEditingLauncher)
        #expect(controller.model.isLauncherVisible)
        #expect(controller.isVisible)

        // 2nd Esc exits editing
        controller.handleEscape()
        #expect(!controller.model.isEditingLauncher)
        #expect(controller.model.selectedSwapIndex == nil)
        #expect(controller.model.isLauncherVisible)
        #expect(controller.isVisible)

        // 3rd Esc returns to monitor
        controller.handleEscape()
        #expect(!controller.model.isLauncherVisible)
        #expect(controller.isVisible)

        // 4th Esc closes popover
        controller.handleEscape()
        #expect(!controller.isVisible)

        // Hiding launcher or resetting transient state clears keep-awake picker
        controller.show(relativeTo: button, initialTab: .overview)
        controller.model.setLauncherVisible(true, animated: false)
        controller.model.setKeepAwakePickerPresented(true, animated: false)
        #expect(controller.model.isKeepAwakePickerPresented)
        controller.model.setLauncherVisible(false, animated: false)
        #expect(!controller.model.isKeepAwakePickerPresented)

        controller.model.setLauncherVisible(true, animated: false)
        controller.model.setKeepAwakePickerPresented(true, animated: false)
        controller.model.resetTransientState()
        #expect(!controller.model.isKeepAwakePickerPresented)

        controller.show(relativeTo: button, initialTab: .overview)
        controller.model.setLauncherVisible(true, animated: false)
        if let panel = NSApp.windows.first(where: { $0 is PerformancePopoverPanel && $0.isVisible }) {
            #expect(panel.frame.width == PerformancePopoverView.panelWidth)
            #expect(panel.frame.height > 360)
        }
    }

    @Test func samplingPlanCollectsOnlyVisibleScopeAndSortMode() {
        let disabled = PerformanceMonitor.samplingPlan(
            enabled: false,
            barMetrics: [.cpu, .memory],
            menuVisible: true,
            tab: .overview,
            processSort: .cpu,
            showBluetoothBattery: true,
            listeningPortsExpanded: true
        )
        #expect(disabled.metrics.isEmpty)
        #expect(!disabled.readsDetails)
        #expect(!disabled.keepsSMCAlive)
        #expect(!disabled.needsRunningApps)

        let barOnly = PerformanceMonitor.samplingPlan(
            enabled: true,
            barMetrics: [.cpu],
            menuVisible: false,
            tab: .hardware,
            processSort: .cpu,
            showBluetoothBattery: true,
            listeningPortsExpanded: true
        )
        #expect(barOnly.metrics == [.cpu])
        #expect(!barOnly.readsDetails)
        #expect(barOnly.detailScope.isEmpty)
        #expect(barOnly.processMode == .none)
        #expect(!barOnly.needsRunningApps)
        #expect(!barOnly.keepsSMCAlive)

        let processorPlan = PerformanceMonitor.samplingPlan(
            enabled: true,
            barMetrics: [],
            menuVisible: true,
            tab: .processor,
            processSort: .memory,
            showBluetoothBattery: true,
            listeningPortsExpanded: true
        )
        #expect(processorPlan.metrics == [.cpu, .gpu])
        #expect(processorPlan.processMode == .cpuOnly)
        #expect(processorPlan.needsRunningApps)
        #expect(processorPlan.keepsSMCAlive)
        #expect(processorPlan.detailScope.contains(.perCoreCPU))
        #expect(processorPlan.detailScope.contains(.gpuTemperature))
        #expect(!processorPlan.detailScope.contains(.memoryPressure))
        #expect(!processorPlan.detailScope.contains(.detailedSensors))
        #expect(!processorPlan.detailScope.contains(.listeningPorts))
        #expect(!processorPlan.detailScope.contains(.appNetworkTraffic))

        let memoryPlan = PerformanceMonitor.samplingPlan(
            enabled: true,
            barMetrics: [],
            menuVisible: true,
            tab: .memory,
            processSort: .cpu,
            showBluetoothBattery: true,
            listeningPortsExpanded: true
        )
        #expect(memoryPlan.metrics == [.memory])
        #expect(memoryPlan.processMode == .memoryOnly)
        #expect(memoryPlan.needsRunningApps)
        #expect(!memoryPlan.keepsSMCAlive)
        #expect(memoryPlan.detailScope.contains(.memoryPressure))
        #expect(memoryPlan.detailScope.contains(.memorySwap))
        #expect(!memoryPlan.detailScope.contains(.gpus))
        #expect(!memoryPlan.detailScope.contains(.perCoreCPU))
        #expect(!memoryPlan.detailScope.contains(.appNetworkTraffic))

        let overviewMemSort = PerformanceMonitor.samplingPlan(
            enabled: true,
            barMetrics: [],
            menuVisible: true,
            tab: .overview,
            processSort: .memory,
            showBluetoothBattery: false,
            listeningPortsExpanded: false
        )
        #expect(overviewMemSort.processMode == .memoryOnly)
        #expect(overviewMemSort.readsFans)
        #expect(!overviewMemSort.detailScope.contains(.appNetworkTraffic))

        let overviewNetSort = PerformanceMonitor.samplingPlan(
            enabled: true,
            barMetrics: [],
            menuVisible: true,
            tab: .overview,
            processSort: .network,
            showBluetoothBattery: false,
            listeningPortsExpanded: false
        )
        #expect(overviewNetSort.processMode == .none)
        #expect(overviewNetSort.detailScope.contains(.appNetworkTraffic))
        #expect(overviewNetSort.needsRunningApps)

        let netCollapsed = PerformanceMonitor.samplingPlan(
            enabled: true,
            barMetrics: [],
            menuVisible: true,
            tab: .network,
            processSort: .cpu,
            showBluetoothBattery: false,
            listeningPortsExpanded: false
        )
        #expect(!netCollapsed.detailScope.contains(.listeningPorts))
        #expect(netCollapsed.detailScope.contains(.appNetworkTraffic))
        #expect(netCollapsed.needsRunningApps)
        #expect(netCollapsed.processMode == .none)

        let netExpanded = PerformanceMonitor.samplingPlan(
            enabled: true,
            barMetrics: [],
            menuVisible: true,
            tab: .network,
            processSort: .cpu,
            showBluetoothBattery: false,
            listeningPortsExpanded: true
        )
        #expect(netExpanded.detailScope.contains(.listeningPorts))
        #expect(netExpanded.detailScope.contains(.appNetworkTraffic))
        #expect(netExpanded.needsRunningApps)

        let hardwarePlan = PerformanceMonitor.samplingPlan(
            enabled: true,
            barMetrics: [],
            menuVisible: true,
            tab: .hardware,
            processSort: .cpu,
            showBluetoothBattery: true,
            listeningPortsExpanded: false
        )
        #expect(hardwarePlan.keepsSMCAlive)
        #expect(!hardwarePlan.needsRunningApps)
        #expect(!hardwarePlan.detailScope.contains(.appNetworkTraffic))
        #expect(hardwarePlan.detailScope.contains([.detailedSensors, .fans, .smcPower, .allVolumes, .diskIO, .battery, .bluetooth]))
    }

    @Test func detailSnapshotPruneClearsUnselectedScopeAndProcessMode() {
        var detail = PerformanceDetailSnapshot()
        detail.cpuBreakdown = CPUBreakdown(total: 30, user: 20, system: 10, idle: 70)
        detail.cpuCores = [CPUCoreUsage(id: 0, cluster: .performance, usage: 35)]
        detail.cpuCoresPending = true
        detail.gpus = [GPUDeviceUsage(id: "gpu0", name: "Apple GPU", usage: 40)]
        detail.gpuTemperature = 55
        detail.memory = MemoryDetails(
            usage: MemoryUsage(used: 8, total: 16, app: 4, wired: 2, compressed: 2, cached: 1),
            swapUsed: 0,
            swapTotal: 1,
            pressure: .normal
        )
        detail.networkInterfaces = [
            NetworkInterfaceDetail(
                id: "en0",
                displayName: "Wi-Fi",
                isWiFi: true,
                isActive: true,
                ipv4: "127.0.0.1",
                ipv6: nil,
                downloadBytesPerSecond: 100,
                uploadBytesPerSecond: 50
            ),
        ]
        detail.networkSessionDownloadBytes = 1024
        detail.networkSessionUploadBytes = 512
        detail.listeningPorts = [
            ListeningPortEntry(id: "80", port: 80, bindAddress: "*", pid: 1, processName: "httpd", bundleID: nil, isIPv6: false),
        ]
        detail.appNetworkTraffic = [
            AppNetworkTrafficUsage(
                id: "app:/Applications/Safari.app",
                name: "Safari",
                bundleIdentifier: "com.apple.Safari",
                bundlePath: "/Applications/Safari.app",
                executablePath: "/Applications/Safari.app/Contents/MacOS/Safari",
                primaryPID: 42,
                pids: [42],
                processCount: 1,
                downloadBytesPerSecond: 1024,
                uploadBytesPerSecond: 256
            ),
        ]
        detail.appNetworkTrafficPending = true
        detail.sensors = [ThermalSensorReading(id: "s1", category: .cpu, label: "CPU", celsius: 50)]
        detail.fans = [FanReading(id: 0, currentRPM: 1200, minRPM: 1000, maxRPM: 4000)]
        detail.volumes = [
            DiskVolumeInfo(id: "/", name: "Macintosh HD", url: URL(fileURLWithPath: "/"), totalBytes: 1000, availableBytes: 500, isInternal: true, isEjectable: false, isNetwork: false),
            DiskVolumeInfo(id: "/Volumes/Ext", name: "Ext", url: URL(fileURLWithPath: "/Volumes/Ext"), totalBytes: 1000, availableBytes: 200, isInternal: false, isEjectable: true, isNetwork: false),
        ]
        detail.diskIO = DiskIOUsage(readBytesPerSecond: 10, writeBytesPerSecond: 20)
        detail.diskIOPending = true
        detail.bluetoothBatteries = [BluetoothBatteryReading(id: "bt1", name: "Headphones", kind: .headphones, percent: 80, leftPercent: nil, rightPercent: nil, casePercent: nil)]
        detail.topCPUProcesses = [
            ProcessGroupUsage(id: "c1", name: "CPUApp", bundleIdentifier: nil, bundlePath: nil, executablePath: nil, primaryPID: 10, pids: [10], processCount: 1, cpuPercent: 50, memoryBytes: 100, canTerminate: false),
        ]
        detail.topMemoryProcesses = [
            ProcessGroupUsage(id: "m1", name: "MemApp", bundleIdentifier: nil, bundlePath: nil, executablePath: nil, primaryPID: 20, pids: [20], processCount: 1, cpuPercent: 1, memoryBytes: 2048, canTerminate: false),
        ]
        detail.processCPUPending = true

        detail.prune(to: [.primaryVolume, .memoryPressure], processMode: .memoryOnly)
        #expect(detail.cpuBreakdown == nil)
        #expect(detail.cpuCores.isEmpty)
        #expect(!detail.cpuCoresPending)
        #expect(detail.gpus.isEmpty)
        #expect(detail.gpuTemperature == nil)
        #expect(detail.memory != nil)
        #expect(detail.networkInterfaces.isEmpty)
        #expect(detail.networkSessionDownloadBytes == 0)
        #expect(detail.networkSessionUploadBytes == 0)
        #expect(detail.listeningPorts.isEmpty)
        #expect(detail.appNetworkTraffic.isEmpty)
        #expect(!detail.appNetworkTrafficPending)
        #expect(detail.sensors.isEmpty)
        #expect(detail.fans == nil)
        #expect(detail.volumes.map(\.id) == ["/"])
        #expect(detail.diskIO == nil)
        #expect(!detail.diskIOPending)
        #expect(detail.bluetoothBatteries.isEmpty)
        #expect(detail.topCPUProcesses.isEmpty)
        #expect(!detail.processCPUPending)
        #expect(detail.topMemoryProcesses.map(\.id) == ["m1"])
    }

    @Test @MainActor func effectLevelConfigAndHardwareDetailRefreshUseConfiguredCadence() async throws {
        var config = PerformanceConfig()
        #expect(config.effectLevel == .standard)
        config.effectLevel = .vivid
        config.refreshInterval = .tenSeconds

        let decoded = try JSONDecoder().decode(PerformanceConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.effectLevel == .vivid)

        let legacy = try JSONDecoder().decode(PerformanceConfig.self, from: Data(#"{"enabled":true}"#.utf8))
        #expect(legacy.effectLevel == .standard)

        let monitor = PerformanceMonitor()
        defer { monitor.stop() }
        monitor.apply(config)
        #expect(monitor.effectLevel == .vivid)
        #expect(monitor.effectiveCadence(readsDetails: true) == monitor.effectiveCadence(readsDetails: false))

        var offConfig = config
        offConfig.effectLevel = .off
        monitor.apply(offConfig)
        #expect(monitor.effectLevel == .off)

        // 切换到硬件页（无 trendHistory）时仍应收到 detailSnapshot 更新，且切换过程中保持 pending 占位避免界面高度跳变。
        monitor.setDetailTab(.hardware)
        monitor.setMenuVisible(true)
        let deadline = ContinuousClock.now + .seconds(3)
        while monitor.detailSnapshot.sampledAt == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(monitor.detailSnapshot.sampledAt != nil)
        #expect(!monitor.detailSnapshot.volumes.isEmpty)

        var changeNotifications = 0
        let cancellable = monitor.objectWillChange.sink { changeNotifications += 1 }
        defer { cancellable.cancel() }

        monitor.setDetailTab(.processor)
        #expect(monitor.detailSnapshot.processCPUPending)
        #expect(monitor.detailSnapshot.cpuCoresPending)
        #expect(changeNotifications == 1)

        monitor.resetNetworkSessionTotals()
        #expect(changeNotifications == 2)

        // 即使进程 CPU/内存读数为 0，也不应过滤掉，排行应严格补足到上限数量（5 个）。
        let zeroSamples: [ProcessAggregator.RawProcessSample] = (1...6).map { (index: Int) -> ProcessAggregator.RawProcessSample in
            let path = "/usr/local/bin/worker-\(index)"
            let cpu: Double = index == 1 ? 3.2 : 0
            let mem: UInt64 = index == 6 ? 0 : UInt64(10_000_000) * UInt64(index)
            return ProcessAggregator.RawProcessSample(
                pid: pid_t(1000 + index),
                executablePath: path,
                cpuPercent: cpu,
                memoryBytes: mem
            )
        }
        let zeroResult = ProcessAggregator.aggregate(
            samples: zeroSamples,
            runningApps: [:],
            currentPID: 99999,
            logicalCPUCount: 8,
            limit: 5
        )
        #expect(zeroResult.topCPU.count == 5)
        #expect(zeroResult.topMemory.count == 5)

        let suiteName = "PrismKitTests.CPUHardwareProfile.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var detectCount = 0
        let firstProfile = CPUHardwareProfile.loadOrDetect(
            defaults: defaults,
            cacheKey: "profile",
            currentCoreCount: 10
        ) { count in
            detectCount += 1
            return CPUHardwareProfile(
                machineTitle: "Apple M4",
                logicalCPUCount: count,
                coreClusters: Array(repeating: .efficiency, count: 6) + Array(repeating: .performance, count: 4)
            )
        }
        let cachedProfile = CPUHardwareProfile.loadOrDetect(
            defaults: defaults,
            cacheKey: "profile",
            currentCoreCount: 10
        ) { count in
            detectCount += 1
            return CPUHardwareProfile(machineTitle: "Other", logicalCPUCount: count, coreClusters: [])
        }
        #expect(detectCount == 1)
        #expect(cachedProfile == firstProfile)
        #expect(cachedProfile.placeholderCores.count == 10)

        let invalidated = CPUHardwareProfile.loadOrDetect(
            defaults: defaults,
            cacheKey: "profile",
            currentCoreCount: 12
        ) { count in
            detectCount += 1
            return CPUHardwareProfile(
                machineTitle: "Apple M4 Pro",
                logicalCPUCount: count,
                coreClusters: Array(repeating: .efficiency, count: 4) + Array(repeating: .performance, count: 8)
            )
        }
        #expect(detectCount == 2)
        #expect(invalidated.logicalCPUCount == 12)
        #expect(invalidated.placeholderCores.count == 12)
    }

    @Test @MainActor func processAggregatorDefaultsToSixAndPopoverLayoutExpandsNaturally() {
        #expect(ProcessAggregator.defaultLimit == 6)
        #expect(PerformancePopoverView.overviewProcessLimit == 6)
        #expect(PerformancePopoverView.detailProcessLimit == 5)

        let sevenSamples: [ProcessAggregator.RawProcessSample] = (1...7).map { (index: Int) -> ProcessAggregator.RawProcessSample in
            let path = "/usr/local/bin/app-\(index)"
            let cpu: Double = index <= 2 ? Double(10 - index) : 0
            let mem: UInt64 = index == 7 ? 0 : UInt64(index * 10_000_000)
            return ProcessAggregator.RawProcessSample(
                pid: pid_t(2000 + index),
                executablePath: path,
                cpuPercent: cpu,
                memoryBytes: mem
            )
        }
        let defaultAggregated = ProcessAggregator.aggregate(
            samples: sevenSamples,
            runningApps: [:],
            currentPID: 99999,
            logicalCPUCount: 8
        )
        #expect(defaultAggregated.topCPU.count == 6)
        #expect(defaultAggregated.topMemory.count == 6)

        // 14 寸常见可用高度下，未展开的常规页应完整展示，不被 460pt 截断。
        let laptopVisible = CGRect(x: 0, y: 60, width: 1512, height: 880)
        let laptopAnchor = CGRect(x: 1200, y: 940, width: 80, height: 24)
        let overviewLayout = PerformancePopoverController.resolveLayoutMetrics(
            visibleFrame: laptopVisible,
            anchorRect: laptopAnchor,
            headerHeight: 96,
            contentHeight: 492,
            isExpanded: false,
            collapsedBodyHeight: nil
        )
        #expect(overviewLayout.bodyHeight == 492)
        #expect(overviewLayout.panelHeight == 588)
        #expect(!overviewLayout.needsScrolling)

        let hardwareLayout = PerformancePopoverController.resolveLayoutMetrics(
            visibleFrame: laptopVisible,
            anchorRect: laptopAnchor,
            headerHeight: 96,
            contentHeight: 560,
            isExpanded: false,
            collapsedBodyHeight: nil
        )
        #expect(hardwareLayout.bodyHeight == 560)
        #expect(hardwareLayout.panelHeight == 656)
        #expect(!hardwareLayout.needsScrolling)

        // 较矮屏幕上超出可用高度的未展开页应紧贴屏幕余量并允许滚动。
        let compactVisible = CGRect(x: 0, y: 60, width: 1280, height: 720)
        let compactAnchor = CGRect(x: 1000, y: 780, width: 80, height: 24)
        let compactLayout = PerformancePopoverController.resolveLayoutMetrics(
            visibleFrame: compactVisible,
            anchorRect: compactAnchor,
            headerHeight: 96,
            contentHeight: 700,
            isExpanded: false,
            collapsedBodyHeight: nil
        )
        // desiredTop = 774, availableBelowAnchor = 774 - (60 + 12) = 702, maxPanelHeight = min(704, 702) = 702
        #expect(compactLayout.panelHeight == 702)
        #expect(compactLayout.bodyHeight == 606)
        #expect(compactLayout.needsScrolling)

        // 大屏下展开监听端口或全部传感器：适度内容直接完整展开，超长列表适度向下延伸后再滚动。
        let largeVisible = CGRect(x: 0, y: 60, width: 2560, height: 1350)
        let largeAnchor = CGRect(x: 2000, y: 1410, width: 80, height: 24)
        let moderateNetworkExpanded = PerformancePopoverController.resolveLayoutMetrics(
            visibleFrame: largeVisible,
            anchorRect: largeAnchor,
            headerHeight: 96,
            contentHeight: 540,
            isExpanded: true,
            collapsedBodyHeight: 380
        )
        #expect(moderateNetworkExpanded.bodyHeight == 540)
        #expect(!moderateNetworkExpanded.needsScrolling)

        let longNetworkExpanded = PerformancePopoverController.resolveLayoutMetrics(
            visibleFrame: largeVisible,
            anchorRect: largeAnchor,
            headerHeight: 96,
            contentHeight: 1100,
            isExpanded: true,
            collapsedBodyHeight: 380
        )
        #expect(longNetworkExpanded.maxBodyHeight == 640)
        #expect(longNetworkExpanded.bodyHeight == 640)
        #expect(longNetworkExpanded.needsScrolling)

        let moderateHardwareExpanded = PerformancePopoverController.resolveLayoutMetrics(
            visibleFrame: largeVisible,
            anchorRect: largeAnchor,
            headerHeight: 96,
            contentHeight: 700,
            isExpanded: true,
            collapsedBodyHeight: 540
        )
        #expect(moderateHardwareExpanded.bodyHeight == 700)
        #expect(!moderateHardwareExpanded.needsScrolling)

        let longHardwareExpanded = PerformancePopoverController.resolveLayoutMetrics(
            visibleFrame: largeVisible,
            anchorRect: largeAnchor,
            headerHeight: 96,
            contentHeight: 960,
            isExpanded: true,
            collapsedBodyHeight: 540
        )
        #expect(longHardwareExpanded.maxBodyHeight == 760)
        #expect(longHardwareExpanded.bodyHeight == 760)
        #expect(longHardwareExpanded.needsScrolling)
    }

    @Test @MainActor func textNetworkColumnFitsThreeDigitSpeedsWithoutClipping() throws {
        PerformanceMenuBarImage.prepareForBackgroundRendering()
        var config = PerformanceConfig()
        config.cpu = false
        config.gpu = false
        config.memory = false
        config.temperature = false
        config.network = true
        config.menuBarStyle = .text
        config.hideBrandIcon = true

        #expect(PerformanceMenuBarImage.width(for: config) == 41)

        let speedPairs: [(upload: Double, download: Double)] = [
            (313 * 1024, 999 * 1_048_576),
            (9.9 * 1_048_576, 999 * 1_073_741_824),
        ]

        let renderer = PerformanceMenuBarLayerRenderer()
        let cgRenderer = PerformanceMenuBarRenderer()
        for pair in speedPairs {
            let snapshot = PerformanceSnapshot(
                network: NetworkUsage(downloadBytesPerSecond: pair.download, uploadBytesPerSecond: pair.upload)
            )
            let update = try #require(renderer.renderIncremental(
                snapshot: snapshot,
                configuration: config,
                needsAttention: false,
                tint: .darkMenuBar,
                scale: 2,
                brandCG: nil,
                emitStatic: true
            ))
            let staticLayer = try #require(update.staticLayer)
            #expect(staticLayer.size == NSSize(width: 41, height: 22))
            let slot = try #require(staticLayer.slots.first)
            #expect(slot.frame.width == 41)
            let patch = try #require(update.patches.first)
            let surface = try #require(patch.contents as? IOSurface)

            #expect(surface.lock(options: .readOnly, seed: nil) == KERN_SUCCESS)
            var hasInk = false
            var leftEdgeClean = true
            var rightEdgeClean = true
            do {
                let bytes = surface.baseAddress.assumingMemoryBound(to: UInt8.self)
                let stride = surface.bytesPerRow
                for py in 0..<surface.height {
                    let row = py * stride
                    if bytes[row + 3] != 0 {
                        leftEdgeClean = false
                    }
                    if bytes[row + (surface.width - 1) * 4 + 3] != 0 {
                        rightEdgeClean = false
                    }
                    for px in 0..<surface.width where bytes[row + px * 4 + 3] != 0 {
                        hasInk = true
                    }
                }
                surface.unlock(options: .readOnly, seed: nil)
            }
            #expect(hasInk)
            #expect(leftEdgeClean)
            #expect(rightEdgeClean)

            let full = try #require(PerformanceMenuBarImage.makeCGImage(
                snapshot: snapshot,
                configuration: config,
                needsAttention: false,
                tint: .darkMenuBar,
                scale: 2,
                brandCG: nil,
                renderer: cgRenderer
            ))
            #expect(full.size == NSSize(width: 41, height: 22))
            let data = try #require(full.image.dataProvider?.data as Data?)
            let fullStride = full.image.bytesPerRow
            let gapPx = 15
            var gapClean = true
            for py in 0..<full.image.height {
                let alpha = data[py * fullStride + gapPx * 4 + 3]
                if alpha != 0 {
                    gapClean = false
                    break
                }
            }
            #expect(gapClean)
        }

        // 常见与空闲网速下，箭头紧贴速率文字且居中分布，不出现旧版左挂空隙。
        for (upload, download) in [(17.0 * 1024, 25.0 * 1024), (0.0, 0.0)] {
            let snap = PerformanceSnapshot(
                network: NetworkUsage(downloadBytesPerSecond: download, uploadBytesPerSecond: upload)
            )
            let rendered = try #require(PerformanceMenuBarImage.makeCGImage(
                snapshot: snap,
                configuration: config,
                needsAttention: false,
                tint: .darkMenuBar,
                scale: 2,
                brandCG: nil,
                renderer: cgRenderer
            ))
            let data = try #require(rendered.image.dataProvider?.data as Data?)
            let stride = rendered.image.bytesPerRow
            var runs: [(minX: Int, maxX: Int)] = []
            var runStart: Int?
            for px in 0..<rendered.image.width {
                let colHasInk = (0..<rendered.image.height).contains { py in
                    data[py * stride + px * 4 + 3] != 0
                }
                if colHasInk && runStart == nil {
                    runStart = px
                } else if !colHasInk, let start = runStart {
                    runs.append((start, px - 1))
                    runStart = nil
                }
            }
            if let start = runStart {
                runs.append((start, rendered.image.width - 1))
            }
            #expect(runs.count >= 2)
            if runs.count >= 2 {
                let arrowToSpeedGap = runs[1].minX - runs[0].maxX - 1
                #expect(arrowToSpeedGap <= 8)
            }
        }

        // 文字标签与双行网速保持同一垂直视觉中心（2x 下偏差 <= 3px 即 <= 1.5pt）。
        var combinedConfig = config
        combinedConfig.cpu = true
        let alignedSnap = PerformanceSnapshot(
            cpu: 8,
            network: NetworkUsage(downloadBytesPerSecond: 25 * 1024, uploadBytesPerSecond: 17 * 1024)
        )
        let alignedImage = try #require(PerformanceMenuBarImage.makeCGImage(
            snapshot: alignedSnap,
            configuration: combinedConfig,
            needsAttention: false,
            tint: .darkMenuBar,
            scale: 2,
            brandCG: nil,
            renderer: cgRenderer
        ))
        let alignedData = try #require(alignedImage.image.dataProvider?.data as Data?)
        let alignedStride = alignedImage.image.bytesPerRow
        func verticalCenter(xRange: Range<Int>) -> Double? {
            var minY = Int.max
            var maxY = Int.min
            for py in 0..<alignedImage.image.height {
                for px in xRange where alignedData[py * alignedStride + px * 4 + 3] != 0 {
                    minY = min(minY, py)
                    maxY = max(maxY, py)
                }
            }
            guard minY <= maxY else { return nil }
            return Double(minY + maxY) / 2.0
        }
        let cpuCenterY = try #require(verticalCenter(xRange: 0..<58))
        let netCenterY = try #require(verticalCenter(xRange: 60..<142))
        #expect(abs(cpuCenterY - netCenterY) <= 3.0)
    }

    @Test func appNetworkTrafficParserHandlesNettopCSVAndDeltaFraming() throws {
        #expect(AppNetworkTrafficStreamParser.isHeaderLine(",bytes_in,bytes_out,"))
        #expect(!AppNetworkTrafficStreamParser.isHeaderLine("WeChat.979,10,20,"))

        let withCommaAndDot = try #require(
            AppNetworkTrafficStreamParser.parseNettopLine("Foo, Bar.Helper.456,300,400,\r")
        )
        #expect(withCommaAndDot == .init(pid: 456, fallbackName: "Foo, Bar.Helper", bytesIn: 300, bytesOut: 400))

        let withoutTrailingComma = try #require(
            AppNetworkTrafficStreamParser.parseNettopLine("Safari.123,2048,100")
        )
        #expect(withoutTrailingComma == .init(pid: 123, fallbackName: "Safari", bytesIn: 2048, bytesOut: 100))

        #expect(AppNetworkTrafficStreamParser.parseNettopLine("idle.1,0,0,") == nil)

        var parser = AppNetworkTrafficStreamParser(nominalInterval: 1.0)
        // Sample 1 为累计基准，不应发射且不产生待 flush 样本。
        let firstCompleted = parser.append(
            chunk: ",bytes_in,bytes_out,\r\nWeChat.979,999999,888888,\r\n",
            at: 10.0
        )
        #expect(firstCompleted.isEmpty)
        #expect(!parser.hasPendingUnflushedSample)
        #expect(parser.flushCurrentSample() == nil)

        // Sample 2 拆成两段（含 \r 与 \n 跨块切分）后 flush。
        let part1 = parser.append(chunk: ",bytes_in,bytes_out,\r\nWeChat.97", at: 11.25)
        #expect(part1.isEmpty)
        let part2 = parser.append(chunk: "9,1250,250,\r", at: 11.25)
        #expect(part2.isEmpty)
        let part3 = parser.append(chunk: "\nidle.1,0,0,\r\n", at: 11.25)
        #expect(part3.isEmpty)
        #expect(parser.hasPendingUnflushedSample)

        let flushedSecond = parser.flushCurrentSample()
        let secondSample = try #require(flushedSecond)
        #expect(abs(secondSample.elapsed - 1.25) < 0.001)
        #expect(secondSample.rows == [
            .init(pid: 979, fallbackName: "WeChat", bytesIn: 1250, bytesOut: 250),
        ])
        #expect(!parser.hasPendingUnflushedSample)

        // Sample 3 全为 0 流量时仍应发射空列表以清空旧速率。
        let beforeThird = parser.append(chunk: ",bytes_in,bytes_out,\r\nWeChat.979,0,0,\r\n", at: 12.25)
        #expect(beforeThird.isEmpty)
        let flushedThird = parser.flushCurrentSample()
        let thirdSample = try #require(flushedThird)
        #expect(thirdSample.rows.isEmpty)
        #expect(abs(thirdSample.elapsed - 1.0) < 0.001)
    }

    @Test func appNetworkTrafficAggregatorMergesHelpersSortsAndCaps() {
        let runningApps: [pid_t: RunningAppMeta] = [
            100: RunningAppMeta(
                pid: 100,
                localizedName: "Google Chrome",
                bundleIdentifier: "com.google.Chrome",
                bundlePath: "/Applications/Google Chrome.app",
                isRegularOrAccessory: true
            ),
        ]

        let samples: [AppNetworkTrafficAggregator.RawProcessTrafficSample] = [
            .init(
                pid: 101,
                fallbackName: "Google Chrome H",
                executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper",
                downloadBytesPerSecond: 1_500,
                uploadBytesPerSecond: 300
            ),
            .init(
                pid: 100,
                fallbackName: "Google Chrome",
                executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                downloadBytesPerSecond: 500,
                uploadBytesPerSecond: 200
            ),
            .init(
                pid: 200,
                fallbackName: "cloudflared",
                executablePath: nil,
                downloadBytesPerSecond: 4_000,
                uploadBytesPerSecond: 1_000
            ),
            .init(
                pid: 300,
                fallbackName: "tiny",
                executablePath: nil,
                downloadBytesPerSecond: 0.4,
                uploadBytesPerSecond: 0.4
            ),
            .init(
                pid: 400,
                fallbackName: "aria2c",
                executablePath: "/opt/homebrew/bin/aria2c",
                downloadBytesPerSecond: 800,
                uploadBytesPerSecond: 100
            ),
        ]

        let aggregated = AppNetworkTrafficAggregator.aggregate(
            samples: samples,
            runningApps: runningApps,
            limit: 2
        )

        #expect(aggregated.count == 2)
        #expect(aggregated[0].name == "cloudflared")
        #expect(aggregated[0].downloadBytesPerSecond == 4_000)
        #expect(aggregated[0].uploadBytesPerSecond == 1_000)
        #expect(aggregated[0].processCount == 1)

        #expect(aggregated[1].name == "Google Chrome")
        #expect(aggregated[1].bundleIdentifier == "com.google.Chrome")
        #expect(aggregated[1].bundlePath == "/Applications/Google Chrome.app")
        #expect(aggregated[1].primaryPID == 100)
        #expect(aggregated[1].pids == [101, 100])
        #expect(aggregated[1].processCount == 2)
        #expect(aggregated[1].downloadBytesPerSecond == 2_000)
        #expect(aggregated[1].uploadBytesPerSecond == 500)
    }

    @Test func appNetworkTrafficWindowAccumulatorSumsDeltasAndResetsOnConsume() throws {
        var accumulator = AppNetworkTrafficWindowAccumulator()
        #expect(!accumulator.hasSamples)
        #expect(accumulator.consume() == nil)

        accumulator.add(.init(
            rows: [.init(pid: 100, fallbackName: "", bytesIn: 1_000, bytesOut: 200)],
            elapsed: 1.0
        ))
        accumulator.add(.init(
            rows: [.init(pid: 100, fallbackName: "Safari", bytesIn: 2_500, bytesOut: 800)],
            elapsed: 1.5
        ))
        // 空闲采样帧仍应计入总窗口耗时，保证平均速率准确反映整段刷新周期。
        accumulator.add(.init(rows: [], elapsed: 2.5))
        #expect(accumulator.hasSamples)

        let consumed = accumulator.consume()
        let window = try #require(consumed)
        #expect(abs(window.elapsed - 5.0) < 0.001)
        #expect(window.rows == [
            .init(pid: 100, fallbackName: "Safari", bytesIn: 3_500, bytesOut: 1_000),
        ])
        #expect(!accumulator.hasSamples)
        #expect(accumulator.consume() == nil)
    }

    @Test func chipTemperatureAveragesActiveCoreSensorsAndExcludesHotspotPeaks() throws {
        #expect(ChipTemperatureReader.isPeakOrAggregateKey("TCMz"))
        #expect(ChipTemperatureReader.isPeakOrAggregateKey("TCMb"))
        #expect(ChipTemperatureReader.isPeakOrAggregateKey("Tpx9"))
        #expect(ChipTemperatureReader.isPeakOrAggregateKey("Tex1"))
        #expect(!ChipTemperatureReader.isPeakOrAggregateKey("Tp01"))
        #expect(!ChipTemperatureReader.isPeakOrAggregateKey("Te05"))

        #expect(ChipTemperatureReader.isAverageableCPUKey("Tp01"))
        #expect(ChipTemperatureReader.isAverageableCPUKey("Te05"))
        #expect(ChipTemperatureReader.isAverageableCPUKey("TC0c"))
        #expect(!ChipTemperatureReader.isAverageableCPUKey("TCMz"))
        #expect(!ChipTemperatureReader.isAverageableCPUKey("Tg1l"))
        #expect(!ChipTemperatureReader.isAverageableCPUKey("Tf14"))

        #expect(ChipTemperatureReader.isGPUKey("Tg1l"))
        #expect(ChipTemperatureReader.isGPUKey("TG0D"))
        #expect(ChipTemperatureReader.isGPUKey("Tf14"))
        #expect(!ChipTemperatureReader.isGPUKey("Tp0Y"))

        // 过滤休眠（< 10°C）与异常（> 125°C）值后按算术平均计算。
        let avg = try #require(ChipTemperatureReader.averageCelsius([0, 4.5, 60, 70, 80, 140, .nan]))
        #expect(abs(avg - 70.0) < 0.001)
        #expect(ChipTemperatureReader.averageCelsius([0, 5, 130]) == nil)
    }

    @Test func fanControlPresetCycleTargetRPMAndCommandParsing() throws {
        #expect(FanSpeedPreset.auto.next == .low)
        #expect(FanSpeedPreset.low.next == .medium)
        #expect(FanSpeedPreset.medium.next == .high)
        #expect(FanSpeedPreset.high.next == .auto)

        #expect(FanSpeedPreset.targetRPM(for: .auto, minRPM: 1350, maxRPM: 5777) == nil)
        #expect(FanSpeedPreset.targetRPM(for: .low, minRPM: 1350, maxRPM: 5777) == 2899)
        #expect(FanSpeedPreset.targetRPM(for: .medium, minRPM: 1350, maxRPM: 5777) == 4228)
        #expect(FanSpeedPreset.targetRPM(for: .high, minRPM: 1350, maxRPM: 5777) == 5777)
        #expect(FanSpeedPreset.targetRPM(for: .low, minRPM: 3000, maxRPM: 2000) == nil)

        #expect(FanControlCommand.parse("PING\n") == .ping)
        #expect(FanControlCommand.parse("STATUS\n") == .status)
        #expect(FanControlCommand.status.wireLine == "STATUS\n")
        #expect(FanControlCommand.parse("LEVEL 1\n") == .setPreset(.low))
        #expect(FanControlCommand.parse("LEVEL 2") == .setPreset(.medium))
        #expect(FanControlCommand.parse("LEVEL 3\r\n") == .setPreset(.high))
        #expect(FanControlCommand.parse("AUTO\n") == .setPreset(.auto))
        #expect(FanControlCommand.parse("QUIT\n") == .quit)
        #expect(FanControlCommand.parse("LEVEL 4\n") == nil)
        #expect(FanControlCommand.parse("rm -rf /\n") == nil)

        #expect(FanControlManager.parseStatusReply("UNLOCKING") == .unlocking)
        #expect(FanControlManager.parseStatusReply("APPLIED 0") == .applied(.auto))
        #expect(FanControlManager.parseStatusReply("APPLIED 2") == .applied(.medium))
        #expect(FanControlManager.parseStatusReply("FAILED") == .failed)
        #expect(FanControlManager.parseStatusReply("UNKNOWN") == nil)
        #expect(FanControlManager.parseStatusReply(nil) == nil)

        #expect(FanControlDaemon.isDaemonInvocation(["PrismKit", "--fan-daemon"]))
        #expect(!FanControlDaemon.isDaemonInvocation(["PrismKit", "--help"]))

        let execPath = "/Applications/PrismKit.app/Contents/MacOS/PrismKit"
        let plistXML = FanControlDaemon.renderLaunchdPlist(executablePath: execPath)
        let plistData = try #require(plistXML.data(using: .utf8))
        let parsedPlist = try #require(
            try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]
        )
        #expect(parsedPlist["Label"] as? String == FanControlDaemon.label)
        #expect(parsedPlist["ProgramArguments"] as? [String] == [execPath, FanControlDaemon.argument])
        #expect(parsedPlist["RunAtLoad"] as? Bool == false)
        #expect(parsedPlist["KeepAlive"] as? Bool == false)
        #expect(parsedPlist["ThrottleInterval"] as? Int == 1)
        let sockets = try #require(parsedPlist["Sockets"] as? [String: Any])
        let listener = try #require(sockets[FanControlDaemon.socketKey] as? [String: Any])
        #expect(listener["SockPathName"] as? String == FanControlDaemon.socketPath)
        #expect(listener["SockPathMode"] as? Int == 438)
        #expect(FanControlDaemon.isPlistDataMatching(plistData, executablePath: execPath))
        #expect(!FanControlDaemon.isPlistDataMatching(plistData, executablePath: "/tmp/Other.app/Contents/MacOS/PrismKit"))

        let specialPath = "/tmp/A&B's \"App\" <Test>/PrismKit"
        let specialData = try #require(FanControlDaemon.renderLaunchdPlist(executablePath: specialPath).data(using: .utf8))
        #expect(FanControlDaemon.isPlistDataMatching(specialData, executablePath: specialPath))

        #expect(FanControlManager.classifyOsascriptFailure(stderr: "0:17: execution error: 用户已取消。 (-128)") == .cancelled)
        #expect(FanControlManager.classifyOsascriptFailure(stderr: "execution error: User canceled. (-128)") == .cancelled)
        #expect(FanControlManager.classifyOsascriptFailure(stderr: "launchctl failed: 5") == .installFailed)
    }

    @Test func memoryProcessCandidateSelectionCapsAtConfiguredLimit() {
        #expect(SystemDetailSampler.maxMemoryProcessCandidates == 96)

        let overLimit = Array(0..<150)
        let capped = SystemDetailSampler.selectMemoryProcessCandidates(overLimit)
        #expect(capped.count == SystemDetailSampler.maxMemoryProcessCandidates)
        #expect(Array(capped) == Array(0..<96))

        let exact = Array(0..<96)
        #expect(Array(SystemDetailSampler.selectMemoryProcessCandidates(exact)) == exact)

        let underLimit = Array(0..<32)
        #expect(Array(SystemDetailSampler.selectMemoryProcessCandidates(underLimit)) == underLimit)

        #expect(SystemDetailSampler.selectMemoryProcessCandidates(overLimit, limit: -5).isEmpty)
    }
}
