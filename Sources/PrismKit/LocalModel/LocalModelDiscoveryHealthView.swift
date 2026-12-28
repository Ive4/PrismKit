// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class LocalModelDiscoveryUIState: ObservableObject {
    @Published var selectedPaths: Set<String> = []
    @Published var showScanRootsSheet = false
}

struct LocalModelDiscoveryHealthView: View {
    @ObservedObject var controller: LocalModelController
    @ObservedObject var configStore: ConfigStore

    @StateObject private var ui = LocalModelDiscoveryUIState()

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                unmanagedSection
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                spaceHealthSection
            }
            .padding(16)
        }
        .onAppear {
            if controller.spaceHealth == nil {
                Task { await controller.refreshSpaceHealth() }
            }
        }
        .sheet(isPresented: $ui.showScanRootsSheet) {
            scanRootsSheet
        }
    }

    private var unmanagedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(L("未纳管的本机模型（%ld）", controller.unmanagedCandidates.count))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(PrismColors.textPrimary)
                Spacer()
                Button(L("自定义扫描目录")) {
                    ui.showScanRootsSheet = true
                }
                .buttonStyle(.prism(.secondary, size: .small))

                if !ui.selectedPaths.isEmpty {
                    Button(L("零拷贝纳管所选（%ld）", ui.selectedPaths.count)) {
                        let chosen = controller.unmanagedCandidates.filter { ui.selectedPaths.contains($0.canonicalPath) }
                        ui.selectedPaths.removeAll()
                        Task { await controller.adoptCandidates(chosen) }
                    }
                    .buttonStyle(.prism(.primary, size: .small))
                } else if !controller.unmanagedCandidates.isEmpty {
                    Button(L("全部纳管")) {
                        Task { await controller.adoptCandidates(controller.unmanagedCandidates) }
                    }
                    .buttonStyle(.prism(.primary, size: .small))
                }
            }

            Text(L("自动只读探测 Hugging Face Cache、LM Studio、llama.cpp Cache 与自定义目录；纳管仅登记引用，绝不重复占用磁盘或改写外部目录。"))
                .font(PrismTypography.metadata)
                .foregroundStyle(PrismColors.textSecondary)

            if controller.unmanagedCandidates.isEmpty {
                SettingsBanner(
                    tone: .info,
                    symbol: "checkmark.circle",
                    title: L("未发现新的未纳管模型"),
                    detail: L("可点击右上角「自定义扫描目录」添加外置盘或已有权重文件夹。")
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(controller.unmanagedCandidates.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { SettingsCardDivider() }
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { ui.selectedPaths.contains(item.canonicalPath) },
                                set: { checked in
                                    if checked {
                                        ui.selectedPaths.insert(item.canonicalPath)
                                    } else {
                                        ui.selectedPaths.remove(item.canonicalPath)
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(item.displayName)
                                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    PrismBadgePill(text: item.backend.shortBadge, textColor: PrismContrastColor.purple(.light), bgTint: .purple)
                                    LocalModelDensityBadge(
                                        density: item.architectureDensity,
                                        activeParameterSize: item.activeParameterSize,
                                        expertCount: item.expertCount,
                                        activeExpertCount: item.activeExpertCount
                                    )
                                    PrismBadgePill(text: item.originDisplayName, textColor: PrismColors.statusInfoText, bgTint: .blue)
                                }
                                if !item.capabilities.isEmpty || !item.traits.isEmpty {
                                    LocalModelCapabilityStrip(
                                        capabilities: item.capabilities,
                                        traits: item.traits,
                                        style: .compactRow
                                    )
                                }
                                HStack(spacing: 8) {
                                    Text(PrismByteFormatter.format(item.sizeBytes))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(PrismColors.textSecondary)
                                    Text(verbatim: item.canonicalPath)
                                        .font(PrismTypography.monospaced(10.5))
                                        .foregroundStyle(PrismColors.textTertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            Spacer(minLength: 8)
                            Button(L("纳管")) {
                                Task { await controller.adoptCandidates([item]) }
                            }
                            .buttonStyle(.prism(.secondary, size: .small))

                            Button(L("忽略")) {
                                Task { await controller.ignoreCandidate(item) }
                            }
                            .buttonStyle(.prism(.quiet, size: .small))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 10).fill(PrismColors.fillSecondary))
            }
        }
    }

    private var spaceHealthSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("磁盘健康与重复权重检查"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                Spacer()
                if controller.isAnalyzingHealth {
                    ProgressView().controlSize(.mini)
                }
                Button(L("重新检查")) {
                    Task { await controller.refreshSpaceHealth() }
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(controller.isAnalyzingHealth)
            }

            if let report = controller.spaceHealth {
                // Duplicate GGUF groups
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L("重复 GGUF 权重（%ld 组 · 可省 %@）", report.duplicateGroups.count, PrismByteFormatter.format(report.totalReclaimableBytes)))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(PrismColors.textSecondary)
                        Spacer()
                        if !report.duplicateGroups.isEmpty {
                            Button(L("将重复副本移至废纸篓")) {
                                let dupes = report.duplicateGroups.flatMap(\.duplicatePaths)
                                Task { await controller.trashSpaceHealthPaths(dupes) }
                            }
                            .buttonStyle(.prism(.destructive, size: .small))
                        }
                    }

                    if report.duplicateGroups.isEmpty {
                        Text(L("未发现完全相同的重复 GGUF 文件。"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textTertiary)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(report.duplicateGroups.enumerated()), id: \.element.id) { idx, group in
                                if idx > 0 { SettingsCardDivider() }
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(String(group.sha256.prefix(12)) + "…")
                                            .font(PrismTypography.monospaced(11.5, weight: .semibold))
                                        PrismBadgePill(
                                            text: L("可省 %@", PrismByteFormatter.format(group.reclaimableBytes)),
                                            textColor: PrismColors.statusSafeText,
                                            bgTint: .green
                                        )
                                        Spacer()
                                    }
                                    Text(L("保留：%@", group.keepPath))
                                        .font(PrismTypography.monospaced(10.5))
                                        .foregroundStyle(PrismColors.textSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    ForEach(group.duplicatePaths, id: \.self) { p in
                                        Text(L("重复：%@", p))
                                            .font(PrismTypography.monospaced(10.5))
                                            .foregroundStyle(PrismColors.textTertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                .padding(12)
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 10).fill(PrismColors.fillSecondary))
                    }
                }

                // Partial download artifacts
                VStack(alignment: .leading, spacing: 8) {
                    let removable = report.partialArtifacts.filter { !$0.isActiveDownload }
                    HStack {
                        Text(L("残余分片（%ld 项 · 共 %@）", report.partialArtifacts.count, PrismByteFormatter.format(report.totalPartialBytes)))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(PrismColors.textSecondary)
                        Spacer()
                        if !removable.isEmpty {
                            Button(L("清理非活跃残余")) {
                                Task { await controller.trashSpaceHealthPaths(removable.map(\.path)) }
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }
                    }

                    if report.partialArtifacts.isEmpty {
                        Text(L("未发现 .part / .incomplete / .tmp 残余分片。"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textTertiary)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(report.partialArtifacts.enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 { SettingsCardDivider() }
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(URL(fileURLWithPath: item.path).lastPathComponent)
                                            .font(PrismTypography.monospaced(11.5, weight: .medium))
                                            .lineLimit(1)
                                        Text(verbatim: item.path)
                                            .font(PrismTypography.monospaced(10))
                                            .foregroundStyle(PrismColors.textTertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Text(PrismByteFormatter.format(item.sizeBytes))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(PrismColors.textSecondary)
                                    if item.isActiveDownload {
                                        PrismBadgePill(text: L("下载中"), textColor: PrismColors.statusInfoText, bgTint: .blue)
                                    } else {
                                        Button(L("移至废纸篓")) {
                                            Task { await controller.trashSpaceHealthPaths([item.path]) }
                                        }
                                        .buttonStyle(.prism(.secondary, size: .small))
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 10).fill(PrismColors.fillSecondary))
                    }
                }
            } else {
                PrismSkeletonList(rowCount: 3)
            }
        }
    }

    private var scanRootsSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("自定义扫描目录"))
                    .font(PrismTypography.sectionTitle)
                Spacer()
                Button(L("添加目录")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        let p = url.path
                        if !configStore.config.localModels.extraScanDirectories.contains(p) {
                            configStore.config.localModels.extraScanDirectories.append(p)
                            Task {
                                await controller.refreshAll()
                                await controller.refreshSpaceHealth()
                            }
                        }
                    }
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }

            if configStore.config.localModels.extraScanDirectories.isEmpty {
                Text(L("暂未添加额外扫描目录。"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .padding(.vertical, 20)
            } else {
                VStack(spacing: 6) {
                    ForEach(configStore.config.localModels.extraScanDirectories, id: \.self) { dir in
                        HStack {
                            Text(verbatim: dir)
                                .font(PrismTypography.monospaced(11.5))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button(L("移除")) {
                                configStore.config.localModels.extraScanDirectories.removeAll { $0 == dir }
                                Task { await controller.refreshAll() }
                            }
                            .buttonStyle(.prism(.quiet, size: .small))
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(PrismColors.fillSecondary))
                    }
                }
            }

            HStack {
                Spacer()
                Button(L("完成")) { ui.showScanRootsSheet = false }
                    .buttonStyle(.prism(.primary, size: .regular))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(PrismColors.surfaceBase)
    }
}
