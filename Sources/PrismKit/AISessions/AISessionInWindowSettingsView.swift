// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AISessionInWindowSettingsUIState: ObservableObject {
    @Published var newExcludedPath: String = ""
    @Published var gatewayPortText: String = ""
    @Published var workerPortText: String = ""
    @Published var localSkillPathDraft: String = ""
}

struct AISessionInWindowSettingsView: View {
    @ObservedObject var controller: AISessionController
    @Binding var config: AISessionConfig
    @ObservedObject var memoryController: AIMemoryController
    @Binding var memoryConfig: AIMemoryConfig
    @Binding var selectedSection: AIHubSettingsSection
    let onOpenHostSettings: (SettingsItem.ID?) -> Void

    @StateObject private var ui = AISessionInWindowSettingsUIState()
    @FocusState private var focusedField: PortField?

    private enum PortField: Hashable {
        case gateway
        case worker
    }

    private var sourceTools: [AISessionToolCatalog.Entry] {
        AISessionToolCatalog.entries.filter { $0.id != "custom" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AIHubPageHeader(
                title: L("设置"),
                subtitle: L("AI 记忆 · 会话、知识与设备共用一套设置")
            )

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            HStack(alignment: .top, spacing: 0) {
                subNavRail
                    .frame(width: 190)

                Rectangle().fill(PrismColors.borderSubtle).frame(width: 0.5)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(selectedSection.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)

                        sectionBody
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 18)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(PrismColors.surfaceBase)
        .onAppear {
            controller.refreshAvailableInterfaces()
            memoryController.refreshRunnerCatalog(force: false)
            ui.gatewayPortText = String(config.gatewayPort)
            ui.workerPortText = String(config.workerPort)
        }
        .onChange(of: config.gatewayPort) { _, newValue in
            if focusedField != .gateway { ui.gatewayPortText = String(newValue) }
        }
        .onChange(of: config.workerPort) { _, newValue in
            if focusedField != .worker { ui.workerPortText = String(newValue) }
        }
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue == .gateway && newValue != .gateway { commitGatewayPort() }
            if oldValue == .worker && newValue != .worker { commitWorkerPort() }
        }
    }

    // MARK: - Sub-Nav Rail

    private var subNavRail: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(AIHubSettingsSection.allCases) { section in
                let isSelected = selectedSection == section
                Button {
                    selectedSection = section
                } label: {
                    HoverReader { hovering in
                        HStack(spacing: 9) {
                            Image(systemName: section.symbol)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)
                                .frame(width: 17)
                            Text(section.title)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? PrismColors.textPrimary : PrismColors.textSecondary)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                .fill(isSelected ? PrismColors.fillSecondary : (hovering ? PrismColors.surfaceCardHover : Color.clear))
                        )
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
            }

            Spacer()

