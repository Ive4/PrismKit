// SPDX-License-Identifier: MIT

import AppKit
import Darwin
import Foundation
import IOKit
import IOKit.ps
import os

enum ChargingInhibitBackend: String, Equatable {
    case chte
    case ch0b
    case bclm
    case none
}

enum ChargingDischargeBackend: String, Equatable {
    case chie
    case ch0i
    case none
}

enum ChargingMagSafeLED: Int, Equatable {
    case system = 0
    case green = 3
    case amber = 4
}

struct ChargingHardwareCapabilities: Equatable {
    var inhibitBackend: ChargingInhibitBackend = .none
    var dischargeBackend: ChargingDischargeBackend = .none
    var supportsCHWA = false
    var supportsACLC = false
    var nativeOSChargeLimit: Int? = nil

    var supportsChargeInhibit: Bool { inhibitBackend != .none }
    var supportsDischarge: Bool { dischargeBackend != .none }
    var canControlCharging: Bool { supportsChargeInhibit || supportsDischarge }
    var usesAdapterCutoffFallback: Bool { !supportsChargeInhibit && supportsDischarge }

    var backendSummary: String {
        guard canControlCharging else {
            return L("当前机型未检测到可用的 SMC 充电控制键")
        }
        var parts: [String] = []
        switch inhibitBackend {
        case .chte: parts.append(L("限充键：%@", "CHTE"))
        case .ch0b: parts.append(L("限充键：%@", "CH0B"))
        case .bclm: parts.append(L("限充键：%@", "BCLM"))
        case .none: parts.append(L("限充键：无（断开供电回退）"))
        }
        switch dischargeBackend {
        case .chie: parts.append(L("放电键：%@", "CHIE"))
        case .ch0i: parts.append(L("放电键：%@", "CH0I"))
        case .none: break
        }
        if supportsCHWA {
            parts.append("CHWA")
        }
        if supportsACLC {
            parts.append("MagSafe LED")
        }
        return parts.joined(separator: " · ")
    }
}

enum ChargingHardwareAction: Equatable {
    case resetToSystem
    case apply(
        inhibit: Bool,
        discharge: Bool,
        bclmLimit: Int,
        chwa: Bool,
        led: ChargingMagSafeLED
    )
}

enum ChargingPhaseTone: Equatable {
    case neutral
    case active
    case holding
    case discharging
    case warning
}

enum ChargingPhase: Equatable {
    case noBattery
    case systemManaged
    case onBattery
    case chargingToLimit(limit: Int)
    case holdingAtLimit(limit: Int)
    case holdingAtLimitFallback(limit: Int)
    case sailingCharging(lower: Int, upper: Int)
    case sailingHolding(lower: Int, upper: Int)
    case sailingHoldingFallback(lower: Int, upper: Int)
    case dischargingToLimit(target: Int)
    case toppingUp
    case topUpComplete
    case heatPaused(celsius: Double)
    case heatWarning(celsius: Double)
    case unsupported

    var statusText: String {
        switch self {
        case .noBattery:
            return L("未检测到内置电池")
        case .systemManaged:
            return L("系统默认管理")
        case .onBattery:
            return L("使用电池供电")
        case .chargingToLimit(let limit):
            return L("正在充电至上限 %ld%%", limit)
        case .holdingAtLimit(let limit):
            return L("已达上限 %ld%% · 电源直供", limit)
        case .holdingAtLimitFallback(let limit):
            return L("已达上限 %ld%% · 断开供电保持", limit)
        case .sailingCharging(let lower, let upper):
            return L("航行充电 · 目标 %ld%%–%ld%%", lower, upper)
        case .sailingHolding(let lower, let upper):
            return L("航行保持 · %ld%%–%ld%%", lower, upper)
        case .sailingHoldingFallback(let lower, let upper):
            return L("航行断开保持 · %ld%%–%ld%%", lower, upper)
        case .dischargingToLimit(let target):
            return L("正在放电至目标 %ld%%", target)
        case .toppingUp:
            return L("正在临时充满至 100%")
        case .topUpComplete:
            return L("已充满 · 即将恢复原模式")
        case .heatPaused(let celsius):
            return L("温度 %@°C · 高温已暂停充电", String(format: "%.1f", celsius))
        case .heatWarning(let celsius):
            return L("电池温度 %@°C 偏高", String(format: "%.1f", celsius))
        case .unsupported:
            return L("当前机型不支持 SMC 充电控制")
        }
    }

    var compactStatusText: String {
        switch self {
        case .noBattery:
            return L("无电池")
        case .systemManaged:
            return L("系统默认")
        case .onBattery:
            return L("电池供电")
        case .chargingToLimit(let limit):
            return L("充至 %ld%%", limit)
        case .holdingAtLimit(let limit):
            return L("限充 %ld%% · 电源直供", limit)
        case .holdingAtLimitFallback(let limit):
            return L("限充 %ld%% · 断开保持", limit)
        case .sailingCharging(let lower, let upper):
            return L("航行充电 %ld%%–%ld%%", lower, upper)
        case .sailingHolding(let lower, let upper):
            return L("航行保持 %ld%%–%ld%%", lower, upper)
        case .sailingHoldingFallback(let lower, let upper):
            return L("航行回落 %ld%%–%ld%%", lower, upper)
        case .dischargingToLimit(let target):
            return L("放电至 %ld%%", target)
        case .toppingUp:
            return L("临时充满中")
        case .topUpComplete:
            return L("已充满 100%")
        case .heatPaused(let celsius):
            return L("高温暂停 %ld°C", Int(celsius.rounded()))
        case .heatWarning(let celsius):
            return L("温度偏高 %ld°C", Int(celsius.rounded()))
        case .unsupported:
            return L("暂不支持")
        }
    }

    var tone: ChargingPhaseTone {
        switch self {
        case .noBattery, .systemManaged, .onBattery, .unsupported:
            return .neutral
        case .chargingToLimit, .sailingCharging, .toppingUp:
            return .active
        case .holdingAtLimit, .holdingAtLimitFallback, .sailingHolding, .sailingHoldingFallback, .topUpComplete:
            return .holding
        case .dischargingToLimit:
            return .discharging
        case .heatPaused, .heatWarning:
            return .warning
        }
    }
}

struct ChargingRuntimeState: Equatable {
    var wasHolding = false
    var wasDischarging = false
    var wasHeatPaused = false
}

struct ChargingDecision: Equatable {
    let phase: ChargingPhase
    let action: ChargingHardwareAction
    let nextRuntime: ChargingRuntimeState
    let autoExitTopUp: Bool
}

enum ChargingPolicyEngine {
    static let minSafeDischargePercent = 20
    static let nativeResumeHysteresis = 2
    static let fallbackResumeHysteresis = 5
    static let heatResumeHysteresisCelsius = 2.0

