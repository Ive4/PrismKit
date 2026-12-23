// SPDX-License-Identifier: MIT

import SwiftUI

@MainActor
private final class AIExploreUIState: ObservableObject {
    @Published var directInputError: String?
    @Published var selectedVariants: [String: String] = [:]
    @Published var queueExpanded = true
    @Published var pendingOversizedPull: (pullRef: String, source: AIModelRegistrySource, variant: AIQuantizationVariant)?
    @Published var quickDownloadCandidate: AIRemoteModelCandidate?
    @Published var quickDownloadVariantID: String?
    @Published var slowOllamaJobIDs: Set<String> = []
    var slowOllamaSince: [String: Date] = [:]
    var searchDebounceTask: Task<Void, Never>?
    var skipNextQueryDebounce = false
}

struct AIModelExploreView: View {
    @ObservedObject var controller: AIWorkbenchController
    @ObservedObject var configStore: ConfigStore
    let palette: SettingsPalette

    @StateObject private var ui = AIExploreUIState()
    @Environment(\.colorScheme) private var colorScheme

    private var summaryText: String {
        let shown = controller.searchResults.count
        if controller.searchIsFallback {
            return L("离线精选目录（%ld 个模型）", controller.searchTotalCount)
        }
        switch controller.exploreSource {
        case .ollama, .local:
            return L("共 %ld 个官方模型 · 已展示 %ld 个", controller.searchTotalCount, shown)
        case .modelscope:
            let totalStr = NumberFormatter.localizedString(from: NSNumber(value: controller.searchTotalCount), number: .decimal)
            return L("共 %@ 个魔搭模型 · 已展示 %ld 个", totalStr, shown)
        case .huggingface:
            if controller.searchHasMore {
                return L("全站热门 GGUF · 已加载 %ld 个", shown)
            }
            return L("共 %ld 个 GGUF 模型", controller.searchTotalCount)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            sourceAndSearchHeader
            Rectangle().fill(palette.divider).frame(height: 0.5)

            // Live catalog summary bar
            HStack(spacing: 8) {
                Text(summaryText)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)

                if controller.searchIsFallback {
                    miniChip(L("离线回退"), tint: .orange)
                }

                Spacer(minLength: 8)

                if controller.isSearching && !controller.searchResults.isEmpty {
                    ProgressView().controlSize(.mini)
                }

                Button {
                    Task { await controller.performSearch(reset: true, forceRefresh: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .disabled(controller.isSearching)
                .help(L("刷新目录"))
                .accessibilityLabel(L("刷新目录"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    if let err = controller.searchError {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "wifi.exclamationmark",
                            title: L("检索模型失败"),
                            detail: err,
                            primaryTitle: controller.exploreSource == .huggingface ? L("切换 hf-mirror 重试") : L("重试"),
                            primaryAction: {
                                if controller.exploreSource == .huggingface {
                                    configStore.config.aiCenter.hfMirrorMode = .hfMirror
                                    Task {
                                        await controller.pushRuntimeConfigToCore()
                                        await controller.performSearch(reset: true, forceRefresh: true)
                                    }
                                } else {
                                    Task { await controller.performSearch(reset: true, forceRefresh: true) }
                                }
                            },
                            secondaryTitle: controller.exploreSource == .huggingface ? L("前往魔搭搜索") : nil,
                            secondaryAction: controller.exploreSource == .huggingface ? {
                                controller.exploreSource = .modelscope
                            } : nil
                        )
                    }

                    if controller.exploreQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        recommendedSection
                    }

                    if controller.isSearching && controller.searchResults.isEmpty {
                        PrismSkeletonList(rowCount: 5)
                    } else if controller.searchResults.isEmpty {
                        Text(L("未找到匹配模型，可在上方输入完整标识直接拉取。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else {
                        if controller.exploreQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(L("全部模型目录"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 4)
                                .padding(.horizontal, 6)
                        }

                        LazyVStack(spacing: 0) {
                            let items = controller.searchResults
                            let triggerIdx = max(0, items.count - 3)
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 { SettingsCardDivider() }
                                candidateRow(item)
                                    .onAppear {
                                        if (controller.exploreSource == .huggingface || controller.exploreSource == .modelscope),
                                           idx >= triggerIdx,
                                           controller.searchHasMore,
                                           !controller.isLoadingMore,
                                           !controller.isSearching {
                                            Task { await controller.loadMoreSearchResults() }
                                        }
                                    }
                            }
                        }

                        if controller.searchHasMore {
                            HStack {
                                Spacer()
                                if controller.isLoadingMore {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.small)
                                        Text(L("正在加载更多模型…"))
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                } else {
                                    Button(L("加载更多模型")) {
                                        Task { await controller.loadMoreSearchResults() }
                                    }
                                    .nativeButtonHover()
                                    .controlSize(.regular)
                                    .frame(minHeight: 28)
                                }
                                Spacer()
                            }
                            .padding(.top, 8)
                            .padding(.bottom, 6)
                        }
                    }
                }
                .padding(16)
            }

            if !controller.downloadJobs.isEmpty {
                Rectangle().fill(palette.divider).frame(height: 0.5)
                downloadQueueSection
            }
        }
        .sheet(isPresented: Binding(
            get: { ui.pendingOversizedPull != nil },
            set: { if !$0 { ui.pendingOversizedPull = nil } }
        )) {
            if let pending = ui.pendingOversizedPull {
                oversizedConfirmSheet(pending)
            }
        }
        .sheet(isPresented: Binding(
            get: { ui.quickDownloadCandidate != nil },
            set: { if !$0 { ui.quickDownloadCandidate = nil } }
        )) {
            if let cand = ui.quickDownloadCandidate {
                variantQuickDownloadSheet(cand)
            }
        }
        .onAppear {
            triggerInitialLoadIfNeeded()
        }
        .onChange(of: controller.coreState) {
            triggerInitialLoadIfNeeded()
        }
        .onReceive(controller.$downloadJobs) { jobs in
            let now = Date()
            var nextSlow = ui.slowOllamaJobIDs
            let activeIDs = Set(jobs.map(\.id))
            ui.slowOllamaSince = ui.slowOllamaSince.filter { activeIDs.contains($0.key) }
            nextSlow = nextSlow.filter { activeIDs.contains($0) }
            for job in jobs {
                let isSlow = job.source == .ollama
                    && job.state == .pulling
                    && job.bytesPerSec > 0
                    && job.bytesPerSec < 204_800
                if isSlow {
                    let start = ui.slowOllamaSince[job.id] ?? now
                    ui.slowOllamaSince[job.id] = start
                    if now.timeIntervalSince(start) >= 10 {
                        nextSlow.insert(job.id)
                    }
                } else {
                    ui.slowOllamaSince.removeValue(forKey: job.id)
                    if job.state != .pulling {
                        nextSlow.remove(job.id)
                    }
                }
            }
            if nextSlow != ui.slowOllamaJobIDs {
                ui.slowOllamaJobIDs = nextSlow
            }
        }
    }

    private var recommendedSection: some View {
        let recs = AIHostBindingHelper.recommendedCatalog(totalMemoryGB: controller.totalMemoryGB)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AIContrastColor.aiAccentText(colorScheme))
                Text(L("为你推荐（适配本机 %ld GB 内存）", controller.totalMemoryGB))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L("即点即下 · 无需等待网络"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 10)], spacing: 10) {
                ForEach(recs) { rec in
                    if let variant = rec.variants.first {
                        let installed = controller.installedModels.contains { $0.name == variant.pullRef }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(rec.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(CleanerByteFormatter.format(variant.sizeBytes))
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(rec.summary)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .frame(minHeight: 28, alignment: .topLeading)
                            HStack(spacing: 6) {
                                AIMemoryFitBadge(level: variant.memoryFit.fitLevel)
                                Spacer(minLength: 4)
                                if installed {
                                    SettingsStatusPill(text: L("已安装"), dotColor: .green, tint: .green)
                                } else {
                                    Button(L("下载")) {
                                        startPullWithFitCheck(pullRef: variant.pullRef, source: .ollama, variant: variant)
                                    }
                                    .nativeButtonHover()
                                    .controlSize(.regular)
                                    .frame(minHeight: 28)
                                }
                            }
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(palette.nestedCardFill)
                        )
                    }
                }
            }

            SettingsCardDivider().padding(.top, 4)
        }
    }

    private func triggerInitialLoadIfNeeded() {
        if case .connected = controller.coreState,
           controller.searchResults.isEmpty,
           !controller.isSearching {
            Task { await controller.performSearch(reset: true) }
        }
    }

    private var sourceAndSearchHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L("来源"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

                PrismSegmentedControl(
                    items: AIModelRegistrySource.browsableCases,
                    selection: $controller.exploreSource,
                    title: { $0.title },
                    equalWidth: false
                )
                .onChange(of: controller.exploreSource) {
                    ui.directInputError = nil
                    Task { await controller.performSearch(reset: true) }
                }

                if controller.exploreSource == .huggingface {
                    HStack(spacing: 5) {
                        ForEach(AIHFMirrorMode.allCases) { mode in
                            PrismChipButton(
                                title: mode.title,
                                size: .compact,
                                tint: .accentColor,
                                isSelected: configStore.config.aiCenter.hfMirrorMode == mode
                            ) {
                                configStore.config.aiCenter.hfMirrorMode = mode
                                Task {
                                    await controller.pushRuntimeConfigToCore()
                                    await controller.performSearch(reset: true, forceRefresh: true)
                                }
                            }
                        }
                    }
                } else if controller.exploreSource == .modelscope {
                    SettingsStatusPill(
                        text: L("国内直连友好"),
                        symbol: "bolt.fill",
                        tint: AIContrastColor.tealText(colorScheme)
                    )
                }

                Spacer(minLength: 8)

                PrismSegmentedControl(
                    items: AIModelSortOrder.allCases,
                    selection: $controller.exploreSort,
                    title: { $0.title },
                    equalWidth: false
                )
                .onChange(of: controller.exploreSort) {
                    Task { await controller.performSearch(reset: true) }
                }
            }

            if controller.exploreSource == .huggingface && configStore.config.aiCenter.hfMirrorMode == .custom {
                HStack(spacing: 8) {
                    TextField("https://hf-mirror.com", text: $configStore.config.aiCenter.customHFMirrorURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    Toggle(L("镜像直下并注册"), isOn: $configStore.config.aiCenter.useMirrorDirectImport)
                        .font(.system(size: 11.5))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            HStack(spacing: 10) {
                PrismSearchField(
                    text: $controller.exploreQuery,
                    placeholder: L("筛选模型或粘贴直拉标识（留空浏览全部）"),
                    isLoading: controller.isSearching,
                    onSubmit: {
                        ui.searchDebounceTask?.cancel()
                        Task { await controller.performSearch(reset: true) }
                    },
                    onClear: {
                        ui.searchDebounceTask?.cancel()
                        ui.skipNextQueryDebounce = true
                        ui.directInputError = nil
                        Task { await controller.performSearch(reset: true) }
                    }
                )
                .onChange(of: controller.exploreQuery) {
                    if ui.skipNextQueryDebounce {
                        ui.skipNextQueryDebounce = false
                        return
                    }
                    ui.searchDebounceTask?.cancel()
                    ui.searchDebounceTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        guard !Task.isCancelled else { return }
                        await controller.performSearch(reset: true)
                    }
                }

                Button(L("拉取模型")) {
                    triggerDirectPull()
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(controller.exploreQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let directErr = ui.directInputError {
                Text(directErr)
                    .font(.system(size: 11))
                    .foregroundStyle(AIContrastColor.dangerText(colorScheme))
            }

            if controller.exploreSource == .ollama {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(AIModelScenarioFilter.allCases) { scenario in
                            let selected = controller.exploreScenario == scenario
                            PrismChipButton(
                                title: scenario.title,
                                size: .regular,
                                tint: .purple,
                                textColor: selected ? AIContrastColor.aiAccentText(colorScheme) : nil,
                                isSelected: selected
                            ) {
                                guard controller.exploreScenario != scenario else { return }
                                controller.exploreScenario = scenario
                                Task { await controller.performSearch(reset: true) }
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
    }

    private func triggerDirectPull() {
        ui.directInputError = nil
        guard let normalized = AIHostBindingHelper.normalizeDirectPullInput(controller.exploreQuery) else {
            ui.directInputError = L("请输入合法的模型标识（不包含空格或特殊符号）。")
            return
        }
        let targetSource = normalized.source ?? controller.exploreSource
        if let detected = normalized.source, detected != controller.exploreSource {
            controller.exploreSource = detected
        }
        Task {
            await controller.pullModel(pullRef: normalized.pullRef, source: targetSource)
        }
    }

    private func handleOneClickRemoteDownload(_ item: AIRemoteModelCandidate) {
        Task {
            guard let variants = await controller.loadVariants(for: item) else { return }
            if variants.isEmpty {
                controller.showToast(
                    L("该仓库未找到 .gguf 量化文件，请尝试其他 GGUF 仓库"),
                    symbol: "exclamationmark.triangle.fill",
                    tint: .orange,
                    isError: true
                )
                return
            }
            if variants.count == 1, let only = variants.first {
                startPullWithFitCheck(pullRef: only.pullRef, source: item.source, variant: only)
                return
            }
            var updated = item
            updated.variants = variants
            ui.quickDownloadVariantID = AIHostBindingHelper.preferredDefaultVariant(in: variants)?.id ?? variants.first?.id
            ui.quickDownloadCandidate = updated
        }
    }

    private func startPullWithFitCheck(
        pullRef: String,
        source: AIModelRegistrySource,
        variant: AIQuantizationVariant
    ) {
        if variant.memoryFit.fitLevel.isExceeds {
            ui.pendingOversizedPull = (pullRef, source, variant)
        } else {
            Task {
                await controller.pullModel(pullRef: pullRef, source: source, variant: variant)
            }
        }
    }

    private func candidateRow(_ item: AIRemoteModelCandidate) -> some View {
        let defaultVariant = AIHostBindingHelper.preferredDefaultVariant(in: item.variants)
        let selectedID = ui.selectedVariants[item.id] ?? defaultVariant?.id
        let selectedVariant = item.variants.first(where: { $0.id == selectedID }) ?? defaultVariant
        let isInstalled = selectedVariant.map { v in
            controller.installedModels.contains(where: { $0.name == v.pullRef })
        } ?? false
        let isLoadingVariants = controller.loadingVariantCandidateIDs.contains(item.id)
        let hasLoadedFullTags = controller.loadedFullVariantCandidateIDs.contains(item.id)
        let lowerTags = Set(item.tags.map { $0.lowercased() })

        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.system(size: 13.5, weight: .semibold))
                        if !item.author.isEmpty && item.source != .ollama {
                            Text(item.author)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        if lowerTags.contains("recommended") {
                            miniChip(L("推荐"), tint: .blue)
                        }
                        if lowerTags.contains("vision") {
                            miniChip(L("多模态"), tint: .purple)
                        }
                        if lowerTags.contains("tools") {
                            miniChip(L("工具"), tint: .teal)
                        }
                        if lowerTags.contains("thinking") {
                            miniChip(L("思考"), tint: .orange)
                        }
                        if lowerTags.contains("embedding") {
                            miniChip("Embedding", tint: .secondary)
                        }
                    }
                    Text(item.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    if item.downloads > 0 {
                        Text(AIHostBindingHelper.formatCompactCount(item.downloads))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let updated = item.updatedAt, !updated.isEmpty {
                        Text(updated.prefix(10))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !item.variants.isEmpty, let activeVariant = selectedVariant {
                HStack(spacing: 8) {
                    Picker("", selection: Binding(
                        get: { activeVariant.id },
                        set: { ui.selectedVariants[item.id] = $0 }
                    )) {
                        ForEach(item.variants) { v in
                            let shardTag = v.isSharded ? " (\(v.shardCount) shards)" : ""
                            let ctxTag = v.contextWindow.map { " · \($0)" } ?? ""
                            Text("\(v.quantLabel) · \(CleanerByteFormatter.format(v.sizeBytes))\(ctxTag)\(shardTag)").tag(v.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 255)

                    AIMemoryFitBadge(level: activeVariant.memoryFit.fitLevel)

                    if item.source == .ollama {
                        if hasLoadedFullTags {
                            Text(L("%ld 个标签", item.variants.count))
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else if isLoadingVariants {
                            ProgressView().controlSize(.mini)
                        } else {
                            Button(L("精确量化/体积")) {
                                Task { await controller.loadVariants(for: item) }
                            }
                            .buttonStyle(.hoverLink)
                            .font(.system(size: 11))
                        }
                    }

                    Spacer(minLength: 8)

                    if isInstalled {
                        SettingsStatusPill(text: L("已安装"), dotColor: .green, tint: .green)
                    } else {
                        Button(L("下载")) {
                            startPullWithFitCheck(pullRef: activeVariant.pullRef, source: item.source, variant: activeVariant)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    if isLoadingVariants {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(L("正在读取量化档位…"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Button(L("查看量化档位")) {
                            Task { await controller.loadVariants(for: item) }
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                    Spacer()
                    Button(L("下载")) {
                        handleOneClickRemoteDownload(item)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .disabled(isLoadingVariants)
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
    }

    private var downloadQueueSection: some View {
        let activeCount = controller.downloadJobs.filter { $0.state.isActive }.count
        return VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        ui.queueExpanded.toggle()
                    }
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
                        controller.clearFinishedJobs()
                    }
                    .buttonStyle(.hoverLink)
                    .font(.system(size: 11.5))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)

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
                .frame(maxHeight: 190)
            }
        }
        .background(palette.nestedCardFill)
    }

    private func downloadJobRow(_ job: AIModelDownloadJob) -> some View {
        let pct = Int((job.progressFraction * 100).rounded())
        let speedMB = job.bytesPerSec / (1024.0 * 1024.0)
        let isSlowOllama = job.source == .ollama && ui.slowOllamaJobIDs.contains(job.id)
        let showEscapeHatch = job.source == .ollama && (isSlowOllama || job.state == .failed)
        let engineKind: DownloadEngineKind = {
            switch job.engine {
            case "aria2": .aria2
            case "reqwest": .nativeURLSession
            default: job.mode == .ollamaNative ? .ollamaNative : .nativeURLSession
            }
        }()
        let taskUUID = UUID(uuidString: job.id) ?? UUID()
        let badge = SharedDownloadBadgeSnapshot(
            taskID: taskUUID,
            engineKind: engineKind,
            connections: max(1, job.connections ?? 1),
            bytesPerSec: job.bytesPerSec,
            progress: job.progressFraction,
            resumable: job.resumable ?? (job.mode == .mirrorDirectImport)
        )

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(job.pullRef)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                miniChip(job.source.shortBadge, tint: .purple)
                Spacer(minLength: 8)
                Text(statusLabel(for: job))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(job.state == .failed ? AIContrastColor.dangerText(colorScheme) : .secondary)
                if job.bytesPerSec > 0 {
                    Text(String(format: "%.1f MB/s", speedMB))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if job.state != .failed {
                ProgressView(value: job.progressFraction, total: 1)
                    .progressViewStyle(.linear)
                    .tint(job.state == .completed ? .green : (job.state == .paused ? .secondary : .blue))
            }

            HStack(spacing: 8) {
                if job.totalBytes > 0 {
                    Text("\(pct)% · \(CleanerByteFormatter.format(job.completedBytes)) / \(CleanerByteFormatter.format(job.totalBytes))")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let err = job.errorMessage, job.state == .failed {
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                        .lineLimit(1)
                } else if isSlowOllama {
                    Text(L("下载偏慢 · 可改走 aria2 多线程"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(AIContrastColor.warningText(colorScheme))
                }
                Spacer()
                if showEscapeHatch {
                    Menu(L("改走 HF 镜像 / 魔搭")) {
                        Button(L("切换 HF 镜像搜索同名 GGUF")) {
                            switchOllamaJobToMirror(job, targetSource: .huggingface)
                        }
                        Button(L("切换魔搭搜索同名 GGUF")) {
                            switchOllamaJobToMirror(job, targetSource: .modelscope)
                        }
                    }
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .fixedSize()
                }
                if job.state.isActive && job.state != .importing {
                    Button(L("暂停")) {
                        Task { await controller.pauseJob(job) }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    Button(L("取消")) {
                        Task { await controller.cancelJob(job) }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                } else if job.state == .paused {
                    Button(L("继续")) {
                        Task { await controller.resumeJob(job) }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    Button(L("取消")) {
                        Task { await controller.cancelJob(job) }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                } else if job.state == .failed {
                    if job.source == .huggingface {
                        Button(L("切换 hf-mirror 重试")) {
                            Task { await controller.retryJob(job, switchToHFMirror: true) }
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                    Button(L("重试")) {
                        Task { await controller.retryJob(job) }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }

            if job.state.isActive || job.state == .paused {
                SharedDownloadEngineCaption(snapshot: badge) { _ in
                    let dl = DownloadWorkbenchController.shared
                    dl.syncModelJobs(controller.downloadJobs)
                    let targetID = dl.tasks.first(where: { $0.modelJobID == job.id })?.taskID
                    DownloadWorkbenchWindowController.shared.show(selectedTaskID: targetID)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.cardFill)
        )
    }

    private func switchOllamaJobToMirror(_ job: AIModelDownloadJob, targetSource: AIModelRegistrySource) {
        let baseRef = job.pullRef
            .split(separator: ":").first
            .map(String.init) ?? job.pullRef
        let cleanQuery = baseRef
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            if job.state.isActive || job.state == .paused {
                await controller.cancelJob(job)
            }
            if targetSource == .huggingface {
                configStore.config.aiCenter.hfMirrorMode = .hfMirror
                await controller.pushRuntimeConfigToCore()
            }
            ui.skipNextQueryDebounce = true
            controller.exploreSource = targetSource
            controller.exploreQuery = cleanQuery.isEmpty ? baseRef : cleanQuery
            await controller.performSearch(reset: true, forceRefresh: true)
            controller.showToast(
                L("已切换至 %@ 并搜索同名 GGUF：%@", targetSource.title, controller.exploreQuery),
                symbol: "arrow.triangle.2.circlepath",
                tint: .cyan
            )
        }
    }

    private func variantQuickDownloadSheet(_ candidate: AIRemoteModelCandidate) -> some View {
        let activeID = ui.quickDownloadVariantID ?? candidate.variants.first?.id
        let activeVariant = candidate.variants.first(where: { $0.id == activeID }) ?? candidate.variants.first
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("选择量化档位并下载"))
                        .font(.headline)
                    Text(candidate.repoID)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button(L("关闭")) { ui.quickDownloadCandidate = nil }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }

            ScrollView(.vertical) {
                VStack(spacing: 6) {
                    ForEach(candidate.variants) { v in
                        let selected = v.id == activeVariant?.id
                        Button {
                            ui.quickDownloadVariantID = v.id
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(v.quantLabel)
                                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                    Text(v.isSharded ? L("%@ · %ld 分片", CleanerByteFormatter.format(v.sizeBytes), v.shardCount) : CleanerByteFormatter.format(v.sizeBytes))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                AIMemoryFitBadge(level: v.memoryFit.fitLevel)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.10) : palette.nestedCardFill)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 280)

            HStack {
                Spacer()
                Button(L("取消")) { ui.quickDownloadCandidate = nil }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("确认下载")) {
                    guard let chosen = activeVariant else { return }
                    ui.selectedVariants[candidate.id] = chosen.id
                    ui.quickDownloadCandidate = nil
                    startPullWithFitCheck(pullRef: chosen.pullRef, source: candidate.source, variant: chosen)
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(activeVariant == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(palette.canvasBackground)
    }

    private func oversizedConfirmSheet(_ pending: (pullRef: String, source: AIModelRegistrySource, variant: AIQuantizationVariant)) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                Text(L("模型预计超出本机安全内存"))
                    .font(.headline)
            }
            Text(L("%@ 预计峰值占用 %@，可能导致严重换页或卡顿。确定继续拉取？", pending.pullRef, CleanerByteFormatter.format(pending.variant.memoryFit.estimatedPeakBytes)))
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("取消")) { ui.pendingOversizedPull = nil }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("仍然下载")) {
                    let p = pending
                    ui.pendingOversizedPull = nil
                    Task {
                        await controller.pullModel(pullRef: p.pullRef, source: p.source, variant: p.variant)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(palette.canvasBackground)
    }

    private func statusLabel(for job: AIModelDownloadJob) -> String {
        switch job.state {
        case .queued: L("排队中")
        case .pulling: job.statusText ?? L("下载中")
        case .verifying: L("校验 SHA-256")
        case .importing: L("正在注册到本地 Ollama…")
        case .paused: L("已暂停（断点已保留）")
        case .completed: L("完成")
        case .cancelled: L("已取消")
        case .failed: L("失败")
        }
    }

    private func miniChip(_ text: String, tint: Color) -> some View {
        let fg: Color = switch tint {
        case .purple: AIContrastColor.aiAccentText(colorScheme)
        case .blue: AIContrastColor.primaryLinkText(colorScheme)
        case .teal: AIContrastColor.tealText(colorScheme)
        case .orange: AIContrastColor.warningText(colorScheme)
        case .secondary: .secondary
        default: tint
        }
        return PrismBadgePill(text: text, textColor: fg, bgTint: tint)
    }
}
