// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import PrismKit

@Suite("电池与充电控制")
struct ChargingControlTests {
    private func makeBattery(
        percent: Int,
        isCharging: Bool = false,
        isFullyCharged: Bool = false,
        externalConnected: Bool = true,
        temp: Double? = 30.0
    ) -> BatteryDetails {
        BatteryDetails(
            percent: percent,
            isCharging: isCharging,
            isFullyCharged: isFullyCharged,
            externalConnected: externalConnected,
            isLowPowerMode: false,
            powerWatts: isCharging ? 24.0 : (externalConnected ? 0 : -8.5),
            inputPowerWatts: externalConnected ? 30.0 : nil,
            systemPowerWatts: 8.5,
            adapterWatts: externalConnected ? 140 : nil,
            timeRemainingMinutes: nil,
            cycleCount: 12,
            healthPercent: 99.2,
            temperatureCelsius: temp
        )
    }

    private let nativeAppleSiliconCaps = ChargingHardwareCapabilities(
        inhibitBackend: .chte,
        dischargeBackend: .chie,
        supportsCHWA: true,
        supportsACLC: true,
        nativeOSChargeLimit: nil
    )

    private let macOS27FallbackCaps = ChargingHardwareCapabilities(
        inhibitBackend: .none,
        dischargeBackend: .chie,
        supportsCHWA: false,
        supportsACLC: true,
        nativeOSChargeLimit: 80
    )

