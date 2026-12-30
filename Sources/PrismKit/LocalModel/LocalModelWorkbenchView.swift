// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class LocalModelWorkbenchUIState: ObservableObject {
    @Published var isLogSheetPresented = false
}

struct LocalModelWorkbenchView: View {
    @ObservedObject var controller: LocalModelController
    @ObservedObject var configStore: ConfigStore
    let onOpenSettings: (SettingsItem.ID?) -> Void

    @StateObject private var ui = LocalModelWorkbenchUIState()

    var body: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                sidebar
                    .frame(width: PrismLayout.sidebarWidth)
                    .background(PrismColors.surfaceCard.ignoresSafeArea())
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(PrismColors.borderSubtle)
                            .frame(width: 1)
                            .ignoresSafeArea()
                    }

                mainStage
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .background(PrismColors.surfaceBase.ignoresSafeArea())
            }

            if let toast = controller.toast {
                PrismFloatingToast(
                    message: toast.message,
                    symbol: toast.symbol,
                    tint: toast.tint,
                    lineLimit: toast.isError ? 2 : 1,
                    onDismiss: { controller.toast = nil }
                )
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(minWidth: 880, idealWidth: 1040, minHeight: 560, idealHeight: 680)
        .animation(PrismMotion.toast, value: controller.toast?.id)
        .sheet(isPresented: $ui.isLogSheetPresented) {
            LocalModelDiagnosticLogSheet(controller: controller, isPresented: $ui.isLogSheetPresented)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: PrismLayout.trafficLightClearance)

            PrismBrandMark(
                title: L("本地模型"),
                subtitle: "llama.cpp · MLX · \(controller.totalMemoryGB) GB"
            )
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.bottom, PrismSpacing.small)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: PrismSpacing.xxxSmall) {
                    Text(L("工作区"))
                        .font(PrismTypography.metadata.weight(.semibold))
                        .foregroundStyle(PrismColors.textTertiary)
                        .padding(.horizontal, PrismSpacing.xSmall)
                        .padding(.bottom, PrismSpacing.xxxSmall)

                    ForEach(LocalModelWorkbenchSection.allCases) { section in
                        sidebarRow(section)
                    }
                }
                .padding(.horizontal, PrismSpacing.small)
            }

            Spacer(minLength: PrismSpacing.xSmall)

            LocalModelSidebarStatusPod(
                controller: controller,
                configStore: configStore,
                onTapDownload: { controller.selectedSection = .explore },
                onOpenLogs: { ui.isLogSheetPresented = true }
            )
            .padding(.horizontal, PrismSpacing.small)
            .padding(.bottom, PrismSpacing.xSmall)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)
                .padding(.horizontal, PrismSpacing.small)

            HStack {
                PrismIconButton(
                    symbol: "terminal",
                    size: .toolbar,
                    helpText: L("查看诊断日志")
                ) {
                    ui.isLogSheetPresented = true
                }

                Spacer()

                PrismIconButton(
                    symbol: "gearshape",
                    size: .toolbar,
                    helpText: L("本地模型设置")
                ) {
                    onOpenSettings(nil)
                }
            }
            .padding(.horizontal, PrismSpacing.small)
            .padding(.vertical, PrismSpacing.xSmall)
        }
    }

    private func sidebarRow(_ section: LocalModelWorkbenchSection) -> some View {
        let isSelected = controller.selectedSection == section
        return PrismSidebarRow(
            symbol: section.symbol,
            tint: section.tint,
            title: section.title,
            isSelected: isSelected,
            action: { controller.selectedSection = section }
        ) { _ in
            switch section {
            case .installed where !controller.installedModels.isEmpty:
                countPill("\(controller.installedModels.count)")
            case .explore where controller.hasActiveDownloads:
                Circle().fill(PrismColors.statusInfoText).frame(width: 6, height: 6)
            case .discovery:
                let count = controller.unmanagedCandidates.count + (controller.spaceHealth?.issueCount ?? 0)
                if count > 0 {
                    countPill("\(count)", highlight: true)
                }
            default:
                EmptyView()
            }
        }
    }

    private func countPill(_ text: String, highlight: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(highlight ? PrismColors.statusCheckText : PrismColors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                Capsule().fill(highlight ? PrismColors.statusCheckFill : PrismColors.fillSecondary)
            )
    }

    private var mainStage: some View {
        VStack(spacing: PrismSpacing.small) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(controller.selectedSection.title)
                        .font(PrismTypography.sectionTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                }

                Spacer(minLength: 8)

                if controller.isInstallingRuntime {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(L("正在安装 %@…", controller.installingRuntimeLabel))
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(PrismColors.fillSecondary))
                }

                SettingsStatusPill(
                    text: controller.gatewayRunning ? "127.0.0.1:\(controller.gatewayPort)" : L("网关未开启"),
                    dotColor: controller.gatewayRunning ? .green : .secondary,
                    tint: controller.gatewayRunning ? PrismColors.statusSafeText : PrismColors.statusNeutralText
                )

                Button(L("复制 API 地址")) {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(configStore.config.localModels.resolvedGatewayBaseURL, forType: .string)
                    controller.showToast(L("已复制网关地址"), symbol: "doc.on.doc", tint: .green)
                }
                .buttonStyle(.prism(.secondary, size: .small))

                PrismIconButton(
                    symbol: "arrow.clockwise",
                    size: .toolbar,
                    isLoading: controller.isScanning,
                    helpText: L("重新检测")
                ) {
                    Task { await controller.refreshAll() }
                }
                .disabled(controller.isScanning)
            }
            .frame(height: 36)
            .padding(.top, 12)
            .padding(.horizontal, PrismLayout.canvasPadding)

            PrismStageCard {
                switch controller.selectedSection {
                case .installed:
                    LocalModelInstalledView(
                        controller: controller,
                        configStore: configStore,
                        onOpenSettings: onOpenSettings
                    )
                case .explore:
                    LocalModelExploreView(
                        controller: controller,
                        configStore: configStore
                    )
                case .discovery:
                    LocalModelDiscoveryHealthView(
                        controller: controller,
                        configStore: configStore
                    )
                case .benchmark:
                    LocalModelBenchmarkView(
                        controller: controller,
                        configStore: configStore
                    )
                }
            }
            .padding(.horizontal, PrismLayout.canvasPadding)
            .padding(.bottom, 18)
        }
    }
}

