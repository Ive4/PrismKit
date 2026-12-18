// SPDX-License-Identifier: MIT

import SwiftUI

struct ChargingQuickControlStrip: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var manager: ChargingManager
    let isDark: Bool
    var compactSpacing = false
    let onNotice: (String) -> Void
    let onOpenChargingSettings: () -> Void

    private var config: ChargingConfig {
        configStore.config.charging
    }

    private var primaryText: Color {
        isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.88)
    }

    private var secondaryText: Color {
        isDark ? Color.white.opacity(0.72) : Color.black.opacity(0.58)
    }

    private var trackFill: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }

    private var trackBorder: Color {
        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
    }

    private var selectedPillFill: Color {
        isDark ? Color.white.opacity(0.20) : Color.white.opacity(0.92)
    }

    private var selectedPillBorder: Color {
        isDark ? Color.white.opacity(0.24) : Color.black.opacity(0.09)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compactSpacing ? 6 : 7) {
            HStack(spacing: 6) {
                Text(L("充电模式"))
                    .font(.system(size: compactSpacing ? 10.5 : 11, weight: .semibold))
                    .foregroundStyle(secondaryText)

                if manager.isAuthorizing {
                    HStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(L("授权中…"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(secondaryText)
                    }
                } else if config.mode != .system {
                    let toneColor = Self.toneColor(manager.phase.tone)
                    Text(manager.phase.compactStatusText)
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(toneColor)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(toneColor.opacity(isDark ? 0.20 : 0.13), in: Capsule())
                }

                Spacer(minLength: 4)

                Button {
                    onOpenChargingSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(secondaryText)
                        .frame(width: 20, height: 20)
                        .background(trackFill, in: Circle())
                }
                .buttonStyle(.plain)
                .help(L("打开电池与充电设置"))
                .accessibilityLabel(L("打开电池与充电设置"))
            }

            HStack(spacing: 3) {
                ForEach(ChargingMode.allCases) { mode in
                    let selected = config.mode == mode
                    let tint = modeAccent(mode)
                    Button {
                        manager.selectMode(mode, configStore: configStore, onNotice: onNotice)
                    } label: {
                        Text(modeLabel(for: mode))
                            .font(.system(size: compactSpacing ? 10 : 10.5, weight: selected ? .semibold : .medium))
                            .monospacedDigit()
                            .foregroundStyle(selected ? (mode == .system ? primaryText : tint) : secondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 4)
                            .padding(.vertical, compactSpacing ? 4 : 4.5)
                            .background {
                                if selected {
                                    Capsule()
                                        .fill(selectedPillFill)
                                        .overlay(
                                            Capsule().strokeBorder(selectedPillBorder, lineWidth: 0.6)
                                        )
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(manager.isAuthorizing)
                }
            }
            .padding(2.5)
            .background(Capsule().fill(trackFill))
            .overlay(Capsule().strokeBorder(trackBorder, lineWidth: 0.6))
        }
    }

    private func modeLabel(for mode: ChargingMode) -> String {
        switch mode {
        case .limit:
            return config.chargeLimit < 100
                ? L("养护 %ld%%", config.chargeLimit)
                : mode.compactTitle
        case .system, .sailing, .topUp:
            return mode.compactTitle
        }
    }

    private func modeAccent(_ mode: ChargingMode) -> Color {
        switch mode {
        case .system: primaryText
        case .limit: .green
        case .sailing: .teal
        case .topUp: .orange
        }
    }

    static func toneColor(_ tone: ChargingPhaseTone) -> Color {
        switch tone {
        case .neutral: .secondary
        case .active: .green
        case .holding: .teal
        case .discharging: .orange
        case .warning: .red
        }
    }
}
