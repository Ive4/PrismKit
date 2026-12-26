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

        SettingsCard(
            title: L("手机互传（扫码收发）"),
            footer: L("开启后可在菜单栏与剪贴板右键菜单生成二维码或局域网临时网页，跨设备双向收发文字、图片与文件。")
        ) {
            SettingsToggleRow(
                symbol: "iphone.and.arrow.forward",
                title: L("启用手机互传（扫码收发）"),
                subtitle: L("短文本直接生成离线二维码；图片、文件与长文本按需启动一次性局域网临时页"),
                isOn: $config.phoneShareEnabled
            )
            .settingsAnchor(.clipboardPhoneShare)

            if config.phoneShareEnabled {
                SettingsCardDivider()

                SettingsRow(
                    symbol: "qrcode",
                    title: L("从手机接收或扫码互传"),
                    subtitle: L("打开临时二维码与网页入口，将手机文字、照片或文件传到 Mac")
                ) {
                    Button(L("手机互传")) {
                        NotificationCenter.default.post(name: .openPhoneShare, object: nil)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            }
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

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "bolt",
                title: L("全局快捷短语自动展开"),
                subtitle: L("在任意输入框敲出为固定片段设置的触发词（如 ;mail）时，自动替换为片段全文"),
                isOn: $config.enableGlobalSnippetExpansion
            )
            .settingsAnchor(.clipboardSnippetExpansion)

            if config.enableGlobalSnippetExpansion {
                SettingsCardDivider()
                let triggers = store.snippetTriggerEntries.map(\.trigger)
                SettingsInfoRow(
                    symbol: "text.badge.plus",
                    title: triggers.isEmpty
                        ? L("暂无已绑定的快捷触发词")
                        : L("已绑定 %ld 个快捷触发词", triggers.count),
                    detail: triggers.isEmpty
                        ? L("在剪贴板历史面板中右键任意文本条目，点击“设置快捷触发词…”即可绑定。")
                        : triggers.prefix(8).joined(separator: "  ") + (triggers.count > 8 ? " …" : "")
                )
            }
        }
        .disabled(!config.enabled)

        SettingsCard(title: L("粘贴与显示")) {
            SettingsToggleRow(
                symbol: "rectangle.and.text.magnifyingglass",
                title: L("悬停预览浮窗"),
                subtitle: L("鼠标停留在列表条目上时，在旁侧弹出可滚动与拖选文字的预览卡片"),
                isOn: $config.hoverPreviewEnabled
            )
            .settingsAnchor(.clipboardHoverPreview)

            SettingsCardDivider()

            SettingsPickerRow(
                symbol: "line.3.horizontal.decrease.circle",
                title: L("打开时默认显示栏"),
                subtitle: L("呼出剪贴板面板时默认定位到指定分类、自定义分组或记住上次栏位"),
                selection: $config.defaultOpenFilter
            ) {
                Text(L("全部")).tag("all")
                ForEach(ClipboardFilter.allCases.filter { $0 != .all }, id: \.self) { filter in
                    Text(filter.title).tag(filter.rawValue)
                }
                Text(L("记住上次查看的栏")).tag("last")
                ForEach(store.groups) { group in
                    Text(L("分组：%@", group.name)).tag("group:\(group.id.uuidString)")
                }
                if !isKnownOpenFilter(config.defaultOpenFilter) {
                    Text(L("全部")).tag(config.defaultOpenFilter)
                }
            }
            .settingsAnchor(.clipboardDefaultFilter)

            SettingsCardDivider()

            SettingsPickerRow(
                symbol: "text.insert",
                title: L("多选合并粘贴分隔符"),
                subtitle: L("按住 ⌘ 或 Shift 多选多条内容后，合并粘贴时使用的连接符"),
                selection: $config.batchSeparator
            ) {
                ForEach(ClipboardBatchSeparator.allCases, id: \.self) { sep in
                    Text(sep.title).tag(sep)
                }
            }
            .settingsAnchor(.clipboardBatchSeparator)

            SettingsCardDivider()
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
                    Button(L("导出"), action: exportBackup)
                        .buttonStyle(.prism(.secondary, size: .small))
                    Button(L("还原"), action: restoreBackup)
                        .buttonStyle(.prism(.secondary, size: .small))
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
                Button(L("访达")) {
                    NSWorkspace.shared.activateFileViewerSelecting([store.directory])
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .settingsAnchor(.showInFinder)
                Spacer()
                Button(L("清空"), role: .destructive, action: confirmClear)
                    .buttonStyle(.prism(.soft, size: .small))
                    .foregroundStyle(PrismColors.statusDangerText)
                    .disabled(store.items.allSatisfy(\.isProtected))
                    .settingsAnchor(.clearHistory)
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, PrismSpacing.small)
        }

        SettingsDisclosureCard(
            symbol: "wand.and.stars",
            title: L("更多面板功能"),
            subtitle: L("文本转换、色值识别、图片处理、遮住打码与撤销删除")
        ) {
            SettingsInfoRow(
                symbol: "arrow.triangle.2.circlepath",
                title: L("15 种本地文本转换"),
                detail: L("右键文本条目可随时进行 JSON 格式化/压缩、Base64/URL 编解码、时间戳互转、大小写/驼峰命名转换及行排序去重。")
            )

            SettingsCardDivider()

            SettingsInfoRow(
                symbol: "paintpalette",
                title: L("色值识别与多格式复制"),
                detail: L("自动识别 HEX、RGB、HSL 颜色值并展示色块预览，支持一键转换复制对应颜色格式。")
            )

            SettingsCardDivider()

            SettingsInfoRow(
                symbol: "photo.on.rectangle.angled",
                title: L("图片、选段粘贴与分组管理"),
                detail: L("支持 ⌘Y/空格大图预览与选段粘贴、⌘E 图片二次标注、轻量 JPG 与 1x 尺寸复制、F3 贴屏、自定义分组排序及 ⌘Z 撤销删除。")
            )

            SettingsCardDivider()

            SettingsInfoRow(
                symbol: "eye.slash",
                title: L("单条遮住内容与独立暂停"),
                detail: L("演示或录屏时可右键单条启用“遮住内容”打码，也可在面板右上角或菜单栏临时暂停采集。")
            )
        }
        .disabled(!config.enabled)
    }

    private func isKnownOpenFilter(_ raw: String) -> Bool {
        if raw == "last" || ClipboardFilter(rawValue: raw) != nil {
            return true
        }
        if raw.hasPrefix("group:"),
           let id = UUID(uuidString: String(raw.dropFirst(6))) {
            return store.groups.contains { $0.id == id }
        }
        return false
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
