// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class ArchiveWorkbenchUIState: ObservableObject {
    @Published var isInspectorPresented = true
    @Published var inspectorTab: ArchiveInspectorTab = .details
    @Published var presetsCollapsed = false
    @Published var isDropTargeted = false
    @Published var hoveredRowPath: String?
    @Published var hoveredTabID: UUID?
    @Published var hoveredPresetID: String?
    @Published var targetedPresetID: String?
    @Published var targetedTreeFolderPath: String?

    @Published var passwordDraft = ""
    @Published var showRenameSheet = false
    @Published var renameTargetPath = ""
    @Published var renameNewName = ""

    @Published var showNewFolderSheet = false
    @Published var newFolderName = ""
    @Published var tabStripContentWidth: CGFloat = 0
}

struct ArchiveWorkbenchView: View {
    @ObservedObject var controller: ArchiveController
    @ObservedObject var configStore: ConfigStore
    let windowController: ArchiveWindowController

    @StateObject private var uiState = ArchiveWorkbenchUIState()
    @FocusState private var searchFocused: Bool

    private let archiveSidebarWidth: CGFloat = 216

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                integratedTabBar
                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)

                HStack(spacing: 0) {
                    sidebarRail
                        .frame(width: archiveSidebarWidth)
                        .background(PrismColors.surfaceCard)
                        .overlay(alignment: .trailing) {
                            Rectangle()
                                .fill(PrismColors.borderSubtle)
                                .frame(width: 1)
                        }

                    mainWorkspace
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .background(PrismColors.surfaceBase)
                }
            }
            .ignoresSafeArea(.container, edges: .top)

            if let err = controller.saveErrorMessage {
                PrismFloatingToast(
                    message: err,
                    symbol: "exclamationmark.triangle.fill",
                    tint: .red,
                    lineLimit: 2,
                    onDismiss: { controller.saveErrorMessage = nil }
                )
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let toast = controller.statusToast {
                let toastTint: Color = {
                    switch toast.tone {
                    case .info: return .blue
                    case .success: return .green
                    case .warning: return .orange
                    case .error: return .red
                    }
                }()
                PrismFloatingToast(
                    message: toast.message,
                    actionTitle: toast.actionTitle,
                    action: {
                        if let url = toast.actionURL {
                            Task { try? await ArchiveAppBundleInspector.launchAppForTrial(at: url) }
                        }
                        controller.statusToast = nil
                    },
                    symbol: toast.symbol,
                    tint: toastTint,
                    lineLimit: 2,
                    onDismiss: { controller.statusToast = nil }
                )
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: controller.saveErrorMessage)
        .animation(.easeOut(duration: 0.2), value: controller.statusToast)
        .onReceive(NotificationCenter.default.publisher(for: ArchiveWindowController.focusSearchNotification)) { _ in
            searchFocused = true
        }
    }

    // MARK: - Top Integrated Document Tab Bar (40pt)

    private var integratedTabBar: some View {
        HStack(spacing: 4) {
            // 避让 macOS 红绿灯窗口按钮
            Color.clear.frame(width: 74, height: 1)

            GeometryReader { geo in
                HStack(spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(controller.tabs) { tab in
                                ArchiveDocumentTabPill(
                                    tab: tab,
                                    displayTitle: sidebarTabTitle(for: tab),
                                    isSelected: tab.id == controller.activeTab?.id,
                                    isHovered: uiState.hoveredTabID == tab.id,
                                    canClose: controller.tabs.count > 1,
                                    onSelect: {
                                        controller.activeTabID = tab.id
                                    },
                                    onClose: {
                                        windowController.requestCloseTab(tab)
                                    },
                                    onHoverChanged: { hovered in
                                        uiState.hoveredTabID = hovered ? tab.id : (uiState.hoveredTabID == tab.id ? nil : uiState.hoveredTabID)
                                    }
                                )
                            }

                            Button {
                                controller.openNewDraftTab()
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(PrismColors.textSecondary)
                                    .frame(width: 26, height: 26)
                                    .background(
                                        RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                            .fill(Color.clear)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(L("新建压缩任务 (⌘N)"))
                            .accessibilityLabel(L("新建压缩任务 (⌘N)"))
                        }
                        .padding(.vertical, 5)
                        .padding(.trailing, 10)
                        .background(
                            GeometryReader { contentGeo in
                                Color.clear
                                    .preference(key: ArchiveTabStripWidthKey.self, value: contentGeo.size.width)
                            }
                        )
                    }
                    .frame(
                        width: uiState.tabStripContentWidth > 0
                            ? min(uiState.tabStripContentWidth, geo.size.width)
                            : geo.size.width,
                        height: geo.size.height,
                        alignment: .leading
                    )

                    Spacer(minLength: 0)
                }
            }
            .onPreferenceChange(ArchiveTabStripWidthKey.self) { width in
                if abs(uiState.tabStripContentWidth - width) > 0.5 {
                    uiState.tabStripContentWidth = width
                }
            }
        }
        .frame(height: 40)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                PrismColors.surfaceCard
                ArchiveTitlebarDragArea()
            }
        }
    }

    // MARK: - Left Sidebar Rail (216pt: Folder Tree + Collapsible Presets + Pod)

    private var sidebarRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            PrismBrandMark(title: L("归档工作台"), subtitle: engineStatusText)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if let tab = controller.activeTab {
                        sidebarFolderTreeSection(tab: tab)
                    }
                    sidebarQuickPresetsSection
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }

            Spacer(minLength: 6)

            sidebarTaskPod
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
        }
    }

    private var engineStatusText: String {
        if let tab = controller.activeTab, tab.isDiskImage {
            return L("DMG · 只读挂载")
        }
        if controller.isInstallingEngine {
            return String(format: L("组件准备中 %ld%%"), Int(controller.engineInstallProgress * 100))
        } else if controller.isProbingEngine {
            return L("正在准备…")
        } else {
            switch controller.engineAvailability {
            case .available:
                return L("压缩与解压")
            case .notFound:
                return L("待安装组件")
            }
        }
    }

    private func sidebarFolderTreeSection(tab: ArchiveTabSession) -> some View {
        let stats = tab.summaryStats
        let rootCount = stats.fileCount + stats.folderCount
        return VStack(alignment: .leading, spacing: 2) {
            sidebarSectionLabel(L("包内目录树"))

            sidebarTreeRow(
                tab: tab,
                title: tab.isDiskImage ? (tab.dmgMountHandle?.volumeName ?? L("根目录")) : L("根目录"),
                symbol: "internaldrive",
                targetPath: "",
                depth: 0,
                trailingCount: rootCount
            )

            ForEach(tab.folderTreeItems) { item in
                let isSelected = tab.currentFolderPath == item.path && tab.searchQuery.isEmpty
                sidebarTreeRow(
                    tab: tab,
                    title: item.name,
                    symbol: isSelected ? "folder.fill" : "folder",
                    targetPath: item.path,
                    depth: item.depth + 1,
                    trailingCount: nil
                )
            }
        }
    }

    private func sidebarTreeRow(
        tab: ArchiveTabSession,
        title: String,
        symbol: String,
        targetPath: String,
        depth: Int,
        trailingCount: Int?
    ) -> some View {
        let isSelected = tab.currentFolderPath == targetPath && tab.searchQuery.isEmpty
        let isTargeted = uiState.targetedTreeFolderPath == targetPath && !tab.isReadOnly
        let shape = RoundedRectangle(cornerRadius: PrismLayout.sidebarRowCornerRadius, style: .continuous)

        return Button {
            tab.currentFolderPath = targetPath
            tab.searchQuery = ""
            tab.selectedEntryPaths.removeAll()
        } label: {
            HoverReader { hovering in
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)
                        .frame(width: 15)

                    Text(title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 4)

                    if let trailingCount, trailingCount > 0 {
                        Text("\(trailingCount)")
                            .font(PrismTypography.metadata.weight(.semibold).monospacedDigit())
                            .foregroundStyle(PrismColors.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(isSelected ? PrismColors.fillSecondaryPressed : PrismColors.fillSecondary))
                    }
                }
                .padding(.leading, CGFloat(8 + min(depth, 5) * 12))
                .padding(.trailing, 8)
                .padding(.vertical, 5)
                .background(
                    shape.fill(
                        isTargeted
                        ? PrismColors.statusInfoFill
                        : (isSelected ? PrismColors.fillSecondary : (hovering ? PrismColors.surfaceCardHover : Color.clear))
                    )
                )
                .overlay(
                    shape.strokeBorder(PrismColors.actionPrimary, lineWidth: isTargeted ? 1.5 : 0)
                )
                .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
        .onDrop(
            of: [ArchiveInternalDragPasteboard.pasteboardType.rawValue],
            isTargeted: Binding(
                get: { uiState.targetedTreeFolderPath == targetPath },
                set: { targeted in
                    if targeted && !tab.isReadOnly {
                        uiState.targetedTreeFolderPath = targetPath
                    } else if uiState.targetedTreeFolderPath == targetPath {
                        uiState.targetedTreeFolderPath = nil
                    }
                }
            )
        ) { providers in
            guard !tab.isReadOnly else { return false }
            return ArchiveInternalDragPasteboard.decode(from: providers) { payload in
                guard let payload, payload.tabID == tab.id else { return }
                let moved = controller.stageMove(
                    paths: payload.entryPaths,
                    intoFolder: targetPath,
                    targetNodeKind: .folder,
                    tabID: tab.id
                )
                if moved {
                    let folderLabel = targetPath.isEmpty ? L("根目录") : (targetPath as NSString).lastPathComponent
                    controller.statusToast = ArchiveToastMessage(
                        message: String(format: L("已暂存移动 %ld 项到“%@”，按 ⌘S 保存后生效"), payload.entryPaths.count, folderLabel),
                        symbol: "folder.badge.plus",
                        tone: .info
                    )
                }
            }
        }
    }

    private var sidebarQuickPresetsSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(L("快捷投递预设"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textTertiary)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        uiState.presetsCollapsed.toggle()
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text(uiState.presetsCollapsed ? L("展开") : L("收起"))
                        Image(systemName: uiState.presetsCollapsed ? "chevron.down" : "chevron.up")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textTertiary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 2)

            if !uiState.presetsCollapsed {
                ForEach(configStore.config.archive.extractPresets) { preset in
                    ArchiveSidebarPresetRow(
                        title: preset.name,
                        symbol: presetSymbol(for: preset),
                        isHovered: uiState.hoveredPresetID == "e:\(preset.id)",
                        isDropTargeted: uiState.targetedPresetID == "extract:\(preset.id)",
                        onTap: {
                            guard let tab = controller.activeTab, tab.archiveURL != nil else { return }
                            let paths = tab.selectedEntryPaths.isEmpty ? nil : Array(tab.selectedEntryPaths)
                            if preset.destinationMode == .askEachTime {
                                windowController.presentExtractFolderPanel(for: tab, entryPaths: paths)
                            } else {
                                Task { await controller.extractEntries(tabID: tab.id, entryPaths: paths, to: nil, preset: preset) }
                            }
                        },
                        onHoverChanged: { hovered in
                            let key = "e:\(preset.id)"
                            uiState.hoveredPresetID = hovered ? key : (uiState.hoveredPresetID == key ? nil : uiState.hoveredPresetID)
                        }
                    )
                    .onDrop(of: [.fileURL], isTargeted: presetDropBinding(key: "extract:\(preset.id)")) { providers in
                        handleExtractPresetDrop(providers: providers, preset: preset)
                    }
                }

                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)

                ForEach(configStore.config.archive.compressPresets) { preset in
                    ArchiveSidebarPresetRow(
                        title: preset.name,
                        symbol: compressPresetSymbol(for: preset),
                        isHovered: uiState.hoveredPresetID == "c:\(preset.id)",
                        isDropTargeted: uiState.targetedPresetID == "compress:\(preset.id)",
                        onTap: {
                            guard let tab = controller.activeTab, !tab.isReadOnly else { return }
                            tab.selectedFormat = preset.format
                            tab.compressionLevel = preset.compressionLevel
                            tab.splitSize = preset.splitVolumeSpec
                            tab.encryptHeaders = preset.encryptHeaders
                            tab.excludeSystemHiddenFiles = preset.excludeSystemHiddenFiles
                            uiState.isInspectorPresented = true
                            uiState.inspectorTab = .packaging
                        },
                        onHoverChanged: { hovered in
                            let key = "c:\(preset.id)"
                            uiState.hoveredPresetID = hovered ? key : (uiState.hoveredPresetID == key ? nil : uiState.hoveredPresetID)
                        }
                    )
                    .onDrop(of: [.fileURL], isTargeted: presetDropBinding(key: "compress:\(preset.id)")) { providers in
                        handlePresetDrop(providers: providers) { urls in
                            let res = await controller.runSilentCompress(items: urls, preset: preset)
                            if case .failure(let err) = res {
                                if case ArchiveEngineError.passwordRequired = err {
                                    controller.openNewDraftTab(prefilledFiles: urls, preset: preset)
                                } else {
                                    controller.saveErrorMessage = err.localizedDescription
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func handleExtractPresetDrop(providers: [NSItemProvider], preset: ArchiveExtractPreset) -> Bool {
        handlePresetDrop(providers: providers) { urls in
            var standardArchives: [URL] = []
            var dmgURLs: [URL] = []
            var excludedURLs: [URL] = []
            for url in urls {
                if ArchiveFormat.isExcludedSoftwareOrContainer(url) {
                    excludedURLs.append(url)
                } else if let fmt = ArchiveFormat.detect(from: url) {
                    if fmt.isDiskImage {
                        dmgURLs.append(url)
                    } else {
                        standardArchives.append(url)
                    }
                }
            }
            if !excludedURLs.isEmpty {
                let first = excludedURLs[0].lastPathComponent
                controller.statusToast = ArchiveToastMessage(
                    message: String(format: L("“%@”属于软件或文档容器，不支持解压；如需打包请拖到下方“打包预设”。"), first),
                    symbol: "nosign",
                    tone: .warning
                )
            }
            if !dmgURLs.isEmpty {
                for url in dmgURLs {
                    controller.openArchive(url: url)
                }
                controller.statusToast = ArchiveToastMessage(
                    message: L("已改为在智能工作台中挂载打开 .dmg 镜像"),
                    symbol: "opticaldiscdrive.fill",
                    tone: .info
                )
            }
            guard !standardArchives.isEmpty else {
                if excludedURLs.isEmpty && dmgURLs.isEmpty {
                    controller.saveErrorMessage = L("请拖入 7z、ZIP、RAR 等支持的压缩包文件")
                }
                return
            }
            for url in standardArchives {
                let res = await controller.runSilentExtract(archiveURL: url, preset: preset)
                if case .failure(let err) = res {
                    if case ArchiveEngineError.softwareArchiveRequiresWorkbench = err {
                        controller.openArchive(url: url)
                        controller.statusToast = ArchiveToastMessage(
                            message: L("检测到压缩包内含 macOS 应用，已打开工作台引导安装"),
                            symbol: "app.badge.checkmark",
                            tone: .info
                        )
                    } else {
                        controller.saveErrorMessage = err.localizedDescription
                    }
                }
            }
        }
    }

    private func sidebarSectionLabel(_ title: String) -> some View {
        Text(title)
            .font(PrismTypography.metadataEmphasis)
            .foregroundStyle(PrismColors.textTertiary)
            .padding(.horizontal, 8)
            .padding(.bottom, 2)
    }

    private func sidebarTabTitle(for tab: ArchiveTabSession) -> String {
        if tab.archiveURL != nil { return tab.title }
        let untitledTabs = controller.tabs.filter { $0.archiveURL == nil }
        guard untitledTabs.count > 1,
              let idx = untitledTabs.firstIndex(where: { $0.id == tab.id }),
              idx > 0
        else {
            return tab.title
        }
        return "\(tab.title) \(idx + 1)"
    }

    private func presetDropBinding(key: String) -> Binding<Bool> {
        Binding(
            get: { uiState.targetedPresetID == key },
            set: { targeted in
                if targeted {
                    uiState.targetedPresetID = key
                } else if uiState.targetedPresetID == key {
                    uiState.targetedPresetID = nil
                }
            }
        )
    }

    private func compressPresetSymbol(for preset: ArchiveCompressPreset) -> String {
        if preset.encryptHeaders { return "lock.doc" }
        if !preset.splitVolumeSpec.isEmpty { return "square.split.2x1" }
        return "shippingbox"
    }

    private func presetSymbol(for preset: ArchiveExtractPreset) -> String {
        switch preset.destinationMode {
        case .sameFolderSmart: "arrow.up.bin"
        case .desktop: "desktopcomputer"
        case .downloads: "arrow.down.circle"
        case .askEachTime, .custom: "folder.badge.plus"
        }
    }

    private var sidebarTaskPod: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            if controller.isInstallingEngine {
                HStack {
                    Text(L("正在安装归档组件…"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textPrimary)
                    Spacer()
                    Text("\(Int(controller.engineInstallProgress * 100))%")
                        .font(PrismTypography.numbers(11.5, weight: .semibold))
                        .foregroundStyle(PrismColors.statusInfoText)
                }
                ProgressView(value: controller.engineInstallProgress)
                    .tint(PrismColors.actionPrimary)
            } else if case .notFound = controller.engineAvailability, !controller.isProbingEngine {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.statusCheckText)
                    Text(L("尚未安装归档组件"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textPrimary)
                }
                Text(controller.engineInstallError ?? L("首次使用需安装归档组件以浏览和创建压缩包。"))
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(2)
                Button(L("一键安装")) {
                    Task { await controller.installOfficialEngine() }
                }
                .buttonStyle(.prism(.primary, size: .small))
            } else if let running = controller.tasks.first(where: { $0.status == .running }) {
                HStack {
                    Text("\(running.kind.title) · \(running.title)")
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int(running.progress * 100))%")
                        .font(PrismTypography.numbers(11.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                }
                if let file = running.currentFile {
                    Text(file)
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack(spacing: 8) {
                    ProgressView(value: running.progress)
                        .tint(PrismColors.actionPrimary)
                    Button(L("取消")) {
                        controller.cancelTask(id: running.id)
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }
            } else if let recent = controller.tasks.first {
                let isSucceeded = recent.status == .succeeded
                let isCancelled = recent.status == .cancelled
                HStack(spacing: 6) {
                    Image(systemName: isSucceeded ? "checkmark.circle.fill" : (isCancelled ? "xmark.circle.fill" : "exclamationmark.triangle.fill"))
                        .font(.system(size: 12))
                        .foregroundStyle(isSucceeded ? PrismColors.statusSafeText : (isCancelled ? PrismColors.textTertiary : PrismColors.statusDangerText))
                    Text(recent.title)
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                    Spacer()
                }
                if case .failed(let msg) = recent.status {
                    Text(msg)
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.statusDangerText)
                        .lineLimit(2)
                } else if let out = recent.outputURL {
                    Button(L("访达")) {
                        NSWorkspace.shared.activateFileViewerSelecting([out])
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            } else {
                HStack(spacing: 6) {
                    if controller.isProbingEngine {
                        ProgressView().controlSize(.mini)
                    } else {
                        Circle().fill(PrismColors.statusSafeText).frame(width: 7, height: 7)
                    }
                    Text(controller.isProbingEngine ? L("正在准备…") : L("拖入文件或压缩包即可开始"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Right Main Canvas

    @ViewBuilder
    private var mainWorkspace: some View {
        if let tab = controller.activeTab {
            ActiveArchiveCanvasHostView(
                tab: tab,
                controller: controller,
                configStore: configStore,
                windowController: windowController,
                uiState: uiState,
                searchFocused: $searchFocused
            )
        } else {
            PrismHeroStage(
                symbol: "doc.zipper",
                tint: .indigo,
                title: L("压缩与解压工作台"),
                subtitle: L("拖拽压缩包到此预览、局部提取或加密打包，支持 7z、ZIP、RAR、TAR、TGZ 等主流格式"),
                highlights: [
                    PrismHeroHighlight(symbol: "eye", text: L("空格快速预览")),
                    PrismHeroHighlight(symbol: "lock.shield", text: L("AES-256 加密")),
                    PrismHeroHighlight(symbol: "arrow.up.bin", text: L("智能防覆盖解压")),
                ],
                primaryTitle: L("打开"),
                primarySymbol: "folder",
                primaryAction: { windowController.presentOpenPanel() },
                secondaryTitle: L("新建归档"),
                secondaryAction: { controller.openNewDraftTab() }
            ) {
                EmptyView()
            }
        }
    }

    private func handlePresetDrop(providers: [NSItemProvider], handler: @escaping @MainActor ([URL]) async -> Void) -> Bool {
        ArchiveDropHelper.extractFileURLs(from: providers) { urls in
            Task { @MainActor in
                await handler(urls)
            }
        }
        return true
    }
}

// MARK: - Top Document Tab Pill

private struct ArchiveDocumentTabPill: View {
    @ObservedObject var tab: ArchiveTabSession
    let displayTitle: String
    let isSelected: Bool
    let isHovered: Bool
    let canClose: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    let onHoverChanged: (Bool) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: tab.archiveURL == nil ? "doc.badge.plus" : (tab.isDiskImage ? "opticaldiscdrive" : "doc.zipper"))
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)

            Text(displayTitle)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 165)

            if tab.hasUnsavedChanges {
                Circle()
                    .fill(PrismColors.statusCheckText)
                    .frame(width: 6, height: 6)
            }

            if canClose && (isHovered || isSelected) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(PrismColors.textTertiary)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Color.clear))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("关闭标签"))
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, canClose && (isHovered || isSelected) ? 6 : 10)
        .frame(height: 28)
        .background(
            shape.fill(
                isSelected
                ? PrismColors.surfaceBase
                : (isHovered ? PrismColors.surfaceCardHover : Color.clear)
            )
        )
        .overlay(
            shape.strokeBorder(isSelected ? PrismColors.borderSubtle : Color.clear, lineWidth: 0.5)
        )
        .contentShape(shape)
        .onTapGesture(perform: onSelect)
        .onHover(perform: onHoverChanged)
        .contextMenu {
            if tab.isDiskImage {
                Button(L("挂载打开")) {
                    Task { await ArchiveController.shared.openDMGInFinder(tabID: tab.id) }
                }
                Button(L("卸载关闭")) {
                    Task { await ArchiveController.shared.ejectDMG(tabID: tab.id, closeTab: true) }
                }
                if let url = tab.archiveURL {
                    Divider()
                    Button(L("访达")) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    Button(L("删原 DMG"), role: .destructive) {
                        Task { await ArchiveController.shared.trashSourceDMG(tabID: tab.id) }
                    }
                }
            } else {
                Button(L("关闭标签"), action: onClose)
            }
        }
    }
}

private struct ArchiveSidebarPresetRow: View {
    let title: String
    let symbol: String
    let isHovered: Bool
    let isDropTargeted: Bool
    let onTap: () -> Void
    let onHoverChanged: (Bool) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismLayout.sidebarRowCornerRadius, style: .continuous)
        HStack(spacing: PrismSpacing.xSmall) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isDropTargeted || isHovered ? PrismColors.textPrimary : PrismColors.textSecondary)
                .frame(width: 16)
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isDropTargeted || isHovered ? PrismColors.textPrimary : PrismColors.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PrismSpacing.xSmall)
        .padding(.vertical, 5)
        .background(
            shape.fill(
                isDropTargeted
                ? PrismColors.statusInfoFill
                : (isHovered ? PrismColors.surfaceCardHover : Color.clear)
            )
        )
        .overlay(
            shape.strokeBorder(PrismColors.actionPrimary, lineWidth: isDropTargeted ? 1.5 : 0)
        )
        .contentShape(shape)
        .onTapGesture(perform: onTap)
        .onHover(perform: onHoverChanged)
    }
}

