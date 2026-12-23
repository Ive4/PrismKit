// SPDX-License-Identifier: MIT

import SwiftUI

struct PresentationModeSettingsView: View {
    @Binding var config: SystemEnhancementsConfig
    @ObservedObject var presentation: PresentationModeManager
    let otherShortcuts: [WinShortcut]

    var body: some View {
        SettingsScrollPage(
            tab: .presentationMode,
            subtitle: L("一键协同进入专注或投屏状态，退出时精确恢复进入前各项设置"),
            heroAnchor: .presentationMode
        ) {
            Toggle("", isOn: $config.presentationModeEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("启用演示/会议模式"))
        } content: {
            SettingsCard(
                title: L("状态与快捷键"),
                headerTrailing: {
                    if presentation.isActive {
                        SettingsStatusPill(text: L("演示中"), dotColor: .orange, tint: .orange)
                    } else {
                        SettingsStatusPill(text: L("未开启"))
                    }
                }
            ) {
                SettingsRow(
                    symbol: "person.wave.2",
                    symbolColor: presentation.isActive ? .orange : .secondary,
                    title: L("一键切换演示状态"),
                    subtitle: presentation.isActive ? L("演示模式已激活，可随时一键恢复") : L("按下方勾选项目联动切换")
                ) {
                    Button(presentation.isActive ? L("退出演示") : L("开启演示")) {
                        presentation.toggle()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "keyboard",
                    title: L("演示模式快捷键"),
                    subtitle: L("可选。全局一键进入或退出演示/会议模式"),
                    shortcut: $config.togglePresentationModeShortcut
                ) { value in
                    if otherShortcuts.contains(value) {
                        return L("该快捷键已被其他功能占用，请换一组快捷键。")
                    }
                    if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                        return L("请使用带修饰键的组合或功能键。")
                    }
                    return nil
                }
                .settingsAnchor(.presentationModeShortcut)
            }
            .disabled(!config.presentationModeEnabled)

            SettingsCard(
                title: L("进入演示时自动联动"),
                footer: L("一键协同进入专注/投屏状态；退出演示模式或退出 PrismKit 时，会精确恢复进入前的各项状态。")
            ) {
                SettingsToggleRow(
                    symbol: "cup.and.saucer.fill",
                    title: L("自动保持屏幕唤醒"),
                    subtitle: L("进入时开启无限时亮屏，退出时恢复原有亮屏计划"),
                    isOn: $config.presentationKeepAwake
                )

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "pin.slash",
                    title: L("自动隐藏全部桌面贴图"),
                    subtitle: L("避免私密截图或参考贴图出现在投屏画面中"),
                    isOn: $config.presentationHidePins
                )

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "doc.on.clipboard",
                    title: L("暂停剪贴板历史记录"),
                    subtitle: L("临时暂停后台剪贴板采集，避免复制内容进入历史"),
                    isOn: $config.presentationPauseClipboard
                )

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "rectangle.on.rectangle.slash",
                    title: L("隐藏桌面文件与图标"),
                    subtitle: L("切换 Finder 桌面图标显示（会短暂重启访达）"),
                    isOn: $config.presentationHideDesktopIcons
                )

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "mic.fill",
                    title: L("麦克风处理方式"),
                    subtitle: L("进入演示时静音或锁定输入设备，退出后恢复原状态"),
                    selection: $config.presentationMicBehavior
                ) {
                    Text(L("保持不变")).tag(PresentationMicBehavior.keep)
                    Text(L("静音麦克风")).tag(PresentationMicBehavior.mute)
                    Text(L("锁定并静音麦克风")).tag(PresentationMicBehavior.forceLock)
                }
            }
            .disabled(!config.presentationModeEnabled)
        }
    }
}
