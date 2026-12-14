// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import PrismKit

@Suite("第一阶段增强")
struct Stage1EnhancementsTests {
    // MARK: - QuickCalculator

    @Test func testQuickCalculatorMathAndPercentages() {
        #expect(QuickCalculator.evaluate("1280*0.8")?.copyValue == "1024")
        #expect(QuickCalculator.evaluate("1280*0.8")?.title == "1,024")
        #expect(QuickCalculator.evaluate("(100 + 20) / 3")?.copyValue == "40")
        #expect(QuickCalculator.evaluate("2^10")?.copyValue == "1024")
        #expect(QuickCalculator.evaluate("500*15%")?.copyValue == "75")
        #expect(QuickCalculator.evaluate("10 % 3")?.copyValue == "1")
        #expect(QuickCalculator.evaluate("sqrt(144)")?.copyValue == "12")
        // 普通数字或文件名不应误触发计算器
        #expect(QuickCalculator.evaluate("2024") == nil)
        #expect(QuickCalculator.evaluate("report.pdf") == nil)
        #expect(QuickCalculator.evaluate("1 / 0") == nil)
    }

    @Test func testQuickCalculatorRadixAndUnits() {
        #expect(QuickCalculator.evaluate("0xff")?.copyValue == "255")
        #expect(QuickCalculator.evaluate("0b101010")?.copyValue == "42")
        #expect(QuickCalculator.evaluate("255 to hex")?.copyValue == "0xFF")
        #expect(QuickCalculator.evaluate("100px to rem")?.copyValue == "6.25rem")
        #expect(QuickCalculator.evaluate("2rem to px")?.copyValue == "32px")
        #expect(QuickCalculator.evaluate("32gb to mb")?.copyValue == "32768MB")
        #expect(QuickCalculator.evaluate("0c to f")?.copyValue == "32°F")
        #expect(QuickCalculator.evaluate("100c to f")?.copyValue == "212°F")
    }

    @Test func testQuickCalculatorTimestamps() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let secResult = QuickCalculator.evaluate("1713000000", timeZone: utc)
        #expect(secResult?.copyValue == "2024-04-13 09:20:00")

        let msResult = QuickCalculator.evaluate("1713000000500", timeZone: utc)
        #expect(msResult?.copyValue == "2024-04-13 09:20:00.500")

