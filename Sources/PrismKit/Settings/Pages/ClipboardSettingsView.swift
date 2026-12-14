// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ClipboardSettingsView: View {
    @Binding var config: ClipboardConfig
    @ObservedObject var store: ClipboardStore
    @ObservedObject var sync: ClipboardSyncService
    @ObservedObject var state: AppState
    let otherShortcuts: (GlobalShortcutSlot) -> [WinShortcut]
    let onCopyInviteCode: (String) -> Void

    @EnvironmentObject private var selection: SettingsSelection
    @StateObject private var ui = ClipboardSettingsUIState()

    private var openingHint: String {
        guard config.enabled else { return L("开启后，复制的内容会保存在这台 Mac 上。") }
        if let custom = config.openShortcut {
            return L("按 %@ 呼出剪贴板历史。", custom.title)
        }
        if state.allGood {
            return L("按 ⌥ Option+V 呼出剪贴板历史。")
        }
        return L("授予辅助功能权限后，即可按 ⌥ Option+V 呼出剪贴板历史。")
    }

    private var syncStatusDot: Color? {
        guard config.enabled && config.sync.enabled else { return nil }
        if sync.isPaused { return .orange }
        return sync.connectedPeers.isEmpty ? Color.secondary.opacity(0.6) : .green
    }

    var body: some View {
        SettingsScrollPage(
            tab: .clipboard,
            subtitle: openingHint,
            heroAnchor: .clipboardEnabled
        ) {
            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("记录剪贴板历史"))
        } content: {
            if config.enabled && state.pasteboardAccess != .allowed {
                SettingsBanner(
                    tone: .warning,
                    symbol: "doc.on.clipboard",
                    title: L("读取剪贴板"),
                    detail: state.pasteboardAccess == .denied
                        ? L("已被拒绝。请在“粘贴”设置里把 PrismKit 改成“始终允许”")
                        : L("记录剪贴板历史，复制时不再每次弹出询问"),
                    primaryTitle: L("去授权"),
                    primaryAction: { PermissionGuide.shared.start([.pasteboard], state: state) }
                )
            }

            SettingsSegmentedControl(
                items: ClipboardSettingsSection.allCases,
                selection: $selection.clipboardSection,
                title: \.title,
                symbol: { $0 == .history ? "clock.arrow.circlepath" : "laptopcomputer.and.iphone" },
                dotColor: { $0 == .sync ? syncStatusDot : nil }
            )

            if selection.clipboardSection == .history {
                historyContent
            } else {
                ClipboardSyncSettingsSections(
                    config: $config.sync,
                    sync: sync,
                    clipboardEnabled: config.enabled,
                    onCopyInviteCode: onCopyInviteCode
                )
            }
        }
        .onChange(of: sync.activePairing != nil) {
            if sync.activePairing != nil && selection.clipboardSection != .sync {
                selection.clipboardSection = .sync
            }
        }
    }

    @ViewBuilder
    private var historyContent: some View {
        SettingsCard(title: L("快捷键")) {
            shortcutRow(
                symbol: "doc.on.clipboard",
                title: L("呼出剪贴板历史"),
                detail: config.openShortcut == nil ? L("留空时默认使用 ⌥V") : nil,
                shortcut: $config.openShortcut,
                other: config.pastePlainShortcut,
                slot: .clipboardOpen
            )
            .disabled(!config.enabled)

            SettingsCardDivider()

            shortcutRow(
                symbol: "doc.plaintext",
                title: L("全局纯文本粘贴"),
                detail: L("在任意应用里直接去掉当前剪贴板格式并粘贴，无需打开历史面板"),
                shortcut: $config.pastePlainShortcut,
                other: config.openShortcut,
                slot: .clipboardPastePlain
            )
            .settingsAnchor(.clipboardShortcuts)
        }

        let pinned = store.items.filter(\.pinned).count
        SettingsCard(
            title: L("存储与记录"),
            headerTrailing: {
                SettingsStatusPill(
                    text: pinned > 0
                        ? L("%ld 条，其中固定 %ld 条", store.items.count, pinned)
                        : L("%ld 条", store.items.count)
                )
            }
        ) {
            SettingsPickerRow(symbol: "number", title: L("最多保存"), selection: $config.maxItems) {
                ForEach([50, 100, 200, 500, 1000], id: \.self) { Text(L("%ld 条", $0)).tag($0) }
            }
            .settingsAnchor(.maxItems)

            SettingsCardDivider()

            SettingsPickerRow(symbol: "calendar", title: L("保留时间"), selection: $config.maxDays) {
                Text(L("不限")).tag(0)
                Text(L("7 天")).tag(7)
                Text(L("30 天")).tag(30)
                Text(L("90 天")).tag(90)
            }
            .settingsAnchor(.clipboardMaxDays)

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "photo",
                title: L("记录图片"),
                subtitle: L("保存复制的图片和动图，在本机识别图中文字以便搜索"),
                isOn: $config.recordImages
            )
            .settingsAnchor(.recordImages)

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "square.on.square",
                title: L("保留重复项"),
                subtitle: L("每次复制单独记录一条，不再合并到已有条目"),
                isOn: $config.keepDuplicates
            )
            .settingsAnchor(.clipboardKeepDuplicates)
        }
        .disabled(!config.enabled)

        SettingsCard(title: L("智能处理")) {
            SettingsToggleRow(
                symbol: "link",
                title: L("复制链接自动去追踪参数"),
                subtitle: L("自动移除网址中的 utm_*、spm、fbclid、vd_source 等分享追踪尾巴"),
                isOn: $config.stripTrackingParameters
            )
            .settingsAnchor(.clipboardStripTracking)

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "curlybraces",
                title: L("片段动态变量展开"),
                subtitle: L("粘贴已固定或分组内的片段时自动替换 {date}、{time}、{weekday}、{uuid}、{clipboard}"),
                isOn: $config.enableSnippetVariables
            )
            .settingsAnchor(.clipboardSnippetVariables)
        }
        .disabled(!config.enabled)

        SettingsCard(title: L("粘贴与显示")) {
            SettingsToggleRow(
                symbol: "text.alignleft",
                title: L("默认粘贴为纯文本"),
                subtitle: L("普通粘贴去除字体和格式，Shift+Enter 保留原格式"),
                isOn: $config.pastePlainByDefault
            )
            .settingsAnchor(.clipboardPastePlain)

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "cursorarrow.click",
                title: L("单击直接粘贴"),
                subtitle: L("点一下条目即粘贴，按住 ⌘ 或 Shift 点击仍是多选"),
                isOn: $config.clickToPaste
            )
            .settingsAnchor(.clipboardClickToPaste)

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "pin",
                title: L("粘贴后保持位置"),
                subtitle: L("从历史粘贴不再把条目顶到最前，并显示已粘贴标记"),
                isOn: $config.keepPlaceOnPaste
            )
            .settingsAnchor(.clipboardKeepPlace)

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "pin.circle",
                title: L("打开时默认钉住窗口"),
                subtitle: L("粘贴后不自动收起面板，适合连续填表；按 Esc 关闭"),
                isOn: $config.openPinned
            )
            .settingsAnchor(.clipboardOpenPinned)

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "sidebar.right",
                title: L("再次打开时恢复预览"),
                subtitle: L("记住上次关闭面板时是否展开了侧边预览"),
                isOn: $config.restorePreview
            )
            .settingsAnchor(.clipboardRestorePreview)
        }
        .disabled(!config.enabled)

        SettingsCard(title: L("隐私与数据")) {
            SettingsInfoRow(
                symbol: "lock.shield",
                title: config.sync.enabled ? L("仅在你的设备间端到端加密传输") : L("只保存在这台电脑上"),
                detail: config.sync.enabled
                    ? L("不经过第三方服务器，不需要账号。密码管理器标记为隐藏的内容永远不会记录或同步。")
                    : L("不联网，不需要账号。密码管理器标记为隐藏的内容与排除应用都不会记录。")
            )
            .settingsAnchor(.clipboardPrivacy)

            SettingsCardDivider()

            ExcludedAppsCardContent(
                bundleIDs: $config.excludedApps,
                title: L("不记录这些应用复制的内容"),
                anchor: .clipboardExcludedApps
            )
            .disabled(!config.enabled)

            SettingsCardDivider()

            SettingsRow(symbol: "archivebox", title: L("备份与还原")) {
                HStack(spacing: 8) {
                    Button(L("导出备份…"), action: exportBackup)
                        .nativeButtonHover()
                    Button(L("还原备份…"), action: restoreBackup)
                        .nativeButtonHover()
                }
            }
            .settingsAnchor(.clipboardBackup)

            if let message = ui.backupMessage {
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

            SettingsCardDivider()

            HStack {
                Button(L("在 Finder 中显示")) {
                    NSWorkspace.shared.activateFileViewerSelecting([store.directory])
                }
                .nativeButtonHover()
                .settingsAnchor(.showInFinder)
                Spacer()
                Button(L("清空历史…"), role: .destructive, action: confirmClear)
                    .nativeButtonHover()
                    .disabled(store.items.allSatisfy(\.isProtected))
                    .settingsAnchor(.clearHistory)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func shortcutRow(
        symbol: String,
        title: String,
        detail: String?,
        shortcut: Binding<WinShortcut?>,
        other: WinShortcut?,
        slot: GlobalShortcutSlot
    ) -> some View {
        SettingsShortcutRow(
            symbol: symbol,
            title: title,
            subtitle: detail,
            shortcut: shortcut
        ) { value in
            if value == other { return L("两个剪贴板操作需要不同的快捷键。") }
            if otherShortcuts(slot).contains(value) {
                return L("该快捷键已被其他功能占用，请换一组快捷键。")
            }
            if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                return L("请使用带修饰键的组合或功能键。")
            }
            return nil
        }
    }

    private func exportBackup() {
        store.saveNow()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = ClipboardBackup.defaultFileName()
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let dir = store.directory
        Task {
            do {
                let summary = try await Task.detached(priority: .userInitiated) {
                    try ClipboardBackup.exportBackup(from: dir, to: dest)
                }.value
                ui.show(L("已导出备份（%ld 条记录）", summary.itemCount))
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                ui.show(error.localizedDescription)
            }
        }
    }

    private func restoreBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let src = panel.url else { return }
        let alert = NSAlert()
        alert.messageText = L("还原剪贴板备份？")
        alert.informativeText = L("当前的剪贴板历史和分组将被替换为备份里的内容。如需保留当前历史，请先导出备份。")
        alert.addButton(withTitle: L("还原")).hasDestructiveAction = true
        alert.addButton(withTitle: L("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.saveNow()
        let dir = store.directory
        Task {
            do {
                let summary = try await Task.detached(priority: .userInitiated) {
                    try ClipboardBackup.restoreBackup(from: src, to: dir)
                }.value
                store.reloadFromDisk()
                ui.show(L("已还原 %ld 条记录", summary.itemCount))
            } catch {
                ui.show(error.localizedDescription)
            }
        }
    }

    private func confirmClear() {
        let alert = NSAlert()
        alert.messageText = L("清空剪贴板历史？")
        alert.informativeText = L("固定和分组里的条目会保留。清空后不能恢复。")
        alert.addButton(withTitle: L("清空")).hasDestructiveAction = true
        alert.addButton(withTitle: L("取消"))
        if alert.runModal() == .alertFirstButtonReturn {
            store.clearUnpinned()
        }
    }
}

@MainActor
private final class ClipboardSettingsUIState: ObservableObject {
    @Published var backupMessage: String?
    private var clearTask: Task<Void, Never>?

    func show(_ message: String) {
        clearTask?.cancel()
        backupMessage = message
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, self.backupMessage == message else { return }
            self.backupMessage = nil
        }
    }
}
