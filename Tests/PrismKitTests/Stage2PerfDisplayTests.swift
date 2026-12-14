// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import Testing
@testable import PrismKit

@Suite("第二阶段性能监控与显示器增强")
struct Stage2PerfDisplayTests {
    // MARK: - PerformanceAlertEvaluator

    @Test func alertEvaluatorRequiresSustainedCPUAndRespectsCooldown() {
        let evaluator = PerformanceAlertEvaluator(
            sustainedCPUTicks: 3,
            sustainedMemoryTicks: 2,
            cooldownInterval: 15 * 60
        )
        var config = PerformanceConfig()
        config.alertsEnabled = true
        config.cpuAlertThreshold = 85

        let t0 = Date(timeIntervalSince1970: 10_000)

        // 连续两次高 CPU，之后回落一次 -> 计数归零，不应触发
        #expect(evaluator.evaluate(cpuPercent: 90, memoryPercent: 40, memoryPressure: .normal, bluetoothBatteries: [], config: config, now: t0).isEmpty)
        #expect(evaluator.evaluate(cpuPercent: 88, memoryPercent: 40, memoryPressure: .normal, bluetoothBatteries: [], config: config, now: t0.addingTimeInterval(5)).isEmpty)
        #expect(evaluator.evaluate(cpuPercent: 60, memoryPercent: 40, memoryPressure: .normal, bluetoothBatteries: [], config: config, now: t0.addingTimeInterval(10)).isEmpty)

        // 重新连续 3 次达标 -> 第 3 次触发
        #expect(evaluator.evaluate(cpuPercent: 85, memoryPercent: 40, memoryPressure: .normal, bluetoothBatteries: [], config: config, now: t0.addingTimeInterval(15)).isEmpty)
        #expect(evaluator.evaluate(cpuPercent: 89, memoryPercent: 40, memoryPressure: .normal, bluetoothBatteries: [], config: config, now: t0.addingTimeInterval(20)).isEmpty)
        let firstFire = evaluator.evaluate(cpuPercent: 92, memoryPercent: 40, memoryPressure: .normal, bluetoothBatteries: [], config: config, now: t0.addingTimeInterval(25))
        #expect(firstFire.map(\.kind) == [.highCPU])

        // 冷却期 15 分钟内不重复提醒
        let duringCooldown = evaluator.evaluate(cpuPercent: 95, memoryPercent: 40, memoryPressure: .normal, bluetoothBatteries: [], config: config, now: t0.addingTimeInterval(25 + 14 * 60))
        #expect(duringCooldown.isEmpty)

        // 超过 15 分钟冷却期后可再次触发
        let afterCooldown = evaluator.evaluate(cpuPercent: 95, memoryPercent: 40, memoryPressure: .normal, bluetoothBatteries: [], config: config, now: t0.addingTimeInterval(25 + 15 * 60))
        #expect(afterCooldown.map(\.kind) == [.highCPU])

        // 关闭开关时立即清空并返回空
        config.alertsEnabled = false
        #expect(evaluator.evaluate(cpuPercent: 99, memoryPercent: 98, memoryPressure: .critical, bluetoothBatteries: [], config: config, now: t0.addingTimeInterval(2000)).isEmpty)
    }

    @Test func alertEvaluatorHandlesMemoryPressureAndBluetoothLowBattery() {
        let evaluator = PerformanceAlertEvaluator()
        var config = PerformanceConfig()
        config.alertsEnabled = true
        config.bluetoothLowBatteryThreshold = 15

        let t0 = Date(timeIntervalSince1970: 20_000)
        let mouse = BluetoothBatteryReading(
            id: "aa-bb", name: "MX Master", kind: .mouse,
            percent: 15, leftPercent: nil, rightPercent: nil, casePercent: nil
        )
        let keyboard = BluetoothBatteryReading(
            id: "cc-dd", name: "Keychron", kind: .keyboard,
            percent: 45, leftPercent: nil, rightPercent: nil, casePercent: nil
        )

        let tick1 = evaluator.evaluate(
            cpuPercent: 20,
            memoryPercent: 93,
            memoryPressure: .critical,
            bluetoothBatteries: [mouse, keyboard],
            config: config,
            now: t0
        )
        #expect(tick1.map(\.kind) == [.bluetoothLowBattery(id: "aa-bb")])

        let tick2 = evaluator.evaluate(
            cpuPercent: 20,
            memoryPercent: 93,
            memoryPressure: .critical,
            bluetoothBatteries: [mouse, keyboard],
            config: config,
            now: t0.addingTimeInterval(5)
        )
        #expect(tick2.map(\.kind) == [.memoryPressure])

        // 同一蓝牙设备在冷却期内不重复，内存压力也不重复
        let tick3 = evaluator.evaluate(
            cpuPercent: 20,
            memoryPercent: 95,
            memoryPressure: .critical,
            bluetoothBatteries: [mouse, keyboard],
            config: config,
            now: t0.addingTimeInterval(60)
        )
        #expect(tick3.isEmpty)
    }

