// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AIModelHubManagedUIState: ObservableObject {
    @Published var filterText = ""
    @Published var selectedCategory: AIModelHubCategory? = nil
    @Published var selectedSourceTool: String? = nil
    @Published var isInspectorPresented = false
    @Published var inspectorTab: AIHubInspectorTab = .detail
    @Published var showOllamaDetailSheet = false
    @Published var ollamaDetailModelName = ""
}

enum AIHubInspectorTab: String, CaseIterable, Identifiable, Sendable {
    case detail
    case matrix
    case origin

    var id: Self { self }

    var title: String {
        switch self {
        case .detail: L("模型详情")
        case .matrix: L("共享矩阵")
        case .origin: L("来源版本")
        }
    }
}

// MARK: - Tab 1: Managed Central Hub View

struct AIModelHubManagedView: View {
    @ObservedObject var controller: AIWorkbenchController
    @ObservedObject var configStore: ConfigStore
    let palette: SettingsPalette

    @StateObject private var ui = AIModelHubManagedUIState()
    @Environment(\.colorScheme) private var colorScheme

    private let sourceFilterOptions: [(id: String, label: String)] = [
        ("ollama", "Ollama"),
        ("openbot", "OpenBot"),
        ("prismkit_voice", "PrismKit"),
        ("hf_hub", "HF"),
        ("lm_studio", "LM Studio"),
        ("comfyui", "ComfyUI"),
        ("magpie", "Magpie"),
    ]