            VStack(alignment: .leading, spacing: 6) {
                AIHubCardLinkButton(title: L("打开数据目录")) {
                    let dir = controller.databaseURL.deletingLastPathComponent()
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dir)
                }
                AIHubCardLinkButton(title: L("重启核心服务")) {
                    controller.applyConfig(config)
                    memoryController.applyConfig(memoryConfig)
                    controller.showToast(L("核心服务已重启"), symbol: "arrow.clockwise")
                }
            }
            .padding(10)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .background(PrismColors.surfaceBase)
    }

    // MARK: - Section Content

    @ViewBuilder
    private var sectionBody: some View {
        switch selectedSection {
        case .general:
            generalSection
        case .sources:
            sourcesSection
        case .sync:
            syncSection
        case .memory:
            memorySection
        case .runner:
            runnerSection
        case .reading:
            readingSection
        }
    }

    // MARK: 1. General

    private var generalSection: some View {
        let shortcutLabel = config.openShortcut?.title ?? L("未设置")
        return AIHubCard {
            AIHubSettingRow(
                title: L("启用 AI 记忆"),
                subtitle: L("关闭后停止扫描、同步与网关，已有索引保留")
            ) {
                Toggle("", isOn: Binding(
                    get: { config.enabled },
                    set: { newVal in
                        config.enabled = newVal
                        controller.applyConfig(config)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
            }

            rowDivider()

            AIHubSettingRow(
                title: L("全局快捷键"),
                subtitle: L("在任意应用中打开 AI 记忆 · 当前 %@", shortcutLabel)
            ) {
                Button(L("在 PrismKit 设置中修改 ›")) {
                    onOpenHostSettings(.aiSessionsShortcut)
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }

            rowDivider()

            AIHubSettingRow(
                title: L("打开时显示"),
                subtitle: L("决定每次打开 AI 记忆窗口的默认落地页")
            ) {
                Picker("", selection: Binding(
                    get: { memoryConfig.defaultLandingTab },
                    set: { newVal in
                        memoryConfig.defaultLandingTab = newVal
                        memoryController.applyConfig(memoryConfig)
                    }
                )) {
                    ForEach(AIHubLandingTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
            }

            rowDivider()

            AIHubSettingRow(
                title: L("菜单栏显示待处理数"),
                subtitle: L("收件箱待处理与待提交整理会以数字提示")
            ) {
                Toggle("", isOn: Binding(
                    get: { memoryConfig.showMenuBarBadge },
                    set: { newVal in
                        memoryConfig.showMenuBarBadge = newVal
                        memoryController.applyConfig(memoryConfig)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
            }
        }
    }

    // MARK: 2. Sources & Privacy

    @ViewBuilder
    private var sourcesSection: some View {
        AIHubCard {
            AIHubCardHeader(title: L("采集的 AI 工具"), subtitle: L("只读扫描，不修改任何工具的数据")) {
                HStack(spacing: 6) {
                    Button(L("全选")) {
                        config.enabledTools = sourceTools.map(\.id)
                        controller.applyConfig(config)
                    }
                    .buttonStyle(.prism(.quiet, size: .small))

                    Button(L("仅已检测")) {
                        let detected = sourceTools.compactMap { entry -> String? in
                            controller.toolStats.first { $0.tool == entry.id }?.detected == true ? entry.id : nil
                        }
                        config.enabledTools = detected
                        controller.applyConfig(config)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 200), spacing: 1)],
                spacing: 1
            ) {
                ForEach(sourceTools, id: \.id) { tool in
                    let stat = controller.toolStats.first { $0.tool == tool.id }
                    let enabled = config.enabledTools.contains(tool.id)
                    let count = stat?.sessionCount ?? 0
                    HStack(spacing: 10) {
                        AIHubToolMark(tool: tool.id)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(tool.displayName)
                                .font(.system(size: 12.5))
                                .foregroundStyle(PrismColors.textPrimary)
                                .lineLimit(1)
                            Text(count > 0 ? L("%ld 条会话", count) : (enabled ? L("未发现数据") : L("已关闭")))
                                .font(.system(size: 11))
                                .foregroundStyle(PrismColors.textTertiary)
                        }
                        .opacity(enabled ? 1 : 0.55)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                        Toggle("", isOn: Binding(
                            get: { config.enabledTools.contains(tool.id) },
                            set: { on in
                                if on {
                                    if !config.enabledTools.contains(tool.id) { config.enabledTools.append(tool.id) }
                                } else {
                                    config.enabledTools.removeAll { $0 == tool.id }
                                }
                                controller.applyConfig(config)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .tint(PrismColors.statusSafeText)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(PrismColors.surfaceCard)
                }
            }
            .background(PrismColors.borderSubtle)
        }

        AIHubCard {
            AIHubSettingRow(
                title: L("合并编排器会话"),
                subtitle: L("T3 Code、Alma 包装的 Codex / Claude 会话合并为一条，保留更完整的回合")
            ) {
                Toggle("", isOn: Binding(
                    get: { config.deduplicateOrchestrators },
                    set: { val in
                        config.deduplicateOrchestrators = val
                        controller.applyConfig(config)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
            }

            rowDivider()

            AIHubSettingRow(
                title: L("脱敏密钥与令牌"),
                subtitle: L("索引和跨设备传输前替换 API Key、Token、Base64 大块")
            ) {
                Toggle("", isOn: Binding(
                    get: { config.redactSecrets },
                    set: { val in
                        config.redactSecrets = val
                        controller.applyConfig(config)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
            }
        }

        AIHubCard {
            AIHubCardHeader(title: L("自定义来源")) {
                Button(L("添加目录")) {
                    pickDirectory { path in
                        let name = (path as NSString).lastPathComponent
                        config.customSources.append(AISessionCustomSource(name: name.isEmpty ? path : name, directoryPath: path))
                        controller.applyConfig(config)
                    }
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }

            if config.customSources.isEmpty {
                Text(L("尚未添加自定义会话目录"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            } else {
                ForEach(Array(config.customSources.enumerated()), id: \.element.id) { idx, src in
                    if idx > 0 { rowDivider() }
                    HStack(spacing: 12) {
                        AIHubOSIconBox(symbol: "folder", size: .small)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: AIHubFormatter.abbreviatePath(src.directoryPath))
                                .font(PrismTypography.monospaced(11.5))
                                .foregroundStyle(PrismColors.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(src.name)
                                .font(.system(size: 11))
                                .foregroundStyle(PrismColors.textTertiary)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                        Toggle("", isOn: Binding(
                            get: { config.customSources.indices.contains(idx) ? config.customSources[idx].enabled : false },
                            set: { on in
                                guard config.customSources.indices.contains(idx) else { return }
                                config.customSources[idx].enabled = on
                                controller.applyConfig(config)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .tint(PrismColors.statusSafeText)

                        Button {
                            config.customSources.removeAll { $0.id == src.id }
                            controller.applyConfig(config)
                        } label: {
                            Image(systemName: "trash").font(.system(size: 11))
                        }
                        .buttonStyle(.prism(.quiet, size: .small, width: .square))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                }
            }

            rowDivider()
            AIHubCardHeader(title: L("排除路径前缀"), showBottomDivider: false)

            FlowChipWrap(spacing: 6) {
                ForEach(config.excludedPathPrefixes, id: \.self) { prefix in
                    HStack(spacing: 4) {
                        Text(verbatim: AIHubFormatter.abbreviatePath(prefix))
                            .font(PrismTypography.monospaced(11))
                            .foregroundStyle(PrismColors.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(prefix)
                        Button {
                            config.excludedPathPrefixes.removeAll { $0 == prefix }
                            controller.applyConfig(config)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(PrismColors.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous).fill(PrismColors.fillSecondary))
                }

                TextField(L("添加前缀…"), text: $ui.newExcludedPath)
                    .textFieldStyle(.plain)
                    .font(PrismTypography.monospaced(11.5))
                    .foregroundStyle(PrismColors.textPrimary)
                    .padding(.horizontal, 8)
                    .frame(width: 180, height: 24)
                    .background(RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous).fill(PrismColors.surfaceBase))
                    .overlay(RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
                    .onSubmit {
                        let trimmed = ui.newExcludedPath.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && !config.excludedPathPrefixes.contains(trimmed) {
                            config.excludedPathPrefixes.append(trimmed)
                            controller.applyConfig(config)
                        }
                        ui.newExcludedPath = ""
                    }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
    }

    // MARK: 3. Sync & Network

    private var syncSection: some View {
        AIHubCard {
            AIHubSettingRow(
                title: L("同步模式"),
                subtitle: L("增量镜像：远端会话缓存到本机；仅实时查询：检索时临时访问远端")
            ) {
                AIHubSegmentedControl(
                    selection: Binding(
                        get: { config.syncMode },
                        set: { mode in
                            config.syncMode = mode
                            controller.applyConfig(config)
                        }
                    ),
                    options: [
                        AIHubSegmentOption(value: .incrementalMirror, title: L("增量镜像")),
                        AIHubSegmentOption(value: .liveQueryOnly, title: L("仅实时查询")),
                    ],
                    compact: true
                )
            }

            rowDivider()

            AIHubSettingRow(title: L("自动同步间隔")) {
                Picker("", selection: Binding(
                    get: { config.autoSyncIntervalMinutes },
                    set: { mins in
                        config.autoSyncIntervalMinutes = mins
                        controller.applyConfig(config)
                    }
                )) {
                    Text(L("5 分钟")).tag(5)
                    Text(L("15 分钟")).tag(15)
                    Text(L("30 分钟")).tag(30)
                    Text(L("1 小时")).tag(60)
                    Text(L("手动")).tag(0)
                }
                .labelsHidden()
                .frame(width: 120)
            }

            rowDivider()

            AIHubSettingRow(
                title: L("绑定网卡"),
                subtitle: L("节点服务监听的网卡；Tailscale 用户可只绑定 utun")
            ) {
                Picker("", selection: Binding(
                    get: { config.bindInterface },
                    set: { iface in
                        config.bindInterface = iface
                        controller.selectBindInterface(iface)
                        controller.applyConfig(config)
                    }
                )) {
                    Text(L("自动（全部网卡）")).tag("")
                    ForEach(controller.availableInterfaces) { iface in
                        Text("\(iface.name) · \(iface.ipv4)").tag(iface.name)
                    }
                }
                .labelsHidden()
                .frame(width: 210)
            }

            rowDivider()

            AIHubSettingRow(
                title: L("节点端口"),
                subtitle: L("UDP 发现使用 +1 端口")
            ) {
                portField(text: $ui.workerPortText, field: .worker, onSubmit: commitWorkerPort)
            }

            rowDivider()

            AIHubSettingRow(
                title: L("网关端口"),
                subtitle: L("仅 127.0.0.1")
            ) {
                portField(text: $ui.gatewayPortText, field: .gateway, onSubmit: commitGatewayPort)
            }
        }
    }

    // MARK: 4. Memory & Vault

    private var memorySection: some View {
        AIMemorySettingsSection(
            controller: memoryController,
            config: $memoryConfig,
            showRunnerCard: false
        )
    }

    // MARK: 5. Distill Runner

    private var runnerSection: some View {
        let cmdPreview = memoryConfig.commandPreview(vaultDisplay: AIHubFormatter.abbreviatePath(memoryConfig.vaultPath))
        return VStack(alignment: .leading, spacing: 14) {
            AIHubCard {
                AIHubCardHeader(title: L("执行器与定时整理"))

                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("执行器"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                        Text(L("支持 CLI 与 ACP (Agent Client Protocol) 协议接入本机 Agent，零内置 API 费用"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    AIHubSegmentedControl(
                        selection: Binding(
                            get: { memoryConfig.agentRunnerPreset },
                            set: { preset in
                                memoryConfig.agentRunnerPreset = preset
                                memoryController.applyConfig(memoryConfig)
                            }
                        ),
                        options: AIMemoryRunnerPreset.allCases.map {
                            AIHubSegmentOption(value: $0, title: $0.title)
                        },
                        compact: true,
                        fillWidth: true
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                rowDivider()

                AIHubSettingRow(
                    title: L("接入协议"),
                    subtitle: memoryConfig.agentRunnerPreset.commandHint(transport: memoryConfig.agentRunnerTransport),
                    monospacedSubtitle: true
                ) {
                    AIHubSegmentedControl(
                        selection: Binding(
                            get: { memoryConfig.agentRunnerTransport },
                            set: { transport in
                                memoryConfig.agentRunnerTransport = transport
                                memoryController.applyConfig(memoryConfig)
                            }
                        ),
                        options: AIMemoryRunnerTransport.allCases.map {
                            AIHubSegmentOption(value: $0, title: $0.title)
                        },
                        compact: true
                    )
                }

                rowDivider()

                let models = memoryController.discoveredModels
                let matchedCatalog = memoryController.runnerCatalog?.cacheKey == memoryConfig.catalogCacheKey
                    ? memoryController.runnerCatalog
                    : nil
                let modelSubtitle: String = {
                    if memoryController.isLoadingRunnerCatalog && models.isEmpty {
                        return L("正在从执行器拉取可用模型…")
                    }
                    if !models.isEmpty {
                        return L("已拉取 %ld 个模型（%@）· 留空跟随执行器默认", models.count, matchedCatalog?.sourceLabel ?? "")
                    }
                    if let err = matchedCatalog?.errorMessage, !err.isEmpty {
                        return err
                    }
                    return L("留空使用执行器默认模型，按执行器分别记忆")
                }()
                let thinkingSegmentOptions = [AIHubSegmentOption(value: "", title: L("默认"))]
                    + memoryController.activeThinkingOptions(for: memoryConfig).map {
                        AIHubSegmentOption(value: $0.id, title: $0.title)
                    }

                AIHubSettingRow(
                    title: L("模型"),
                    subtitle: modelSubtitle
                ) {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            TextField(L("默认（留空跟随执行器）"), text: Binding(
                                get: { memoryConfig.agentModel },
                                set: { val in
                                    memoryConfig.agentModel = val
                                    memoryController.applyConfig(memoryConfig)
                                }
                            ))
                            .textFieldStyle(.plain)
                            .font(PrismTypography.monospaced(11.5))
                            .foregroundStyle(PrismColors.textPrimary)

                            if !memoryConfig.agentModel.isEmpty {
                                Button {
                                    memoryConfig.agentModel = ""
                                    memoryController.applyConfig(memoryConfig)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(PrismColors.textTertiary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(width: 210, height: 26)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
                        .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))

                        if !models.isEmpty {
                            Menu {
                                Button {
                                    memoryConfig.agentModel = ""
                                    memoryController.applyConfig(memoryConfig)
                                } label: {
                                    HStack {
                                        Text(L("默认（跟随执行器）"))
                                        if memoryConfig.agentModel.isEmpty {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                                Divider()
                                ForEach(models) { item in
                                    Button {
                                        memoryConfig.agentModel = item.id
                                        memoryController.applyConfig(memoryConfig)
                                    } label: {
                                        HStack {
                                            Text(verbatim: item.title)
                                            if memoryConfig.agentModel == item.id {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                HoverReader { hovering in
                                    HStack(spacing: 4) {
                                        Text(L("选择"))
                                            .font(.system(size: 11.5, weight: .medium))
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 8.5, weight: .semibold))
                                    }
                                    .foregroundStyle(hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                                    .padding(.horizontal, 9)
                                    .frame(height: 26)
                                    .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary))
                                    .contentShape(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous))
                                }
                            }
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .menuIndicator(.hidden)
                            .fixedSize()
                        }

                        Button {
                            memoryController.refreshRunnerCatalog(force: true)
                        } label: {
                            Group {
                                if memoryController.isLoadingRunnerCatalog {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .scaleEffect(0.8)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 11.5, weight: .medium))
                                }
                            }
                            .frame(width: 26, height: 26)
                            .foregroundStyle(PrismColors.textSecondary)
                            .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.fillSecondary))
                        }
                        .buttonStyle(.plain)
                        .disabled(memoryController.isLoadingRunnerCatalog)
                        .help(L("刷新模型列表"))
                    }
                }

                rowDivider()

                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("思考等级"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                        Text(memoryConfig.agentRunnerPreset.thinkingHint(transport: memoryConfig.agentRunnerTransport))
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    AIHubSegmentedControl(
                        selection: Binding(
                            get: { memoryConfig.agentThinkingLevel },
                            set: { level in
                                memoryConfig.agentThinkingLevel = level
                                memoryController.applyConfig(memoryConfig)
                            }
                        ),
                        options: thinkingSegmentOptions,
                        compact: true,
                        fillWidth: true
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                if memoryConfig.agentRunnerTransport == .cli && memoryConfig.agentRunnerPreset == .custom {
                    rowDivider()
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L("自定义命令模板"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(PrismColors.textSecondary)
                        TextField(L("支持 {prompt_file}、{vault_path}、{model} 与 {thinking_level}"), text: Binding(
                            get: { memoryConfig.customRunnerCommand },
                            set: { val in
                                memoryConfig.customRunnerCommand = val
                                memoryController.applyConfig(memoryConfig)
                            }
                        ))
                        .textFieldStyle(.plain)
                        .font(PrismTypography.monospaced(11.5))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
                        .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                if memoryConfig.agentRunnerTransport == .acp && memoryConfig.agentRunnerPreset == .custom {
                    rowDivider()
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L("自定义 ACP 命令"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(PrismColors.textSecondary)
                        TextField(L("例如 opencode acp 或 gemini --experimental-acp，支持 {vault_path}、{model} 与 {thinking_level}"), text: Binding(
                            get: { memoryConfig.customACPCommand },
                            set: { val in
                                memoryConfig.customACPCommand = val
                                memoryController.applyConfig(memoryConfig)
                            }
                        ))
                        .textFieldStyle(.plain)
                        .font(PrismTypography.monospaced(11.5))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
                        .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                if memoryConfig.agentRunnerTransport == .acp {
                    rowDivider()
                    AIHubSettingRow(
                        title: L("ACP 连接测试"),
                        subtitle: memoryController.acpTestResult ?? L("发送 initialize 握手验证本机 ACP Agent 是否就绪")
                    ) {
                        Button {
                            Task { await memoryController.testACPConnection() }
                        } label: {
                            HStack(spacing: 5) {
                                if memoryController.isTestingACP {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(L("测试握手"))
                            }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                        .disabled(memoryController.isTestingACP)
                    }
                }

                rowDivider()

                VStack(alignment: .leading, spacing: 5) {
                    Text(L("实际命令"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)
                    Text(verbatim: cmdPreview)
                        .font(PrismTypography.monospaced(11.5))
                        .foregroundStyle(PrismColors.textPrimary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
                        .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                rowDivider()

                AIHubSettingRow(
                    title: L("定时整理"),
                    subtitle: memoryConfig.scheduleSettingsSubtitle
                ) {
                    Toggle("", isOn: Binding(
                        get: { memoryConfig.scheduledDistillEnabled },
                        set: { on in
                            memoryConfig.scheduledDistillEnabled = on
                            memoryController.applyConfig(memoryConfig)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(PrismColors.statusSafeText)
                }

                if memoryConfig.scheduledDistillEnabled {
                    rowDivider()

                    AIHubSettingRow(
                        title: L("每日整理时间"),
                        subtitle: L("到达设定时间后 5 分钟窗口内触发一次")
                    ) {
                        DatePicker(
                            "",
                            selection: clockBinding(
                                hour: { memoryConfig.dailyDistillHour },
                                minute: { memoryConfig.dailyDistillMinute },
                                set: { h, m in
                                    memoryConfig.dailyDistillHour = h
                                    memoryConfig.dailyDistillMinute = m
                                    memoryController.applyConfig(memoryConfig)
                                }
                            ),
                            displayedComponents: .hourAndMinute
                        )
                        .labelsHidden()
                        .datePickerStyle(.stepperField)
                        .controlSize(.small)
                        .frame(width: 96)
                    }

                    rowDivider()

                    AIHubSettingRow(
                        title: L("每周升维时间"),
                        subtitle: L("选择执行星期与时间")
                    ) {
                        HStack(spacing: 8) {
                            Menu {
                                ForEach(1...7, id: \.self) { day in
                                    Button {
                                        memoryConfig.weeklyDistillWeekday = day
                                        memoryController.applyConfig(memoryConfig)
                                    } label: {
                                        HStack {
                                            Text(AIMemoryConfig.weekdayTitle(for: day))
                                            if memoryConfig.weeklyDistillWeekday == day {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                HoverReader { hovering in
                                    HStack(spacing: 4) {
                                        Text(AIMemoryConfig.weekdayTitle(for: memoryConfig.weeklyDistillWeekday))
                                            .font(.system(size: 12, weight: .medium))
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 8.5, weight: .semibold))
                                    }
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .padding(.horizontal, 10)
                                    .frame(height: 24)
                                    .background(Capsule(style: .continuous).fill(hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary))
                                    .contentShape(Capsule(style: .continuous))
                                }
                            }
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .menuIndicator(.hidden)
                            .fixedSize()

                            DatePicker(
                                "",
                                selection: clockBinding(
                                    hour: { memoryConfig.weeklyDistillHour },
                                    minute: { memoryConfig.weeklyDistillMinute },
                                    set: { h, m in
                                        memoryConfig.weeklyDistillHour = h
                                        memoryConfig.weeklyDistillMinute = m
                                        memoryController.applyConfig(memoryConfig)
                                    }
                                ),
                                displayedComponents: .hourAndMinute
                            )
                            .labelsHidden()
                            .datePickerStyle(.stepperField)
                            .controlSize(.small)
                            .frame(width: 96)
                        }
                    }

                    if memoryConfig.deviceRole != .primary {
                        rowDivider()

                        HStack(spacing: 8) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 12))
                                .foregroundStyle(PrismColors.statusCheckText)
                            Text(L("当前为辅助机身份，定时整理仅在主力机运行"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.statusCheckText)
                            Spacer(minLength: 8)
                            Button(L("切换身份 ›")) {
                                selectedSection = .memory
                            }
                            .buttonStyle(.prism(.quiet, size: .small))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(PrismColors.surfaceBase)
                    }
                }

                rowDivider()

                AIHubSettingRow(
                    title: L("批量并发线程数"),
                    subtitle: L("多日/多周补齐时使用独立 Git Worktree 并行处理（默认 4，1 为串行）")
                ) {
                    HStack(spacing: 6) {
                        Button {
                            memoryConfig.batchConcurrency = max(AIMemoryConfig.minBatchConcurrency, memoryConfig.batchConcurrency - 1)
                            memoryController.applyConfig(memoryConfig)
                        } label: {
                            Text("−")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)

                        Text("\(memoryConfig.batchConcurrency)")
                            .font(PrismTypography.numbers(12.5, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)
                            .frame(minWidth: 22)

                        Button {
                            memoryConfig.batchConcurrency = min(AIMemoryConfig.maxBatchConcurrency, memoryConfig.batchConcurrency + 1)
                            memoryController.applyConfig(memoryConfig)
                        } label: {
                            Text("+")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 3)
                    .background(Capsule(style: .continuous).fill(PrismColors.surfaceBase))
                    .overlay(Capsule(style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
                }

                rowDivider()

                AIHubSettingRow(
                    title: L("整理后自动提交"),
                    subtitle: L("红线通过后自动提交；关闭时停在「审阅并提交」等待确认")
                ) {
                    Toggle("", isOn: Binding(
                        get: { memoryConfig.autoCommitOnPass },
                        set: { on in
                            memoryConfig.autoCommitOnPass = on
                            memoryController.applyConfig(memoryConfig)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(PrismColors.statusSafeText)
                }

                rowDivider()

                AIHubSettingRow(title: L("提交后推送到远端")) {
                    Toggle("", isOn: Binding(
                        get: { memoryConfig.autoPushOnCommit },
                        set: { on in
                            memoryConfig.autoPushOnCommit = on
                            memoryController.applyConfig(memoryConfig)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(PrismColors.statusSafeText)
                }
            }

            wikiSkillCard
        }
        .onAppear {
            memoryController.refreshWikiSkillStatus(config: memoryConfig)
            if ui.localSkillPathDraft.isEmpty {
                ui.localSkillPathDraft = memoryConfig.wikiSkillCustomPath
            }
        }
    }

    private var wikiSkillCard: some View {
        let skillStatus = memoryController.wikiSkillStatus
        let active = skillStatus.activeSkill
        let badgeText: String = {
            if let active {
                return active.isCustom ? L("自定义") : L("已同步")
            }
            if !skillStatus.vaultConfigured { return L("未配置 Vault") }
            return L("未同步")
        }()
        let badgeColor = active != nil ? PrismColors.statusSafeText : PrismColors.statusCheckText
        let badgeTint: Color = active != nil ? .green : .orange

        let pickNames: [String] = {
            var seen = Set<String>()
            var out: [String] = []
            for item in skillStatus.vaultSkills + memoryController.discoveredRepoSkills {
                if seen.insert(item.name).inserted {
                    out.append(item.name)
                }
            }
            return out
        }()

        return AIHubCard {
            AIHubCardHeader(
                title: L("Wiki 整理 Skill（Vault 项目级）"),
                subtitle: L("同步到当前 Vault 的 .agents/skills/，不会写入全局 Skill 目录")
            )

            AIHubSettingRow(
                title: active?.name ?? L("未启用项目 Skill"),
                subtitle: active?.relativePath ?? L("整理时将回退到 Vault 根目录 AGENTS.md"),
                monospacedSubtitle: active != nil
            ) {
                HStack(spacing: 8) {
                    PrismBadgePill(
                        text: badgeText,
                        textColor: badgeColor,
                        bgTint: badgeTint,
                        density: .compact
                    )
                    if let active {
                        Button(L("打开 SKILL.md")) {
                            NSWorkspace.shared.open(URL(fileURLWithPath: active.absolutePath))
                        }
                        .buttonStyle(.prism(.quiet, size: .small))
                    }
                }
            }

            if !skillStatus.errorMessage.isEmpty {
                rowDivider()
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(PrismColors.statusDangerText)
                        .padding(.top, 1)
                    Text(skillStatus.errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.statusDangerText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PrismColors.statusDangerFill.opacity(0.65))
            }

            rowDivider()

            VStack(alignment: .leading, spacing: 6) {
                Text(L("Skill 仓库来源"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(PrismColors.textSecondary)
                TextField(AIMemoryConfig.defaultWikiSkillSource, text: Binding(
                    get: { memoryConfig.wikiSkillSource },
                    set: { val in
                        memoryConfig.wikiSkillSource = val
                        memoryController.applyConfig(memoryConfig)
                    }
                ))
                .textFieldStyle(.plain)
                .font(PrismTypography.monospaced(11.5))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
                .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            rowDivider()

            VStack(alignment: .leading, spacing: 6) {
                Text(L("Skill 名称"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(PrismColors.textSecondary)

                HStack(spacing: 8) {
                    TextField(L("留空则自动选择"), text: Binding(
                        get: { memoryConfig.wikiSkillName },
                        set: { val in
                            memoryConfig.wikiSkillName = val
                            memoryController.applyConfig(memoryConfig)
                        }
                    ))
                    .textFieldStyle(.plain)
                    .font(PrismTypography.monospaced(11.5))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
                    .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))

                    if !pickNames.isEmpty {
                        Menu {
                            ForEach(pickNames, id: \.self) { name in
                                Button {
                                    memoryConfig.wikiSkillName = name
                                    memoryController.applyConfig(memoryConfig)
                                } label: {
                                    HStack {
                                        Text(name)
                                        if memoryConfig.wikiSkillName == name {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HoverReader { hovering in
                                HStack(spacing: 4) {
                                    Text(L("选择"))
                                        .font(.system(size: 11.5, weight: .medium))
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 8.5, weight: .semibold))
                                }
                                .foregroundStyle(PrismColors.textPrimary)
                                .padding(.horizontal, 9)
                                .frame(height: 28)
                                .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(hovering ? PrismColors.fillSecondaryHover : PrismColors.fillSecondary))
                                .contentShape(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous))
                            }
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }

                    Button {
                        Task { await memoryController.discoverRepoSkills(source: memoryConfig.wikiSkillSource) }
                    } label: {
                        if memoryController.wikiSkillOperation == .discovering {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(L("扫描中…"))
                            }
                        } else {
                            Text(L("扫描仓库"))
                        }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .disabled(memoryController.isSyncingWikiSkill)

                    Button {
                        Task { await memoryController.syncWikiSkillFromRepo() }
                    } label: {
                        if memoryController.wikiSkillOperation == .syncing {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(L("同步中…"))
                            }
                        } else {
                            Text(L("同步到 Vault"))
                        }
                    }
                    .buttonStyle(.prism(.primary, size: .small))
                    .disabled(memoryController.isSyncingWikiSkill || !skillStatus.vaultConfigured)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            rowDivider()

            VStack(alignment: .leading, spacing: 6) {
                Text(L("自定义本地 Wiki Skill"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(PrismColors.textSecondary)

                HStack(spacing: 8) {
                    TextField(L("选择或输入本地 SKILL.md / 目录路径"), text: Binding(
                        get: { memoryConfig.wikiSkillCustomPath },
                        set: { val in
                            memoryConfig.wikiSkillCustomPath = val
                            ui.localSkillPathDraft = val
                            memoryController.applyConfig(memoryConfig)
                        }
                    ))
                    .textFieldStyle(.plain)
                    .font(PrismTypography.monospaced(11.5))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
                    .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderStrong, lineWidth: 1))

                    Button(L("选择…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = true
                        panel.allowsMultipleSelection = false
                        panel.prompt = L("选择 Skill")
                        if panel.runModal() == .OK, let url = panel.url {
                            memoryConfig.wikiSkillCustomPath = url.path
                            ui.localSkillPathDraft = url.path
                            memoryController.applyConfig(memoryConfig)
                        }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))

                    if !memoryConfig.wikiSkillCustomPath.isEmpty {
                        Button(L("清除")) {
                            memoryConfig.wikiSkillCustomPath = ""
                            ui.localSkillPathDraft = ""
                            memoryController.applyConfig(memoryConfig)
                        }
                        .buttonStyle(.prism(.quiet, size: .small))

                        Button {
                            let target = memoryConfig.wikiSkillCustomPath
                            Task { await memoryController.importCustomWikiSkillToVault(path: target) }
                        } label: {
                            if memoryController.wikiSkillOperation == .importing {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.mini)
                                    Text(L("导入中…"))
                                }
                            } else {
                                Text(L("导入到 Vault"))
                            }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                        .disabled(memoryController.isSyncingWikiSkill || !skillStatus.vaultConfigured)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            rowDivider()

            Text(L("PrismKit 不内置具体编译 SOP；整理时会自动注入当前启用的项目 Skill（若未配置则读取 Vault 根目录 AGENTS.md）。"))
                .font(.system(size: 11))
                .foregroundStyle(PrismColors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PrismColors.surfaceBase)
        }
    }

    private func clockBinding(
        hour: @escaping () -> Int,
        minute: @escaping () -> Int,
        set: @escaping (Int, Int) -> Void
    ) -> Binding<Date> {
        Binding(
            get: {
                var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
                comps.hour = hour()
                comps.minute = minute()
                comps.second = 0
                return Calendar.current.date(from: comps) ?? Date()
            },
            set: { date in
                let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
                set(comps.hour ?? 0, comps.minute ?? 0)
            }
        )
    }

    // MARK: 6. Reading & Export

    private var readingSection: some View {
        AIHubCard {
            AIHubSettingRow(
                title: L("默认渲染 Markdown"),
                subtitle: L("关闭则显示原文")
            ) {
                Toggle("", isOn: Binding(
                    get: { config.defaultRenderMarkdown },
                    set: { on in
                        config.defaultRenderMarkdown = on
                        controller.applyConfig(config)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
            }

            rowDivider()

            AIHubSettingRow(title: L("默认展开工具调用")) {
                Toggle("", isOn: Binding(
                    get: { config.defaultExpandToolSummary },
                    set: { on in
                        config.defaultExpandToolSummary = on
                        controller.applyConfig(config)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
            }

            rowDivider()

            AIHubSettingRow(
                title: L("接力 Prompt 默认轮数"),
                subtitle: L("「接力」菜单的默认范围")
            ) {
                Picker("", selection: Binding(
                    get: { config.handoffDefaultTurns },
                    set: { turns in
                        config.handoffDefaultTurns = turns
                        controller.applyConfig(config)
                    }
                )) {
                    Text(L("近 3 轮")).tag(3)
                    Text(L("近 6 轮")).tag(6)
                    Text(L("近 10 轮")).tag(10)
                    Text(L("全部")).tag(0)
                }
                .labelsHidden()
                .frame(width: 110)
            }

            rowDivider()

            AIHubSettingRow(title: L("Markdown 导出包含元数据头")) {
                Toggle("", isOn: Binding(
                    get: { config.exportIncludeMetadataHeader },
                    set: { on in
                        config.exportIncludeMetadataHeader = on
                        controller.applyConfig(config)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
            }

            rowDivider()

            AIHubSettingRow(title: L("Markdown 导出包含工具摘要")) {
                Toggle("", isOn: Binding(
                    get: { config.exportIncludeToolSummary },
                    set: { on in
                        config.exportIncludeToolSummary = on
                        controller.applyConfig(config)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PrismColors.statusSafeText)
            }
        }
    }

    // MARK: - Helpers

    private func rowDivider() -> some View {
        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
    }

    private func portField(text: Binding<String>, field: PortField, onSubmit: @escaping () -> Void) -> some View {
        TextField("", text: Binding(
            get: { text.wrappedValue },
            set: { text.wrappedValue = $0.filter(\.isNumber) }
        ))
        .textFieldStyle(.plain)
        .font(PrismTypography.monospaced(12))
        .foregroundStyle(PrismColors.textPrimary)
        .multilineTextAlignment(.trailing)
        .focused($focusedField, equals: field)
        .padding(.horizontal, 8)
        .frame(width: 82, height: 26)
        .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceBase))
        .overlay(
            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                .strokeBorder(focusedField == field ? PrismColors.actionPrimary : PrismColors.borderStrong, lineWidth: 1)
        )
        .onSubmit(onSubmit)
    }

    private func commitGatewayPort() {
        let parsed = Int(ui.gatewayPortText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? AISessionConfig.defaultGatewayPort
        let clamped = min(max(parsed, 1024), 65535)
        ui.gatewayPortText = String(clamped)
        guard config.gatewayPort != clamped else { return }
        config.gatewayPort = clamped
        controller.applyConfig(config)
    }

    private func commitWorkerPort() {
        let parsed = Int(ui.workerPortText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? AISessionConfig.defaultWorkerPort
        let clamped = min(max(parsed, 1024), 65535)
        ui.workerPortText = String(clamped)
        guard config.workerPort != clamped else { return }
        config.workerPort = clamped
        controller.applyConfig(config)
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
