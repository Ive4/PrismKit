// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// MARK: - Contrast Palette & Glass Alias (Backed by PrismDesignSystem v2)

enum DownloadContrastColor {
    static func downloadAccentText(_ scheme: ColorScheme) -> Color { PrismContrastColor.cyan(scheme) }
    static func primaryLinkText(_ scheme: ColorScheme) -> Color { PrismContrastColor.accentBlue(scheme) }
    static func successText(_ scheme: ColorScheme) -> Color { PrismContrastColor.success(scheme) }
    static func warningText(_ scheme: ColorScheme) -> Color { PrismContrastColor.warning(scheme) }
    static func dangerText(_ scheme: ColorScheme) -> Color { PrismContrastColor.danger(scheme) }
    static func modelPurpleText(_ scheme: ColorScheme) -> Color { PrismContrastColor.purple(scheme) }
    static func voiceTealText(_ scheme: ColorScheme) -> Color { PrismContrastColor.teal(scheme) }
}

typealias DownloadGlassSurfaceModifier<S: InsettableShape> = PrismGlassSurfaceModifier<S>

// MARK: - Formatting Helpers

enum DownloadFormatters {
    static func etaText(_ seconds: Int64) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 {
            return L("剩 %lds", Int(clamped))
        }
        let mins = clamped / 60
        let secs = clamped % 60
        if mins < 60 {
            return secs > 0 ? L("剩 %ldm %lds", Int(mins), Int(secs)) : L("剩 %ldm", Int(mins))
        }
        let hours = mins / 60
        let remMins = mins % 60
        return L("剩 %ldh %ldm", Int(hours), Int(remMins))
    }

    static func relativeTimeText(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        f.locale = AppLanguage.uiLocale
        return f.localizedString(for: date, relativeTo: Date())
    }

    static func iconInfo(for task: DownloadTaskRecord) -> (symbol: String, tint: Color) {
        switch task.taskKind {
        case .llmModel:
            return ("cpu.fill", .purple)
        case .voiceModel:
            return ("waveform.and.mic", .teal)
        case .systemComponent:
            return ("arrow.triangle.2.circlepath", .blue)
        case .genericFile:
            let lower = task.title.lowercased()
            if lower.hasSuffix(".zip") || lower.hasSuffix(".7z") || lower.hasSuffix(".rar")
                || lower.hasSuffix(".tar") || lower.hasSuffix(".gz") || lower.hasSuffix(".xz")
                || lower.hasSuffix(".bz2") {
                return ("doc.zipper", .cyan)
            }
            if lower.hasSuffix(".dmg") || lower.hasSuffix(".iso") || lower.hasSuffix(".pkg") {
                return ("opticaldisc.fill", .cyan)
            }
            return ("doc.fill", .cyan)
        }
    }

    static func sourceBadgeColors(for label: String, scheme: ColorScheme) -> (fg: Color, tint: Color) {
        let lower = label.lowercased()
        if lower.contains("hugging") || lower.contains("hf") {
            return (DownloadContrastColor.modelPurpleText(scheme), .purple)
        }
        if label == L("魔搭") || lower.contains("modelscope") {
            return (DownloadContrastColor.voiceTealText(scheme), .teal)
        }
        if lower.contains("ollama") {
            return (DownloadContrastColor.primaryLinkText(scheme), .blue)
        }
        if lower.contains("github") {
            return (.secondary, .secondary)
        }
        return (DownloadContrastColor.downloadAccentText(scheme), .cyan)
    }
}

// MARK: - Segmented / Linear Progress Bar

struct DownloadSegmentedProgressBar: View {
    let fraction: Double
    let segments: [DownloadSegmentState]
    var fillTint: Color = .accentColor
    var height: CGFloat = 4
    var isIndeterminate = false
    let palette: SettingsPalette

    var body: some View {
        if segments.count >= 8 {
            HStack(spacing: 1.5) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(segmentColor(seg))
                }
            }
            .frame(height: max(5, height))
            .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
        } else if isIndeterminate {
            ProgressView()
                .progressViewStyle(.linear)
                .tint(fillTint)
                .frame(height: height)
        } else {
            GeometryReader { geo in
                let clamped = min(1.0, max(0.0, fraction))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                        .fill(palette.segmentedTrackFill)
                    RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                        .fill(fillTint)
                        .frame(width: clamped > 0 ? max(4, geo.size.width * clamped) : 0)
                }
            }
            .frame(height: height)
        }
    }

    private func segmentColor(_ state: DownloadSegmentState) -> Color {
        switch state {
        case .empty: palette.segmentedTrackFill
        case .active: Color(red: 0x32 / 255.0, green: 0xAD / 255.0, blue: 0xE6 / 255.0)
        case .completed: fillTint
        }
    }
}