    private var filteredAssets: [AIModelHubAsset] {
        let q = ui.filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return controller.hubAssets.filter { asset in
            if let cat = ui.selectedCategory, asset.category != cat { return false }
            if let src = ui.selectedSourceTool, asset.originTool != src && !asset.sharedTools.contains(src) { return false }
            if !q.isEmpty {
                let hay = "\(asset.displayName) \(asset.originTool) \(asset.quantization ?? "") \(asset.sourceRepo ?? "")".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    private var totalHotBytes: Int64 {
        controller.runningModels.reduce(Int64(0)) { $0 + max($1.sizeVramBytes, $1.sizeBytes) }
    }

    private var totalLogicalBytes: Int64 {
        controller.hubAssets.reduce(Int64(0)) { $0 + $1.logicalSizeBytes }
    }

    var body: some View {
        PrismInspectorSplit(isPresented: $ui.isInspectorPresented) {
            mainContent
        } inspector: {
            AIModelHubInspectorDrawer(
                controller: controller,
                configStore: configStore,
                palette: palette,
                activeTab: $ui.inspectorTab,
                onClose: {
                    ui.isInspectorPresented = false
                    controller.selectedHubAssetID = nil
                }
            )
        }
        .sheet(isPresented: $ui.showOllamaDetailSheet) {
            AIModelDetailSheet(controller: controller, modelName: ui.ollamaDetailModelName, isPresented: $ui.showOllamaDetailSheet)
        }
        .sheet(item: $controller.pendingDeleteModel) { model in
            AIDeleteConfirmSheet(
                model: model,
                boundFeatures: AIHostBindingHelper.boundFeatures(for: model.name, in: configStore.config),
                onCancel: { controller.pendingDeleteModel = nil },
                onConfirm: { Task { await controller.confirmDeleteModel(model) } }
            )
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            bannersSection

            // Filter toolbar + Category & Source pills
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    PrismSearchField(text: $ui.filterText, placeholder: L("筛选中央库模型…"))
                    if !controller.hasActiveDownloads && controller.hubUnmanagedCount > 0 {
                        Button(L("发现 %ld 项野生模型", controller.hubUnmanagedCount)) {
                            controller.selectSegmentByUser(.unmanaged)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterPill(L("全部"), active: ui.selectedCategory == nil) {
                            ui.selectedCategory = nil
                        }
                        ForEach(AIModelHubCategory.allCases) { cat in
                            filterPill(cat.title, active: ui.selectedCategory == cat) {
                                ui.selectedCategory = (ui.selectedCategory == cat) ? nil : cat
                            }
                        }

                        Rectangle()
                            .fill(palette.divider)
                            .frame(width: 1, height: 14)
                            .padding(.horizontal, 2)

                        ForEach(sourceFilterOptions, id: \.id) { opt in
                            filterPill(opt.label, active: ui.selectedSourceTool == opt.id) {
                                ui.selectedSourceTool = (ui.selectedSourceTool == opt.id) ? nil : opt.id
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if !controller.runningModels.isEmpty {
                        loadedSection
                    }

                    managedListSection
                }
                .padding(16)
            }

            Rectangle().fill(palette.divider).frame(height: 0.5)
            footerBar
        }
    }

    @ViewBuilder
    private var bannersSection: some View {
        let hasContent: Bool = {
            if case .ollamaStopped = controller.unifiedStatus { return true }
            if case .attachedExternal = controller.unifiedStatus { return true }
            return controller.runtimeStatus?.hasDesktopConflict == true
        }()
        if hasContent {
            VStack(spacing: 8) {
                if case .ollamaStopped = controller.unifiedStatus {
                    SettingsBanner(
                        tone: .info,
                        symbol: "power.circle",
                        title: L("Ollama 服务尚未启动"),
                        detail: L("仍可管理中央库与其他工具模型；启动后可热加载推理与测速。"),
                        primaryTitle: L("启动 Ollama 服务"),
                        primaryAction: { Task { await controller.startOllama() } }
                    )
                }
                if case .attachedExternal = controller.unifiedStatus {
                    let isSystemd = controller.runtimeStatus?.systemdManaged == true
                    SettingsBanner(
                        tone: .info,
                        symbol: "link.circle.fill",
                        title: L("已附着到外部 Ollama 服务"),
                        detail: isSystemd
                            ? L("由 systemd 托管，可正常管理与卸载模型，但不会停止外部服务。")
                            : L("检测到 127.0.0.1:11434 已由外部启动，可正常管理与卸载模型，但停止按钮已禁用以免误关。")
                    )
                }
                if controller.runtimeStatus?.hasDesktopConflict == true {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("检测到 Homebrew ollama 与 Ollama.app 并存"),
                        detail: L("建议仅保留其一，避免 11434 端口争抢与双份模型目录。")
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
    }

    private var loadedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("当前常驻内存（%ld）", controller.runningModels.count))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(verbatim: "·")
                    .foregroundStyle(.secondary)
                Text("\(CleanerByteFormatter.format(totalHotBytes)) / \(controller.totalMemoryGB) GB")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("一键全部卸载")) {
                    Task { await controller.unloadAllModels() }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }

            VStack(spacing: 0) {
                ForEach(Array(controller.runningModels.enumerated()), id: \.element.id) { idx, hot in
                    if idx > 0 { SettingsCardDivider() }
                    HStack(spacing: 10) {
                        Circle().fill(Color.green).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(hot.name)
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                ForEach(AIHostBindingHelper.boundFeatures(for: hot.name, in: configStore.config), id: \.self) { label in
                                    PrismBadgePill(
                                        text: label,
                                        textColor: label == L("语音润色默认") ? AIContrastColor.tealText(colorScheme) : AIContrastColor.primaryLinkText(colorScheme),
                                        bgTint: label == L("语音润色默认") ? .teal : .blue
                                    )
                                }
                            }
                            HStack(spacing: 8) {
                                Text("VRAM \(CleanerByteFormatter.format(hot.sizeVramBytes))")
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if let ctx = hot.contextLength {
                                    Text("ctx \(ctx)")
                                        .font(.system(size: 11.5).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                if let rem = hot.remainingText(now: controller.countdownNow) {
                                    Text(L("剩 %@", rem))
                                        .font(.system(size: 11.5).monospacedDigit())
                                        .foregroundStyle(AIContrastColor.successText(colorScheme))
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 6) {
                            Button(L("试聊")) {
                                controller.openInBenchmark(hot.name)
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)

                            Button(L("详情")) {
                                ui.ollamaDetailModelName = hot.name
                                ui.showOllamaDetailSheet = true
                                Task { await controller.loadModelDetail(hot.name) }
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)

                            Button(L("立即卸载")) {
                                Task { await controller.unloadModel(hot.name) }
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.nestedCardFill)
            )
        }
    }

    private var managedListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("已纳管中央库（%ld）", filteredAssets.count))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                if controller.isScanningHub {
                    ProgressView()
                        .controlSize(.small)
                    Text(L("扫描中…"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if controller.isLoadingHub && controller.hubAssets.isEmpty {
                PrismSkeletonList(rowCount: 4)
            } else if filteredAssets.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(controller.hubAssets.isEmpty ? L("中央库暂无已纳管模型") : L("没有匹配的模型"))
                        .font(.callout.weight(.medium))
                    Text(controller.hubUnmanagedCount > 0 ? L("已发现 %ld 项未纳管模型，可一键零拷贝收编。", controller.hubUnmanagedCount) : L("可先扫描全机目录或前往探索页下载。"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button(controller.hubUnmanagedCount > 0 ? L("查看未纳管发现") : L("扫描全机模型")) {
                            if controller.hubUnmanagedCount > 0 {
                                controller.selectSegmentByUser(.unmanaged)
                            } else {
                                Task { await controller.scanModelHubWithToast() }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)

                        Button(L("探索与下载")) {
                            controller.selectSegmentByUser(.explore)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(filteredAssets.enumerated()), id: \.element.id) { idx, asset in
                        if idx > 0 { SettingsCardDivider() }
                        assetRow(asset)
                    }
                }
            }
        }
    }

    private func assetRow(_ asset: AIModelHubAsset) -> some View {
        let isSelected = controller.selectedHubAssetID == asset.id && ui.isInspectorPresented
        let isBusy = controller.busyHubAssetIDs.contains(asset.id)
        let ollamaModel = asset.ollamaModelName.flatMap { name in
            controller.installedModels.first(where: { $0.name == name })
        }
        let bindings = asset.ollamaModelName.map { AIHostBindingHelper.boundFeatures(for: $0, in: configStore.config) } ?? []

        return Button {
            ui.isInspectorPresented = true
            Task { await controller.selectHubAsset(asset.id) }
        } label: {
            HStack(spacing: 10) {
                IconBadge(symbol: asset.category.symbol, tint: asset.category.tint, size: 26)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(asset.displayName)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .foregroundStyle(.primary)

                        PrismBadgePill(
                            text: asset.shortFormatBadge,
                            textColor: AIContrastColor.aiAccentText(colorScheme),
                            bgTint: .purple
                        )

                        if !asset.volumeOnline {
                            PrismBadgePill(
                                text: L("离线（未挂载）"),
                                textColor: AIContrastColor.dangerText(colorScheme),
                                bgTint: .red
                            )
                        } else if asset.isReadonlySource {
                            HStack(spacing: 2) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 8.5))
                                Text(L("只读"))
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                        }

                        ForEach(bindings, id: \.self) { label in
                            PrismBadgePill(
                                text: label,
                                textColor: label == L("语音润色默认") ? AIContrastColor.tealText(colorScheme) : AIContrastColor.primaryLinkText(colorScheme),
                                bgTint: label == L("语音润色默认") ? .teal : .blue
                            )
                        }
                    }

                    HStack(spacing: 7) {
                        Text(CleanerByteFormatter.format(asset.logicalSizeBytes))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                        if asset.dedupedDiskBytes > 0 && asset.dedupedDiskBytes < asset.logicalSizeBytes {
                            Text(L("实占 %@", CleanerByteFormatter.format(asset.dedupedDiskBytes)))
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(AIContrastColor.successText(colorScheme))
                        }
                        if let fit = asset.memoryFit {
                            AIMemoryFitBadge(level: fit.fitLevel)
                        }
                        if !asset.sharedTools.isEmpty {
                            Text(asset.sharedTools.map { AIModelHubAsset.toolDisplayName($0) }.joined(separator: " · "))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text(asset.originToolDisplayName)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer(minLength: 8)

                if let ollamaName = asset.ollamaModelName, !controller.isOfflineReadOnly {
                    Menu {
                        Button(L("在试聊测速中打开")) {
                            controller.openInBenchmark(ollamaName)
                        }
                        Button(L("设为语音润色默认模型")) {
                            controller.bindAsVoicePolishDefault(ollamaName)
                        }
                        if let m = ollamaModel {
                            Button(L("设为翻译默认模型")) {
                                controller.bindAsTranslationDefault(m)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel(L("更多操作"))
                }

                if isBusy {
                    ProgressView().controlSize(.small)
                }
                Toggle("", isOn: Binding(
                    get: { asset.enabled },
                    set: { newValue in
                        Task { await controller.toggleHubAsset(asset, enabled: newValue) }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .disabled(isBusy || !asset.volumeOnline)
                .help(L("启用或暂停对外共享（绝不删除物理权重文件）"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.11) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Text(L("共 %ld 项 · 逻辑 %@", controller.hubAssets.count, CleanerByteFormatter.format(totalLogicalBytes)))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
            if let summary = controller.hubLastSummary, summary.elapsedMs > 0 {
                Text(L("· 扫描耗时 %ld ms", Int(summary.elapsedMs)))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                controller.isStorageSheetPresented = true
            } label: {
                Text(verbatim: controller.hubSettings?.hubRootDir ?? "~/.config/prism-ai/models-hub")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.plain)
            .help(L("管理中央库存储位置与外置 SSD 迁移"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func filterPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        PrismChipButton(
            title: title,
            size: .regular,
            tint: .accentColor,
            isSelected: active,
            action: action
        )
    }
}

// MARK: - 340pt Right Inspector Drawer (3 Tabs)

private struct AIModelHubInspectorDrawer: View {
    @ObservedObject var controller: AIWorkbenchController
    @ObservedObject var configStore: ConfigStore
    let palette: SettingsPalette
    @Binding var activeTab: AIHubInspectorTab
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.selectedHubAssetDetail?.asset.displayName ?? L("模型详情"))
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                    if let asset = controller.selectedHubAssetDetail?.asset {
                        Text(asset.shortFormatBadge)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .accessibilityLabel(L("关闭"))
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            PrismSegmentedControl(
                items: AIHubInspectorTab.allCases,
                selection: $activeTab,
                title: { $0.title },
                equalWidth: true
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            if controller.isLoadingHubDetail {
                Spacer()
                ProgressView(L("正在读取详情与共享矩阵…"))
                    .frame(maxWidth: .infinity)
                Spacer()
            } else if let detail = controller.selectedHubAssetDetail {
                ScrollView(.vertical) {
                    switch activeTab {
                    case .detail:
                        detailTab(detail)
                    case .matrix:
                        matrixTab(detail)
                    case .origin:
                        originTab(detail.asset)
                    }
                }
                Rectangle().fill(palette.divider).frame(height: 0.5)
                HStack {
                    Button(L("在访达中显示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: detail.asset.canonicalPath)])
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .disabled(!detail.asset.volumeOnline || detail.asset.originTool == "ollama")

                    Spacer()

                    Button(L("删除模型…"), role: .destructive) {
                        controller.pendingHubDelete = AIPendingHubDelete(asset: detail.asset, preview: detail.deletePreview)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            } else {
                Spacer()
                Text(L("点击左侧模型查看详情与共享矩阵"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .frame(width: 340)
    }

    private func detailTab(_ detail: AIModelHubAssetDetail) -> some View {
        let a = detail.asset
        return VStack(alignment: .leading, spacing: 10) {
            kvRow(L("格式"), a.shortFormatBadge)
            kvRow(L("逻辑体积"), CleanerByteFormatter.format(a.logicalSizeBytes))
            kvRow(L("实占磁盘"), CleanerByteFormatter.format(a.dedupedDiskBytes))
            if let arch = a.architecture { kvRow(L("架构"), arch) }
            if let ctx = a.contextLength { kvRow(L("上下文"), "\(ctx)") }
            if let fit = a.memoryFit {
                HStack {
                    Text(L("内存适配"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    AIMemoryFitBadge(level: fit.fitLevel)
                }
            }
            if let sha = a.sha256 {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("SHA-256")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L("复制")) {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(sha, forType: .string)
                            controller.showToast(L("已复制 SHA-256"), symbol: "doc.on.doc", tint: .green)
                        }
                        .buttonStyle(.hoverLink)
                        .font(.system(size: 10.5))
                    }
                    Text(verbatim: sha)
                        .font(.system(size: 10, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(palette.nestedCardFill))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L("物理路径"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(verbatim: a.canonicalPath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(palette.nestedCardFill))
            }
            if a.hasExternalOnnxData == true {
                SettingsBanner(
                    tone: .info,
                    symbol: "link",
                    title: L("包含外部权重文件"),
                    detail: L("已自动锁定整目录共享，防止拆分 .onnx 与 .onnx_data。")
                )
            }
        }
        .padding(14)
    }

    private func matrixTab(_ detail: AIModelHubAssetDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(detail.matrix.enumerated()), id: \.element.id) { idx, entry in
                if idx > 0 { SettingsCardDivider() }
                let cellKey = "\(detail.asset.id)::\(entry.toolID)"
                let isBusy = controller.busyHubShareCells.contains(cellKey)
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(entry.toolName)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(entry.compatible ? .primary : .secondary)
                            if entry.isReadonlySource {
                                PrismBadgePill(text: L("只读引用"), textColor: .secondary, bgTint: .gray)
                            } else if entry.shared {
                                PrismBadgePill(
                                    text: AIModelHubAsset.linkKindLabel(entry.linkKind),
                                    textColor: AIContrastColor.successText(colorScheme),
                                    bgTint: .green
                                )
                            }
                        }
                        if let reason = entry.incompatibleReason {
                            Text(reason)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if entry.isReadonlySource {
                            Text(L("原始外部目录，受只读安全边界保护不反向改写"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if entry.isReadonlySource {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else if isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Toggle("", isOn: Binding(
                            get: { entry.shared },
                            set: { newVal in
                                Task { await controller.setHubShare(assetID: detail.asset.id, toolID: entry.toolID, shared: newVal) }
                            }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                        .disabled(!entry.compatible || !detail.asset.volumeOnline)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private func originTab(_ a: AIModelHubAsset) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            kvRow(L("来源工具"), a.originToolDisplayName)
            kvRow(L("存储模式"), a.storageMode == "readonly_ref" ? L("原地只读引用") : L("中央库托管"))
            if let repo = a.sourceRepo { kvRow(L("仓库"), repo) }
            if let rev = a.revision { kvRow(L("修订"), rev) }
            if let sizeLabel = a.sizeLabel { kvRow(L("参数规模"), sizeLabel) }
            kvRow(L("发现时间"), String(a.discoveredAt.prefix(19)).replacingOccurrences(of: "T", with: " "))
        }
        .padding(14)
    }

    private func kvRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
            Text(v)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// MARK: - Tab 2: Unmanaged Discoveries View

@MainActor
private final class AIModelHubUnmanagedUIState: ObservableObject {
    @Published var selectedPaths: Set<String> = []
}

struct AIModelHubUnmanagedView: View {
    @ObservedObject var controller: AIWorkbenchController
    let palette: SettingsPalette

    @StateObject private var ui = AIModelHubUnmanagedUIState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(L("未纳管发现（%ld）", controller.hubUnmanaged.count))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                Spacer()
                if !ui.selectedPaths.isEmpty {
                    Button(L("零拷贝纳管所选（%ld）", ui.selectedPaths.count)) {
                        let paths = Array(ui.selectedPaths)
                        ui.selectedPaths.removeAll()
                        Task { await controller.adoptHubAssets(paths: paths) }
                    }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                } else if !controller.hubUnmanaged.isEmpty {
                    Button(L("一键纳管全部")) {
                        Task { await controller.adoptAllUnmanaged() }
                    }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            if controller.hubUnmanaged.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(AIContrastColor.successText(colorScheme))
                    Text(L("所有已发现模型均已纳管"))
                        .font(.callout.weight(.medium))
                    Button(L("重新扫描")) {
                        Task { await controller.scanModelHubWithToast() }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(Array(controller.hubUnmanaged.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { SettingsCardDivider() }
                            HStack(spacing: 10) {
                                Toggle("", isOn: Binding(
                                    get: { ui.selectedPaths.contains(item.canonicalPath) },
                                    set: { checked in
                                        if checked { ui.selectedPaths.insert(item.canonicalPath) } else { ui.selectedPaths.remove(item.canonicalPath) }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()

                                IconBadge(symbol: item.category.symbol, tint: item.category.tint, size: 24)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.displayName)
                                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                                            .lineLimit(1)
                                        PrismBadgePill(text: item.originToolDisplayName, textColor: AIContrastColor.primaryLinkText(colorScheme), bgTint: .blue)
                                        PrismBadgePill(text: item.shortFormatBadge, textColor: .secondary, bgTint: .gray)
                                        if item.isReadonlySource {
                                            PrismBadgePill(text: L("只读保护"), textColor: .secondary, bgTint: .gray)
                                        }
                                    }
                                    HStack(spacing: 8) {
                                        Text(CleanerByteFormatter.format(item.logicalSizeBytes))
                                            .font(.system(size: 11.5).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Text(verbatim: item.canonicalPath)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                Spacer(minLength: 8)
                                Button(L("纳管")) {
                                    Task { await controller.adoptHubAssets(paths: [item.canonicalPath]) }
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)

                                Button(L("忽略")) {
                                    Task { await controller.ignoreHubUnmanaged(path: item.canonicalPath) }
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Tab 3: Duplicate & Space Health View

struct AIModelHubHealthView: View {
    @ObservedObject var controller: AIWorkbenchController
    let palette: SettingsPalette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                if let health = controller.hubHealth {
                    // 1. Duplicate groups
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L("重复权重组（%ld）· 可省 %@", health.duplicateGroups.count, CleanerByteFormatter.format(health.totalReclaimableBytes)))
                                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            Spacer()
                            if !health.duplicateGroups.isEmpty {
                                Button(L("预览去重方案…")) {
                                    Task { await controller.openDedupePreview() }
                                }
                                .buttonStyle(.borderedProminent)
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                            }
                        }

                        if health.duplicateGroups.isEmpty {
                            SettingsBanner(tone: .info, symbol: "checkmark.circle", title: L("未发现重复权重文件"), detail: L("已通过两阶段 BLAKE3 / SHA-256 指纹核验。"))
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(health.duplicateGroups.enumerated()), id: \.element.id) { idx, group in
                                    if idx > 0 { SettingsCardDivider() }
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(String(group.sha256.prefix(12)) + "…")
                                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            PrismBadgePill(
                                                text: L("可省 %@", CleanerByteFormatter.format(group.reclaimableBytes)),
                                                textColor: AIContrastColor.successText(colorScheme),
                                                bgTint: .green
                                            )
                                            Spacer()
                                            Text(group.keepReason)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(verbatim: group.keepCanonicalPath)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    .padding(12)
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 10).fill(palette.nestedCardFill))
                        }
                    }

                    // 2. Partial artifacts (.part / .incomplete / .tmp)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L("残余分片（%ld）· 共 %@", health.partialArtifacts.count, CleanerByteFormatter.format(health.totalPartialBytes)))
                                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            Spacer()
                            if !health.partialArtifacts.isEmpty {
                                Button(L("清理安全可移除项")) {
                                    Task { await controller.cleanupHubPartials() }
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                            }
                        }

                        if health.partialArtifacts.isEmpty {
                            Text(L("未发现孤立 .part / .incomplete / .tmp 残余文件。"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(health.partialArtifacts.enumerated()), id: \.element.id) { idx, item in
                                    if idx > 0 { SettingsCardDivider() }
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(URL(fileURLWithPath: item.path).lastPathComponent)
                                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                                    .lineLimit(1)
                                                PrismBadgePill(text: AIModelHubAsset.toolDisplayName(item.sourceTool), textColor: .secondary, bgTint: .gray)
                                                if item.isActiveDownload {
                                                    PrismBadgePill(text: L("下载占用"), textColor: AIContrastColor.warningText(colorScheme), bgTint: .orange)
                                                } else if item.quietWindowBlocked {
                                                    PrismBadgePill(text: L("24h 静默保护"), textColor: .secondary, bgTint: .gray)
                                                }
                                            }
                                            Text(verbatim: item.path)
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer()
                                        Text(CleanerByteFormatter.format(item.sizeBytes))
                                            .font(.system(size: 11.5).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        if !item.isActiveDownload {
                                            Button(L("移至废纸篓")) {
                                                Task { await controller.cleanupHubPartials(paths: [item.path], ignoreQuietWindow: true) }
                                            }
                                            .nativeButtonHover()
                                            .controlSize(.regular)
                                            .frame(minHeight: 28)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 10).fill(palette.nestedCardFill))
                        }
                    }

                    // 3. Broken links & offline volumes
                    if !health.brokenLinks.isEmpty || !health.offlineVolumes.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L("断链与离线卷"))
                                .font(.system(size: 12.5, weight: .semibold))
                            ForEach(health.offlineVolumes) { vol in
                                SettingsBanner(
                                    tone: .warning,
                                    symbol: "externaldrive.badge.xmark",
                                    title: L("离线卷（%ld 项受影响）", vol.affectedAssets),
                                    detail: vol.rootPath
                                )
                            }
                            ForEach(health.brokenLinks) { link in
                                Text(verbatim: "\(link.path) -> \(link.target)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(AIContrastColor.warningText(colorScheme))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                } else {
                    PrismSkeletonList(rowCount: 3)
                }
            }
            .padding(16)
        }
        .onAppear {
            if controller.hubHealth == nil {
                Task { await controller.refreshModelHub(runScan: false) }
            }
        }
    }
}

// MARK: - Sheets (Dedupe Preview / 5-Step Delete / Storage Migration / Scan Roots / Cross-Volume Confirm)

struct AIDedupePreviewSheet: View {
    let preview: AIModelHubDedupePreview
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "square.on.square.dashed")
                    .foregroundStyle(AIContrastColor.successText(colorScheme))
                    .font(.system(size: 18))
                Text(L("去重省空间预览（SHA-256 核验）"))
                    .font(.headline)
            }
            Text(L("预计共释放 %@（%ld 组重复）。执行前将二次核验全量 SHA-256；OpenBot / HF 只读目录始终保留为主源，被替换副本移入废纸篓。", CleanerByteFormatter.format(preview.totalReclaimableBytes), preview.groups.count))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(preview.groups) { g in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(L("保留主源"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(AIContrastColor.successText(colorScheme))
                                Spacer()
                                Text(CleanerByteFormatter.format(g.reclaimableBytes))
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            }
                            Text(verbatim: g.keepCanonicalPath)
                                .font(.system(size: 10.5, design: .monospaced))
                                .textSelection(.enabled)
                            ForEach(g.replaceTargets, id: \.self) { t in
                                Text(L("将替换：%@", t))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))
                    }
                }
            }
            .frame(maxHeight: 280)

            HStack {
                Spacer()
                Button(L("取消"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("确认去重"), action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(palette.canvasBackground)
    }
}

struct AIModelHubDeleteConfirmSheet: View {
    let pending: AIPendingHubDelete
    let onCancel: () -> Void
    let onConfirm: (Bool) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let p = pending.preview
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: p.isReadonlySource ? "link.badge.minus" : "trash.fill")
                    .foregroundStyle(p.isReadonlySource ? Color.orange : AIContrastColor.dangerText(colorScheme))
                    .font(.system(size: 18))
                Text(p.isReadonlySource ? L("解除只读引用") : L("确认删除模型"))
                    .font(.headline)
            }

            Text(pending.asset.displayName)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))

            SettingsBanner(
                tone: .warning,
                symbol: p.isActiveInUse ? "exclamationmark.octagon.fill" : "info.circle.fill",
                title: p.isActiveInUse ? L("当前不可删除") : L("实际空间释放提示"),
                detail: p.activeReason ?? p.freedHint
            )

            HStack {
                Spacer()
                Button(L("取消"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                if p.isReadonlySource {
                    Button(L("仅移除引用")) { onConfirm(true) }
                        .buttonStyle(.borderedProminent)
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                        .disabled(p.isActiveInUse)
                } else {
                    Button(p.usesOllamaAPI ? L("确认注销删除") : L("移入废纸篓")) { onConfirm(false) }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                        .disabled(p.isActiveInUse)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(palette.canvasBackground)
    }
}

@MainActor
private final class AIStorageSheetUIState: ObservableObject {
    @Published var targetPath = ""
}

struct AIModelHubStorageSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool
    @StateObject private var ui = AIStorageSheetUIState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("中央模型库存储位置与迁移"))
                    .font(.headline)
                Spacer()
                Button(L("关闭")) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L("当前中央库路径"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text(verbatim: controller.hubSettings?.hubRootDir ?? "-")
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(palette.nestedCardFill))
            }

            HStack(spacing: 8) {
                TextField(L("选择新的目录（如外置 SSD）…"), text: $ui.targetPath)
                    .textFieldStyle(.roundedBorder)
                Button(L("选择目录…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    if panel.runModal() == .OK, let url = panel.url {
                        ui.targetPath = url.path
                        Task { await controller.previewHubMigration(targetRoot: url.path) }
                    }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }

            if let plan = controller.hubMigrationPlan {
                SettingsBanner(
                    tone: plan.sufficientSpace ? .info : .warning,
                    symbol: plan.sufficientSpace ? "externaldrive.fill" : "exclamationmark.triangle.fill",
                    title: plan.isCrossVolume ? L("跨卷迁移预检（需拷贝并校验 SHA-256）") : L("同卷迁移预检"),
                    detail: L("共 %ld 项（%@），目标卷剩余 %@", plan.assetCount, CleanerByteFormatter.format(plan.totalBytes), CleanerByteFormatter.format(plan.targetFreeBytes))
                )
            }

            if controller.isMigratingHub {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(controller.hubMigrationStatus ?? L("正在迁移并校验 SHA-256…"))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(
                L("拔出外置 SSD 时保留元数据并标为「离线（未挂载）」"),
                isOn: Binding(
                    get: { (controller.hubSettings?.offlineVolumePolicy ?? "keep_readonly") == "keep_readonly" },
                    set: { keep in Task { await controller.updateHubOfflinePolicy(keep ? "keep_readonly" : "hide") } }
                )
            )
            .toggleStyle(.switch)
            .controlSize(.small)

            HStack {
                Spacer()
                Button(L("校验并开始迁移…")) {
                    let target = ui.targetPath
                    Task {
                        if await controller.applyHubMigration(targetRoot: target) {
                            isPresented = false
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(ui.targetPath.isEmpty || controller.isMigratingHub || (controller.hubMigrationPlan?.sufficientSpace == false))
            }
        }
        .padding(20)
        .frame(width: 540)
        .background(palette.canvasBackground)
    }
}

struct AIModelHubScanRootsSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let dirs = controller.hubSettings?.customScanDirs ?? []
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("自定义扫描目录"))
                    .font(.headline)
                Spacer()
                Button(L("添加目录…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    if panel.runModal() == .OK, let url = panel.url {
                        Task { await controller.addCustomScanDir(path: url.path, readonly: false) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }

            if dirs.isEmpty {
                Text(L("尚未添加自定义扫描目录（默认已自动扫描 OpenBot、HF Hub、Ollama、ComfyUI、LM Studio、Magpie 等）。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(dirs.enumerated()), id: \.element.id) { idx, d in
                        if idx > 0 { SettingsCardDivider() }
                        HStack {
                            Text(verbatim: d.path)
                                .font(.system(size: 11.5, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button(L("移除")) {
                                Task { await controller.removeCustomScanDir(path: d.path) }
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                        .padding(10)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))
            }

            HStack {
                Spacer()
                Button(L("完成")) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 500)
        .background(palette.canvasBackground)
    }
}

struct AICrossVolumeAdoptSheet: View {
    let pending: AIPendingCrossVolumeAdopt
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            Text(L("确认跨卷复制"))
                .font(.headline)
            Text(L("所选模型（%ld 项）与中央库不在同一磁盘卷，继续执行将触发物理拷贝。是否允许跨卷复制？", pending.paths.count))
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("取消"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("允许跨卷复制"), action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(palette.canvasBackground)
    }
}
