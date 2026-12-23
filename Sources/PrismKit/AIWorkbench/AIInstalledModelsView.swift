// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AIInstalledUIState: ObservableObject {
    @Published var filterText = ""
    @Published var showDetailSheet = false
    @Published var detailModelName = ""
}

struct AIInstalledModelsView: View {
    @ObservedObject var controller: AIWorkbenchController
    @ObservedObject var configStore: ConfigStore
    let palette: SettingsPalette

    @StateObject private var ui = AIInstalledUIState()
    @Environment(\.colorScheme) private var colorScheme

    private var filteredModels: [AIInstalledModel] {
        let q = ui.filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return controller.installedModels }
        return controller.installedModels.filter {
            $0.name.lowercased().contains(q)
                || ($0.family?.lowercased().contains(q) ?? false)
                || ($0.quantization?.lowercased().contains(q) ?? false)
        }
    }

    private var totalDiskBytes: Int64 {
        controller.installedModels.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    private var totalHotBytes: Int64 {
        controller.runningModels.reduce(Int64(0)) { $0 + max($1.sizeVramBytes, $1.sizeBytes) }
    }

    var body: some View {
        VStack(spacing: 0) {
            bannersSection

            // Filter toolbar
            HStack(spacing: 10) {
                PrismSearchField(text: $ui.filterText, placeholder: L("筛选已安装模型…"))
                if !controller.hasActiveDownloads {
                    Button(L("探索与下载")) {
                        controller.selectSegmentByUser(.explore)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if !controller.runningModels.isEmpty {
                        loadedSection
                    }

                    diskSection
                }
                .padding(16)
            }

            if !controller.installedModels.isEmpty {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.5)
                HStack(spacing: 6) {
                    Text(L("共 %ld 个模型 · 占用 %@", controller.installedModels.count, CleanerByteFormatter.format(totalDiskBytes)))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    let dir = configStore.config.aiCenter.customModelsDir.isEmpty
                        ? "~/.ollama/models"
                        : configStore.config.aiCenter.customModelsDir
                    Text(verbatim: dir)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
        .sheet(isPresented: $ui.showDetailSheet) {
            AIModelDetailSheet(controller: controller, modelName: ui.detailModelName, isPresented: $ui.showDetailSheet)
        }
        .sheet(item: $controller.pendingDeleteModel) { model in
            AIDeleteConfirmSheet(
                model: model,
                boundFeatures: AIHostBindingHelper.boundFeatures(for: model.name, in: configStore.config),
                onCancel: { controller.pendingDeleteModel = nil },
                onConfirm: {
                    Task { await controller.confirmDeleteModel(model) }
                }
            )
        }
    }

    @ViewBuilder
    private var bannersSection: some View {
        VStack(spacing: 8) {
            if case .ollamaStopped = controller.unifiedStatus {
                SettingsBanner(
                    tone: .info,
                    symbol: "power.circle",
                    title: L("Ollama 服务尚未启动"),
                    detail: L("启动后即可拉取新模型、监控显存占用或发起试聊测速。"),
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
        .padding(.top, bannerHasContent ? 12 : 0)
    }

    private var bannerHasContent: Bool {
        if case .ollamaStopped = controller.unifiedStatus { return true }
        if case .attachedExternal = controller.unifiedStatus { return true }
        return controller.runtimeStatus?.hasDesktopConflict == true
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
                        Circle()
                            .fill(Color.green)
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(hot.name)
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                ForEach(AIHostBindingHelper.boundFeatures(for: hot.name, in: configStore.config), id: \.self) { label in
                                    tagPill(label, color: label == L("语音润色默认") ? AIContrastColor.tealText(colorScheme) : AIContrastColor.primaryLinkText(colorScheme), bgTint: label == L("语音润色默认") ? .teal : .blue)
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
                                ui.detailModelName = hot.name
                                ui.showDetailSheet = true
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

    private var diskSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("磁盘模型库（%ld）", filteredModels.count))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                if controller.isOfflineReadOnly {
                    tagPill(L("离线只读"), color: .secondary, bgTint: .gray)
                }
                Spacer()
            }

            if controller.isRefreshing && controller.installedModels.isEmpty {
                PrismSkeletonList(rowCount: 4)
            } else if filteredModels.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(controller.installedModels.isEmpty ? L("尚未安装任何本地模型") : L("没有匹配的模型"))
                        .font(.callout.weight(.medium))
                    if controller.installedModels.isEmpty {
                        if case .ollamaStopped = controller.unifiedStatus {
                            Button(L("前往探索与下载")) {
                                controller.selectSegmentByUser(.explore)
                            }
                            .buttonStyle(.bordered)
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        } else {
                            Button(L("前往探索与下载")) {
                                controller.selectSegmentByUser(.explore)
                            }
                            .buttonStyle(.borderedProminent)
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(filteredModels.enumerated()), id: \.element.id) { idx, model in
                        if idx > 0 { SettingsCardDivider() }
                        diskRow(model)
                    }
                }
            }
        }
    }

    private func diskRow(_ model: AIInstalledModel) -> some View {
        let isHot = controller.runningModels.contains(where: { $0.name == model.name })
        let totalMem = Int64(controller.totalMemoryGB) * 1_073_741_824
        let estRun = Int64(Double(model.sizeBytes) * 1.25) + 1_073_741_824
        let fit = AIMemoryFitLevel.evaluate(estimatedRunBytes: estRun, totalMemoryBytes: totalMem)
        let bindings = AIHostBindingHelper.boundFeatures(for: model.name, in: configStore.config)

        return CleanerHoverRow(horizontalPadding: 10, verticalPadding: 9) {
            HStack(spacing: 10) {
                Circle()
                    .fill(isHot ? Color.green : Color.secondary.opacity(0.35))
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.name)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                        tagPill(model.source.shortBadge, color: AIContrastColor.aiAccentText(colorScheme), bgTint: .purple)
                        if let q = model.quantization, !q.isEmpty {
                            tagPill(q, color: .secondary, bgTint: .gray)
                        }
                        ForEach(bindings, id: \.self) { label in
                            tagPill(
                                label,
                                color: label == L("语音润色默认") ? AIContrastColor.tealText(colorScheme) : AIContrastColor.primaryLinkText(colorScheme),
                                bgTint: label == L("语音润色默认") ? .teal : .blue
                            )
                        }
                    }
                    HStack(spacing: 8) {
                        if let p = model.parameterSize, !p.isEmpty {
                            Text(p)
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(CleanerByteFormatter.format(model.sizeBytes))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                        AIMemoryFitBadge(level: fit)
                    }
                }
            }
        } hoverActions: {
            if !controller.isOfflineReadOnly {
                HStack(spacing: 5) {
                    Button(L("试聊")) {
                        controller.openInBenchmark(model.name)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)

                    Button(L("详情")) {
                        ui.detailModelName = model.name
                        ui.showDetailSheet = true
                        Task { await controller.loadModelDetail(model.name) }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
        } trailing: {
            Menu {
                if !controller.isOfflineReadOnly {
                    Button(L("在试聊测速中打开")) {
                        controller.openInBenchmark(model.name)
                    }
                    Button(L("设为语音润色默认模型")) {
                        controller.bindAsVoicePolishDefault(model.name)
                    }
                    Button(L("设为翻译默认模型")) {
                        controller.bindAsTranslationDefault(model)
                    }
                    Button(L("查看详情与参数…")) {
                        ui.detailModelName = model.name
                        ui.showDetailSheet = true
                        Task { await controller.loadModelDetail(model.name) }
                    }
                }
                Button(L("复制模型标识")) {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(model.name, forType: .string)
                }
                if !controller.isOfflineReadOnly {
                    Divider()
                    if isHot {
                        Button(L("立即卸载")) {
                            Task { await controller.unloadModel(model.name) }
                        }
                    }
                    Button(L("删除模型…"), role: .destructive) {
                        controller.pendingDeleteModel = model
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(L("更多操作"))
        }
    }

    private func tagPill(_ text: String, color: Color, bgTint: Color) -> some View {
        PrismBadgePill(text: text, textColor: color, bgTint: bgTint)
    }
}

struct AIModelDetailSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    let modelName: String
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(modelName)
                        .font(.headline.monospaced())
                    Text(L("模型详情与 Modelfile"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("关闭")) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
            .padding(18)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            if controller.isLoadingDetail {
                VStack {
                    Spacer()
                    ProgressView(L("正在读取模型详情…"))
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let info = controller.detailModelInfo {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            detailMetric(L("家族"), info.family ?? "-")
                            detailMetric(L("参数规模"), info.parameterSize ?? "-")
                            detailMetric(L("量化"), info.quantization ?? "-")
                            detailMetric(L("上下文"), info.contextLength.map { "\($0)" } ?? "-")
                        }
                        if !info.capabilities.isEmpty {
                            HStack(spacing: 6) {
                                Text(L("能力："))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                ForEach(info.capabilities, id: \.self) { cap in
                                    Text(cap)
                                        .font(.system(size: 11, weight: .semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.purple.opacity(0.14)))
                                }
                            }
                        }
                        if let modelfile = info.modelfile {
                            Text("Modelfile")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(verbatim: modelfile)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(palette.nestedCardFill)
                                )
                        }
                    }
                    .padding(18)
                }
            } else {
                VStack {
                    Spacer()
                    Text(L("暂无详情信息"))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Rectangle().fill(palette.divider).frame(height: 0.5)

            HStack {
                Spacer()
                Button(L("在试聊中打开")) {
                    isPresented = false
                    controller.openInBenchmark(modelName)
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
            .padding(14)
        }
        .frame(width: 540, height: 460)
        .background(palette.canvasBackground)
    }

    private func detailMetric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AIDeleteConfirmSheet: View {
    let model: AIInstalledModel
    let boundFeatures: [String]
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "trash.fill")
                    .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                    .font(.system(size: 18))
                Text(L("确认删除模型"))
                    .font(.headline)
            }

            Text(L("将从本地 Ollama 删除 %@，预计释放 %@。", model.name, CleanerByteFormatter.format(model.sizeBytes)))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !boundFeatures.isEmpty {
                SettingsBanner(
                    tone: .warning,
                    symbol: "exclamationmark.triangle.fill",
                    title: L("该模型正在被以下功能使用"),
                    detail: L("确认删除后将自动解绑并置空：%@", boundFeatures.joined(separator: "、"))
                )
            }

            HStack {
                Spacer()
                Button(L("取消"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("确认删除"), action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(palette.canvasBackground)
    }
}