// MARK: - Inline 3-Stage Micro-Pipeline for LLM Models

struct DownloadLLMStagePipeline: View {
    let task: DownloadTaskRecord
    var onRetryImport: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    private enum StepState {
        case pending, active, completed, failed
    }

    var body: some View {
        let pct = Int((task.progressFraction * 100).rounded())
        let states = stepStates
        HStack(spacing: 6) {
            stepItem(
                title: states.download == .active ? "\(L("① 下载分片")) \(pct)%" : L("① 下载分片"),
                state: states.download
            )
            Image(systemName: "arrow.right")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.tertiary)
            stepItem(title: L("② SHA-256 校验"), state: states.verify)
            Image(systemName: "arrow.right")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.tertiary)
            stepItem(title: L("③ 导入 Ollama"), state: states.ollama)

            if states.ollama == .failed, let onRetryImport {
                Button(L("重试注册"), action: onRetryImport)
                    .buttonStyle(.hoverLink)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            Spacer(minLength: 0)
        }
    }

    private var stepStates: (download: StepState, verify: StepState, ollama: StepState) {
        switch task.status {
        case .queued, .paused:
            return (task.completedBytes > 0 ? .active : .pending, .pending, .pending)
        case .active:
            return (.active, .pending, .pending)
        case .verifying:
            return (.completed, .active, .pending)
        case .importing:
            return (.completed, .completed, .active)
        case .completed:
            return (.completed, .completed, .completed)
        case .failed:
            let code = (task.errorCode ?? "").lowercased()
            if code.contains("ollama") || code.contains("import") || code.contains("create") {
                return (.completed, .completed, .failed)
            }
            if code.contains("sha") || code.contains("checksum") || code.contains("digest") {
                return (.completed, .failed, .pending)
            }
            return (.failed, .pending, .pending)
        case .cancelled:
            return (.pending, .pending, .pending)
        }
    }

    private func stepItem(title: String, state: StepState) -> some View {
        let (symbol, color): (String, Color) = {
            switch state {
            case .pending: ("circle", .secondary)
            case .active: ("circle.inset.filled", DownloadContrastColor.primaryLinkText(colorScheme))
            case .completed: ("checkmark.circle.fill", DownloadContrastColor.successText(colorScheme))
            case .failed: ("xmark.circle.fill", DownloadContrastColor.dangerText(colorScheme))
            }
        }()
        return HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 10.5, weight: state == .active ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(state == .pending ? .secondary : color)
                .lineLimit(1)
        }
    }
}

// MARK: - Cross-Module Shared Download Engine Caption

struct SharedDownloadEngineCaption: View {
    let snapshot: SharedDownloadBadgeSnapshot
    let onOpenDownloads: (UUID?) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let speedText = snapshot.bytesPerSec > 0
            ? " · \(CleanerByteFormatter.format(Int64(snapshot.bytesPerSec)))/s"
            : ""
        let label: String = {
            switch snapshot.engineKind {
            case .aria2:
                return L("aria2 加速中 · %ld 连接%@", max(1, snapshot.connections), speedText)
            case .nativeURLSession:
                return L("系统原生通道下载中…%@", speedText)
            case .ollamaNative:
                return L("Ollama 原生通道下载中…%@", speedText)
            }
        }()

        HStack(spacing: 8) {
            HStack(spacing: 4) {
                if snapshot.engineKind == .aria2 {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(DownloadContrastColor.downloadAccentText(colorScheme))
                }
                Text(label)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                onOpenDownloads(snapshot.taskID)
            } label: {
                HStack(spacing: 3) {
                    Text(L("在下载中心查看"))
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.hoverLink)
        }
    }
}

// MARK: - Redacted Diagnostic Log Sheet

struct DownloadDiagnosticLogSheet: View {
    @ObservedObject var controller: DownloadWorkbenchController
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var logText: String {
        controller.diagnosticLogs.joined(separator: "\n")
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "terminal.fill")
                    .foregroundStyle(.secondary)
                Text(L("下载引擎诊断日志"))
                    .font(.headline)

                Spacer()

                Button(L("复制诊断信息")) {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(DownloadRedactor.redact(logText), forType: .string)
                    controller.showToast(L("已复制脱敏诊断日志"), symbol: "checkmark.circle.fill", tint: .green)
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(logText.isEmpty)

                Button(L("清空")) {
                    controller.clearDiagnosticLogs()
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(logText.isEmpty)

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

            if logText.isEmpty {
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
                    Text(verbatim: logText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            }
        }
        .frame(width: 680, height: 420)
        .background(palette.canvasBackground)
    }
}
