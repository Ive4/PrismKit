// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct FileSearchSettingsView: View {
    @Binding var config: FileSearchConfig
    let translationEnabled: Bool
    @Binding var translationSearchEnabled: Bool
    @ObservedObject var index: FileIndex
    @ObservedObject var contentIndex: ContentIndex
    @EnvironmentObject private var selection: SettingsSelection

    var body: some View {
        SettingsScrollPage(
            tab: .fileSearch,
            subtitle: L("连按两下 Ctrl 搜文件或系统功能。试试“耳机连不上”或“谁在占内存”。"),
            heroAnchor: .fileSearchEnabled
        ) {
            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("文件搜索"))
        } content: {
            if !index.deniedFolders.isEmpty {
                SettingsBanner(
                    tone: .warning,
                    symbol: "exclamationmark.triangle.fill",
                    title: L("搜不到“%@”里的文件", index.deniedFolders.joined(separator: L("、"))),
                    detail: L("系统询问时选了“不允许”。到“隐私与安全性 → 文件与文件夹”里给 PrismKit 打开，再重新建立索引。"),
                    primaryTitle: L("打开系统设置"),
                    primaryAction: {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                )
                .disabled(!config.enabled)
            }

            SettingsCard(title: L("呼出与外观")) {
                SettingsRow(symbol: "command", title: L("呼出")) {
                    HStack(spacing: 10) {
                        SettingsKeyCombo(keys: ["Ctrl", "Ctrl"], separator: "·")
                            .accessibilityLabel(L("连按两下 Ctrl"))
                        Button(L("现在试试")) {
                            NotificationCenter.default.post(name: .openFileSearch, object: nil)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsRow(symbol: "textformat.size", title: L("搜索栏大小")) {
                    SettingsSegmentedControl(
                        items: FileSearchBarSize.allCases,
                        selection: $config.barSize,
                        title: \.title,
                        equalWidth: true
                    )
                    .frame(width: 168)
                }
                .settingsAnchor(.fileSearchBarSize)
            }
            .disabled(!config.enabled)

            SettingsCard(title: L("搜索增强")) {
                SettingsToggleRow(
                    symbol: "function",
                    title: L("内联计算器与换算"),
                    subtitle: L("在搜索框输入算式、Unix 时间戳、进制（0xff）或单位换算（100px to rem），按 Enter 直接复制结果"),
                    isOn: $config.quickCalculator
                )
                .settingsAnchor(.quickCalculator)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "macwindow.on.rectangle",
                    title: L("搜索已打开窗口"),
                    subtitle: L("同时匹配当前已打开的应用窗口标题与程序名，按 Enter 直接切换聚焦"),
                    isOn: $config.searchOpenWindows
                )
                .settingsAnchor(.searchOpenWindows)

                SettingsCardDivider()

                if translationEnabled {
                    SettingsToggleRow(
                        symbol: "character.book.closed",
                        title: L("内联快捷翻译（fy）"),
                        subtitle: L("在搜索框输入“fy hello”或“fy->ja 你好”即时翻译，按 Enter 复制译文"),
                        isOn: $translationSearchEnabled
                    )
                } else {
                    SettingsRow(
                        symbol: "character.book.closed",
                        title: L("内联快捷翻译（fy）"),
                        subtitle: L("需先在“翻译”页开启翻译功能")
                    ) {
                        Button(L("前往开启")) {
                            selection.reveal(.translationEnabled, in: .translation)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "gearshape.2",
                    title: L("系统功能口语搜索"),
                    subtitle: L("支持用日常口语、拼音或 Windows 叫法直接搜 macOS 系统设置与实用工具（如“耳机连不上”“任务管理器”）"),
                    isOn: $config.searchSystemFeatures
                )
                .settingsAnchor(.searchSystemFeatures)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "bolt.circle",
                    title: L("可执行系统快捷动作"),
                    subtitle: L("在搜索框直接触发锁屏、切换深色模式、隐显桌面图标、清空废纸篓、重启访达、推出外接盘等系统动作"),
                    isOn: $config.enableSystemQuickActions
                )
                .settingsAnchor(.systemQuickActions)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "folder.badge.gearshape",
                    title: L("打开/存储对话框快速跳转"),
                    subtitle: L("原生文件“打开”或“存储”面板在前台时，连按 Ctrl 选中目录即可直接让对话框跳转过去"),
                    isOn: $config.fileDialogJump
                )
                .settingsAnchor(.fileDialogJump)
            }
            .disabled(!config.enabled)

            SettingsCard(
                title: L("文件内容"),
                footer: L("选“全部”或“内容”时，输入至少两个汉字或三个字母即可搜文件内容。按 Tab 切换搜索范围。")
            ) {
                SettingsToggleRow(
                    title: L("搜索文件内容"),
                    subtitle: L("文本、代码、配置、字幕，以及 Word、Excel、PowerPoint、PDF 里的文字"),
                    isOn: $config.searchContents
                )
                .settingsAnchor(.fileContents)

                if config.searchContents {
                    SettingsCardDivider()
                    SettingsRow(title: L("检索方式")) {
                        SettingsSegmentedControl(
                            items: FileContentSearchEngine.allCases,
                            selection: $config.contentEngine,
                            title: \.title,
                            equalWidth: false
                        )
                    }
                    .settingsAnchor(.contentEngine)

                    SettingsCardDivider()

                    if config.contentEngine == .local {
                        SettingsToggleRow(
                            title: L("认图片里的文字"),
                            subtitle: L("截图、照片和扫描版 PDF 里的字也能搜到，在后台慢慢认，第一次要一会儿"),
                            isOn: $config.searchImageText
                        )
                        .settingsAnchor(.imageText)

                        SettingsCardDivider()

                        SettingsRow(title: L("已读取")) {
                            HStack(spacing: 8) {
                                if config.activated && contentIndex.pendingCount > 0 {
                                    ProgressView().controlSize(.small)
                                }
                                Text(contentSummary)
                                    .font(.callout)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }

                        SettingsCardDivider()

                        SettingsInfoRow(
                            symbol: "lock",
                            title: L("内容索引只保存在这台电脑上"),
                            detail: L("每个文件最多收录前 512 KB 文字，PDF 只读前 100 页；太大的文件、缓存文件夹和 iCloud 里还没下载的文件不读。关掉后索引会删除。")
                        )
                    } else {
                        SettingsToggleRow(
                            title: L("认图片里的文字"),
                            subtitle: L("包含系统聚焦已识别的截图和照片文字（不含扫描版 PDF）"),
                            isOn: $config.searchImageText
                        )
                        .settingsAnchor(.imageText)

                        SettingsCardDivider()

                        SettingsInfoRow(
                            symbol: "sparkle.magnifyingglass",
                            title: L("直接查询系统聚焦，零额外磁盘与后台占用"),
                            detail: L("切换后会删除本地内容索引，也能搜到 Pages、Numbers、Keynote 等格式；外接 NTFS/网络盘及未开启聚焦的目录无正文结果，PDF 和图片不显示匹配行预览。")
                        )
                    }
                }
            }
            .disabled(!config.enabled)

            SettingsCard(
                title: L("索引与搜索范围"),
                footer: L("共享请先在访达连接。添加后可按文件名搜索，断开时会标记为离线。")
            ) {
                SettingsRow(symbol: "doc.text.magnifyingglass", title: L("已收录")) {
                    HStack(spacing: 10) {
                        if (index.isIndexing && !index.isRestoringMainCache) || index.isScanningDrives {
                            ProgressView().controlSize(.small)
                        }
                        Text(indexSummary)
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button(L("重新建立索引")) {
                            config.activated = true
                            index.rebuildOrStart(ignoreDriveCache: true)
                            index.pollNetworkLocations(forceRefresh: true)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                        .disabled(index.isIndexing || !config.enabled)
                    }
                }
                .settingsAnchor(.fileIndex)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "externaldrive",
                    title: L("包括外接硬盘"),
                    subtitle: L("在后台慢慢扫描，不影响搜索。不收录 Windows 的系统文件夹。"),
                    isOn: $config.includeExternalDrives
                )
                .settingsAnchor(.externalDrives)

                ForEach(config.indexedLocations) { location in
                    SettingsCardDivider()
                    locationRow(location)
                }

                SettingsCardDivider()

                SettingsRow(symbol: "folder.badge.plus", title: L("自定义搜索目录")) {
                    Button(L("添加搜索目录…"), action: addLocation)
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                }
                .settingsAnchor(.indexedLocations)

                SettingsCardDivider()

                SettingsInfoRow(
                    symbol: "folder",
                    title: L("个人文件夹和应用程序"),
                    detail: L("点号开头的文件和文件夹只搜名称。文件名索引会缓存到本地以免重启或闲置后重扫，跳过个人资源库和应用包内部。")
                )
            }
            .disabled(!config.enabled)

            SettingsDisclosureCard(
                symbol: "lightbulb",
                title: L("使用技巧"),
                subtitle: L("路径浏览、类型筛选与快捷预览提示")
            ) {
                SettingsInfoRow(
                    symbol: "keyboard",
                    title: L("Enter 打开，Ctrl+Enter 在访达中显示"),
                    detail: L("“项目 报价”可同时匹配目录和文件名。路径末尾加 / 浏览一层，选中文件夹按 ⌘F 可搜索其中所有层级。")
                )

                SettingsCardDivider()

                SettingsInfoRow(
                    symbol: "line.3.horizontal.decrease",
                    title: L("按文件类型和名称筛选"),
                    detail: L("输入“报价 *.pdf !草稿”可筛出 PDF 并排除名称含“草稿”的项目。按 ⌘Y 快速查看选中项。")
                )

                SettingsCardDivider()

                SettingsInfoRow(
                    symbol: "terminal",
                    title: L("终端/编辑器打开与项目夹固定"),
                    detail: L("右键搜索结果可在已安装终端或编辑器中打开并复制 Shell 安全路径，也可把常用文件夹固定在首页。")
                )
            }
        }
    }

    private func locationRow(_ location: FileSearchLocation) -> some View {
        let path = index.activePath(for: location)
        return HStack(spacing: 10) {
            Image(systemName: location.share == nil ? "folder" : "network")
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(location.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text((path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .help(path)
            Spacer(minLength: 8)
            SettingsStatusPill(text: index.locationStatuses[location.id]?.title ?? L("等待收录"))
            Button {
                config.indexedLocations.removeAll { $0.id == location.id }
            } label: {
                Image(systemName: "minus.circle")
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.chip())
            .accessibilityLabel(L("从搜索范围移除“%@”", location.name))
            .help(L("从搜索范围移除“%@”", location.name))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func addLocation() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = false
        picker.prompt = L("选择文件夹")
        guard picker.runModal() == .OK, let url = picker.url else { return }
        guard let location = index.makeLocation(for: url.path) else {
            let alert = NSAlert()
            alert.messageText = L("请选择本机文件夹或已挂载的 SMB 共享")
            alert.addButton(withTitle: L("好"))
            alert.runModal()
            return
        }
        config.addIndexedLocation(location)
    }

    private var indexSummary: String {
        if index.isIndexing && !index.isRestoringMainCache { return L("正在建立索引…") }
        if !config.activated { return L("第一次呼出时开始建立") }
        if index.lastIndexed == nil { return L("按需加载（呼出搜索时自动建立）") }
        let count = L("%ld 个文件和文件夹", index.fileCount)
        return index.isScanningDrives ? L("%@，正在扫描外接硬盘…", count) : count
    }

    private var contentSummary: String {
        if !config.activated { return L("第一次呼出时开始读取") }
        let size = ByteCountFormatter.string(fromByteCount: contentIndex.diskSize, countStyle: .file)
        if contentIndex.pendingCount > 0 {
            return L("%ld 个文件，还有 %ld 个在读…", contentIndex.documentCount, contentIndex.pendingCount)
        }
        return L("%ld 个文件，占用 %@", contentIndex.documentCount, size)
    }
}