        let fixedNow = Date(timeIntervalSince1970: 1_713_000_000)
        #expect(QuickCalculator.evaluate("now", now: fixedNow)?.copyValue == "1713000000")
    }

    // MARK: - ClipboardURLCleaner

    @Test func testClipboardURLCleanerStripsTrackingAndPreservesFunctionalParams() {
        let dirty = "https://example.com/item?id=42&utm_source=wechat&utm_medium=social&spm=a21wu.1&fbclid=abc#section"
        #expect(
            ClipboardURLCleaner.cleanIfTrackingURL(dirty)
                == "https://example.com/item?id=42#section"
        )

        let onlyTracking = "https://www.bilibili.com/video/BV1xx411c7mD?vd_source=deadbeef&spm_id_from=333.1007"
        #expect(
            ClipboardURLCleaner.cleanIfTrackingURL(onlyTracking)
                == "https://www.bilibili.com/video/BV1xx411c7mD"
        )

        // 无追踪参数时返回 nil（不做无谓覆写）
        #expect(ClipboardURLCleaner.cleanIfTrackingURL("https://example.com/search?q=swift&page=2") == nil)
        // 非 URL 或多行文本不处理
        #expect(ClipboardURLCleaner.cleanIfTrackingURL("check https://example.com/?utm_source=x") == nil)
        #expect(ClipboardURLCleaner.cleanIfTrackingURL("ftp://example.com/?utm_source=x") == nil)
    }

    // MARK: - MicrophoneLocker

    @MainActor @Test func testMicrophoneLockerTargetSelection() {
        let builtIn = AudioInputDevice(id: "builtin", deviceID: 1, name: "MacBook Pro Microphone", isBuiltIn: true, isBluetooth: false)
        let airpods = AudioInputDevice(id: "airpods", deviceID: 2, name: "AirPods Pro", isBuiltIn: false, isBluetooth: true)
        let usb = AudioInputDevice(id: "usb", deviceID: 3, name: "USB Mic", isBuiltIn: false, isBluetooth: false)
        let devices = [builtIn, usb, airpods]

        // 自动模式（空 UID）：仅当当前为蓝牙设备时切回内置
        #expect(
            MicrophoneLocker.preferredTargetDevice(targetUID: "", currentUID: "airpods", devices: devices)
                == builtIn
        )
        #expect(
            MicrophoneLocker.preferredTargetDevice(targetUID: "", currentUID: "usb", devices: devices)
                == nil
        )
        #expect(
            MicrophoneLocker.preferredTargetDevice(targetUID: "", currentUID: "builtin", devices: devices)
                == nil
        )

        // 指定设备 UID：始终锁定到该设备
        #expect(
            MicrophoneLocker.preferredTargetDevice(targetUID: "usb", currentUID: "builtin", devices: devices)
                == usb
        )
        #expect(
            MicrophoneLocker.preferredTargetDevice(targetUID: "usb", currentUID: "usb", devices: devices)
                == nil
        )
    }

    // MARK: - InputSourceSwitcher

    @MainActor @Test func testInputSourceSwitcherResolution() {
        let rules = ["com.apple.Terminal": "com.apple.keylayout.ABC"]
        let remembered = [
            "com.apple.Terminal": "com.apple.inputmethod.SCIM.ITABC",
            "com.tencent.xinWeChat": "com.apple.inputmethod.SCIM.ITABC",
        ]

        // 固定规则优先于记忆
        #expect(
            InputSourceSwitcher.resolveTargetSourceID(
                bundleID: "com.apple.Terminal", rules: rules, remembered: remembered, rememberPerApp: true
            ) == "com.apple.keylayout.ABC"
        )
        // 无固定规则时使用记忆
        #expect(
            InputSourceSwitcher.resolveTargetSourceID(
                bundleID: "com.tencent.xinWeChat", rules: rules, remembered: remembered, rememberPerApp: true
            ) == "com.apple.inputmethod.SCIM.ITABC"
        )
        // 关闭自动记忆时返回 nil
        #expect(
            InputSourceSwitcher.resolveTargetSourceID(
                bundleID: "com.tencent.xinWeChat", rules: rules, remembered: remembered, rememberPerApp: false
            ) == nil
        )
    }

    // MARK: - BluetoothBatteryReading

    @Test func testBluetoothBatteryParsing() {
        let mouseProps: [String: Any] = [
            "Transport": "BluetoothLowEnergy",
            "Product": "MX Master 3S",
            "DeviceAddress": "AA-BB-CC-DD",
            "BatteryPercent": NSNumber(value: 85),
            "PrimaryUsage": NSNumber(value: 2),
        ]
        let mouse = BluetoothBatteryReading.parse(properties: mouseProps)
        #expect(mouse?.name == "MX Master 3S")
        #expect(mouse?.kind == .mouse)
        #expect(mouse?.percent == 85)

        let airpodsProps: [String: Any] = [
            "Transport": "Bluetooth",
            "Product": "AirPods Pro",
            "DeviceAddress": "11-22-33",
            "BatteryPercentLeft": NSNumber(value: 90),
            "BatteryPercentRight": NSNumber(value: 88),
            "BatteryPercentCase": NSNumber(value: 60),
        ]
        let airpods = BluetoothBatteryReading.parse(properties: airpodsProps)
        #expect(airpods?.kind == .headphones)
        #expect(airpods?.leftPercent == 90)
        #expect(airpods?.rightPercent == 88)
        #expect(airpods?.casePercent == 60)

        // 有线设备应跳过
        let wiredProps: [String: Any] = [
            "Transport": "USB",
            "Product": "Wired Keyboard",
            "BatteryPercent": NSNumber(value: 100),
        ]
        #expect(BluetoothBatteryReading.parse(properties: wiredProps) == nil)
    }
}