    static func evaluate(
        config rawConfig: ChargingConfig,
        runtime: ChargingRuntimeState,
        battery: BatteryDetails?,
        caps: ChargingHardwareCapabilities
    ) -> ChargingDecision {
        var config = rawConfig
        config.normalize()

        guard let battery else {
            return ChargingDecision(
                phase: .noBattery,
                action: .resetToSystem,
                nextRuntime: ChargingRuntimeState(),
                autoExitTopUp: false
            )
        }

        if config.mode == .system {
            return ChargingDecision(
                phase: .systemManaged,
                action: .resetToSystem,
                nextRuntime: ChargingRuntimeState(),
                autoExitTopUp: false
            )
        }

        if !caps.canControlCharging {
            if config.heatProtectionEnabled,
               let temp = battery.temperatureCelsius,
               temp >= Double(config.heatProtectionCelsius) {
                return ChargingDecision(
                    phase: .heatWarning(celsius: temp),
                    action: .resetToSystem,
                    nextRuntime: ChargingRuntimeState(),
                    autoExitTopUp: false
                )
            }
            return ChargingDecision(
                phase: .unsupported,
                action: .resetToSystem,
                nextRuntime: ChargingRuntimeState(),
                autoExitTopUp: false
            )
        }

        let chwaForSleep = config.sleepPolicy == .keepLimit
            && caps.supportsCHWA
            && (config.mode == .limit || config.mode == .sailing)
            && config.chargeLimit == 80

        // 1. 临时充满（100%）：充满或拔掉电源时自动退回原模式
        if config.mode == .topUp {
            let isComplete = battery.percent >= 100 || battery.isFullyCharged
            if !battery.externalConnected {
                return ChargingDecision(
                    phase: .onBattery,
                    action: .resetToSystem,
                    nextRuntime: ChargingRuntimeState(),
                    autoExitTopUp: true
                )
            }
            if isComplete {
                return ChargingDecision(
                    phase: .topUpComplete,
                    action: .resetToSystem,
                    nextRuntime: ChargingRuntimeState(),
                    autoExitTopUp: true
                )
            }
            let led: ChargingMagSafeLED = config.syncMagSafeLED ? .amber : .system
            return ChargingDecision(
                phase: .toppingUp,
                action: .apply(inhibit: false, discharge: false, bclmLimit: 100, chwa: false, led: led),
                nextRuntime: ChargingRuntimeState(),
                autoExitTopUp: false
            )
        }

        // CHIE 切断适配器期间 IOKit 可能报告 ExternalConnected=false；持续保持/放电并在抵达目标上限时平滑收尾。
        let fallbackHoldingActive = caps.usesAdapterCutoffFallback
            && runtime.wasHolding
            && battery.percent > Self.minSafeDischargePercent
            && battery.percent > fallbackResumeFloor(for: config)
        let dischargingTransition = runtime.wasDischarging
            && caps.supportsDischarge
            && config.dischargeAboveLimit

        let adapterEffectivelyConnected = battery.externalConnected || fallbackHoldingActive || dischargingTransition

        guard adapterEffectivelyConnected else {
            return ChargingDecision(
                phase: .onBattery,
                action: .resetToSystem,
                nextRuntime: ChargingRuntimeState(),
                autoExitTopUp: false
            )
        }

        // 2. 高温充电保护（滞回 2°C；高温时绝不允许放电）
        if config.heatProtectionEnabled, let temp = battery.temperatureCelsius {
            let triggerC = Double(config.heatProtectionCelsius)
            let resumeC = triggerC - Self.heatResumeHysteresisCelsius
            let isHeatPaused = temp >= triggerC || (runtime.wasHeatPaused && temp > resumeC)
            if isHeatPaused {
                let led: ChargingMagSafeLED = config.syncMagSafeLED ? .green : .system
                if caps.supportsChargeInhibit {
                    let bclmTarget = max(ChargingConfig.minChargeLimit, min(100, min(config.chargeLimit, battery.percent)))
                    return ChargingDecision(
                        phase: .heatPaused(celsius: temp),
                        action: .apply(
                            inhibit: true,
                            discharge: false,
                            bclmLimit: bclmTarget,
                            chwa: chwaForSleep,
                            led: led
                        ),
                        nextRuntime: ChargingRuntimeState(
                            wasHolding: runtime.wasHolding,
                            wasDischarging: false,
                            wasHeatPaused: true
                        ),
                        autoExitTopUp: false
                    )
                }
                return ChargingDecision(
                    phase: battery.isCharging ? .heatWarning(celsius: temp) : .heatPaused(celsius: temp),
                    action: .apply(
                        inhibit: false,
                        discharge: false,
                        bclmLimit: 100,
                        chwa: false,
                        led: led
                    ),
                    nextRuntime: ChargingRuntimeState(
                        wasHolding: false,
                        wasDischarging: false,
                        wasHeatPaused: true
                    ),
                    autoExitTopUp: false
                )
            }
        }

        let upper = config.chargeLimit
        let lower = config.mode == .sailing
            ? config.sailingLowerLimit
            : max(ChargingConfig.minChargeLimit - Self.fallbackResumeHysteresis, upper - (caps.supportsChargeInhibit ? Self.nativeResumeHysteresis : Self.fallbackResumeHysteresis))

        // 3. 高于上限自动放电（仅在受控区间内执行，低于等于 20% 绝对禁止放电）
        if config.dischargeAboveLimit,
           caps.supportsDischarge,
           battery.percent > Self.minSafeDischargePercent {
            let shouldDischarge = runtime.wasDischarging
                ? battery.percent > upper
                : battery.percent > upper + 1
            if shouldDischarge {
                let led: ChargingMagSafeLED = config.syncMagSafeLED ? .green : .system
                return ChargingDecision(
                    phase: .dischargingToLimit(target: upper),
                    action: .apply(
                        inhibit: caps.supportsChargeInhibit,
                        discharge: true,
                        bclmLimit: upper,
                        chwa: false,
                        led: led
                    ),
                    nextRuntime: ChargingRuntimeState(
                        wasHolding: false,
                        wasDischarging: true,
                        wasHeatPaused: false
                    ),
                    autoExitTopUp: false
                )
            }
        }

        // 4. 上限养护 & 航行模式
        if caps.supportsChargeInhibit {
            let shouldHold: Bool
            if runtime.wasHolding {
                shouldHold = battery.percent > lower
            } else {
                shouldHold = battery.percent >= upper
            }

            if shouldHold {
                let led: ChargingMagSafeLED = config.syncMagSafeLED ? .green : .system
                let phase: ChargingPhase = config.mode == .sailing
                    ? .sailingHolding(lower: lower, upper: upper)
                    : .holdingAtLimit(limit: upper)
                return ChargingDecision(
                    phase: phase,
                    action: .apply(
                        inhibit: true,
                        discharge: false,
                        bclmLimit: upper,
                        chwa: chwaForSleep,
                        led: led
                    ),
                    nextRuntime: ChargingRuntimeState(
                        wasHolding: true,
                        wasDischarging: false,
                        wasHeatPaused: false
                    ),
                    autoExitTopUp: false
                )
            } else {
                let led: ChargingMagSafeLED = config.syncMagSafeLED ? (battery.isCharging ? .amber : .green) : .system
                let phase: ChargingPhase = config.mode == .sailing
                    ? .sailingCharging(lower: lower, upper: upper)
                    : .chargingToLimit(limit: upper)
                return ChargingDecision(
                    phase: phase,
                    action: .apply(
                        inhibit: false,
                        discharge: false,
                        bclmLimit: upper,
                        chwa: chwaForSleep,
                        led: led
                    ),
                    nextRuntime: ChargingRuntimeState(
                        wasHolding: false,
                        wasDischarging: false,
                        wasHeatPaused: false
                    ),
                    autoExitTopUp: false
                )
            }
        }

        // 5. 仅支持 CHIE/CH0I 适配器断电回退的机型（如 macOS 27+ 锁定 CHTE 的 Apple Silicon）：
        // 若系统已在电源直供下暂停充电（!isCharging && !wasHolding），绝不无故切断适配器电源。
        if runtime.wasHolding {
            if battery.percent > lower && battery.percent > Self.minSafeDischargePercent {
                let led: ChargingMagSafeLED = config.syncMagSafeLED ? .green : .system
                let phase: ChargingPhase = config.mode == .sailing
                    ? .sailingHoldingFallback(lower: lower, upper: upper)
                    : .holdingAtLimitFallback(limit: upper)
                return ChargingDecision(
                    phase: phase,
                    action: .apply(
                        inhibit: false,
                        discharge: true,
                        bclmLimit: 100,
                        chwa: false,
                        led: led
                    ),
                    nextRuntime: ChargingRuntimeState(
                        wasHolding: true,
                        wasDischarging: false,
                        wasHeatPaused: false
                    ),
                    autoExitTopUp: false
                )
            }
        }

        if battery.percent >= upper {
            if battery.isCharging && battery.percent > Self.minSafeDischargePercent {
                let led: ChargingMagSafeLED = config.syncMagSafeLED ? .green : .system
                let phase: ChargingPhase = config.mode == .sailing
                    ? .sailingHoldingFallback(lower: lower, upper: upper)
                    : .holdingAtLimitFallback(limit: upper)
                return ChargingDecision(
                    phase: phase,
                    action: .apply(
                        inhibit: false,
                        discharge: true,
                        bclmLimit: 100,
                        chwa: false,
                        led: led
                    ),
                    nextRuntime: ChargingRuntimeState(
                        wasHolding: true,
                        wasDischarging: false,
                        wasHeatPaused: false
                    ),
                    autoExitTopUp: false
                )
            }

            let led: ChargingMagSafeLED = config.syncMagSafeLED ? .green : .system
            let phase: ChargingPhase = config.mode == .sailing
                ? .sailingHolding(lower: lower, upper: upper)
                : .holdingAtLimit(limit: upper)
            return ChargingDecision(
                phase: phase,
                action: .apply(
                    inhibit: false,
                    discharge: false,
                    bclmLimit: 100,
                    chwa: false,
                    led: led
                ),
                nextRuntime: ChargingRuntimeState(
                    wasHolding: false,
                    wasDischarging: false,
                    wasHeatPaused: false
                ),
                autoExitTopUp: false
            )
        }

        let led: ChargingMagSafeLED = config.syncMagSafeLED ? (battery.isCharging ? .amber : .green) : .system
        let phase: ChargingPhase = config.mode == .sailing
            ? .sailingCharging(lower: lower, upper: upper)
            : .chargingToLimit(limit: upper)
        return ChargingDecision(
            phase: phase,
            action: .apply(
                inhibit: false,
                discharge: false,
                bclmLimit: 100,
                chwa: false,
                led: led
            ),
            nextRuntime: ChargingRuntimeState(
                wasHolding: false,
                wasDischarging: false,
                wasHeatPaused: false
            ),
            autoExitTopUp: false
        )
    }