    @Test func configDefaultsClampingAndBackwardCompatDecode() throws {
        let empty = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        #expect(empty.charging.mode == .system)
        #expect(empty.charging.previousNonTopUpMode == .limit)
        #expect(empty.charging.chargeLimit == 80)
        #expect(empty.charging.sailingLowerLimit == 70)
        #expect(empty.charging.dischargeAboveLimit == false)
        #expect(empty.charging.heatProtectionEnabled == true)
        #expect(empty.charging.heatProtectionCelsius == 38)
        #expect(empty.charging.sleepPolicy == .keepLimit)
        #expect(empty.charging.syncMagSafeLED == true)
        #expect(empty.charging.restoreOnQuit == true)

        let raw = Data(#"{"charging":{"mode":"sailing","previousNonTopUpMode":"topUp","chargeLimit":120,"sailingLowerLimit":99,"dischargeAboveLimit":true,"heatProtectionCelsius":10,"sleepPolicy":"allowSystem","syncMagSafeLED":false,"restoreOnQuit":false}}"#.utf8)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: raw)
        #expect(decoded.charging.mode == .sailing)
        #expect(decoded.charging.previousNonTopUpMode == .limit)
        #expect(decoded.charging.chargeLimit == 100)
        #expect(decoded.charging.sailingLowerLimit == 95)
        #expect(decoded.charging.dischargeAboveLimit == true)
        #expect(decoded.charging.heatProtectionCelsius == 33)
        #expect(decoded.charging.sleepPolicy == .allowSystem)
        #expect(decoded.charging.syncMagSafeLED == false)
        #expect(decoded.charging.restoreOnQuit == false)

        let low = Data(#"{"charging":{"chargeLimit":10,"sailingLowerLimit":10,"heatProtectionCelsius":99}}"#.utf8)
        let lowDecoded = try JSONDecoder().decode(AppConfig.self, from: low)
        #expect(lowDecoded.charging.chargeLimit == 50)
        #expect(lowDecoded.charging.sailingLowerLimit == 40)
        #expect(lowDecoded.charging.heatProtectionCelsius == 45)

        var app = AppConfig()
        app.charging = decoded.charging
        let roundTrip = try JSONDecoder().decode(AppConfig.self, from: try JSONEncoder().encode(app))
        #expect(roundTrip.charging == decoded.charging)
    }

    @Test func wireCommandAndReplyParsing() {
        #expect(ChargingControlCommand.caps.wireLine == "CHG_CAPS\n")
        #expect(ChargingControlCommand.state.wireLine == "CHG_STATE\n")
        #expect(ChargingControlCommand.reset.wireLine == "CHG_RESET\n")
        #expect(ChargingControlCommand.setRestoreOnExit(false).wireLine == "CHG_RESTORE_ON_EXIT 0\n")
        #expect(ChargingControlCommand.apply(inhibit: true, discharge: false, bclmLimit: 80, chwa: true, led: .green).wireLine == "CHG_APPLY 1 0 80 1 3\n")

        #expect(ChargingControlCommand.parse("CHG_CAPS\n") == .caps)
        #expect(ChargingControlCommand.parse("CHG_STATE\r\n") == .state)
        #expect(ChargingControlCommand.parse("CHG_RESET\n") == .reset)
        #expect(ChargingControlCommand.parse("CHG_RESTORE_ON_EXIT 1\n") == .setRestoreOnExit(true))
        #expect(ChargingControlCommand.parse("CHG_RESTORE_ON_EXIT 0") == .setRestoreOnExit(false))
        #expect(ChargingControlCommand.parse("CHG_APPLY 1 0 80 1 3\n") == .apply(inhibit: true, discharge: false, bclmLimit: 80, chwa: true, led: .green))
        #expect(ChargingControlCommand.parse("CHG_APPLY 0 1 0 0 4") == .apply(inhibit: false, discharge: true, bclmLimit: 0, chwa: false, led: .amber))

        #expect(ChargingControlCommand.parse("CHG_APPLY 2 0 80 1 3") == nil)
        #expect(ChargingControlCommand.parse("CHG_APPLY 1 0 49 1 3") == nil)
        #expect(ChargingControlCommand.parse("CHG_APPLY 1 0 101 1 3") == nil)
        #expect(ChargingControlCommand.parse("CHG_APPLY 1 0 80 1 2") == nil)
        #expect(ChargingControlCommand.parse("CHG_APPLY 1 0 80") == nil)
        #expect(ChargingControlCommand.parse("CHG_RESTORE_ON_EXIT 2") == nil)
        #expect(ChargingControlCommand.parse("rm -rf /") == nil)

        let capsReply = ChargingControlCommand.formatCapsReply(macOS27FallbackCaps)
        #expect(ChargingControlCommand.parseCapsReply(capsReply) == macOS27FallbackCaps)
        #expect(ChargingControlCommand.parseCapsReply("CAPS inhibit=bad discharge=chie chwa=0 aclc=1 native=0") == nil)

        let hwState = ChargingHardwareState(paused: true, discharging: false, chwa: true, bclm: 80, aclc: 3)
        let stateReply = ChargingControlCommand.formatStateReply(hwState)
        #expect(ChargingControlCommand.parseStateReply(stateReply) == hwState)
        #expect(ChargingControlCommand.parseStateReply("STATE broken") == nil)
    }

    @Test func policyEngineSystemNoBatteryAndUnsupported() {
        var config = ChargingConfig()
        config.mode = .limit

        let noBat = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: ChargingRuntimeState(),
            battery: nil,
            caps: nativeAppleSiliconCaps
        )
        #expect(noBat.phase == .noBattery)
        #expect(noBat.action == .resetToSystem)

        let unsupported = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: ChargingRuntimeState(),
            battery: makeBattery(percent: 65, isCharging: true),
            caps: ChargingHardwareCapabilities()
        )
        #expect(unsupported.phase == .unsupported)
        #expect(unsupported.action == .resetToSystem)

        var sysConfig = config
        sysConfig.mode = .system
        let system = ChargingPolicyEngine.evaluate(
            config: sysConfig,
            runtime: ChargingRuntimeState(wasHolding: true, wasDischarging: true, wasHeatPaused: true),
            battery: makeBattery(percent: 80, isCharging: true),
            caps: nativeAppleSiliconCaps
        )
        #expect(system.phase == .systemManaged)
        #expect(system.action == .resetToSystem)
        #expect(system.nextRuntime == ChargingRuntimeState())
    }

    @Test func policyEngineNativeLimitAndHysteresis() {
        var config = ChargingConfig()
        config.mode = .limit
        config.chargeLimit = 80

        let charging = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: ChargingRuntimeState(),
            battery: makeBattery(percent: 75, isCharging: true),
            caps: nativeAppleSiliconCaps
        )
        #expect(charging.phase == .chargingToLimit(limit: 80))
        #expect(charging.action == .apply(inhibit: false, discharge: false, bclmLimit: 80, chwa: true, led: .amber))
        #expect(charging.nextRuntime.wasHolding == false)

