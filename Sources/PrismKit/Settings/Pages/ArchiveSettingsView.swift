// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class ArchiveIntegrationUIState: ObservableObject {
    @Published var status = ArchiveSystemIntegration.inspectStatus()
    @Published var isApplyingStandard = false
    @Published var isApplyingDiskImages = false
    @Published var isUpdatingFinderExtension = false
    @Published var feedbackMessage: String?
    @Published var diskImageFeedback: String?

    func refresh() {
        status = ArchiveSystemIntegration.inspectStatus()
    }

    func setFinderExtensionEnabled(_ enabled: Bool) {
        isUpdatingFinderExtension = true
        Task { @MainActor in
            _ = await ArchiveSystemIntegration.setFinderExtensionEnabled(enabled)
            isUpdatingFinderExtension = false
            refresh()
        }
    }
}

@MainActor
private final class ArchiveExclusionDisclosureState: ObservableObject {
    @Published var isExpanded = false
}

struct ArchiveSettingsPageView: View {
    @Binding var config: ArchiveConfig
    @ObservedObject var controller: ArchiveController
    let otherShortcuts: [WinShortcut]

    @StateObject private var integration = ArchiveIntegrationUIState()

    private var engineAvailable: Bool {
        if case .available = controller.engineAvailability { return true }
        return false
    }

    private var engineSubtitle: String {
        if controller.isProbingEngine {
            return L("正在检测本机 7zz 引擎…")
        }
        if controller.isInstallingEngine {
            return String(format: L("正在下载安装官方 7zz（%ld%%）…"), Int(controller.engineInstallProgress * 100))
        }
        switch controller.engineAvailability {
        case .available(let path, let version, let source):
            return "\(source.title) · \(version) · \(path)"
        case .notFound:
            return controller.engineInstallError ?? L("尚未检测到 7zz，点击右侧按钮一键从官方仓库安装")
        }
    }

