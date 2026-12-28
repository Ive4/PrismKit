// SPDX-License-Identifier: MIT

import SwiftUI

@MainActor
private final class LocalModelExploreUIState: ObservableObject {
    @Published var directInputError: String?
    @Published var selectedCandidateForSheet: LocalRemoteModelCandidate?
    @Published var selectedVariantID: String?
    @Published var pendingOversizedVariant: (variant: LocalRemoteVariant, source: LocalModelRegistrySource)?
    @Published var queueExpanded = true
    var debounceTask: Task<Void, Never>?
}

struct LocalModelExploreView: View {
    @ObservedObject var controller: LocalModelController
    @ObservedObject var configStore: ConfigStore

    @StateObject private var ui = LocalModelExploreUIState()
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            filterHeader
            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            HStack(spacing: 8) {
                Text(summaryText)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(PrismColors.textSecondary)
                Spacer()
                if controller.isSearching && !controller.searchResults.isEmpty {
                    ProgressView().controlSize(.mini)
                }
                LocalModelGuidePopoverButton()
                PrismIconButton(
                    symbol: "arrow.clockwise",
                    size: .row,
                    helpText: L("刷新列表")
                ) {
                    Task { await controller.performSearch(reset: true) }
                }
                .disabled(controller.isSearching)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if let err = controller.searchError {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "wifi.exclamationmark",
                            title: L("检索模型失败"),
                            detail: err,
                            primaryTitle: controller.exploreSource == .huggingface ? L("切换 HF-Mirror 重试") : L("重试"),
                            primaryAction: {
                                if controller.exploreSource == .huggingface {
                                    configStore.config.localModels.hfMirrorMode = .hfMirror
                                }
                                Task { await controller.performSearch(reset: true) }
                            },
                            secondaryTitle: controller.exploreSource == .huggingface ? L("前往魔搭") : nil,
                            secondaryAction: controller.exploreSource == .huggingface ? {
                                controller.exploreSource = .modelscope
                                Task { await controller.performSearch(reset: true) }
                            } : nil
                        )
                    }

                    if controller.isSearching && controller.searchResults.isEmpty {
                        PrismSkeletonList(rowCount: 6)
                    } else if controller.searchResults.isEmpty {
                        Text(L("未找到匹配模型，可在上方输入完整 org/repo 标识直接解析下载。"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else {
                        LazyVStack(spacing: 0) {
                            let items = controller.searchResults
                            let triggerIdx = max(0, items.count - 4)
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 { SettingsCardDivider() }
                                candidateRow(item)
                                    .onAppear {
                                        if idx >= triggerIdx && controller.searchHasMore && !controller.isLoadingMore && !controller.isSearching {
                                            Task { await controller.performSearch(reset: false) }
                                        }
                                    }
                            }
                        }

                        if controller.searchHasMore {
                            HStack {
                                Spacer()
                                if controller.isLoadingMore {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Button(L("加载更多")) {
                                        Task { await controller.performSearch(reset: false) }
                                    }
                                    .buttonStyle(.prism(.secondary, size: .regular))
                                }
                                Spacer()
                            }
                            .padding(.vertical, 10)
                        }
                    }
                }
                .padding(16)
            }

