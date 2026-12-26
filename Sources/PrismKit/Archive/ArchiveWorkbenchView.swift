// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ArchiveWorkspaceSegment: String, CaseIterable, Identifiable {
    case files
    case drafts
    case packaging

    var id: Self { self }

    var title: String {
        switch self {
        case .files: L("包内文件")
        case .drafts: L("草稿改动")
        case .packaging: L("打包参数")
        }
    }
}

@MainActor
private final class ArchiveWorkbenchUIState: ObservableObject {
    @Published var segment: ArchiveWorkspaceSegment = .files
    @Published var isDropTargeted = false
    @Published var hoveredRowPath: String?
    @Published var hoveredTabID: UUID?
    @Published var hoveredPresetID: String?
    @Published var targetedPresetID: String?

    @Published var passwordDraft = ""
    @Published var showRenameSheet = false
    @Published var renameTargetPath = ""
    @Published var renameNewName = ""

    @Published var showNewFolderSheet = false
    @Published var newFolderName = ""
}

struct ArchiveWorkbenchView: View {
    @ObservedObject var controller: ArchiveController
    @ObservedObject var configStore: ConfigStore
    let windowController: ArchiveWindowController

    @StateObject private var uiState = ArchiveWorkbenchUIState()
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                sidebarRail(palette: palette)
                    .frame(width: PrismLayout.sidebarWidth)
                    .background(PrismColors.surfaceCard.ignoresSafeArea())
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(PrismColors.borderSubtle)
                            .frame(width: 1)
                            .ignoresSafeArea()
                    }

                mainWorkspace(palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PrismColors.surfaceBase.ignoresSafeArea())
            }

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
            uiState.segment = .files
            searchFocused = true
        }
    }

    // MARK: - Left Sidebar Rail

    private func sidebarRail(palette: SettingsPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 避让透明标题栏红绿灯区域，并与右侧顶栏基线对齐
            Color.clear.frame(height: PrismLayout.trafficLightClearance)

            HStack(spacing: PrismSpacing.xSmall) {
                PrismBrandMark(title: L("压缩工作台"), subtitle: engineStatusText)
                Spacer(minLength: 4)
                Button {
                    controller.openNewDraftTab()
                    uiState.segment = .files
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .help(L("新建压缩任务 (⌘N)"))
                .accessibilityLabel(L("新建压缩任务 (⌘N)"))
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    sidebarTabsSection
                    sidebarExtractPresetsSection
                    sidebarCompressPresetsSection
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }

            Spacer(minLength: 8)

            sidebarTaskPod(palette: palette)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
    }

    private var engineStatusText: String {
        if controller.isInstallingEngine {
            return String(format: L("安装中 %ld%%"), Int(controller.engineInstallProgress * 100))
        } else if controller.isProbingEngine {
            return L("正在检测 7zz…")
        } else {
            switch controller.engineAvailability {
            case .available(_, let version, _):
                return "7-Zip \(version)"
            case .notFound:
                return L("待安装 7zz 引擎")
            }
        }
    }

    private var sidebarTabsSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            sidebarSectionLabel(L("已打开的归档"))
            ForEach(controller.tabs) { tab in
                ArchiveSidebarTabRow(
                    tab: tab,
                    displayTitle: sidebarTabTitle(for: tab),
                    isSelected: tab.id == controller.activeTab?.id,
                    isHovered: uiState.hoveredTabID == tab.id,
                    onSelect: {
                        controller.activeTabID = tab.id
                        uiState.segment = .files
                    },
                    onClose: { windowController.requestCloseTab(tab) },
                    onHoverChanged: { hovered in
                        uiState.hoveredTabID = hovered ? tab.id : (uiState.hoveredTabID == tab.id ? nil : uiState.hoveredTabID)
                    }
                )
            }
        }
    }

    private var sidebarExtractPresetsSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            sidebarSectionLabel(L("一键解压预设"))
            ForEach(configStore.config.archive.extractPresets) { preset in
                ArchiveSidebarPresetRow(
                    title: preset.name,
                    symbol: presetSymbol(for: preset),
                    tint: extractPresetTint(for: preset),
                    isHovered: uiState.hoveredPresetID == preset.id,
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
                        uiState.hoveredPresetID = hovered ? preset.id : (uiState.hoveredPresetID == preset.id ? nil : uiState.hoveredPresetID)
                    }
                )
                .onDrop(of: [.fileURL], isTargeted: presetDropBinding(key: "extract:\(preset.id)")) { providers in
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
            }
        }
    }

    private var sidebarCompressPresetsSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            sidebarSectionLabel(L("打包预设"))
            ForEach(configStore.config.archive.compressPresets) { preset in
                ArchiveSidebarPresetRow(
                    title: preset.name,
                    symbol: compressPresetSymbol(for: preset),
                    tint: compressPresetTint(for: preset),
                    isHovered: uiState.hoveredPresetID == preset.id,
                    isDropTargeted: uiState.targetedPresetID == "compress:\(preset.id)",
                    onTap: {
                        guard let tab = controller.activeTab, !tab.isReadOnly else { return }
                        tab.selectedFormat = preset.format
                        tab.compressionLevel = preset.compressionLevel
                        tab.splitSize = preset.splitVolumeSpec
                        tab.encryptHeaders = preset.encryptHeaders
                        tab.excludeSystemHiddenFiles = preset.excludeSystemHiddenFiles
                        uiState.segment = .packaging
                    },
                    onHoverChanged: { hovered in
                        uiState.hoveredPresetID = hovered ? preset.id : (uiState.hoveredPresetID == preset.id ? nil : uiState.hoveredPresetID)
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

    private func extractPresetTint(for preset: ArchiveExtractPreset) -> Color {
        switch preset.destinationMode {
        case .sameFolderSmart: .green
        case .desktop: .teal
        case .downloads: .blue
        case .askEachTime, .custom: .indigo
        }
    }

    private func compressPresetSymbol(for preset: ArchiveCompressPreset) -> String {
        if preset.encryptHeaders { return "lock.doc.fill" }
        if !preset.splitVolumeSpec.isEmpty { return "square.split.2x1.fill" }
        return "shippingbox.fill"
    }

    private func compressPresetTint(for preset: ArchiveCompressPreset) -> Color {
        if preset.encryptHeaders { return .purple }
        if !preset.splitVolumeSpec.isEmpty { return .orange }
        return preset.format == .zip ? .blue : .indigo
    }

    private func presetSymbol(for preset: ArchiveExtractPreset) -> String {
        switch preset.destinationMode {
        case .sameFolderSmart: "arrow.up.bin.fill"
        case .desktop: "desktopcomputer"
        case .downloads: "arrow.down.circle.fill"
        case .askEachTime, .custom: "folder.badge.plus"
        }
    }

    private func sidebarTaskPod(palette: SettingsPalette) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            if controller.isInstallingEngine {
                HStack {
                    Text(L("正在安装 7zz…"))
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
                    Text(L("未检测到 7zz 引擎"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textPrimary)
                }
                Text(controller.engineInstallError ?? L("需要官方 7zz 才能浏览和创建压缩包。"))
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(2)
                Button(L("安装 7zz")) {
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
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Circle().fill(PrismColors.statusSafeText).frame(width: 7, height: 7)
                    }
                    Text(controller.isProbingEngine ? L("正在检测 7zz…") : L("拖入文件或压缩包即可开始"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Right Main Canvas

    @ViewBuilder
    private func mainWorkspace(palette: SettingsPalette) -> some View {
        if let tab = controller.activeTab {
            ActiveArchiveCanvasHostView(
                tab: tab,
                controller: controller,
                windowController: windowController,
                uiState: uiState,
                palette: palette,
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

// MARK: - Sidebar Rows

private struct ArchiveSidebarTabRow: View {
    @ObservedObject var tab: ArchiveTabSession
    let displayTitle: String
    let isSelected: Bool
    let isHovered: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    let onHoverChanged: (Bool) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismLayout.sidebarRowCornerRadius, style: .continuous)
        HStack(spacing: PrismSpacing.xSmall) {
            Image(systemName: tab.archiveURL == nil ? "doc.badge.plus" : (tab.isDiskImage ? "opticaldiscdrive.fill" : "doc.zipper"))
                .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)
                .frame(width: 18)

            Text(displayTitle)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if tab.hasUnsavedChanges {
                Circle()
                    .fill(PrismColors.statusCheckText)
                    .frame(width: 6, height: 6)
            } else if !tab.effectiveEntries.isEmpty && !isHovered {
                Text("\(tab.effectiveEntries.count)")
                    .font(PrismTypography.metadata.weight(.semibold).monospacedDigit())
                    .foregroundStyle(PrismColors.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(isSelected ? PrismColors.fillSecondaryPressed : PrismColors.fillSecondary))
            }

            if isHovered || isSelected {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(PrismColors.textTertiary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("关闭标签"))
            }
        }
        .padding(.horizontal, PrismSpacing.xSmall)
        .padding(.vertical, PrismSpacing.xxSmallPlus)
        .background(
            shape.fill(
                isSelected
                ? PrismColors.fillSecondary
                : (isHovered ? PrismColors.surfaceCardHover : Color.clear)
            )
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
        .accessibilityElement(children: .combine)
        .accessibilityLabel(displayTitle)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSelect() }
        .accessibilityAction(named: L("关闭标签"), onClose)
    }
}

private struct ArchiveSidebarPresetRow: View {
    let title: String
    let symbol: String
    let tint: Color
    let isHovered: Bool
    let isDropTargeted: Bool
    let onTap: () -> Void
    let onHoverChanged: (Bool) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismLayout.sidebarRowCornerRadius, style: .continuous)
        HStack(spacing: PrismSpacing.xSmall) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(isDropTargeted || isHovered ? PrismColors.textPrimary : PrismColors.textSecondary)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isDropTargeted || isHovered ? PrismColors.textPrimary : PrismColors.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PrismSpacing.xSmall)
        .padding(.vertical, PrismSpacing.xxSmallPlus)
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
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onTap() }
    }
}

// MARK: - Active Tab Workspace

private struct ActiveArchiveCanvasHostView: View {
    @ObservedObject var tab: ArchiveTabSession
    @ObservedObject var controller: ArchiveController
    let windowController: ArchiveWindowController
    @ObservedObject var uiState: ArchiveWorkbenchUIState
    let palette: SettingsPalette
    var searchFocused: FocusState<Bool>.Binding

    @StateObject private var stageState = ArchiveSoftwareStageUIState()
    @StateObject private var dragMoveState = ArchiveDragMoveUIState()
    @Environment(\.colorScheme) private var colorScheme

    private var isEmptyNewDraft: Bool {
        tab.archiveURL == nil && tab.effectiveEntries.isEmpty
    }

    private var showsStageCard: Bool {
        tab.hasSoftwareBanner && uiState.segment == .files && !tab.isLoading && tab.loadErrorMessage == nil
    }

    private var stageCardExpanded: Bool {
        showsStageCard && (tab.isDiskImage || !stageState.isStageCollapsed)
    }

    private var draftCount: Int {
        tab.draft.additions.count
            + tab.draft.deletions.count
            + tab.draft.renames.count
            + tab.draft.virtualFolders.count
            + (tab.parametersChangedFromInitial ? 1 : 0)
    }

    var body: some View {
        VStack(spacing: 12) {
            calmTopBar

            Group {
                switch uiState.segment {
                case .files:
                    if isEmptyNewDraft && !tab.isLoading {
                        dropOnboardingHero
                    } else {
                        VStack(spacing: 12) {
                            if showsStageCard {
                                ArchiveSoftwareStageCard(
                                    tab: tab,
                                    controller: controller,
                                    windowController: windowController,
                                    stageState: stageState,
                                    palette: palette
                                )
                            }
                            elevatedFileCard
                        }
                    }
                case .drafts:
                    draftsDetailView
                case .packaging:
                    packagingSettingsView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, PrismLayout.canvasPadding)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .overlay(
            RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                .strokeBorder(
                    dragMoveState.hoverDiversionIsDMG ? PrismColors.statusInfoText : PrismColors.actionPrimary,
                    lineWidth: uiState.isDropTargeted ? 2 : 0
                )
                .padding(14)
                .allowsHitTesting(false)
        )
        .overlay(alignment: .bottom) {
            if uiState.isDropTargeted, let msg = dragMoveState.hoverDiversionMessage {
                HStack(spacing: 6) {
                    Image(systemName: dragMoveState.hoverDiversionIsDMG ? "opticaldiscdrive.fill" : (dragMoveState.hoverDiversionIsWarning ? "nosign" : "plus.circle.fill"))
                        .font(.system(size: 12))
                        .foregroundStyle(dragMoveState.hoverDiversionIsDMG ? PrismColors.statusInfoText : (dragMoveState.hoverDiversionIsWarning ? PrismColors.statusCheckText : PrismColors.textPrimary))
                    Text(msg)
                        .font(PrismTypography.callout.weight(.medium))
                        .foregroundStyle(PrismColors.textPrimary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule(style: .continuous).fill(PrismColors.surfaceRaised))
                .overlay(
                    Capsule(style: .continuous).strokeBorder(
                        dragMoveState.hoverDiversionIsDMG ? PrismColors.statusInfoText : (dragMoveState.hoverDiversionIsWarning ? PrismColors.statusCheckText : PrismColors.borderStrong),
                        lineWidth: 1
                    )
                )
                .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
                .padding(.bottom, 26)
                .allowsHitTesting(false)
            }
        }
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
                onCancel: {
                    tab.installConflictPrompt = nil
                }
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
        .onChange(of: tab.isDiskImage) {
            if tab.isDiskImage && uiState.segment != .files {
                uiState.segment = .files
            }
        }
    }

    // MARK: - Calm Top Bar (max 1 primary CTA)

    private var calmTopBar: some View {
        HStack(spacing: 10) {
            if tab.isDiskImage {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                        .fill(PrismColors.fillSecondary)
                        .frame(width: 24, height: 24)
                        .overlay {
                            Image(systemName: "opticaldiscdrive.fill")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(PrismColors.textSecondary)
                        }
                    Text(tab.dmgMountHandle?.volumeName ?? tab.title)
                        .font(PrismTypography.sectionTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    PrismBadgePill(
                        text: L("DMG · 只读挂载"),
                        textColor: PrismColors.statusInfoText,
                        bgTint: PrismColors.statusInfoText
                    )
                }
            } else {
                SettingsSegmentedControl(
                    items: ArchiveWorkspaceSegment.allCases,
                    selection: $uiState.segment,
                    title: { seg in
                        seg == .drafts && draftCount > 0 ? "\(seg.title) (\(draftCount))" : seg.title
                    },
                    dotColor: { seg in
                        seg == .drafts && draftCount > 0 ? PrismColors.statusCheckText : nil
                    },
                    equalWidth: false
                )
            }

            Spacer(minLength: 6)

            // Search Pill (only active on Files tab)
            if uiState.segment == .files {
                PrismSearchField(
                    text: $tab.searchQuery,
                    placeholder: L("搜索包内文件…"),
                    shortcutHint: "⌘F",
                    focus: searchFocused
                )
                .frame(minWidth: 110, idealWidth: 190, maxWidth: 220)
            }

            // Overflow Menu (infrequent actions tucked cleanly)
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

            // Secondary + Primary Actions (max 1 primary CTA per visible region)
            if tab.isDiskImage {
                if !stageCardExpanded {
                    Button {
                        Task { await controller.openDMGInFinder(tabID: tab.id) }
                    } label: {
                        Label(L("挂载打开"), systemImage: "arrow.up.forward.square")
                    }
                    .buttonStyle(.prism(.secondary))

                    Button {
                        Task { await controller.ejectDMG(tabID: tab.id, closeTab: true) }
                    } label: {
                        Label(L("卸载"), systemImage: "eject.fill")
                    }
                    .buttonStyle(.prism(.secondary))

                    Button {
                        windowController.presentExtractFolderPanel(for: tab, entryPaths: nil)
                    } label: {
                        Label(L("提取全部"), systemImage: "arrow.up.bin.fill")
                    }
                    .buttonStyle(.prism(.primary))
                }
            } else if !isEmptyNewDraft {
                if tab.hasUnsavedChanges && tab.archiveURL != nil {
                    Button {
                        windowController.triggerSave(for: tab, forceSaveAs: false)
                    } label: {
                        Label(L("保存改动"), systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.prism(.secondary))
                } else if !tab.isReadOnly {
                    Button {
                        windowController.presentAddFilesPanel(for: tab.id, intoFolder: tab.currentFolderPath)
                    } label: {
                        Label(L("添加文件"), systemImage: "plus")
                    }
                    .buttonStyle(.prism(.secondary))
                }

                if tab.archiveURL != nil {
                    Button {
                        let paths = tab.selectedEntryPaths.isEmpty ? nil : Array(tab.selectedEntryPaths)
                        if ConfigStore.shared.config.archive.defaultExtractDestinationMode == .askEachTime {
                            windowController.presentExtractFolderPanel(for: tab, entryPaths: paths)
                        } else {
                            Task { await controller.extractEntries(tabID: tab.id, entryPaths: paths, to: nil, preset: nil) }
                        }
                    } label: {
                        Label(
                            tab.selectedEntryPaths.isEmpty ? L("智能解压") : L("解压选中"),
                            systemImage: "arrow.up.bin.fill"
                        )
                    }
                    .buttonStyle(.prism(stageCardExpanded ? .secondary : .primary))
                } else {
                    Button {
                        windowController.triggerSave(for: tab, forceSaveAs: false)
                    } label: {
                        Label(L("打包"), systemImage: "shippingbox.fill")
                    }
                    .buttonStyle(.prism(.primary))
                }
            }
        }
        .frame(height: 36)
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

    // MARK: - Main Flat File Table Card

    private var elevatedFileCard: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return VStack(spacing: 0) {
            cardHeaderBar
            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            if tab.hasUnsavedChanges && tab.archiveURL != nil {
                stagedBanner
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
            }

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
                                    isReadOnly: tab.isReadOnly,
                                    canExtract: tab.archiveURL != nil,
                                    showFullPath: !tab.searchQuery.isEmpty,
                                    isLast: node.id == tab.displayNodes.last?.id,
                                    dividerColor: PrismColors.borderSubtle,
                                    stageState: stageState,
                                    dragMoveState: dragMoveState,
                                    onSelect: { cmdPressed in
                                        if cmdPressed {
                                            if tab.selectedEntryPaths.contains(node.fullPath) {
                                                tab.selectedEntryPaths.remove(node.fullPath)
                                            } else {
                                                tab.selectedEntryPaths.insert(node.fullPath)
                                            }
                                        } else {
                                            tab.selectedEntryPaths = [node.fullPath]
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
                    }
                }
            }
        }
        .background(shape.fill(PrismColors.surfaceCard))
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private var cardHeaderBar: some View {
        let isInsideExpandedBundle = tab.expandedAppBundlePaths.contains { appPath in
            tab.currentFolderPath == appPath || tab.currentFolderPath.hasPrefix(appPath + "/")
        }
        return HStack(spacing: 8) {
            breadcrumbDropButton(title: L("根目录"), icon: "internaldrive", targetPath: "", isCurrent: tab.currentFolderPath.isEmpty)

            let parts = tab.currentFolderPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            ForEach(Array(parts.enumerated()), id: \.offset) { idx, part in
                let segmentPath = parts.prefix(idx + 1).joined(separator: "/")
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(PrismColors.textTertiary)
                breadcrumbDropButton(title: part, icon: nil, targetPath: segmentPath, isCurrent: idx == parts.count - 1)
            }

            if isInsideExpandedBundle {
                PrismBadgePill(
                    text: L("包内容只读视图"),
                    textColor: PrismColors.statusNeutralText,
                    bgTint: PrismColors.statusNeutralText
                )
            }

            Spacer(minLength: 10)

            let formatBadgeColor: Color = tab.isDiskImage
                ? PrismColors.statusInfoText
                : (tab.isReadOnly ? PrismColors.statusCheckText : PrismColors.statusNeutralText)

            if tab.isDiskImage {
                PrismBadgePill(
                    text: L("DMG · 只读挂载"),
                    textColor: formatBadgeColor,
                    bgTint: formatBadgeColor,
                    density: .regular
                )
            } else {
                Button {
                    uiState.segment = .packaging
                } label: {
                    PrismBadgePill(
                        text: "\(tab.selectedFormat.displayName) · \(tab.capability.badgeText)",
                        textColor: formatBadgeColor,
                        bgTint: formatBadgeColor,
                        density: .regular
                    )
                }
                .buttonStyle(.plain)
            }

            Text(String(format: L("%ld 项"), tab.displayNodes.count))
                .font(PrismTypography.callout.monospacedDigit())
                .foregroundStyle(PrismColors.textSecondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    private func breadcrumbDropButton(title: String, icon: String?, targetPath: String, isCurrent: Bool) -> some View {
        let isTargeted = dragMoveState.targetedBreadcrumbPath == targetPath && !isCurrent && !tab.isReadOnly
        return Button {
            tab.currentFolderPath = targetPath
        } label: {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: isCurrent ? .semibold : .regular))
            }
            .foregroundStyle(isTargeted ? PrismColors.textPrimary : (isCurrent ? PrismColors.textPrimary : PrismColors.textSecondary))
            .padding(.horizontal, isTargeted ? 7 : 0)
            .padding(.vertical, isTargeted ? 2 : 0)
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

    private var stagedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "pencil.and.outline")
                .font(.system(size: 12.5))
                .foregroundStyle(PrismColors.statusCheckText)
            Text(L("当前改动仅暂存在草稿中，原压缩包尚未改动。按 ⌘S 保存后生效。"))
                .font(PrismTypography.callout)
                .foregroundStyle(PrismColors.textPrimary)
            Spacer()
            Button(L("放弃改动")) {
                controller.discardDraftChanges(tabID: tab.id)
            }
            .buttonStyle(.prism(.quiet, size: .small))
            Button(L("保存")) {
                windowController.triggerSave(for: tab, forceSaveAs: false)
            }
            .buttonStyle(.prism(.primary, size: .small))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(PrismColors.statusCheckFill)
    }

    private var tableColumnHeader: some View {
        HStack(spacing: 10) {
            sortHeaderButton(title: L("名称"), key: .name)
            Spacer()
            sortHeaderButton(title: L("原始大小"), key: .size)
                .frame(width: 88, alignment: .trailing)
            Text(tab.isDiskImage ? L("类型") : L("压缩率"))
                .font(PrismTypography.metadataEmphasis)
                .foregroundStyle(PrismColors.textSecondary)
                .frame(width: tab.isDiskImage ? 72 : 68, alignment: .trailing)
            sortHeaderButton(title: L("修改日期"), key: .modified)
                .frame(width: 122, alignment: .trailing)
            Color.clear.frame(width: 124, height: 1)
        }
        .padding(.horizontal, 18)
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
                        .font(.system(size: 9, weight: .bold))
                }
            }
            .font(PrismTypography.metadataEmphasis)
            .foregroundStyle(tab.sortKey == key ? PrismColors.textPrimary : PrismColors.textSecondary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Drafts Tab View

    private var draftsDetailView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsCard(title: L("草稿改动清单")) {
                    if !tab.hasUnsavedChanges {
                        SettingsRow(
                            symbol: "checkmark.circle",
                            symbolColor: .green,
                            title: L("暂无待保存改动"),
                            subtitle: L("对包内文件增删改或调整格式参数后会集中显示在这里")
                        ) { EmptyView() }
                    } else {
                        let sortedFolders = Array(tab.draft.virtualFolders).sorted()
                        let sortedRenames = tab.draft.renames.sorted(by: { $0.key < $1.key })
                        let sortedDeletions = Array(tab.draft.deletions).sorted()
                        let hasAdditions = !tab.draft.additions.isEmpty
                        let hasFolders = !sortedFolders.isEmpty
                        let hasRenames = !sortedRenames.isEmpty
                        let hasDeletions = !sortedDeletions.isEmpty
                        let hasParams = tab.parametersChangedFromInitial

                        ForEach(Array(tab.draft.additions.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { SettingsCardDivider() }
                            SettingsRow(
                                symbol: "plus.circle.fill",
                                symbolColor: PrismColors.statusSafeText,
                                title: item.targetPath,
                                subtitle: item.isDirectory ? L("文件夹") : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
                            ) {
                                Button(L("移除")) {
                                    controller.stageDeletions([item.targetPath], tabID: tab.id)
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                            }
                        }

                        if hasAdditions && (hasFolders || hasRenames || hasDeletions || hasParams) {
                            SettingsCardDivider()
                        }

                        ForEach(Array(sortedFolders.enumerated()), id: \.element) { idx, folder in
                            if idx > 0 { SettingsCardDivider() }
                            SettingsRow(
                                symbol: "folder.badge.plus",
                                symbolColor: PrismColors.statusInfoText,
                                title: folder,
                                subtitle: L("新建文件夹")
                            ) {
                                Button(L("移除")) {
                                    controller.stageDeletions([folder], tabID: tab.id)
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                            }
                        }

                        if hasFolders && (hasRenames || hasDeletions || hasParams) {
                            SettingsCardDivider()
                        }

                        ForEach(Array(sortedRenames.enumerated()), id: \.element.key) { idx, pair in
                            if idx > 0 { SettingsCardDivider() }
                            SettingsRow(
                                symbol: "pencil.circle.fill",
                                symbolColor: PrismColors.statusCheckText,
                                title: pair.value,
                                subtitle: String(format: L("原路径：%@"), pair.key)
                            ) {
                                Button(L("还原")) {
                                    controller.revertRename(originalPath: pair.key, tabID: tab.id)
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                            }
                        }

                        if hasRenames && (hasDeletions || hasParams) {
                            SettingsCardDivider()
                        }

                        ForEach(Array(sortedDeletions.enumerated()), id: \.element) { idx, path in
                            if idx > 0 { SettingsCardDivider() }
                            SettingsRow(
                                symbol: "minus.circle.fill",
                                symbolColor: PrismColors.statusDangerText,
                                title: path,
                                subtitle: L("保存后将从归档中删除")
                            ) {
                                Button(L("还原")) {
                                    controller.revertDeletion(path: path, tabID: tab.id)
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                            }
                        }

                        if hasDeletions && hasParams {
                            SettingsCardDivider()
                        }

                        if hasParams {
                            SettingsRow(
                                symbol: "slider.horizontal.3",
                                symbolColor: PrismColors.textSecondary,
                                title: L("打包参数已调整"),
                                subtitle: "\(tab.selectedFormat.displayName) · \(tab.compressionLevel.title)"
                            ) {
                                Button(L("重置")) {
                                    controller.resetPackagingParameters(tabID: tab.id)
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Packaging Settings View (SettingsCard alignment)

    private var packagingSettingsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingsCard(title: L("归档打包参数")) {
                    SettingsPickerRow(
                        symbol: "doc.zipper",
                        symbolColor: .indigo,
                        title: L("目标格式"),
                        subtitle: tab.isReadOnly ? L("只读格式可先点击下方按钮提取并另存为 7z 或 ZIP") : L("选择输出压缩格式"),
                        selection: $tab.selectedFormat
                    ) {
                        ForEach(ArchiveFormat.creatableFormats) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }

                    SettingsCardDivider()

                    SettingsPickerRow(
                        symbol: "gauge.with.dots.needle.67percent",
                        symbolColor: .blue,
                        title: L("压缩等级"),
                        subtitle: L("越高的压缩等级体积越小，但耗时更长"),
                        selection: $tab.compressionLevel
                    ) {
                        ForEach(ArchiveCompressionLevel.allCases) { level in
                            Text(level.title).tag(level)
                        }
                    }

                    if tab.selectedFormat.supportsSplitVolumes {
                        let trimmedSplit = tab.splitSize.trimmingCharacters(in: .whitespacesAndNewlines)
                        let splitValid = trimmedSplit.isEmpty || trimmedSplit.range(of: #"^[1-9]\d*[kmgKMG]?$"#, options: .regularExpression) != nil
                        SettingsCardDivider()
                        SettingsRow(
                            symbol: "square.split.2x1",
                            symbolColor: .purple,
                            title: L("分卷大小（如 100m / 1g）"),
                            subtitle: splitValid ? L("留空表示输出单个完整文件") : L("分卷格式示例：100m 或 1g")
                        ) {
                            TextField(L("留空表示不分卷"), text: $tab.splitSize)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 180)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.red.opacity(splitValid ? 0 : 0.7), lineWidth: 1)
                                )
                        }
                    }

                    SettingsCardDivider()

                    SettingsToggleRow(
                        symbol: "eye.slash",
                        symbolColor: .secondary,
                        title: L("排除 .DS_Store 与系统隐藏文件"),
                        subtitle: L("自动跳过 .DS_Store、__MACOSX 与 AppleDouble 文件"),
                        isOn: $tab.excludeSystemHiddenFiles
                    )
                }
                .disabled(tab.isReadOnly)

                if tab.selectedFormat.supportsEncryption {
                    SettingsCard(title: L("加密保护（AES-256）")) {
                        SettingsRow(
                            symbol: "lock.shield.fill",
                            symbolColor: .purple,
                            title: L("归档密码"),
                            subtitle: L("留空表示不加密；保存或打包时生效")
                        ) {
                            SecureField(L("留空表示不加密"), text: $tab.password)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 180)
                        }

                        if tab.selectedFormat.supportsHeaderEncryption {
                            SettingsCardDivider()
                            SettingsToggleRow(
                                symbol: "text.badge.checkmark",
                                symbolColor: .indigo,
                                title: L("加密文件列表头 (-mhe)"),
                                subtitle: tab.password.isEmpty
                                    ? L("需先填写上方归档密码才能启用文件名加密")
                                    : L("打开压缩包时隐藏内部文件名，仅输入正确密码后可见"),
                                isOn: $tab.encryptHeaders
                            )
                            .disabled(tab.password.isEmpty)
                        }
                    }
                    .disabled(tab.isReadOnly)
                }

                if tab.archiveURL != nil {
                    SettingsCard(title: L("维护与转换")) {
                        if tab.isReadOnly {
                            SettingsRow(
                                symbol: "arrow.triangle.2.circlepath",
                                symbolColor: PrismColors.statusCheckText,
                                title: L("当前格式仅支持只读浏览"),
                                subtitle: L("提取内容并重新打包为可编辑的 7z 或 ZIP 归档")
                            ) {
                                Button(L("另存为")) {
                                    tab.selectedFormat = .zip
                                    windowController.triggerSave(for: tab, forceSaveAs: true)
                                }
                                .buttonStyle(.prism(.primary, size: .small))
                            }
                            SettingsCardDivider()
                        }

                        SettingsRow(
                            symbol: "checkmark.shield.fill",
                            symbolColor: PrismColors.statusSafeText,
                            title: L("校验归档完整性"),
                            subtitle: tab.lastTestSummary ?? L("使用 7zz 校验压缩包内部文件是否损坏")
                        ) {
                            Button(L("校验")) {
                                Task { await controller.testTabArchive(id: tab.id) }
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
        }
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

// MARK: - Custom Clean File Row

private struct ArchiveFileRowView: View {
    @ObservedObject var tab: ArchiveTabSession
    let node: ArchiveDisplayNode
    let isSelected: Bool
    let isHovered: Bool
    let isReadOnly: Bool
    let canExtract: Bool
    let showFullPath: Bool
    let isLast: Bool
    let dividerColor: Color
    @ObservedObject var stageState: ArchiveSoftwareStageUIState
    @ObservedObject var dragMoveState: ArchiveDragMoveUIState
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

    @Environment(\.colorScheme) private var colorScheme

    private var isDropTargetedFolder: Bool {
        dragMoveState.targetedFolderPath == node.fullPath && node.nodeKind == .folder && !isReadOnly
    }

    private var isDropRejected: Bool {
        dragMoveState.rejectedFolderPath == node.fullPath
    }

    var body: some View {
        let greenTint = PrismColors.statusSafeText
        let orangeTint = PrismColors.statusCheckText
        let extractTint = PrismColors.statusInfoText
        let neutralTint = PrismColors.statusNeutralText

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                rowIconView
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(node.name)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(node.nodeKind == .applicationsSymlink ? PrismColors.textSecondary : PrismColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if node.nodeKind == .macAppBundle {
                            statusTag(L("应用"), fg: extractTint, bg: PrismColors.statusInfoFill)
                        } else if node.nodeKind == .macInstallerPackage {
                            statusTag(L("安装器"), fg: orangeTint, bg: PrismColors.statusCheckFill)
                        } else if node.nodeKind == .applicationsSymlink {
                            statusTag(L("系统替身"), fg: neutralTint, bg: PrismColors.statusNeutralFill)
                        }
                        if node.isEncrypted {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(orangeTint)
                        }
                        if node.isStagedAddition {
                            statusTag(L("新增"), fg: greenTint, bg: PrismColors.statusSafeFill)
                        } else if node.isStagedRename {
                            statusTag(L("已改名"), fg: orangeTint, bg: PrismColors.statusCheckFill)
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
                    .font(PrismTypography.numbers(12, weight: .regular))
                    .foregroundStyle(PrismColors.textSecondary)
                    .frame(width: 88, alignment: .trailing)

                Text(tab.isDiskImage ? nodeTypeLabel : compressionRatioText)
                    .font(PrismTypography.numbers(11.5, weight: .regular))
                    .foregroundStyle(PrismColors.textSecondary)
                    .frame(width: tab.isDiskImage ? 72 : 68, alignment: .trailing)

                Text(node.modifiedAt.map { Self.dateFormatter.string(from: $0) } ?? "—")
                    .font(PrismTypography.numbers(11.5, weight: .regular))
                    .foregroundStyle(PrismColors.textSecondary)
                    .frame(width: 122, alignment: .trailing)

                rowTrailingActions
                    .frame(width: 124, alignment: .trailing)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: isDropTargetedFolder || isDropRejected ? PrismRadius.md : 0, style: .continuous)
                    .fill(rowBackgroundColor)
                    .padding(.horizontal, isDropTargetedFolder || isDropRejected ? 8 : 0)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    .strokeBorder(
                        isDropRejected ? PrismColors.statusDangerText : (isDropTargetedFolder ? PrismColors.actionPrimary : Color.clear),
                        style: StrokeStyle(lineWidth: 1.5, dash: isDropRejected ? [4, 3] : [])
                    )
                    .padding(.horizontal, 8)
                    .allowsHitTesting(false)
            )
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
                .padding(.trailing, (isHovered || isSelected) ? 132 : 0)
            }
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
            .accessibilityElement(children: .combine)
            .accessibilityLabel(node.name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onDoubleClick() }
            .accessibilityAction(named: L("预览"), onPreview)
            .accessibilityAction(named: L("重命名…"), onRename)
            .accessibilityAction(named: L("删除"), onDelete)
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
                    .fill(dividerColor)
                    .frame(height: 0.5)
                    .padding(.horizontal, 18)
            }
        }
    }

    @ViewBuilder
    private var rowIconView: some View {
        if let local = node.localFileURL, node.nodeKind == .macAppBundle || node.nodeKind == .macInstallerPackage {
            Image(nsImage: NSWorkspace.shared.icon(forFile: local.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
        } else {
            switch node.nodeKind {
            case .macAppBundle:
                RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                    .fill(PrismColors.fillSecondary)
                    .frame(width: 22, height: 22)
                    .overlay {
                        Image(systemName: "app.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                    }
            case .macInstallerPackage:
                RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                    .fill(PrismColors.statusCheckFill)
                    .frame(width: 22, height: 22)
                    .overlay {
                        Image(systemName: "cube.box.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(PrismColors.statusCheckText)
                    }
            case .applicationsSymlink:
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(PrismColors.textTertiary)
                    Image(systemName: "arrow.turn.up.right")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(PrismColors.onActionPrimary)
                        .padding(2)
                        .background(Circle().fill(PrismColors.textSecondary))
                }
            case .folder, .file:
                Image(systemName: rowSymbol)
                    .font(.system(size: 15))
                    .foregroundStyle(node.isDirectory ? PrismColors.textPrimary : PrismColors.textSecondary)
            }
        }
    }

    @ViewBuilder
    private var rowTrailingActions: some View {
        HStack(spacing: 4) {
            if isDropTargetedFolder {
                Label(L("移动到此文件夹"), systemImage: "folder.badge.plus")
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(1)
            } else if isDropRejected {
                Image(systemName: "nosign")
                    .font(.system(size: 11))
                    .foregroundStyle(PrismColors.statusDangerText)
            } else if isHovered || isSelected {
                switch node.nodeKind {
                case .macAppBundle:
                    Button(L("安装"), action: onInstallApp)
                        .buttonStyle(.prism(.secondary, size: .small))
                    Button(tab.isDiskImage ? L("试运行") : L("详情"), action: tab.isDiskImage ? onTryRunApp : onInspectApp)
                        .buttonStyle(.prism(.quiet, size: .small))
                case .macInstallerPackage:
                    Button(L("安装器"), action: onRunInstaller)
                        .buttonStyle(.prism(.secondary, size: .small))
                    Button(L("清单"), action: onInspectPkg)
                        .buttonStyle(.prism(.quiet, size: .small))
                case .applicationsSymlink:
                    Button(L("打开目录")) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                case .folder, .file:
                    if !node.isDirectory {
                        Button(L("预览"), action: onPreview)
                            .buttonStyle(.prism(.quiet, size: .small))
                    }
                    if canExtract {
                        Button(tab.isDiskImage ? L("提取") : L("解压"), action: onExtract)
                            .buttonStyle(.prism(.secondary, size: .small))
                    }
                }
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
        if isDropRejected {
            return PrismColors.statusDangerFill
        }
        if isDropTargetedFolder {
            return PrismColors.statusInfoFill
        }
        if isSelected || isHovered {
            return PrismColors.surfaceCardHover
        }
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
        let pct = Int((Double(node.compressedSize) / Double(node.uncompressedSize)) * 100.0)
        return "\(min(max(pct, 0), 999))%"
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
