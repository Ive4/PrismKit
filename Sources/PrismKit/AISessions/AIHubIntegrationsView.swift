// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct AIHubIntegrationsView: View {
    @ObservedObject var sessionController: AISessionController
    @Binding var sessionConfig: AISessionConfig
    @ObservedObject var memoryController: AIMemoryController
    @Binding var memoryConfig: AIMemoryConfig
    let onGoToDevices: () -> Void
    var onOpenRunnerSettings: (() -> Void)? = nil

    private var activePort: Int {
        sessionController.gatewayBoundPort > 0 ? sessionController.gatewayBoundPort : sessionConfig.gatewayPort
    }

    private var gatewayURLString: String {
        "http://127.0.0.1:\(activePort)"
    }

    private var enabledRemoteCount: Int {
        sessionConfig.pairedNodes.filter(\.enabled).count
    }

    private var offlineRemoteCount: Int {
        sessionConfig.pairedNodes.filter { $0.enabled && sessionController.nodeStates[$0.nodeID]?.connectionStatus == .offline }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AIHubPageHeader(
                title: L("接入"),
                subtitle: L("让 Agent 和脚本读取你的会话与记忆 · 只监听本机回环地址")
            )

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    if !sessionController.gatewayRunning {
                        AIHubBanner(
                            tone: .check,
                            symbol: "exclamationmark.triangle",
                            title: L("本地检索网关未开启"),
                            subtitle: L("Agent 调用 prism-sessions / prism-memory 时会回退为直接读库，跨设备实时查询不可用。")
                        ) {
                            Button(L("启动网关")) {
                                sessionController.setGatewayManuallyRunning(true)
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }
                    }

                    gatewayCard
                    cliToolsCard
                    skillsCard
                    tryItCard
                }
                .padding(.horizontal, 28)
                .padding(.top, 2)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(PrismColors.surfaceBase)
        .onAppear {
            sessionController.refreshInstallStatus()
            memoryController.refreshInstallStatus()
        }
    }

    // MARK: - Loopback Gateway Card

    private var gatewayCard: some View {
        let on = sessionController.gatewayRunning
        return AIHubCard {
            AIHubCardHeader(title: L("本地检索网关")) {
                PrismBadgePill(
                    text: on ? L("运行中") : L("未开启"),
                    symbol: "circle.fill",
                    textColor: on ? PrismColors.statusSafeText : PrismColors.statusNeutralText,
                    bgTint: on ? .green : .secondary
                )
            }

            HStack(alignment: .center, spacing: PrismSpacing.medium) {
                HStack(spacing: 4) {
                    Text(verbatim: gatewayURLString)
                        .font(PrismTypography.monospaced(12.5))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                    Button {
                        AIHubFormatter.copy(gatewayURLString)
                        sessionController.showToast(L("已复制网关地址"), symbol: "doc.on.doc")
                    } label: {
                        HoverReader { hovering in
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11))
                                .foregroundStyle(hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                                .frame(width: 24, height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                        .fill(hovering ? PrismColors.fillSecondaryHover : Color.clear)
                                )
                        }
                    }
                    .buttonStyle(.plain)
                    .help(L("复制网关地址"))
                    .accessibilityLabel(L("复制网关地址"))
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .padding(.vertical, 4)
                .background(Capsule(style: .continuous).fill(PrismColors.fillSecondary))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 12) {
                        securityFact(L("仅回环访问"))
                        securityFact(L("拦截跨域 POST"))
                        securityFact(L("查询前 1.5s 并发刷新远端"))
                    }
                    if let err = sessionController.gatewayError, !err.isEmpty, !on {
                        Text(err)
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.statusDangerText)
                            .lineLimit(2)
                    } else if enabledRemoteCount > 0 && offlineRemoteCount > 0 {
                        Text(L("%ld 台远端设备离线 · 将返回本地缓存", offlineRemoteCount))
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 4) {
                    if on {
                        Button(L("重启")) {
                            sessionController.setGatewayManuallyRunning(false)
                            sessionController.setGatewayManuallyRunning(true)
                            sessionController.showToast(L("网关已重启"), symbol: "arrow.clockwise")
                        }
                        .buttonStyle(.prism(.quiet, size: .small))

                        Button(L("停止")) {
                            sessionController.setGatewayManuallyRunning(false)
                            sessionController.showToast(L("检索网关已停止"), symbol: "stop.circle")
                        }
                        .buttonStyle(.prism(.quiet, size: .small))
                    } else {
                        Button(L("启动网关")) {
                            sessionController.setGatewayManuallyRunning(true)
                        }
                        .buttonStyle(.prism(.primary, size: .small))
                    }
                }
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, 14)
        }
    }

    private func securityFact(_ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(PrismColors.statusSafeText)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(PrismColors.textSecondary)
                .lineLimit(1)
        }
    }

    // MARK: - CLI Tools Card

    private var cliToolsCard: some View {
        let statuses = memoryController.cliStatuses
        return AIHubCard {
            AIHubCardHeader(title: L("命令行工具"), subtitle: L("零 MCP 常驻开销")) {
                Button {
                    Task {
                        await memoryController.installAllSkillsAndCLIsAsync()
                        sessionController.refreshInstallStatus()
                    }
                } label: {
                    if memoryController.installingIntegrationTarget == .all {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini).scaleEffect(0.75)
                            Text(L("安装中…"))
                        }
                    } else {
                        Text(L("全部重新安装"))
                    }
                }
                .buttonStyle(.prism(.quiet, size: .small))
                .disabled(memoryController.isInstallingIntegrations)
            }

            if statuses.isEmpty {
                cliRow(
                    name: "prism-sessions",
                    description: L("会话 digest / outline / excerpt / handoff"),
                    path: "~/.local/bin/prism-sessions",
                    installed: sessionController.cliInstalled,
                    version: ""
                )
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                cliRow(
                    name: "prism-memory",
                    description: L("记忆 context / search / propose / lint / verify-vault"),
                    path: "~/.local/bin/prism-memory",
                    installed: memoryController.cliInstalled,
                    version: ""
                )
            } else {
                ForEach(Array(statuses.enumerated()), id: \.element.id) { idx, cli in
                    if idx > 0 {
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    }
                    let desc = cli.name == "prism-sessions"
                        ? L("会话 digest / outline / excerpt / handoff")
                        : L("记忆 context / search / propose / lint / verify-vault")
                    cliRow(
                        name: cli.name,
                        description: desc,
                        path: AIHubFormatter.abbreviatePath(cli.path),
                        installed: cli.installed,
                        version: cli.version
                    )
                }
            }
        }
    }

    private func cliRow(name: String, description: String, path: String, installed: Bool, version: String) -> some View {
        let badgeText = installed
            ? (version.isEmpty ? L("已安装") : L("已安装 v%@", version))
            : L("未安装")
        return HStack(spacing: PrismSpacing.small) {
            AIHubOSIconBox(symbol: "terminal", size: .small)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(PrismTypography.monospaced(12.5, weight: .medium))
                    .foregroundStyle(PrismColors.textPrimary)
                Text(description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(PrismColors.textTertiary)
                    .lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Text(verbatim: path)
                .font(PrismTypography.monospaced(11))
                .foregroundStyle(PrismColors.textTertiary)
                .lineLimit(1)

            PrismBadgePill(
                text: badgeText,
                textColor: installed ? PrismColors.statusSafeText : PrismColors.statusCheckText,
                bgTint: installed ? .green : .orange,
                density: .compact
            )
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, 10)
    }

    // MARK: - Agent Skills Card

    private var skillsCard: some View {
        let overviews = memoryController.skillOverviews
        let wikiStatus = memoryController.wikiSkillStatus
        let activeWiki = wikiStatus.activeSkill
        let wikiBadge: String = {
            if let activeWiki {
                return activeWiki.isCustom ? L("自定义") : L("已同步")
            }
            return wikiStatus.vaultConfigured ? L("未同步") : L("未配置 Vault")
        }()

        return AIHubCard {
            AIHubCardHeader(title: "Agent Skills", subtitle: L("渐进式披露：会话 Skill 全局安装，Wiki Skill 按 Vault 项目级管理"))

            if overviews.isEmpty {
                let locs = checkSkillPaths(name: "ai-session-digest")
                skillRow(
                    name: "ai-session-digest",
                    locations: locs,
                    allUpToDate: locs.allSatisfy(\.exists),
                    isUpdating: memoryController.installingIntegrationTarget == .sessionSkill,
                    updateDisabled: memoryController.isInstallingIntegrations,
                    onUpdate: {
                        Task {
                            await memoryController.installSessionSkillAsync()
                            sessionController.refreshInstallStatus()
                        }
                    }
                )
            } else {
                ForEach(Array(overviews.enumerated()), id: \.element.id) { idx, overview in
                    if idx > 0 {
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    }
                    let locs = overview.directories.map {
                        SkillLocationStatus(
                            id: $0.id,
                            label: $0.displayDir,
                            exists: $0.installed,
                            upToDate: $0.upToDate
                        )
                    }
                    skillRow(
                        name: overview.skillName,
                        locations: locs,
                        allUpToDate: overview.allUpToDate,
                        isUpdating: memoryController.installingIntegrationTarget == .sessionSkill,
                        updateDisabled: memoryController.isInstallingIntegrations,
                        onUpdate: {
                            Task {
                                await memoryController.installSessionSkillAsync()
                                sessionController.refreshInstallStatus()
                            }
                        }
                    )
                }
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            HStack(spacing: PrismSpacing.small) {
                AIHubOSIconBox(symbol: "book.closed", size: .small)

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: activeWiki?.name ?? L("Wiki 整理 Skill（项目级）"))
                        .font(PrismTypography.monospaced(12.5, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)

                    Text(
                        activeWiki != nil
                            ? (activeWiki?.isCustom == true
                                ? L("自定义 · %@", activeWiki?.relativePath ?? "")
                                : L("Vault 项目级 · %@", activeWiki?.relativePath ?? ""))
                            : L("来源：%@ · 点击同步写入 <vault>/.agents/skills/", wikiStatus.configuredSource)
                    )
                    .font(PrismTypography.monospaced(11))
                    .foregroundStyle(PrismColors.textTertiary)
                    .lineLimit(1)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                PrismBadgePill(
                    text: wikiBadge,
                    textColor: activeWiki != nil ? PrismColors.statusSafeText : PrismColors.statusCheckText,
                    bgTint: activeWiki != nil ? .green : .orange,
                    density: .compact
                )

                Button {
                    Task { await memoryController.syncWikiSkillFromRepo() }
                } label: {
                    if memoryController.wikiSkillOperation == .syncing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text(L("同步"))
                    }
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(memoryController.isSyncingWikiSkill || !wikiStatus.vaultConfigured)

                if let onOpenRunnerSettings {
                    Button(L("配置 ›")) {
                        onOpenRunnerSettings()
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }
            }
            .padding(.horizontal, PrismSpacing.medium)
            .padding(.vertical, 10)
        }
    }

    private struct SkillLocationStatus: Identifiable {
        let id: String
        let label: String
        let exists: Bool
        var upToDate: Bool = true
    }

    private func checkSkillPaths(name: String) -> [SkillLocationStatus] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let dirs = [
            "~/.agents/skills",
            "~/.gemini/config/skills",
        ]
        return dirs.map { short in
            let expanded = short.replacingOccurrences(of: "~", with: home)
            let skillFile = ((expanded as NSString).appendingPathComponent(name) as NSString).appendingPathComponent("SKILL.md")
            let exists = fm.fileExists(atPath: skillFile)
            return SkillLocationStatus(id: "\(name)|\(short)", label: short, exists: exists, upToDate: exists)
        }
    }

    private func skillRow(
        name: String,
        locations: [SkillLocationStatus],
        allUpToDate: Bool,
        isUpdating: Bool = false,
        updateDisabled: Bool = false,
        onUpdate: @escaping () -> Void
    ) -> some View {
        HStack(spacing: PrismSpacing.small) {
            AIHubOSIconBox(symbol: "sparkles", size: .small)

            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: name)
                    .font(PrismTypography.monospaced(12.5, weight: .medium))
                    .foregroundStyle(PrismColors.textPrimary)

                HStack(spacing: 12) {
                    ForEach(locations) { loc in
                        let ok = loc.exists && loc.upToDate
                        let statusSuffix = !loc.exists ? L("未安装") : (loc.upToDate ? "" : L("旧版本"))
                        HStack(spacing: 4) {
                            Image(systemName: ok ? "checkmark" : "exclamationmark.triangle")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(ok ? PrismColors.statusSafeText : PrismColors.statusCheckText)
                            Text(verbatim: statusSuffix.isEmpty ? loc.label : "\(loc.label) · \(statusSuffix)")
                                .font(PrismTypography.monospaced(11))
                                .foregroundStyle(ok ? PrismColors.textSecondary : PrismColors.statusCheckText)
                        }
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if allUpToDate {
                PrismBadgePill(
                    text: L("最新"),
                    textColor: PrismColors.statusSafeText,
                    bgTint: .green,
                    density: .compact
                )
            } else {
                Button {
                    onUpdate()
                } label: {
                    if isUpdating {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini).scaleEffect(0.75)
                            Text(L("更新中…"))
                        }
                    } else {
                        Text(L("更新"))
                    }
                }
                .buttonStyle(.prism(.secondary, size: .small))
                .disabled(updateDisabled)
            }
        }
        .padding(.horizontal, PrismSpacing.medium)
        .padding(.vertical, 10)
    }

    // MARK: - Try-It Commands Card

    private var tryItCard: some View {
        let projectArg = memoryConfig.vaultPath.isEmpty ? "PrismKit" : (URL(fileURLWithPath: memoryConfig.vaultPath).lastPathComponent)
        let rows: [(String, String)] = [
            ("prism-sessions digest \"\(L("多主同步"))\" --days 7 --json", L("L1 摘要")),
            ("prism-sessions handoff <global_id> --last-turns 6", L("L3 接力")),
            ("prism-memory context --project \(projectArg) --max-chars 6000", L("L0 上下文")),
            ("prism-memory propose --kind decision --title \"…\" --content \"…\"", L("投递收件箱")),
        ]
        return AIHubCard {
            AIHubCardHeader(title: L("试一试"))
            ForEach(Array(rows.enumerated()), id: \.offset) { idx, entry in
                if idx > 0 {
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                }
                HStack(spacing: PrismSpacing.small) {
                    Text(verbatim: entry.0)
                        .font(PrismTypography.monospaced(11.5))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .textSelection(.enabled)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    Text(entry.1)
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)

                    Button {
                        AIHubFormatter.copy(entry.0)
                        sessionController.showToast(L("已复制命令"), symbol: "doc.on.doc")
                    } label: {
                        HoverReader { hovering in
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11))
                                .foregroundStyle(hovering ? PrismColors.textPrimary : PrismColors.textSecondary)
                                .frame(width: 24, height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                        .fill(hovering ? PrismColors.fillSecondaryHover : Color.clear)
                                )
                        }
                    }
                    .buttonStyle(.plain)
                    .help(L("复制命令"))
                    .accessibilityLabel(L("复制命令"))
                }
                .padding(.leading, PrismSpacing.medium)
                .padding(.trailing, 10)
                .padding(.vertical, 8)
            }
        }
    }
}