    // MARK: - ListeningPortEntry

    @Test func listeningPortEntryFormatsLocalURLString() {
        let entry = ListeningPortEntry(
            id: "100:3000:4",
            port: 3000,
            bindAddress: "127.0.0.1",
            pid: 100,
            processName: "node",
            bundleID: nil,
            isIPv6: false
        )
        #expect(entry.localURLString == "http://localhost:3000")

        let ipv6Entry = ListeningPortEntry(
            id: "200:8080:6",
            port: 8080,
            bindAddress: "::1",
            pid: 200,
            processName: "python3",
            bundleID: nil,
            isIPv6: true
        )
        #expect(ipv6Entry.localURLString == "http://localhost:8080")
    }

    // MARK: - VolumeUsageInspector

    @Test func volumePathMatchingRespectsSlashBoundary() {
        #expect(VolumeUsageInspector.pathBelongsToVolume("/Volumes/Disk", mountPath: "/Volumes/Disk"))
        #expect(VolumeUsageInspector.pathBelongsToVolume("/Volumes/Disk/", mountPath: "/Volumes/Disk"))
        #expect(VolumeUsageInspector.pathBelongsToVolume("/Volumes/Disk/sub/file.txt", mountPath: "/Volumes/Disk/"))
        #expect(VolumeUsageInspector.pathBelongsToVolume("/Volumes/My Disk/work", mountPath: "/Volumes/My Disk"))

        // 前缀相似但卷名不同不能误判
        #expect(!VolumeUsageInspector.pathBelongsToVolume("/Volumes/Disk2", mountPath: "/Volumes/Disk"))
        #expect(!VolumeUsageInspector.pathBelongsToVolume("/Volumes/Disk2/file.txt", mountPath: "/Volumes/Disk"))
        #expect(!VolumeUsageInspector.pathBelongsToVolume("/Users/ive4/Desktop", mountPath: "/Volumes/Disk"))
        #expect(!VolumeUsageInspector.pathBelongsToVolume("", mountPath: "/Volumes/Disk"))
        #expect(!VolumeUsageInspector.pathBelongsToVolume("/Volumes/Disk/a", mountPath: ""))
    }

    // MARK: - DisplayDDC Packet Helpers

    @Test func ddcChecksumAndReplyParsing() throws {
        // Set brightness (0x10) to 50 (0x0032): 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x32 = 0x9A
        let writePacket = DisplayDDC.makeWritePacket(vcp: DisplayVCPCode.brightness.rawValue, value: 50)
        #expect(writePacket == [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A])

        let readReq = DisplayDDC.makeReadRequestPacket(vcp: DisplayVCPCode.volume.rawValue)
        let expectedReadChecksum = UInt8(0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x62)
        #expect(readReq == [0x82, 0x01, 0x62, expectedReadChecksum])

        var validReply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x4B, 0x00]
        validReply[10] = validReply[0..<10].reduce(UInt8(0x50), ^)
        let parsed = try #require(DisplayDDC.parseReadReply(validReply, expectedVCP: 0x10))
        #expect(parsed.current == 75)
        #expect(parsed.max == 100)
        #expect(parsed.normalizedPercent == 75)