    static func sleepAction(
        config rawConfig: ChargingConfig,
        runtime: ChargingRuntimeState = ChargingRuntimeState(),
        caps: ChargingHardwareCapabilities
    ) -> ChargingHardwareAction? {
        var config = rawConfig
        config.normalize()
        guard config.mode != .system, caps.canControlCharging else { return nil }
        if config.sleepPolicy == .allowSystem {
            return .resetToSystem
        }
        if config.mode == .topUp {
            return .apply(inhibit: false, discharge: false, bclmLimit: 100, chwa: false, led: .system)
        }
        // 休眠前必须强制关闭 CHIE/CH0I 放电，避免过夜耗尽电池
        let chwa = caps.supportsCHWA && config.chargeLimit == 80
        let keepInhibit = caps.supportsChargeInhibit && runtime.wasHolding
        return .apply(
            inhibit: keepInhibit,
            discharge: false,
            bclmLimit: caps.inhibitBackend == .bclm ? config.chargeLimit : 100,
            chwa: chwa,
            led: config.syncMagSafeLED && keepInhibit ? .green : .system
        )
    }

    private static func fallbackResumeFloor(for config: ChargingConfig) -> Int {
        switch config.mode {
        case .sailing:
            return config.sailingLowerLimit
        case .limit:
            return max(Self.minSafeDischargePercent, config.chargeLimit - Self.fallbackResumeHysteresis)
        case .system, .topUp:
            return Self.minSafeDischargePercent
        }
    }
}

struct ChargingHardwareState: Equatable {
    var paused: Bool
    var discharging: Bool
    var chwa: Bool
    var bclm: Int
    var aclc: Int
}

enum ChargingControlCommand: Equatable {
    case caps
    case state
    case apply(inhibit: Bool, discharge: Bool, bclmLimit: Int, chwa: Bool, led: ChargingMagSafeLED)
    case reset
    case setRestoreOnExit(Bool)

    var wireLine: String {
        switch self {
        case .caps:
            return "CHG_CAPS\n"
        case .state:
            return "CHG_STATE\n"
        case .apply(let inhibit, let discharge, let bclmLimit, let chwa, let led):
            let clampedBCLM = bclmLimit == 0 ? 0 : ChargingConfig.normalizedChargeLimit(bclmLimit)
            return "CHG_APPLY \(inhibit ? 1 : 0) \(discharge ? 1 : 0) \(clampedBCLM) \(chwa ? 1 : 0) \(led.rawValue)\n"
        case .reset:
            return "CHG_RESET\n"
        case .setRestoreOnExit(let restore):
            return "CHG_RESTORE_ON_EXIT \(restore ? 1 : 0)\n"
        }
    }

