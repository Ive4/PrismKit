// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AIMCPUIState: ObservableObject {
    @Published var filter: AIMCPFilterTab = .all
    @Published var searchText = ""
    @Published var editingServer: AIMCPServerRecord?
    @Published var isEditorPresented = false
    @Published var isDiffSheetPresented = false
    @Published var isBackupsSheetPresented = false
    @Published var probeDetail: AIMCPProbeResult?
    @Published var openBotExport: AIMCPOpenBotExport?
    @Published var pendingDelete: AIMCPServerRecord?
    @Published var pendingDeleteDiscovered: AIMCPDiscoveredServer?
}

struct AIMCPManagerView: View {
    @ObservedObject var controller: AIWorkbenchController
    let palette: SettingsPalette

    @StateObject private var ui = AIMCPUIState()
    @Environment(\.colorScheme) private var colorScheme

    private var filteredServers: [AIMCPServerRecord] {
        let q = ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return controller.mcpServers.filter { srv in
            if !q.isEmpty {
                let hit = srv.name.lowercased().contains(q)
                    || srv.id.lowercased().contains(q)
                    || (srv.command?.lowercased().contains(q) ?? false)
                    || (srv.url?.lowercased().contains(q) ?? false)
                if !hit { return false }
            }
            switch ui.filter {
            case .all: return true
            case .stdio: return srv.transport == .stdio
            case .http: return srv.transport == .http || srv.transport == .sse
            case .attention:
                return srv.lastProbe?.ok == false || !srv.enabled || (srv.lastProbe?.toolCount ?? 0) > 30
            }
        }
    }

