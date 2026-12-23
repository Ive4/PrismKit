// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AIAgentsSettingsUIState: ObservableObject {
    @Published var filter: AIAgentFilterTab = .all
    @Published var searchText = ""
    @Published var editingPathAgent: AIUnifiedAgentInfo?
    @Published var isAddCustomSheetPresented = false
    @Published var isOneClickSetupPresented = false
    @Published var pendingDeleteCustom: AIUnifiedAgentInfo?
}

struct AIAgentsSettingsView: View {
    @ObservedObject var controller: AIWorkbenchController
    let palette: SettingsPalette

    @StateObject private var ui = AIAgentsSettingsUIState()
    @Environment(\.colorScheme) private var colorScheme

    private var filteredAgents: [AIUnifiedAgentInfo] {
        let q = ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return controller.agents.filter { agent in
            if !q.isEmpty {
                let hit = agent.name.lowercased().contains(q)
                    || agent.id.lowercased().contains(q)
                    || (agent.skillsDir?.lowercased().contains(q) ?? false)
                    || (agent.mcpConfigPath?.lowercased().contains(q) ?? false)
                if !hit { return false }
            }
            switch ui.filter {
            case .all: return true
            case .enabled: return agent.enabled
            case .detected: return agent.detected
            }
        }
    }

    private var devToolAgents: [AIUnifiedAgentInfo] {
        filteredAgents.filter(\.isBuiltInTool)
    }

    private var openBotAgents: [AIUnifiedAgentInfo] {
        filteredAgents.filter(\.isOpenBotAgent)
    }

    private var projectAndCustomAgents: [AIUnifiedAgentInfo] {
        filteredAgents.filter { $0.isProject || $0.isCustom }
    }