    static func parse(_ line: String) -> ChargingControlCommand? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
        guard let verb = parts.first else { return nil }
        switch verb {
        case "CHG_CAPS":
            return parts.count == 1 ? .caps : nil
        case "CHG_STATE":
            return parts.count == 1 ? .state : nil
        case "CHG_RESET":
            return parts.count == 1 ? .reset : nil
        case "CHG_RESTORE_ON_EXIT":
            guard parts.count == 2, let flag = parseBinaryFlag(parts[1]) else { return nil }
            return .setRestoreOnExit(flag)
        case "CHG_APPLY":
            guard parts.count == 6,
                  let inhibit = parseBinaryFlag(parts[1]),
                  let discharge = parseBinaryFlag(parts[2]),
                  let bclmLimit = Int(parts[3]),
                  bclmLimit == 0 || (ChargingConfig.minChargeLimit...ChargingConfig.maxChargeLimit).contains(bclmLimit),
                  let chwa = parseBinaryFlag(parts[4]),
                  let ledRaw = Int(parts[5]),
                  let led = ChargingMagSafeLED(rawValue: ledRaw) else {
                return nil
            }
            return .apply(inhibit: inhibit, discharge: discharge, bclmLimit: bclmLimit, chwa: chwa, led: led)
        default:
            return nil
        }
    }

    private static func parseBinaryFlag(_ token: Substring) -> Bool? {
        switch token {
        case "0": false
        case "1": true
        default: nil
        }
    }

    static func formatCapsReply(_ caps: ChargingHardwareCapabilities) -> String {
        "CAPS inhibit=\(caps.inhibitBackend.rawValue) discharge=\(caps.dischargeBackend.rawValue) chwa=\(caps.supportsCHWA ? 1 : 0) aclc=\(caps.supportsACLC ? 1 : 0) native=\(caps.nativeOSChargeLimit ?? 0)"
    }

    static func parseCapsReply(_ reply: String?) -> ChargingHardwareCapabilities? {
        guard let trimmed = reply?.trimmingCharacters(in: .whitespacesAndNewlines),
              trimmed.hasPrefix("CAPS ") else {
            return nil
        }
        var kv: [String: String] = [:]
        for token in trimmed.dropFirst("CAPS ".count).split(separator: " ", omittingEmptySubsequences: true) {
            let pair = token.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { return nil }
            kv[String(pair[0])] = String(pair[1])
        }
        guard let inhibitRaw = kv["inhibit"],
              let inhibit = ChargingInhibitBackend(rawValue: inhibitRaw),
              let dischargeRaw = kv["discharge"],
              let discharge = ChargingDischargeBackend(rawValue: dischargeRaw),
              let chwaStr = kv["chwa"], let chwaInt = Int(chwaStr), chwaInt == 0 || chwaInt == 1,
              let aclcStr = kv["aclc"], let aclcInt = Int(aclcStr), aclcInt == 0 || aclcInt == 1,
              let nativeStr = kv["native"], let nativeInt = Int(nativeStr), nativeInt >= 0, nativeInt <= 100 else {
            return nil
        }
        return ChargingHardwareCapabilities(
            inhibitBackend: inhibit,
            dischargeBackend: discharge,
            supportsCHWA: chwaInt == 1,
            supportsACLC: aclcInt == 1,
            nativeOSChargeLimit: (ChargingConfig.minChargeLimit...100).contains(nativeInt) ? nativeInt : nil
        )
    }

    static func formatStateReply(_ state: ChargingHardwareState) -> String {
        "STATE paused=\(state.paused ? 1 : 0) discharging=\(state.discharging ? 1 : 0) chwa=\(state.chwa ? 1 : 0) bclm=\(state.bclm) aclc=\(state.aclc)"
    }

    static func parseStateReply(_ reply: String?) -> ChargingHardwareState? {
        guard let trimmed = reply?.trimmingCharacters(in: .whitespacesAndNewlines),
              trimmed.hasPrefix("STATE ") else {
            return nil
        }
        var kv: [String: Int] = [:]
        for token in trimmed.dropFirst("STATE ".count).split(separator: " ", omittingEmptySubsequences: true) {
            let pair = token.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, let value = Int(pair[1]) else { return nil }
            kv[String(pair[0])] = value
        }
        guard let paused = kv["paused"], paused == 0 || paused == 1,
              let discharging = kv["discharging"], discharging == 0 || discharging == 1,
              let chwa = kv["chwa"], chwa == 0 || chwa == 1,
              let bclm = kv["bclm"], bclm >= 0, bclm <= 100,
              let aclc = kv["aclc"], aclc >= 0, aclc <= 255 else {
            return nil
        }
        return ChargingHardwareState(
            paused: paused == 1,
            discharging: discharging == 1,
            chwa: chwa == 1,
            bclm: bclm,
            aclc: aclc
        )
    }
}

/// 通过 AppleSMC 探测并写入充电限流/放电/MagSafe LED 键值（读写共走 `SMCKeyClient`）。
final class ChargingSMC {
    enum ApplyResult: Equatable {
        case applied
        case missingInhibitKey
        case missingDischargeKey
        case writeFailed
    }

    private let client = SMCKeyClient()
    private var cachedCaps: ChargingHardwareCapabilities?

    static func probeCapabilitiesReadOnly() -> ChargingHardwareCapabilities {
        ChargingSMC().probeCapabilities()
    }

    static func readBatteryTemperatureReadOnly() -> Double? {
        let client = SMCKeyClient()
        guard client.ensureConnection() else { return nil }
        var readings: [Double] = []
        for key in ["TB0T", "TB1T", "TB2T"] {
            guard let info = client.readKeyInfo(key),
                  let bytes = client.readKeyBytes(key),
                  let temp = ChipTemperatureReader.decode(type: info.type, bytes: bytes),
                  temp > 5, temp < 90 else {
                continue
            }
            readings.append(temp)
        }
        guard !readings.isEmpty else { return nil }
        return readings.max()
    }

