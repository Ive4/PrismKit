// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

enum AIContrastColor {
    static func aiAccentText(_ scheme: ColorScheme) -> Color { PrismContrastColor.purple(scheme) }
    static func successText(_ scheme: ColorScheme) -> Color { PrismContrastColor.success(scheme) }
    static func warningText(_ scheme: ColorScheme) -> Color { PrismContrastColor.warning(scheme) }
    static func dangerText(_ scheme: ColorScheme) -> Color { PrismContrastColor.danger(scheme) }
    static func tealText(_ scheme: ColorScheme) -> Color { PrismContrastColor.teal(scheme) }
    static func primaryLinkText(_ scheme: ColorScheme) -> Color { PrismContrastColor.accentBlue(scheme) }
}

typealias AIGlassSurfaceModifier<S: InsettableShape> = PrismGlassSurfaceModifier<S>

struct AIMemoryFitBadge: View {
    let level: AIMemoryFitLevel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let (symbol, title, fg, bgTint): (String, String, Color, Color) = {
            switch level {
            case .comfortable(let ratio):
                let pct = Int((ratio * 100).rounded())
                return ("checkmark.circle.fill", L("流畅运行 %ld%%", pct), AIContrastColor.successText(colorScheme), .green)
            case .tight(let ratio):
                let pct = Int((ratio * 100).rounded())
                return ("exclamationmark.triangle.fill", L("内存偏紧 %ld%%", pct), AIContrastColor.warningText(colorScheme), .orange)
            case .exceeds(let ratio):
                let pct = Int((ratio * 100).rounded())
                return ("exclamationmark.octagon.fill", L("超出内存 %ld%%", pct), AIContrastColor.dangerText(colorScheme), .red)
            }
        }()

        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
            Text(title)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(bgTint.opacity(isDark ? 0.18 : 0.11)))
    }
}