// MARK: - Sidebar Status Pod

private struct LocalModelSidebarStatusPod: View {
    @ObservedObject var controller: LocalModelController
    @ObservedObject var configStore: ConfigStore
    let onTapDownload: () -> Void
    let onOpenLogs: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            if let job = controller.activeDownloadJob {
                downloadPod(job)
                    .contentShape(shape)
                    .onTapGesture(perform: onTapDownload)
            } else if let worker = controller.runningWorkers.first {
                hotWorkerPod(worker)
            } else {
                standbyPod
            }

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)

            HStack(spacing: 5) {
                Circle()
                    .fill(controller.almaStatus.reachable ? (controller.almaStatus.isBoundToPrismProvider ? Color.green : Color.orange) : Color.secondary.opacity(0.45))
                    .frame(width: 6, height: 6)
                Text(almaCaption)
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private var almaCaption: String {
        if !controller.almaStatus.reachable {
            return L("Alma 未运行")
        }
        if controller.almaStatus.isBoundToPrismProvider {
            return L("Alma 工具模型已接入")
        }
        return L("Alma 已在线 · 未绑定")
    }

    private func downloadPod(_ job: LocalModelDownloadJob) -> some View {
        let pct = Int((job.progressFraction * 100).rounded())
        let speedMB = job.bytesPerSec / (1024.0 * 1024.0)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(PrismColors.statusInfoText)
                Text(job.repoID)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                Text("\(pct)%")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(PrismColors.statusInfoText)
            }
            ProgressView(value: job.progressFraction, total: 1)
                .progressViewStyle(.linear)
                .tint(PrismColors.statusInfoText)
            Text(String(format: "%.1f MB/s · %ld/%ld", speedMB, job.currentFileIndex, job.totalFiles))
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(PrismColors.textSecondary)
        }
    }

    private func hotWorkerPod(_ worker: LocalRunningWorker) -> some View {
        let totalMem = max(Int64(1), Int64(controller.totalMemoryGB) * 1_073_741_824)
        let frac = min(1.0, max(0.0, Double(controller.totalHotRSSBytes) / Double(totalMem)))
        let idleEnabled = configStore.config.localModels.idleUnloadEnabled
        let timeout = configStore.config.localModels.idleTimeoutSeconds

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                Text(worker.engineLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PrismColors.statusSafeText)
                Spacer()
                Text(PrismByteFormatter.format(controller.totalHotRSSBytes))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(PrismColors.textSecondary)
            }
            Text(worker.displayName)
                .font(.system(size: 10.5, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            ProgressView(value: frac, total: 1)
                .progressViewStyle(.linear)
                .tint(.green)
            HStack {
                if idleEnabled {
                    Text(worker.activeRequests > 0 ? L("推理中…") : L("闲置 %@", worker.remainingIdleText(now: controller.countdownNow, timeoutSeconds: timeout)))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(PrismColors.textSecondary)
                }
                Spacer()
                Button(L("释放")) {
                    controller.unloadAllModels()
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }
        }
    }

    private var standbyPod: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Circle()
                    .fill(controller.gatewayRunning ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                Text(controller.gatewayRunning ? L("待命 · 0 MB 常驻") : L("网关未启动"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
            }
            if let err = controller.gatewayError, !controller.gatewayRunning {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundStyle(PrismColors.statusDangerText)
                    .lineLimit(2)
                Button(L("查看日志"), action: onOpenLogs)
                    .buttonStyle(.prism(.secondary, size: .small))
            } else {
                Text(L("收到请求时按需唤醒子进程"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(PrismColors.textSecondary)
            }
        }
    }
}

// MARK: - Memory Fit Badge

struct LocalMemoryFitBadge: View {
    let level: LocalMemoryFitLevel

    var body: some View {
        let (symbol, text, fg, bg): (String, String, Color, Color) = {
            switch level {
            case .comfortable(let r):
                return ("checkmark.circle.fill", L("流畅 %ld%%", Int((r * 100).rounded())), PrismColors.statusSafeText, .green)
            case .tight(let r):
                return ("exclamationmark.triangle.fill", L("偏紧 %ld%%", Int((r * 100).rounded())), PrismColors.statusCheckText, .orange)
            case .exceeds(let r):
                return ("exclamationmark.octagon.fill", L("超限 %ld%%", Int((r * 100).rounded())), PrismColors.statusDangerText, .red)
            }
        }()
        PrismBadgePill(text: text, symbol: symbol, textColor: fg, bgTint: bg, monospacedDigits: true)
    }
}

// MARK: - Diagnostic Logs Sheet

struct LocalModelDiagnosticLogSheet: View {
    @ObservedObject var controller: LocalModelController
    @Binding var isPresented: Bool

    private var formattedLogs: String {
        controller.diagnosticLogs
            .map { "[\($0.timestamp)] [\($0.source)] [\($0.level)] \($0.message)" }
            .joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "terminal.fill")
                    .foregroundStyle(PrismColors.textSecondary)
                Text(L("本地模型诊断日志"))
                    .font(PrismTypography.sectionTitle)
                Spacer()
                Button(L("复制日志")) {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(formattedLogs, forType: .string)
                    controller.showToast(L("已复制日志"), symbol: "doc.on.doc", tint: .green)
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(formattedLogs.isEmpty)

                Button(L("清空")) {
                    controller.clearLogs()
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(formattedLogs.isEmpty)

                Button(L("关闭")) { isPresented = false }
                    .buttonStyle(.prism(.primary, size: .small))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            if formattedLogs.isEmpty {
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
                    Text(verbatim: formattedLogs)
                        .font(PrismTypography.monospaced(11))
                        .foregroundStyle(PrismColors.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            }
        }
        .frame(width: 720, height: 460)
        .background(PrismColors.surfaceBase)
    }
}