        // 校验和错误或错误码非零均拒绝
        var badChecksum = validReply
        badChecksum[10] ^= 0xFF
        #expect(DisplayDDC.parseReadReply(badChecksum, expectedVCP: 0x10) == nil)
        #expect(DisplayDDC.parseReadReply(validReply, expectedVCP: 0x62) == nil)
    }

    // MARK: - DisplaySoftwareDimmer

    @Test func softwareDimmerOverlayAlphaStaysWithinSafeBounds() {
        #expect(abs(DisplaySoftwareDimmer.overlayAlpha(forBrightness: 1.0) - 0.0) < 0.0001)
        #expect(abs(DisplaySoftwareDimmer.overlayAlpha(forBrightness: 1.5) - 0.0) < 0.0001)
        #expect(abs(DisplaySoftwareDimmer.overlayAlpha(forBrightness: 0.6) - 0.4) < 0.0001)
        #expect(abs(DisplaySoftwareDimmer.overlayAlpha(forBrightness: 0.25) - 0.75) < 0.0001)
        // 最低亮度兜底限制，绝不允许遮罩完全变黑 (alpha == 1.0)
        #expect(abs(DisplaySoftwareDimmer.overlayAlpha(forBrightness: 0.0) - 0.75) < 0.0001)
        #expect(abs(DisplaySoftwareDimmer.overlayAlpha(forBrightness: -0.5) - 0.75) < 0.0001)
        #expect(DisplaySoftwareDimmer.overlayAlpha(forBrightness: .nan) == 0)
    }

    // MARK: - DisplayProfile & DisplayProfileManager

    @Test func displayProfileCodableRoundTripAndBestMatch() throws {
        let profile = DisplayProfile(
            name: "办公双屏",
            entries: [
                DisplayProfileEntry(
                    displayName: "Built-in Retina Display",
                    vendorID: 1552,
                    modelID: 40961,
                    width: 1512,
                    height: 982,
                    isHiDPI: true,
                    refreshRate: 120
                ),
                DisplayProfileEntry(
                    displayName: "DELL U2723QE",
                    vendorID: 4268,
                    modelID: 41502,
                    width: 2560,
                    height: 1440,
                    isHiDPI: true,
                    refreshRate: 60
                ),
            ]
        )

        var cfg = AppConfig()
        cfg.display.profiles = [profile]
        cfg.display.softwareDimLevels = ["4268:41502": 0.65]
        let decoded = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(cfg))
        #expect(decoded.display == cfg.display)

        let builtInMode = DisplayScaling.ModeSpec(
            width: 1512, height: 982, pixelWidth: 3024, pixelHeight: 1964, refreshRate: 120
        )
        let dellMode = DisplayScaling.ModeSpec(
            width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refreshRate: 60
        )
        let dellLowMode = DisplayScaling.ModeSpec(
            width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60
        )

        let builtIn = DisplayInfo(
            id: 9001,
            name: "Built-in Retina Display",
            isMain: true,
            nativeWidth: 3024,
            nativeHeight: 1964,
            options: [DisplayScaling.Option(percent: 200, mode: builtInMode, index: 0)],
            refreshOptions: [DisplayScaling.RefreshOption(rate: 120, index: 0)],
            current: builtInMode
        )
        let dell = DisplayInfo(
            id: 9002,
            name: "DELL U2723QE",
            isMain: false,
            nativeWidth: 3840,
            nativeHeight: 2160,
            options: [
                DisplayScaling.Option(percent: 150, mode: dellMode, index: 0),
                DisplayScaling.Option(percent: 200, mode: dellLowMode, index: 1),
            ],
            refreshOptions: [
                DisplayScaling.RefreshOption(rate: 60, index: 0),
                DisplayScaling.RefreshOption(rate: 30, index: 1),
            ],
            current: dellLowMode
        )

        let matched = try #require(DisplayProfileManager.bestMatch(for: profile.entries[1], in: [builtIn, dell]))
        #expect(matched.id == 9002)

        let matchedOption = try #require(DisplayProfileManager.matchingOption(for: profile.entries[1], in: matched))
        #expect(matchedOption.mode.width == 2560)
        #expect(matchedOption.mode.isHiDPI)

        let matchedRefresh = try #require(DisplayProfileManager.matchingRefreshOption(for: 59.94, in: matched))
        #expect(matchedRefresh.rate == 60)

        let captured = DisplayProfileManager.captureProfile(name: "  工作台  ", from: [builtIn, dell])
        #expect(captured.name == "工作台")
        #expect(captured.entries.count == 2)
        #expect(captured.entries[1].displayName == "DELL U2723QE")
        #expect(DisplayProfileManager.displayKey(forDisplayID: 9002) == "id:9002")

        let unmatched = DisplayProfileEntry(
            displayName: "Unknown Monitor",
            vendorID: 9999,
            modelID: 8888,
            width: 1920,
            height: 1080,
            isHiDPI: false,
            refreshRate: 60
        )
        #expect(DisplayProfileManager.bestMatch(for: unmatched, in: [builtIn, dell]) == nil)
    }
}
