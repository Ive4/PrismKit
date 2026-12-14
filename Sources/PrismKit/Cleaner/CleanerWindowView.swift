// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct CleanerWindowView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @Environment(\.colorScheme) private var colorScheme

    private var config: CleanerConfig { configStore.config.cleaner }

    var body: some View {
        Group {
            if controller.isMoleInstalled {
                installedWorkspace
            } else {
                onboardingWorkspace
            }
        }
        .frame(minWidth: 820, idealWidth: 940, minHeight: 540, idealHeight: 640)
        .onAppear {
            controller.refreshEnvironment(configStore: configStore)
        }
    }

    // MARK: - 未安装 Mole 引导页

    private var onboardingWorkspace: some View {
        let palette = SettingsPalette(colorScheme)
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    IconBadge(symbol: "bubbles.and.sparkles.fill", tint: .mint, size: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("系统清理"))
                            .font(.title2.weight(.semibold))
                        Text(L("清理缓存、卸载应用、释放空间（基于开源 tw93/Mole）"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.top, 12)

                if let notice = controller.notice {
                    SettingsBanner(tone: .info, symbol: "info.circle.fill", title: notice)
                }

                CleanerDiskSummaryCard(controller: controller, config: config)

                SettingsCard(title: L("安装 Mole 清理引擎")) {
                    VStack(alignment: .leading, spacing: 12) {
                        if case .installing(let status) = controller.phase {
                            HStack(spacing: 10) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(status)
                                    .font(.system(size: 13))
                                Spacer()
                                Button(L("停止")) {
                                    controller.cancelAll()
                                }
                                .nativeButtonHover()
                            }
                        } else {
                            HStack(spacing: 10) {
                                Button(L("一键下载并安装 Mole")) {
                                    controller.installMoleAutomatically(configStore: configStore, autoScanAfterInstall: true)
                                }
                                .buttonStyle(.borderedProminent)
                                .nativeButtonHover()

                                Button(L("选择已有 mo…")) {
                                    CleanerFilePickers.chooseCustomMoleExecutable(configStore: configStore, controller: controller)
                                }
                                .nativeButtonHover()

                                Spacer()

                                Button(L("重新检测")) {
                                    controller.probeMole(customPath: config.customMolePath)
                                }
                                .controlSize(.small)
                                .buttonStyle(.hoverLink)
                                .disabled(controller.moleProbing)

                                Button(L("打开 GitHub")) {
                                    controller.openMoleGitHub()
                                }
                                .controlSize(.small)
                                .buttonStyle(.hoverLink)
                            }

                            Text(L("从 GitHub 安装到 ~/.local/bin（GPL-3.0，无需密码），完成后自动扫描。"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }

                if !controller.moleLiveLog.isEmpty {
                    SettingsCard(title: L("安装日志")) {
                        ScrollView {
                            Text(verbatim: controller.moleLiveLog)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .padding(12)
                        }
                        .frame(maxHeight: 180)
                    }
                }
            }
            .frame(maxWidth: 700, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .background(palette.canvasBackground.ignoresSafeArea())
    }

    // MARK: - 主双栏工作台

    private var installedWorkspace: some View {
        let palette = SettingsPalette(colorScheme)
        return HStack(spacing: 0) {
            sidebar
                .frame(width: 244)
                .background {
                    VisualEffect(material: .sidebar).ignoresSafeArea()
                }
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(palette.sidebarSeparator)
                        .frame(width: 0.5)
                        .ignoresSafeArea()
                }

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.canvasBackground.ignoresSafeArea())
        }
    }

    private var sidebar: some View {
        let palette = SettingsPalette(colorScheme)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    IconBadge(symbol: "bubbles.and.sparkles.fill", tint: .mint, size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("系统清理"))
                            .font(.system(size: 14, weight: .semibold))
                        if case .available(_, let version) = controller.moleAvailability {
                            Text(version)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                }

                if let disk = controller.diskSummary {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(disk.volumeName)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                            Spacer()
                            Text(L("可用 %@", CleanerByteFormatter.format(disk.availableBytes)))
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: disk.usedFraction, total: 1)
                            .progressViewStyle(.linear)
                            .tint(disk.usedFraction >= 0.9 ? .red : .mint)
                            .controlSize(.mini)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 34)
            .padding(.bottom, 10)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("清理工具"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)

                    ForEach(CleanerModule.allCases) { module in
                        sidebarModuleRow(module)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 3) {
                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)

                sidebarUtilityRow(
                    selection: .history,
                    symbol: "clock.arrow.circlepath",
                    title: L("清理记录"),
                    badgeText: config.recentRuns.isEmpty ? nil : "\(config.recentRuns.count)"
                )

                sidebarUtilityRow(
                    selection: .whitelistAndSettings,
                    symbol: "shield.lefthalf.filled",
                    title: L("白名单与设置"),
                    badgeText: controller.whitelist.isEmpty ? nil : "\(controller.whitelist.count)"
                )

                if !controller.moleLiveLog.isEmpty {
                    sidebarUtilityRow(
                        selection: .terminalLog,
                        symbol: "terminal",
                        title: L("终端日志"),
                        badgeText: nil
                    )
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
    }

    private func sidebarModuleRow(_ module: CleanerModule) -> some View {
        let selection = CleanerSidebarSelection.module(module)
        let isSelected = controller.sidebarSelection == selection
        let badge = moduleBadge(for: module)
        let tint = moduleTint(module)

        return Button {
            controller.selectSidebar(selection)
        } label: {
            HoverReader { hovering in
                HStack(spacing: 8) {
                    Image(systemName: module.symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? Color.white : tint)
                        .frame(width: 16)

                    Text(module.title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if let badge {
                        Text(badge)
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(isSelected ? Color.white.opacity(0.92) : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.08))
                            )
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6.5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(hovering ? 0.06 : 0))
                )
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }

    private func moduleBadge(for module: CleanerModule) -> String? {
        switch module {
        case .clean:
            if case .scanning = controller.phase { return L("扫描中") }
            if let preview = controller.molePreview, !preview.items.isEmpty {
                return CleanerByteFormatter.format(preview.estimatedTotalBytes)
            }
            return nil
        case .uninstall:
            if controller.uninstallLoadingList { return L("读取中") }
            return controller.installedApps.isEmpty ? nil : "\(controller.installedApps.count)"
        case .installer:
            if controller.installerScanning { return L("扫描中") }
            return controller.installerItems.isEmpty ? nil : "\(controller.installerItems.count)"
        case .purge:
            if controller.purgeScanning { return L("扫描中") }
            if !controller.purgeItems.isEmpty {
                let total = controller.purgeItems.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
                return CleanerByteFormatter.format(total)
            }
            return nil
        case .analyze:
            if controller.analyzeScanning { return L("分析中") }
            return nil
        case .optimize:
            if controller.optimizeRunning { return L("执行中") }
            return nil
        case .slim:
            if controller.slimScanning { return L("扫描中") }
            if let preview = controller.slimPreview, !preview.apps.isEmpty {
                return CleanerByteFormatter.format(preview.totalBytes)
            }
            return nil
        }
    }

    private func moduleTint(_ module: CleanerModule) -> Color {
        switch module {
        case .clean: .mint
        case .uninstall: .red
        case .installer: .orange
        case .purge: .indigo
        case .analyze: .blue
        case .optimize: .teal
        case .slim: .purple
        }
    }

    private func sidebarUtilityRow(
        selection: CleanerSidebarSelection,
        symbol: String,
        title: String,
        badgeText: String?
    ) -> some View {
        let isSelected = controller.sidebarSelection == selection
        return Button {
            controller.selectSidebar(selection)
        } label: {
            HoverReader { hovering in
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .font(.system(size: 13))
                        .frame(width: 16)
                    Text(title)
                        .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                        .lineLimit(1)
                    Spacer()
                    if let badgeText {
                        Text(badgeText)
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(isSelected ? Color.white.opacity(0.24) : Color.primary.opacity(0.08)))
                    }
                }
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(hovering ? 0.06 : 0))
                )
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 右侧内容区

    private var detailPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            if controller.notice != nil || !controller.hasFullDiskAccess {
                VStack(spacing: 10) {
                    if let notice = controller.notice {
                        SettingsBanner(
                            tone: .info,
                            symbol: "info.circle.fill",
                            title: notice,
                            secondaryTitle: controller.lastAddedWhitelistPath != nil ? L("撤销") : nil,
                            secondaryAction: controller.lastAddedWhitelistPath != nil ? { controller.undoLastWhitelistAdd() } : nil
                        )
                    }
                    if !controller.hasFullDiskAccess {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "lock.shield.fill",
                            title: L("需要“完全磁盘访问权限”"),
                            detail: L("未授权将跳过 Safari、废纸篓等受保护目录。"),
                            primaryTitle: L("前往授权"),
                            primaryAction: { Permissions.openFullDiskAccessSettings() }
                        )
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 6)
            }

            switch controller.sidebarSelection {
            case .module(.clean):
                CleanerCleanView(configStore: configStore, controller: controller)
            case .module(.uninstall):
                CleanerUninstallView(configStore: configStore, controller: controller)
            case .module(.installer):
                CleanerInstallerView(configStore: configStore, controller: controller)
            case .module(.purge):
                CleanerPurgeView(configStore: configStore, controller: controller)
            case .module(.analyze):
                CleanerAnalyzeView(configStore: configStore, controller: controller)
            case .module(.optimize):
                CleanerOptimizeView(configStore: configStore, controller: controller)
            case .module(.slim):
                CleanerSlimView(configStore: configStore, controller: controller)
            case .history:
                CleanerHistoryView(configStore: configStore, controller: controller)
            case .whitelistAndSettings:
                CleanerSettingsView(configStore: configStore, controller: controller)
            case .terminalLog:
                CleanerTerminalLogView(controller: controller)
            }
        }
    }
}

