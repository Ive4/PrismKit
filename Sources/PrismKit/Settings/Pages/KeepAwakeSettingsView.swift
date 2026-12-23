// SPDX-License-Identifier: MIT

import SwiftUI

struct KeepAwakeSettingsView: View {
    @Binding var config: SystemEnhancementsConfig
    @ObservedObject var keepAwake: KeepAwakeManager

    var body: some View {
        SettingsScrollPage(
            tab: .keepAwake,
            subtitle: L("定时或按应用阻止系统息屏休眠，防止演示、下载或编译中断")
        ) {
            if keepAwake.isActive {
                SettingsStatusPill(
                    text: keepAwakeStatusText,
                    dotColor: .green,
                    tint: .green
                )
            } else {
                SettingsStatusPill(text: L("未开启"))
            }
        } content: {
            SettingsCard(
                title: L("定时与电源保护"),
                footer: L("通过系统电源断言防止显示器休眠；仅在定时开启或匹配应用运行时生效，关闭时不占用后台资源。")
            ) {
                SettingsRow(
                    symbol: keepAwake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer",
                    symbolColor: keepAwake.isActive ? .orange : .secondary,
                    title: L("临时保持亮屏"),
                    subtitle: keepAwakeRowSubtitle
                ) {
                    HStack(spacing: 8) {
                        Picker("", selection: Binding(
                            get: { keepAwake.manualMode },
                            set: { keepAwake.start($0) }
                        )) {
                            ForEach(KeepAwakeDuration.allCases) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 140)

                        if keepAwake.manualMode != .off {
                            Button(L("停止")) {
                                keepAwake.start(.off)
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                    }
                }
                .settingsAnchor(.keepAwake)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "battery.50",
                    title: L("使用电池供电时自动停止"),
                    subtitle: L("拔掉电源切换为电池供电时自动释放防休眠，避免耗光电量"),
                    isOn: $config.keepAwakeStopOnBattery
                )
            }

            SettingsCard(
                title: L("按应用自动亮屏"),
                headerTrailing: {
                    if !config.keepAwakeApps.isEmpty {
                        SettingsStatusPill(text: L("%ld 个应用", config.keepAwakeApps.count))
                    }
                },
                footer: L("列表中的任意应用运行时将自动保持亮屏，退出后自动恢复系统休眠。")
            ) {
                ExcludedAppsCardContent(
                    bundleIDs: $config.keepAwakeApps,
                    title: L("指定应用运行时自动保持亮屏"),
                    emptyTitle: L("暂无指定应用"),
                    emptySubtitle: L("可添加播放器、下载器或编译工具等需要保持亮屏的程序")
                )
            }
        }
    }

    private var keepAwakeStatusText: String {
        if let app = keepAwake.activeRuleAppName, keepAwake.manualMode == .off {
            return L("运行中 · %@", app)
        }
        if let remaining = keepAwake.remainingDescription {
            return L("保持亮屏 · %@", remaining)
        }
        return L("保持亮屏")
    }

    private var keepAwakeRowSubtitle: String {
        if keepAwake.manualMode != .off {
            if keepAwake.remainingDescription == "∞" {
                return L("已手动开启，将持续保持屏幕常亮")
            }
            if let remaining = keepAwake.remainingDescription {
                return L("剩余约 %@", remaining)
            }
        }
        if let app = keepAwake.activeRuleAppName {
            return L("检测到 %@ 正在运行，已自动保持亮屏", app)
        }
        return L("可选定时或在指定应用运行期间阻止系统息屏休眠")
    }
}