    static func readBatteryDetailsReadOnly(cachedService: inout io_service_t) -> BatteryDetails? {
        if cachedService != 0, IORegistryEntryInPlane(cachedService, kIOServicePlane) == 0 {
            IOObjectRelease(cachedService)
            cachedService = 0
        }
        if cachedService == 0 {
            let matched = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            guard matched != 0 else { return nil }
            cachedService = matched
        }

        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(cachedService, &unmanagedProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = unmanagedProps?.takeRetainedValue() as? [String: Any] else {
            IOObjectRelease(cachedService)
            cachedService = 0
            return nil
        }

        let smcTemp = readBatteryTemperatureReadOnly()
        return BatteryDetails.parse(
            properties: props,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            smcBatteryTemp: smcTemp,
            smcPower: nil
        )
    }

    func probeCapabilities() -> ChargingHardwareCapabilities {
        guard client.ensureConnection() else {
            return ChargingHardwareCapabilities()
        }

        let inhibitBackend: ChargingInhibitBackend
        if client.isWritableKey("CHTE", minSize: 4) {
            inhibitBackend = .chte
        } else if client.isWritableKey("CH0B", minSize: 1) {
            inhibitBackend = .ch0b
        } else if client.isWritableKey("BCLM", minSize: 1) {
            inhibitBackend = .bclm
        } else {
            inhibitBackend = .none
        }

        let dischargeBackend: ChargingDischargeBackend
        if client.isWritableKey("CHIE", minSize: 1) {
            dischargeBackend = .chie
        } else if client.isWritableKey("CH0I", minSize: 1) {
            dischargeBackend = .ch0i
        } else {
            dischargeBackend = .none
        }

        let supportsCHWA = client.isWritableKey("CHWA", minSize: 1)
        let supportsACLC = client.isWritableKey("ACLC", minSize: 1)
        let nativeLimit = readNativeOSChargeLimit()

        let caps = ChargingHardwareCapabilities(
            inhibitBackend: inhibitBackend,
            dischargeBackend: dischargeBackend,
            supportsCHWA: supportsCHWA,
            supportsACLC: supportsACLC,
            nativeOSChargeLimit: nativeLimit
        )
        cachedCaps = caps
        return caps
    }

    func readCurrentState() -> ChargingHardwareState {
        guard client.ensureConnection() else {
            return ChargingHardwareState(paused: false, discharging: false, chwa: false, bclm: 0, aclc: 0)
        }
        let caps = cachedCaps ?? probeCapabilities()

        let paused: Bool
        switch caps.inhibitBackend {
        case .chte:
            paused = (client.readKeyBytes("CHTE")?.first ?? 0) != 0
        case .ch0b:
            paused = (client.readKeyBytes("CH0B")?.first ?? 0) != 0
        case .bclm:
            let val = Int(client.readKeyBytes("BCLM")?.first ?? 100)
            paused = val < 100
        case .none:
            paused = false
        }

        let discharging: Bool
        switch caps.dischargeBackend {
        case .chie:
            discharging = (client.readKeyBytes("CHIE")?.first ?? 0) == 0x08
        case .ch0i:
            discharging = (client.readKeyBytes("CH0I")?.first ?? 0) != 0
        case .none:
            discharging = false
        }

        let chwa = caps.supportsCHWA && ((client.readKeyBytes("CHWA")?.first ?? 0) != 0)
        let bclm = caps.inhibitBackend == .bclm ? Int(client.readKeyBytes("BCLM")?.first ?? 0) : 0
        let aclc = caps.supportsACLC ? Int(client.readKeyBytes("ACLC")?.first ?? 0) : 0

        return ChargingHardwareState(
            paused: paused,
            discharging: discharging,
            chwa: chwa,
            bclm: bclm,
            aclc: aclc
        )
    }

    func apply(
        inhibit: Bool,
        discharge: Bool,
        bclmLimit: Int,
        chwa: Bool,
        led: ChargingMagSafeLED
    ) -> ApplyResult {
        guard client.ensureConnection() else {
            return .writeFailed
        }
        let caps = cachedCaps ?? probeCapabilities()

        if inhibit && !caps.supportsChargeInhibit {
            return .missingInhibitKey
        }
        if discharge && !caps.supportsDischarge {
            return .missingDischargeKey
        }

        // 总是先关闭放电（CHIE=0x00/CH0I=0x00），避免在恢复供电前与其它键冲突或短暂断电。
        if !discharge, caps.supportsDischarge {
            guard writeDischarge(false, backend: caps.dischargeBackend) else {
                return .writeFailed
            }
        }

        if caps.supportsChargeInhibit {
            guard writeInhibit(inhibit, bclmLimit: bclmLimit, backend: caps.inhibitBackend) else {
                return .writeFailed
            }
        }

        if caps.supportsCHWA {
            if let info = client.readKeyInfo("CHWA"), info.size >= 1 {
                let targetByte: UInt8 = chwa ? 0x01 : 0x00
                if client.readKeyBytes("CHWA")?.first != targetByte {
                    guard client.writeWithRetry(key: "CHWA", size: info.size, bytes: [targetByte], maxAttempts: 5, delayMicros: 20_000) else {
                        return .writeFailed
                    }
                }
            }
        }

        if discharge {
            guard writeDischarge(true, backend: caps.dischargeBackend) else {
                return .writeFailed
            }
        }

        if caps.supportsACLC {
            if let info = client.readKeyInfo("ACLC"), info.size >= 1 {
                let targetByte = UInt8(led.rawValue)
                if client.readKeyBytes("ACLC")?.first != targetByte {
                    _ = client.writeKeyBytes("ACLC", size: info.size, bytes: [targetByte])
                }
            }
        }

        return .applied
    }

    func resetToSystemDefault() -> Bool {
        guard client.ensureConnection() else { return false }
        let caps = cachedCaps ?? probeCapabilities()
        var ok = true

        // 必须最先恢复适配器输入（清除 CHIE/CH0I）
        if caps.supportsDischarge {
            if !writeDischarge(false, backend: caps.dischargeBackend) {
                ok = false
            }
        }
        if caps.supportsChargeInhibit {
            if !writeInhibit(false, bclmLimit: 100, backend: caps.inhibitBackend) {
                ok = false
            }
        }
        if caps.supportsCHWA, let info = client.readKeyInfo("CHWA"), info.size >= 1 {
            if client.readKeyBytes("CHWA")?.first != 0 {
                if !client.writeWithRetry(key: "CHWA", size: info.size, bytes: [0x00], maxAttempts: 5, delayMicros: 20_000) {
                    ok = false
                }
            }
        }
        if caps.supportsACLC, let info = client.readKeyInfo("ACLC"), info.size >= 1 {
            if client.readKeyBytes("ACLC")?.first != 0 {
                _ = client.writeKeyBytes("ACLC", size: info.size, bytes: [0x00])
            }
        }
        return ok
    }

    private func writeInhibit(_ pause: Bool, bclmLimit: Int, backend: ChargingInhibitBackend) -> Bool {
        switch backend {
        case .chte:
            guard let info = client.readKeyInfo("CHTE"), info.size >= 4 else { return false }
            let target: [UInt8] = pause ? [0x01, 0x00, 0x00, 0x00] : [0x00, 0x00, 0x00, 0x00]
            if client.readKeyBytes("CHTE")?.prefix(4).elementsEqual(target) == true {
                return true
            }
            return client.writeWithRetry(key: "CHTE", size: info.size, bytes: target, maxAttempts: 6, delayMicros: 25_000)
        case .ch0b:
            guard let info = client.readKeyInfo("CH0B"), info.size >= 1 else { return false }
            let target: [UInt8] = [pause ? 0x02 : 0x00]
            var success = true
            if client.readKeyBytes("CH0B")?.first != target[0] {
                success = client.writeWithRetry(key: "CH0B", size: info.size, bytes: target, maxAttempts: 6, delayMicros: 25_000)
            }
            if client.isWritableKey("CH0C", minSize: 1),
               let infoC = client.readKeyInfo("CH0C"), infoC.size >= 1,
               client.readKeyBytes("CH0C")?.first != target[0] {
                if !client.writeWithRetry(key: "CH0C", size: infoC.size, bytes: target, maxAttempts: 6, delayMicros: 25_000) {
                    success = false
                }
            }
            return success
        case .bclm:
            guard let info = client.readKeyInfo("BCLM"), info.size >= 1 else { return false }
            let limitByte: UInt8 = pause || bclmLimit > 0
                ? UInt8(ChargingConfig.normalizedChargeLimit(bclmLimit == 0 ? 80 : bclmLimit))
                : 100
            if client.readKeyBytes("BCLM")?.first == limitByte {
                return true
            }
            return client.writeWithRetry(key: "BCLM", size: info.size, bytes: [limitByte], maxAttempts: 6, delayMicros: 25_000)
        case .none:
            return !pause
        }
    }

    private func writeDischarge(_ active: Bool, backend: ChargingDischargeBackend) -> Bool {
        switch backend {
        case .chie:
            guard let info = client.readKeyInfo("CHIE"), info.size >= 1 else { return false }
            let target: UInt8 = active ? 0x08 : 0x00
            if client.readKeyBytes("CHIE")?.first == target {
                return true
            }
            return client.writeWithRetry(key: "CHIE", size: info.size, bytes: [target], maxAttempts: 6, delayMicros: 25_000)
        case .ch0i:
            guard let info = client.readKeyInfo("CH0I"), info.size >= 1 else { return false }
            let target: UInt8 = active ? 0x01 : 0x00
            if client.readKeyBytes("CH0I")?.first == target {
                return true
            }
            return client.writeWithRetry(key: "CH0I", size: info.size, bytes: [target], maxAttempts: 6, delayMicros: 25_000)
        case .none:
            return !active
        }
    }

    private func readNativeOSChargeLimit() -> Int? {
        if let bytes = client.readKeyBytes("B0UC"), bytes.count >= 2 {
            let value = Int(UInt16(bytes[0]) | (UInt16(bytes[1]) << 8))
            if (ChargingConfig.minChargeLimit...100).contains(value) {
                return value
            }
        }
        if let bytes = client.readKeyBytes("CHLT"), let first = bytes.first {
            let value = Int(first)
            if (ChargingConfig.minChargeLimit...100).contains(value) {
                return value
            }
        }
        return nil
    }
}

/// 主线程电池与充电控制管理器：默认零提权仅在启用非默认充电模式时按需安装统一 SMC Helper 并守护策略状态。
@MainActor
final class ChargingManager: ObservableObject {
    static let shared = ChargingManager()
    static private(set) var isInstantiated = false