// MARK: - 共用组件（无 @State）

struct CleanerSearchBar: View {
    @Binding var text: String
    let placeholder: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5.5)
        .background(shape.fill(palette.searchFieldFill))
        .overlay(shape.strokeBorder(palette.searchFieldBorder, lineWidth: 0.75))
    }
}

struct CleanerDeletionModeMenu: View {
    @ObservedObject var configStore: ConfigStore
    var disabled: Bool = false

    private var mode: CleanerDeletionMode {
        configStore.config.cleaner.deletionMode
    }

    var body: some View {
        Menu {
            ForEach(CleanerDeletionMode.allCases) { item in
                Button {
                    configStore.config.cleaner.deletionMode = item
                } label: {
                    HStack {
                        Text(item.title)
                        if item == mode {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mode == .trash ? "trash" : "flame")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(mode == .trash ? Color.mint : Color.orange)
                Text(mode.title)
                    .font(.system(size: 11.5, weight: .medium))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(disabled)
        .help(mode.subtitle)
    }
}

struct CleanerAppIconView: View {
    let appPath: String
    var size: CGFloat = 24

    var body: some View {
        let icon = NSWorkspace.shared.icon(forFile: appPath)
        Image(nsImage: icon)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

struct CleanerDiskSummaryCard: View {
    @ObservedObject var controller: CleanerController
    let config: CleanerConfig

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 8) {
                if let disk = controller.diskSummary {
                    HStack(spacing: 8) {
                        Image(systemName: "internaldrive.fill")
                            .foregroundStyle(.mint)
                        Text(disk.volumeName)
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(L("可用 %@ / %@", CleanerByteFormatter.format(disk.availableBytes), CleanerByteFormatter.format(disk.totalBytes)))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: disk.usedFraction, total: 1)
                        .progressViewStyle(.linear)
                        .tint(disk.usedFraction >= 0.9 ? .red : .mint)
                }
                Text(CleanerFormatters.lastCleanedSummary(config: config))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }
}

struct CleanerModuleHeader: View {
    let module: CleanerModule
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(symbol: module.symbol, tint: tint, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(module.title)
                    .font(.title3.weight(.semibold))
                Text(module.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
        }
    }
}

enum CleanerFormatters {
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static func lastCleanedSummary(config: CleanerConfig) -> String {
        guard let last = config.lastCleanedAt else {
            return L("尚未执行清理 · 累计已释放 0 字节")
        }
        relativeFormatter.locale = AppLanguage.uiLocale
        let relative = relativeFormatter.localizedString(for: last, relativeTo: Date())
        return L("上次清理：%@ · 累计已释放 %@", relative, CleanerByteFormatter.format(config.totalFreedBytes))
    }

    static func shortDate(_ date: Date) -> String {
        dateFormatter.locale = AppLanguage.uiLocale
        return dateFormatter.string(from: date)
    }

    static func actionVerbTitle(for mode: CleanerDeletionMode, bytesText: String) -> String {
        switch mode {
        case .trash: L("移入废纸篓（%@）", bytesText)
        case .permanent: L("永久删除（%@）", bytesText)
        }
    }

    static func confirmVerbTitle(for mode: CleanerDeletionMode, count: Int, bytesText: String) -> String {
        switch mode {
        case .trash: L("确认移入废纸篓 %ld 项（%@）", count, bytesText)
        case .permanent: L("确认永久删除 %ld 项（%@）", count, bytesText)
        }
    }
}

enum CleanerFilePickers {
    @MainActor
    static func chooseCustomMoleExecutable(configStore: ConfigStore, controller: CleanerController) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = MoleCLIBridge.defaultInstallPrefix()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        configStore.config.cleaner.customMolePath = url.path
        controller.probeMole(customPath: url.path)
    }

    @MainActor
    static func chooseWhitelistPath(controller: CleanerController) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            controller.addToWhitelist(url.path)
        }
    }

    @MainActor
    static func choosePurgeDirectory(controller: CleanerController) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            controller.addPurgePath(url.path)
        }
    }

    @MainActor
    static func chooseAnalyzeDirectory(controller: CleanerController) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK, let url = panel.url else { return }
        controller.runAnalyze(path: url.path)
    }
}
