// SPDX-License-Identifier: MIT

import SwiftUI

struct CleanerSettingsPageView: View {
    @Binding var config: CleanerConfig
    @ObservedObject var controller: CleanerController
    let otherShortcuts: [WinShortcut]

    private var moleAvailable: Bool {
        if case .available = controller.moleAvailability { return true }
        return false
    }

    private var moleSubtitle: String {
        if controller.moleProbing {
            return L("正在检测本机 Mole CLI…")
        }
        switch controller.moleAvailability {
        case .available(let path, let version):
            return "\(path) · \(version)"
        case .notFound:
            return L("尚未安装 Mole，打开系统清理工作台可一键自动部署到 ~/.local/bin")
        }
    }

    var body: some View {
        SettingsScrollPage(
            tab: .cleaner,
            subtitle: L("垃圾与缓存清理、应用彻底卸载、磁盘空间分析与通用应用瘦身"),
            heroAnchor: .cleanerEnabled
        ) {
            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("启用系统清理"))
        } content: {
            SettingsCard(title: L("工作台与快捷键")) {
                SettingsRow(
                    symbol: "bubbles.and.sparkles",
                    symbolColor: .mint,
                    title: L("系统清理工作台"),
                    subtitle: CleanerFormatters.lastCleanedSummary(config: config)
                ) {
                    Button(L("打开系统清理…")) {
                        CleanerWindowController.shared.show()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .nativeButtonHover()
                }

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "keyboard",
                    title: L("打开系统清理快捷键"),
                    subtitle: L("可选。在任意应用中一键打开系统清理工作台"),
                    shortcut: $config.openShortcut
                ) { value in
                    if otherShortcuts.contains(value) {
                        return L("该快捷键已被其他功能占用，请换一组快捷键。")
                    }
                    if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                        return L("请使用带修饰键的组合或功能键。")
                    }
                    return nil
                }
                .settingsAnchor(.cleanerShortcut)
            }
            .disabled(!config.enabled)

            SettingsCard(
                title: L("安全策略与引擎"),
                footer: config.deletionMode.subtitle
            ) {
                SettingsPickerRow(
                    symbol: config.deletionMode == .trash ? "trash" : "flame",
                    symbolColor: config.deletionMode == .trash ? .mint : .orange,
                    title: L("默认清理方式"),
                    subtitle: L("对缓存、卸载、安装包、构建产物与磁盘分析生效"),
                    selection: $config.deletionMode
                ) {
                    ForEach(CleanerDeletionMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .settingsAnchor(.cleanerDeletionMode)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "terminal.fill",
                    symbolColor: moleAvailable ? .green : .secondary,
                    title: L("Mole CLI"),
                    subtitle: moleSubtitle
                ) {
                    HStack(spacing: 8) {
                        if moleAvailable {
                            SettingsStatusPill(text: L("已安装"), dotColor: .green, tint: .green)
                        } else if !controller.moleProbing {
                            SettingsStatusPill(text: L("未安装"))
                        }

                        Button(L("白名单与高级设置…")) {
                            CleanerWindowController.shared.show(section: .whitelistAndSettings)
                        }
                        .controlSize(.small)
                        .nativeButtonHover()
                    }
                }
                .settingsAnchor(.cleanerEngine)
            }
            .disabled(!config.enabled)

            SettingsDisclosureCard(
                symbol: "square.grid.2x2",
                title: L("内置清理模块（%ld 项）", CleanerModule.allCases.count),
                subtitle: L("点击展开查看系统清理工作台内的各功能模块")
            ) {
                ForEach(Array(CleanerModule.allCases.enumerated()), id: \.element) { index, module in
                    if index > 0 { SettingsCardDivider() }
                    SettingsInfoRow(
                        symbol: module.symbol,
                        title: module.title,
                        detail: module.subtitle
                    )
                }
            }
            .disabled(!config.enabled)
        }
        .onAppear {
            controller.probeMole(customPath: config.customMolePath)
        }
    }
}
