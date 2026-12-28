// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

enum DownloadInspectorTab: String, CaseIterable, Identifiable {
    case overview
    case pipeline
    case logs

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: L("概览")
        case .pipeline: L("校验与路径")
        case .logs: L("诊断")
        }
    }
}

@MainActor
private final class DownloadTaskInspectorState: ObservableObject {
    @Published var computingHashTaskID: UUID?
}

struct DownloadTaskInspectorView: View {
    let task: DownloadTaskRecord
    @ObservedObject var controller: DownloadWorkbenchController
    @Binding var activeTab: DownloadInspectorTab
    let onClose: () -> Void
    let onRequestDelete: (DownloadTaskRecord) -> Void
    let onRefreshURL: (DownloadTaskRecord) -> Void

    @StateObject private var st = DownloadTaskInspectorState()

    var body: some View {
        let icon = DownloadFormatters.iconInfo(for: task)
        let pct = String(format: "%.1f%%", task.progressFraction * 100.0)

        VStack(spacing: 0) {
            inspectorHeader
            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    switch activeTab {
                    case .overview:
                        overviewContent(icon: icon, pct: pct)
                    case .pipeline:
                        pipelineContent(pct: pct)
                    case .logs:
                        logsContent
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(PrismColors.surfaceCard)
    }

    // MARK: - Segmented Header

    private var inspectorHeader: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(DownloadInspectorTab.allCases) { tab in
                    let selected = activeTab == tab
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            activeTab = tab
                        }
                    } label: {
                        Text(tab.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? PrismColors.textPrimary : PrismColors.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                    .fill(selected ? PrismColors.surfaceRaised : Color.clear)
                                    .shadow(color: selected ? Color.black.opacity(0.06) : .clear, radius: 1, y: 0.5)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    .fill(PrismColors.fillSecondary)
            )

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("关闭"))
            .accessibilityLabel(L("关闭"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: - Tab 1: Overview (64-cell Piece Map)

    private func overviewContent(icon: (symbol: String, tint: Color), pct: String) -> some View {
        let segments = task.sampledSegments(bucketCount: 64)
        let doneSegments = segments.filter { $0 == .completed }.count
        let sourceTint = sourceBadgeTint(for: task)

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                        .fill(PrismColors.fillSecondary)
                        .frame(width: 32, height: 32)
                        .overlay(
                            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        )
                        .overlay {
                            Image(systemName: icon.symbol)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(PrismColors.textSecondary)
                        }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        HStack(spacing: 5) {
                            PrismBadgePill(text: task.sourceLabel, textColor: sourceTint.fg, bgTint: sourceTint.bg)
                        }
                    }
                }

                Text(sizeProgressSummary(pct: pct))
                    .font(PrismTypography.numbers(11.5, weight: .regular))
                    .foregroundStyle(PrismColors.textSecondary)

                HStack(spacing: 6) {
                    primaryControlButtons
                    if task.status == .completed && !task.destinationPath.isEmpty && FileManager.default.fileExists(atPath: task.destinationPath) {
                        if ConfigStore.shared.config.archive.enabled && DownloadFormatters.isArchiveOrDMGPath(task.destinationPath) {
                            Button {
                                ArchiveWindowController.shared.show(opening: [URL(fileURLWithPath: task.destinationPath)])
                            } label: {
                                Label(L("归档打开"), systemImage: "doc.zipper")
                            }
                            .buttonStyle(.prism(.primary, size: .small))
                        } else {
                            Button(L("打开文件")) {
                                NSWorkspace.shared.open(URL(fileURLWithPath: task.destinationPath))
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

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(segments.isEmpty ? L("进度与连接") : L("分片热图（64 块）"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer()
                    if !segments.isEmpty {
                        Text("\(doneSegments)/\(segments.count)")
                            .font(PrismTypography.metadata.monospacedDigit())
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    if !segments.isEmpty {
                        pieceGrid(segments: segments)
                    } else {
                        linearProgressBar
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                        .fill(PrismColors.fillSecondary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                )

                kvRow(L("当前速度"), speedSummary, numeric: true)
                kvRow(L("活跃连接"), L("%ld 连接", task.connections), numeric: true)
                kvRow(L("下载通道"), engineLabel)
                kvRow(L("代理状态"), controller.proxyDiagnosticDescription())
                if task.childFileCount > 1 {
                    kvRow(L("文件进度"), L("已完成 %ld/%ld 个文件", task.completedFileCount, task.childFileCount), numeric: true)
                }
            }
        }
    }

    // MARK: - Tab 2: 3-Stage Verification Pipeline & Paths

    private func pipelineContent(pct: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("三阶段校验管线"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)

                pipelineCard(
                    symbol: task.errorCode == "insufficient_disk" ? "xmark.circle.fill" : "checkmark.circle.fill",
                    color: task.errorCode == "insufficient_disk" ? PrismColors.statusDangerText : PrismColors.statusSafeText,
                    title: task.errorCode == "insufficient_disk" ? L("磁盘空间不足") : L("磁盘空间预检通过"),
                    subtitle: task.errorCode == "insufficient_disk" ? L("请清理磁盘空间后重试") : L("目标卷剩余空间充足")
                )

                pipelineCard(
                    symbol: task.status == .completed || task.status == .verifying
                        ? "checkmark.circle.fill"
                        : (task.status == .failed ? "exclamationmark.circle.fill" : "bolt.fill"),
                    color: task.status == .completed || task.status == .verifying
                        ? PrismColors.statusSafeText
                        : (task.status == .failed ? PrismColors.statusDangerText : PrismColors.statusInfoText),
                    title: L("多线程分片下载（%@）", pct),
                    subtitle: sizeProgressSummary(pct: pct)
                )

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: task.verifiedSHA256 != nil ? "checkmark.shield.fill" : (task.status == .verifying ? "circle.inset.filled" : "shield"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(task.verifiedSHA256 != nil ? PrismColors.statusSafeText : (task.status == .verifying ? PrismColors.statusInfoText : PrismColors.textTertiary))
                            .frame(width: 16)
                            .padding(.top, 1)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(task.verifiedSHA256 != nil
                                 ? L("SHA-256 校验通过")
                                 : (task.status == .verifying ? L("正在校验 SHA-256…") : L("SHA-256 待校验")))
                                .font(PrismTypography.callout.weight(.semibold))
                                .foregroundStyle(PrismColors.textPrimary)

                            if let expected = task.verifiedSHA256 ?? task.expectedSHA256 {
                                Text(expected.count >= 20 ? "\(expected.prefix(12))…\(expected.suffix(8))" : expected)
                                    .font(PrismTypography.monospaced(10.5))
                                    .foregroundStyle(PrismColors.textSecondary)
                                    .textSelection(.enabled)
                                Button(L("复制摘要")) {
                                    let pb = NSPasteboard.general
                                    pb.clearContents()
                                    pb.setString(expected, forType: .string)
                                    controller.showToast(L("已复制 SHA-256 摘要"), symbol: "doc.on.doc", tint: .green)
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                                .padding(.top, 2)
                            } else if task.status == .completed && !task.destinationPath.isEmpty && FileManager.default.fileExists(atPath: task.destinationPath) {
                                if st.computingHashTaskID == task.taskID {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.mini)
                                        Text(L("正在计算 SHA-256…"))
                                            .font(PrismTypography.metadata)
                                            .foregroundStyle(PrismColors.textSecondary)
                                    }
                                } else {
                                    Button(L("立即计算 SHA-256")) {
                                        let targetID = task.taskID
                                        st.computingHashTaskID = targetID
                                        Task {
                                            _ = await controller.computeAndStoreSHA256(for: targetID)
                                            if st.computingHashTaskID == targetID {
                                                st.computingHashTaskID = nil
                                            }
                                        }
                                    }
                                    .buttonStyle(.prism(.secondary, size: .small))
                                    .padding(.top, 2)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(PrismColors.fillSecondary))
                .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 8) {
                Text(L("路径与来源"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)

                if !task.destinationPath.isEmpty {
                    Text(L("本地保存位置"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textTertiary)
                    Button {
                        let url = URL(fileURLWithPath: task.destinationPath)
                        if FileManager.default.fileExists(atPath: url.path) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } else {
                            NSWorkspace.shared.open(url.deletingLastPathComponent())
                        }
                    } label: {
                        Text(task.destinationPath)
                            .font(PrismTypography.monospaced(10.5))
                            .foregroundStyle(PrismColors.textPrimary)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(shape.fill(PrismColors.fillSecondary))
                            .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }

                Text(L("来源地址（已脱敏）"))
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.top, 2)
                Text(DownloadRedactor.sanitizeURLString(task.sanitizedURL))
                    .font(PrismTypography.monospaced(10.5))
                    .foregroundStyle(PrismColors.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(shape.fill(PrismColors.fillSecondary))
                    .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
            }
        }
    }

    // MARK: - Tab 3: Redacted Diagnostics

    private var logsContent: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        let recent = controller.diagnosticLogs.suffix(18).joined(separator: "\n")

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("脱敏诊断日志"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)
                Spacer()
                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(controller.diagnosticSummary(for: task), forType: .string)
                    controller.showToast(L("已复制脱敏诊断信息"), symbol: "checkmark.circle.fill", tint: .green)
                } label: {
                    Label(L("复制诊断"), systemImage: "doc.on.doc")
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }

            if let err = task.errorMessage, !err.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(DownloadRedactor.redact(err))
                        .font(PrismTypography.monospaced(10.5))
                        .foregroundStyle(PrismColors.statusDangerText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 6) {
                        if task.originKind == .userManual {
                            Button(L("重新下载")) {
                                Task { await controller.redownloadTask(task.taskID) }
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }
                        if task.errorCode == "signed_url_expired" {
                            Button(L("更新链接")) {
                                onRefreshURL(task)
                            }
                            .buttonStyle(.prism(.primary, size: .small))
                        }
                    }
                }
                .padding(10)
                .background(shape.fill(PrismColors.statusDangerFill))
                .overlay(shape.strokeBorder(PrismColors.statusDangerText.opacity(0.2), lineWidth: 0.5))
            }

            if !recent.isEmpty {
                ScrollView(.vertical) {
                    Text(verbatim: recent)
                        .font(PrismTypography.monospaced(10))
                        .foregroundStyle(PrismColors.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                }
                .frame(minHeight: 120, maxHeight: 260)
                .background(shape.fill(PrismColors.surfaceBase))
                .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
            } else if task.errorMessage == nil {
                Text(L("暂无异常日志记录"))
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.vertical, 12)
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            Button(role: .destructive) {
                onRequestDelete(task)
            } label: {
                Label(L("删除任务"), systemImage: "trash")
                    .foregroundStyle(PrismColors.statusDangerText)
            }
            .buttonStyle(.prism(.soft, size: .small))
        }
    }

    // MARK: - Subviews & Helpers

    @ViewBuilder
    private var primaryControlButtons: some View {
        switch task.status {
        case .active, .queued:
            Button {
                Task { await controller.pauseTask(task.taskID) }
            } label: {
                Label(L("暂停"), systemImage: "pause.fill")
            }
            .buttonStyle(.prism(.secondary, size: .small))
        case .paused, .failed:
            Button {
                Task { await controller.resumeTask(task.taskID) }
            } label: {
                Label(task.status == .paused ? L("继续") : L("重试"), systemImage: task.status == .paused ? "play.fill" : "arrow.clockwise")
            }
            .buttonStyle(.prism(.primary, size: .small))
        default:
            EmptyView()
        }
    }

    private func pieceGrid(segments: [DownloadSegmentState]) -> some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 2.5), count: 16)
        return LazyVGrid(columns: cols, spacing: 2.5) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(segmentColor(seg))
                    .frame(height: 8)
            }
        }
    }

