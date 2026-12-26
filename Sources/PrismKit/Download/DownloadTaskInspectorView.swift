// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class DownloadTaskInspectorState: ObservableObject {
    @Published var isComputingHash = false
}

struct DownloadTaskInspectorView: View {
    let task: DownloadTaskRecord
    @ObservedObject var controller: DownloadWorkbenchController
    let onClose: () -> Void
    let onRequestDelete: (DownloadTaskRecord) -> Void
    @StateObject private var st = DownloadTaskInspectorState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let icon = DownloadFormatters.iconInfo(for: task)
        let sourceColors = DownloadFormatters.sourceBadgeColors(for: task.sourceLabel, scheme: colorScheme)
        let segments = task.sampledSegments(bucketCount: 32)
        let doneSegments = segments.filter { $0 == .completed }.count
        let pct = String(format: "%.1f%%", task.progressFraction * 100.0)
        let hasError = task.status == .failed

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(L("任务详情"))
                    .font(.system(size: 12.5, weight: .semibold))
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
            .padding(.vertical, 10)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    // 1. Summary Header
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 10) {
                            IconBadge(symbol: icon.symbol, tint: icon.tint, size: 30)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(task.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                                HStack(spacing: 5) {
                                    PrismBadgePill(
                                        text: task.sourceLabel,
                                        textColor: sourceColors.fg,
                                        bgTint: sourceColors.tint
                                    )
                                    if task.engineKind != .aria2 {
                                        PrismBadgePill(
                                            text: L("原生通道"),
                                            textColor: DownloadContrastColor.warningText(colorScheme),
                                            bgTint: .orange
                                        )
                                    }
                                }
                            }
                        }

                        Text(sizeProgressSummary(pct: pct))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)

                        HStack(spacing: 6) {
                            primaryControlButtons
                            if task.status == .completed && !task.destinationPath.isEmpty && FileManager.default.fileExists(atPath: task.destinationPath) {
                                Button(L("打开文件")) {
                                    NSWorkspace.shared.open(URL(fileURLWithPath: task.destinationPath))
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                                if ConfigStore.shared.config.archive.enabled && DownloadFormatters.isArchiveOrDMGPath(task.destinationPath) {
                                    Button(L("归档打开")) {
                                        ArchiveWindowController.shared.show(opening: [URL(fileURLWithPath: task.destinationPath)])
                                    }
                                    .buttonStyle(.prism(.secondary, size: .small))
                                }
                            }
                            if !task.destinationPath.isEmpty {
                                Button(L("访达定位")) {
                                    let url = URL(fileURLWithPath: task.destinationPath)
                                    if FileManager.default.fileExists(atPath: url.path) {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    } else {
                                        NSWorkspace.shared.open(url.deletingLastPathComponent())
                                    }
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                            }
                            Spacer(minLength: 0)
                        }
                    }

                    SettingsCardDivider()

                    // 2. Pieces / Connections Grid
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("分片与连接状态"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading, spacing: 8) {
                            if !segments.isEmpty {
                                pieceGrid(segments: segments, palette: palette)
                                Text(L("已完成 %ld/%ld · 活跃 %ld 连接 · %@", doneSegments, segments.count, task.connections, speedSummary))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            } else {
                                DownloadSegmentedProgressBar(
                                    fraction: task.progressFraction,
                                    segments: [],
                                    fillTint: progressTint,
                                    height: 5,
                                    isIndeterminate: task.status == .active && task.totalBytes == 0,
                                    palette: palette
                                )
                                Text(L("活跃 %ld 连接 · %@", task.connections, speedSummary))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if task.childFileCount > 1 {
                                Text(L("已完成 %ld/%ld 个文件", task.completedFileCount, task.childFileCount))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(L("通道：%@ · 代理：%@", engineLabel, controller.proxyDiagnosticDescription()))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.nestedCardFill)
                        )
                    }

                    SettingsCardDivider()

                    // 3. Verification & Post-Processing Pipeline
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("校验与后处理管线"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)

                        pipelineRow(
                            symbol: task.errorCode == "insufficient_disk" ? "xmark.circle.fill" : "checkmark.circle.fill",
                            color: task.errorCode == "insufficient_disk"
                                ? DownloadContrastColor.dangerText(colorScheme)
                                : DownloadContrastColor.successText(colorScheme),
                            text: task.errorCode == "insufficient_disk" ? L("磁盘空间不足") : L("磁盘空间预检通过")
                        )

                        pipelineRow(
                            symbol: task.status == .completed || task.status == .verifying
                                ? "checkmark.circle.fill"
                                : (task.status == .active ? "circle.inset.filled" : "circle"),
                            color: task.status == .completed || task.status == .verifying
                                ? DownloadContrastColor.successText(colorScheme)
                                : (task.status == .active ? DownloadContrastColor.primaryLinkText(colorScheme) : .secondary),
                            text: L("下载分片（%@）", pct)
                        )

                        if let expected = task.verifiedSHA256 ?? task.expectedSHA256 {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    pipelineRow(
                                        symbol: task.verifiedSHA256 != nil ? "checkmark.circle.fill" : (task.status == .verifying ? "circle.inset.filled" : "circle"),
                                        color: task.verifiedSHA256 != nil
                                            ? DownloadContrastColor.successText(colorScheme)
                                            : (task.status == .verifying ? DownloadContrastColor.primaryLinkText(colorScheme) : .secondary),
                                        text: task.verifiedSHA256 != nil ? L("SHA-256 校验通过") : L("SHA-256 待校验")
                                    )
                                    Spacer(minLength: 4)
                                    Button(L("复制摘要")) {
                                        let pb = NSPasteboard.general
                                        pb.clearContents()
                                        pb.setString(expected, forType: .string)
                                        controller.showToast(L("已复制 SHA-256 摘要"), symbol: "doc.on.doc", tint: .green)
                                    }
                                    .buttonStyle(.hoverLink)
                                    .font(.system(size: 12))
                                }
                                if expected.count >= 20 {
                                    Text("\(expected.prefix(12))…\(expected.suffix(8))")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                        .padding(.leading, 20)
                                }
                            }
                        } else if task.status == .completed && !task.destinationPath.isEmpty && FileManager.default.fileExists(atPath: task.destinationPath) {
                            HStack(spacing: 6) {
                                pipelineRow(
                                    symbol: st.isComputingHash ? "circle.inset.filled" : "checkmark.shield",
                                    color: st.isComputingHash ? DownloadContrastColor.primaryLinkText(colorScheme) : .secondary,
                                    text: st.isComputingHash ? L("正在计算 SHA-256…") : L("SHA-256 未校验")
                                )
                                Spacer(minLength: 4)
                                if st.isComputingHash {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Button(L("计算 SHA-256")) {
                                        st.isComputingHash = true
                                        Task {
                                            _ = await controller.computeAndStoreSHA256(for: task.taskID)
                                            st.isComputingHash = false
                                        }
                                    }
                                    .buttonStyle(.hoverLink)
                                    .font(.system(size: 12))
                                }
                            }
                        } else {
                            pipelineRow(
                                symbol: task.status == .verifying ? "circle.inset.filled" : (task.status == .completed ? "checkmark.circle.fill" : "circle"),
                                color: task.status == .verifying
                                    ? DownloadContrastColor.primaryLinkText(colorScheme)
                                    : (task.status == .completed ? DownloadContrastColor.successText(colorScheme) : .secondary),
                                text: task.status == .verifying ? L("正在校验 SHA-256…") : L("SHA-256 校验")
                            )
                        }

                        if !task.destinationPath.isEmpty {
                            Button {
                                let url = URL(fileURLWithPath: task.destinationPath)
                                if FileManager.default.fileExists(atPath: url.path) {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                } else {
                                    NSWorkspace.shared.open(url.deletingLastPathComponent())
                                }
                            } label: {
                                Text(L("保存位置：%@", task.destinationPath))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }

                        Text(L("来源地址：%@", DownloadRedactor.sanitizeURLString(task.sanitizedURL)))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }

                    SettingsCardDivider()

                    // 4. Error & Redacted Diagnostics
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("错误与诊断日志摘要（脱敏）"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(hasError ? DownloadContrastColor.dangerText(colorScheme) : .secondary)

                        if let err = task.errorMessage, !err.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(DownloadRedactor.redact(err))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(DownloadContrastColor.dangerText(colorScheme))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                HStack(spacing: 8) {
                                    if task.originKind == .userManual {
                                        Button(L("重新下载")) {
                                            Task {
                                                await controller.redownloadTask(task.taskID)
                                            }
                                        }
                                        .buttonStyle(.prism(.secondary, size: .small))
                                    }
                                    if task.errorCode == "signed_url_expired" {
                                        Button(L("更新链接")) {
                                            NotificationCenter.default.post(
                                                name: DownloadWorkbenchWindowController.openNewDownloadNotification,
                                                object: [String]()
                                            )
                                        }
                                        .buttonStyle(.prism(.secondary, size: .small))
                                    }
                                }
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.red.opacity(colorScheme == .dark ? 0.14 : 0.08))
                            )
                        }

                        let recent = controller.diagnosticLogs.suffix(8).joined(separator: "\n")
                        if !recent.isEmpty {
                            Text(verbatim: recent)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(9)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(palette.nestedCardFill)
                                )
                        } else if task.errorMessage == nil {
                            Text(L("暂无异常日志记录"))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }

                        HStack {
                            Button(L("删除任务"), role: .destructive) {
                                onRequestDelete(task)
                            }
                            .buttonStyle(.prism(.soft, size: .small))
                            .foregroundStyle(PrismColors.statusDangerText)

                            Spacer()

                            Button(L("复制诊断")) {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString(controller.diagnosticSummary(for: task), forType: .string)
                                controller.showToast(L("已复制脱敏诊断信息"), symbol: "checkmark.circle.fill", tint: .green)
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }
                    }
                }
                .padding(14)
            }
        }
        .background(palette.cardFill)
    }

    @ViewBuilder
    private var primaryControlButtons: some View {
        switch task.status {
        case .active, .queued:
            Button(L("暂停")) {
                Task { await controller.pauseTask(task.taskID) }
            }
            .buttonStyle(.prism(.secondary, size: .small))
        case .paused, .failed:
            Button(task.status == .paused ? L("继续") : L("重试")) {
                Task { await controller.resumeTask(task.taskID) }
            }
            .buttonStyle(.prism(.primary, size: .small))
        default:
            EmptyView()
        }
    }

    private func pieceGrid(segments: [DownloadSegmentState], palette: SettingsPalette) -> some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 2.5), count: 16)
        return LazyVGrid(columns: cols, spacing: 2.5) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(segmentColor(seg, palette: palette))
                    .frame(height: 8)
            }
        }
    }

    private func segmentColor(_ state: DownloadSegmentState, palette: SettingsPalette) -> Color {
        switch state {
        case .empty: PrismColors.fillSecondaryPressed
        case .active: PrismColors.textSecondary
        case .completed: progressTint
        }
    }

    private func pipelineRow(symbol: String, color: Color, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 14)
            Text(text)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    private var progressTint: Color {
        switch task.status {
        case .completed: PrismColors.statusSafeText
        case .paused: PrismColors.textTertiary
        case .failed: PrismColors.actionDestructive
        default: PrismColors.actionPrimary
        }
    }

    private var engineLabel: String {
        switch task.engineKind {
        case .aria2: "aria2c JSON-RPC"
        case .nativeURLSession: L("原生 URLSession 通道")
        }
    }

    private var speedSummary: String {
        task.bytesPerSec > 0 ? "\(PrismByteFormatter.format(Int64(task.bytesPerSec)))/s" : "0 B/s"
    }

    private func sizeProgressSummary(pct: String) -> String {
        if task.totalBytes > 0 {
            return "\(PrismByteFormatter.format(task.completedBytes)) / \(PrismByteFormatter.format(task.totalBytes)) · \(pct)"
        }
        return "\(PrismByteFormatter.format(task.completedBytes)) · \(task.statusText ?? "")"
    }
}