        let reached = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: charging.nextRuntime,
            battery: makeBattery(percent: 80, isCharging: true),
            caps: nativeAppleSiliconCaps
        )
        #expect(reached.phase == .holdingAtLimit(limit: 80))
        #expect(reached.action == .apply(inhibit: true, discharge: false, bclmLimit: 80, chwa: true, led: .green))
        #expect(reached.nextRuntime.wasHolding == true)

        // 79% 在 2% 滞回区间内继续保持
        let withinHysteresis = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: reached.nextRuntime,
            battery: makeBattery(percent: 79, isCharging: false),
            caps: nativeAppleSiliconCaps
        )
        #expect(withinHysteresis.phase == .holdingAtLimit(limit: 80))
        #expect(withinHysteresis.action == .apply(inhibit: true, discharge: false, bclmLimit: 80, chwa: true, led: .green))
        #expect(withinHysteresis.nextRuntime.wasHolding == true)

        // 回落到 78% 恢复充电
        let resumed = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: withinHysteresis.nextRuntime,
            battery: makeBattery(percent: 78, isCharging: false),
            caps: nativeAppleSiliconCaps
        )
        #expect(resumed.phase == .chargingToLimit(limit: 80))
        #expect(resumed.action == .apply(inhibit: false, discharge: false, bclmLimit: 80, chwa: true, led: .green))
        #expect(resumed.nextRuntime.wasHolding == false)

        // 拔掉电源立即交还并显示使用电池
        let unplugged = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: reached.nextRuntime,
            battery: makeBattery(percent: 79, isCharging: false, externalConnected: false),
            caps: nativeAppleSiliconCaps
        )
        #expect(unplugged.phase == .onBattery)
        #expect(unplugged.action == .resetToSystem)
    }

    @Test func policyEngineCHIEOnlyMacOS27FallbackNoDrainWhenNativeHolding() {
        var config = ChargingConfig()
        config.mode = .limit
        config.chargeLimit = 80

        // macOS 原生已经暂停充电（!isCharging && !wasHolding）：绝不无故断电放电
        let nativeHold = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: ChargingRuntimeState(),
            battery: makeBattery(percent: 80, isCharging: false, externalConnected: true),
            caps: macOS27FallbackCaps
        )
        #expect(nativeHold.phase == .holdingAtLimit(limit: 80))
        #expect(nativeHold.action == .apply(inhibit: false, discharge: false, bclmLimit: 100, chwa: false, led: .green))
        #expect(nativeHold.nextRuntime.wasHolding == false)

        // 若系统真的在 80% 继续充电，则通过 CHIE 断电保持并进入 5% 滞回区间
        let cutoffHold = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: ChargingRuntimeState(),
            battery: makeBattery(percent: 80, isCharging: true, externalConnected: true),
            caps: macOS27FallbackCaps
        )
        #expect(cutoffHold.phase == .holdingAtLimitFallback(limit: 80))
        #expect(cutoffHold.action == .apply(inhibit: false, discharge: true, bclmLimit: 100, chwa: false, led: .green))
        #expect(cutoffHold.nextRuntime.wasHolding == true)

        // CHIE=0x08 导致 ExternalConnected 短暂报 false 时，在 >75% 区间内保持不断抖动
        let stillHolding = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: cutoffHold.nextRuntime,
            battery: makeBattery(percent: 77, isCharging: false, externalConnected: false),
            caps: macOS27FallbackCaps
        )
        #expect(stillHolding.phase == .holdingAtLimitFallback(limit: 80))
        #expect(stillHolding.action == .apply(inhibit: false, discharge: true, bclmLimit: 100, chwa: false, led: .green))

        // 降至 75%（80 - 5）释放 CHIE，恢复适配器直供与充电
        let release = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: stillHolding.nextRuntime,
            battery: makeBattery(percent: 75, isCharging: false, externalConnected: false),
            caps: macOS27FallbackCaps
        )
        #expect(release.phase == .onBattery)
        #expect(release.action == .resetToSystem)
        #expect(release.nextRuntime.wasHolding == false)
    }

    @Test func policyEngineSailingAndTopUpAutoExit() {
        var sailing = ChargingConfig()
        sailing.mode = .sailing
        sailing.sailingLowerLimit = 70
        sailing.chargeLimit = 80

        let reachUpper = ChargingPolicyEngine.evaluate(
            config: sailing,
            runtime: ChargingRuntimeState(),
            battery: makeBattery(percent: 80, isCharging: true),
            caps: nativeAppleSiliconCaps
        )
        #expect(reachUpper.phase == .sailingHolding(lower: 70, upper: 80))
        #expect(reachUpper.nextRuntime.wasHolding == true)

        let midHold = ChargingPolicyEngine.evaluate(
            config: sailing,
            runtime: reachUpper.nextRuntime,
            battery: makeBattery(percent: 71, isCharging: false),
            caps: nativeAppleSiliconCaps
        )
        #expect(midHold.phase == .sailingHolding(lower: 70, upper: 80))
        #expect(midHold.action == .apply(inhibit: true, discharge: false, bclmLimit: 80, chwa: true, led: .green))

        let resumeAtLower = ChargingPolicyEngine.evaluate(
            config: sailing,
            runtime: midHold.nextRuntime,
            battery: makeBattery(percent: 70, isCharging: false),
            caps: nativeAppleSiliconCaps
        )
        #expect(resumeAtLower.phase == .sailingCharging(lower: 70, upper: 80))
        #expect(resumeAtLower.action == .apply(inhibit: false, discharge: false, bclmLimit: 80, chwa: true, led: .green))
        #expect(resumeAtLower.nextRuntime.wasHolding == false)

        var topUp = ChargingConfig()
        topUp.mode = .topUp
        topUp.previousNonTopUpMode = .sailing

        let topping = ChargingPolicyEngine.evaluate(
            config: topUp,
            runtime: ChargingRuntimeState(),
            battery: makeBattery(percent: 88, isCharging: true),
            caps: nativeAppleSiliconCaps
        )
        #expect(topping.phase == .toppingUp)
        #expect(topping.autoExitTopUp == false)
        #expect(topping.action == .apply(inhibit: false, discharge: false, bclmLimit: 100, chwa: false, led: .amber))

        let fullExit = ChargingPolicyEngine.evaluate(
            config: topUp,
            runtime: ChargingRuntimeState(),
            battery: makeBattery(percent: 100, isCharging: false, isFullyCharged: true),
            caps: nativeAppleSiliconCaps
        )
        #expect(fullExit.phase == .topUpComplete)
        #expect(fullExit.autoExitTopUp == true)

        let unplugExit = ChargingPolicyEngine.evaluate(
            config: topUp,
            runtime: ChargingRuntimeState(),
            battery: makeBattery(percent: 92, isCharging: false, externalConnected: false),
            caps: nativeAppleSiliconCaps
        )
        #expect(unplugExit.phase == .onBattery)
        #expect(unplugExit.autoExitTopUp == true)
    }

    @Test func policyEngineDischargeAboveLimitSafetyFloorHeatAndSleep() {
        var config = ChargingConfig()
        config.mode = .limit
        config.chargeLimit = 80
        config.dischargeAboveLimit = true
        config.heatProtectionEnabled = true
        config.heatProtectionCelsius = 38

        // 81% 在 +1 缓冲内不触发新放电
        let margin = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: ChargingRuntimeState(),
            battery: makeBattery(percent: 81, isCharging: false),
            caps: nativeAppleSiliconCaps
        )
        #expect(margin.phase == .holdingAtLimit(limit: 80))
        #expect(margin.nextRuntime.wasDischarging == false)

        // 85% 触发主动放电
        let startDischarge = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: ChargingRuntimeState(),
            battery: makeBattery(percent: 85, isCharging: false),
            caps: nativeAppleSiliconCaps
        )
        #expect(startDischarge.phase == .dischargingToLimit(target: 80))
        #expect(startDischarge.action == .apply(inhibit: true, discharge: true, bclmLimit: 80, chwa: false, led: .green))
        #expect(startDischarge.nextRuntime.wasDischarging == true)

        // 降至 80% 立即停止放电并进入保持
        let finishDischarge = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: startDischarge.nextRuntime,
            battery: makeBattery(percent: 80, isCharging: false, externalConnected: false),
            caps: nativeAppleSiliconCaps
        )
        #expect(finishDischarge.phase == .holdingAtLimit(limit: 80))
        #expect(finishDischarge.action == .apply(inhibit: true, discharge: false, bclmLimit: 80, chwa: true, led: .green))
        #expect(finishDischarge.nextRuntime.wasDischarging == false)

        // 20% 安全底线绝对禁止放电
        var lowSafeConfig = config
        lowSafeConfig.chargeLimit = 50
        let floorCheck = ChargingPolicyEngine.evaluate(
            config: lowSafeConfig,
            runtime: ChargingRuntimeState(wasHolding: true, wasDischarging: true, wasHeatPaused: false),
            battery: makeBattery(percent: 20, isCharging: false, externalConnected: true),
            caps: macOS27FallbackCaps
        )
        #expect(floorCheck.action == .apply(inhibit: false, discharge: false, bclmLimit: 100, chwa: false, led: .green))

        // 高温保护：即使在 95% 且开启放电，高温时也必须关闭放电并暂停充电（滞回 2°C）
        let hot = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: startDischarge.nextRuntime,
            battery: makeBattery(percent: 95, isCharging: true, temp: 38.0),
            caps: nativeAppleSiliconCaps
        )
        #expect(hot.phase == .heatPaused(celsius: 38.0))
        #expect(hot.action == .apply(inhibit: true, discharge: false, bclmLimit: 80, chwa: true, led: .green))
        #expect(hot.nextRuntime.wasHeatPaused == true)
        #expect(hot.nextRuntime.wasDischarging == false)

        let stillHot = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: hot.nextRuntime,
            battery: makeBattery(percent: 70, isCharging: false, temp: 36.5),
            caps: nativeAppleSiliconCaps
        )
        #expect(stillHot.phase == .heatPaused(celsius: 36.5))
        #expect(stillHot.nextRuntime.wasHeatPaused == true)

        let cooled = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: stillHot.nextRuntime,
            battery: makeBattery(percent: 70, isCharging: true, temp: 36.0),
            caps: nativeAppleSiliconCaps
        )
        #expect(cooled.phase == .chargingToLimit(limit: 80))
        #expect(cooled.nextRuntime.wasHeatPaused == false)

        // CHIE-only 高温正在充电时绝不能靠断电放电降温
        let fallbackHot = ChargingPolicyEngine.evaluate(
            config: config,
            runtime: ChargingRuntimeState(),
            battery: makeBattery(percent: 70, isCharging: true, temp: 39.0),
            caps: macOS27FallbackCaps
        )
        #expect(fallbackHot.phase == .heatWarning(celsius: 39.0))
        #expect(fallbackHot.action == .apply(inhibit: false, discharge: false, bclmLimit: 100, chwa: false, led: .green))

        // 休眠前动作：keepLimit 清除放电并保持限充/CHWA；allowSystem 交还系统
        let sleepKeep = ChargingPolicyEngine.sleepAction(
            config: config,
            runtime: ChargingRuntimeState(wasHolding: true, wasDischarging: true, wasHeatPaused: false),
            caps: nativeAppleSiliconCaps
        )
        #expect(sleepKeep == .apply(inhibit: true, discharge: false, bclmLimit: 100, chwa: true, led: .green))

        let sleepKeepFallback = ChargingPolicyEngine.sleepAction(
            config: config,
            runtime: ChargingRuntimeState(wasHolding: true, wasDischarging: true, wasHeatPaused: false),
            caps: macOS27FallbackCaps
        )
        #expect(sleepKeepFallback == .apply(inhibit: false, discharge: false, bclmLimit: 100, chwa: false, led: .system))

        var sleepSystemConfig = config
        sleepSystemConfig.sleepPolicy = .allowSystem
        let sleepReset = ChargingPolicyEngine.sleepAction(
            config: sleepSystemConfig,
            runtime: ChargingRuntimeState(wasHolding: true, wasDischarging: false, wasHeatPaused: false),
            caps: nativeAppleSiliconCaps
        )
        #expect(sleepReset == .resetToSystem)
    }

    @Test func backupPollingCadenceMatchesSettingsVisibility() {
        let visible = ChargingManager.backupPollingCadence(settingsVisible: true)
        #expect(visible.interval == 5.0)
        #expect(visible.tolerance == 1.0)

        let hidden = ChargingManager.backupPollingCadence(settingsVisible: false)
        #expect(hidden.interval == 60.0)
        #expect(hidden.tolerance == 15.0)
    }
}
