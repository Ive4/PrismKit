// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AISessionInWindowSettingsUIState: ObservableObject {
    @Published var newExcludedPath: String = ""
    @Published var gatewayPortText: String = ""
    @Published var workerPortText: String = ""
    @Published var deployError: String? = nil
    @Published var workerPairError: String? = nil
}

struct AISessionInWindowSettingsView: View {
    @ObservedObject var controller: AISessionController
    @Binding var config: AISessionConfig
    @ObservedObject var memoryController: AIMemoryController
    @Binding var memoryConfig: AIMemoryConfig
    @Binding var selectedTab: AISessionInWindowSettingsTab
    let onBackToSessions: () -> Void
    let onOpenDevices: () -> Void
    let onOpenHostSettings: (SettingsItem.ID?) -> Void

    @StateObject private var ui = AISessionInWindowSettingsUIState()
    @FocusState private var focusedField: PortField?
    @Namespace private var tabNamespace

    private enum PortField: Hashable {
        case gateway
        case worker
    }

    private var sourceTools: [AISessionToolCatalog.Entry] {
        AISessionToolCatalog.entries.filter { $0.id != "custom" }
    }

    private var effectiveGatewayPort: Int {
        controller.gatewayBoundPort > 0 ? controller.gatewayBoundPort : config.gatewayPort
    }

