// SPDX-License-Identifier: MIT

import SwiftUI

struct BatteryChargingSettingsView: View {
    @Binding var config: ChargingConfig
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var manager: ChargingManager
    var windowVisible = true

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        SettingsScrollPage(
            tab: .battery,
            subtitle: L("保护电池健康：支持自定义充电上限、航行区间、临时充满与高温保护"),
            heroAnchor: .chargingMode
        ) {
            if manager.isAuthorizing {
                SettingsStatusPill(
                    text: L("正在授权…"),
                    symbol: "lock.open",
                    tint: .blue
                )
            } else {
                let tint = ChargingQuickControlStrip.toneColor(manager.phase.tone)
                SettingsStatusPill(
                    text: manager.phase.compactStatusText,
                    dotColor: manager.phase.tone == .neutral ? .secondary.opacity(0.6) : tint,
                    tint: tint
                )
            }
        } content: {
            if !manager.hasBattery {
                SettingsBanner(
                    tone: .info,
                    symbol: "battery.0",
                    title: L("未检测到内置电池"),
                    detail: L("当前设备为无内置电池机型（如 Mac mini / Mac Studio），充电调节仅适用于配备电池的 Mac 笔记本电脑。")
                )
            } else {
                if !manager.capabilities.canControlCharging {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("未检测到可用的 SMC 充电控制键"),
                        detail: manager.capabilities.backendSummary
                    )
                } else {
                    if manager.capabilities.usesAdapterCutoffFallback {
                        SettingsBanner(
                            tone: .info,
                            symbol: "info.circle.fill",
                            title: L("当前系统采用适配器断电兼容模式"),
                            detail: L("当前 macOS 已锁定直接限充键（CHTE/CH0B），PrismKit 会在系统尝试超过上限继续充电时通过 CHIE 暂时断开适配器并保留 5% 回落滞回；系统原生已暂停充电时不会额外放电。")
                        )
                    }

                    if let nativeLimit = manager.capabilities.nativeOSChargeLimit, nativeLimit < 100 {
                        SettingsBanner(
                            tone: .info,
                            symbol: "gearshape.2",
                            title: L("系统原生已开启 %ld%% 充电上限", nativeLimit),
                            detail: L("若希望由 PrismKit 控制更低上限或航行区间，可在“系统设置 › 电池”关闭原生上限；若系统已将电量稳定维持在目标值附近，PrismKit 会优先保持电源直供。"),
                            primaryTitle: L("电池设置…"),
                            primaryAction: {
                                StatusTrioBatteryController.openBatterySystemSettings()
                            }
                        )
                    }

                    if let err = manager.lastError, !err.isEmpty {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "lock.shield",
                            title: err,
                            primaryTitle: manager.helperInstalled ? nil : L("授权并启用"),
                            primaryAction: manager.helperInstalled ? nil : {
                                manager.authorizeHelperIfNeeded(configStore: configStore)
                            }
                        )
                    }
                }
            }

            if let battery = manager.battery {
                batteryOverviewCard(battery)
            }

            SettingsCard(
                title: L("充电模式"),
                footer: modeFooter
            ) {
                SettingsRow(
                    symbol: config.mode.symbol,
                    symbolColor: modeColor(config.mode),
                    title: L("当前充电模式"),
                    subtitle: modeSubtitle(config.mode)
                ) {
                    SettingsSegmentedControl(
                        items: ChargingMode.allCases,
                        selection: Binding(
                            get: { config.mode },
                            set: { newMode in
                                manager.selectMode(newMode, configStore: configStore)
                            }
                        ),
                        title: \.title,
                        equalWidth: false
                    )
                    .disabled(manager.isAuthorizing)
                }
                .settingsAnchor(.chargingMode)

                if config.mode == .limit || config.mode == .sailing {
                    SettingsCardDivider()

                    SettingsRow(
                        symbol: "slider.horizontal.3",
                        title: L("常用上限预设"),
                        subtitle: L("长期插电建议 70%–80%，短途外出可切至 90% 或临时充满")
                    ) {
                        HStack(spacing: 6) {
                            ForEach(ChargingConfig.presetLimits, id: \.self) { limit in
                                let selected = config.chargeLimit == limit
                                Button {
                                    applyChargeLimit(limit)
                                } label: {
                                    Text("\(limit)%")
                                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(selected ? .white : .primary)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(
                                            Capsule().fill(
                                                selected
                                                    ? Color.accentColor
                                                    : SettingsPalette(colorScheme).subSurfaceFill
                                            )
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    SettingsCardDivider()

                    SettingsSliderRow(
                        title: L("充电上限"),
                        valueText: "\(config.chargeLimit)%",
                        value: Binding(
                            get: { Double(config.chargeLimit) },
                            set: { applyChargeLimit(Int($0.rounded())) }
                        ),
                        in: Double(ChargingConfig.minChargeLimit)...Double(ChargingConfig.maxChargeLimit),
                        step: 1,
                        minLabel: "\(ChargingConfig.minChargeLimit)%",
                        maxLabel: "\(ChargingConfig.maxChargeLimit)%"
                    ) {
                        Text(config.mode == .sailing
                             ? L("充至该上限后停止充电并转入自然回落区间")
                             : L("电量达到该上限后暂停充电，改由电源适配器直接供电"))
                    }
                    .settingsAnchor(.chargingLimit)
                }

                if config.mode == .sailing {
                    SettingsCardDivider()

                    let maxLower = max(ChargingConfig.minSailingLowerLimit, config.chargeLimit - ChargingConfig.minSailingGap)
                    SettingsSliderRow(
                        title: L("航行补电下限"),
                        valueText: "\(config.sailingLowerLimit)%",
                        value: Binding(
                            get: { Double(min(maxLower, config.sailingLowerLimit)) },
                            set: {
                                config.sailingLowerLimit = ChargingConfig.normalizedSailingLowerLimit(
                                    Int($0.rounded()),
                                    upperLimit: config.chargeLimit
                                )
                            }
                        ),
                        in: Double(ChargingConfig.minSailingLowerLimit)...Double(maxLower),
                        step: 1,
                        minLabel: "\(ChargingConfig.minSailingLowerLimit)%",
                        maxLabel: "\(maxLower)%"
                    ) {
                        Text(L("自然耗电回落到该比例前不再充电，减少在 %ld%% 附近反复微循环", config.chargeLimit))
                    }
                    .settingsAnchor(.chargingSailing)
                }

                if config.mode == .topUp {
                    SettingsCardDivider()

                    SettingsRow(
                        symbol: "battery.100percent.bolt",
                        symbolColor: .orange,
                        title: L("临时充满中"),
                        subtitle: L("充满至 100% 或拔掉电源后，将自动恢复为“%@”", config.previousNonTopUpMode.title)
                    ) {
                        Button(L("立即恢复原模式")) {
                            manager.selectMode(config.previousNonTopUpMode, configStore: configStore)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                if config.mode == .limit || config.mode == .sailing {
                    SettingsCardDivider()

                    SettingsToggleRow(
                        symbol: "arrow.down.circle",
                        symbolColor: config.dischargeAboveLimit ? .orange : .secondary,
                        title: L("高于上限时自动放电"),
                        subtitle: manager.capabilities.supportsDischarge
                            ? L("接通电源且电量高于上限时，暂时断开适配器放电至上限后自动恢复直供（低于 20% 强制禁放）")
                            : L("当前机型未检测到可用的放电控制键（CHIE/CH0I）"),
                        isOn: $config.dischargeAboveLimit
                    )
                    .disabled(!manager.capabilities.supportsDischarge)
                    .settingsAnchor(.chargingDischarge)
                }
            }
            .disabled(!manager.hasBattery)

            SettingsCard(
                title: L("安全保护与联动"),
                footer: L("电池温度达到阈值时立即暂停充电并在降温 2°C 后恢复；高温状态下始终禁止主动放电。")
            ) {
                SettingsToggleRow(
                    symbol: "thermometer.sun.fill",
                    symbolColor: config.heatProtectionEnabled ? .orange : .secondary,
                    title: L("高温自动暂停充电"),
                    subtitle: L("电池温度过高时暂停充电，保护电芯寿命"),
                    isOn: $config.heatProtectionEnabled
                )
                .settingsAnchor(.chargingHeatProtection)

                if config.heatProtectionEnabled {
                    SettingsCardDivider()

                    SettingsPickerRow(
                        symbol: "flame",
                        title: L("高温暂停阈值"),
                        subtitle: L("达到该温度时暂停充电，降温 2°C 后自动恢复"),
                        selection: $config.heatProtectionCelsius
                    ) {
                        if !ChargingConfig.heatThresholdChoices.contains(config.heatProtectionCelsius) {
                            Text("\(config.heatProtectionCelsius)°C").tag(config.heatProtectionCelsius)
                        }
                        ForEach(ChargingConfig.heatThresholdChoices, id: \.self) { celsius in
                            Text("\(celsius)°C").tag(celsius)
                        }
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "moon.zzz.fill",
                    title: L("休眠时充电策略"),
                    subtitle: config.sleepPolicy == .keepLimit
                        ? L("合盖或休眠前保持硬件限充并强制关闭放电，防止过夜掉电")
                        : L("进入系统休眠时交还 macOS 管理，唤醒后自动恢复当前模式")
                ) {
                    SettingsSegmentedControl(
                        items: ChargingSleepPolicy.allCases,
                        selection: $config.sleepPolicy,
                        title: \.title,
                        equalWidth: false
                    )
                }
                .settingsAnchor(.chargingSleepPolicy)

                if manager.capabilities.supportsACLC {
                    SettingsCardDivider()

                    SettingsToggleRow(
                        symbol: "lightbulb.led.fill",
                        title: L("同步 MagSafe 指示灯颜色"),
                        subtitle: L("限充保持或满电直供时亮绿灯，充电中亮琥珀色灯"),
                        isOn: $config.syncMagSafeLED
                    )
                }

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "power",
                    title: L("退出 PrismKit 时恢复系统默认充电"),
                    subtitle: L("关闭或升级退出应用时自动解除限充，避免退出后设备无法充满电"),
                    isOn: $config.restoreOnQuit
                )
            }
            .disabled(!manager.hasBattery)

            SettingsCard(
                title: L("硬件控制服务"),
                footer: L("「系统默认」模式下不申请任何管理员权限；仅在首次开启限充模式或手动风扇调速时一次性安装共享的硬件控制服务。")
            ) {
                SettingsRow(
                    symbol: "checkmark.shield.fill",
                    symbolColor: manager.helperInstalled ? .green : .secondary,
                    title: L("统一 SMC 硬件控制服务"),
                    subtitle: manager.capabilities.backendSummary
                ) {
                    HStack(spacing: 8) {
                        SettingsStatusPill(
                            text: manager.helperInstalled ? L("已安装") : L("按需安装"),
                            dotColor: manager.helperInstalled ? .green : .secondary.opacity(0.5),
                            tint: manager.helperInstalled ? .green : .secondary
                        )

                        if manager.helperInstalled {
                            Button(L("卸载并恢复默认")) {
                                manager.uninstallHelper(configStore: configStore) { _ in }
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                            .disabled(manager.isAuthorizing)
                        }
                    }
                }
                .settingsAnchor(.chargingHelper)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "battery.100percent",
                    title: L("系统电池设置"),
                    subtitle: L("在 macOS 系统设置中管理电池健康度、优化充电与低电量模式")
                ) {
                    Button(L("打开系统电池设置…")) {
                        StatusTrioBatteryController.openBatterySystemSettings()
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
        }
        .onAppear { manager.setSettingsVisible(windowVisible) }
        .onChange(of: windowVisible) { _, visible in manager.setSettingsVisible(visible) }
        .onDisappear { manager.setSettingsVisible(false) }
    }

    private func batteryOverviewCard(_ battery: BatteryDetails) -> some View {
        let palette = SettingsPalette(colorScheme)
        let toneColor = ChargingQuickControlStrip.toneColor(manager.phase.tone)
        let barTint: Color = if battery.isCharging {
            .green
        } else if battery.isLowPowerMode {
            .yellow
        } else if battery.percent <= 20 {
            .red
        } else if config.mode != .system {
            toneColor == .secondary ? .accentColor : toneColor
        } else {
            .accentColor
        }

        return SettingsCard(title: L("电池实时状态")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: battery.isCharging ? "battery.100percent.bolt" : "battery.100percent")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(barTint)
                    Text(manager.phase.statusText)
                        .font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 8)
                    Text("\(battery.percent)%")
                        .font(.system(size: 18, weight: .semibold))
                        .monospacedDigit()
                }

                GeometryReader { geo in
                    let fraction = CGFloat(min(100, max(0, battery.percent))) / 100.0
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(palette.subSurfaceFill)
                        if fraction > 0 {
                            Capsule()
                                .fill(barTint)
                                .frame(width: max(8, geo.size.width * fraction))
                        }
                    }
                }
                .frame(height: 7)

                HStack(spacing: 6) {
                    Text(StatusTrioBatteryController.statusSummary(for: battery))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    if let watts = battery.powerWatts, abs(watts) >= 0.2 {
                        SettingsStatusPill(text: String(format: "%+.1f W", watts))
                    } else if let input = battery.inputPowerWatts, input >= 0.2 {
                        SettingsStatusPill(text: L("输入 %@ W", String(format: "%.1f", input)))
                    }
                    if let temp = battery.temperatureCelsius {
                        SettingsStatusPill(
                            text: String(format: "%.1f°C", temp),
                            tint: temp >= Double(config.heatProtectionCelsius) ? .orange : .secondary
                        )
                    }
                    if let health = battery.healthPercent {
                        SettingsStatusPill(text: L("健康度 %ld%%", Int(health.rounded())))
                    }
                    if let cycles = battery.cycleCount {
                        SettingsStatusPill(text: L("%ld 次循环", cycles))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    private var modeFooter: String {
        switch config.mode {
        case .system:
            return L("当前由 macOS 原生管理充电策略；切换到任意养护模式后才会按需接管充电控制。")
        case .limit:
            return L("当电量达到上限后停止充电，转由电源适配器直供，回落约 2%–5% 后再自动补充。")
        case .sailing:
            return L("电量充至上限后停止充电，仅在自然掉电低于下限时重新开始补电，适合长期桌面插电使用。")
        case .topUp:
            return L("外出前一键充满至 100%，充满或拔掉电源后自动恢复此前使用的养护模式。")
        }
    }

    private func modeSubtitle(_ mode: ChargingMode) -> String {
        switch mode {
        case .system: L("完全交还 macOS 系统默认管理，零后台干预")
        case .limit: L("自定义充电上限 %ld%%，满后由电源直供", config.chargeLimit)
        case .sailing: L("在 %ld%%–%ld%% 区间内循环，避免高频微充", config.sailingLowerLimit, config.chargeLimit)
        case .topUp: L("临时放行充电至 100%，完成后自动回退")
        }
    }

    private func modeColor(_ mode: ChargingMode) -> Color {
        switch mode {
        case .system: .secondary
        case .limit: .green
        case .sailing: .teal
        case .topUp: .orange
        }
    }

    private func applyChargeLimit(_ raw: Int) {
        let clamped = ChargingConfig.normalizedChargeLimit(raw)
        config.chargeLimit = clamped
        config.sailingLowerLimit = ChargingConfig.normalizedSailingLowerLimit(
            config.sailingLowerLimit,
            upperLimit: clamped
        )
    }
}
