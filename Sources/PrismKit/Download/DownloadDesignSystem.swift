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
        if task.isBitTorrentLike {
            return ("antenna.radiowaves.left.and.right", PrismColors.textSecondary)
        }
        switch task.taskKind {
        case .systemComponent:
            return ("arrow.triangle.2.circlepath", PrismColors.textSecondary)
        case .genericFile:
            let lower = task.title.lowercased()
            if lower.hasSuffix(".zip") || lower.hasSuffix(".7z") || lower.hasSuffix(".rar")
                || lower.hasSuffix(".tar") || lower.hasSuffix(".gz") || lower.hasSuffix(".xz")
                || lower.hasSuffix(".bz2") {
                return ("doc.zipper", PrismColors.textSecondary)
            }
            if lower.hasSuffix(".dmg") || lower.hasSuffix(".iso") || lower.hasSuffix(".pkg") {
                return ("opticaldisc.fill", PrismColors.textSecondary)
            }
            return ("doc.fill", PrismColors.textSecondary)
        }
    }

    static func sourceBadgeColors(for label: String, scheme: ColorScheme) -> (fg: Color, tint: Color) {
        let lower = label.lowercased()
        if lower.contains("magnet") || lower.contains("torrent") {
            return (PrismColors.statusCheckText, .orange)
        }
        if lower.contains("7zz") || lower.contains("更新") || lower.contains("update") {
            return (PrismColors.statusSafeText, .green)
        }
        if lower.contains("github") {
            return (PrismColors.statusNeutralText, .secondary)
        }
        return (PrismColors.statusInfoText, .cyan)
    }

    static func isArchiveOrDMGPath(_ path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        let supported: Set<String> = [
            "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz", "tbz2",
            "xz", "txz", "zst", "tzst", "iso", "cab", "wim", "dmg",
        ]
        return supported.contains(ext)
    }
}

// MARK: - Segmented / Linear Progress Bar

struct DownloadSegmentedProgressBar: View {
    let fraction: Double
    let segments: [DownloadSegmentState]
    var fillTint: Color = PrismColors.actionPrimary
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
                        .fill(PrismColors.fillSecondaryPressed)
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
        case .empty: PrismColors.fillSecondaryPressed
        case .active: PrismColors.textSecondary
        case .completed: fillTint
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
            ? " · \(PrismByteFormatter.format(Int64(snapshot.bytesPerSec)))/s"
            : ""
        let label: String = {
            switch snapshot.engineKind {
            case .aria2:
                return L("aria2 加速中 · %ld 连接%@", max(1, snapshot.connections), speedText)
            case .nativeURLSession:
                return L("系统原生通道下载中…%@", speedText)
            }
        }()

        HStack(spacing: 8) {
            HStack(spacing: 4) {
                if snapshot.engineKind == .aria2 {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(PrismColors.statusInfoText)
                }
                Text(label)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                onOpenDownloads(snapshot.taskID)
            } label: {
                HStack(spacing: 3) {
                    Text(L("去查看"))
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

    private var logText: String {
        controller.diagnosticLogs.joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "terminal.fill")
                    .foregroundStyle(PrismColors.textSecondary)
                Text(L("下载引擎诊断日志"))
                    .font(PrismTypography.sectionTitle)
                    .foregroundStyle(PrismColors.textPrimary)

                Spacer()

                Button(L("复制诊断")) {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(DownloadRedactor.redact(logText), forType: .string)
                    controller.showToast(L("已复制脱敏诊断日志"), symbol: "checkmark.circle.fill", tint: .green)
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(logText.isEmpty)

                Button(L("清空")) {
                    controller.clearDiagnosticLogs()
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(logText.isEmpty)

                Button(L("关闭")) {
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.prism(.primary, size: .small))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)

            if logText.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "terminal")
                        .font(.system(size: 26))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(L("暂无运行日志"))
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    Text(verbatim: logText)
                        .font(PrismTypography.monospaced())
                        .foregroundStyle(PrismColors.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            }
        }
        .frame(width: 680, height: 420)
        .background(PrismColors.surfaceBase)
    }
}
