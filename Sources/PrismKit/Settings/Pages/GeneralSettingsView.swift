// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct GeneralSettingsView: View {
    @ObservedObject var state: AppState
    @Binding var general: GeneralConfig
    let otherShortcuts: [WinShortcut]
    @Binding var update: UpdateConfig
    @ObservedObject var updater: Updater
    @ObservedObject var configStore: ConfigStore = .shared
    @StateObject private var backupUI = ConfigBackupUIState()
    @AppStorage(InstallReport.enabledKey) private var sendStats = true

    /// 还没授权的几项，按页面上的顺序
    private var missingPermissions: [PermissionKind] {
        PermissionKind.required.filter { !$0.isGranted(state) }
    }

    var body: some View {
        SettingsScrollPage(
            tab: .general,
            subtitle: state.allGood ? L("已经授权，PrismKit 正在工作") : L("还需要授权，PrismKit 才能工作"),
            heroAnchor: .grantAll
        ) {
            if missingPermissions.isEmpty {
                SettingsStatusPill(
                    text: state.allGood ? L("已就绪") : L("需重启"),
                    symbol: state.allGood ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
                    tint: state.allGood ? .green : .orange
                )
            } else {
                // 一项一项带着用户去“系统设置”里打开，每开好一项自动进入下一项
                Button(L("一键授权")) {
                    PermissionGuide.shared.start(missingPermissions, state: state)
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
            }
        } content: {
            if state.accessibilityGranted && !state.eventTapRunning {
                SettingsBanner(
                    tone: .warning,
                    symbol: "exclamationmark.triangle.fill",
                    title: L("已经授权但还没生效，请重新启动 PrismKit。"),
                    primaryTitle: L("重新启动 PrismKit"),
                    primaryAction: { AppState.relaunch() }
                )
            }

            SettingsCard(title: L("权限")) {
                PermissionCardRow(
                    symbol: "accessibility",
                    // 和“系统设置”里的名字一致：macOS 27 起叫“设备控制和数据访问”
                    title: PermissionKind.accessibility.paneTitle,
                    detail: L("触发全局快捷键、粘贴与找到文字光标的位置"),
                    granted: state.accessibilityGranted,
                    request: { PermissionGuide.shared.start([.accessibility], state: state) }
                )
                .settingsAnchor(.accessibility)

                SettingsCardDivider()

                PermissionCardRow(
                    symbol: "keyboard",
                    title: L("输入监控"),
                    detail: PermissionKind.accessibilityCoversInputMonitoring
                        ? L("识别是哪把键盘在输入，随“%@”一起开启", PermissionKind.accessibility.paneTitle)
                        : L("识别是哪把键盘在输入"),
                    granted: state.inputMonitoringGranted,
                    // macOS 27：开了辅助功能就只差重启
                    actionTitle: PermissionKind.accessibilityCoversInputMonitoring && state.accessibilityGranted
                        ? L("重启生效") : L("去授权"),
                    request: { PermissionGuide.shared.start([.inputMonitoring], state: state) }
                )
                .settingsAnchor(.inputMonitoring)

                SettingsCardDivider()

                PasteboardPermissionCardRow(state: state)
                    .settingsAnchor(.pasteboardPermission)
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("在“系统设置 → 隐私与安全性”里打开 PrismKit 的开关，一般马上生效。"))
                    if !state.allGood {
                        Spacer()
                        Button(L("重新启动 PrismKit")) { AppState.relaunch() }
                            .buttonStyle(.hoverLink)
                    }
                }
            }

            SettingsCard(title: L("基本设置")) {
                SettingsToggleRow(
                    symbol: "power.circle",
                    title: L("登录时自动启动"),
                    isOn: Binding(
                        get: { state.launchAtLogin },
                        set: { state.setLaunchAtLogin($0) }
                    )
                )
                .settingsAnchor(.launchAtLogin)

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "globe",
                    title: L("语言"),
                    selection: Binding(
                        get: { AppLanguage.current },
                        set: { language in
                            guard language != AppLanguage.current else { return }
                            language.apply()
                            AppState.relaunch(showSettings: true)
                        }
                    )
                ) {
                    ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                }
                .settingsAnchor(.language)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "eye.slash",
                    title: L("隐藏菜单栏图标"),
                    subtitle: L("彻底隐藏顶部菜单栏中的 PrismKit（含监控读数），仅在后台静默运行"),
                    isOn: $general.hideMenuBarIcon
                )
                .settingsAnchor(.hideMenuBarIcon)

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "command",
                    title: L("打开设置快捷键"),
                    subtitle: L("可选。在任意应用中按此快捷键直接打开 PrismKit 设置"),
                    shortcut: $general.openSettingsShortcut
                ) { value in
                    if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                        return L("请使用带修饰键的组合或功能键。")
                    }
                    if otherShortcuts.contains(value) {
                        return L("该快捷键已被其他功能占用，请换一组快捷键。")
                    }
                    return nil
                }
                .settingsAnchor(.openSettingsShortcut)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("切换语言后 PrismKit 会自动重启。"))
                    Text(L("隐藏菜单栏图标后，可通过在“应用程序”或聚焦搜索中再次打开 PrismKit，或按上方设置的快捷键打开设置窗口。"))
                }
            }

            SettingsCard(
                title: L("配置迁移"),
                footer: L("导出或导入 PrismKit 全局设置、常用项目夹和常用筛选，方便换机迁移（不含剪贴板历史，剪贴板历史可在剪贴板页单独 ZIP 备份）。")
            ) {
                SettingsRow(symbol: "doc.badge.gearshape", title: L("配置备份与迁移")) {
                    HStack(spacing: 8) {
                        Button(L("导出配置…"), action: exportConfigBackup)
                            .nativeButtonHover()
                        Button(L("导入配置…"), action: importConfigBackup)
                            .nativeButtonHover()
                    }
                }
                .settingsAnchor(.configBackup)

                if let message = backupUI.message {
                    SettingsCardDivider()
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
            }

            SettingsCard(title: L("更新与隐私")) {
                UpdateCardRow(updater: updater)
                    .settingsAnchor(.version)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "arrow.down.circle",
                    title: L("自动检查更新"),
                    isOn: $update.automatic
                )
                .settingsAnchor(.autoUpdate)

                if InstallReport.endpoint(feed: Updater.feedURL) != nil {
                    SettingsCardDivider()

                    SettingsToggleRow(
                        symbol: "chart.bar",
                        title: L("发送匿名统计"),
                        isOn: $sendStats
                    )
                    .settingsAnchor(.stats)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 5) {
                    if InstallReport.endpoint(feed: Updater.feedURL) != nil {
                        Text(L("每天最多一次，只发送随机化的电脑标识（不可还原）、版本号、系统版本和芯片架构，用于统计用户数；不含文件、剪贴板或任何个人信息。"))
                    }
                    Text(L("检查更新连接 GitHub Releases；安装前都会核对文件大小、SHA-256 和签名。不上传剪贴板、文件或其他个人内容。"))
                    Text(L("Windows 是微软公司的商标，Mac 是苹果公司的商标。本程序与微软、苹果没有任何关联。"))
                }
            }

            SettingsCard {
                HStack {
                    Button(L("重新启动 PrismKit")) { AppState.relaunch() }
                        .nativeButtonHover()
                        .settingsAnchor(.relaunch)
                    Spacer()
                    Button(L("退出 PrismKit"), role: .destructive) { NSApp.terminate(nil) }
                        .nativeButtonHover()
                        .settingsAnchor(.quitApp)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private func exportConfigBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = ConfigBackup.defaultFileName()
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            let data = try ConfigBackup.exportJSON(config: configStore.config)
            try data.write(to: dest, options: .atomic)
            backupUI.show(L("已导出配置文件"))
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            backupUI.show(error.localizedDescription)
        }
    }

    private func importConfigBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let src = panel.url else { return }
        do {
            let data = try Data(contentsOf: src)
            let backup = try ConfigBackup.importJSON(data)
            let alert = NSAlert()
            alert.messageText = L("导入 PrismKit 配置？")
            alert.informativeText = L("将覆盖当前的全局设置、常用项目夹和已保存的搜索筛选。建议先导出一份当前配置。")
            alert.addButton(withTitle: L("导入")).hasDestructiveAction = true
            alert.addButton(withTitle: L("取消"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            ConfigBackup.apply(backup, to: configStore)
            backupUI.show(L("已导入配置，部分选项已立即生效"))
        } catch {
            let alert = NSAlert()
            alert.messageText = L("无法导入配置")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: L("好"))
            alert.runModal()
        }
    }
}

