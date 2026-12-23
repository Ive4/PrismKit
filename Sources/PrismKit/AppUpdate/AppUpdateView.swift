// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// 嵌入系统清理工作台内的「应用升级」模块视图：单顶栏 + 四分段玻璃胶囊 + 按需筛选条。
struct CleanerAppUpdateView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: AppUpdateController
    let onOpenSettings: () -> Void
    let onOpenLogs: () -> Void
    let onRequestUninstallBrew: (BrewUninstallTarget) -> Void

    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                headerRow
                tabAndSearchRow
            }
            .padding(.horizontal, PrismLayout.canvasPadding)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            if !controller.toolchainInstallStates.isEmpty {
                toolchainInstallBanners
            }

            subFilterStrip

            contentView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onReceive(NotificationCenter.default.publisher(for: AppUpdateController.focusSearchNotification)) { _ in
            searchFocused = true
        }
        .onChange(of: controller.sidebarTab) { _, _ in
            controller.clearConfirmations()
        }
        .onChange(of: controller.migrateFilter) { _, _ in
            controller.clearConfirmations()
        }
        .onChange(of: controller.homebrewFilter) { _, _ in
            controller.clearConfirmations()
        }
    }

    // MARK: - 顶栏第 1 行：模块标题、工具链状态与当前子页操作

    private var headerRow: some View {
        HStack(spacing: 10) {
            IconBadge(symbol: "arrow.triangle.2.circlepath", tint: .blue, size: 28)
            Text(L("应用升级"))
                .font(.title3.weight(.semibold))
                .help(controller.sidebarTab.subtitle)

            HStack(spacing: 5) {
                toolchainChip(kind: .brew, availability: controller.brewAvailability)
                toolchainChip(kind: .mise, availability: controller.miseAvailability)
                toolchainChip(kind: .mas, availability: controller.masAvailability)
            }

            Spacer(minLength: 8)

            trailingActions

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(HoverIconStyle(size: .toolbar))
            .help(L("打开白名单与设置"))
        }
    }

    @ViewBuilder
    private var trailingActions: some View {
        switch controller.sidebarTab {
        case .updates:
            HStack(spacing: 8) {
                Button {
                    controller.runBrewUpdateAndRefresh(configStore: configStore)
                } label: {
                    Label(L("同步索引"), systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12.5))
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(controller.isBusy || !controller.brewAvailability.isAvailable)
                .help(L("运行 brew update 更新软件源索引并重新检测"))

                Button {
                    controller.refreshAll(configStore: configStore, syncBrewIndex: false)
                } label: {
                    Label(L("刷新"), systemImage: "arrow.clockwise")
                        .font(.system(size: 12.5))
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(controller.isBusy)
            }

        case .migrate:
            Button {
                controller.refreshAll(configStore: configStore, syncBrewIndex: false)
            } label: {
                Label(L("重新扫描"), systemImage: "arrow.clockwise")
                    .font(.system(size: 12.5))
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
            .disabled(controller.isBusy)

        case .homebrew:
            HStack(spacing: 8) {
                Button {
                    controller.runBrewCleanup(configStore: configStore)
                } label: {
                    Label(L("清理旧缓存"), systemImage: "sparkles")
                        .font(.system(size: 12.5))
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(controller.isBusy || !controller.brewAvailability.isAvailable)

                Button {
                    controller.refreshAll(configStore: configStore, syncBrewIndex: false)
                } label: {
                    Label(L("刷新"), systemImage: "arrow.clockwise")
                        .font(.system(size: 12.5))
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(controller.isBusy)
            }

        case .mise:
            HStack(spacing: 8) {
                if controller.miseBrokenOrInactiveCount > 0 {
                    Button {
                        controller.runMisePrune(configStore: configStore)
                    } label: {
                        Label(L("清理旧版本 (prune)"), systemImage: "scissors")
                            .font(.system(size: 12.5))
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .disabled(controller.isBusy)
                }

                Button {
                    controller.refreshAll(configStore: configStore, syncBrewIndex: false)
                } label: {
                    Label(L("刷新"), systemImage: "arrow.clockwise")
                        .font(.system(size: 12.5))
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(controller.isBusy)
            }
        }
    }

    // MARK: - 顶栏第 2 行：四分段胶囊、搜索与选项菜单

    private var activeSearchBinding: Binding<String> {
        switch controller.sidebarTab {
        case .updates: $controller.updatesSearchText
        case .migrate: $controller.migrateSearchText
        case .homebrew: $controller.homebrewSearchText
        case .mise: $controller.miseSearchText
        }
    }

    private var activeSearchPlaceholder: String {
        switch controller.sidebarTab {
        case .updates: L("搜索待升级应用或工具…")
        case .migrate: L("搜索应用名称、Bundle ID 或 Cask…")
        case .homebrew: L("搜索 Cask 或 Formula…")
        case .mise: L("搜索 mise 工具或配置文件…")
        }
    }

    private var showUpdatesOptionsMenu: Bool {
        controller.sidebarTab == .updates
            && controller.hasLoadedOnce
            && (!controller.unifiedUpdates.isEmpty || !configStore.config.appUpdate.ignoredCaskVersions.isEmpty)
    }

    private var tabAndSearchRow: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                PrismSegmentedControl(
                    items: AppUpdateSidebarTab.allCases,
                    selection: $controller.sidebarTab,
                    title: { tab in
                        tabCount(for: tab).map { "\(tab.title) (\($0))" } ?? tab.title
                    },
                    equalWidth: false
                )
            }
            .layoutPriority(1)

            Spacer(minLength: 6)

            PrismSearchField(
                text: activeSearchBinding,
                placeholder: activeSearchPlaceholder,
                focus: $searchFocused
            )
            .frame(minWidth: 140, maxWidth: 230)

            if showUpdatesOptionsMenu {
                updatesOptionsMenu
            }
        }
    }

    private var updatesOptionsMenu: some View {
        Menu {
            Toggle(isOn: Binding(
                get: { configStore.config.appUpdate.includeGreedyCasks },
                set: { newVal in
                    configStore.config.appUpdate.includeGreedyCasks = newVal
                    controller.refreshAll(configStore: configStore, syncBrewIndex: false)
                }
            )) {
                Text(L("包含自带更新的 Cask (--greedy)"))
            }

            Toggle(isOn: Binding(
                get: { configStore.config.appUpdate.miseIncludeBump },
                set: { newVal in
                    configStore.config.appUpdate.miseIncludeBump = newVal
                    controller.refreshAll(configStore: configStore, syncBrewIndex: false)
                }
            )) {
                Text(L("检测 mise 跨主版本更新 (--bump)"))
            }

            Divider()

            Button(L("全选可升级项")) { controller.selectAllUpdates() }
            Button(L("取消全选")) { controller.deselectAllUpdates() }

            if !configStore.config.appUpdate.ignoredCaskVersions.isEmpty {
                Divider()
                Menu(L("已忽略的版本 (%ld)", configStore.config.appUpdate.ignoredCaskVersions.count)) {
                    ForEach(configStore.config.appUpdate.ignoredCaskVersions.sorted(by: { $0.key < $1.key }), id: \.key) { token, version in
                        Button(L("恢复 %@ (%@)", token, version)) {
                            controller.unignoreCaskVersion(token: token, configStore: configStore)
                        }
                    }
                    Divider()
                    Button(L("恢复全部已忽略版本")) {
                        controller.clearIgnoredCaskVersions(configStore: configStore)
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13.5))
                .frame(width: 26, height: 26)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(L("更多检测选项"))
    }

    private func tabCount(for tab: AppUpdateSidebarTab) -> Int? {
        switch tab {
        case .updates:
            controller.unifiedUpdates.isEmpty ? nil : controller.unifiedUpdates.count
        case .migrate:
            controller.convertibleApps.isEmpty ? nil : controller.convertibleApps.count
        case .homebrew:
            controller.brewInstalled.isEmpty ? nil : controller.brewInstalled.count
        case .mise:
            controller.miseTools.isEmpty ? nil : controller.miseTools.count
        }
    }

    private func toolchainChip(kind: AppUpdateToolchainKind, availability: ToolChainAvailability) -> some View {
        let installState = controller.toolchainInstallStates[kind]
        let name = kind.chipTitle

        if availability.isAvailable {
            let tooltip: String = switch availability {
            case .available(let path, let version): "\(name) · \(version)\n\(path)"
            case .notFound: name
            }
            return AnyChipButton(
                dotColor: .green,
                text: name,
                isInstalling: false,
                showPlus: false,
                tooltip: tooltip,
                action: nil
            )
        }

        let isInstalling = installState?.isInstalling == true
        let isWaiting: Bool = {
            if case .waitingInTerminal = installState { return true }
            return false
        }()
        let text: String = isInstalling
            ? L("%@ 安装中…", name)
            : (isWaiting ? L("%@ 待检测", name) : name)
        let tooltip: String = {
            switch installState {
            case .installing(let status):
                return status
            case .waitingInTerminal:
                return L("终端安装中，点击重新检测 %@", kind.displayName)
            case .failed(let message, _):
                return L("安装失败：%@（点击重试）", message)
            case nil:
                return L("未安装，点击一键安装 %@", kind.displayName)
            }
        }()

        return AnyChipButton(
            dotColor: isWaiting ? .orange : (installState != nil ? .red : .secondary.opacity(0.45)),
            text: text,
            isInstalling: isInstalling,
            showPlus: installState == nil,
            tooltip: tooltip,
            action: isInstalling ? nil : {
                if isWaiting {
                    controller.reprobeAfterTerminalInstall(configStore: configStore, userInitiated: true)
                } else {
                    controller.installToolchain(kind, configStore: configStore)
                }
            }
        )
    }

    @ViewBuilder
    private func AnyChipButton(
        dotColor: Color,
        text: String,
        isInstalling: Bool,
        showPlus: Bool,
        tooltip: String,
        action: (() -> Void)?
    ) -> some View {
        if let action {
            let tint: Color = showPlus ? .blue : dotColor
            let fg: Color? = {
                if showPlus { return PrismContrastColor.accentBlue(colorScheme) }
                if dotColor == .red && colorScheme == .dark { return PrismContrastColor.dangerChip(colorScheme) }
                return nil
            }()
            PrismChipButton(
                title: text,
                symbol: showPlus ? "plus.circle.fill" : (isInstalling ? nil : "circle.fill"),
                size: .compact,
                tint: tint,
                textColor: fg,
                isSelected: showPlus,
                isLoading: isInstalling,
                helpText: tooltip,
                action: action
            )
        } else {
            PrismBadgePill(
                text: text,
                symbol: isInstalling ? nil : "circle.fill",
                textColor: .secondary,
                bgTint: .secondary
            )
            .help(tooltip)
        }
    }

    private var toolchainInstallBanners: some View {
        VStack(spacing: 6) {
            ForEach(AppUpdateToolchainKind.allCases) { kind in
                if let state = controller.toolchainInstallStates[kind] {
                    toolchainBannerRow(kind: kind, state: state)
                }
            }
        }
        .padding(.horizontal, PrismLayout.canvasPadding)
        .padding(.top, 10)
    }

    @ViewBuilder
    private func toolchainBannerRow(kind: AppUpdateToolchainKind, state: ToolchainInstallState) -> some View {
        let isDark = colorScheme == .dark
        let (symbol, tint, text): (String, Color, String) = {
            switch state {
            case .installing(let status):
                return ("arrow.down.circle.fill", .blue, status)
            case .waitingInTerminal:
                return ("terminal.fill", .orange, L("已在「终端」中启动 %@ 安装脚本，完成后切回 PrismKit 将自动检测。", kind.displayName))
            case .failed(let message, _):
                return ("exclamationmark.triangle.fill", .red, L("%@ 安装失败：%@", kind.displayName, message))
            }
        }()

        HStack(spacing: 8) {
            if state.isInstalling {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(tint)
            }
            Text(text)
                .font(.system(size: 11.5))
                .lineLimit(2)
            Spacer(minLength: 8)

            switch state {
            case .installing:
                Button(L("查看日志"), action: onOpenLogs)
                    .nativeButtonHover()
                    .controlSize(.small)
                    .frame(minHeight: 24)
                Button(L("停止")) {
                    controller.cancelToolchainInstall(kind)
                }
                .nativeButtonHover()
                .controlSize(.small)
                .frame(minHeight: 24)

            case .waitingInTerminal(let cmd):
                Button(L("复制命令")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(cmd, forType: .string)
                    controller.showNotice(L("已复制安装命令"))
                }
                .nativeButtonHover()
                .controlSize(.small)
                .frame(minHeight: 24)
                Button(L("我已安装完成，重新检测")) {
                    controller.reprobeAfterTerminalInstall(configStore: configStore, userInitiated: true)
                }
                .nativeButtonHover()
                .controlSize(.small)
                .frame(minHeight: 24)
                Button {
                    controller.dismissToolchainInstallState(kind)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .accessibilityLabel(L("关闭"))

            case .failed(_, let commandToCopy):
                if kind == .mas && !controller.brewAvailability.isAvailable {
                    Button(L("先安装 Homebrew")) {
                        controller.installToolchain(.brew, configStore: configStore)
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .frame(minHeight: 24)
                } else {
                    Button(L("重试")) {
                        controller.installToolchain(kind, configStore: configStore)
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .frame(minHeight: 24)
                }
                if let commandToCopy {
                    Button(L("复制命令")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(commandToCopy, forType: .string)
                        controller.showNotice(L("已复制安装命令"))
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .frame(minHeight: 24)
                }
                Button(L("查看日志"), action: onOpenLogs)
                    .nativeButtonHover()
                    .controlSize(.small)
                    .frame(minHeight: 24)
                Button {
                    controller.dismissToolchainInstallState(kind)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .accessibilityLabel(L("关闭"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(isDark ? 0.14 : 0.08))
        )
    }

    // MARK: - 按需子筛选条（单行 <= 36pt）

    @ViewBuilder
    private var subFilterStrip: some View {
        switch controller.sidebarTab {
        case .updates:
            if controller.hasLoadedOnce && (!controller.unifiedUpdates.isEmpty || !configStore.config.appUpdate.ignoredCaskVersions.isEmpty) {
                HStack(spacing: 8) {
                    updatesSourceFilterBar
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, PrismLayout.canvasPadding)
                .padding(.top, 10)
                .padding(.bottom, 2)
            }

        case .migrate:
            if controller.hasLoadedOnce && !controller.isMigrating {
                ScrollView(.horizontal, showsIndicators: false) {
                    migrateFilterBar
                }
                .padding(.horizontal, PrismLayout.canvasPadding)
                .padding(.top, 10)
                .padding(.bottom, 2)
            }

        case .homebrew:
            if controller.brewAvailability.isAvailable {
                HStack(spacing: 8) {
                    brewKindFilterBar
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, PrismLayout.canvasPadding)
                .padding(.top, 10)
                .padding(.bottom, 2)
            }

        case .mise:
            if controller.miseAvailability.isAvailable {
                HStack(spacing: 16) {
                    Toggle(L("仅显示可升级"), isOn: $controller.miseOnlyOutdated)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12))

                    Toggle(L("跨主版本检测 (--bump)"), isOn: Binding(
                        get: { configStore.config.appUpdate.miseIncludeBump },
                        set: { newVal in
                            configStore.config.appUpdate.miseIncludeBump = newVal
                            controller.refreshAll(configStore: configStore, syncBrewIndex: false)
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12))

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, PrismLayout.canvasPadding)
                .padding(.top, 10)
                .padding(.bottom, 2)
            }
        }
    }

    private var updatesSourceFilterBar: some View {
        var options: [AppUpdateSourceFilter] = [.all, .brewCask, .brewFormula, .mise]
        if controller.masAvailability.isAvailable || !controller.masOutdated.isEmpty {
            options.append(.mas)
        }
        return PrismSegmentedControl(
            items: options,
            selection: $controller.updatesSourceFilter,
            title: \.title,
            equalWidth: false
        )
    }

    private var migrateFilterBar: some View {
        PrismSegmentedControl(
            items: AppMigrateFilter.allCases,
            selection: $controller.migrateFilter,
            title: { filter in
                let count = countForMigrateFilter(filter)
                return count > 0 ? "\(filter.title) (\(count))" : filter.title
            },
            equalWidth: false
        )
    }

    private func countForMigrateFilter(_ filter: AppMigrateFilter) -> Int {
        switch filter {
        case .convertible: controller.convertibleApps.count
        case .brewManaged: controller.brewManagedAppsCount
        case .appStore: controller.appStoreAppsCount
        case .unmatched: controller.unmatchedAppsCount
        case .all: controller.localApps.count
        }
    }

    private var brewKindFilterBar: some View {
        let missingCount = controller.orphanedBrewCasks.count
        var options: [BrewInstalledFilter] = [.all, .cask, .formula]
        if missingCount > 0 {
            options.append(.missingApp)
        }
        return PrismSegmentedControl(
            items: options,
            selection: $controller.homebrewFilter,
            title: { filter in
                filter == .missingApp
                    ? L("残留登记 (%ld)", missingCount)
                    : filter.title
            },
            dotColor: { filter in
                filter == .missingApp ? .orange : nil
            },
            equalWidth: false
        )
    }

    // MARK: - 主体子页内容

    @ViewBuilder
    private var contentView: some View {
        switch controller.sidebarTab {
        case .updates:
            AppUpdatesTabView(
                configStore: configStore,
                controller: controller,
                onRequestUninstallBrew: onRequestUninstallBrew
            )
        case .migrate:
            AppMigrateToBrewView(configStore: configStore, controller: controller)
        case .homebrew:
            AppHomebrewTabView(
                configStore: configStore,
                controller: controller,
                onRequestUninstallBrew: onRequestUninstallBrew
            )
        case .mise:
            AppMiseTabView(configStore: configStore, controller: controller)
        }
    }
}
