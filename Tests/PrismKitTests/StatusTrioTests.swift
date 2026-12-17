// SPDX-License-Identifier: MIT

import AppKit
import CoreAudio
import CoreWLAN
import Foundation
import IOBluetooth
import Testing
@testable import PrismKit

@Suite("状态三合一")
struct StatusTrioTests {
    // MARK: - Config

    @Test func configDefaultsAndBackwardCompatDecode() throws {
        let empty = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        #expect(empty.statusTrio.enabled == true)
        #expect(empty.statusTrio.placement == .standalone)
        #expect(empty.statusTrio.popoverEnabled == true)
        #expect(empty.statusTrio.monitorBarIndex == 0)
        #expect(empty.statusTrio.isStandaloneVisible == true)
        #expect(empty.statusTrio.isIntegratedWithMonitor == false)
        #expect(empty.statusTrio.showsPopoverOnClick == true)
        #expect(empty.statusTrio.iconStyle == .ring)
        #expect(empty.statusTrio.iconSize == .medium)
        #expect(empty.statusTrio.colorMode == .semantic)
        #expect(empty.statusTrio.volumeScrollStep == 5)
        #expect(empty.statusTrio.visibleSections == StatusTrioSection.allCases)

        let rawPartial = Data(#"{"statusTrio":{"enabled":false,"placement":"integratedWithMonitor","popoverEnabled":false,"iconStyle":"capsule","volumeScrollStep":8,"showBluetoothSection":false,"sectionOrder":["battery","wifi","battery"]}}"#.utf8)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: rawPartial)
        #expect(decoded.statusTrio.enabled == false)
        #expect(decoded.statusTrio.placement == .integratedWithMonitor)
        #expect(decoded.statusTrio.popoverEnabled == false)
        #expect(decoded.statusTrio.monitorBarIndex == 0)
        #expect(decoded.statusTrio.isIntegratedWithMonitor == false)
        #expect(decoded.statusTrio.iconStyle == .capsule)
        #expect(decoded.statusTrio.volumeScrollStep == 10)
        #expect(decoded.statusTrio.sectionOrder == [.battery, .wifi, .audio, .bluetooth])
        #expect(decoded.statusTrio.visibleSections == [.battery, .wifi, .audio])

        let clampedRaw = Data(#"{"statusTrio":{"monitorBarIndex":99}}"#.utf8)
        let clamped = try JSONDecoder().decode(AppConfig.self, from: clampedRaw)
        #expect(clamped.statusTrio.monitorBarIndex == PerformanceMetric.allCases.count)

        let negativeRaw = Data(#"{"statusTrio":{"monitorBarIndex":-4}}"#.utf8)
        let negativeDecoded = try JSONDecoder().decode(AppConfig.self, from: negativeRaw)
        #expect(negativeDecoded.statusTrio.monitorBarIndex == 0)

        var integrated = StatusTrioConfig()
        integrated.placement = .integratedWithMonitor
        #expect(integrated.isIntegratedWithMonitor == true)
        #expect(integrated.isStandaloneVisible == false)
        #expect(integrated.showsPopoverOnClick == false)

        var noPopover = StatusTrioConfig()
        noPopover.popoverEnabled = false
        #expect(noPopover.isStandaloneVisible == true)
        #expect(noPopover.showsPopoverOnClick == false)
    }

    @Test func configSectionReorderingAndRoundTrip() throws {
        var config = StatusTrioConfig()
        config.moveSection(.battery, offset: -1)
        #expect(config.sectionOrder == [.audio, .wifi, .battery, .bluetooth])

        config.moveSections(from: IndexSet(integer: 2), to: 0)
        #expect(config.sectionOrder == [.battery, .audio, .wifi, .bluetooth])

        config.setSectionEnabled(.wifi, false)
        #expect(config.visibleSections == [.battery, .audio, .bluetooth])

        var app = AppConfig()
        app.statusTrio = config
        let encoded = try JSONEncoder().encode(app)
        let roundTrip = try JSONDecoder().decode(AppConfig.self, from: encoded)
        #expect(roundTrip.statusTrio == config)
    }

    @Test func integratedMonitorOrderingAndStepping() {
        var perf = PerformanceConfig() // cpu=true, gpu=false, memory=true, temperature=false, network=false
        var trio = StatusTrioConfig()
        trio.placement = .integratedWithMonitor

        // 默认位于最左侧
        let initialEntries = StatusTrioConfig.combinedMonitorOrder(
            performanceOrder: perf.order,
            trioIndex: trio.monitorBarIndex
        )
        #expect(initialEntries == [
            .statusTrio,
            .metric(.cpu), .metric(.gpu), .metric(.memory), .metric(.temperature), .metric(.network),
        ])
        #expect(trio.activeInsertIndex(in: perf) == 0)
        #expect(trio.visibleMonitorPosition(in: perf) == 0)
        #expect(StatusTrioConfig.visibleMonitorSlotCount(in: perf) == 2)

        // split 还原一致，且缺省 statusTrio 时回落到最左 (0)
        let split = StatusTrioConfig.splitCombinedMonitorOrder(initialEntries)
        #expect(split.performanceOrder == PerformanceMetric.allCases)
        #expect(split.trioIndex == 0)
        let missingTrio = StatusTrioConfig.splitCombinedMonitorOrder([.metric(.memory), .metric(.cpu)])
        #expect(missingTrio.performanceOrder == [.memory, .cpu, .gpu, .temperature, .network])
        #expect(missingTrio.trioIndex == 0)

        // 向右移动 1 位与拖拽移动
        StatusTrioConfig.moveCombinedMonitorEntry(.statusTrio, offset: 1, performance: &perf, statusTrio: &trio)
        #expect(trio.monitorBarIndex == 1)
        #expect(trio.activeInsertIndex(in: perf) == 1)

        StatusTrioConfig.moveCombinedMonitorEntries(
            from: IndexSet(integer: 3), // .memory
            to: 0,
            performance: &perf,
            statusTrio: &trio
        )
        #expect(perf.order == [.memory, .cpu, .gpu, .temperature, .network])
        #expect(trio.monitorBarIndex == 2) // 位于 memory(0), cpu(1) 右侧

        // visible 步进跳过未勾选指标
        let sparsePerf = PerformanceConfig() // cpu, memory enabled
        var sparseTrio = StatusTrioConfig()
        sparseTrio.placement = .integratedWithMonitor
        sparseTrio.stepVisibleMonitorPosition(offset: 1, in: sparsePerf)
        #expect(sparseTrio.activeInsertIndex(in: sparsePerf) == 1)
        sparseTrio.stepVisibleMonitorPosition(offset: 1, in: sparsePerf)
        #expect(sparseTrio.activeInsertIndex(in: sparsePerf) == 2)
        sparseTrio.stepVisibleMonitorPosition(offset: 1, in: sparsePerf) // 已在最右保持不变
        #expect(sparseTrio.activeInsertIndex(in: sparsePerf) == 2)
        sparseTrio.stepVisibleMonitorPosition(offset: -1, in: sparsePerf)
        #expect(sparseTrio.activeInsertIndex(in: sparsePerf) == 1)
        sparseTrio.stepVisibleMonitorPosition(offset: -1, in: sparsePerf)
        #expect(sparseTrio.activeInsertIndex(in: sparsePerf) == 0)

        // 图标模式合并 CPU+GPU 时只占 1 个可视槽位
        var combinedPerf = PerformanceConfig()
        combinedPerf.gpu = true
        combinedPerf.menuBarStyle = .icons
        combinedPerf.combineProcessors = true
        #expect(StatusTrioConfig.visibleMonitorSlotCount(in: combinedPerf) == 2) // (CPU+GPU), Memory
        var combinedTrio = StatusTrioConfig()
        combinedTrio.placement = .integratedWithMonitor
        combinedTrio.stepVisibleMonitorPosition(offset: 1, in: combinedPerf)
        #expect(combinedTrio.visibleMonitorPosition(in: combinedPerf) == 1)
        combinedTrio.stepVisibleMonitorPosition(offset: 1, in: combinedPerf)
        #expect(combinedTrio.visibleMonitorPosition(in: combinedPerf) == 2)
        combinedTrio.stepVisibleMonitorPosition(offset: -1, in: combinedPerf)
        #expect(combinedTrio.visibleMonitorPosition(in: combinedPerf) == 1)
        combinedTrio.stepVisibleMonitorPosition(offset: -1, in: combinedPerf)
        #expect(combinedTrio.visibleMonitorPosition(in: combinedPerf) == 0)
    }

    @Test func integratedMenuBarLayoutAndHitTesting() {
        var snapshot = PerformanceSnapshot()
        snapshot.cpu = 32
        snapshot.gpu = 18
        snapshot.memory = MemoryUsage(used: 16 * 1_073_741_824, total: 32 * 1_073_741_824)
        snapshot.temperature = 52
        snapshot.network = NetworkUsage(downloadBytesPerSecond: 1_250_000, uploadBytesPerSecond: 120_000)

        // 1. 文字样式：左 / 中 / 右 三个位置
        let textConfig = PerformanceConfig() // cpu, memory (width = 59)
        let trioWidth: CGFloat = 21
        let spacing = StatusMenu.trioSpacing

        let leftSlot = PerformanceMenuBarImage.MenuBarTrioSlot(insertIndex: 0, width: trioWidth, spacing: spacing)
        let middleSlot = PerformanceMenuBarImage.MenuBarTrioSlot(insertIndex: 1, width: trioWidth, spacing: spacing)
        let rightSlot = PerformanceMenuBarImage.MenuBarTrioSlot(insertIndex: 2, width: trioWidth, spacing: spacing)

        #expect(PerformanceMenuBarImage.width(for: textConfig, trioSlot: leftSlot) == 59 + spacing + trioWidth)
        #expect(PerformanceMenuBarImage.trioOriginX(for: textConfig, trioSlot: leftSlot) == 0)
        #expect(PerformanceMenuBarImage.metric(atX: 10, configuration: textConfig, trioSlot: leftSlot) == nil)
        #expect(PerformanceMenuBarImage.metric(atX: 23, configuration: textConfig, trioSlot: leftSlot) == nil) // 4pt 间距
        #expect(PerformanceMenuBarImage.metric(atX: 30, configuration: textConfig, trioSlot: leftSlot) == .cpu)
        #expect(PerformanceMenuBarImage.metric(atX: 65, configuration: textConfig, trioSlot: leftSlot) == .memory)

        // 中间插入：两侧都有 4pt 间距 (29 + 4 + 21 + 4 + 29 = 87)
        #expect(PerformanceMenuBarImage.width(for: textConfig, trioSlot: middleSlot) == 87)
        #expect(PerformanceMenuBarImage.trioOriginX(for: textConfig, trioSlot: middleSlot) == 33)
        #expect(PerformanceMenuBarImage.metric(atX: 15, configuration: textConfig, trioSlot: middleSlot) == .cpu)
        #expect(PerformanceMenuBarImage.metric(atX: 45, configuration: textConfig, trioSlot: middleSlot) == nil)
        #expect(PerformanceMenuBarImage.metric(atX: 75, configuration: textConfig, trioSlot: middleSlot) == .memory)

        #expect(PerformanceMenuBarImage.width(for: textConfig, trioSlot: rightSlot) == 59 + spacing + trioWidth)
        #expect(PerformanceMenuBarImage.trioOriginX(for: textConfig, trioSlot: rightSlot) == 59 + spacing)
        #expect(PerformanceMenuBarImage.metric(atX: 15, configuration: textConfig, trioSlot: rightSlot) == .cpu)
        #expect(PerformanceMenuBarImage.metric(atX: 45, configuration: textConfig, trioSlot: rightSlot) == .memory)
        #expect(PerformanceMenuBarImage.metric(atX: 75, configuration: textConfig, trioSlot: rightSlot) == nil)

        // Text render & incremental layer renderer
        let renderer = PerformanceMenuBarLayerRenderer()
        let textCG = PerformanceMenuBarImage.makeCGImage(
            snapshot: snapshot, configuration: textConfig, needsAttention: false,
            tint: .darkMenuBar, scale: 2, brandCG: nil, trioSlot: middleSlot
        )
        #expect(textCG?.size.width == 87)
        let textUpdate = renderer.renderIncremental(
            snapshot: snapshot, configuration: textConfig, needsAttention: false,
            tint: .darkMenuBar, scale: 2, brandCG: nil, emitStatic: true, trioSlot: middleSlot
        )
        #expect(textUpdate?.staticLayer?.size.width == 87)
        #expect(textUpdate?.staticLayer?.trioOriginX == 33)
        #expect(textUpdate?.patches.count == 2)

        // 2. 图标样式 + 合并处理器
        var iconsConfig = PerformanceConfig()
        iconsConfig.gpu = true
        iconsConfig.menuBarStyle = .icons
        iconsConfig.combineProcessors = true
        let baseIconsWidth = PerformanceMenuBarImage.width(for: iconsConfig)
        let iconLeft = PerformanceMenuBarImage.MenuBarTrioSlot(insertIndex: 0, width: trioWidth, spacing: spacing)
        let iconMid = PerformanceMenuBarImage.MenuBarTrioSlot(insertIndex: 2, width: trioWidth, spacing: spacing)
        #expect(PerformanceMenuBarImage.width(for: iconsConfig, trioSlot: iconLeft) == baseIconsWidth + spacing + trioWidth)
        #expect(PerformanceMenuBarImage.trioOriginX(for: iconsConfig, trioSlot: iconLeft) == 0)
        #expect(PerformanceMenuBarImage.trioOriginX(for: iconsConfig, trioSlot: iconMid) == PerformanceMenuBarGlyphs.width + spacing)
        let iconUpdate = renderer.renderIncremental(
            snapshot: snapshot, configuration: iconsConfig, needsAttention: false,
            tint: .darkMenuBar, scale: 2, brandCG: nil, emitStatic: false, trioSlot: iconMid
        )
        #expect(iconUpdate?.staticLayer?.trioOriginX == PerformanceMenuBarGlyphs.width + spacing)

        // 3. 折线走势样式（含 Trio 前后独立分列，且默认插槽不影响 trioSlot == nil）
        var trendConfig = PerformanceConfig()
        trendConfig.menuBarStyle = .trend
        trendConfig.temperature = true // cpu, memory, temperature
        let trendSlotLeft = PerformanceMenuBarImage.MenuBarTrioSlot(insertIndex: 0, width: trioWidth, spacing: spacing)
        let trendSlotMiddle = PerformanceMenuBarImage.MenuBarTrioSlot(insertIndex: 1, width: trioWidth, spacing: spacing)
        let trendCGLeft = PerformanceMenuBarImage.makeCGImage(
            snapshot: snapshot, configuration: trendConfig, needsAttention: false,
            tint: .darkMenuBar, scale: 2, brandCG: nil, trioSlot: trendSlotLeft
        )
        let trendCGMid = PerformanceMenuBarImage.makeCGImage(
            snapshot: snapshot, configuration: trendConfig, needsAttention: false,
            tint: .darkMenuBar, scale: 2, brandCG: nil, trioSlot: trendSlotMiddle
        )
        #expect(trendCGLeft != nil)
        #expect(trendCGMid != nil)
        #expect(PerformanceMenuBarImage.trioOriginX(for: trendConfig, trioSlot: trendSlotLeft) == 0)
        #expect(PerformanceMenuBarImage.trioOriginX(for: trendConfig, trioSlot: trendSlotMiddle) == 67 + spacing)
    }

    // MARK: - Icon Renderer

    private func pixelData(of image: CGImage) -> Data {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Data()
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Data(bytes)
    }

    private func nonTransparentPixelCount(in data: Data) -> Int {
        var count = 0
        var i = 3
        while i < data.count {
            if data[i] > 0 { count += 1 }
            i += 4
        }
        return count
    }

    @Test func iconSizesStayWithinMenuBarHeight() {
        for style in StatusTrioIconStyle.allCases {
            for size in StatusTrioIconSize.allCases {
                for hasBattery in [true, false] {
                    let s = StatusTrioIconRenderer.iconSize(style: style, size: size, hasBattery: hasBattery)
                    #expect(s.width >= 18)
                    #expect(s.height <= 22)
                }
            }
        }
        let withBattery = StatusTrioIconRenderer.iconSize(style: .capsule, size: .medium, hasBattery: true)
        let withoutBattery = StatusTrioIconRenderer.iconSize(style: .capsule, size: .medium, hasBattery: false)
        #expect(withoutBattery.width < withBattery.width)
    }

    @Test func iconRendererProducesDistinctNonEmptyImagesAcrossStates() throws {
        let baseState = StatusTrioIconState(
            style: .ring,
            size: .medium,
            colorMode: .semantic,
            hasBattery: true,
            batteryPercent: 78,
            isCharging: false,
            externalConnected: false,
            isLowPowerMode: false,
            connectionKind: .wifi,
            signalBars: 3,
            isBluetoothAudioActive: false,
            volume: 0.65,
            isOutputMuted: false
        )

        let baseCG = try #require(StatusTrioIconRenderer.renderCGImage(state: baseState, tint: .darkMenuBar, scale: 2))
        #expect(baseCG.width == 42)
        #expect(baseCG.height == 42)
        let baseData = pixelData(of: baseCG)
        #expect(nonTransparentPixelCount(in: baseData) > 40)

        var mutedState = baseState
        mutedState.isOutputMuted = true
        let mutedCG = try #require(StatusTrioIconRenderer.renderCGImage(state: mutedState, tint: .darkMenuBar, scale: 2))
        #expect(pixelData(of: mutedCG) != baseData)

        var btChargingState = baseState
        btChargingState.isCharging = true
        btChargingState.isBluetoothAudioActive = true
        let btCG = try #require(StatusTrioIconRenderer.renderCGImage(state: btChargingState, tint: .darkMenuBar, scale: 2))
        #expect(pixelData(of: btCG) != baseData)

        var desktopCapsule = baseState
        desktopCapsule.style = .capsule
        desktopCapsule.hasBattery = false
        desktopCapsule.connectionKind = .ethernet
        desktopCapsule.colorMode = .monochrome
        let capsuleCG = try #require(StatusTrioIconRenderer.renderCGImage(state: desktopCapsule, tint: .lightMenuBar, scale: 2))
        #expect(capsuleCG.width == 52)
        #expect(capsuleCG.height == 42)
        #expect(nonTransparentPixelCount(in: pixelData(of: capsuleCG)) > 30)
    }

    // MARK: - Scroll Accumulator

    @Test func scrollAccumulatorHandlesDiscreteAndTrackpadDeltas() {
        var acc = StatusTrioScrollAccumulator()
        #expect(acc.consume(deltaY: 1, hasPreciseDeltas: false, timestamp: 1.0) == 1)
        #expect(acc.consume(deltaY: -2, hasPreciseDeltas: false, timestamp: 1.1) == -1)

        #expect(acc.consume(deltaY: 5, hasPreciseDeltas: true, timestamp: 2.0) == 0)
        #expect(acc.consume(deltaY: 5, hasPreciseDeltas: true, timestamp: 2.05) == 0)
        #expect(acc.consume(deltaY: 5, hasPreciseDeltas: true, timestamp: 2.10) == 1)

        // 方向反转时立即清零残留累积
        #expect(acc.consume(deltaY: -4, hasPreciseDeltas: true, timestamp: 2.15) == 0)
        #expect(acc.consume(deltaY: -8, hasPreciseDeltas: true, timestamp: 2.20) == -1)

        // 超时后重新开始累积
        #expect(acc.consume(deltaY: 8, hasPreciseDeltas: true, timestamp: 2.25) == 0)
        #expect(acc.consume(deltaY: 8, hasPreciseDeltas: true, timestamp: 3.0) == 0)
        #expect(acc.consume(deltaY: 5, hasPreciseDeltas: true, timestamp: 3.05) == 1)
    }

    // MARK: - Network Helpers

    @Test func networkSignalBarsAndSorting() {
        #expect(StatusTrioNetworkController.signalBars(forRSSI: -48, connected: true) == 3)
        #expect(StatusTrioNetworkController.signalBars(forRSSI: -62, connected: true) == 2)
        #expect(StatusTrioNetworkController.signalBars(forRSSI: -75, connected: true) == 1)
        #expect(StatusTrioNetworkController.signalBars(forRSSI: -92, connected: true) == 1)
        #expect(StatusTrioNetworkController.signalBars(forRSSI: 0, connected: true) == 0)
        #expect(StatusTrioNetworkController.signalBars(forRSSI: -50, connected: false) == 0)

        #expect(StatusTrioNetworkController.bandLabel(for: .band2GHz) == "2.4 GHz")
        #expect(StatusTrioNetworkController.bandLabel(for: .band5GHz) == "5 GHz")
        #expect(StatusTrioNetworkController.bandLabel(for: .band6GHz) == "6 GHz")
        #expect(StatusTrioNetworkController.bandLabel(for: .bandUnknown) == nil)

        let raw: [StatusTrioWiFiNetwork] = [
            .init(id: "Cafe", ssid: "Cafe", bssid: "aa", rssi: -78, signalBars: 1, bandLabel: "2.4 GHz", isSecured: true, isCurrent: false, requiresPassword: true),
            .init(id: "Cafe", ssid: "Cafe", bssid: "bb", rssi: -52, signalBars: 3, bandLabel: "5 GHz", isSecured: true, isCurrent: false, requiresPassword: true),
            .init(id: "Office", ssid: "Office", bssid: "cc", rssi: -64, signalBars: 2, bandLabel: "5 GHz", isSecured: true, isCurrent: false, requiresPassword: true),
            .init(id: "Empty", ssid: "  ", bssid: "dd", rssi: -40, signalBars: 3, bandLabel: nil, isSecured: false, isCurrent: false, requiresPassword: false),
        ]
        let sorted = StatusTrioNetworkController.deduplicateAndSort(raw, currentSSID: "Office", currentBSSID: nil)
        #expect(sorted.map(\.ssid) == ["Office", "Cafe"])
        #expect(sorted.first?.isCurrent == true)
        #expect(sorted.last?.rssi == -52)
    }

    // MARK: - Bluetooth Helpers

    @Test func bluetoothNormalizationMatchingAndSorting() {
        #expect(StatusTrioBluetoothController.normalizeAddress("AA:BB-cc 11:22:33") == "aabbcc112233")

        let readings = [
            BluetoothBatteryReading(id: "aa-bb-cc-11-22-33", name: "AirPods Pro", kind: .headphones, percent: nil, leftPercent: 85, rightPercent: 90, casePercent: 60),
            BluetoothBatteryReading(id: "99:88:77:66:55:44", name: "Magic Mouse", kind: .mouse, percent: 42, leftPercent: nil, rightPercent: nil, casePercent: nil),
        ]
        let matchedByMAC = StatusTrioBluetoothController.matchBattery(address: "AA:BB:CC:11:22:33", name: "Renamed", readings: readings)
        #expect(matchedByMAC?.leftPercent == 85)

        let matchedByName = StatusTrioBluetoothController.matchBattery(address: "00:00:00:00:00:00", name: "magic mouse", readings: readings)
        #expect(matchedByName?.percent == 42)

        #expect(StatusTrioBluetoothController.inferDeviceKind(name: "Audio Box", majorClass: UInt32(kBluetoothDeviceClassMajorAudio), minorClass: 0) == .headphones)
        #expect(StatusTrioBluetoothController.inferDeviceKind(name: "Custom Input", majorClass: UInt32(kBluetoothDeviceClassMajorPeripheral), minorClass: UInt32(kBluetoothDeviceClassMinorPeripheral1Keyboard)) == .keyboard)
        #expect(StatusTrioBluetoothController.inferDeviceKind(name: "Custom Pointer", majorClass: UInt32(kBluetoothDeviceClassMajorPeripheral), minorClass: UInt32(kBluetoothDeviceClassMinorPeripheral1Pointing)) == .mouse)

        let devices: [StatusTrioBluetoothDevice] = [
            .init(id: "1", address: "1", name: "Zebra Keyboard", kind: .keyboard, isConnected: false, isAudio: false, battery: nil),
            .init(id: "2", address: "2", name: "Alpha Mouse", kind: .mouse, isConnected: true, isAudio: false, battery: nil),
            .init(id: "3", address: "3", name: "Beta Buds", kind: .headphones, isConnected: true, isAudio: true, battery: nil),
        ]
        #expect(StatusTrioBluetoothController.sortDevices(devices).map(\.id) == ["3", "2", "1"])
    }

    // MARK: - Audio & Battery & Popover Layout

    @Test func audioHelpers() {
        #expect(StatusTrioAudioController.inferCategory(name: "AirPods Pro", transport: kAudioDeviceTransportTypeBluetooth, isOutput: true) == .bluetoothHeadphones)
        #expect(StatusTrioAudioController.inferCategory(name: "HomePod mini", transport: kAudioDeviceTransportTypeBluetoothLE, isOutput: true) == .bluetoothSpeaker)
        #expect(StatusTrioAudioController.inferCategory(name: "Studio Display", transport: kAudioDeviceTransportTypeDisplayPort, isOutput: true) == .externalDisplay)
        #expect(StatusTrioAudioController.inferCategory(name: "MacBook Pro Speakers", transport: kAudioDeviceTransportTypeBuiltIn, isOutput: true) == .builtInSpeaker)
        #expect(StatusTrioAudioController.inferCategory(name: "Built-in Mic", transport: kAudioDeviceTransportTypeBuiltIn, isOutput: false) == .microphone)

        #expect(StatusTrioAudioController.clampedVolume(-0.4) == 0)
        #expect(StatusTrioAudioController.clampedVolume(1.5) == 1)
        #expect(StatusTrioAudioController.clampedVolume(.nan) == 0)

        #expect(StatusTrioAudioController.volumeSymbol(volume: 0.8, isMuted: true) == "speaker.slash.fill")
        #expect(StatusTrioAudioController.volumeSymbol(volume: 0.0, isMuted: false) == "speaker.slash.fill")
        #expect(StatusTrioAudioController.volumeSymbol(volume: 0.2, isMuted: false) == "speaker.wave.1.fill")
        #expect(StatusTrioAudioController.volumeSymbol(volume: 0.5, isMuted: false) == "speaker.wave.2.fill")
        #expect(StatusTrioAudioController.volumeSymbol(volume: 0.9, isMuted: false) == "speaker.wave.3.fill")
    }

    @Test func batteryFormattingAndPopoverHeight() {
        #expect(StatusTrioBatteryController.formatRemainingTime(minutes: nil) == nil)
        #expect(StatusTrioBatteryController.formatRemainingTime(minutes: 0) == nil)
        #expect(StatusTrioBatteryController.formatRemainingTime(minutes: 1500) == nil)
        #expect(StatusTrioBatteryController.formatRemainingTime(minutes: 95) != nil)

        let charging = BatteryDetails(
            percent: 62, isCharging: true, isFullyCharged: false, externalConnected: true,
            isLowPowerMode: false, powerWatts: 45.0, inputPowerWatts: 60.0, systemPowerWatts: 15.0,
            adapterWatts: 67, timeRemainingMinutes: 40, cycleCount: 80, healthPercent: 98, temperatureCelsius: 33
        )
        #expect(StatusTrioBatteryController.statusSummary(for: charging).contains("67") == false)

        let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let anchor = CGRect(x: 1100, y: 875, width: 25, height: 24)
        let compact = StatusTrioPopoverController.resolvePanelHeight(visibleFrame: screen, anchorRect: anchor, contentHeight: 420)
        #expect(compact.panelHeight == 420)
        #expect(compact.needsScrolling == false)

        let overflow = StatusTrioPopoverController.resolvePanelHeight(visibleFrame: screen, anchorRect: anchor, contentHeight: 1200)
        #expect(overflow.panelHeight < 875)
        #expect(overflow.needsScrolling == true)
    }

    @Test func statusMenuCombinedWidthWithTrio() {
        #expect(StatusMenu.combinedWidth(performanceWidth: 120, trioWidth: 21, hasPerformance: true, hasTrio: false) == 120)
        #expect(StatusMenu.combinedWidth(performanceWidth: 120, trioWidth: 21, hasPerformance: true, hasTrio: true) == 120 + StatusMenu.trioSpacing + 21)
        #expect(StatusMenu.combinedWidth(performanceWidth: 0, trioWidth: 21, hasPerformance: false, hasTrio: true) == 25)
        #expect(StatusMenu.combinedWidth(performanceWidth: 0, trioWidth: 21, hasPerformance: false, hasTrio: false) == NSStatusItem.squareLength)
    }

    @Test @MainActor func popoverColdStartReopenAndExpandUsesFullMeasuredHeight() async throws {
        _ = NSApplication.shared
        let suiteName = "PrismKitTests.StatusTrioPopover.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to allocate isolated UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ConfigStore(defaults: defaults)
        let controller = StatusTrioPopoverController(configStore: store, onOpenSettings: { _ in })
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer {
            controller.close(animated: false)
            controller.releaseIdleMemory()
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        guard let button = statusItem.button else {
            Issue.record("statusItem.button unavailable")
            return
        }

        // 1. 冷启动首开应完整展开，而不是卡在默认 380pt
        controller.show(relativeTo: button)
        guard let panel = NSApp.windows.first(where: { $0 is StatusTrioPopoverPanel && $0.isVisible }) else {
            Issue.record("StatusTrioPopoverPanel was not visible on first show")
            return
        }
        let immediateHeight = panel.frame.height
        #expect(controller.model.measuredContentHeight > 380)
        let screen = button.window?.screen ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let buttonRect = button.window?.convertToScreen(button.convert(button.bounds, to: nil)) ?? .zero
        let expectedImmediate = StatusTrioPopoverController.resolvePanelHeight(
            visibleFrame: visibleFrame,
            anchorRect: buttonRect,
            contentHeight: controller.model.measuredContentHeight
        )
        #expect(abs(immediateHeight - expectedImmediate.panelHeight) <= 1)

        try await Task.sleep(nanoseconds: 120_000_000)
        let settledHeight = panel.frame.height
        let expectedSettled = StatusTrioPopoverController.resolvePanelHeight(
            visibleFrame: visibleFrame,
            anchorRect: buttonRect,
            contentHeight: controller.model.measuredContentHeight
        )
        #expect(abs(settledHeight - expectedSettled.panelHeight) <= 1)

        // 2. 关闭后再次重开（复用 panel/hostingView）不应缩回 380pt
        controller.close(animated: false)
        try await Task.sleep(nanoseconds: 50_000_000)
        controller.show(relativeTo: button)
        #expect(abs(panel.frame.height - settledHeight) <= 1)

        // 3. 展开子区块时窗体随之增长（等待异步 Wi-Fi 扫描与 scheduleResize 完成对齐）
        controller.model.wifiNetworksExpanded = true
        controller.model.audioOutputsExpanded = true
        var expandedHeight = panel.frame.height
        var expectedExpanded = StatusTrioPopoverController.resolvePanelHeight(
            visibleFrame: visibleFrame,
            anchorRect: buttonRect,
            contentHeight: controller.model.measuredContentHeight
        )
        for _ in 0..<10 {
            try await Task.sleep(nanoseconds: 40_000_000)
            expandedHeight = panel.frame.height
            expectedExpanded = StatusTrioPopoverController.resolvePanelHeight(
                visibleFrame: visibleFrame,
                anchorRect: buttonRect,
                contentHeight: controller.model.measuredContentHeight
            )
            if abs(expandedHeight - expectedExpanded.panelHeight) <= 1 && expandedHeight > settledHeight {
                break
            }
        }
        #expect(expandedHeight >= settledHeight)
        #expect(abs(expandedHeight - expectedExpanded.panelHeight) <= 1)

        // 4. 闲置销毁重建后再次打开仍完整展开
        controller.close(animated: false)
        controller.releaseIdleMemory()
        try await Task.sleep(nanoseconds: 50_000_000)
        controller.show(relativeTo: button)
        guard let rebuiltPanel = NSApp.windows.first(where: { $0 is StatusTrioPopoverPanel && $0.isVisible }) else {
            Issue.record("StatusTrioPopoverPanel was not visible after rebuild")
            return
        }
        #expect(rebuiltPanel.frame.height > 380)
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(abs(rebuiltPanel.frame.height - settledHeight) <= 1)
    }
}