    var body: some View {
        VStack(spacing: 12) {
            // 48pt single-row top bar
            HStack(spacing: 10) {
                PrismSegmentedControl(
                    items: AIAgentFilterTab.allCases,
                    selection: $ui.filter,
                    title: { $0.title },
                    equalWidth: false
                )

                Spacer(minLength: 8)

                SettingsStatusPill(
                    text: L("已启用 %ld / 共 %ld", controller.enabledAgentsCount, controller.agents.count),
                    symbol: "slider.horizontal.3",
                    tint: .indigo
                )

                Button {
                    Task { await controller.refreshAgents() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(HoverIconStyle(size: .toolbar))
                .disabled(controller.isLoadingAgents)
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

                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if controller.isLoadingAgents && controller.agents.isEmpty {
                                PrismSkeletonList(rowCount: 5)
                            } else if filteredAgents.isEmpty {
                                Text(L("暂无匹配的 Agent。可切换筛选条件或点击「添加自定义 Agent」。"))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .padding(20)
                            } else {
                                if !devToolAgents.isEmpty {
                                    groupHeader(L("开发工具"), count: devToolAgents.count)
                                    ForEach(Array(devToolAgents.enumerated()), id: \.element.id) { idx, agent in
                                        if idx > 0 { SettingsCardDivider() }
                                        agentRow(agent)
                                    }
                                }

                                if !openBotAgents.isEmpty {
                                    if !devToolAgents.isEmpty { SettingsCardDivider() }
                                    groupHeader(L("OpenBot 智能体"), count: openBotAgents.count)
                                    ForEach(Array(openBotAgents.enumerated()), id: \.element.id) { idx, agent in
                                        if idx > 0 { SettingsCardDivider() }
                                        agentRow(agent)
                                    }
                                }

                                if !projectAndCustomAgents.isEmpty {
                                    if !devToolAgents.isEmpty || !openBotAgents.isEmpty { SettingsCardDivider() }
                                    groupHeader(L("项目目录与自定义 Agent"), count: projectAndCustomAgents.count)
                                    ForEach(Array(projectAndCustomAgents.enumerated()), id: \.element.id) { idx, agent in
                                        if idx > 0 { SettingsCardDivider() }
                                        agentRow(agent)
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
        .sheet(item: $ui.editingPathAgent) { agent in
            AIAgentPathEditorSheet(
                controller: controller,
                agent: agent,
                onClose: { ui.editingPathAgent = nil }
            )
        }
        .sheet(isPresented: $ui.isAddCustomSheetPresented) {
            AICustomAgentEditorSheet(
                controller: controller,
                isPresented: $ui.isAddCustomSheetPresented
            )
        }
        .sheet(isPresented: $ui.isOneClickSetupPresented) {
            AIOneClickSetupSheet(
                controller: controller,
                isPresented: $ui.isOneClickSetupPresented
            )
        }
        .sheet(item: $ui.pendingDeleteCustom) { agent in
            AICustomAgentDeleteConfirmSheet(
                agent: agent,
                onCancel: { ui.pendingDeleteCustom = nil },
                onConfirm: {
                    Task {
                        if await controller.deleteCustomAgent(agent) {
                            ui.pendingDeleteCustom = nil
                        }
                    }
                }
            )
        }
        .onAppear {
            if controller.agents.isEmpty && !controller.isLoadingAgents {
                Task { await controller.refreshAgents() }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            PrismSearchField(text: $ui.searchText, placeholder: L("搜索 Agent 名称或配置路径…"))
                .frame(maxWidth: 260)

            Spacer(minLength: 8)

            Button(L("仅启用已检测")) {
                Task { await controller.applyAgentsPreset("detected_only") }
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)

            Button(L("添加自定义 Agent")) {
                ui.isAddCustomSheetPresented = true
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)

            Button(L("一键配置 Skill 与 MCP")) {
                ui.isOneClickSetupPresented = true
            }
            .buttonStyle(.borderedProminent)
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
            .disabled(controller.isRunningOneClickSetup || controller.enabledAgentsCount == 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func groupHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("(\(count))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(palette.nestedCardFill)
    }

    private func agentRow(_ agent: AIUnifiedAgentInfo) -> some View {
        let canSetupSkills = agent.supportsSkills && !agent.skillsIsSSOT && !agent.skillsReadonly
        let canSetupMCP = agent.supportsMCP && !agent.mcpReadonly
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Circle()
                    .fill(agent.detected ? Color.green : Color.secondary.opacity(0.35))
                    .frame(width: 7.5, height: 7.5)
                    .help(agent.detected ? L("已检测到") : L("未检测到"))

                Text(agent.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)

                if agent.supportsSkills {
                    PrismBadgePill(
                        text: agent.skillsIsSSOT ? "SSOT" : "Skill",
                        textColor: agent.skillsIsSSOT
                            ? AIContrastColor.aiAccentText(colorScheme)
                            : AIContrastColor.primaryLinkText(colorScheme),
                        bgTint: agent.skillsIsSSOT ? .purple : .blue
                    )
                }
                if agent.supportsMCP {
                    PrismBadgePill(
                        text: "MCP",
                        textColor: AIContrastColor.tealText(colorScheme),
                        bgTint: .teal
                    )
                }

                Text(statsText(for: agent))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if agent.supportsSkills && !agent.skillsIsSSOT && !agent.skillsReadonly {
                    Menu(agent.skillsMode.title) {
                        Button(L("软链")) {
                            Task { await controller.setAgentSkillsMode(agent, mode: .symlink) }
                        }
                        Button(L("拷贝")) {
                            Task { await controller.setAgentSkillsMode(agent, mode: .copy) }
                        }
                    }
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .fixedSize()
                }

                if canSetupSkills || canSetupMCP {
                    Menu(L("一键配置")) {
                        if canSetupSkills {
                            Button(L("部署全部 Skill")) {
                                Task { _ = await controller.runOneClickSetup(agentIDs: [agent.id], applySkills: true, applyMCP: false) }
                            }
                        }
                        if canSetupMCP {
                            Button(L("配置全部 MCP")) {
                                Task { _ = await controller.runOneClickSetup(agentIDs: [agent.id], applySkills: false, applyMCP: true) }
                            }
                        }
                        if canSetupSkills && canSetupMCP {
                            Divider()
                            Button(L("全部配置")) {
                                Task { _ = await controller.runOneClickSetup(agentIDs: [agent.id], applySkills: true, applyMCP: true) }
                            }
                        }
                    }
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .fixedSize()
                    .disabled(controller.isRunningOneClickSetup)
                }

                Button(L("路径")) {
                    ui.editingPathAgent = agent
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)

                if agent.isCustom {
                    Button {
                        ui.pendingDeleteCustom = agent
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(color: .red, size: .row))
                    .help(L("移除自定义 Agent"))
                    .accessibilityLabel(L("移除自定义 Agent"))
                }

                Toggle("", isOn: Binding(
                    get: { agent.enabled },
                    set: { enabled in
                        Task { await controller.setAgentEnabled(agent, enabled: enabled) }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(agent.enabled ? L("停用此 Agent") : L("启用此 Agent"))
                .accessibilityLabel(agent.enabled ? L("停用此 Agent") : L("启用此 Agent"))
            }

            VStack(alignment: .leading, spacing: 2) {
                if let sd = agent.skillsDir {
                    Text("Skill: \(sd)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let mp = agent.mcpConfigPath {
                    let fmt = agent.mcpFormat.map { " (\($0))" } ?? ""
                    Text("MCP: \(mp)\(fmt)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9.5)
        .opacity(agent.enabled ? 1.0 : 0.62)
    }

    private func statsText(for agent: AIUnifiedAgentInfo) -> String {
        var parts: [String] = []
        if agent.supportsSkills {
            parts.append(L("Skill %ld", agent.deployedSkillCount))
        }
        if agent.supportsMCP {
            parts.append(L("MCP %ld", agent.configuredMCPCount))
        }
        return parts.joined(separator: " · ")
    }
}

@MainActor
private final class AIAgentPathEditorState: ObservableObject {
    @Published var skillsDir = ""
    @Published var mcpPath = ""
    @Published var isSaving = false
}

private struct AIAgentPathEditorSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    let agent: AIUnifiedAgentInfo
    let onClose: () -> Void
    @StateObject private var st = AIAgentPathEditorState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("编辑路径：%@", agent.name))
                    .font(.headline)
                Spacer()
                Button(L("关闭"), action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }

            if agent.supportsSkills {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("Skills 目录（留空恢复默认）"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        TextField(agent.defaultSkillsDir ?? "~/.tool/skills", text: $st.skillsDir)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                        Button(L("选择…")) {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.showsHiddenFiles = true
                            if panel.runModal() == .OK, let url = panel.url {
                                st.skillsDir = url.path
                            }
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
            }

            if agent.supportsMCP {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("MCP 配置文件路径（留空恢复默认）"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        TextField(agent.defaultMCPConfigPath ?? "~/.tool/mcp.json", text: $st.mcpPath)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                        Button(L("选择…")) {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = false
                            panel.canChooseFiles = true
                            panel.showsHiddenFiles = true
                            if panel.runModal() == .OK, let url = panel.url {
                                st.mcpPath = url.path
                            }
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
            }

            HStack {
                Button(L("恢复默认")) {
                    st.skillsDir = ""
                    st.mcpPath = ""
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                Spacer()
                Button(L("取消"), action: onClose)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("保存")) {
                    st.isSaving = true
                    Task {
                        let ok = await controller.updateAgentCustomPaths(
                            agent,
                            skillsDir: agent.supportsSkills ? st.skillsDir : nil,
                            mcpConfigPath: agent.supportsMCP ? st.mcpPath : nil
                        )
                        st.isSaving = false
                        if ok { onClose() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(st.isSaving)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(palette.canvasBackground)
        .onAppear {
            if let cur = agent.skillsDir, cur != agent.defaultSkillsDir {
                st.skillsDir = cur
            }
            if let cur = agent.mcpConfigPath, cur != agent.defaultMCPConfigPath {
                st.mcpPath = cur
            }
        }
    }
}

@MainActor
private final class AICustomAgentEditorState: ObservableObject {
    @Published var name = ""
    @Published var skillsDir = ""
    @Published var mcpPath = ""
    @Published var mcpFormat = "claude_json"
    @Published var deployMode: AISkillDeployMode = .symlink
    @Published var isSaving = false
}

private struct AICustomAgentEditorSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool
    @StateObject private var st = AICustomAgentEditorState()
    @Environment(\.colorScheme) private var colorScheme

    private let formats: [(id: String, label: String)] = [
        ("claude_json", "JSON (mcpServers)"),
        ("codex_toml", "TOML (mcp_servers)"),
        ("opencode_json", "OpenCode JSON (mcp)"),
        ("vscode_jsonc", "VS Code JSONC (servers)"),
    ]

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let canSave = !st.name.trimmingCharacters(in: .whitespaces).isEmpty
            && (!st.skillsDir.trimmingCharacters(in: .whitespaces).isEmpty || !st.mcpPath.trimmingCharacters(in: .whitespaces).isEmpty)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("添加自定义 Agent"))
                    .font(.headline)
                Spacer()
                Button(L("关闭")) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }

            TextField(L("Agent 名称（如 Windsurf / Cline）"), text: $st.name)
                .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 4) {
                Text(L("Skills 目录（可选）"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("~/.my-agent/skills", text: $st.skillsDir)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                    Button(L("选择…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.showsHiddenFiles = true
                        if panel.runModal() == .OK, let url = panel.url {
                            st.skillsDir = url.path
                        }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L("MCP 配置文件（可选）"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("~/.my-agent/mcp.json", text: $st.mcpPath)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                    Button(L("选择…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = false
                        panel.canChooseFiles = true
                        panel.showsHiddenFiles = true
                        if panel.runModal() == .OK, let url = panel.url {
                            st.mcpPath = url.path
                        }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("MCP 配置格式"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $st.mcpFormat) {
                        ForEach(formats, id: \.id) { f in
                            Text(f.label).tag(f.id)
                        }
                    }
                    .labelsHidden()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Skill 部署方式"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $st.deployMode) {
                        ForEach(AISkillDeployMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    }
                    .labelsHidden()
                }
            }

            HStack {
                Spacer()
                Button(L("取消")) { isPresented = false }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("添加")) {
                    st.isSaving = true
                    Task {
                        let ok = await controller.createCustomAgent(
                            name: st.name,
                            skillsDir: st.skillsDir.isEmpty ? nil : st.skillsDir,
                            mcpConfigPath: st.mcpPath.isEmpty ? nil : st.mcpPath,
                            mcpFormat: st.mcpFormat,
                            deployMode: st.deployMode
                        )
                        st.isSaving = false
                        if ok { isPresented = false }
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(st.isSaving || !canSave)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(palette.canvasBackground)
    }
}

@MainActor
private final class AIOneClickSetupState: ObservableObject {
    @Published var applySkills = true
    @Published var applyMCP = true
    @Published var selectedAgentIDs: Set<String> = []
}

private struct AIOneClickSetupSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool
    @StateObject private var st = AIOneClickSetupState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let enabledAgents = controller.agents.filter(\.enabled)
        let canRun = !st.selectedAgentIDs.isEmpty && (st.applySkills || st.applyMCP)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("一键配置 Skill 与 MCP"))
                    .font(.headline)
                Spacer()
                Button(L("关闭")) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }

            Text(L("将全部未暂停的中央库 Skill 部署到目标 Agent，并自动备份同步全部已启用的 MCP 服务。"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            HStack(spacing: 18) {
                Toggle(L("部署全部 Skill"), isOn: $st.applySkills)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Toggle(L("同步全部 MCP（自动备份）"), isOn: $st.applyMCP)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L("目标已启用 Agent（%ld）", enabledAgents.count))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(enabledAgents) { agent in
                            Toggle(isOn: Binding(
                                get: { st.selectedAgentIDs.contains(agent.id) },
                                set: { if $0 { st.selectedAgentIDs.insert(agent.id) } else { st.selectedAgentIDs.remove(agent.id) } }
                            )) {
                                HStack(spacing: 6) {
                                    Text(agent.name).font(.system(size: 12, weight: .medium))
                                    if agent.supportsSkills {
                                        Text(agent.skillsIsSSOT ? "SSOT" : "Skill")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    if agent.supportsMCP {
                                        Text("MCP")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.nestedCardFill))
            }

            HStack {
                Spacer()
                Button(L("取消")) { isPresented = false }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                Button(L("开始一键配置")) {
                    Task {
                        let ok = await controller.runOneClickSetup(
                            agentIDs: Array(st.selectedAgentIDs),
                            applySkills: st.applySkills,
                            applyMCP: st.applyMCP
                        )
                        if ok { isPresented = false }
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(controller.isRunningOneClickSetup || !canRun)
            }
        }
        .padding(20)
        .frame(width: 500)
        .background(palette.canvasBackground)
        .onAppear {
            st.selectedAgentIDs = Set(enabledAgents.map(\.id))
        }
    }
}

private struct AICustomAgentDeleteConfirmSheet: View {
    let agent: AIUnifiedAgentInfo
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
                Text(L("移除自定义 Agent"))
                    .font(.headline)
            }

            Text(L("仅移除 PrismKit 中的「%@」配置记录，绝不会删除磁盘上的任何目录或配置文件。", agent.name))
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
                Button(L("确认移除"), action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(palette.canvasBackground)
    }
}