    @Published private(set) var battery: BatteryDetails?
    @Published private(set) var hasBattery = false
    @Published private(set) var capabilities = ChargingHardwareCapabilities() { didSet { syncStatusTrioChargingState() } }
    @Published private(set) var phase: ChargingPhase = .systemManaged { didSet { syncStatusTrioChargingState() } }
    @Published private(set) var isAuthorizing = false
    @Published private(set) var isApplying = false
    @Published private(set) var helperInstalled = false { didSet { syncStatusTrioChargingState() } }
    @Published private(set) var lastError: String?

    private let ioQueue = DispatchQueue(label: "com.prismkit.charging-control", qos: .userInitiated)
    private weak var configStore: ConfigStore?
    private var activeConfig = ChargingConfig() { didSet { syncStatusTrioChargingState() } }
    private var runtimeState = ChargingRuntimeState()
    private var lastAppliedAction: ChargingHardwareAction?
    private var didEngageDaemon = false
    private var hasProbedCapabilities = false
    private var settingsVisible = false
    private var isSleeping = false
    private var operationGeneration: UInt64 = 0

    private var batteryService: io_service_t = 0
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var lowPowerObserver: NSObjectProtocol?
    private var backupTimer: Timer?
    private var backupTimerInterval: TimeInterval = 0
    private var backupTimerUsesCommonMode = false

    nonisolated static func backupPollingCadence(settingsVisible: Bool) -> (interval: TimeInterval, tolerance: TimeInterval) {
        settingsVisible ? (5.0, 1.0) : (60.0, 15.0)
    }

    private init() {
        Self.isInstantiated = true
        helperInstalled = FanControlManager.isDaemonInstalledAndMatching()
        refreshBatterySnapshotOnly()
        capabilities = ChargingSMC.probeCapabilitiesReadOnly()
        hasProbedCapabilities = true
        updatePhaseOnly()
    }

    deinit {
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        if let lowPowerObserver {
            NotificationCenter.default.removeObserver(lowPowerObserver)
        }
        backupTimer?.invalidate()
        if batteryService != 0 {
            IOObjectRelease(batteryService)
        }
    }

    func setSettingsVisible(_ visible: Bool) {
        guard settingsVisible != visible else { return }
        settingsVisible = visible
        if visible {
            refreshNow()
        }
        updateMonitoringLifecycle()
    }

    func refreshNow() {
        helperInstalled = FanControlManager.isDaemonInstalledAndMatching()
        refreshBatterySnapshotOnly()
        if !hasProbedCapabilities || settingsVisible {
            let expectedGen = operationGeneration
            ioQueue.async { [weak self] in
                let probed = ChargingSMC.probeCapabilitiesReadOnly()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.operationGeneration == expectedGen else { return }
                    self.capabilities = probed
                    self.hasProbedCapabilities = true
                    self.evaluateAndApplyIfNeeded(triggerSideRefreshes: false)
                }
            }
        } else {
            evaluateAndApplyIfNeeded(triggerSideRefreshes: false)
        }
    }

    func applyConfig(_ config: ChargingConfig, configStore: ConfigStore) {
        self.configStore = configStore
        var normalized = config
        normalized.normalize()
        let oldConfig = activeConfig
        activeConfig = normalized

        if !hasProbedCapabilities {
            capabilities = ChargingSMC.probeCapabilitiesReadOnly()
            hasProbedCapabilities = true
        }
        helperInstalled = FanControlManager.isDaemonInstalledAndMatching()
        refreshBatterySnapshotOnly()
        updateMonitoringLifecycle()

        if normalized.mode == .system {
            runtimeState = ChargingRuntimeState()
            if oldConfig.mode != .system || didEngageDaemon {
                sendResetIfDaemonPresent()
            } else {
                lastAppliedAction = nil
                lastError = nil
            }
            updatePhaseOnly()
            return
        }

        guard hasBattery else {
            lastError = nil
            updatePhaseOnly()
            return
        }

        guard capabilities.canControlCharging else {
            lastError = L("当前机型未检测到可用的 SMC 充电控制键")
            updatePhaseOnly()
            return
        }

        if !helperInstalled {
            // 静默同步配置（如启动恢复或导入配置）不主动弹出管理员授权弹窗，等待用户点击授权/切换。
            lastError = L("需要授权硬件控制服务才能生效")
            updatePhaseOnly()
            return
        }

        if oldConfig.restoreOnQuit != normalized.restoreOnQuit {
            sendRestoreOnExitPreference(normalized.restoreOnQuit)
        }
        evaluateAndApplyIfNeeded(triggerSideRefreshes: oldConfig != normalized)
    }

    func selectMode(
        _ newMode: ChargingMode,
        configStore: ConfigStore,
        onNotice: ((String) -> Void)? = nil
    ) {
        guard !isAuthorizing else { return }
        self.configStore = configStore

        refreshBatterySnapshotOnly()
        if !hasProbedCapabilities {
            capabilities = ChargingSMC.probeCapabilitiesReadOnly()
            hasProbedCapabilities = true
        }

        if newMode == .system {
            var next = configStore.config.charging
            next.mode = .system
            next.normalize()
            configStore.config.charging = next
            activeConfig = next
            runtimeState = ChargingRuntimeState()
            lastError = nil
            updateMonitoringLifecycle()
            sendResetIfDaemonPresent()
            updatePhaseOnly()
            onNotice?(L("已切回系统默认充电"))
            triggerExternalStatusRefresh()
            return
        }

        guard hasBattery else {
            onNotice?(L("当前设备未检测到内置电池"))
            return
        }

        guard capabilities.canControlCharging else {
            onNotice?(L("当前机型未检测到可用的 SMC 充电控制键"))
            return
        }

        if newMode == .topUp,
           let battery,
           !battery.externalConnected {
            onNotice?(L("请先连接电源适配器后再开启临时充满"))
            return
        }

        let previousConfig = configStore.config.charging
        var targetConfig = previousConfig
        if newMode == .topUp && previousConfig.mode != .topUp {
            targetConfig.previousNonTopUpMode = ChargingConfig.normalizedPreviousMode(previousConfig.mode)
        }
        targetConfig.mode = newMode
        targetConfig.normalize()

        let alreadyReady = FanControlManager.isDaemonInstalledAndMatching()
            && FileManager.default.fileExists(atPath: FanControlDaemon.socketPath)

        if alreadyReady {
            helperInstalled = true
            lastError = nil
            configStore.config.charging = targetConfig
            activeConfig = targetConfig
            updateMonitoringLifecycle()
            sendRestoreOnExitPreference(targetConfig.restoreOnQuit)
            evaluateAndApplyIfNeeded(triggerSideRefreshes: true)
            onNotice?(modeAppliedNotice(for: targetConfig))
            return
        }

        let executablePath = FanControlManager.currentExecutablePath()
        guard !executablePath.isEmpty else {
            Log.battery.error("charging-control missing executable path")
            onNotice?(L("硬件控制服务安装失败，请重试"))
            return
        }

        operationGeneration &+= 1
        let gen = operationGeneration
        isAuthorizing = true
        let prompt = L("PrismKit 需要一次性安装硬件控制服务（用于风扇调速与充电管理），安装后无需重复输入密码。")

        ioQueue.async { [weak self] in
            let setupResult = FanControlManager.installAndBootstrapDaemon(executablePath: executablePath, prompt: prompt)
            let daemonCaps: ChargingHardwareCapabilities? = setupResult == .ready
                ? ChargingControlCommand.parseCapsReply(Self.sendChargingCommand(.caps, timeoutSeconds: 4))
                : nil

            DispatchQueue.main.async { [weak self] in
                guard let self, self.operationGeneration == gen else { return }
                self.isAuthorizing = false
                switch setupResult {
                case .ready:
                    self.helperInstalled = true
                    self.lastError = nil
                    if let daemonCaps {
                        self.capabilities = daemonCaps
                        self.hasProbedCapabilities = true
                    }
                    self.configStore?.config.charging = targetConfig
                    self.activeConfig = targetConfig
                    self.updateMonitoringLifecycle()
                    self.sendRestoreOnExitPreference(targetConfig.restoreOnQuit)
                    self.evaluateAndApplyIfNeeded(triggerSideRefreshes: true)
                    onNotice?(self.modeAppliedNotice(for: targetConfig))
                case .cancelled:
                    self.helperInstalled = FanControlManager.isDaemonInstalledAndMatching()
                    onNotice?(L("已取消硬件控制授权"))
                case .installFailed:
                    self.helperInstalled = FanControlManager.isDaemonInstalledAndMatching()
                    onNotice?(L("硬件控制服务安装失败，请重试"))
                }
            }
        }
    }