struct AISidebarStatusPod: View {
    @ObservedObject var controller: AIWorkbenchController
    let palette: SettingsPalette
    let onTapActiveDownload: () -> Void
    let onOpenLogs: () -> Void
    var onTapMemoryAlert: (() -> Void)? = nil
    var onTapLanSync: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var diagnosticTooltip: String {
        var lines: [String] = []
        switch controller.coreState {
        case .connected(let pid, let port, let version):
            lines.append("prism-ai v\(version) · PID \(pid) · 127.0.0.1:\(port)")
        case .starting:
            lines.append("prism-ai starting")
        case .missing:
            lines.append("prism-ai missing")
        case .crashed(let r), .ipcRefused(let r):
            lines.append("prism-ai error: \(r)")
        }
        if let rt = controller.runtimeStatus {
            let pidStr = rt.pid.map { " · PID \($0)" } ?? ""
            lines.append("ollama: \(rt.ownership.rawValue)\(pidStr) · \(rt.hostURL)")
        }
        if let st = controller.syncStatus, st.enabled {
            lines.append("lan-sync: \(st.state) · \(st.onlinePeersCount)/\(st.totalPeersCount)")
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Group {
            VStack(alignment: .leading, spacing: 6) {
                if let job = controller.activeDownloadJob {
                    downloadPod(job)
                        .contentShape(shape)
                        .onTapGesture(perform: onTapActiveDownload)
                } else {
                    statusPod
                }

                // Single status-light guard: optional subtle text strip ONLY when Inbox/Conflicts need attention.
                if controller.memoryStagingPendingCount > 0 || controller.memoryConflictCount > 0 {
                    Rectangle()
                        .fill(palette.divider)
                        .frame(height: 0.5)
                    Button {
                        onTapMemoryAlert?()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "tray.full")
                                .font(.system(size: 10))
                            Text(memoryAlertStripText)
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(AIContrastColor.warningText(colorScheme))
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                // Single status-light guard: optional 11pt text micro-strip ONLY when syncing/paused/sanitized.
                if let info = controller.syncMicroStripInfo {
                    Rectangle()
                        .fill(palette.divider)
                        .frame(height: 0.5)
                    Button {
                        onTapLanSync?()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: info.symbol)
                                .font(.system(size: 10))
                            Text(info.text)
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(info.isWarning ? AIContrastColor.warningText(colorScheme) : AIContrastColor.primaryLinkText(colorScheme))
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(palette.cardFill))
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [palette.cardBorderTop, palette.cardBorderBottom],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.75
            )
            .allowsHitTesting(false)
        )
        .help(diagnosticTooltip)
    }

    private var memoryAlertStripText: String {
        let p = controller.memoryStagingPendingCount
        let c = controller.memoryConflictCount
        if p > 0 && c > 0 {
            return L("待审 %ld · 冲突 %ld", p, c)
        } else if p > 0 {
            return L("待审提案 %ld 条", p)
        } else {
            return L("并发冲突 %ld 条", c)
        }
    }

    private func downloadPod(_ job: AIModelDownloadJob) -> some View {
        let pct = Int((job.progressFraction * 100).rounded())
        let speedMB = job.bytesPerSec / (1024.0 * 1024.0)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.blue)
                Text(job.pullRef)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(pct)%")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(AIContrastColor.primaryLinkText(colorScheme))
            }
            ProgressView(value: job.progressFraction, total: 1)
                .progressViewStyle(.linear)
                .tint(.blue)
            HStack {
                Text(job.engine == "aria2" ? String(format: "%.1f MB/s · aria2", speedMB) : String(format: "%.1f MB/s", speedMB))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if let eta = job.etaSeconds, eta > 0 {
                    Text(L("剩 %ld s", Int(eta)))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var statusPod: some View {
        switch controller.unifiedStatus {
        case .bootingCore:
            if controller.showBootingIndicator {
                HStack(spacing: 7) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(L("正在准备 AI 引擎…"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 7) {
                    Circle().fill(Color.secondary.opacity(0.35)).frame(width: 7, height: 7)
                    Text(L("正在准备…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

        case .coreUnavailable(let reason, let isMissing):
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                    Text(L("AI 核心引擎未就绪"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                }
                Text(reason)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Button(isMissing ? L("修复核心组件…") : L("重启核心引擎")) {
                    if isMissing {
                        onOpenLogs()
                    } else {
                        controller.restartCoreEngine()
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(maxWidth: .infinity, minHeight: 28)
            }

        case .ollamaNotInstalled:
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle().fill(Color.orange).frame(width: 7, height: 7)
                    Text(L("未检测到 Ollama CLI"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(AIContrastColor.warningText(colorScheme))
                }
                Text(L("请安装 Homebrew 版 ollama"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

        case .ollamaStopped(let offlineCount):
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Circle().fill(Color.secondary.opacity(0.55)).frame(width: 7, height: 7)
                    Text(offlineCount > 0 ? L("未启动 · %ld 模型", offlineCount) : L("Ollama 未启动"))
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Button(L("启动 Ollama 服务")) {
                    Task { await controller.startOllama() }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(maxWidth: .infinity, minHeight: 28)
                .disabled(controller.isStartingOrStopping)
            }

        case .ollamaStarting:
            HStack(spacing: 7) {
                ProgressView()
                    .controlSize(.mini)
                Text(L("正在启动 Ollama…"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

        case .runningManaged(let hotCount, let vramBytes):
            runningPod(
                isManaged: true,
                hotCount: hotCount,
                vramBytes: vramBytes
            )

        case .attachedExternal(let hotCount, let vramBytes):
            runningPod(
                isManaged: false,
                hotCount: hotCount,
                vramBytes: vramBytes
            )

        case .error(let message):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text(L("Ollama 启动失败"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                }
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack(spacing: 4) {
                    Button(action: onOpenLogs) {
                        Text(L("查看日志"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    Spacer(minLength: 2)
                    Button {
                        Task { await controller.startOllama() }
                    } label: {
                        Text(L("重试"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
        }
    }

    private func runningPod(isManaged: Bool, hotCount: Int, vramBytes: Int64) -> some View {
        let dotColor: Color = isManaged ? .green : .teal
        let label = isManaged ? L("运行中 · 托管实例") : L("已附着 · 外部")
        let labelColor = isManaged
            ? AIContrastColor.successText(colorScheme)
            : AIContrastColor.tealText(colorScheme)
        let firstHot = controller.runningModels.first
        let totalMem = max(Int64(1), Int64(controller.totalMemoryGB) * 1_073_741_824)
        let memFraction = min(1.0, max(0.0, Double(vramBytes) / Double(totalMem)))

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(dotColor).frame(width: 7, height: 7)
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
            }

            if let firstHot {
                HStack(spacing: 4) {
                    Text(hotCount > 1 ? L("%@ 等 %ld 个", firstHot.name, hotCount) : firstHot.name)
                        .font(.system(size: 10.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(CleanerByteFormatter.format(vramBytes))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: memFraction, total: 1)
                    .progressViewStyle(.linear)
                    .tint(dotColor)
                if let rem = firstHot.remainingText(now: controller.countdownNow) {
                    Text(L("剩 %@", rem))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(L("空闲 · 无常驻模型"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 4) {
                if hotCount > 0 {
                    Button {
                        Task { await controller.unloadAllModels() }
                    } label: {
                        Text(L("卸载全部"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
                Spacer(minLength: 2)
                if isManaged {
                    Button {
                        Task { await controller.stopOllama() }
                    } label: {
                        Text(L("停止"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .disabled(controller.isStartingOrStopping)
                } else {
                    Text(L("外部托管"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

@MainActor
private final class AITerminalLogSheetState: ObservableObject {
    @Published var activeTab: AILogSource = .ollama
}

struct AITerminalLogSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool
    @StateObject private var sheetState = AITerminalLogSheetState()
    @Environment(\.colorScheme) private var colorScheme

    private var activeText: String {
        let lines = sheetState.activeTab == .core ? controller.coreLogs : controller.ollamaLogs
        return lines.map { "[\($0.timestamp)] [\($0.level)] \($0.message)" }.joined(separator: "\n")
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "terminal.fill")
                    .foregroundStyle(.secondary)
                Text(L("查看诊断日志"))
                    .font(.headline)

                Picker("", selection: $sheetState.activeTab) {
                    ForEach(AILogSource.allCases) { src in
                        Text(src.title).tag(src)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)

                Spacer()

                Button(L("复制日志")) {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(activeText, forType: .string)
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(activeText.isEmpty)

                Button(L("清空")) {
                    Task { await controller.clearLogs(sheetState.activeTab) }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(activeText.isEmpty)

                Button(L("关闭")) {
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            if activeText.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "terminal")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                    Text(L("暂无运行日志"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    Text(verbatim: activeText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(16)
                }
            }
        }
        .frame(width: 720, height: 460)
        .background(palette.canvasBackground)
    }
}