            if !controller.downloadJobs.isEmpty {
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                downloadQueueSection
            }
        }
        .onAppear {
            if controller.searchResults.isEmpty && !controller.isSearching {
                Task { await controller.performSearch(reset: true) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: LocalModelWindowController.focusSearchNotification)) { _ in
            if controller.selectedSection == .explore {
                searchFocused = true
            }
        }
        .sheet(item: $ui.selectedCandidateForSheet) { candidate in
            variantPickerSheet(candidate)
        }
        .sheet(isPresented: Binding(
            get: { ui.pendingOversizedVariant != nil },
            set: { if !$0 { ui.pendingOversizedVariant = nil } }
        )) {
            if let pending = ui.pendingOversizedVariant {
                oversizedSheet(pending.variant, source: pending.source)
            }
        }
    }

    private var summaryText: String {
        let shown = controller.searchResults.count
        if controller.exploreSource == .modelscope {
            return L("魔搭仓库 · 已加载 %ld 个", shown)
        }
        return L("Hugging Face · 已加载 %ld 个", shown)
    }

    private var filterHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PrismSegmentedControl(
                    items: LocalModelRegistrySource.allCases,
                    selection: $controller.exploreSource,
                    title: { $0.title },
                    equalWidth: false
                )
                .onChange(of: controller.exploreSource) {
                    ui.directInputError = nil
                    Task { await controller.performSearch(reset: true) }
                }

                if controller.exploreSource == .huggingface {
                    HStack(spacing: 4) {
                        ForEach(LocalHFMirrorMode.allCases) { mode in
                            PrismChipButton(
                                title: mode.title,
                                size: .compact,
                                isSelected: configStore.config.localModels.hfMirrorMode == mode
                            ) {
                                configStore.config.localModels.hfMirrorMode = mode
                                Task { await controller.performSearch(reset: true) }
                            }
                        }
                    }
                }

                Spacer(minLength: 8)

                PrismSegmentedControl(
                    items: LocalModelFormatFilter.allCases,
                    selection: $controller.exploreFormat,
                    title: { $0.title },
                    equalWidth: false
                )
                .onChange(of: controller.exploreFormat) {
                    Task { await controller.performSearch(reset: true) }
                }

                PrismSegmentedControl(
                    items: LocalModelSortOrder.allCases,
                    selection: $controller.exploreSort,
                    title: { $0.title },
                    equalWidth: false
                )
                .onChange(of: controller.exploreSort) {
                    Task { await controller.performSearch(reset: true) }
                }
            }

            if controller.exploreSource == .huggingface && configStore.config.localModels.hfMirrorMode == .custom {
                TextField("https://hf-mirror.com", text: $configStore.config.localModels.customHFMirrorURL)
                    .textFieldStyle(.roundedBorder)
                    .font(PrismTypography.monospaced(12))
            }

            HStack(spacing: 8) {
                PrismSearchField(
                    text: $controller.exploreQuery,
                    placeholder: L("搜索模型或粘贴 org/repo 直接拉取"),
                    isLoading: controller.isSearching,
                    onSubmit: {
                        ui.debounceTask?.cancel()
                        Task { await controller.performSearch(reset: true) }
                    },
                    onClear: {
                        ui.debounceTask?.cancel()
                        ui.directInputError = nil
                        Task { await controller.performSearch(reset: true) }
                    },
                    focus: $searchFocused
                )
                .onChange(of: controller.exploreQuery) {
                    ui.debounceTask?.cancel()
                    ui.debounceTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        guard !Task.isCancelled else { return }
                        await controller.performSearch(reset: true)
                    }
                }

                Button(L("解析并下载")) {
                    triggerDirectPull()
                }
                .buttonStyle(.prism(.primary, size: .regular))
                .disabled(controller.exploreQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let err = ui.directInputError {
                Text(err)
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.statusDangerText)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(LocalModelCapabilityFilter.allCases) { filter in
                        PrismChipButton(
                            title: filter.title,
                            symbol: filter.symbol,
                            size: .compact,
                            tint: .blue,
                            isSelected: controller.exploreCapability == filter
                        ) {
                            guard controller.exploreCapability != filter else { return }
                            controller.exploreCapability = filter
                            Task { await controller.performSearch(reset: true) }
                        }
                    }
                }
            }
        }
        .padding(16)
    }

    private func candidateRow(_ item: LocalRemoteModelCandidate) -> some View {
        let isLoading = controller.loadingVariantIDs.contains(item.repoID)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(item.repoID)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    ForEach(item.backends) { backend in
                        PrismBadgePill(
                            text: backend.shortBadge,
                            textColor: PrismContrastColor.purple(.light),
                            bgTint: .purple
                        )
                    }
                    if let param = item.parameterSize, !param.isEmpty {
                        PrismBadgePill(
                            text: param,
                            textColor: PrismColors.statusNeutralText,
                            bgTint: .secondary,
                            monospacedDigits: true
                        )
                    }
                    LocalModelDensityBadge(
                        density: item.architectureDensity,
                        activeParameterSize: item.activeParameterSize
                    )
                }

                LocalModelCapabilityStrip(
                    capabilities: item.capabilities,
                    traits: item.traits,
                    style: .compactRow,
                    showInstructBadge: true
                )

                HStack(spacing: 10) {
                    if item.downloads > 0 {
                        Text("↓ \(formatCompact(item.downloads))")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    if item.likes > 0 {
                        Text("♥ \(formatCompact(item.likes))")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    if let updated = item.updatedAt, !updated.isEmpty {
                        Text(String(updated.prefix(10)))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }
            }

            Spacer(minLength: 8)

            if isLoading {
                ProgressView().controlSize(.small)
            } else {
                Button(L("选择文件/量化")) {
                    Task { await openVariantPicker(for: item) }
                }
                .buttonStyle(.prism(.secondary, size: .regular))
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
    }

    private func openVariantPicker(for item: LocalRemoteModelCandidate) async {
        guard let inspection = await controller.fetchRepoInspection(for: item.repoID, source: item.source) else { return }
        if inspection.variants.isEmpty {
            controller.showToast(L("未在仓库中找到可用 GGUF 或 MLX 权重文件"), symbol: "exclamationmark.triangle.fill", tint: .orange, isError: true)
            return
        }
        var copy = item
        copy.variants = inspection.variants
        if copy.architecture == nil { copy.architecture = inspection.architecture }
        if copy.architectures.isEmpty { copy.architectures = inspection.architectures }
        ui.selectedVariantID = LocalQuantizationGuide.recommendedVariantID(in: inspection.variants) ?? inspection.variants.first?.id
        ui.selectedCandidateForSheet = copy
    }

    private func triggerDirectPull() {
        ui.directInputError = nil
        guard let parsed = LocalModelRegistryClient.parseDirectInput(controller.exploreQuery) else {
            ui.directInputError = L("请输入合法的 org/repo 或 Hugging Face / 魔搭仓库链接。")
            return
        }
        let targetSource = parsed.source ?? controller.exploreSource
        Task {
            guard let inspection = await controller.fetchRepoInspection(for: parsed.repoID, source: targetSource),
                  !inspection.variants.isEmpty else {
                ui.directInputError = L("未在该仓库中找到可用的 GGUF 或 MLX 文件。")
                return
            }
            let cand = LocalRemoteModelCandidate(
                id: "\(targetSource.rawValue):\(parsed.repoID)",
                repoID: parsed.repoID,
                author: "",
                title: parsed.repoID,
                source: targetSource,
                backends: Array(Set(inspection.variants.map(\.backend))),
                downloads: 0,
                likes: 0,
                updatedAt: nil,
                pipelineTag: inspection.pipelineTag,
                tags: inspection.tags,
                architecture: inspection.architecture,
                architectures: inspection.architectures,
                variants: inspection.variants
            )
            ui.selectedVariantID = LocalQuantizationGuide.recommendedVariantID(in: inspection.variants) ?? inspection.variants.first?.id
            ui.selectedCandidateForSheet = cand
        }
    }

    private var downloadQueueSection: some View {
        let activeCount = controller.downloadJobs.filter { $0.state.isActive }.count
        return VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { ui.queueExpanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: ui.queueExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L("下载队列（%ld 进行中 · %ld 总计）", activeCount, controller.downloadJobs.count))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                if controller.downloadJobs.contains(where: { $0.state.isTerminal }) {
                    Button(L("清理已完成")) {
                        controller.clearFinishedDownloads()
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if ui.queueExpanded {
                ScrollView(.vertical) {
                    VStack(spacing: 8) {
                        ForEach(controller.downloadJobs) { job in
                            downloadJobRow(job)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
                .frame(maxHeight: 180)
            }
        }
        .background(PrismColors.fillSecondary)
    }

    private func downloadJobRow(_ job: LocalModelDownloadJob) -> some View {
        let pct = Int((job.progressFraction * 100).rounded())
        let speedMB = job.bytesPerSec / (1024.0 * 1024.0)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(job.displayTitle)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                PrismBadgePill(text: job.source.shortBadge, textColor: PrismColors.statusInfoText, bgTint: .blue)
                Spacer()
                if job.bytesPerSec > 0 {
                    Text(String(format: "%.1f MB/s", speedMB))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(PrismColors.textSecondary)
                }
                Text(job.statusText ?? "")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(job.state == .failed ? PrismColors.statusDangerText : PrismColors.textSecondary)
            }

            if job.state != .failed {
                ProgressView(value: job.progressFraction, total: 1)
                    .progressViewStyle(.linear)
                    .tint(job.state == .completed ? .green : PrismColors.statusInfoText)
            }

            HStack(spacing: 8) {
                if job.totalBytes > 0 {
                    Text("\(pct)% · \(PrismByteFormatter.format(job.completedBytes)) / \(PrismByteFormatter.format(job.totalBytes))")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(PrismColors.textSecondary)
                }
                if let err = job.errorMessage, job.state == .failed {
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(PrismColors.statusDangerText)
                        .lineLimit(1)
                }
                Spacer()
                if job.state.isActive {
                    Button(L("取消")) { controller.cancelDownload(job.id) }
                        .buttonStyle(.prism(.secondary, size: .small))
                } else if job.state == .failed || job.state == .cancelled {
                    Button(L("重试")) { controller.retryDownload(job) }
                        .buttonStyle(.prism(.secondary, size: .small))
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(PrismColors.surfaceCard))
    }

    private func variantPickerSheet(_ candidate: LocalRemoteModelCandidate) -> some View {
        let recommendedID = LocalQuantizationGuide.recommendedVariantID(in: candidate.variants)
        let activeID = ui.selectedVariantID ?? recommendedID ?? candidate.variants.first?.id
        let active = candidate.variants.first { $0.id == activeID } ?? candidate.variants.first
        let specialWarning: String? = {
            if candidate.traits.contains(.base) {
                return L("提示：这是未经过对话微调的基座模型（Base），不适合直接聊天。")
            }
            if candidate.capabilities.contains(.embedding) && !candidate.capabilities.contains(.text) {
                return L("提示：这是向量/重排模型（Embedding），用于检索而非聊天。")
            }
            if candidate.capabilities.contains(.imageGeneration) && !candidate.capabilities.contains(.text) {
                return L("提示：这是生图模型，不能用于常规文本对话或 Alma 工具模型。")
            }
            return nil
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("选择要下载的版本"))
                        .font(PrismTypography.sectionTitle)
                    Text(candidate.repoID)
                        .font(PrismTypography.monospaced(11.5))
                        .foregroundStyle(PrismColors.textSecondary)
                    LocalModelCapabilityStrip(
                        capabilities: candidate.capabilities,
                        density: candidate.architectureDensity,
                        activeParameterSize: candidate.activeParameterSize,
                        traits: candidate.traits,
                        style: .detailFlow
                    )
                    .padding(.top, 2)
                }
                Spacer()
                Button(L("关闭")) { ui.selectedCandidateForSheet = nil }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .keyboardShortcut(.cancelAction)
            }

            if let warning = specialWarning {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.statusCheckText)
                    Text(warning)
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.statusCheckText)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(PrismColors.statusCheckFill))
            }

            ScrollView(.vertical) {
                VStack(spacing: 6) {
                    ForEach(candidate.variants) { v in
                        let selected = v.id == active?.id
                        let quantInfo = LocalQuantizationGuide.info(for: v.quantization ?? v.label)
                        let isRecommended = v.id == recommendedID
                        Button {
                            ui.selectedVariantID = v.id
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? PrismColors.textPrimary : PrismColors.textTertiary)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(v.label)
                                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                        PrismBadgePill(text: v.backend.shortBadge, textColor: PrismContrastColor.purple(.light), bgTint: .purple)
                                        if isRecommended {
                                            PrismBadgePill(text: L("推荐"), symbol: "star.fill", textColor: PrismColors.statusSafeText, bgTint: .green)
                                        }
                                        if let quantInfo {
                                            PrismBadgePill(
                                                text: quantInfo.tierTitle,
                                                textColor: quantInfo.isRecommendedBalance ? PrismColors.statusSafeText : PrismColors.statusNeutralText,
                                                bgTint: quantInfo.isRecommendedBalance ? .green : .secondary
                                            )
                                            .help(quantInfo.summary)
                                        }
                                        if v.includesMMProj {
                                            PrismBadgePill(text: L("含视觉投影"), textColor: PrismColors.statusInfoText, bgTint: .blue)
                                        }
                                    }
                                    Text(v.shardCount > 1 ? L("%@ · %ld 个文件", PrismByteFormatter.format(v.sizeBytes), v.files.count) : PrismByteFormatter.format(v.sizeBytes))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(PrismColors.textSecondary)
                                }
                                Spacer()
                                LocalMemoryFitBadge(level: v.memoryFit)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(selected ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 300)

            HStack {
                Spacer()
                Button(L("取消")) { ui.selectedCandidateForSheet = nil }
                    .buttonStyle(.prism(.secondary, size: .regular))
                Button(L("开始下载")) {
                    guard let chosen = active else { return }
                    ui.selectedCandidateForSheet = nil
                    if chosen.memoryFit.isExceeds {
                        ui.pendingOversizedVariant = (chosen, candidate.source)
                    } else {
                        controller.startDownload(variant: chosen, source: candidate.source)
                    }
                }
                .buttonStyle(.prism(.primary, size: .regular))
                .disabled(active == nil)
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(PrismColors.surfaceBase)
    }

    private func oversizedSheet(_ variant: LocalRemoteVariant, source: LocalModelRegistrySource) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("模型预计超出本机安全内存"))
                .font(PrismTypography.sectionTitle)
            Text(L("%@ 预计占用 %@，可能引起严重换页或卡顿，确定继续下载？", variant.label, PrismByteFormatter.format(LocalMemoryFitLevel.estimatedPeakBytes(forModelBytes: variant.sizeBytes))))
                .font(PrismTypography.callout)
                .foregroundStyle(PrismColors.textSecondary)
            HStack {
                Spacer()
                Button(L("取消")) { ui.pendingOversizedVariant = nil }
                    .buttonStyle(.prism(.secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                Button(L("仍然下载")) {
                    ui.pendingOversizedVariant = nil
                    controller.startDownload(variant: variant, source: source)
                }
                .buttonStyle(.prism(.destructive, size: .regular))
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(PrismColors.surfaceBase)
    }

    private func formatCompact(_ value: Int) -> String {
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000.0) }
        if value >= 1_000 { return String(format: "%.1fK", Double(value) / 1_000.0) }
        return "\(value)"
    }
}
