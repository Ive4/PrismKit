// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class LocalModelInstalledUIState: ObservableObject {
    @Published var filterText = ""
    @Published var formatFilter: LocalModelFormatFilter = .all
    @Published var capabilityFilter: LocalModelCapabilityFilter = .all
    @Published var isInspectorPresented = false
}

struct LocalModelInstalledView: View {
    @ObservedObject var controller: LocalModelController
    @ObservedObject var configStore: ConfigStore
    let onOpenSettings: (SettingsItem.ID?) -> Void

    @StateObject private var ui = LocalModelInstalledUIState()
    @FocusState private var searchFocused: Bool

    private var filteredModels: [LocalInstalledModel] {
        let q = ui.filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return controller.installedModels.filter { model in
            if ui.formatFilter == .mlx && model.backend != .mlx { return false }
            if ui.formatFilter == .gguf && model.backend != .llamaCpp { return false }
            if !ui.capabilityFilter.matches(model.effectiveCapabilities) { return false }
            if !q.isEmpty {
                let capTerms = model.effectiveCapabilities.flatMap { [$0.title] + $0.searchKeywords }.joined(separator: " ")
                let densityTerms = ([model.architectureDensity.title] + model.architectureDensity.searchKeywords).joined(separator: " ")
                let traitTerms = model.traits.flatMap { [$0.title] + $0.searchKeywords }.joined(separator: " ")
                let hay = "\(model.displayName) \(model.architecture ?? "") \(model.quantization ?? "") \(model.sourceRepo ?? "") \(capTerms) \(densityTerms) \(traitTerms)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    private var availableCapabilityFilters: [LocalModelCapabilityFilter] {
        let present = Set(controller.installedModels.flatMap(\.effectiveCapabilities))
        return LocalModelCapabilityFilter.allCases.filter { filter in
            guard let cap = filter.capability else { return true }
            return present.contains(cap) || ui.capabilityFilter == filter
        }
    }

    private var selectedModel: LocalInstalledModel? {
        guard let id = controller.selectedModelID else { return nil }
        return controller.installedModels.first { $0.id == id }
    }

    private var totalDiskBytes: Int64 {
        controller.installedModels.reduce(0) { $0 + $1.sizeBytes }
    }

    private var needsLlamaBanner: Bool {
        !controller.runtimeStatus.hasLlamaCpp && (controller.installedModels.contains { $0.backend == .llamaCpp } || !controller.runtimeStatus.hasMLX)
    }

    private var needsMLXBanner: Bool {
        !controller.runtimeStatus.hasMLX && controller.installedModels.contains { $0.backend == .mlx }
    }

    var body: some View {
        PrismInspectorSplit(
            isPresented: $ui.isInspectorPresented,
            inspectorWidth: PrismLayout.modelInspectorWidth,
            inlineMinWidth: PrismLayout.modelInspectorInlineMinWidth
        ) {
            mainPane
        } inspector: {
            inspectorPane
        }
        .sheet(item: $controller.pendingDeleteModel) { model in
            deleteConfirmSheet(model)
        }
        .onReceive(NotificationCenter.default.publisher(for: LocalModelWindowController.focusSearchNotification)) { _ in
            if controller.selectedSection == .installed {
                searchFocused = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: LocalModelWindowController.closeInspectorNotification)) { _ in
            ui.isInspectorPresented = false
        }
    }

    private var mainPane: some View {
        VStack(spacing: 0) {
            if needsLlamaBanner || needsMLXBanner {
                VStack(spacing: 8) {
                    if needsLlamaBanner {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "terminal.fill",
                            title: L("未检测到 llama-server（llama.cpp）"),
                            detail: L("安装后即可在 Apple Silicon 上零 Python 依赖运行 GGUF 模型并支持 --jinja 工具调用。"),
                            primaryTitle: controller.isInstallingRuntime ? L("正在安装…") : L("一键安装 llama.cpp"),
                            primaryAction: { Task { await controller.installLlamaCpp() } },
                            secondaryTitle: L("选择已有路径"),
                            secondaryAction: { chooseLlamaServerBinary() }
                        )
                    }
                    if needsMLXBanner {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "bolt.circle.fill",
                            title: L("未检测到 MLX 推理环境"),
                            detail: L("通过 uv 一键创建隔离虚拟环境并安装 mlx-lm / mlx-vlm（可选 vllm-mlx）。"),
                            primaryTitle: controller.isInstallingRuntime ? L("正在配置…") : L("一键配置 MLX"),
                            primaryAction: { Task { await controller.installMLXEnvironment(includeVLLM: true) } },
                            secondaryTitle: L("仅 mlx-lm"),
                            secondaryAction: { Task { await controller.installMLXEnvironment(includeVLLM: false) } }
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }

            // Filter & import toolbar
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    PrismSearchField(
                        text: $ui.filterText,
                        placeholder: L("筛选名称、能力、稠密/MoE…"),
                        focus: $searchFocused
                    )

                    PrismSegmentedControl(
                        items: LocalModelFormatFilter.allCases,
                        selection: $ui.formatFilter,
                        title: { $0.title },
                        equalWidth: false
                    )

                    LocalModelGuidePopoverButton()

                    Button(L("导入本地模型")) {
                        importLocalModelPanel()
                    }
                    .buttonStyle(.prism(.secondary, size: .regular))
                }

                if availableCapabilityFilters.count > 2 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(availableCapabilityFilters) { filter in
                                PrismChipButton(
                                    title: filter.title,
                                    symbol: filter.symbol,
                                    size: .compact,
                                    tint: .blue,
                                    isSelected: ui.capabilityFilter == filter
                                ) {
                                    ui.capabilityFilter = filter
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if !controller.runningWorkers.isEmpty {
                        loadedSection
                    }

                    diskListSection
                }
                .padding(16)
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            HStack(spacing: 8) {
                Text(L("共 %ld 个模型 · 占用 %@", controller.installedModels.count, PrismByteFormatter.format(totalDiskBytes)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(PrismColors.textSecondary)
                if controller.lastScanElapsedMs > 0 {
                    Text(L("· 扫描 %ld ms", Int(controller.lastScanElapsedMs)))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(PrismColors.textTertiary)
                }
                Spacer()
                Text(verbatim: configStore.config.localModels.resolvedModelsDirectoryURL.path)
                    .font(PrismTypography.monospaced(10.5))
                    .foregroundStyle(PrismColors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button(L("访达打开")) {
                    let url = configStore.config.localModels.resolvedModelsDirectoryURL
                    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(url)
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var loadedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("当前常驻内存（%ld）", controller.runningWorkers.count))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(PrismColors.textSecondary)
                Text(verbatim: "·")
                    .foregroundStyle(PrismColors.textTertiary)
                Text("\(PrismByteFormatter.format(controller.totalHotRSSBytes)) / \(controller.totalMemoryGB) GB")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(PrismColors.textSecondary)
                Spacer()
                Button(L("一键全部卸载")) {
                    controller.unloadAllModels()
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }

            VStack(spacing: 0) {
                ForEach(Array(controller.runningWorkers.enumerated()), id: \.element.id) { idx, worker in
                    if idx > 0 { SettingsCardDivider() }
                    HStack(spacing: 10) {
                        Circle().fill(Color.green).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(worker.displayName)
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                                PrismBadgePill(text: worker.engineLabel, textColor: PrismColors.statusSafeText, bgTint: .green)
                            }
                            HStack(spacing: 8) {
                                Text("RSS \(PrismByteFormatter.format(worker.rssBytes))")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(PrismColors.textSecondary)
                                Text("ctx \(worker.contextLength)")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(PrismColors.textSecondary)
                                if let tps = worker.lastTokensPerSec, tps > 0 {
                                    Text(String(format: "%.1f tok/s", tps))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(PrismColors.statusInfoText)
                                }
                                if configStore.config.localModels.idleUnloadEnabled {
                                    let rem = worker.remainingIdleText(now: controller.countdownNow, timeoutSeconds: configStore.config.localModels.idleTimeoutSeconds)
                                    Text(worker.activeRequests > 0 ? L("推理中…") : L("闲置 %@", rem))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(PrismColors.textTertiary)
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        Button(L("试聊")) {
                            controller.openInBenchmark(worker.modelID)
                        }
                        .buttonStyle(.prism(.secondary, size: .small))

                        Button(L("立即卸载")) {
                            controller.unloadModel(worker.modelID)
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(PrismColors.fillSecondary)
            )
        }
    }

    private var diskListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("已纳管模型（%ld）", filteredModels.count))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(PrismColors.textSecondary)
                Spacer()
                if !controller.unmanagedCandidates.isEmpty {
                    Button(L("发现 %ld 个未纳管模型", controller.unmanagedCandidates.count)) {
                        controller.selectedSection = .discovery
                    }
                    .buttonStyle(.prism(.soft, size: .small))
                }
            }

            if controller.isScanning && controller.installedModels.isEmpty {
                PrismSkeletonList(rowCount: 4)
            } else if filteredModels.isEmpty {
                PrismHeroStage(
                    symbol: "shippingbox",
                    tint: .purple,
                    title: controller.installedModels.isEmpty ? L("尚未添加本地模型") : L("没有匹配的模型"),
                    subtitle: L("模型由你自行挑选：可前往「探索与下载」搜索 Hugging Face / 魔搭仓库，或直接导入本机已有的 GGUF / MLX 目录。"),
                    primaryTitle: L("前往探索与下载"),
                    primarySymbol: "arrow.down.circle.fill",
                    primaryAction: { controller.selectedSection = .explore },
                    secondaryTitle: L("导入本机模型…"),
                    secondaryAction: { importLocalModelPanel() }
                )
                .frame(minHeight: 300)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(filteredModels.enumerated()), id: \.element.id) { idx, model in
                        if idx > 0 { SettingsCardDivider() }
                        modelRow(model)
                    }
                }
            }
        }
    }

    private func modelRow(_ model: LocalInstalledModel) -> some View {
        let isHot = controller.runningWorkers.contains { $0.modelID == model.id }
        let isSelected = controller.selectedModelID == model.id && ui.isInspectorPresented
        let isToolBinding = configStore.config.localModels.activeToolModelID == model.id
        let isVisionBinding = configStore.config.localModels.activeVisionModelID == model.id
        let isTranslationBinding = configStore.config.translation.provider == .openAI
            && configStore.config.translation.openAIModel == model.id
        let fit = LocalMemoryFitLevel.evaluate(modelBytes: model.sizeBytes)

        return Button {
            controller.selectedModelID = model.id
            ui.isInspectorPresented = true
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(isHot ? Color.green : PrismColors.textTertiary.opacity(0.45))
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(model.displayName)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        PrismBadgePill(
                            text: model.backend.shortBadge,
                            textColor: PrismContrastColor.purple(.light),
                            bgTint: .purple
                        )

                        if let quant = model.quantization, !quant.isEmpty {
                            let quantInfo = LocalQuantizationGuide.info(for: quant)
                            PrismBadgePill(text: quant, textColor: PrismColors.statusNeutralText, bgTint: .secondary)
                                .help(quantInfo?.summary ?? "")
                        }
                        LocalModelDensityBadge(
                            density: model.architectureDensity,
                            activeParameterSize: model.activeParameterSize,
                            expertCount: model.expertCount,
                            activeExpertCount: model.activeExpertCount
                        )
                        if isToolBinding {
                            PrismBadgePill(text: L("Alma 工具模型"), textColor: PrismColors.statusSafeText, bgTint: .green)
                        }
                        if isVisionBinding {
                            PrismBadgePill(text: L("Alma 视觉模型"), textColor: PrismColors.statusInfoText, bgTint: .blue)
                        }
                        if isTranslationBinding {
                            PrismBadgePill(text: L("翻译模型"), textColor: PrismColors.statusCheckText, bgTint: .orange)
                        }
                    }

                    LocalModelCapabilityStrip(
                        capabilities: model.effectiveCapabilities,
                        traits: model.traits,
                        style: .compactRow
                    )

                    HStack(spacing: 8) {
                        if let param = model.parameterSize, !param.isEmpty {
                            Text(param)
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(PrismColors.textSecondary)
                        }
                        Text(PrismByteFormatter.format(model.sizeBytes))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(PrismColors.textSecondary)
                        LocalMemoryFitBadge(level: fit)
                        Text(model.originDisplayName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(PrismColors.textTertiary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if controller.busyModelIDs.contains(model.id) {
                    ProgressView().controlSize(.small)
                }

                Menu {
                    Button(L("设为 Alma 工具模型 (local-tool)")) {
                        Task { await controller.bindAsAlmaToolModel(model) }
                    }
                    if model.supportsVision {
                        Button(L("设为 Alma 视觉模型 (local-vision)")) {
                            Task { await controller.bindAsAlmaVisionModel(model) }
                        }
                    }
                    Button(L("设为 PrismKit 翻译模型")) {
                        controller.bindAsPrismTranslationModel(model)
                    }
                    Divider()
                    Button(L("在试聊测速中打开")) {
                        controller.openInBenchmark(model.id)
                    }
                    if isHot {
                        Button(L("立即卸载")) { controller.unloadModel(model.id) }
                    } else {
                        Button(L("预热加载到内存")) {
                            Task { await controller.preloadModel(model) }
                        }
                    }
                    Divider()
                    Button(L("在访达中显示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.canonicalPath)])
                    }
                    Button(model.isReadonlyExternal ? L("解除引用…") : L("移入废纸篓…"), role: .destructive) {
                        controller.pendingDeleteModel = model
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 13.5))
                        .foregroundStyle(PrismColors.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel(L("更多操作"))

                Toggle("", isOn: Binding(
                    get: { model.enabled },
                    set: { controller.toggleModelEnabled(model, enabled: $0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(L("启用或停用该模型对网关的暴露"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? PrismColors.fillSecondary : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private var inspectorPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(selectedModel?.displayName ?? L("模型详情"))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                PrismIconButton(symbol: "xmark", size: .row, helpText: L("关闭")) {
                    ui.isInspectorPresented = false
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            if let model = selectedModel {
                let isHot = controller.runningWorkers.contains { $0.modelID == model.id }
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 14) {
                        // Quick bindings
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L("快速绑定"))
                                .font(PrismTypography.metadataEmphasis)
                                .foregroundStyle(PrismColors.textSecondary)

                            Button {
                                Task { await controller.bindAsAlmaToolModel(model) }
                            } label: {
                                Label(
                                    configStore.config.localModels.activeToolModelID == model.id ? L("当前已绑为 Alma 工具模型") : L("设为 Alma 工具模型"),
                                    systemImage: "wrench.and.screwdriver.fill"
                                )
                            }
                            .buttonStyle(.prism(configStore.config.localModels.activeToolModelID == model.id ? .secondary : .primary, size: .regular, width: .fill))

                            if model.supportsVision {
                                Button {
                                    Task { await controller.bindAsAlmaVisionModel(model) }
                                } label: {
                                    Label(L("设为 Alma 视觉模型"), systemImage: "eye.fill")
                                }
                                .buttonStyle(.prism(.secondary, size: .regular, width: .fill))
                            }

                            Button {
                                controller.bindAsPrismTranslationModel(model)
                            } label: {
                                Label(L("设为 PrismKit 翻译模型"), systemImage: "character.book.closed.fill")
                            }
                            .buttonStyle(.prism(.secondary, size: .regular, width: .fill))
                        }

                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                        // Capabilities & Traits
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(L("能力与特性"))
                                    .font(PrismTypography.metadataEmphasis)
                                    .foregroundStyle(PrismColors.textSecondary)
                                Spacer()
                                LocalModelGuidePopoverButton()
                            }

                            LocalModelCapabilityStrip(
                                capabilities: model.effectiveCapabilities,
                                density: model.architectureDensity,
                                activeParameterSize: model.activeParameterSize,
                                expertCount: model.expertCount,
                                activeExpertCount: model.activeExpertCount,
                                traits: model.traits,
                                style: .detailFlow
                            )

                            if model.traits.contains(.base) {
                                Text(L("这是未经对话微调的基座模型（Base），直接聊天效果不佳。"))
                                    .font(PrismTypography.metadata)
                                    .foregroundStyle(PrismColors.statusCheckText)
                            } else if model.effectiveCapabilities.contains(.embedding) && !model.effectiveCapabilities.contains(.text) {
                                Text(L("这是向量/重排模型，适合检索与 RAG，不能用于对话。"))
                                    .font(PrismTypography.metadata)
                                    .foregroundStyle(PrismColors.statusCheckText)
                            } else if model.effectiveCapabilities.contains(.imageGeneration) && !model.effectiveCapabilities.contains(.text) {
                                Text(L("这是生图模型，不能用于文本对话或 Alma 工具模型。"))
                                    .font(PrismTypography.metadata)
                                    .foregroundStyle(PrismColors.statusCheckText)
                            }
                        }

                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                        // Metadata
                        VStack(alignment: .leading, spacing: 8) {
                            kvRow(L("后端"), model.backend.title)
                            kvRow(L("体积"), PrismByteFormatter.format(model.sizeBytes))
                            if let arch = model.architecture { kvRow(L("架构"), arch) }
                            kvRow(
                                L("架构形态"),
                                model.architectureDensity.detailSummary(
                                    activeParameterSize: model.activeParameterSize,
                                    expertCount: model.expertCount,
                                    activeExpertCount: model.activeExpertCount
                                )
                            )
                            if let param = model.parameterSize { kvRow(L("参数规模"), param) }
                            if let quant = model.quantization {
                                if let info = LocalQuantizationGuide.info(for: quant) {
                                    kvRow(L("量化"), "\(quant) · \(info.tierTitle)")
                                } else {
                                    kvRow(L("量化"), quant)
                                }
                            }
                            if let ctx = model.contextLength {
                                kvRow(L("上下文"), "\(LocalQuantizationGuide.formatContextLength(ctx)) (\(ctx))")
                            }
                            if model.shardCount > 1 { kvRow(L("分片数"), "\(model.shardCount)") }
                            if let mm = model.mmprojPath {
                                kvRow(L("视觉投影"), URL(fileURLWithPath: mm).lastPathComponent)
                            }
                            kvRow(L("来源"), model.originDisplayName)
                            HStack {
                                Text(L("内存适配"))
                                    .font(PrismTypography.metadata)
                                    .foregroundStyle(PrismColors.textSecondary)
                                Spacer()
                                LocalMemoryFitBadge(level: LocalMemoryFitLevel.evaluate(modelBytes: model.sizeBytes))
                            }
                        }

                        if model.backend == .llamaCpp {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("SHA-256")
                                        .font(PrismTypography.metadata)
                                        .foregroundStyle(PrismColors.textSecondary)
                                    Spacer()
                                    if controller.isComputingSHA {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Button(model.sha256 == nil ? L("计算校验和") : L("重新核验")) {
                                            Task { await controller.computeSHA256(for: model) }
                                        }
                                        .buttonStyle(.prism(.quiet, size: .small))
                                    }
                                }
                                if let sha = model.sha256 {
                                    Text(verbatim: sha)
                                        .font(PrismTypography.monospaced(10))
                                        .textSelection(.enabled)
                                        .padding(8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(PrismColors.fillSecondary))
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("物理路径"))
                                .font(PrismTypography.metadata)
                                .foregroundStyle(PrismColors.textSecondary)
                            Text(verbatim: model.canonicalPath)
                                .font(PrismTypography.monospaced(10.5))
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 6).fill(PrismColors.fillSecondary))
                        }

                        HStack(spacing: 8) {
                            Button(L("试聊")) {
                                controller.openInBenchmark(model.id)
                            }
                            .buttonStyle(.prism(.secondary, size: .small, width: .fill))

                            if isHot {
                                Button(L("立即卸载")) {
                                    controller.unloadModel(model.id)
                                }
                                .buttonStyle(.prism(.secondary, size: .small, width: .fill))
                            } else {
                                Button(L("预热加载")) {
                                    Task { await controller.preloadModel(model) }
                                }
                                .buttonStyle(.prism(.secondary, size: .small, width: .fill))
                            }
                        }
                    }
                    .padding(14)
                }

                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                HStack {
                    Button(L("在访达中显示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.canonicalPath)])
                    }
                    .buttonStyle(.prism(.secondary, size: .small))

                    Spacer()

                    Button(model.isReadonlyExternal ? L("解除引用") : L("删除")) {
                        controller.pendingDeleteModel = model
                    }
                    .buttonStyle(.prism(.destructive, size: .small))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            } else {
                Spacer()
                Text(L("点击左侧模型查看详情与快速绑定"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
    }

    private func kvRow(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key)
                .font(PrismTypography.metadata)
                .foregroundStyle(PrismColors.textSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(PrismColors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func deleteConfirmSheet(_ model: LocalInstalledModel) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.isReadonlyExternal ? L("解除外部模型引用") : L("确认删除模型"))
                .font(PrismTypography.sectionTitle)

            Text(
                model.isReadonlyExternal
                ? L("仅从 PrismKit 移除「%@」的只读引用，绝不删除原始权重文件。", model.displayName)
                : L("将把「%@」移入废纸篓，预计释放 %@。", model.displayName, PrismByteFormatter.format(model.sizeBytes))
            )
            .font(PrismTypography.callout)
            .foregroundStyle(PrismColors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button(L("取消")) { controller.pendingDeleteModel = nil }
                    .buttonStyle(.prism(.secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                Button(model.isReadonlyExternal ? L("解除引用") : L("移入废纸篓")) {
                    Task { await controller.confirmDeleteModel(model) }
                }
                .buttonStyle(.prism(.destructive, size: .regular))
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(PrismColors.surfaceBase)
    }

    private func importLocalModelPanel() {
        let panel = NSOpenPanel()
        panel.title = L("选择 GGUF 模型文件或 MLX 模型目录")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            Task { await controller.importLocalURL(url) }
        }
    }

    private func chooseLlamaServerBinary() {
        let panel = NSOpenPanel()
        panel.title = L("选择 llama-server 可执行文件")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            configStore.config.localModels.customLlamaServerPath = url.path
            Task { await controller.refreshRuntimesOnly() }
        }
    }
}
