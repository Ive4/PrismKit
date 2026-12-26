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

    @Test func ringVolumeDotsQuantizationAndVisualLevels() throws {
        #expect(StatusTrioIconRenderer.litVolumeDots(volume: 0, isMuted: false) == 0)
        #expect(StatusTrioIconRenderer.litVolumeDots(volume: 0.6, isMuted: true) == 0)
        #expect(StatusTrioIconRenderer.litVolumeDots(volume: 0.2, isMuted: false) == 1)
        #expect(StatusTrioIconRenderer.litVolumeDots(volume: 0.5, isMuted: false) == 2)
        #expect(StatusTrioIconRenderer.litVolumeDots(volume: 0.9, isMuted: false) == 3)

        func render(volume: Double, isMuted: Bool) throws -> Data {
            let state = StatusTrioIconState(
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
                volume: volume,
                isOutputMuted: isMuted
            )
            let cg = try #require(StatusTrioIconRenderer.renderCGImage(state: state, tint: .darkMenuBar, scale: 2))
            let data = pixelData(of: cg)
            #expect(nonTransparentPixelCount(in: data) > 40)
            return data
        }

        let muted = try render(volume: 0.0, isMuted: true)
        let oneDot = try render(volume: 0.2, isMuted: false)
        let twoDots = try render(volume: 0.5, isMuted: false)
        let threeDots = try render(volume: 0.9, isMuted: false)

        #expect(Set([muted, oneDot, twoDots, threeDots]).count == 4)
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

    @Test func chargingVisualStateMappingCoversAllPhases() {
        var limitCfg = ChargingConfig()
        limitCfg.mode = .limit

        var systemCfg = ChargingConfig()
        systemCfg.mode = .system

        #expect(
            StatusTrioChargingVisualState.from(config: systemCfg, phase: .holdingAtLimit(limit: 80), helperReady: true)
                == .system
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .holdingAtLimit(limit: 80), helperReady: false)
                == .system
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .chargingToLimit(limit: 80), helperReady: true)
                == .chargingToLimit(limit: 80)
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .holdingAtLimit(limit: 80), helperReady: true)
                == .holdingAtLimit(limit: 80, fallbackCutoff: false)
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .holdingAtLimitFallback(limit: 80), helperReady: true)
                == .holdingAtLimit(limit: 80, fallbackCutoff: true)
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .sailingCharging(lower: 70, upper: 80), helperReady: true)
                == .sailingCharging(lower: 70, upper: 80)
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .sailingHolding(lower: 70, upper: 80), helperReady: true)
                == .sailingHolding(lower: 70, upper: 80, fallbackCutoff: false)
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .sailingHoldingFallback(lower: 70, upper: 80), helperReady: true)
                == .sailingHolding(lower: 70, upper: 80, fallbackCutoff: true)
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .dischargingToLimit(target: 80), helperReady: true)
                == .dischargingToLimit(target: 80)
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .toppingUp, helperReady: true)
                == .toppingUp
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .heatPaused(celsius: 40), helperReady: true)
                == .heatPaused
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .heatWarning(celsius: 39), helperReady: true)
                == .heatWarning
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .topUpComplete, helperReady: true)
                == .system
        )
        #expect(
            StatusTrioChargingVisualState.from(config: limitCfg, phase: .onBattery, helperReady: true)
                == .system
        )
    }

    @Test func iconRendererShowsAllStatesAcrossStylesAndColorModes() throws {
        func render(_ state: StatusTrioIconState, tint: StatusTrioIconTint) throws -> Data {
            let cg = try #require(StatusTrioIconRenderer.renderCGImage(state: state, tint: tint, scale: 2))
            let data = pixelData(of: cg)
            #expect(nonTransparentPixelCount(in: data) > 40)
            return data
        }

        for style in StatusTrioIconStyle.allCases {
            for colorMode in StatusTrioColorMode.allCases {
                for tint in [StatusTrioIconTint.darkMenuBar, .lightMenuBar] {
                    func makeState(
                        percent: Int = 72,
                        charging: Bool = false,
                        external: Bool = false,
                        lowPower: Bool = false,
                        chargingState: StatusTrioChargingVisualState = .system
                    ) -> StatusTrioIconState {
                        StatusTrioIconState(
                            style: style,
                            size: .medium,
                            colorMode: colorMode,
                            hasBattery: true,
                            batteryPercent: percent,
                            isCharging: charging,
                            externalConnected: external,
                            isLowPowerMode: lowPower,
                            chargingState: chargingState,
                            connectionKind: .wifi,
                            signalBars: 3,
                            isBluetoothAudioActive: false,
                            volume: 0.65,
                            isOutputMuted: false
                        )
                    }

                    let baseline72 = try render(makeState(percent: 72), tint: tint)
                    let baseline80 = try render(makeState(percent: 80), tint: tint)
                    let charging72 = try render(makeState(percent: 72, charging: true, external: true), tint: tint)
                    let plugged80 = try render(makeState(percent: 80, charging: false, external: true), tint: tint)
                    let lowPower72 = try render(makeState(percent: 72, lowPower: true), tint: tint)
                    let chargingLowPower72 = try render(makeState(percent: 72, charging: true, external: true, lowPower: true), tint: tint)
                    let low16 = try render(makeState(percent: 16), tint: tint)
                    let critical8 = try render(makeState(percent: 8), tint: tint)
                    let limitCharging65 = try render(makeState(percent: 65, charging: true, external: true, chargingState: .chargingToLimit(limit: 80)), tint: tint)
                    let plainCharging65 = try render(makeState(percent: 65, charging: true, external: true), tint: tint)
                    let limitHold80 = try render(makeState(percent: 80, external: true, chargingState: .holdingAtLimit(limit: 80, fallbackCutoff: false)), tint: tint)
                    let limitHoldFallback80 = try render(makeState(percent: 80, external: true, chargingState: .holdingAtLimit(limit: 80, fallbackCutoff: true)), tint: tint)
                    let sailingCharging74 = try render(makeState(percent: 74, charging: true, external: true, chargingState: .sailingCharging(lower: 70, upper: 80)), tint: tint)
                    let sailingHold75 = try render(makeState(percent: 75, external: true, chargingState: .sailingHolding(lower: 70, upper: 80, fallbackCutoff: false)), tint: tint)
                    let discharging86 = try render(makeState(percent: 86, external: true, chargingState: .dischargingToLimit(target: 80)), tint: tint)
                    let topUp86 = try render(makeState(percent: 86, charging: true, external: true, chargingState: .toppingUp), tint: tint)
                    let heatPaused72 = try render(makeState(percent: 72, external: true, chargingState: .heatPaused), tint: tint)

                    // 单色模式下也必须通过镂空徽标与刻度清晰区分，绝不能退化成同一张白图/黑图
                    #expect(charging72 != baseline72)
                    #expect(plugged80 != baseline80)
                    #expect(lowPower72 != baseline72)
                    #expect(chargingLowPower72 != baseline72)
                    if colorMode == .semantic {
                        #expect(chargingLowPower72 != charging72)
                    }
                    #expect(critical8 != low16)
                    #expect(limitCharging65 != plainCharging65)
                    #expect(limitHold80 != plugged80)
                    #expect(limitHold80 != limitHoldFallback80)
                    #expect(sailingCharging74 != charging72)
                    #expect(sailingHold75 != limitHold80)
                    #expect(discharging86 != baseline80)
                    #expect(topUp86 != plainCharging65)
                    #expect(heatPaused72 != baseline72)
                    #expect(heatPaused72 != charging72)
                }
            }
        }
    }

    @Test func iconRendererSemanticColorsMatchStateRoles() throws {
        func countPixels(in data: Data, matching predicate: (_ r: Int, _ g: Int, _ b: Int) -> Bool) -> Int {
            var matches = 0
            var i = 0
            while i + 3 < data.count {
                let a = Int(data[i + 3])
                if a > 80 {
                    // premultiplied RGBA -> 近似还原非透明像素比例
                    let r = min(255, Int(data[i]) * 255 / a)
                    let g = min(255, Int(data[i + 1]) * 255 / a)
                    let b = min(255, Int(data[i + 2]) * 255 / a)
                    if predicate(r, g, b) {
                        matches += 1
                    }
                }
                i += 4
            }
            return matches
        }

        for style in StatusTrioIconStyle.allCases {
            func render(_ mutator: (inout StatusTrioIconState) -> Void) throws -> Data {
                var state = StatusTrioIconState(
                    style: style,
                    size: .medium,
                    colorMode: .semantic,
                    hasBattery: true,
                    batteryPercent: 75,
                    isCharging: false,
                    externalConnected: false,
                    isLowPowerMode: false,
                    chargingState: .system,
                    connectionKind: .wifi,
                    signalBars: 3,
                    isBluetoothAudioActive: false,
                    volume: 0.65,
                    isOutputMuted: false
                )
                mutator(&state)
                let cg = try #require(StatusTrioIconRenderer.renderCGImage(state: state, tint: .darkMenuBar, scale: 2))
                return pixelData(of: cg)
            }

            let unmuted = try render { _ in }
            let muted = try render { $0.isOutputMuted = true; $0.volume = 0 }
            let charging = try render { $0.isCharging = true; $0.externalConnected = true }
            let plugged = try render { $0.externalConnected = true }
            let lowPower = try render { $0.isLowPowerMode = true }
            let limitHold = try render { $0.externalConnected = true; $0.chargingState = .holdingAtLimit(limit: 80, fallbackCutoff: false) }
            let sailingHold = try render { $0.externalConnected = true; $0.chargingState = .sailingHolding(lower: 70, upper: 80, fallbackCutoff: false) }
            let discharging = try render { $0.batteryPercent = 86; $0.externalConnected = true; $0.chargingState = .dischargingToLimit(target: 80) }
            let heatPaused = try render { $0.externalConnected = true; $0.chargingState = .heatPaused }

            #expect(muted != unmuted)
            #expect(countPixels(in: muted) { r, g, b in r > 180 && g < 100 && b < 100 } == 0)
            #expect(countPixels(in: charging) { r, g, b in g > r + 40 && g > b + 30 } >= 15)
            #expect(countPixels(in: plugged) { r, g, b in g > r + 35 && b > r + 20 } >= 15)
            #expect(countPixels(in: lowPower) { r, g, b in r > 180 && g > 140 && b < 80 } >= 15)
            #expect(countPixels(in: limitHold) { r, g, b in g > r + 45 && b > r + 45 } >= 15)
            #expect(countPixels(in: sailingHold) { r, g, b in b > g && b > r + 40 } >= 15)
            #expect(sailingHold != limitHold)
            #expect(countPixels(in: discharging) { r, g, b in r > 180 && g > 80 && g < r - 30 && b < 80 } >= 15)
            #expect(countPixels(in: heatPaused) { r, g, b in r > 180 && g < 100 && b < 100 } >= 15)
        }
    }

    @Test func iconRendererMonochromeKeepsBodyNeutralAndColorsStateBadges() throws {
        func countPixels(in data: Data, matching predicate: (_ r: Int, _ g: Int, _ b: Int) -> Bool) -> Int {
            var matches = 0
            var i = 0
            while i + 3 < data.count {
                let a = Int(data[i + 3])
                if a > 80 {
                    let r = min(255, Int(data[i]) * 255 / a)
                    let g = min(255, Int(data[i + 1]) * 255 / a)
                    let b = min(255, Int(data[i + 2]) * 255 / a)
                    if predicate(r, g, b) {
                        matches += 1
                    }
                }
                i += 4
            }
            return matches
        }

        for style in StatusTrioIconStyle.allCases {
            func render(_ mutator: (inout StatusTrioIconState) -> Void) throws -> Data {
                var state = StatusTrioIconState(
                    style: style,
                    size: .medium,
                    colorMode: .monochrome,
                    hasBattery: true,
                    batteryPercent: 75,
                    isCharging: false,
                    externalConnected: false,
                    isLowPowerMode: false,
                    chargingState: .system,
                    connectionKind: .wifi,
                    signalBars: 3,
                    isBluetoothAudioActive: false,
                    volume: 0.65,
                    isOutputMuted: false
                )
                mutator(&state)
                let cg = try #require(StatusTrioIconRenderer.renderCGImage(state: state, tint: .darkMenuBar, scale: 2))
                return pixelData(of: cg)
            }

            let normal = try render { _ in }
            let charging = try render { $0.isCharging = true; $0.externalConnected = true }
            let lowPower = try render { $0.isLowPowerMode = true }
            let limitHold = try render { $0.externalConnected = true; $0.chargingState = .holdingAtLimit(limit: 80, fallbackCutoff: false) }
            let sailingHold = try render { $0.externalConnected = true; $0.chargingState = .sailingHolding(lower: 70, upper: 80, fallbackCutoff: false) }
            let discharging = try render { $0.batteryPercent = 86; $0.externalConnected = true; $0.chargingState = .dischargingToLimit(target: 80) }
            let heatPaused = try render { $0.externalConnected = true; $0.chargingState = .heatPaused }

            // 常态单色不带任何彩色像素
            #expect(countPixels(in: normal) { r, g, b in max(r, max(g, b)) - min(r, min(g, b)) > 20 } == 0)
            // 各个状态下保留清晰徽标/刻度/告警语义色彩
            #expect(countPixels(in: charging) { r, g, b in g > r + 40 && g > b + 30 } >= 8)
            #expect(countPixels(in: lowPower) { r, g, b in r > 180 && g > 140 && b < 80 } >= 15)
            #expect(countPixels(in: limitHold) { r, g, b in g > r + 45 && b > r + 45 } >= 8)
            #expect(countPixels(in: sailingHold) { r, g, b in b > g && b > r + 40 } >= 8)
            #expect(countPixels(in: discharging) { r, g, b in r > 180 && g > 80 && g < r - 30 && b < 80 } >= 8)
            #expect(countPixels(in: heatPaused) { r, g, b in r > 180 && g < 100 && b < 100 } >= 15)
        }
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

    @Test func serviceRefreshCadenceUsesLowerIdleFrequency() {
        let active = StatusTrioService.refreshCadence(popoverVisible: true)
        let idle = StatusTrioService.refreshCadence(popoverVisible: false)
        #expect(active.interval == 4.0)
        #expect(active.tolerance == 0.5)
        #expect(idle.interval == 60.0)
        #expect(idle.tolerance == 15.0)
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
