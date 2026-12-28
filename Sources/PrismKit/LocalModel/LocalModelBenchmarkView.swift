// SPDX-License-Identifier: MIT

import SwiftUI

@MainActor
private final class LocalModelBenchmarkUIState: ObservableObject {
    @Published var showOptions = false
}

struct LocalModelBenchmarkView: View {
    @ObservedObject var controller: LocalModelController
    @ObservedObject var configStore: ConfigStore

    @StateObject private var ui = LocalModelBenchmarkUIState()
    private let ctxChoices = [4096, 8192, 16384, 32768]

    private var selectedModel: LocalInstalledModel? {
        controller.installedModels.first { $0.id == controller.benchmarkSelectedModelID }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Controls bar
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(L("模型"))
                        .font(PrismTypography.callout.weight(.medium))
                        .foregroundStyle(PrismColors.textSecondary)

                    Picker("", selection: $controller.benchmarkSelectedModelID) {
                        if controller.installedModels.isEmpty {
                            Text(L("暂无已安装模型")).tag("")
                        }
                        ForEach(controller.installedModels) { m in
                            let hot = controller.runningWorkers.contains { $0.modelID == m.id }
                            Text(hot ? "\(m.pickerSummaryLabel) · \(L("已热驻"))" : m.pickerSummaryLabel)
                                .tag(m.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 360)
                    .disabled(controller.benchmarkIsRunning)

                    if let selectedModel {
                        LocalModelDensityBadge(
                            density: selectedModel.architectureDensity,
                            activeParameterSize: selectedModel.activeParameterSize,
                            expertCount: selectedModel.expertCount,
                            activeExpertCount: selectedModel.activeExpertCount
                        )
                    }

                    Spacer(minLength: 8)

                    Text(L("上下文"))
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)

                    Picker("", selection: $controller.benchmarkContextLength) {
                        ForEach(ctxChoices, id: \.self) { v in
                            Text("\(v)").tag(v)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 88)

                    Button(L("参数")) {
                        ui.showOptions.toggle()
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .popover(isPresented: $ui.showOptions, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle(L("关闭思考链（压低首字延迟）"), isOn: $controller.benchmarkDisableThinking)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(PrismTypography.callout)
                            Toggle(L("单次测完立即卸载"), isOn: $controller.benchmarkUnloadAfter)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(PrismTypography.callout)
                        }
                        .padding(14)
                    }
                }

                if let selectedModel {
                    LocalModelCapabilityStrip(
                        capabilities: selectedModel.effectiveCapabilities,
                        traits: selectedModel.traits,
                        style: .compactRow
                    )
                }

                PrismSegmentedControl(
                    items: LocalBenchmarkPreset.allCases,
                    selection: Binding(
                        get: { controller.benchmarkPreset },
                        set: { controller.applyBenchmarkPreset($0) }
                    ),
                    title: { $0.title },
                    equalWidth: false
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            // Streaming output area
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if !controller.benchmarkPrompt.isEmpty {
                        HStack {
                            Spacer(minLength: 80)
                            Text(controller.benchmarkPrompt)
                                .font(PrismTypography.body)
                                .foregroundStyle(PrismColors.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(PrismColors.fillSecondary)
                                )
                        }
                    }

                    if controller.benchmarkIsColdLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini)
                            Text(L("正在按需拉起推理进程并加载模型…"))
                                .font(PrismTypography.callout)
                                .foregroundStyle(PrismColors.textSecondary)
                        }
                    }

                    if !controller.benchmarkOutput.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "cpu.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(PrismColors.textSecondary)
                                Text(selectedModel?.displayName ?? "")
                                    .font(PrismTypography.monospaced(11.5, weight: .semibold))
                                    .foregroundStyle(PrismColors.textSecondary)
                            }
                            Text(controller.benchmarkOutput)
                                .font(PrismTypography.body)
                                .foregroundStyle(PrismColors.textPrimary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let err = controller.benchmarkError {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "exclamationmark.triangle.fill",
                            title: L("测速失败"),
                            detail: err
                        )
                    }

                    if let m = controller.benchmarkMetrics {
                        telemetryBar(m)
                    }
                }
                .padding(16)
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            // Input & actions
            VStack(spacing: 8) {
                HStack(alignment: .bottom, spacing: 10) {
                    TextEditor(text: $controller.benchmarkPrompt)
                        .font(PrismTypography.callout)
                        .frame(minHeight: 54, maxHeight: 88)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(PrismColors.fillSecondary))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(PrismColors.borderSubtle, lineWidth: 0.75))

                    if controller.benchmarkIsRunning {
                        Button(L("停止")) {
                            controller.cancelBenchmark()
                        }
                        .buttonStyle(.prism(.destructive, size: .regular))
                    } else {
                        Button(L("发送")) {
                            controller.runQuickBenchmark()
                        }
                        .buttonStyle(.prism(.primary, size: .regular))
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(selectedModel == nil || controller.benchmarkPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                HStack {
                    Button(L("清空输出")) {
                        controller.benchmarkOutput = ""
                        controller.benchmarkMetrics = nil
                        controller.benchmarkError = nil
                    }
                    .buttonStyle(.prism(.quiet, size: .small))

                    Spacer()

                    if let model = selectedModel {
                        Button(L("设为 Alma 工具模型")) {
                            Task { await controller.bindAsAlmaToolModel(model) }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }
            }
            .padding(14)
        }
    }

    private func telemetryBar(_ m: LocalBenchmarkMetrics) -> some View {
        let ttftText = m.ttftMs >= 1000
            ? String(format: "%.2f s", m.ttftMs / 1000.0)
            : String(format: "%.0f ms", m.ttftMs)
        let loadText = m.wasColdLoad
            ? L("冷启动加载 %@", String(format: "%.1fs", m.loadDurationMs / 1000.0))
            : L("已热驻")

        return HStack(spacing: 12) {
            Text("TTFT \(ttftText)")
            Text(verbatim: "·")
            Text(String(format: "%.1f tok/s", m.decodeTokensPerSec))
            Text(verbatim: "·")
            Text(L("输入 %ld / 输出 %ld tok", m.promptTokens, m.outputTokens))
            Text(verbatim: "·")
            Text(loadText)
            Spacer()
        }
        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
        .foregroundStyle(PrismColors.textSecondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8).fill(PrismColors.fillSecondary))
    }
}