    func authorizeHelperIfNeeded(
        configStore: ConfigStore,
        onNotice: ((String) -> Void)? = nil
    ) {
        let modeToApply = configStore.config.charging.mode == .system ? .limit : configStore.config.charging.mode
        selectMode(modeToApply, configStore: configStore, onNotice: onNotice)
    }

    func uninstallHelper(
        configStore: ConfigStore,
        onNotice: @escaping (String) -> Void
    ) {
        guard !isAuthorizing else { return }
        self.configStore = configStore

        operationGeneration &+= 1
        let gen = operationGeneration
        isAuthorizing = true
        let prompt = L("PrismKit 需要管理员权限以卸载系统硬件控制服务并恢复默认设置。")

        ioQueue.async { [weak self] in
            if FileManager.default.fileExists(atPath: FanControlDaemon.socketPath) {
                _ = Self.sendChargingCommand(.reset, timeoutSeconds: 2)
                _ = FanControlManager.sendRawCommand(FanControlCommand.quit.wireLine, timeoutSeconds: 2)
            }
            let result = FanControlManager.uninstallDaemon(prompt: prompt)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operationGeneration == gen else { return }
                self.isAuthorizing = false
                switch result {
                case .ready:
                    self.helperInstalled = false
                    self.didEngageDaemon = false
                    self.lastAppliedAction = nil
                    self.runtimeState = ChargingRuntimeState()
                    self.lastError = nil
                    if let store = self.configStore, store.config.charging.mode != .system {
                        store.config.charging.mode = .system
                    }
                    self.activeConfig = self.configStore?.config.charging ?? ChargingConfig()
                    self.updateMonitoringLifecycle()
                    self.updatePhaseOnly()
                    if FanControlManager.isInstantiated {
                        FanControlManager.shared.resetLocalStateAfterUninstall()
                    }
                    onNotice(L("已卸载硬件控制服务并恢复系统默认"))
                    self.triggerExternalStatusRefresh()
                case .cancelled:
                    self.helperInstalled = FanControlManager.isDaemonInstalledAndMatching()
                    onNotice(L("已取消卸载硬件控制服务"))
                case .installFailed:
                    self.helperInstalled = FanControlManager.isDaemonInstalledAndMatching()
                    onNotice(L("卸载硬件控制服务失败，请重试"))
                }
            }
        }
    }

    func handleWillSleep() {
        isSleeping = true
        updateMonitoringLifecycle()
        guard activeConfig.mode != .system,
              didEngageDaemon || helperInstalled,
              let sleepAction = ChargingPolicyEngine.sleepAction(
                config: activeConfig,
                runtime: runtimeState,
                caps: capabilities
              ) else {
            return
        }
        lastAppliedAction = sleepAction
        if case .resetToSystem = sleepAction {
            runtimeState = ChargingRuntimeState()
        } else if case .apply(_, let discharge, _, _, _) = sleepAction, !discharge {
            runtimeState.wasDischarging = false
        }
        let command: ChargingControlCommand = switch sleepAction {
        case .resetToSystem:
            .reset
        case .apply(let inhibit, let discharge, let bclmLimit, let chwa, let led):
            .apply(inhibit: inhibit, discharge: discharge, bclmLimit: bclmLimit, chwa: chwa, led: led)
        }
        // 同步发送休眠动作，确保系统真正进入休眠前 CHIE 放电或重置已写入 SMC。
        _ = Self.sendChargingCommand(command, timeoutSeconds: 2)
    }

    func handleDidWake() {
        isSleeping = false
        updateMonitoringLifecycle()
        guard activeConfig.mode != .system || settingsVisible else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.isSleeping else { return }
            self.lastAppliedAction = nil
            self.refreshBatteryAndEvaluate()
        }
    }

    func shutdown() {
        backupTimer?.invalidate()
        backupTimer = nil
        backupTimerInterval = 0
        backupTimerUsesCommonMode = false
        removePowerObservers()
        let shouldReset = activeConfig.restoreOnQuit && (didEngageDaemon || activeConfig.mode != .system)
        operationGeneration &+= 1
        didEngageDaemon = false
        lastAppliedAction = nil
        runtimeState = ChargingRuntimeState()
        guard shouldReset,
              FileManager.default.fileExists(atPath: FanControlDaemon.socketPath) else {
            return
        }
        _ = Self.sendChargingCommand(.reset, timeoutSeconds: 2)
    }

    // MARK: - Private Evaluation & Lifecycle

    private func refreshBatterySnapshotOnly() {
        let next = ChargingSMC.readBatteryDetailsReadOnly(cachedService: &batteryService)
        if next != battery {
            battery = next
            hasBattery = (next != nil)
        }
    }

    private func refreshBatteryAndEvaluate() {
        refreshBatterySnapshotOnly()
        evaluateAndApplyIfNeeded(triggerSideRefreshes: false)
    }

    private func updatePhaseOnly() {
        let decision = ChargingPolicyEngine.evaluate(
            config: activeConfig,
            runtime: runtimeState,
            battery: battery,
            caps: capabilities
        )
        phase = decision.phase
    }

    private func evaluateAndApplyIfNeeded(triggerSideRefreshes: Bool) {
        let decision = ChargingPolicyEngine.evaluate(
            config: activeConfig,
            runtime: runtimeState,
            battery: battery,
            caps: capabilities
        )
        runtimeState = decision.nextRuntime
        phase = decision.phase

        if decision.autoExitTopUp, let configStore, configStore.config.charging.mode == .topUp {
            let fallbackMode = ChargingConfig.normalizedPreviousMode(configStore.config.charging.previousNonTopUpMode)
            var next = configStore.config.charging
            next.mode = fallbackMode
            next.normalize()
            configStore.config.charging = next
            activeConfig = next
            let reEvaluated = ChargingPolicyEngine.evaluate(
                config: next,
                runtime: runtimeState,
                battery: battery,
                caps: capabilities
            )
            runtimeState = reEvaluated.nextRuntime
            phase = reEvaluated.phase
            dispatchHardwareActionIfNeeded(reEvaluated.action, force: true, triggerSideRefreshes: true)
            updateMonitoringLifecycle()
            return
        }

        if activeConfig.mode != .system && (!helperInstalled || !capabilities.canControlCharging) {
            return
        }

        dispatchHardwareActionIfNeeded(decision.action, force: false, triggerSideRefreshes: triggerSideRefreshes)
    }

    private func dispatchHardwareActionIfNeeded(
        _ action: ChargingHardwareAction,
        force: Bool,
        triggerSideRefreshes: Bool
    ) {
        guard !isSleeping else { return }
        if !force, lastAppliedAction == action {
            return
        }
        if case .resetToSystem = action, !didEngageDaemon, lastAppliedAction == nil {
            return
        }

        guard FanControlManager.isDaemonInstalledAndMatching(),
              FileManager.default.fileExists(atPath: FanControlDaemon.socketPath) else {
            if activeConfig.mode != .system {
                helperInstalled = false
                lastError = L("需要授权硬件控制服务才能生效")
            }
            return
        }

        lastAppliedAction = action
        let command: ChargingControlCommand = switch action {
        case .resetToSystem:
            .reset
        case .apply(let inhibit, let discharge, let bclmLimit, let chwa, let led):
            .apply(inhibit: inhibit, discharge: discharge, bclmLimit: bclmLimit, chwa: chwa, led: led)
        }

        let expectedGen = operationGeneration
        isApplying = true
        ioQueue.async { [weak self] in
            let reply = Self.sendChargingCommand(command, timeoutSeconds: 5)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operationGeneration == expectedGen else { return }
                self.isApplying = false
                if reply == "OK" {
                    self.lastError = nil
                    self.didEngageDaemon = (action != .resetToSystem)
                    if triggerSideRefreshes {
                        self.triggerExternalStatusRefresh()
                    }
                } else {
                    self.lastAppliedAction = nil
                    self.lastError = Self.localizedError(for: reply)
                    Log.battery.error("charging-control apply failed, reply=\(reply ?? "nil", privacy: .public)")
                }
            }
        }
    }

    private func sendResetIfDaemonPresent() {
        lastAppliedAction = nil
        guard didEngageDaemon || (FanControlManager.isDaemonInstalledAndMatching()
                                  && FileManager.default.fileExists(atPath: FanControlDaemon.socketPath)) else {
            didEngageDaemon = false
            lastError = nil
            return
        }
        let expectedGen = operationGeneration
        ioQueue.async { [weak self] in
            let reply = Self.sendChargingCommand(.reset, timeoutSeconds: 4)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operationGeneration == expectedGen else { return }
                if reply == "OK" {
                    self.didEngageDaemon = false
                    self.lastError = nil
                    self.triggerExternalStatusRefresh()
                }
            }
        }
    }

    private func sendRestoreOnExitPreference(_ restore: Bool) {
        guard FanControlManager.isDaemonInstalledAndMatching(),
              FileManager.default.fileExists(atPath: FanControlDaemon.socketPath) else {
            return
        }
        ioQueue.async {
            _ = Self.sendChargingCommand(.setRestoreOnExit(restore), timeoutSeconds: 3)
        }
    }

    private func updateMonitoringLifecycle() {
        let shouldMonitor = !isSleeping && (activeConfig.mode != .system || settingsVisible)
        if shouldMonitor {
            installPowerObserversIfNeeded()
            let cadence = Self.backupPollingCadence(settingsVisible: settingsVisible)
            let useCommonMode = settingsVisible
            if backupTimer == nil || backupTimerInterval != cadence.interval || backupTimerUsesCommonMode != useCommonMode {
                backupTimer?.invalidate()
                backupTimerInterval = cadence.interval
                backupTimerUsesCommonMode = useCommonMode
                let timer = Timer(timeInterval: cadence.interval, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.refreshBatteryAndEvaluate()
                    }
                }
                timer.tolerance = cadence.tolerance
                RunLoop.main.add(timer, forMode: useCommonMode ? .common : .default)
                backupTimer = timer
            }
        } else {
            removePowerObservers()
            backupTimer?.invalidate()
            backupTimer = nil
            backupTimerInterval = 0
            backupTimerUsesCommonMode = false
        }
    }

    private func installPowerObserversIfNeeded() {
        if powerSourceRunLoopSource == nil {
            let opaqueSelf = Unmanaged.passUnretained(self).toOpaque()
            if let source = IOPSNotificationCreateRunLoopSource({ context in
                guard let context else { return }
                let manager = Unmanaged<ChargingManager>.fromOpaque(context).takeUnretainedValue()
                Task { @MainActor in
                    manager.refreshBatteryAndEvaluate()
                }
            }, opaqueSelf)?.takeRetainedValue() {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                powerSourceRunLoopSource = source
            }
        }

        if lowPowerObserver == nil {
            lowPowerObserver = NotificationCenter.default.addObserver(
                forName: NSNotification.Name.NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshBatteryAndEvaluate()
                }
            }
        }
    }

    private func removePowerObservers() {
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            powerSourceRunLoopSource = nil
        }
        if let lowPowerObserver {
            NotificationCenter.default.removeObserver(lowPowerObserver)
            self.lowPowerObserver = nil
        }
    }

    var statusTrioVisualState: StatusTrioChargingVisualState {
        StatusTrioChargingVisualState.from(
            config: activeConfig,
            phase: phase,
            helperReady: helperInstalled && capabilities.canControlCharging
        )
    }

    private func syncStatusTrioChargingState() {
        if StatusTrioService.isInstantiated {
            StatusTrioService.shared.updateChargingState(statusTrioVisualState)
        }
    }

    private func triggerExternalStatusRefresh() {
        PerformanceMonitor.shared.refreshAfterChargingChange()
        if StatusTrioService.isInstantiated {
            StatusTrioService.shared.refreshBatteryAfterChargingChange()
        }
    }

    private func modeAppliedNotice(for config: ChargingConfig) -> String {
        switch config.mode {
        case .system:
            return L("已切回系统默认充电")
        case .limit:
            return L("已设为上限养护（%ld%%）", config.chargeLimit)
        case .sailing:
            return L("已设为航行模式（%ld%%–%ld%%）", config.sailingLowerLimit, config.chargeLimit)
        case .topUp:
            return L("已开启临时充满至 100%")
        }
    }

    private nonisolated static func localizedError(for reply: String?) -> String {
        switch reply {
        case "ERR NO_INHIBIT_KEY":
            return L("当前机型未检测到可用的限充 SMC 键")
        case "ERR NO_DISCHARGE_KEY":
            return L("当前机型不支持强制放电（缺少 CHIE/CH0I 键）")
        default:
            return L("充电模式应用失败，请稍后重试")
        }
    }

    /// 自动兼容旧版已驻留守护进程：若对方返回 `ERR INVALID`，先请求其退出再由 launchd 拉起新版二进制并重试一次。
    private nonisolated static func sendChargingCommand(
        _ command: ChargingControlCommand,
        timeoutSeconds: Int
    ) -> String? {
        let firstReply = FanControlManager.sendRawCommand(command.wireLine, timeoutSeconds: timeoutSeconds)
        if firstReply == "ERR INVALID" {
            _ = FanControlManager.sendRawCommand(FanControlCommand.quit.wireLine, timeoutSeconds: 2)
            usleep(150_000)
            return FanControlManager.sendRawCommand(command.wireLine, timeoutSeconds: timeoutSeconds)
        }
        return firstReply
    }
}
