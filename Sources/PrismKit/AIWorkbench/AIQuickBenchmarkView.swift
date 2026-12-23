// SPDX-License-Identifier: MIT

import SwiftUI

@MainActor
private final class AIBenchmarkUIState: ObservableObject {
    @Published var showOptionsPopover = false
}

struct AIQuickBenchmarkView: View {
    @ObservedObject var controller: AIWorkbenchController
    let palette: SettingsPalette
    @StateObject private var ui = AIBenchmarkUIState()
    @Environment(\.colorScheme) private var colorScheme

    private let ctxChoices = [2048, 4096, 8192, 16384]

    var body: some View {
        VStack(spacing: 0) {
            // Compact 2-row controls bar
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(L("模型"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)

                    Picker("", selection: $controller.benchmarkSelectedModel) {
                        if controller.installedModels.isEmpty {
                            Text(L("暂无可用模型")).tag("")
                        }
                        ForEach(controller.installedModels) { m in
                            let hot = controller.runningModels.contains(where: { $0.name == m.name })
                            Text(hot ? "\(m.name) · \(L("已热驻"))" : m.name).tag(m.name)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                    .disabled(controller.benchmarkIsRunning)

                    Spacer(minLength: 8)

                    Text(L("上下文"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                    Picker("", selection: $controller.benchmarkNumCtx) {
                        ForEach(ctxChoices, id: \.self) { v in
                            Text("\(v)").tag(v)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 84)

                    Button {
                        ui.showOptionsPopover.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Text(L("参数"))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .popover(isPresented: $ui.showOptionsPopover, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle(L("关闭思考链（压低首字延迟）"), isOn: $controller.benchmarkDisableThinking)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(.system(size: 12))
                            Toggle(L("单次测完立即卸载"), isOn: $controller.benchmarkUnloadAfter)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(.system(size: 12))
                        }
                        .padding(14)
                    }
                }

                HStack(spacing: 10) {
                    PrismSegmentedControl(
                        items: AIBenchmarkPreset.allCases,
                        selection: Binding(
                            get: { controller.benchmarkPreset },
                            set: { controller.applyBenchmarkPreset($0) }
                        ),
                        title: { $0.title },
                        equalWidth: false
                    )
                    Spacer()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            // Output area
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if !controller.benchmarkPrompt.isEmpty {
                        HStack {
                            Spacer(minLength: 80)
                            Text(controller.benchmarkPrompt)
                                .font(.system(size: 13))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.12))
                                )
                        }
                    }

                    if controller.benchmarkIsColdLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini)
                            Text(L("正在加载模型到内存…"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !controller.benchmarkOutput.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "cpu.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(AIContrastColor.aiAccentText(colorScheme))
                                Text(controller.benchmarkSelectedModel)
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Text(controller.benchmarkOutput)
                                .font(.system(size: 13))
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

            Rectangle().fill(palette.divider).frame(height: 0.5)

            // Input bar
            VStack(spacing: 8) {
                HStack(alignment: .bottom, spacing: 10) {
                    TextEditor(text: $controller.benchmarkPrompt)
                        .font(.system(size: 12.5))
                        .frame(minHeight: 54, maxHeight: 88)
                        .padding(6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.searchFieldFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(palette.searchFieldBorder, lineWidth: 0.75)
                        )

                    if controller.benchmarkIsRunning {
                        Button(L("停止")) {
                            controller.cancelActiveGenerationIfRunning()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    } else {
                        Button(L("发送")) {
                            controller.runQuickBenchmark()
                        }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                        .disabled(!controller.unifiedStatus.isOllamaRunning || controller.benchmarkSelectedModel.isEmpty || controller.benchmarkPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                HStack {
                    Button(L("清空输出")) {
                        controller.benchmarkOutput = ""
                        controller.benchmarkMetrics = nil
                        controller.benchmarkError = nil
                    }
                    .buttonStyle(.hoverLink)
                    .font(.system(size: 12))

                    Spacer()

                    if !controller.benchmarkSelectedModel.isEmpty {
                        Button(L("设为语音润色默认")) {
                            controller.bindAsVoicePolishDefault(controller.benchmarkSelectedModel)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
            }
            .padding(14)
        }
    }

    private func telemetryBar(_ m: AIBenchmarkResult) -> some View {
        let ttftText = m.ttftMs >= 1000
            ? String(format: "%.2f s", m.ttftMs / 1000.0)
            : String(format: "%.0f ms", m.ttftMs)
        let loadText = m.wasColdLoad
            ? L("冷启动加载 %@", String(format: "%.1fs", m.loadDurationMs / 1000.0))
            : L("已热驻")

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Text("TTFT \(ttftText)")
                Text(verbatim: "·")
                Text(String(format: "%.1f tok/s", m.decodeTokensPerSec))
                Text(verbatim: "·")
                Text(L("输入 %ld / 输出 %ld tok", Int(m.promptTokens), Int(m.outputTokens)))
                Text(verbatim: "·")
                Text(loadText)
                Spacer()
            }
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.nestedCardFill)
            )

            if !m.wasColdLoad && m.ttftMs > 1800 {
                Text(L("提示：Ollama MLX 后端在短时闲置后可能出现约 2 秒唤醒抖动，可再测一轮或对比 GGUF。"))
                    .font(.system(size: 11))
                    .foregroundStyle(AIContrastColor.warningText(colorScheme))
            }
        }
    }
}