    private var linearProgressBar: some View {
        GeometryReader { geo in
            let clamped = min(1.0, max(0.0, task.progressFraction))
            ZStack(alignment: .leading) {
                Capsule().fill(PrismColors.fillSecondaryPressed)
                Capsule().fill(progressTint)
                    .frame(width: clamped > 0 ? max(5, geo.size.width * clamped) : 0)
            }
        }
        .frame(height: 5)
    }

    private func segmentColor(_ state: DownloadSegmentState) -> Color {
        switch state {
        case .empty: PrismColors.fillSecondaryPressed
        case .active: PrismColors.Chart.sky
        case .completed: progressTint
        }
    }

    private func pipelineCard(symbol: String, color: Color, title: String, subtitle: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 16)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PrismTypography.callout.weight(.semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                Text(subtitle)
                    .font(PrismTypography.metadata.monospacedDigit())
                    .foregroundStyle(PrismColors.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
    }

    private func kvRow(_ key: String, _ value: String, numeric: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .font(PrismTypography.metadata)
                .foregroundStyle(PrismColors.textTertiary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .font(numeric ? PrismTypography.numbers(11.5, weight: .regular) : PrismTypography.metadata)
                .foregroundStyle(PrismColors.textPrimary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sourceBadgeTint(for task: DownloadTaskRecord) -> (fg: Color, bg: Color) {
        if task.isBitTorrentLike {
            return (PrismColors.statusCheckText, PrismColors.statusCheckText)
        }
        if task.originKind == .localModel {
            return (PrismColors.statusInfoText, PrismColors.statusInfoText)
        }
        if task.originKind == .appUpdate || task.originKind == .archive7zz {
            return (PrismColors.statusSafeText, PrismColors.statusSafeText)
        }
        return (PrismColors.statusNeutralText, PrismColors.statusNeutralText)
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
        case .aria2: L("多线程分片")
        case .nativeURLSession: L("标准单连接")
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