    private var gatewayAddressText: String {
        "http://127.0.0.1:\(effectiveGatewayPort)"
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: PrismSpacing.medium) {
                pageHeader
                    .padding(.bottom, PrismSpacing.xxSmall)

                tabBar

                switch selectedTab {
                case .sources:
                    sourcesTabContent
                case .gateway:
                    gatewayTabContent
                case .network:
                    networkTabContent
                case .reading:
                    readingTabContent
                case .memory:
                    AIMemorySettingsSection(
                        controller: memoryController,
                        config: $memoryConfig
                    )
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, PrismSpacing.xLarge)
            .padding(.top, PrismSpacing.large)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity)
        }
        .background(PrismColors.surfaceBase)
        .onAppear {
            controller.refreshAvailableInterfaces()
            controller.refreshInstallStatus()
            ui.gatewayPortText = String(config.gatewayPort)
            ui.workerPortText = String(config.workerPort)
        }
        .onChange(of: config.gatewayPort) { _, newValue in
            if focusedField != .gateway {
                ui.gatewayPortText = String(newValue)
            }
        }
        .onChange(of: config.workerPort) { _, newValue in
            if focusedField != .worker {
                ui.workerPortText = String(newValue)
            }
        }
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue == .gateway && newValue != .gateway {
                commitGatewayPort(showToastOnChange: true)
            }
            if oldValue == .worker && newValue != .worker {
                commitWorkerPort(showToastOnChange: true)
            }
        }
        .onChange(of: selectedTab) { _, _ in
            commitPendingPortsIfNeeded()
        }
    }

    // MARK: - Header & 4-Tab Segmented Bar

    private var pageHeader: some View {
        HStack(alignment: .top, spacing: PrismSpacing.medium) {
            VStack(alignment: .leading, spacing: PrismSpacing.xxSmall) {
                Text(L("AI 会话设置"))
                    .font(PrismTypography.pageTitle)
                    .foregroundStyle(PrismColors.textPrimary)

                Text(L("独立维护采集范围、检索网关、跨机网络与阅读导出偏好；仅总开关与全局热键保留在 PrismKit 主设置"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)

            Spacer(minLength: PrismSpacing.small)

            Button(action: onBackToSessions) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text(L("返回会话"))
                }
            }
            .buttonStyle(.prism(.quiet, size: .regular))
        }
    }

    private var tabBar: some View {
        let trackShape = Capsule(style: .continuous)
        return HStack(spacing: 2) {
            ForEach(AISessionInWindowSettingsTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    withAnimation(PrismMotion.segment) {
                        selectedTab = tab
                    }
                } label: {
                    HoverReader { hovering in
                        Text(tab.title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected || hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .background {
                                if isSelected {
                                    trackShape
                                        .fill(PrismColors.surfaceRaised)
                                        .overlay(
                                            trackShape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                                .allowsHitTesting(false)
                                        )
                                        .matchedGeometryEffect(id: "aiSessionSettingsTab", in: tabNamespace)
                                }
                            }
                            .contentShape(trackShape)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(trackShape.fill(PrismColors.fillSecondary))
        .overlay(
            trackShape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("AI 会话设置分类"))
    }

    // MARK: - Tab 1: Sources & Privacy

    @ViewBuilder
    private var sourcesTabContent: some View {
        dedupAndPrivacyCard
        enabledToolsCard
        directoriesAndIndexCard
    }

    private var dedupAndPrivacyCard: some View {
        SettingsCard {
            cardHeaderRow {
                Text(L("去重与隐私保护"))
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
            } trailing: {
                EmptyView()
            }

            SettingsCardDivider()

            settingRow(
                title: L("编排器会话自动去重"),
                subtitle: L("自动合并 T3 Code / Alma 与底层 Codex / Claude 重复会话，保留更完整回合")
            ) {
                Toggle("", isOn: Binding(
                    get: { config.deduplicateOrchestrators },
                    set: { newValue in
                        config.deduplicateOrchestrators = newValue
                        controller.applyConfig(config)
                        controller.showToast(
                            newValue ? L("已开启编排器会话自动去重") : L("已关闭编排器会话自动去重"),
                            symbol: "square.stack.3d.down.right"
                        )
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
                .accessibilityLabel(L("编排器会话自动去重"))
            }

            SettingsCardDivider()

            settingRow(
                title: L("自动脱敏 API Key 与密钥"),
                subtitle: L("入库与同步前自动遮蔽 sk-、ghp_、AKIA、Bearer Token 与常见密码字段")
            ) {
                Toggle("", isOn: Binding(
                    get: { config.redactSecrets },
                    set: { newValue in
                        config.redactSecrets = newValue
                        controller.applyConfig(config)
                        controller.showToast(
                            newValue ? L("已开启 API Key 与密钥自动脱敏") : L("已关闭自动脱敏，请留意隐私风险"),
                            symbol: newValue ? "lock.shield.fill" : "exclamationmark.triangle.fill",
                            isError: !newValue
                        )
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
                .accessibilityLabel(L("自动脱敏 API Key 与密钥"))
            }
        }
    }

    private var enabledToolsCard: some View {
        let tools = sourceTools
        let toolIDSet = Set(tools.map(\.id))
        let enabledCount = config.enabledTools.filter { toolIDSet.contains($0) }.count

        return SettingsCard {
            cardHeaderRow {
                HStack(spacing: PrismSpacing.xSmall) {
                    Text(L("已启用的 AI 编程工具"))
                        .font(PrismTypography.headline)
                        .foregroundStyle(PrismColors.textPrimary)

                    PrismBadgePill(
                        text: "\(enabledCount) / \(tools.count)",
                        textColor: PrismColors.statusNeutralText,
                        bgTint: .secondary,
                        monospacedDigits: true
                    )
                }
            } trailing: {
                HStack(spacing: 6) {
                    Button(L("全选")) {
                        let allIDs = tools.map(\.id)
                        config.enabledTools = allIDs
                        controller.applyConfig(config)
                        controller.showToast(L("已启用全部 %ld 个 AI 编程工具", allIDs.count), symbol: "checkmark.circle")
                    }
                    .buttonStyle(.prism(.quiet, size: .small))

                    Button(L("仅已检测")) {
                        let detectedIDs = tools.compactMap { entry -> String? in
                            let isDetected = controller.toolStats.first { $0.tool == entry.id }?.detected == true
                            return isDetected ? entry.id : nil
                        }
                        config.enabledTools = detectedIDs
                        controller.applyConfig(config)
                        controller.showToast(L("已切换为仅启用本机检测到的 %ld 个工具", detectedIDs.count), symbol: "checkmark.circle")
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            }

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)],
                    spacing: 7
                ) {
                    ForEach(tools, id: \.id) { tool in
                        toolChip(tool)
                    }
                }

                Text(L("取消勾选后，该工具会话会立即从左侧工具栏与检索结果中隐藏。"))
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, 13)
        }
    }

    private func toolChip(_ tool: AISessionToolCatalog.Entry) -> some View {
        let stat = controller.toolStats.first { $0.tool == tool.id }
        let checked = config.enabledTools.contains(tool.id)
        let detected = stat?.detected == true
        let count = stat?.sessionCount ?? 0
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)

        return Button {
            if checked {
                config.enabledTools.removeAll { $0 == tool.id }
            } else if !config.enabledTools.contains(tool.id) {
                config.enabledTools.append(tool.id)
            }
            controller.applyConfig(config)
        } label: {
            HoverReader { hovering in
                let bg: Color = checked
                    ? PrismColors.fillSecondary
                    : (hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceBase)
                let border: Color = (checked || hovering) ? PrismColors.borderStrong : PrismColors.borderSubtle

                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(checked ? PrismColors.actionPrimary : PrismColors.surfaceCard)
                            .frame(width: 15, height: 15)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(checked ? PrismColors.actionPrimary : PrismColors.borderStrong, lineWidth: 1)
                            .frame(width: 15, height: 15)
                        if checked {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(PrismColors.onActionPrimary)
                        }
                    }

                    Text(tool.displayName)
                        .font(.system(size: 12.2, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    HStack(spacing: 5) {
                        if detected {
                            PrismBadgePill(
                                text: L("已检测"),
                                textColor: PrismColors.statusSafeText,
                                bgTint: .green
                            )
                        }
                        if count > 0 {
                            Text("\(count)")
                                .font(PrismTypography.monospaced(10.5))
                                .foregroundStyle(PrismColors.textTertiary)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(shape.fill(bg))
                .overlay(
                    shape.strokeBorder(border, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
                .contentShape(shape)
                .animation(PrismMotion.hover, value: hovering)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private var directoriesAndIndexCard: some View {
        SettingsCard {
            cardHeaderRow {
                Text(L("目录与本地索引"))
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
            } trailing: {
                EmptyView()
            }

            SettingsCardDivider()

            // Custom Session Directories
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("自定义会话目录"))
                            .font(PrismTypography.rowTitle)
                            .foregroundStyle(PrismColors.textPrimary)
                        Text(L("补充扫描 Aider 等自定义位置的对话日志"))
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Button(L("添加目录…")) {
                        pickDirectory { path in
                            let name = (path as NSString).lastPathComponent
                            let source = AISessionCustomSource(
                                id: UUID().uuidString,
                                name: name.isEmpty ? path : name,
                                directoryPath: path,
                                enabled: true
                            )
                            config.customSources.append(source)
                            controller.applyConfig(config)
                            controller.showToast(L("已添加自定义会话目录"), symbol: "folder.badge.plus")
                        }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }

                if config.customSources.isEmpty {
                    Text(L("尚未添加自定义目录"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textTertiary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(Array(config.customSources.enumerated()), id: \.element.id) { index, source in
                            customSourceRow(index: index, source: source)
                        }
                    }
                }
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, 13)

            SettingsCardDivider()

            // Excluded Path Prefixes
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("排除路径前缀"))
                        .font(PrismTypography.rowTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(L("命中前缀的项目目录不会入库或跨机同步"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                }

                HStack(spacing: 8) {
                    TextField(L("例如 /Users/name/private-repo"), text: $ui.newExcludedPath)
                        .textFieldStyle(.plain)
                        .font(PrismTypography.monospaced(11.5))
                        .foregroundStyle(PrismColors.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                .fill(PrismColors.surfaceBase)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                        )
                        .onSubmit {
                            addExcludedPrefix()
                        }

                    Button(L("添加")) {
                        addExcludedPrefix()
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .disabled(ui.newExcludedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button(L("浏览…")) {
                        pickDirectory { path in
                            guard !config.excludedPathPrefixes.contains(path) else {
                                controller.showToast(L("该路径已在排除列表中"), symbol: "exclamationmark.triangle.fill", isError: true)
                                return
                            }
                            config.excludedPathPrefixes.append(path)
                            controller.applyConfig(config)
                            controller.showToast(L("已添加排除路径前缀"), symbol: "nosign")
                        }
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }

                if !config.excludedPathPrefixes.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(config.excludedPathPrefixes, id: \.self) { prefix in
                            excludedPrefixRow(prefix)
                        }
                    }
                }
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, 13)

            SettingsCardDivider()

            // Local SQLite Index
            settingRow(
                title: L("本地 SQLite 索引"),
                subtitle: localIndexSummaryText,
                monospacedSubtitle: true
            ) {
                HStack(spacing: 8) {
                    Button(L("打开目录")) {
                        revealIndexDirectory()
                    }
                    .buttonStyle(.prism(.quiet, size: .small))

                    Button {
                        Task { await controller.rebuildLocalIndex() }
                    } label: {
                        HStack(spacing: 5) {
                            if controller.isRebuildingIndex {
                                ProgressView().controlSize(.mini)
                            }
                            Text(controller.isRebuildingIndex ? L("重建中…") : L("重建本地索引"))
                        }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .disabled(controller.isRebuildingIndex)
                }
            }
        }
    }

    private func customSourceRow(index: Int, source: AISessionCustomSource) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { config.customSources.indices.contains(index) ? config.customSources[index].enabled : false },
                set: { newValue in
                    guard config.customSources.indices.contains(index) else { return }
                    config.customSources[index].enabled = newValue
                    controller.applyConfig(config)
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(PrismColors.statusSafeText)
            .accessibilityLabel(L("启用 %@", source.name))

            VStack(alignment: .leading, spacing: 1) {
                Text(source.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(1)
                Text(verbatim: source.directoryPath)
                    .font(PrismTypography.monospaced(11))
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Button {
                config.customSources.removeAll { $0.id == source.id }
                controller.applyConfig(config)
                controller.showToast(L("已移除自定义目录"), symbol: "trash")
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("移除"))
            .accessibilityLabel(L("移除"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(shape.fill(PrismColors.surfaceBase))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private func excludedPrefixRow(_ prefix: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return HStack(spacing: 10) {
            Image(systemName: "nosign")
                .font(.system(size: 11))
                .foregroundStyle(PrismColors.textTertiary)
            Text(verbatim: prefix)
                .font(PrismTypography.monospaced(11))
                .foregroundStyle(PrismColors.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Button {
                config.excludedPathPrefixes.removeAll { $0 == prefix }
                controller.applyConfig(config)
                controller.showToast(L("已移除排除路径"), symbol: "trash")
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("移除"))
            .accessibilityLabel(L("移除"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(shape.fill(PrismColors.surfaceBase))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private var localIndexSummaryText: String {
        let path = (controller.databaseURL.path as NSString).abbreviatingWithTildeInPath
        let size = ByteCountFormatter.string(fromByteCount: max(0, controller.databaseFileSizeBytes), countStyle: .file)
        return "\(path) · \(size) · \(L("%ld 条", controller.totalSessionCount))"
    }

    // MARK: - Tab 2: Gateway & CLI

    @ViewBuilder
    private var gatewayTabContent: some View {
        gatewayCard
        cliAndSkillCard
    }

    private var gatewayCard: some View {
        let running = controller.gatewayRunning
        return SettingsCard {
            cardHeaderRow {
                Text(L("本地检索网关"))
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
            } trailing: {
                PrismBadgePill(
                    text: running ? L("运行中") : L("未启动"),
                    textColor: running ? PrismColors.statusSafeText : PrismColors.statusNeutralText,
                    bgTint: running ? .green : .secondary
                )
            }

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: PrismSpacing.medium) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("网关监听地址"))
                            .font(PrismTypography.rowTitle)
                            .foregroundStyle(PrismColors.textPrimary)
                        Text(verbatim: "\(gatewayAddressText) · \(L("仅监听回环地址，供本地 CLI 与 Agent 零开销检索"))")
                            .font(PrismTypography.monospaced(11))
                            .foregroundStyle(PrismColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 8) {
                        Button(L("复制地址")) {
                            copyString(gatewayAddressText, toast: L("已复制网关地址"))
                        }
                        .buttonStyle(.prism(.secondary, size: .small))

                        Button(running ? L("停止网关") : L("启动网关")) {
                            controller.setGatewayManuallyRunning(!running)
                        }
                        .buttonStyle(.prism(running ? .secondary : .primary, size: .small))
                    }
                }

                if let gwErr = controller.gatewayError, !gwErr.isEmpty {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("本地检索网关异常"),
                        detail: gwErr
                    )
                }
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, 13)

            SettingsCardDivider()

            settingRow(
                title: L("随 PrismKit 自动启动本地网关"),
                subtitle: L("开启后 CLI 与 AI Skill 可直接通过本地 HTTP 检索会话")
            ) {
                Toggle("", isOn: Binding(
                    get: { config.gatewayAutoStart },
                    set: { newValue in
                        config.gatewayAutoStart = newValue
                        controller.applyConfig(config)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
                .accessibilityLabel(L("随 PrismKit 自动启动本地网关"))
            }

            SettingsCardDivider()

            settingRow(
                title: L("网关监听端口"),
                subtitle: L("默认 %ld，合法范围 1024–65535", AISessionConfig.defaultGatewayPort)
            ) {
                portInputField(
                    text: $ui.gatewayPortText,
                    placeholder: String(AISessionConfig.defaultGatewayPort),
                    field: .gateway,
                    onSubmit: { commitGatewayPort(showToastOnChange: true) }
                )
            }
        }
    }

    private var cliAndSkillCard: some View {
        let handoffArg = config.handoffDefaultTurns == 0 ? 5 : config.handoffDefaultTurns
        let commands = [
            "prism-sessions digest --days 7",
            "prism-sessions search \"SwiftUI\" --json",
            "prism-sessions outline <global_id>",
            "prism-sessions handoff <global_id> --last-turns \(handoffArg)",
        ]

        return SettingsCard {
            cardHeaderRow {
                Text(L("CLI 与 Agent Skill 部署"))
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
            } trailing: {
                Button(L("一键部署 / 重新部署")) {
                    do {
                        try controller.installCLIAndSkill()
                        ui.deployError = nil
                    } catch {
                        ui.deployError = error.localizedDescription
                    }
                }
                .buttonStyle(.prism(.primary, size: .small))
            }

            if let error = ui.deployError, !error.isEmpty {
                SettingsCardDivider()
                SettingsBanner(
                    tone: .warning,
                    symbol: "exclamationmark.triangle.fill",
                    title: L("部署失败"),
                    detail: error,
                    secondaryTitle: L("关闭"),
                    secondaryAction: { ui.deployError = nil }
                )
                .padding(.horizontal, PrismSpacing.medium)
                .padding(.vertical, 10)
            }

            SettingsCardDivider()

            settingRow(
                title: L("prism-sessions CLI"),
                subtitle: "~/.local/bin/prism-sessions",
                monospacedSubtitle: true
            ) {
                PrismBadgePill(
                    text: controller.cliInstalled ? L("已安装") : L("未安装"),
                    textColor: controller.cliInstalled ? PrismColors.statusSafeText : PrismColors.statusCheckText,
                    bgTint: controller.cliInstalled ? .green : .orange
                )
            }

            SettingsCardDivider()

            settingRow(
                title: L("ai-session-digest Skill"),
                subtitle: "~/.gemini/config/skills/ai-session-digest/SKILL.md",
                monospacedSubtitle: true
            ) {
                PrismBadgePill(
                    text: controller.skillInstalled ? L("已安装") : L("未安装"),
                    textColor: controller.skillInstalled ? PrismColors.statusSafeText : PrismColors.statusCheckText,
                    bgTint: controller.skillInstalled ? .green : .orange
                )
            }

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 8) {
                Text(L("三层渐进式检索命令示例"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PrismColors.textSecondary)

                VStack(spacing: 6) {
                    ForEach(commands, id: \.self) { command in
                        commandCopyRow(command)
                    }
                }
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, 13)
        }
    }

    private func commandCopyRow(_ command: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return HStack(spacing: 10) {
            Text(verbatim: command)
                .font(PrismTypography.monospaced(11.5))
                .foregroundStyle(PrismColors.textPrimary)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Button {
                copyString(command, toast: L("已复制：%@", command))
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("复制命令"))
            .accessibilityLabel(L("复制命令"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(shape.fill(PrismColors.surfaceBase))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    // MARK: - Tab 3: Sync & Network

    @ViewBuilder
    private var networkTabContent: some View {
        nodeRoleCard
        syncPolicyCard
        bindInterfaceCard
    }

    private var nodeRoleCard: some View {
        let isWorker = config.roleMode == .workerNode
        return SettingsCard {
            cardHeaderRow {
                Text(L("本机节点角色"))
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
            } trailing: {
                EmptyView()
            }

            SettingsCardDivider()

            HStack(spacing: 10) {
                roleRadioCard(
                    role: .masterHub,
                    title: L("主控中心（Master Hub）"),
                    subtitle: L("汇聚本机与其他已配对节点的会话，提供本地 FTS5 检索与 Skill 网关")
                )
                roleRadioCard(
                    role: .workerNode,
                    title: L("工作节点（Worker Node）"),
                    subtitle: L("作为受控端点向主控 Mac 提供 Ed25519 加密只读会话同步")
                )
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, 13)

            if isWorker {
                SettingsCardDivider()

                settingRow(
                    title: L("子节点监听端口"),
                    subtitle: L("默认 %ld，供主控 Mac 配对与拉取增量会话", AISessionConfig.defaultWorkerPort)
                ) {
                    portInputField(
                        text: $ui.workerPortText,
                        placeholder: String(AISessionConfig.defaultWorkerPort),
                        field: .worker,
                        onSubmit: { commitWorkerPort(showToastOnChange: true) }
                    )
                }

                SettingsCardDivider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("一次性配对票据"))
                                .font(PrismTypography.rowTitle)
                                .foregroundStyle(PrismColors.textPrimary)
                            Text(L("生成 5 分钟有效的 6 位配对码与 Ed25519 配对链接"))
                                .font(PrismTypography.metadata)
                                .foregroundStyle(PrismColors.textSecondary)
                        }
                        Spacer(minLength: 8)
                        Button(controller.activeWorkerPairCode == nil ? L("生成 5 分钟配对码") : L("重新生成")) {
                            commitWorkerPort(showToastOnChange: false)
                            do {
                                try controller.generateWorkerPairingTicket()
                                ui.workerPairError = nil
                            } catch {
                                ui.workerPairError = error.localizedDescription
                            }
                        }
                        .buttonStyle(.prism(.primary, size: .small))
                    }

                    if let pairError = ui.workerPairError, !pairError.isEmpty {
                        SettingsBanner(
                            tone: .warning,
                            symbol: "exclamationmark.triangle.fill",
                            title: L("生成配对码失败"),
                            detail: pairError,
                            secondaryTitle: L("关闭"),
                            secondaryAction: { ui.workerPairError = nil }
                        )
                    }

                    if let code = controller.activeWorkerPairCode, let uri = controller.activeWorkerPairURI {
                        pairCodeBox(code: code, uri: uri)
                    }
                }
                .padding(.horizontal, PrismSpacing.medium)
                .padding(.vertical, 13)
            }
        }
    }

    private func roleRadioCard(role: AISessionRoleMode, title: String, subtitle: String) -> some View {
        let selected = config.roleMode == role
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            guard config.roleMode != role else { return }
            config.roleMode = role
            ui.workerPairError = nil
            controller.applyConfig(config)
            controller.showToast(
                role == .workerNode ? L("已切换为工作节点模式") : L("已切换为主控中心模式"),
                symbol: "network"
            )
        } label: {
            HoverReader { hovering in
                let bg: Color = selected
                    ? PrismColors.fillSecondary
                    : (hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceBase)
                let border: Color = selected
                    ? PrismColors.actionPrimary
                    : (hovering ? PrismColors.borderStrong : PrismColors.borderSubtle)

                HStack(alignment: .top, spacing: 10) {
                    radioIndicator(selected: selected)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.system(size: 12.8, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 11.2))
                            .foregroundStyle(PrismColors.textSecondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(shape.fill(bg))
                .overlay(
                    shape.strokeBorder(border, lineWidth: selected ? 1 : 0.5)
                        .allowsHitTesting(false)
                )
                .contentShape(shape)
                .animation(PrismMotion.hover, value: hovering)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func pairCodeBox(code: String, uri: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(L("配对码"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textSecondary)

                Text(verbatim: code)
                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                    .tracking(3)
                    .foregroundStyle(PrismColors.textPrimary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(PrismColors.fillSecondary)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    )

                PrismBadgePill(
                    text: L("5 分钟有效"),
                    textColor: PrismColors.statusSafeText,
                    bgTint: .green
                )

                Spacer(minLength: 4)

                Button(L("复制配对 URI")) {
                    copyString(uri, toast: L("已复制配对 URI"))
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }

            Text(verbatim: uri)
                .font(PrismTypography.monospaced(11))
                .foregroundStyle(PrismColors.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(shape.fill(PrismColors.surfaceBase))
        .overlay(
            shape.strokeBorder(PrismColors.borderStrong, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
    }

    private var syncPolicyCard: some View {
        SettingsCard {
            cardHeaderRow {
                Text(L("同步策略与关联设备"))
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
            } trailing: {
                EmptyView()
            }

            SettingsCardDivider()

            settingRow(
                title: L("多节点同步策略"),
                subtitle: config.syncMode == .incrementalMirror
                    ? L("增量镜像：远端离线时仍可检索本地缓存")
                    : L("实时查询：按需向在线节点拉取摘要")
            ) {
                Picker(L("多节点同步策略"), selection: Binding(
                    get: { config.syncMode },
                    set: { newValue in
                        config.syncMode = newValue
                        controller.applyConfig(config)
                        controller.showToast(
                            newValue == .incrementalMirror ? L("已切换为增量镜像策略") : L("已切换为仅实时查询"),
                            symbol: "arrow.triangle.2.circlepath"
                        )
                    }
                )) {
                    Text(L("增量镜像（推荐）")).tag(AISessionSyncMode.incrementalMirror)
                    Text(L("仅实时查询")).tag(AISessionSyncMode.liveQueryOnly)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .accessibilityLabel(L("多节点同步策略"))
            }

            SettingsCardDivider()

            settingRow(
                title: L("自动同步间隔"),
                subtitle: L("控制后台定时拉取远端增量会话的频率")
            ) {
                Picker(L("自动同步间隔"), selection: Binding(
                    get: { config.autoSyncIntervalMinutes },
                    set: { newValue in
                        config.autoSyncIntervalMinutes = newValue
                        controller.applyConfig(config)
                        controller.showToast(L("自动同步间隔：%@", syncIntervalLabel(newValue)), symbol: "clock.arrow.circlepath")
                    }
                )) {
                    Text(L("每 5 分钟")).tag(5)
                    Text(L("每 15 分钟")).tag(15)
                    Text(L("每 30 分钟")).tag(30)
                    Text(L("每 60 分钟")).tag(60)
                    Text(L("仅手动")).tag(0)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .accessibilityLabel(L("自动同步间隔"))
            }

            SettingsCardDivider()

            settingRow(
                title: L("已关联远程设备"),
                subtitle: L("当前已关联 %ld 台设备；配对、服务发现与启停请前往「设备管理」", config.pairedNodes.count)
            ) {
                Button(action: onOpenDevices) {
                    HStack(spacing: 3) {
                        Text(L("管理设备"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }
        }
    }

    private func syncIntervalLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: return L("仅手动")
        default: return L("每 %ld 分钟", minutes)
        }
    }

    private var bindInterfaceCard: some View {
        let trimmedBound = config.bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        let ifaces = controller.availableInterfaces
        let selectedInfo = trimmedBound.isEmpty
            ? nil
            : ifaces.first(where: { $0.name.caseInsensitiveCompare(trimmedBound) == .orderedSame })
        let foundConfigured = trimmedBound.isEmpty || selectedInfo != nil
        let warningDetail: String? = {
            if config.roleMode == .workerNode, let err = controller.workerServerError, !trimmedBound.isEmpty {
                return err
            }
            if let info = selectedInfo {
                if !info.isUp {
                    return AISessionInterfaceBindError.interfaceDown(info.name).errorDescription
                }
                if info.isLinkLocal {
                    return AISessionInterfaceBindError.linkLocalOnly(info.name, info.ipv4).errorDescription
                }
            } else if !trimmedBound.isEmpty {
                return AISessionInterfaceBindError.notFound(trimmedBound).errorDescription
            }
            return nil
        }()

        return SettingsCard {
            cardHeaderRow {
                HStack(alignment: .center, spacing: PrismSpacing.xSmall) {
                    Image(systemName: "network")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(warningDetail != nil ? PrismColors.statusCheckText : PrismColors.textSecondary)
                    Text(L("绑定网卡"))
                        .font(PrismTypography.headline)
                        .foregroundStyle(PrismColors.textPrimary)
                }
            } trailing: {
                Button {
                    controller.refreshAvailableInterfacesAndRebindIfNeeded()
                    controller.showToast(L("已刷新本机网卡列表"), symbol: "arrow.clockwise")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L("刷新网卡"))
                    }
                }
                .buttonStyle(.prism(.quiet, size: .small))
                .accessibilityLabel(L("刷新网卡列表"))
            }

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 10) {
                Text(L("指定监听、配对与服务发现使用的网卡（支持多张 Tailscale / 局域网网卡间手动选择）"))
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    bindInterfaceOptionRow(
                        selected: trimmedBound.isEmpty,
                        title: L("自动（全部网卡）"),
                        badgeText: "0.0.0.0",
                        badgeTextColor: PrismColors.statusNeutralText,
                        badgeBgTint: .secondary,
                        badgeMonospaced: true,
                        rightText: L("优先 Tailscale"),
                        rightMonospaced: false
                    ) {
                        controller.selectBindInterface("")
                        if config.bindInterface != "" {
                            config.bindInterface = ""
                            controller.applyConfig(config)
                        }
                    }

                    ForEach(ifaces) { iface in
                        let badge = interfaceBadge(for: iface)
                        bindInterfaceOptionRow(
                            selected: !trimmedBound.isEmpty && trimmedBound.caseInsensitiveCompare(iface.name) == .orderedSame,
                            title: iface.titleLabel,
                            badgeText: badge.text,
                            badgeTextColor: badge.textColor,
                            badgeBgTint: badge.bgTint,
                            badgeMonospaced: false,
                            rightText: iface.ipv4,
                            rightMonospaced: true
                        ) {
                            controller.selectBindInterface(iface.name)
                            if config.bindInterface != iface.name {
                                config.bindInterface = iface.name
                                controller.applyConfig(config)
                            }
                        }
                    }

                    if !foundConfigured {
                        bindInterfaceOptionRow(
                            selected: true,
                            title: trimmedBound,
                            badgeText: L("当前离线"),
                            badgeTextColor: PrismColors.statusCheckText,
                            badgeBgTint: .orange,
                            badgeMonospaced: false,
                            rightText: L("未检测到"),
                            rightMonospaced: false
                        ) {
                            controller.selectBindInterface(trimmedBound)
                        }
                    }
                }

                if let warningDetail {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("当前绑定网卡未就绪"),
                        detail: warningDetail
                    )
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, 12)
        }
    }

    private func interfaceBadge(for iface: AISessionNetworkInterface) -> (text: String, textColor: Color, bgTint: Color) {
        if iface.isTailscale && (!iface.isUp || iface.isLinkLocal) {
            return (L("Tailscale · 未连接"), PrismColors.statusCheckText, .orange)
        }
        if iface.isTailscale {
            return ("Tailscale", PrismColors.statusSafeText, .green)
        }
        if !iface.isUp {
            return (L("当前离线"), PrismColors.statusCheckText, .orange)
        }
        if iface.kind == .lan {
            return (L("局域网"), PrismColors.statusInfoText, .blue)
        }
        if iface.kind == .vpn {
            return ("VPN", PrismColors.statusNeutralText, .secondary)
        }
        return (L("其他"), PrismColors.statusNeutralText, .secondary)
    }

    private func bindInterfaceOptionRow(
        selected: Bool,
        title: String,
        badgeText: String,
        badgeTextColor: Color,
        badgeBgTint: Color,
        badgeMonospaced: Bool,
        rightText: String,
        rightMonospaced: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button(action: action) {
            HoverReader { hovering in
                let bg: Color = selected
                    ? PrismColors.fillSecondary
                    : (hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceBase)
                let border: Color = selected ? PrismColors.borderStrong : PrismColors.borderSubtle
                HStack(spacing: 0) {
                    radioIndicator(selected: selected)
                        .padding(.trailing, 10)

                    Text(title)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)

                    if !badgeText.isEmpty {
                        if badgeMonospaced {
                            Text(verbatim: badgeText)
                                .font(PrismTypography.monospaced(10.5, weight: .medium))
                                .foregroundStyle(badgeTextColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                        .fill(PrismColors.statusNeutralFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                )
                                .padding(.leading, 8)
                        } else {
                            PrismBadgePill(
                                text: badgeText,
                                textColor: badgeTextColor,
                                bgTint: badgeBgTint
                            )
                            .padding(.leading, 8)
                        }
                    }

                    Spacer(minLength: 10)

                    if !rightText.isEmpty {
                        Text(verbatim: rightText)
                            .font(rightMonospaced ? PrismTypography.monospaced(11) : .system(size: 11))
                            .foregroundStyle(selected && rightMonospaced ? PrismColors.textPrimary : PrismColors.textTertiary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: 40)
                .background(shape.fill(bg))
                .overlay(
                    shape.strokeBorder(border, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
                .contentShape(shape)
                .animation(PrismMotion.hover, value: hovering)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Tab 4: Reading & Export

    @ViewBuilder
    private var readingTabContent: some View {
        readingExperienceCard
        exportAndHandoffCard
        systemIntegrationCard
    }

    private var readingExperienceCard: some View {
        SettingsCard {
            cardHeaderRow {
                Text(L("会话阅读体验"))
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
            } trailing: {
                EmptyView()
            }

            SettingsCardDivider()

            settingRow(
                title: L("默认对话渲染格式"),
                subtitle: L("切换后实时同步「会话」详情区，仍可在详情栏临时切换")
            ) {
                inlineSegmentedToggle(
                    isFirstSelected: config.defaultRenderMarkdown,
                    firstTitle: L("Markdown 渲染"),
                    secondTitle: L("纯文本原文")
                ) { renderMarkdown in
                    config.defaultRenderMarkdown = renderMarkdown
                    controller.applyConfig(config)
                    controller.showToast(
                        renderMarkdown ? L("默认渲染：Markdown") : L("默认渲染：纯文本原文"),
                        symbol: "doc.richtext"
                    )
                }
            }

            SettingsCardDivider()

            settingRow(
                title: L("工具调用摘要默认状态"),
                subtitle: L("进入会话时工具调用列表是默认折叠还是直接展开")
            ) {
                inlineSegmentedToggle(
                    isFirstSelected: !config.defaultExpandToolSummary,
                    firstTitle: L("默认折叠"),
                    secondTitle: L("默认展开")
                ) { collapse in
                    let expand = !collapse
                    config.defaultExpandToolSummary = expand
                    controller.applyConfig(config)
                    controller.showToast(
                        expand ? L("工具摘要将默认展开") : L("工具摘要将默认折叠"),
                        symbol: "wrench.and.screwdriver"
                    )
                }
            }
        }
    }

    private var exportAndHandoffCard: some View {
        SettingsCard {
            cardHeaderRow {
                Text(L("导出与跨机接力"))
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
            } trailing: {
                EmptyView()
            }

            SettingsCardDivider()

            settingRow(
                title: L("跨机接力 Prompt 默认轮次"),
                subtitle: L("同步更新「会话」详情按钮文案与默认截取轮数")
            ) {
                Picker(L("跨机接力 Prompt 默认轮次"), selection: Binding(
                    get: { config.handoffDefaultTurns },
                    set: { newValue in
                        config.handoffDefaultTurns = max(0, newValue)
                        controller.applyConfig(config)
                        let summary = newValue == 0 ? L("全部回合") : L("最近 %ld 轮", newValue)
                        controller.showToast(L("接力 Prompt 默认截取：%@", summary), symbol: "arrow.uturn.right.square")
                    }
                )) {
                    Text(L("最近 3 轮")).tag(3)
                    Text(L("最近 5 轮（默认）")).tag(5)
                    Text(L("最近 10 轮")).tag(10)
                    Text(L("全部回合")).tag(0)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .accessibilityLabel(L("跨机接力 Prompt 默认轮次"))
            }

            SettingsCardDivider()

            settingRow(
                title: L("导出 Markdown 包含元数据头"),
                subtitle: L("在顶部附加工具、项目路径、分支、设备名与更新时间")
            ) {
                Toggle("", isOn: Binding(
                    get: { config.exportIncludeMetadataHeader },
                    set: { newValue in
                        config.exportIncludeMetadataHeader = newValue
                        controller.applyConfig(config)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
                .accessibilityLabel(L("导出 Markdown 包含元数据头"))
            }

            SettingsCardDivider()

            settingRow(
                title: L("导出 Markdown 包含工具调用摘要"),
                subtitle: L("在每轮对话末尾附带该轮执行过的工具调用清单")
            ) {
                Toggle("", isOn: Binding(
                    get: { config.exportIncludeToolSummary },
                    set: { newValue in
                        config.exportIncludeToolSummary = newValue
                        controller.applyConfig(config)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
                .accessibilityLabel(L("导出 Markdown 包含工具调用摘要"))
            }
        }
    }

    private var systemIntegrationCard: some View {
        let shortcutLabel = config.openShortcut?.title ?? L("未设置")
        return SettingsCard {
            cardHeaderRow {
                Text(L("系统级集成"))
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
            } trailing: {
                EmptyView()
            }

            SettingsCardDivider()

            settingRow(
                title: L("总开关与全局快捷键由 PrismKit 统一托管"),
                subtitle: L("当前快捷键 %@ · 避免与截图、翻译、下载等全局热键冲突", shortcutLabel)
            ) {
                Button {
                    onOpenHostSettings(.aiSessionsShortcut)
                } label: {
                    HStack(spacing: 3) {
                        Text(L("前往 PrismKit 设置"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .buttonStyle(.prism(.secondary, size: .small))
            }
        }
    }

    // MARK: - Shared Components

    private func cardHeaderRow<Leading: View, Trailing: View>(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: PrismSpacing.small) {
            leading()
            Spacer(minLength: PrismSpacing.small)
            trailing()
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, PrismSpacing.small)
    }

    private func settingRow<Control: View>(
        title: String,
        subtitle: String,
        monospacedSubtitle: Bool = false,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: PrismSpacing.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PrismTypography.rowTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                Text(subtitle)
                    .font(monospacedSubtitle ? PrismTypography.monospaced(11) : PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(monospacedSubtitle ? 1 : nil)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: !monospacedSubtitle)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            control()
                .fixedSize()
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, 13)
    }

    private func portInputField(
        text: Binding<String>,
        placeholder: String,
        field: PortField,
        onSubmit: @escaping () -> Void
    ) -> some View {
        TextField(placeholder, text: Binding(
            get: { text.wrappedValue },
            set: { raw in
                text.wrappedValue = raw.filter(\.isNumber)
            }
        ))
        .textFieldStyle(.plain)
        .font(PrismTypography.monospaced(12))
        .foregroundStyle(PrismColors.textPrimary)
        .multilineTextAlignment(.trailing)
        .focused($focusedField, equals: field)
        .padding(.horizontal, 10)
        .frame(width: 90, height: 30)
        .background(
            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                .fill(PrismColors.surfaceBase)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                .strokeBorder(
                    focusedField == field ? PrismColors.actionPrimary : PrismColors.borderStrong,
                    lineWidth: 1
                )
        )
        .onSubmit(onSubmit)
    }

    private func inlineSegmentedToggle(
        isFirstSelected: Bool,
        firstTitle: String,
        secondTitle: String,
        onSelectFirst: @escaping (Bool) -> Void
    ) -> some View {
        let shape = Capsule(style: .continuous)
        return HStack(spacing: 2) {
            inlineSegButton(title: firstTitle, active: isFirstSelected) {
                if !isFirstSelected { onSelectFirst(true) }
            }
            inlineSegButton(title: secondTitle, active: !isFirstSelected) {
                if isFirstSelected { onSelectFirst(false) }
            }
        }
        .padding(2)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private func inlineSegButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        let shape = Capsule(style: .continuous)
        return Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? PrismColors.textPrimary : PrismColors.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 11)
                .padding(.vertical, 4)
                .background {
                    if active {
                        shape
                            .fill(PrismColors.surfaceRaised)
                            .overlay(
                                shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                    .allowsHitTesting(false)
                            )
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func radioIndicator(selected: Bool) -> some View {
        ZStack {
            if selected {
                Circle()
                    .fill(PrismColors.actionPrimary)
                    .frame(width: 16, height: 16)
                Circle()
                    .fill(PrismColors.onActionPrimary)
                    .frame(width: 6, height: 6)
            } else {
                Circle()
                    .fill(PrismColors.surfaceCard)
                    .frame(width: 16, height: 16)
                Circle()
                    .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                    .frame(width: 16, height: 16)
            }
        }
    }

    // MARK: - Actions & Helpers

    private func commitGatewayPort(showToastOnChange: Bool) {
        let parsed = Int(ui.gatewayPortText.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? AISessionConfig.defaultGatewayPort
        let clamped = min(max(parsed, 1024), 65535)
        ui.gatewayPortText = String(clamped)
        guard config.gatewayPort != clamped else { return }
        config.gatewayPort = clamped
        controller.applyConfig(config)
        if showToastOnChange {
            controller.showToast(L("网关端口已更新为 %ld", clamped), symbol: "number")
        }
    }

    private func commitWorkerPort(showToastOnChange: Bool) {
        let parsed = Int(ui.workerPortText.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? AISessionConfig.defaultWorkerPort
        let clamped = min(max(parsed, 1024), 65535)
        ui.workerPortText = String(clamped)
        guard config.workerPort != clamped else { return }
        config.workerPort = clamped
        controller.applyConfig(config)
        if showToastOnChange {
            controller.showToast(L("子节点监听端口已更新为 %ld", clamped), symbol: "number")
        }
    }

    private func commitPendingPortsIfNeeded() {
        if ui.gatewayPortText != String(config.gatewayPort) {
            commitGatewayPort(showToastOnChange: false)
        }
        if ui.workerPortText != String(config.workerPort) {
            commitWorkerPort(showToastOnChange: false)
        }
    }

    private func addExcludedPrefix() {
        let trimmed = ui.newExcludedPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !config.excludedPathPrefixes.contains(trimmed) {
            config.excludedPathPrefixes.append(trimmed)
            controller.applyConfig(config)
            controller.showToast(L("已添加排除路径前缀"), symbol: "nosign")
        }
        ui.newExcludedPath = ""
    }

    private func revealIndexDirectory() {
        let url = controller.databaseURL
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let dir = url.deletingLastPathComponent()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(dir)
        }
    }

    private func copyString(_ value: String, toast: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        controller.showToast(toast, symbol: "doc.on.doc")
    }

    private func pickDirectory(onPick: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            onPick(url.path)
        }
    }
}
