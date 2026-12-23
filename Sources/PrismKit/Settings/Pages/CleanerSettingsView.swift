// SPDX-License-Identifier: MIT

import SwiftUI

struct CleanerSettingsPageView: View {
    @Binding var config: CleanerConfig
    @ObservedObject var controller: CleanerController
    @Binding var appUpdateConfig: AppUpdateConfig
    @ObservedObject var appUpdateController: AppUpdateController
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
            return L("尚未安装 Mole，打开清理与升级工作台可一键自动部署到 ~/.local/bin")
        }
    }

    private var brewSubtitle: String {
        if appUpdateController.isProbingToolchains {
            return L("正在检测 Homebrew…")
        }
        switch appUpdateController.brewAvailability {
        case .available(let path, let version):
            return "\(path) · \(version)"
        case .notFound:
            return L("未检测到 Homebrew，留空路径将自动探测常见安装目录")
        }
    }

    private var miseSubtitle: String {
        if appUpdateController.isProbingToolchains {
            return L("正在检测 mise…")
        }
        switch appUpdateController.miseAvailability {
        case .available(let path, let version):
            return "\(path) · \(version)"
        case .notFound:
            return L("未检测到 mise，如已安装可在下方手动指定二进制路径")
        }
    }

    private var masSubtitle: String {
        if appUpdateController.isProbingToolchains {
            return L("正在检测 mas…")
        }
        switch appUpdateController.masAvailability {
        case .available(let path, let version):
            return "\(path) · \(version)"
        case .notFound:
            return L("未安装，可选通过 brew install mas 启用商店应用更新检测")
        }
    }

    var body: some View {
        SettingsScrollPage(
            tab: .cleaner,
            subtitle: L("垃圾与缓存清理、应用升级（Brew / mise）、彻底卸载、空间分析与瘦身"),
            heroAnchor: .cleanerEnabled
        ) {
            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("启用清理与升级"))
        } content: {
            SettingsCard(title: L("工作台与快捷键")) {
                SettingsRow(
                    symbol: "sparkles.rectangle.stack.fill",
                    symbolColor: .mint,
                    title: L("清理与升级工作台"),
                    subtitle: CleanerFormatters.lastCleanedSummary(config: config)
                ) {
                    HStack(spacing: 8) {
                        Button(L("应用升级…")) {
                            CleanerWindowController.shared.show(section: .module(.appUpdate))
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)

                        Button(L("打开清理与升级…")) {
                            CleanerWindowController.shared.show()
                        }
                        .buttonStyle(.borderedProminent)
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "keyboard",
                    title: L("打开清理与升级快捷键"),
                    subtitle: L("可选。在任意应用中一键打开清理与升级工作台"),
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
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
                .settingsAnchor(.cleanerEngine)
            }
            .disabled(!config.enabled)

            SettingsCard(title: L("应用升级策略与工具链")) {
                SettingsToggleRow(
                    symbol: "sparkles",
                    symbolColor: .blue,
                    title: L("包含自带更新的 Cask (--greedy)"),
                    subtitle: L("同时检测声明了 auto_updates 或 latest 的桌面应用更新"),
                    isOn: $appUpdateConfig.includeGreedyCasks
                )
                .settingsAnchor(.appUpdateStrategy)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "arrow.up.right.circle",
                    symbolColor: .purple,
                    title: L("检测 mise 跨主版本更新 (--bump)"),
                    subtitle: L("对比全局最新主版本，而不局限于 mise.toml 指定的版本范围"),
                    isOn: $appUpdateConfig.miseIncludeBump
                )

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "arrow.triangle.2.circlepath",
                    symbolColor: .orange,
                    title: L("打开工作台时自动同步 Brew 索引"),
                    subtitle: L("刷新前先执行 brew update；关闭可让启动扫描更快"),
                    isOn: $appUpdateConfig.syncBrewBeforeCheck
                )

                SettingsCardDivider()

                SettingsRow(
                    symbol: "mug.fill",
                    symbolColor: appUpdateController.brewAvailability.isAvailable ? .green : .secondary,
                    title: "Homebrew (brew)",
                    subtitle: brewSubtitle
                ) {
                    HStack(spacing: 6) {
                        toolchainStatusAndInstall(kind: .brew, availability: appUpdateController.brewAvailability)
                        if !appUpdateConfig.customBrewPath.isEmpty {
                            Button(L("清除")) {
                                appUpdateConfig.customBrewPath = ""
                                appUpdateController.probeToolchains(configStore: ConfigStore.shared)
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                        Button(L("选择…")) {
                            CleanerFilePickers.chooseCustomBrewExecutable(configStore: ConfigStore.shared, controller: appUpdateController)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
                .settingsAnchor(.appUpdateToolchains)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "wrench.and.screwdriver.fill",
                    symbolColor: appUpdateController.miseAvailability.isAvailable ? .green : .secondary,
                    title: "mise",
                    subtitle: miseSubtitle
                ) {
                    HStack(spacing: 6) {
                        toolchainStatusAndInstall(kind: .mise, availability: appUpdateController.miseAvailability)
                        if !appUpdateConfig.customMisePath.isEmpty {
                            Button(L("清除")) {
                                appUpdateConfig.customMisePath = ""
                                appUpdateController.probeToolchains(configStore: ConfigStore.shared)
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                        Button(L("选择…")) {
                            CleanerFilePickers.chooseCustomMiseExecutable(configStore: ConfigStore.shared, controller: appUpdateController)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "bag.fill",
                    symbolColor: appUpdateController.masAvailability.isAvailable ? .green : .secondary,
                    title: "Mac App Store (mas)",
                    subtitle: masSubtitle
                ) {
                    HStack(spacing: 6) {
                        toolchainStatusAndInstall(kind: .mas, availability: appUpdateController.masAvailability)
                        if !appUpdateConfig.customMasPath.isEmpty {
                            Button(L("清除")) {
                                appUpdateConfig.customMasPath = ""
                                appUpdateController.probeToolchains(configStore: ConfigStore.shared)
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                        Button(L("选择…")) {
                            CleanerFilePickers.chooseCustomMasExecutable(configStore: ConfigStore.shared, controller: appUpdateController)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
            }
            .disabled(!config.enabled)

            SettingsDisclosureCard(
                symbol: "square.grid.2x2",
                title: L("内置功能模块（%ld 项）", CleanerModule.allCases.count),
                subtitle: L("点击展开查看清理与升级工作台内的各功能模块")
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
            appUpdateController.probeToolchains(configStore: ConfigStore.shared)
        }
    }

    @ViewBuilder
    private func toolchainStatusAndInstall(kind: AppUpdateToolchainKind, availability: ToolChainAvailability) -> some View {
        if availability.isAvailable {
            SettingsStatusPill(text: L("已就绪"), dotColor: .green, tint: .green)
        } else if let state = appUpdateController.toolchainInstallStates[kind] {
            switch state {
            case .installing(let status):
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(status)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            case .waitingInTerminal:
                Button(L("重新检测")) {
                    appUpdateController.reprobeAfterTerminalInstall(configStore: ConfigStore.shared, userInitiated: true)
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            case .failed:
                if kind == .mas && !appUpdateController.brewAvailability.isAvailable {
                    Button(L("先安装 Homebrew")) {
                        appUpdateController.installToolchain(.brew, configStore: ConfigStore.shared)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                } else {
                    Button(L("重试安装")) {
                        appUpdateController.installToolchain(kind, configStore: ConfigStore.shared)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
        } else {
            SettingsStatusPill(text: L("未安装"))
            Button(L("一键安装")) {
                appUpdateController.installToolchain(kind, configStore: ConfigStore.shared)
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
        }
    }
}