    private var unmanagedDiscovered: [AIMCPDiscoveredServer] {
        let q = ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return controller.mcpDiscovered.filter { d in
            if d.alreadyManaged { return false }
            if !q.isEmpty {
                let hit = d.name.lowercased().contains(q)
                    || d.sourceLabel.lowercased().contains(q)
                if !hit { return false }
            }
            switch ui.filter {
            case .all: return true
            case .stdio: return d.transport == .stdio
            case .http: return d.transport == .http || d.transport == .sse
            case .attention: return !d.plaintextSecretKeys.isEmpty
            }
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                PrismSegmentedControl(
                    items: AIMCPFilterTab.allCases,
                    selection: $ui.filter,
                    title: { $0.title },
                    dotColor: { tab in
                        (tab == .attention && controller.mcpHasAlert) ? .orange : nil
                    },
                    equalWidth: false
                )

                Spacer(minLength: 8)

                Button {
                    controller.openDomain(.agents)
                } label: {
                    Label(L("Agent 设置 (%ld)", controller.enabledAgentsCount), systemImage: "slider.horizontal.3")
                        .lineLimit(1)
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)

                SettingsStatusPill(
                    text: controller.mcpSecretBackend == "keychain" ? L("Keychain 托管") : controller.mcpSecretBackend,
                    symbol: "lock.fill",
                    tint: .teal
                )

                Button {
                    Task { await controller.refreshMCP() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(HoverIconStyle(size: .toolbar))
                .disabled(controller.isLoadingMCP)
                .help(L("刷新"))
                .accessibilityLabel(L("刷新"))
            }
            .frame(height: 36)
            .padding(.top, 12)
            .padding(.horizontal, PrismLayout.canvasPadding)

            PrismStageCard {
                VStack(spacing: 0) {
                    toolbar
                    Rectangle().fill(palette.divider).frame(height: 0.5)

                    if !controller.mcpConfigWarnings.isEmpty {
                        configWarningsBanner
                        Rectangle().fill(palette.divider).frame(height: 0.5)
                    }

                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if controller.isLoadingMCP && controller.mcpServers.isEmpty && controller.mcpDiscovered.isEmpty {
                                PrismSkeletonList(rowCount: 4)
                            } else {
                                if filteredServers.isEmpty {
                                    Text(L("统一注册表暂无匹配服务。可从下方导入已发现的 MCP，或新增服务。"))
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .padding(20)
                                } else {
                                    ForEach(Array(filteredServers.enumerated()), id: \.element.id) { idx, srv in
                                        if idx > 0 { SettingsCardDivider() }
                                        serverRow(srv)
                                    }
                                }

                                if !unmanagedDiscovered.isEmpty {
                                    SettingsCardDivider()
                                    HStack(spacing: 8) {
                                        Image(systemName: "magnifyingglass.circle.fill")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                        Text(L("已发现的未纳管 MCP（%ld，含 OpenBot 只读）", unmanagedDiscovered.count))
                                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Button(L("一键全部导入 (%ld)", unmanagedDiscovered.count)) {
                                            Task { _ = await controller.importAllDiscoveredMCP(migratePlaintext: true) }
                                        }
                                        .buttonStyle(.bordered)
                                        .nativeButtonHover()
                                        .controlSize(.regular)
                                        .frame(minHeight: 28)
                                        .disabled(controller.isRunningMCPBatch)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 9)
                                    .background(palette.nestedCardFill)

                                    ForEach(Array(unmanagedDiscovered.enumerated()), id: \.element.id) { idx, disc in
                                        if idx > 0 { SettingsCardDivider() }
                                        discoveredRow(disc)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, PrismLayout.canvasPadding)
            .padding(.bottom, 18)
        }
        .sheet(isPresented: $ui.isEditorPresented) {
            AIMCPServerEditorSheet(
                controller: controller,
                existing: ui.editingServer,
                isPresented: $ui.isEditorPresented
            )
        }
        .sheet(isPresented: $ui.isDiffSheetPresented) {
            AIMCPConfigDiffSheet(controller: controller, isPresented: $ui.isDiffSheetPresented)
        }
        .sheet(isPresented: $ui.isBackupsSheetPresented) {
            AIMCPBackupsSheet(controller: controller, isPresented: $ui.isBackupsSheetPresented)
        }
        .sheet(isPresented: Binding(
            get: { ui.probeDetail != nil },
            set: { if !$0 { ui.probeDetail = nil } }
        )) {
            if let probe = ui.probeDetail {
                AIMCPProbeDetailSheet(probe: probe, onClose: { ui.probeDetail = nil })
            }
        }
        .sheet(isPresented: Binding(
            get: { ui.openBotExport != nil },
            set: { if !$0 { ui.openBotExport = nil } }
        )) {
            if let exp = ui.openBotExport {
                AIMCPOpenBotExportSheet(export: exp, onClose: { ui.openBotExport = nil })
            }
        }
        .sheet(item: $ui.pendingDelete) { target in
            AIMCPDeleteConfirmSheet(
                server: target,
                onCancel: { ui.pendingDelete = nil },
                onConfirm: { removeFromAgents in
                    Task {
                        if await controller.deleteMCPServer(target, removeFromAgents: removeFromAgents) {
                            ui.pendingDelete = nil
                        }
                    }
                }
            )
        }
        .sheet(item: $ui.pendingDeleteDiscovered) { disc in
            AIMCPDiscoveredDeleteConfirmSheet(
                disc: disc,
                onCancel: { ui.pendingDeleteDiscovered = nil },
                onConfirm: {
                    Task {
                        if await controller.deleteDiscoveredMCP(disc) {
                            ui.pendingDeleteDiscovered = nil
                        }
                    }
                }
            )
        }
        .onAppear {
            if controller.mcpDiscovered.isEmpty && !controller.isLoadingMCP {
                Task { await controller.refreshMCP() }
            }
            if controller.agents.isEmpty && !controller.isLoadingAgents {
                Task { await controller.refreshAgents() }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            PrismSearchField(text: $ui.searchText, placeholder: L("搜索 MCP 名称、命令或 URL…"))
                .frame(maxWidth: 280)

            Spacer(minLength: 8)

            Menu(L("批量操作")) {
                Button(L("一键配置到已启用 Agent")) {
                    Task { await controller.applyAllMCPToEnabledAgents() }
                }
                Divider()
                Button(L("一键导入全部并预览同步")) {
                    Task {
                        if await controller.importAllDiscoveredMCP(migratePlaintext: true),
                           await controller.loadMCPSyncPreview() {
                            ui.isDiffSheetPresented = true
                        }
                    }
                }
                Button(L("一键全量探测")) {
                    Task { await controller.probeAllMCPServers() }
                }
                Divider()
                Button(L("一键全部启用")) {
                    Task { await controller.setAllMCPEnabled(true) }
                }
                Button(L("一键全部暂停")) {
                    Task { await controller.setAllMCPEnabled(false) }
                }
            }
            .controlSize(.regular)
            .frame(minHeight: 28)
            .fixedSize()
            .disabled(controller.isRunningMCPBatch)

            Button(L("回滚快照")) {
                ui.isBackupsSheetPresented = true
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)

            Button(L("新增服务")) {
                ui.editingServer = nil
                ui.isEditorPresented = true
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)

            Button(L("预览并同步")) {
                Task {
                    if await controller.loadMCPSyncPreview() {
                        ui.isDiffSheetPresented = true
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var configWarningsBanner: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(controller.mcpConfigWarnings) { w in
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(AIContrastColor.warningText(colorScheme))
                    Text("\(w.agentID): \(w.message)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(AIContrastColor.warningText(colorScheme))
                        .lineLimit(1)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(colorScheme == .dark ? 0.12 : 0.08))
    }

    private func serverRow(_ srv: AIMCPServerRecord) -> some View {
        let probe = srv.lastProbe
        let dotColor: Color = {
            if !srv.enabled { return .secondary }
            guard let p = probe else { return .orange }
            return p.ok ? .green : .red
        }()
        let isProbing = controller.probingMCPServerIDs.contains(srv.id)
        let endpointText = srv.transport == .stdio
            ? ([srv.command ?? ""] + srv.args).joined(separator: " ")
            : (srv.url ?? "")

        var statusPills: [(text: String, symbol: String?, tint: Color)] = []
        if !srv.enabled {
            statusPills.append((L("已暂停"), nil, .orange))
        } else if let p = probe, !p.ok {
            statusPills.append((L("探测失败"), "exclamationmark.triangle.fill", .red))
        }
        if !srv.secretKeys.isEmpty {
            statusPills.append((L("Keychain 加密"), "lock.fill", .green))
        }
        if srv.openbotSyncStatus == "synced" {
            statusPills.append(("OpenBot", nil, .purple))
        }
        if srv.localOnly {
            statusPills.append((L("仅本机"), nil, .secondary))
        }

        var metaParts: [String] = [srv.transport.title]
        if let p = probe, p.ok {
            metaParts.append(L("%ld 工具", p.toolCount))
            metaParts.append("\(p.latencyMs) ms")
        }
        if !srv.secretKeys.isEmpty {
            metaParts.append("Keychain")
        }
        let metaLine = metaParts.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Text(srv.name)
                    .font(.system(size: 13.5, weight: .semibold))

                ForEach(Array(statusPills.prefix(2).enumerated()), id: \.offset) { _, badge in
                    pill(badge.text, symbol: badge.symbol, tint: badge.tint)
                }

                Spacer(minLength: 8)

                if isProbing {
                    ProgressView().controlSize(.mini)
                } else {
                    Button(L("测试探测")) {
                        Task {
                            if let res = await controller.probeMCPServer(srv), res.ok {
                                ui.probeDetail = res
                            }
                        }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }

                Button(L("编辑")) {
                    ui.editingServer = srv
                    ui.isEditorPresented = true
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)

                Toggle("", isOn: Binding(
                    get: { srv.enabled },
                    set: { enabled in
                        Task { await controller.setMCPEnabled(srv, enabled: enabled) }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(srv.enabled ? L("暂停服务") : L("启用服务"))
                .accessibilityLabel(srv.enabled ? L("暂停服务") : L("启用服务"))

                Button {
                    ui.pendingDelete = srv
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .red, size: .row))
                .help(L("删除…"))
                .accessibilityLabel(L("删除…"))

                Menu {
                    Button(L("导出给 OpenBot…")) {
                        Task {
                            if let exp = await controller.loadMCPOpenBotExport(serverID: srv.id) {
                                ui.openBotExport = exp
                            }
                        }
                    }
                    Divider()
                    Button(L("删除…"), role: .destructive) {
                        ui.pendingDelete = srv
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel(L("更多操作"))
            }

            HStack(spacing: 8) {
                Text(metaLine)
                    .font(.system(size: 11, design: .monospaced).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(verbatim: "·")
                    .foregroundStyle(.tertiary)
                Text(endpointText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
            }

            mcpAgentCapsulesRow(srv)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .opacity(srv.enabled ? 1.0 : 0.60)
    }

    private func mcpAgentCapsulesRow(_ srv: AIMCPServerRecord) -> some View {
        let enabledAgents = controller.enabledWritableMCPAgents
        let enabledSet = Set(enabledAgents.map(\.id))
        let disabledAssigned = controller.mcpWritableAgents.filter { !enabledSet.contains($0.id) && srv.agents.contains($0.id) }
        let displayAgents = enabledAgents + disabledAssigned
        let isRowBusy = controller.busyMCPRows.contains(srv.id)
        let allEnabledAssigned = !enabledAgents.isEmpty && enabledAgents.allSatisfy { srv.agents.contains($0.id) }

        return Group {
            if displayAgents.isEmpty {
                HStack(spacing: 6) {
                    Text(L("暂无已启用的可写 MCP Agent"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button(L("前往 Agent 设置")) {
                        controller.openDomain(.agents)
                    }
                    .buttonStyle(.hoverLink)
                    .font(.system(size: 11, weight: .medium))
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(displayAgents) { agent in
                            let assigned = srv.agents.contains(agent.id)
                            let cellKey = "\(srv.id)|\(agent.id)"
                            let isBusy = controller.busyMCPCells.contains(cellKey)
                            let fg: Color = assigned
                                ? AIContrastColor.tealText(colorScheme)
                                : .secondary
                            let tint: Color = assigned ? .teal : .secondary

                            PrismChipButton(
                                title: agent.shortLabel,
                                symbol: assigned ? "checkmark" : "minus",
                                size: .regular,
                                tint: tint,
                                textColor: fg,
                                isSelected: assigned,
                                isLoading: isBusy,
                                helpText: agent.mcpConfigPath ?? agent.name
                            ) {
                                Task {
                                    await controller.toggleMCPServerAgent(srv, agentID: agent.id, enabled: !assigned)
                                }
                            }
                            .disabled(isBusy)
                            .opacity(agent.enabled ? 1.0 : 0.65)
                        }

                        if !enabledAgents.isEmpty {
                            if isRowBusy {
                                ProgressView().controlSize(.mini)
                                    .padding(.horizontal, 6)
                            } else {
                                Button(allEnabledAssigned ? L("全部取消") : L("一键全配")) {
                                    Task { await controller.setMCPServerEnabledAgents(srv, assignAll: !allEnabledAssigned) }
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                            }
                        }
                    }
                }
            }
        }
    }

    private func discoveredRow(_ disc: AIMCPDiscoveredServer) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(disc.name)
                        .font(.system(size: 12.5, weight: .semibold))
                    pill(disc.sourceLabel, tint: disc.sourceAgent == "openbot" ? .purple : .blue)
                    pill(disc.transport.title, tint: .teal)
                    if !disc.plaintextSecretKeys.isEmpty {
                        pill(L("明文待迁移：%@", disc.plaintextSecretKeys.joined(separator: ", ")), symbol: "exclamationmark.triangle.fill", tint: .orange)
                    }
                }
                Text(disc.transport == .stdio ? ([disc.command ?? ""] + disc.args).joined(separator: " ") : (disc.url ?? ""))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if !disc.readonlySource {
                Button(L("删除")) {
                    ui.pendingDeleteDiscovered = disc
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
            if !disc.readonlySource && !disc.plaintextSecretKeys.isEmpty {
                Button(L("迁入钥匙串")) {
                    Task { await controller.migrateMCPPlaintext(disc) }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
            Button(L("导入统一库")) {
                Task { await controller.importDiscoveredMCP(disc) }
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func pill(_ text: String, symbol: String? = nil, tint: Color, monospaced: Bool = false) -> some View {
        let fg: Color = switch tint {
        case .green: AIContrastColor.successText(colorScheme)
        case .orange: AIContrastColor.warningText(colorScheme)
        case .red: AIContrastColor.dangerText(colorScheme)
        case .teal: AIContrastColor.tealText(colorScheme)
        case .blue: AIContrastColor.primaryLinkText(colorScheme)
        case .purple: AIContrastColor.aiAccentText(colorScheme)
        default: .secondary
        }
        return PrismBadgePill(
            text: text,
            symbol: symbol,
            textColor: fg,
            bgTint: tint,
            monospacedDigits: monospaced
        )
    }
}

@MainActor
private final class AIMCPServerEditorState: ObservableObject {
    @Published var name = ""
    @Published var transport: AIMCPTransport = .stdio
    @Published var command = ""
    @Published var argsText = ""
    @Published var url = ""
    @Published var enabled = true
    @Published var localOnly = false
    @Published var selectedAgents: Set<String> = []
    @Published var secretKey = ""
    @Published var secretValue = ""
    @Published var secretScope = "env"
    @Published var isSaving = false

    static let fallbackTargetAgents: [(id: String, label: String)] = [
        ("claude", "Claude Code"),
        ("codex", "Codex"),
        ("antigravity", "Antigravity"),
        ("claude_desktop", "Claude Desktop"),
        ("cursor", "Cursor"),
        ("opencode", "OpenCode"),
        ("vscode", "VS Code"),
    ]

    func load(from existing: AIMCPServerRecord?) {
        guard let s = existing else { return }
        name = s.name
        transport = s.transport
        command = s.command ?? ""
        argsText = s.args.joined(separator: " ")
        url = s.url ?? ""
        enabled = s.enabled
        localOnly = s.localOnly
        selectedAgents = Set(s.agents)
    }
}

private struct AIMCPServerEditorSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    let existing: AIMCPServerRecord?
    @Binding var isPresented: Bool
    @StateObject private var st = AIMCPServerEditorState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(existing == nil ? L("新增 MCP 服务") : L("编辑 MCP 服务"))
                    .font(.headline)
                Spacer()
                Button(L("关闭")) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }

            HStack(spacing: 10) {
                TextField(L("服务名称"), text: $st.name).textFieldStyle(.roundedBorder)
                Picker("", selection: $st.transport) {
                    ForEach(AIMCPTransport.allCases) { t in
                        Text(t.title).tag(t)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 180)
            }

            if st.transport == .stdio {
                TextField(L("启动命令（如 npx / node / uvx）"), text: $st.command)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                TextField(L("参数（空格分隔）"), text: $st.argsText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            } else {
                TextField("https://example.com/mcp", text: $st.url)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }

            HStack(spacing: 18) {
                Toggle(L("启用"), isOn: $st.enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Toggle(L("仅本机（不同步）"), isOn: $st.localOnly)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L("目标同步工具")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                let agentOptions: [(id: String, label: String)] = controller.mcpWritableAgents.isEmpty
                    ? AIMCPServerEditorState.fallbackTargetAgents
                    : controller.mcpWritableAgents.map { ($0.id, $0.name) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130))], alignment: .leading, spacing: 4) {
                    ForEach(agentOptions, id: \.id) { opt in
                        Toggle(opt.label, isOn: Binding(
                            get: { st.selectedAgents.contains(opt.id) },
                            set: { if $0 { st.selectedAgents.insert(opt.id) } else { st.selectedAgents.remove(opt.id) } }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11.5))
                    }
                }
            }

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 6) {
                Text(L("新增密钥（默认存入 macOS Keychain，不写入注册表）"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Picker("", selection: $st.secretScope) {
                        Text("Env").tag("env")
                        Text("Header").tag("header")
                    }
                    .labelsHidden()
                    .frame(width: 82)
                    TextField(L("键名（如 GITHUB_TOKEN）"), text: $st.secretKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                    SecureField(L("密钥值（仅安全保存）"), text: $st.secretValue)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack {
                Spacer()
                Button(L("取消")) { isPresented = false }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("保存")) {
                    st.isSaving = true
                    var payload: [String: Any] = [
                        "name": st.name,
                        "transport": st.transport.rawValue,
                        "enabled": st.enabled,
                        "local_only": st.localOnly,
                        "agents": Array(st.selectedAgents).sorted(),
                    ]
                    if st.transport == .stdio {
                        payload["command"] = st.command
                        payload["args"] = st.argsText.split(separator: " ").map(String.init)
                    } else {
                        payload["url"] = st.url
                    }
                    let secrets: [(key: String, value: String, scope: String)] =
                        (!st.secretKey.isEmpty && !st.secretValue.isEmpty)
                        ? [(st.secretKey, st.secretValue, st.secretScope)]
                        : []
                    Task {
                        let ok = await controller.saveMCPServer(existingID: existing?.id, payload: payload, secretUpdates: secrets)
                        st.isSaving = false
                        if ok { isPresented = false }
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(st.isSaving || st.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 540)
        .background(palette.canvasBackground)
        .onAppear { st.load(from: existing) }
    }
}

private struct AIMCPConfigDiffSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let changedCount = controller.mcpSyncDiffs.filter { $0.hasChanges && $0.blockedError == nil }.count
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("同步前脱敏 Diff 预览"))
                        .font(.headline)
                    Text(L("所有密钥已掩码为 ••••••••；写入前自动备份至 data/backups/mcp/ 并执行语法校验。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("关闭")) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(controller.mcpSyncDiffs) { target in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(target.agentName) · \(target.format.uppercased())")
                                    .font(.system(size: 12, weight: .semibold))
                                Text(target.path)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if let err = target.blockedError {
                                    Text(err)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                                } else if !target.hasChanges {
                                    Text(L("无变更"))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if !target.diff.isEmpty {
                                ScrollView(.horizontal) {
                                    Text(verbatim: target.diff)
                                        .font(.system(size: 11, design: .monospaced))
                                        .textSelection(.enabled)
                                        .padding(10)
                                }
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.nestedCardFill))
                            }
                        }
                        SettingsCardDivider()
                    }
                }
            }
            .frame(maxHeight: 360)

            HStack {
                Spacer()
                Button(L("取消")) { isPresented = false }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("备份并写入配置")) {
                    Task {
                        if await controller.applyMCPSync() {
                            isPresented = false
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(controller.isSyncingMCP || changedCount == 0)
            }
        }
        .padding(20)
        .frame(width: 680)
        .background(palette.canvasBackground)
    }
}

private struct AIMCPBackupsSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("MCP 配置快照与回滚"))
                    .font(.headline)
                Spacer()
                Button(L("关闭")) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }

            if controller.mcpBackups.isEmpty {
                Text(L("暂无备份快照。首次执行「备份并写入配置」后将自动生成。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 24)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 6) {
                        ForEach(controller.mcpBackups) { bak in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(bak.agentID) · \(bak.createdAt.prefix(19))")
                                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                    Text(bak.targetPath)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(L("回滚至此快照")) {
                                    Task {
                                        if await controller.rollbackMCPBackup(bak) {
                                            isPresented = false
                                        }
                                    }
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.nestedCardFill))
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(palette.canvasBackground)
    }
}

private struct AIMCPProbeDetailSheet: View {
    let probe: AIMCPProbeResult
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("探测结果：%@", probe.serverID))
                    .font(.headline)
                Spacer()
                Button(L("关闭"), action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
            Text(L("延迟：%ld ms · 暴露工具：%ld 个", probe.latencyMs, probe.toolCount))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(probe.toolNames, id: \.self) { name in
                        Text(verbatim: "• \(name)")
                            .font(.system(size: 11.5, design: .monospaced))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .frame(maxHeight: 240)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.nestedCardFill))
        }
        .padding(20)
        .frame(width: 440)
        .background(palette.canvasBackground)
    }
}

private struct AIMCPOpenBotExportSheet: View {
    let export: AIMCPOpenBotExport
    let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("导出给 OpenBot：%@", export.name))
                    .font(.headline)
                Spacer()
                Button(L("关闭"), action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
            Text(L("已脱敏（敏感字段使用占位符），可复制下方提示词发给 OpenBot 执行导入。"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            ScrollView(.vertical) {
                Text(verbatim: export.prompt)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 220)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.nestedCardFill))
            HStack {
                Spacer()
                Button(L("复制导入提示词")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(export.prompt, forType: .string)
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(palette.canvasBackground)
    }
}

@MainActor
private final class AIMCPDeleteConfirmState: ObservableObject {
    @Published var removeFromAgents = true
}

private struct AIMCPDeleteConfirmSheet: View {
    let server: AIMCPServerRecord
    let onCancel: () -> Void
    let onConfirm: (Bool) -> Void
    @StateObject private var st = AIMCPDeleteConfirmState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "trash.fill")
                    .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                    .font(.system(size: 18))
                Text(L("确认删除 MCP 服务"))
                    .font(.headline)
            }

            Text(L("将从 PrismKit 统一注册表中删除「%@」，并移除其保存在钥匙串中的密钥。", server.name))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(L("同时从各 Agent 配置文件中移除（自动备份）"), isOn: $st.removeFromAgents)
                .toggleStyle(.switch)
                .controlSize(.small)

            if !server.agents.isEmpty {
                SettingsBanner(
                    tone: .warning,
                    symbol: "cable.connector.horizontal",
                    title: L("当前已分配工具"),
                    detail: server.agents.joined(separator: "、")
                )
            }

            Text(L("提示：启用上方开关后将扫描全部可写配置文件并无损移除匹配条目；OpenBot 与 Magpie 等只读来源不会自动修改。"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button(L("取消"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("确认删除")) {
                    onConfirm(st.removeFromAgents)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(palette.canvasBackground)
    }
}

private struct AIMCPDiscoveredDeleteConfirmSheet: View {
    let disc: AIMCPDiscoveredServer
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "trash.fill")
                    .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                    .font(.system(size: 18))
                Text(L("确认删除未纳管 MCP"))
                    .font(.headline)
            }

            Text(L("将先自动备份 %@ 配置文件并校验语法，然后无损移除「%@」。", disc.sourceLabel, disc.name))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button(L("取消"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("确认删除"), action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(palette.canvasBackground)
    }
}