// MARK: - Active Tab Workspace (Unified Canvas + Right Inspector)

private struct ActiveArchiveCanvasHostView: View {
    @ObservedObject var tab: ArchiveTabSession
    @ObservedObject var controller: ArchiveController
    @ObservedObject var configStore: ConfigStore
    let windowController: ArchiveWindowController
    @ObservedObject var uiState: ArchiveWorkbenchUIState
    var searchFocused: FocusState<Bool>.Binding

    @StateObject private var stageState = ArchiveSoftwareStageUIState()
    @StateObject private var dragMoveState = ArchiveDragMoveUIState()
    @Environment(\.colorScheme) private var colorScheme

    private var isEmptyNewDraft: Bool {
        tab.archiveURL == nil && tab.effectiveEntries.isEmpty
    }

    private var showsStageCard: Bool {
        tab.hasSoftwareBanner && !tab.isLoading && tab.loadErrorMessage == nil
    }

    private var draftCount: Int {
        tab.draft.additions.count
            + tab.draft.deletions.count
            + tab.draft.renames.count
            + tab.draft.virtualFolders.count
            + (tab.parametersChangedFromInitial ? 1 : 0)
    }

    private var selectedTotalBytes: Int64 {
        let lookup = Dictionary(uniqueKeysWithValues: tab.displayNodes.map { ($0.fullPath, $0.uncompressedSize) })
        return tab.selectedEntryPaths.reduce(Int64(0)) { $0 + (lookup[$1] ?? 0) }
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 10) {
            unifiedTopBar

            PrismInspectorSplit(
                isPresented: $uiState.isInspectorPresented,
                inspectorWidth: 300,
                inlineMinWidth: 940
            ) {
                VStack(spacing: 10) {
                    if isEmptyNewDraft && !tab.isLoading {
                        dropOnboardingHero
                    } else {
                        if showsStageCard {
                            ArchiveSoftwareStageCard(
                                tab: tab,
                                controller: controller,
                                windowController: windowController,
                                stageState: stageState,
                                palette: palette
                            )
                        }
                        flatFileTableCard
                    }
                }
                .padding(.trailing, uiState.isInspectorPresented ? 10 : 0)
            } inspector: {
                ArchiveInspectorView(
                    tab: tab,
                    controller: controller,
                    windowController: windowController,
                    activeTab: $uiState.inspectorTab,
                    draftCount: draftCount,
                    onAddFiles: {
                        windowController.presentAddFilesPanel(for: tab.id, intoFolder: tab.currentFolderPath)
                    },
                    onNewFolder: {
                        uiState.newFolderName = ""
                        uiState.showNewFolderSheet = true
                    },
                    onClose: {
                        uiState.isInspectorPresented = false
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .overlay(
            RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                .strokeBorder(
                    dragMoveState.hoverDiversionIsDMG ? PrismColors.statusInfoText : PrismColors.actionPrimary,
                    lineWidth: uiState.isDropTargeted ? 2 : 0
                )
                .padding(12)
                .allowsHitTesting(false)
        )
        .onDrop(of: [.fileURL], isTargeted: Binding(
            get: { uiState.isDropTargeted },
            set: { targeted in
                uiState.isDropTargeted = targeted
                if !targeted {
                    dragMoveState.hoverDiversionMessage = nil
                    dragMoveState.hoverDiversionIsDMG = false
                    dragMoveState.hoverDiversionIsWarning = false
                }
            }
        )) { providers in
            handleCanvasDrop(providers: providers)
        }
        .sheet(isPresented: Binding(
            get: { tab.needsPassword },
            set: { if !$0 { tab.needsPassword = false } }
        )) {
            passwordSheet
        }
        .sheet(isPresented: Binding(
            get: { tab.pendingSLAText != nil },
            set: { if !$0 { tab.pendingSLAText = nil } }
        )) {
            if let sla = tab.pendingSLAText {
                ArchiveDMGSLASheet(
                    imageName: tab.title,
                    licenseText: sla,
                    onDisagree: {
                        tab.pendingSLAText = nil
                        _ = controller.closeTab(id: tab.id, force: true)
                    },
                    onAgree: {
                        Task { await controller.acceptSLAAndReload(tabID: tab.id) }
                    }
                )
            }
        }
        .sheet(item: $tab.installConflictPrompt) { prompt in
            ArchiveAppInstallConflictSheet(
                prompt: prompt,
                onResolve: { dest, resolution, quit in
                    Task {
                        await controller.performAppInstall(
                            tabID: tab.id,
                            appInfo: prompt.appInfo,
                            destinationDir: dest,
                            resolution: resolution,
                            quitIfRunning: quit
                        )
                    }
                },
                onCancel: { tab.installConflictPrompt = nil }
            )
        }
        .sheet(item: $tab.appDetailSheet) { info in
            ArchiveAppInspectorSheet(
                info: info,
                onClose: { tab.appDetailSheet = nil },
                onInstall: {
                    tab.appDetailSheet = nil
                    Task { await controller.initiateAppInstall(tabID: tab.id, appRelativePath: info.relativePath) }
                }
            )
        }
        .sheet(item: $tab.pkgPayloadSheet) { pkgState in
            ArchivePkgPayloadSheet(
                state: pkgState,
                stageState: stageState,
                onClose: { tab.pkgPayloadSheet = nil }
            )
        }
        .sheet(isPresented: $uiState.showRenameSheet) {
            renameSheet
        }
        .sheet(isPresented: $uiState.showNewFolderSheet) {
            newFolderSheet
        }
    }

    // MARK: - Unified Top Bar (Breadcrumbs + Badge + Search + Drafts + Inspector + Overflow + 1 Primary CTA)

    private var unifiedTopBar: some View {
        let formatBadgeColor: Color = tab.isDiskImage
            ? PrismColors.statusInfoText
            : (tab.isReadOnly ? PrismColors.statusCheckText : PrismColors.statusNeutralText)

        return HStack(spacing: 8) {
            // Breadcrumbs
            HStack(spacing: 4) {
                breadcrumbDropButton(
                    title: tab.isDiskImage ? (tab.dmgMountHandle?.volumeName ?? L("根目录")) : L("根目录"),
                    icon: "internaldrive",
                    targetPath: "",
                    isCurrent: tab.currentFolderPath.isEmpty
                )

                let parts = tab.currentFolderPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                ForEach(Array(parts.enumerated()), id: \.offset) { idx, part in
                    let segmentPath = parts.prefix(idx + 1).joined(separator: "/")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textTertiary)
                    breadcrumbDropButton(title: part, icon: nil, targetPath: segmentPath, isCurrent: idx == parts.count - 1)
                }

                Button {
                    uiState.isInspectorPresented = true
                    uiState.inspectorTab = .packaging
                } label: {
                    PrismBadgePill(
                        text: tab.isDiskImage
                            ? L("DMG · 只读挂载")
                            : "\(tab.selectedFormat.displayName) · \(tab.capability.badgeText)",
                        textColor: formatBadgeColor,
                        bgTint: formatBadgeColor
                    )
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            }
            .lineLimit(1)

            Spacer(minLength: 6)

            if !isEmptyNewDraft {
                PrismSearchField(
                    text: $tab.searchQuery,
                    placeholder: L("搜索包内文件…"),
                    shortcutHint: "⌘F",
                    focus: searchFocused
                )
                .frame(minWidth: 110, idealWidth: 176, maxWidth: 210)
            }

            if draftCount > 0 {
                Button {
                    uiState.isInspectorPresented = true
                    uiState.inspectorTab = .drafts
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(PrismColors.statusCheckText)
                            .frame(width: 6, height: 6)
                        Text(String(format: L("草稿 %ld"), draftCount))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    }
                    .foregroundStyle(PrismColors.statusCheckText)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Capsule().fill(PrismColors.statusCheckFill))
                    .overlay(Capsule().strokeBorder(PrismColors.statusCheckText.opacity(0.24), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    uiState.isInspectorPresented.toggle()
                }
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.prism(uiState.isInspectorPresented ? .soft : .quiet, width: .square))
            .help(L("切换右侧检查器"))
            .accessibilityLabel(L("切换右侧检查器"))

            overflowMenu

            primaryTopBarCTA
        }
        .frame(height: 34)
    }

    private var overflowMenu: some View {
        Menu {
            Button(L("打开")) { windowController.presentOpenPanel() }
            if tab.isDiskImage {
                Divider()
                Button(L("挂载打开")) {
                    Task { await controller.openDMGInFinder(tabID: tab.id) }
                }
                Button(L("提取全部")) {
                    windowController.presentExtractFolderPanel(for: tab, entryPaths: nil)
                }
                Button(L("卸载关闭")) {
                    Task { await controller.ejectDMG(tabID: tab.id, closeTab: true) }
                }
                Divider()
                Button(L("删原 DMG"), role: .destructive) {
                    Task { await controller.trashSourceDMG(tabID: tab.id) }
                }
            } else {
                if !tab.isReadOnly {
                    Button(L("添加文件")) {
                        windowController.presentAddFilesPanel(for: tab.id, intoFolder: tab.currentFolderPath)
                    }
                    Button(L("新建目录")) {
                        uiState.newFolderName = ""
                        uiState.showNewFolderSheet = true
                    }
                }
                if tab.archiveURL != nil {
                    Divider()
                    Button(L("解压到")) {
                        let paths = tab.selectedEntryPaths.isEmpty ? nil : Array(tab.selectedEntryPaths)
                        windowController.presentExtractFolderPanel(for: tab, entryPaths: paths)
                    }
                    Button(L("校验")) {
                        Task { await controller.testTabArchive(id: tab.id) }
                    }
                    Button(L("另存为")) {
                        windowController.triggerSave(for: tab, forceSaveAs: true)
                    }
                }
                if tab.hasUnsavedChanges {
                    Divider()
                    Button(L("放弃改动"), role: .destructive) {
                        controller.discardDraftChanges(tabID: tab.id)
                    }
                }
            }
            Divider()
            Button(L("系统设置")) {
                windowController.onOpenSettings?()
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PrismColors.textSecondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(PrismColors.fillSecondary))
                .overlay(Circle().strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("更多归档操作"))
    }

    @ViewBuilder
    private var primaryTopBarCTA: some View {
        if tab.isDiskImage {
            if let app = tab.activeHeroApp, tab.lastInstalledAppURL == nil {
                Button {
                    Task { await controller.initiateAppInstall(tabID: tab.id, appRelativePath: app.relativePath) }
                } label: {
                    Label(L("一键安装"), systemImage: "arrow.down.app.fill")
                }
                .buttonStyle(.prism(.primary))
            } else {
                Button {
                    windowController.presentExtractFolderPanel(for: tab, entryPaths: nil)
                } label: {
                    Label(L("提取全部"), systemImage: "arrow.up.bin.fill")
                }
                .buttonStyle(.prism(.primary))
            }
        } else if tab.archiveURL != nil {
            // Split primary pill: left = default extract, right = destination presets menu
            HStack(spacing: 0) {
                Button {
                    let paths = tab.selectedEntryPaths.isEmpty ? nil : Array(tab.selectedEntryPaths)
                    if configStore.config.archive.defaultExtractDestinationMode == .askEachTime {
                        windowController.presentExtractFolderPanel(for: tab, entryPaths: paths)
                    } else {
                        Task { await controller.extractEntries(tabID: tab.id, entryPaths: paths, to: nil, preset: nil) }
                    }
                } label: {
                    Label(
                        tab.selectedEntryPaths.isEmpty ? L("智能解压") : L("解压选中"),
                        systemImage: "arrow.up.bin.fill"
                    )
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(PrismColors.onActionPrimary)
                    .padding(.leading, 13)
                    .padding(.trailing, 9)
                    .frame(height: 30)
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(PrismColors.onActionPrimary.opacity(0.28))
                    .frame(width: 1, height: 16)

                Menu {
                    ForEach(configStore.config.archive.extractPresets) { preset in
                        Button(preset.name) {
                            let paths = tab.selectedEntryPaths.isEmpty ? nil : Array(tab.selectedEntryPaths)
                            if preset.destinationMode == .askEachTime {
                                windowController.presentExtractFolderPanel(for: tab, entryPaths: paths)
                            } else {
                                Task { await controller.extractEntries(tabID: tab.id, entryPaths: paths, to: nil, preset: preset) }
                            }
                        }
                    }
                    Divider()
                    Button(L("选择目标文件夹…")) {
                        let paths = tab.selectedEntryPaths.isEmpty ? nil : Array(tab.selectedEntryPaths)
                        windowController.presentExtractFolderPanel(for: tab, entryPaths: paths)
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(PrismColors.onActionPrimary)
                        .frame(width: 26, height: 30)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .background(Capsule().fill(PrismColors.actionPrimary))
        } else {
            Button {
                windowController.triggerSave(for: tab, forceSaveAs: false)
            } label: {
                Label(L("打包保存"), systemImage: "shippingbox.fill")
            }
            .buttonStyle(.prism(.primary))
        }
    }

    // MARK: - Empty Drop Hero

    private var dropOnboardingHero: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return PrismHeroStage(
            symbol: "doc.zipper",
            tint: PrismColors.textPrimary,
            title: L("拖拽压缩包到此浏览，或拖入文件开始打包"),
            subtitle: L("支持 7z、ZIP、RAR、TAR、TGZ、TXZ、XZ、ISO 等主流格式"),
            highlights: [
                PrismHeroHighlight(symbol: "eye", text: L("空格快速预览")),
                PrismHeroHighlight(symbol: "lock.shield", text: L("AES-256 加密")),
                PrismHeroHighlight(symbol: "pencil.and.outline", text: L("暂存改完再保存")),
            ],
            primaryTitle: L("添加文件"),
            primarySymbol: "plus.circle.fill",
            primaryAction: { windowController.presentAddFilesPanel(for: tab.id, intoFolder: "") },
            secondaryTitle: L("打开归档"),
            secondaryAction: { windowController.presentOpenPanel() }
        ) {
            EmptyView()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(PrismColors.surfaceCard))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Flat File Table Card (with Floating Multi-Select Dock)

    private var flatFileTableCard: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                if tab.isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(L("正在解析压缩包目录…"))
                            .font(PrismTypography.body)
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let err = tab.loadErrorMessage {
                    VStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                            .fill(PrismColors.statusDangerFill)
                            .frame(width: 44, height: 44)
                            .overlay {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(PrismColors.statusDangerText)
                            }
                        Text(err)
                            .font(PrismTypography.body)
                            .foregroundStyle(PrismColors.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                        Button(L("重新加载")) {
                            Task { await controller.reloadTab(id: tab.id) }
                        }
                        .buttonStyle(.prism(.primary, size: .small))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    tableColumnHeader
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                    if tab.displayNodes.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: tab.searchQuery.isEmpty ? "folder" : "magnifyingglass")
                                .font(.system(size: 28))
                                .foregroundStyle(PrismColors.textTertiary)
                            Text(tab.searchQuery.isEmpty ? L("此文件夹为空") : L("没有匹配的条目"))
                                .font(PrismTypography.body.weight(.medium))
                                .foregroundStyle(PrismColors.textSecondary)
                            if !tab.searchQuery.isEmpty {
                                Button(L("清除筛选")) {
                                    tab.searchQuery = ""
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(tab.displayNodes) { node in
                                    ArchiveFileRowView(
                                        tab: tab,
                                        node: node,
                                        isSelected: tab.selectedEntryPaths.contains(node.fullPath),
                                        isHovered: uiState.hoveredRowPath == node.fullPath,
                                        hasAnySelection: !tab.selectedEntryPaths.isEmpty,
                                        isReadOnly: tab.isReadOnly,
                                        canExtract: tab.archiveURL != nil,
                                        showFullPath: !tab.searchQuery.isEmpty,
                                        isLast: node.id == tab.displayNodes.last?.id,
                                        stageState: stageState,
                                        dragMoveState: dragMoveState,
                                        onToggleCheck: {
                                            if tab.selectedEntryPaths.contains(node.fullPath) {
                                                tab.selectedEntryPaths.remove(node.fullPath)
                                            } else {
                                                tab.selectedEntryPaths.insert(node.fullPath)
                                            }
                                        },
                                        onSelect: { cmdPressed in
                                            if cmdPressed {
                                                if tab.selectedEntryPaths.contains(node.fullPath) {
                                                    tab.selectedEntryPaths.remove(node.fullPath)
                                                } else {
                                                    tab.selectedEntryPaths.insert(node.fullPath)
                                                }
                                            } else {
                                                tab.selectedEntryPaths = [node.fullPath]
                                                uiState.inspectorTab = .details
                                                uiState.isInspectorPresented = true
                                            }
                                        },
                                        onDoubleClick: {
                                            switch node.nodeKind {
                                            case .macAppBundle:
                                                tab.selectedEntryPaths = [node.fullPath]
                                                stageState.doubleClickPopoverPath = node.fullPath
                                            case .macInstallerPackage:
                                                Task { await controller.runPkgInstaller(tabID: tab.id, pkgRelativePath: node.fullPath) }
                                            case .applicationsSymlink:
                                                NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
                                            case .folder:
                                                tab.currentFolderPath = node.fullPath
                                                tab.searchQuery = ""
                                                tab.selectedEntryPaths.removeAll()
                                            case .file:
                                                tab.selectedEntryPaths = [node.fullPath]
                                                windowController.previewSelectedEntries(in: tab)
                                            }
                                        },
                                        onPreview: {
                                            tab.selectedEntryPaths = [node.fullPath]
                                            windowController.previewSelectedEntries(in: tab)
                                        },
                                        onExtract: {
                                            windowController.presentExtractFolderPanel(for: tab, entryPaths: [node.fullPath])
                                        },
                                        onInstallApp: {
                                            Task { await controller.initiateAppInstall(tabID: tab.id, appRelativePath: node.fullPath) }
                                        },
                                        onTryRunApp: {
                                            Task { await controller.trialRunApp(tabID: tab.id, appRelativePath: node.fullPath) }
                                        },
                                        onInspectApp: {
                                            if let info = tab.detectedApps.first(where: { $0.relativePath == node.fullPath }) {
                                                tab.appDetailSheet = info
                                            } else if let local = node.localFileURL {
                                                tab.appDetailSheet = ArchiveAppBundleInspector.inspectLocalAppBundle(
                                                    at: local,
                                                    relativePath: node.fullPath,
                                                    isFromDiskImage: tab.isDiskImage
                                                )
                                            }
                                        },
                                        onShowAppContents: {
                                            stageState.doubleClickPopoverPath = nil
                                            Task { await controller.expandAppBundleContents(appPath: node.fullPath, tabID: tab.id) }
                                        },
                                        onRunInstaller: {
                                            Task { await controller.runPkgInstaller(tabID: tab.id, pkgRelativePath: node.fullPath) }
                                        },
                                        onInspectPkg: {
                                            Task { await controller.inspectPkgPayload(tabID: tab.id, pkgRelativePath: node.fullPath) }
                                        },
                                        onRename: {
                                            uiState.renameTargetPath = node.fullPath
                                            uiState.renameNewName = node.name
                                            uiState.showRenameSheet = true
                                        },
                                        onDelete: {
                                            controller.stageDeletions([node.fullPath], tabID: tab.id)
                                        },
                                        onHoverChanged: { hovered in
                                            uiState.hoveredRowPath = hovered ? node.fullPath : (uiState.hoveredRowPath == node.fullPath ? nil : uiState.hoveredRowPath)
                                        },
                                        controller: controller
                                    )
                                }
                            }
                            .padding(.bottom, tab.selectedEntryPaths.isEmpty ? 4 : 58)
                        }
                    }
                }
            }

            if !tab.selectedEntryPaths.isEmpty && !tab.isLoading && tab.loadErrorMessage == nil {
                floatingSelectionDock
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: tab.selectedEntryPaths.isEmpty)
        .background(shape.fill(PrismColors.surfaceCard))
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private var floatingSelectionDock: some View {
        let count = tab.selectedEntryPaths.count
        return HStack(spacing: 6) {
            Text(String(format: L("已选 %ld 项 · %@"), count, ByteCountFormatter.string(fromByteCount: selectedTotalBytes, countStyle: .file)))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(PrismColors.textPrimary)
                .padding(.leading, 6)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(width: 1, height: 16)
                .padding(.horizontal, 2)

            Button {
                windowController.previewSelectedEntries(in: tab)
            } label: {
                Label(L("预览"), systemImage: "eye")
            }
            .buttonStyle(.prism(.quiet, size: .small))

            if tab.archiveURL != nil {
                Button {
                    windowController.presentExtractFolderPanel(for: tab, entryPaths: Array(tab.selectedEntryPaths))
                } label: {
                    Label(L("解压选中"), systemImage: "arrow.up.bin.fill")
                }
                .buttonStyle(.prism(.primary, size: .small))
            }

            if count == 1 && !tab.isReadOnly, let path = tab.selectedEntryPaths.first {
                Button {
                    uiState.renameTargetPath = path
                    uiState.renameNewName = (path as NSString).lastPathComponent
                    uiState.showRenameSheet = true
                } label: {
                    Label(L("重命名"), systemImage: "pencil")
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }

            if !tab.isReadOnly {
                Button {
                    controller.stageDeletions(tab.selectedEntryPaths, tabID: tab.id)
                } label: {
                    Label(L("删除"), systemImage: "trash")
                        .foregroundStyle(PrismColors.statusDangerText)
                }
                .buttonStyle(.prism(.soft, size: .small))
            }

            Button {
                tab.selectedEntryPaths.removeAll()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .accessibilityLabel(L("取消选择"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Capsule().fill(PrismColors.surfaceRaised))
        .overlay(Capsule().strokeBorder(PrismColors.borderStrong, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.14), radius: 14, y: 5)
    }

    private func breadcrumbDropButton(title: String, icon: String?, targetPath: String, isCurrent: Bool) -> some View {
        let isTargeted = dragMoveState.targetedBreadcrumbPath == targetPath && !isCurrent && !tab.isReadOnly
        return Button {
            tab.currentFolderPath = targetPath
            tab.searchQuery = ""
            tab.selectedEntryPaths.removeAll()
        } label: {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(isTargeted ? PrismColors.textPrimary : (isCurrent ? PrismColors.textPrimary : PrismColors.textSecondary))
            .padding(.horizontal, isTargeted ? 7 : 3)
            .padding(.vertical, 2)
            .background(Capsule().fill(isTargeted ? PrismColors.fillSecondaryHover : Color.clear))
            .overlay(Capsule().strokeBorder(isTargeted ? PrismColors.actionPrimary : Color.clear, lineWidth: 1.25))
        }
        .buttonStyle(.plain)
        .onDrop(
            of: [ArchiveInternalDragPasteboard.pasteboardType.rawValue],
            isTargeted: Binding(
                get: { dragMoveState.targetedBreadcrumbPath == targetPath },
                set: { targeted in
                    if targeted && !isCurrent && !tab.isReadOnly {
                        dragMoveState.targetedBreadcrumbPath = targetPath
                    } else if dragMoveState.targetedBreadcrumbPath == targetPath {
                        dragMoveState.targetedBreadcrumbPath = nil
                    }
                }
            )
        ) { providers in
            guard !isCurrent && !tab.isReadOnly else { return false }
            return ArchiveInternalDragPasteboard.decode(from: providers) { payload in
                guard let payload, payload.tabID == tab.id else { return }
                let moved = controller.stageMove(
                    paths: payload.entryPaths,
                    intoFolder: targetPath,
                    targetNodeKind: .folder,
                    tabID: tab.id
                )
                if moved {
                    let folderLabel = targetPath.isEmpty ? L("根目录") : (targetPath as NSString).lastPathComponent
                    controller.statusToast = ArchiveToastMessage(
                        message: String(format: L("已暂存移动 %ld 项到“%@”，按 ⌘S 保存后生效"), payload.entryPaths.count, folderLabel),
                        symbol: "folder.badge.plus",
                        tone: .info
                    )
                }
            }
        }
    }

    private var tableColumnHeader: some View {
        let allSelected = !tab.displayNodes.isEmpty && tab.displayNodes.allSatisfy { tab.selectedEntryPaths.contains($0.fullPath) }
        return HStack(spacing: 10) {
            Button {
                if allSelected {
                    tab.selectedEntryPaths.removeAll()
                } else {
                    tab.selectedEntryPaths = Set(tab.displayNodes.map(\.fullPath))
                }
            } label: {
                ArchiveCheckboxGlyph(checked: allSelected)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("全选"))

            sortHeaderButton(title: L("名称"), key: .name)
            Spacer()
            HStack(spacing: 8) {
                sortHeaderButton(title: L("原始大小"), key: .size)
                    .frame(width: 82, alignment: .trailing)
                Text(tab.isDiskImage ? L("类型") : L("压缩率"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)
                    .frame(width: 68, alignment: .trailing)
                sortHeaderButton(title: L("修改日期"), key: .modified)
                    .frame(width: 112, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(PrismColors.fillSecondary)
    }

    private func sortHeaderButton(title: String, key: ArchiveSortKey) -> some View {
        Button {
            if tab.sortKey == key {
                tab.sortAscending.toggle()
            } else {
                tab.sortKey = key
                tab.sortAscending = true
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if tab.sortKey == key {
                    Image(systemName: tab.sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                }
            }
            .font(PrismTypography.metadataEmphasis)
            .foregroundStyle(tab.sortKey == key ? PrismColors.textPrimary : PrismColors.textSecondary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Sheets & Drop Handling

    private var passwordSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    .fill(PrismColors.fillSecondary)
                    .frame(width: 34, height: 34)
                    .overlay(
                        RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    )
                    .overlay {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.isDiskImage ? L("解锁加密磁盘镜像") : L("输入压缩包密码"))
                        .font(PrismTypography.sectionTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(tab.passwordErrorMessage ?? String(format: L("打开“%@”需要密码。"), tab.title))
                        .font(PrismTypography.callout)
                        .foregroundStyle(tab.passwordErrorMessage == nil ? PrismColors.textSecondary : PrismColors.statusDangerText)
                }
            }
            SecureField(L("密码"), text: $uiState.passwordDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 290)
            if tab.isDiskImage {
                Text(L("密码仅通过 stdin 传给 hdiutil，不写入命令行参数"))
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textTertiary)
            }
            HStack {
                Spacer()
                Button(L("取消")) {
                    uiState.passwordDraft = ""
                    tab.needsPassword = false
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.prism(.secondary))
                Button(tab.isDiskImage ? L("解锁挂载") : L("解锁")) {
                    tab.password = uiState.passwordDraft
                    uiState.passwordDraft = ""
                    tab.needsPassword = false
                    Task { await controller.reloadTab(id: tab.id) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.prism(.primary))
                .disabled(uiState.passwordDraft.isEmpty)
            }
        }
        .padding(20)
        .background(PrismColors.surfaceBase)
        .onDisappear { uiState.passwordDraft = "" }
    }

    private var renameSheet: some View {
        let trimmedRename = uiState.renameNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 14) {
            Text(L("重命名条目"))
                .font(PrismTypography.sectionTitle)
                .foregroundStyle(PrismColors.textPrimary)
            TextField(L("新名称"), text: $uiState.renameNewName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
            HStack {
                Spacer()
                Button(L("取消")) { uiState.showRenameSheet = false }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.prism(.secondary))
                Button(L("确定")) {
                    controller.stageRename(oldPath: uiState.renameTargetPath, newName: trimmedRename, tabID: tab.id)
                    uiState.showRenameSheet = false
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.prism(.primary))
                .disabled(trimmedRename.isEmpty || trimmedRename.contains("/") || trimmedRename.contains("\\"))
            }
        }
        .padding(20)
        .background(PrismColors.surfaceBase)
    }

    private var newFolderSheet: some View {
        let trimmedFolder = uiState.newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 14) {
            Text(L("新建包内文件夹"))
                .font(PrismTypography.sectionTitle)
                .foregroundStyle(PrismColors.textPrimary)
            TextField(L("文件夹名称"), text: $uiState.newFolderName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
            HStack {
                Spacer()
                Button(L("取消")) { uiState.showNewFolderSheet = false }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.prism(.secondary))
                Button(L("创建")) {
                    controller.stageNewFolder(name: trimmedFolder, inFolder: tab.currentFolderPath, tabID: tab.id)
                    uiState.showNewFolderSheet = false
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.prism(.primary))
                .disabled(trimmedFolder.isEmpty || trimmedFolder.contains("/") || trimmedFolder.contains("\\"))
            }
        }
        .padding(20)
        .background(PrismColors.surfaceBase)
    }

    private func handleCanvasDrop(providers: [NSItemProvider]) -> Bool {
        ArchiveDropHelper.extractFileURLs(from: providers) { urls in
            Task { @MainActor in
                guard !urls.isEmpty else { return }
                let dmgURLs = urls.filter { $0.pathExtension.lowercased() == "dmg" }
                let nonDMGURLs = urls.filter { $0.pathExtension.lowercased() != "dmg" }

                for dmgURL in dmgURLs {
                    controller.openArchive(url: dmgURL)
                }
                guard !nonDMGURLs.isEmpty else { return }

                if tab.archiveURL == nil && tab.draft.isEmpty {
                    var archives: [URL] = []
                    var regular: [URL] = []
                    for url in nonDMGURLs {
                        if ArchiveFormat.detect(from: url) != nil {
                            archives.append(url)
                        } else {
                            regular.append(url)
                        }
                    }
                    for archiveURL in archives {
                        controller.openArchive(url: archiveURL)
                    }
                    if !regular.isEmpty {
                        controller.stageAdditions(regular, intoFolder: tab.currentFolderPath, tabID: tab.id)
                    }
                } else if !tab.isReadOnly {
                    controller.stageAdditions(nonDMGURLs, intoFolder: tab.currentFolderPath, tabID: tab.id)
                } else {
                    for url in nonDMGURLs where ArchiveFormat.detect(from: url) != nil {
                        controller.openArchive(url: url)
                    }
                }
            }
        }
        return true
    }
}

// MARK: - Checkbox Glyph

private struct ArchiveCheckboxGlyph: View {
    let checked: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        ZStack {
            shape
                .fill(checked ? PrismColors.actionPrimary : PrismColors.surfaceCard)
                .frame(width: 15, height: 15)
            shape
                .strokeBorder(checked ? PrismColors.actionPrimary : PrismColors.borderStrong, lineWidth: 1)
                .frame(width: 15, height: 15)
            if checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(PrismColors.onActionPrimary)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Clean File Row (No Permanent Empty Trailing Gutter)

private struct ArchiveFileRowView: View {
    @ObservedObject var tab: ArchiveTabSession
    let node: ArchiveDisplayNode
    let isSelected: Bool
    let isHovered: Bool
    let hasAnySelection: Bool
    let isReadOnly: Bool
    let canExtract: Bool
    let showFullPath: Bool
    let isLast: Bool
    @ObservedObject var stageState: ArchiveSoftwareStageUIState
    @ObservedObject var dragMoveState: ArchiveDragMoveUIState
    let onToggleCheck: () -> Void
    let onSelect: (_ commandPressed: Bool) -> Void
    let onDoubleClick: () -> Void
    let onPreview: () -> Void
    let onExtract: () -> Void
    let onInstallApp: () -> Void
    let onTryRunApp: () -> Void
    let onInspectApp: () -> Void
    let onShowAppContents: () -> Void
    let onRunInstaller: () -> Void
    let onInspectPkg: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    let onHoverChanged: (Bool) -> Void
    @ObservedObject var controller: ArchiveController

    private var isDropTargetedFolder: Bool {
        dragMoveState.targetedFolderPath == node.fullPath && node.nodeKind == .folder && !isReadOnly
    }

    private var isDropRejected: Bool {
        dragMoveState.rejectedFolderPath == node.fullPath
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: onToggleCheck) {
                    ArchiveCheckboxGlyph(checked: isSelected)
                        .opacity((isSelected || isHovered || hasAnySelection) ? 1 : 0)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(node.name)

                HStack(spacing: 8) {
                    rowIconView
                        .frame(width: 18, height: 18)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(node.name)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(node.nodeKind == .applicationsSymlink ? PrismColors.textSecondary : PrismColors.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if node.nodeKind == .macAppBundle {
                                statusTag(L("应用"), fg: PrismColors.statusInfoText, bg: PrismColors.statusInfoFill)
                            } else if node.nodeKind == .macInstallerPackage {
                                statusTag(L("安装器"), fg: PrismColors.statusCheckText, bg: PrismColors.statusCheckFill)
                            } else if node.nodeKind == .applicationsSymlink {
                                statusTag(L("系统替身"), fg: PrismColors.statusNeutralText, bg: PrismColors.statusNeutralFill)
                            }
                            if node.isEncrypted {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(PrismColors.statusCheckText)
                            }
                            if node.isStagedAddition {
                                statusTag(L("新增"), fg: PrismColors.statusSafeText, bg: PrismColors.statusSafeFill)
                            } else if node.isStagedRename {
                                statusTag(L("已改名"), fg: PrismColors.statusCheckText, bg: PrismColors.statusCheckFill)
                            }
                        }
                        if showFullPath {
                            Text(node.fullPath)
                                .font(PrismTypography.metadata)
                                .foregroundStyle(PrismColors.textSecondary)
                                .lineLimit(1)
                        } else if node.nodeKind == .applicationsSymlink {
                            Text("→ /Applications")
                                .font(PrismTypography.metadata)
                                .foregroundStyle(PrismColors.textTertiary)
                        }
                    }

                    Spacer(minLength: 8)

                    Text(sizeText)
                        .font(PrismTypography.numbers(11.5, weight: .regular))
                        .foregroundStyle(PrismColors.textSecondary)
                        .frame(width: 82, alignment: .trailing)

                    Text(tab.isDiskImage ? nodeTypeLabel : compressionRatioText)
                        .font(PrismTypography.numbers(11.5, weight: .regular))
                        .foregroundStyle(PrismColors.textSecondary)
                        .frame(width: 68, alignment: .trailing)

                    Text(node.modifiedAt.map { Self.dateFormatter.string(from: $0) } ?? "—")
                        .font(PrismTypography.numbers(11.5, weight: .regular))
                        .foregroundStyle(PrismColors.textSecondary)
                        .frame(width: 112, alignment: .trailing)
                }
                .contentShape(Rectangle())
                .overlay {
                    ArchiveDragSourceOverlay(
                        tabID: tab.id,
                        primaryNode: node,
                        dragItemsProvider: {
                            let chosenPaths: [String]
                            if tab.selectedEntryPaths.contains(node.fullPath) && tab.selectedEntryPaths.count > 1 {
                                chosenPaths = Array(tab.selectedEntryPaths)
                            } else {
                                chosenPaths = [node.fullPath]
                            }
                            let lookup = Dictionary(uniqueKeysWithValues: tab.displayNodes.map { ($0.fullPath, $0) })
                            return chosenPaths.compactMap { path in
                                let match = lookup[path]
                                return ArchiveFilePromiseItemPayload(
                                    tabID: tab.id,
                                    entryPath: path,
                                    fileName: (path as NSString).lastPathComponent,
                                    nodeKind: match?.nodeKind ?? (path == node.fullPath ? node.nodeKind : .file),
                                    isDirectory: match?.isDirectory ?? (path == node.fullPath ? node.isDirectory : false),
                                    isDiskImage: tab.isDiskImage
                                )
                            }
                        },
                        dragIconProvider: {
                            if let local = node.localFileURL {
                                return NSWorkspace.shared.icon(forFile: local.path)
                            }
                            switch node.nodeKind {
                            case .macAppBundle: return NSWorkspace.shared.icon(for: .applicationBundle)
                            case .macInstallerPackage: return NSWorkspace.shared.icon(for: .package)
                            case .folder, .applicationsSymlink: return NSWorkspace.shared.icon(for: .folder)
                            case .file: return NSWorkspace.shared.icon(for: .data)
                            }
                        },
                        onSelect: onSelect,
                        onDoubleClick: onDoubleClick
                    )
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: isDropTargetedFolder || isDropRejected ? PrismRadius.md : 0, style: .continuous)
                    .fill(rowBackgroundColor)
                    .padding(.horizontal, isDropTargetedFolder || isDropRejected ? 6 : 0)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    .strokeBorder(
                        isDropRejected ? PrismColors.statusDangerText : (isDropTargetedFolder ? PrismColors.actionPrimary : Color.clear),
                        style: StrokeStyle(lineWidth: 1.5, dash: isDropRejected ? [4, 3] : [])
                    )
                    .padding(.horizontal, 6)
                    .allowsHitTesting(false)
            )
            .popover(
                isPresented: Binding(
                    get: { stageState.doubleClickPopoverPath == node.fullPath },
                    set: { if !$0 && stageState.doubleClickPopoverPath == node.fullPath { stageState.doubleClickPopoverPath = nil } }
                ),
                arrowEdge: .bottom
            ) {
                ArchiveAppDoubleClickPopover(
                    node: node,
                    isFromDiskImage: tab.isDiskImage,
                    onInstall: {
                        stageState.doubleClickPopoverPath = nil
                        onInstallApp()
                    },
                    onTryRun: {
                        stageState.doubleClickPopoverPath = nil
                        onTryRunApp()
                    },
                    onExtractOnly: {
                        stageState.doubleClickPopoverPath = nil
                        onExtract()
                    },
                    onInspectInfo: {
                        stageState.doubleClickPopoverPath = nil
                        onInspectApp()
                    },
                    onShowContents: onShowAppContents
                )
            }
            .onDrop(
                of: [ArchiveInternalDragPasteboard.pasteboardType.rawValue],
                isTargeted: rowInternalDropTargeted,
                perform: handleInternalRowDrop
            )
            .onHover(perform: onHoverChanged)
            .contextMenu {
                switch node.nodeKind {
                case .macAppBundle:
                    Button(L("安装应用"), action: onInstallApp)
                    Button(L("试运行"), action: onTryRunApp)
                    Button(L("提取"), action: onExtract)
                    Button(L("签名详情"), action: onInspectApp)
                    Divider()
                    Button(L("显示包内容"), action: onShowAppContents)
                case .macInstallerPackage:
                    Button(L("运行安装"), action: onRunInstaller)
                    Button(L("安装清单"), action: onInspectPkg)
                    Button(L("提取"), action: onExtract)
                case .applicationsSymlink:
                    Button(L("打开目录")) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
                    }
                case .folder, .file:
                    if !node.isDirectory {
                        Button(L("空格快速预览"), action: onPreview)
                    }
                    if canExtract {
                        Button(tab.isDiskImage ? L("提取") : L("解压到"), action: onExtract)
                    }
                }
                if !isReadOnly {
                    Divider()
                    Button(L("重命名…"), action: onRename)
                    Button(L("删除"), role: .destructive, action: onDelete)
                }
            }

            if !isLast {
                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)
                    .padding(.horizontal, 14)
            }
        }
    }

    @ViewBuilder
    private var rowIconView: some View {
        if let local = node.localFileURL, node.nodeKind == .macAppBundle || node.nodeKind == .macInstallerPackage {
            Image(nsImage: NSWorkspace.shared.icon(forFile: local.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
        } else {
            switch node.nodeKind {
            case .macAppBundle:
                Image(systemName: "app.fill")
                    .font(.system(size: 13.5))
                    .foregroundStyle(PrismColors.textPrimary)
            case .macInstallerPackage:
                Image(systemName: "cube.box.fill")
                    .font(.system(size: 13.5))
                    .foregroundStyle(PrismColors.statusCheckText)
            case .applicationsSymlink:
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 13.5))
                    .foregroundStyle(PrismColors.textTertiary)
            case .folder, .file:
                Image(systemName: rowSymbol)
                    .font(.system(size: 13.5))
                    .foregroundStyle(node.isDirectory ? PrismColors.textPrimary : PrismColors.textSecondary)
            }
        }
    }

    private var rowInternalDropTargeted: Binding<Bool> {
        Binding(
            get: { dragMoveState.targetedFolderPath == node.fullPath || dragMoveState.rejectedFolderPath == node.fullPath },
            set: { targeted in
                if targeted {
                    if !isReadOnly && node.nodeKind == .folder {
                        dragMoveState.targetedFolderPath = node.fullPath
                        dragMoveState.rejectedFolderPath = nil
                    } else if !isReadOnly && (node.nodeKind == .macAppBundle || node.nodeKind == .macInstallerPackage) {
                        dragMoveState.rejectedFolderPath = node.fullPath
                        dragMoveState.rejectedReason = L("禁止拖入应用包")
                    }
                } else {
                    if dragMoveState.targetedFolderPath == node.fullPath { dragMoveState.targetedFolderPath = nil }
                    if dragMoveState.rejectedFolderPath == node.fullPath { dragMoveState.rejectedFolderPath = nil }
                }
            }
        )
    }

    private func handleInternalRowDrop(providers: [NSItemProvider]) -> Bool {
        guard !isReadOnly else { return false }
        if node.nodeKind == .macAppBundle || node.nodeKind == .macInstallerPackage {
            controller.statusToast = ArchiveToastMessage(
                message: L("不能将文件拖入 .app 应用或安装包内部。"),
                symbol: "nosign",
                tone: .warning
            )
            return false
        }
        guard node.nodeKind == .folder else { return false }
        return ArchiveInternalDragPasteboard.decode(from: providers) { payload in
            guard let payload, payload.tabID == tab.id else { return }
            let moved = controller.stageMove(
                paths: payload.entryPaths,
                intoFolder: node.fullPath,
                targetNodeKind: .folder,
                tabID: tab.id
            )
            if moved {
                controller.statusToast = ArchiveToastMessage(
                    message: String(format: L("已暂存移动 %ld 项到“%@”，按 ⌘S 保存后生效"), payload.entryPaths.count, node.name),
                    symbol: "folder.badge.plus",
                    tone: .info
                )
            }
        }
    }

    private var rowBackgroundColor: Color {
        if isDropRejected { return PrismColors.statusDangerFill }
        if isDropTargetedFolder { return PrismColors.statusInfoFill }
        if isSelected { return PrismColors.fillSecondary }
        if isHovered { return PrismColors.surfaceCardHover }
        return Color.clear
    }

    private var nodeTypeLabel: String {
        switch node.nodeKind {
        case .macAppBundle: return L("应用")
        case .macInstallerPackage: return L("安装器")
        case .applicationsSymlink: return L("系统替身")
        case .folder: return L("文件夹")
        case .file: return L("文件")
        }
    }

    private var sizeText: String {
        if node.isDirectory && node.uncompressedSize <= 0 {
            return "—"
        }
        return ByteCountFormatter.string(fromByteCount: node.uncompressedSize, countStyle: .file)
    }

    private var rowSymbol: String {
        if node.isDirectory { return "folder.fill" }
        let ext = (node.name as NSString).pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg": return "photo"
        case "swift", "js", "ts", "py", "go", "rs", "json", "yml", "yaml": return "doc.text"
        case "zip", "7z", "rar", "tar", "gz", "xz": return "doc.zipper"
        case "pdf": return "doc.richtext"
        default: return "doc"
        }
    }

    private var compressionRatioText: String {
        guard !node.isDirectory, node.uncompressedSize > 0 else { return "—" }
        let saved = max(0, Int((1.0 - Double(node.compressedSize) / Double(node.uncompressedSize)) * 100.0))
        return String(format: L("省 %ld%%"), saved)
    }

    private func statusTag(_ text: String, fg: Color, bg: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(bg))
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}

// MARK: - Titlebar Drag Helper

private struct ArchiveTabStripWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ArchiveTitlebarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> ArchiveTitlebarDragNSView {
        ArchiveTitlebarDragNSView()
    }

    func updateNSView(_ nsView: ArchiveTitlebarDragNSView, context: Context) {}
}

private final class ArchiveTitlebarDragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            if action == "Minimize" {
                window?.miniaturize(nil)
            } else if action == "Maximize" {
                window?.zoom(nil)
            }
            return
        }
        window?.performDrag(with: event)
    }
}

// MARK: - Drop Utility

private enum ArchiveDropHelper {
    static func extractFileURLs(
        from providers: [NSItemProvider],
        completion: @escaping @MainActor ([URL]) -> Void
    ) {
        let group = DispatchGroup()
        let collected = Locked<[URL]>([])

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    collected.update { $0.append(url) }
                } else if let url = item as? URL {
                    collected.update { $0.append(url) }
                }
            }
        }

        group.notify(queue: .main) {
            let urls = collected.get()
            Task { @MainActor in
                completion(urls)
            }
        }
    }
}