    var body: some View {
        SettingsScrollPage(
            tab: .archive,
            subtitle: L("支持 7z、ZIP、RAR、TAR、TGZ、DMG 等格式浏览、安装与打包"),
            heroAnchor: .archiveEnabled
        ) {
            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("启用压缩与解压"))
        } content: {
            SettingsCard(title: L("工作台与快捷键")) {
                SettingsRow(
                    symbol: "doc.zipper",
                    symbolColor: .indigo,
                    title: L("压缩与解压工作台"),
                    subtitle: L("支持 7z、ZIP、RAR、TAR、TGZ、TXZ、XZ 等格式预览与打包")
                ) {
                    Button(L("打开")) {
                        ArchiveWindowController.shared.show()
                    }
                    .buttonStyle(.prism(.primary, size: .small))
                }

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "keyboard",
                    title: L("打开压缩工作台快捷键"),
                    subtitle: L("可选。在任意应用中一键打开压缩与解压工作台"),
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
                .settingsAnchor(.archiveShortcut)
            }
            .disabled(!config.enabled)

            SettingsCard(
                title: L("7-Zip (7zz) 引擎"),
                footer: L("原生 DMG 静音挂载与 ditto 应用安装由系统工具驱动，不依赖 7zz。")
            ) {
                SettingsRow(
                    symbol: "terminal.fill",
                    symbolColor: engineAvailable ? .green : .secondary,
                    title: L("7zz 引擎状态"),
                    subtitle: engineSubtitle
                ) {
                    HStack(spacing: 8) {
                        if engineAvailable {
                            SettingsStatusPill(text: L("已就绪"), dotColor: .green, tint: .green)
                        } else if controller.isInstallingEngine {
                            ProgressView(value: controller.engineInstallProgress)
                                .frame(width: 72)
                        } else {
                            Button(L("安装 7zz")) {
                                Task { await controller.installOfficialEngine() }
                            }
                            .buttonStyle(.prism(.primary, size: .small))
                        }

                        Button(L("重新检测")) {
                            Task { await controller.refreshEngineAvailability() }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }
                .settingsAnchor(.archiveEngine)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "folder.badge.gearshape",
                    symbolColor: .secondary,
                    title: L("自定义 7zz 路径（可选）"),
                    subtitle: config.customEnginePath.isEmpty ? L("留空则自动探测托管目录与本机 PATH") : config.customEnginePath
                ) {
                    HStack(spacing: 6) {
                        if !config.customEnginePath.isEmpty {
                            Button(L("清除")) {
                                config.customEnginePath = ""
                                Task { await controller.refreshEngineAvailability() }
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }
                        Button(L("选择")) {
                            chooseEngineBinary()
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }
            }
            .disabled(!config.enabled)

            SettingsCard(title: L("默认压缩与解压策略")) {
                SettingsPickerRow(
                    symbol: "archivebox.fill",
                    symbolColor: .indigo,
                    title: L("访达右键默认压缩预设"),
                    subtitle: L("在访达多选文件右键「使用 PrismKit 压缩」时生效"),
                    selection: $config.defaultCompressPresetID
                ) {
                    ForEach(config.compressPresets) { preset in
                        Text(preset.name).tag(preset.id)
                    }
                }
                .settingsAnchor(.archivePresets)

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "arrow.up.bin.fill",
                    symbolColor: .blue,
                    title: L("默认解压目标位置"),
                    subtitle: L("用于快捷键直接解压与访达右键静默解压"),
                    selection: $config.defaultExtractDestinationMode
                ) {
                    ForEach(ArchiveExtractDestinationMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                if config.defaultExtractDestinationMode == .custom {
                    SettingsCardDivider()
                    SettingsRow(
                        symbol: "folder",
                        symbolColor: .secondary,
                        title: L("固定解压目录"),
                        subtitle: config.customExtractDirectory.isEmpty ? L("未选择目录") : config.customExtractDirectory
                    ) {
                        Button(L("选择")) {
                            chooseCustomExtractDirectory()
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "eye.slash",
                    symbolColor: .secondary,
                    title: L("打包时排除 .DS_Store 与系统隐藏文件"),
                    subtitle: L("自动跳过 .DS_Store、__MACOSX 与 AppleDouble 元数据文件"),
                    isOn: $config.excludeSystemHiddenFiles
                )

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "folder.badge.arrow.up",
                    symbolColor: .teal,
                    title: L("解压后在访达中自动显示"),
                    subtitle: L("工作台或预设解压完成后定位到输出文件夹"),
                    isOn: $config.autoOpenDestinationAfterExtract
                )

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "trash",
                    symbolColor: .orange,
                    title: L("解压成功后将原压缩包移入废纸篓"),
                    subtitle: L("默认关闭；开启后整包成功解压会自动清理原文件"),
                    isOn: $config.moveArchiveToTrashAfterExtract
                )
            }
            .disabled(!config.enabled)

            ArchiveDMGPolicyCardView(config: $config)

            SettingsCard(
                title: L("系统集成与默认关联"),
                footer: L("开启访达右键扩展后，压缩包显示压缩/解压/预览；DMG 仅显示压缩与预览安装；排除项仅显示压缩。")
            ) {
                SettingsRow(
                    symbol: "hand.point.up.left.fill",
                    symbolColor: .blue,
                    title: L("常规压缩包默认关联"),
                    subtitle: standardAssociationSubtitle
                ) {
                    HStack(spacing: 8) {
                        if integration.status.isFullyAssociated {
                            SettingsStatusPill(text: L("已设为默认"), dotColor: .green, tint: .green)
                        }
                        Button {
                            guard !integration.isApplyingStandard else { return }
                            integration.isApplyingStandard = true
                            Task { @MainActor in
                                let res = await ArchiveSystemIntegration.setAsDefault(for: .standardArchives)
                                integration.isApplyingStandard = false
                                integration.refresh()
                                if let err = res.firstErrorMessage, res.succeededCount == 0 {
                                    integration.feedbackMessage = err
                                } else {
                                    integration.feedbackMessage = String(
                                        format: L("已关联 %ld 种常见压缩包格式，双击即可用 PrismKit 打开。"),
                                        res.succeededCount
                                    )
                                }
                            }
                        } label: {
                            Text(integration.status.isFullyAssociated ? L("重新应用") : L("一键设为默认"))
                        }
                        .buttonStyle(.prism(.primary, size: .small))
                        .disabled(integration.isApplyingStandard)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "opticaldiscdrive.fill",
                    symbolColor: .teal,
                    title: L("磁盘镜像默认关联（DMG / ISO）"),
                    subtitle: diskImageAssociationSubtitle
                ) {
                    HStack(spacing: 8) {
                        if integration.status.isDiskImagesFullyAssociated {
                            SettingsStatusPill(text: L("已设为默认"), dotColor: .green, tint: .green)
                        }
                        if config.associateDiskImages {
                            Button {
                                guard !integration.isApplyingDiskImages else { return }
                                integration.isApplyingDiskImages = true
                                Task { @MainActor in
                                    let res = await ArchiveSystemIntegration.setAsDefault(for: .diskImages)
                                    integration.isApplyingDiskImages = false
                                    integration.refresh()
                                    if let err = res.firstErrorMessage, res.succeededCount == 0 {
                                        integration.diskImageFeedback = err
                                    } else {
                                        integration.diskImageFeedback = String(
                                            format: L("已接管 %ld / %ld 种磁盘镜像格式（DMG / ISO）"),
                                            integration.status.diskImageAssociatedCount,
                                            integration.status.diskImageTotalFormats
                                        )
                                    }
                                }
                            } label: {
                                Text(integration.status.isDiskImagesFullyAssociated ? L("重新应用") : L("设为默认"))
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                            .disabled(integration.isApplyingDiskImages)
                        }
                        Toggle("", isOn: Binding(
                            get: { config.associateDiskImages },
                            set: { enabled in
                                config.associateDiskImages = enabled
                                if !enabled && integration.status.diskImageAssociatedExtensions.contains("dmg") {
                                    Task { @MainActor in
                                        _ = await ArchiveSystemIntegration.restoreSystemDefaultForDiskImages()
                                        integration.refresh()
                                        integration.diskImageFeedback = L("已恢复 .dmg 使用系统默认挂载程序。")
                                    }
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityLabel(L("磁盘镜像默认关联（DMG / ISO）"))
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "cursorarrow.click.2",
                    symbolColor: finderContextMenuSymbolColor,
                    title: L("访达右键菜单"),
                    subtitle: finderContextMenuSubtitle
                ) {
                    HStack(spacing: 8) {
                        if integration.isUpdatingFinderExtension {
                            ProgressView()
                                .controlSize(.small)
                        } else if config.enabled && config.finderContextMenuEnabled {
                            if integration.status.finderExtensionEnabled {
                                SettingsStatusPill(text: L("已启用"), dotColor: .green, tint: .green)
                            } else {
                                SettingsStatusPill(text: L("待系统启用"), dotColor: .orange, tint: .orange)
                                Button(L("系统设置")) {
                                    ArchiveSystemIntegration.openFinderExtensionSettings()
                                    integration.refresh()
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                            }
                        } else if integration.status.finderExtensionEnabled {
                            Button(L("管理扩展")) {
                                ArchiveSystemIntegration.openFinderExtensionSettings()
                                integration.refresh()
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }

                        Toggle("", isOn: Binding(
                            get: { config.finderContextMenuEnabled },
                            set: { enabled in
                                config.finderContextMenuEnabled = enabled
                                integration.setFinderExtensionEnabled(config.enabled && enabled)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(!config.enabled || integration.isUpdatingFinderExtension)
                        .accessibilityLabel(L("访达右键菜单"))
                    }
                }
                .settingsAnchor(.archiveFinderMenu)

                SettingsCardDivider()

                ArchiveExcludedContainersDisclosureRow()
            }
        }
        .onAppear {
            integration.refresh()
            Task { await controller.refreshEngineAvailability() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            integration.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: ArchiveSystemIntegration.finderExtensionStateDidChangeNotification)) { _ in
            integration.refresh()
        }
    }

    private var finderContextMenuSymbolColor: Color {
        guard config.enabled && config.finderContextMenuEnabled else { return .secondary }
        return integration.status.finderExtensionEnabled ? .green : .orange
    }

    private var finderContextMenuSubtitle: String {
        if !config.enabled {
            return L("已随压缩与解压总开关暂停；重新开启后自动恢复")
        }
        if !config.finderContextMenuEnabled {
            return integration.status.finderExtensionEnabled
                ? L("已在 PrismKit 关闭，若访达仍显示请点击右侧前往系统设置关闭")
                : L("关闭后不在访达右键菜单显示压缩、解压与工作台入口")
        }
        return integration.status.finderExtensionEnabled
            ? L("压缩包显示压缩/解压/预览；DMG 仅显示压缩/预览安装；排除项仅显示压缩")
            : L("已在 PrismKit 开启，请在系统设置「登录项与扩展」中勾选 PrismKit 访达扩展")
    }

    private var standardAssociationSubtitle: String {
        if let feedback = integration.feedbackMessage {
            return feedback
        }
        return String(
            format: L("已接管 %ld / %ld 种常规压缩格式（7z、ZIP、RAR、TAR、XZ、CAB、WIM 等）"),
            integration.status.associatedCount,
            integration.status.totalFormats
        )
    }

    private var diskImageAssociationSubtitle: String {
        if let feedback = integration.diskImageFeedback {
            return feedback
        }
        if config.associateDiskImages {
            return String(
                format: L("已接管 %ld / %ld 种磁盘镜像格式（DMG / ISO）"),
                integration.status.diskImageAssociatedCount,
                integration.status.diskImageTotalFormats
            )
        }
        return L("默认不抢占系统关联；开启后才将 .dmg、.iso 纳入“一键设为默认”")
    }

    private func chooseEngineBinary() {
        let panel = NSOpenPanel()
        panel.title = L("选择 7zz 或 7z 可执行文件")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                config.customEnginePath = url.path
                await controller.refreshEngineAvailability()
            }
        }
    }

    private func chooseCustomExtractDirectory() {
        let panel = NSOpenPanel()
        panel.title = L("选择默认解压文件夹")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                config.customExtractDirectory = url.path
            }
        }
    }
}

private struct ArchiveDMGPolicyCardView: View {
    @Binding var config: ArchiveConfig

    var body: some View {
        SettingsCard(
            title: L("DMG 与软件包策略"),
            footer: L("上述策略仅影响双击与静默解压分流；任何情况下都不会静默剥离 macOS Gatekeeper 隔离属性。")
        ) {
            SettingsPickerRow(
                symbol: "opticaldiscdrive.fill",
                symbolColor: .teal,
                title: L("双击 .dmg 默认行为"),
                subtitle: dmgBehaviorSubtitle,
                selection: $config.dmgOpenBehavior
            ) {
                ForEach(ArchiveDMGOpenBehavior.allCases) { behavior in
                    Text(behavior.title).tag(behavior)
                }
            }
            .settingsAnchor(.archiveDMGPolicy)

            SettingsCardDivider()

            SettingsPickerRow(
                symbol: "app.badge.checkmark",
                symbolColor: .indigo,
                title: L("含 .app 压缩包静默解压行为"),
                subtitle: appArchiveBehaviorSubtitle,
                selection: $config.appArchiveBehavior
            ) {
                ForEach(ArchiveAppArchiveBehavior.allCases) { behavior in
                    Text(behavior.title).tag(behavior)
                }
            }
        }
        .disabled(!config.enabled)
    }

    private var dmgBehaviorSubtitle: String {
        switch config.dmgOpenBehavior {
        case .smartWorkbench:
            L("启用磁盘镜像关联后，双击 .dmg 在后台静音挂载并打开安装工作台")
        case .systemMount:
            L("双击 .dmg 交由 macOS 原生 DiskImageMounter 挂载并打开访达窗口")
        case .contextMenuOnly:
            L("不接管双击，仅在访达右键菜单提供“用 PrismKit 预览 / 安装镜像”")
        }
    }

    private var appArchiveBehaviorSubtitle: String {
        switch config.appArchiveBehavior {
        case .promptInstall:
            L("右键解压或拖到解压预设时，若检测到顶层为 .app/.pkg，自动打开工作台引导安装")
        case .extractNormally:
            L("按常规压缩包直接解压到目标文件夹，不额外弹出工作台")
        }
    }
}

private struct ArchiveExcludedContainersDisclosureRow: View {
    @StateObject private var disclosure = ArchiveExclusionDisclosureState()
    @Environment(\.colorScheme) private var colorScheme

    private let softwareExts = [".app", ".pkg", ".mpkg", ".ipa", ".xip"]
    private let documentExts = [".docx", ".xlsx", ".pptx", ".epub", ".jar", ".apk", ".vsix"]

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let chipFg = ArchiveContrastColor.neutralBadgeText(colorScheme)

        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    disclosure.isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("永久排除的软件与文档容器（12 类）"))
                            .font(.system(size: 13))
                        Text(L(".app、.pkg、.ipa、.xip、.docx、.jar 等不会被接管双击或显示“解压”"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(disclosure.isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if disclosure.isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    extGroupRow(title: L("软件与安装包"), exts: softwareExts, fg: chipFg, bg: palette.subSurfaceFill)
                    extGroupRow(title: L("办公与开发容器"), exts: documentExts, fg: chipFg, bg: palette.subSurfaceFill)
                    Text(L("以上格式本质为应用程序或结构化文档容器，访达右键仅保留“使用 PrismKit 压缩”。"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.nestedCardFill)
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
        }
    }

    private func extGroupRow(title: String, exts: [String], fg: Color, bg: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()
            ArchiveFlowLayout(spacing: 5) {
                ForEach(exts, id: \.self) { ext in
                    Text(verbatim: ext)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(fg)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(bg))
                }
            }
        }
    }
}