@MainActor
private final class ConfigBackupUIState: ObservableObject {
    @Published var message: String?
    private var clearTask: Task<Void, Never>?

    func show(_ text: String) {
        clearTask?.cancel()
        message = text
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, self.message == text else { return }
            self.message = nil
        }
    }
}

/// 版本号、检查结果和“检查更新”按钮。有新版本时按钮变成“更新到 x.y.z”，打开“软件更新”窗口
private struct UpdateCardRow: View {
    @ObservedObject var updater: Updater

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath.circle")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("版本 %@", AppVersion.display))
                    .font(.system(size: 13))
                status
                    .font(.system(size: 11.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if updater.activity == .checking {
                ProgressView()
                    .controlSize(.small)
            } else if let release = updater.available {
                Button(L("更新到 %@", release.version)) { UpdateWindowController.shared.show(activate: true) }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            } else {
                Button(L("检查更新")) { updater.check(manual: true) }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .disabled(updater.activity != .none)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var status: some View {
        if updater.activity == .checking {
            Text(L("正在检查更新…")).foregroundStyle(.secondary)
        } else if case .downloading = updater.activity {
            Text(L("正在下载新版本…")).foregroundStyle(.secondary)
        } else if updater.activity == .installing {
            Text(L("正在安装新版本…")).foregroundStyle(.secondary)
        } else if let release = updater.available {
            Text(L("有新版本 %@", release.version)).foregroundStyle(.tint)
        } else if let problem = updater.problem {
            Text(problem).foregroundStyle(.orange)
        } else if let date = updater.lastChecked {
            Text(L("已是最新版本 · %@检查", Self.relative(date))).foregroundStyle(.secondary)
        }
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = AppLanguage.uiLocale
        formatter.dateTimeStyle = .named
        return formatter
    }()

    /// “3 分钟前”“昨天”。一分钟内说“刚刚”
    private static func relative(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 60 { return L("刚刚") }
        return relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}

private struct PasteboardPermissionCardRow: View {
    @ObservedObject var state: AppState
    private var status: PasteboardAccess.Status { state.pasteboardAccess }

    var body: some View {
        PermissionCardRow(
            symbol: "doc.on.clipboard",
            title: L("读取剪贴板"),
            detail: status == .denied
                ? L("已被拒绝。请在“粘贴”设置里把 PrismKit 改成“始终允许”")
                : L("记录剪贴板历史，复制时不再每次弹出询问"),
            granted: status == .allowed,
            request: { PermissionGuide.shared.start([.pasteboard], state: state) }
        )
    }
}

private struct PermissionCardRow: View {
    let symbol: String
    let title: String
    let detail: String
    let granted: Bool
    var actionTitle = L("去授权")
    let request: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(granted ? Color.secondary : Color.orange)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if granted {
                SettingsStatusPill(
                    text: L("已授权"),
                    symbol: "checkmark.circle.fill",
                    tint: .green
                )
            } else {
                Button(actionTitle, action: request)
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
