// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class AICenterSyncSheetState: ObservableObject {
    @Published var showDevices = false
    @Published var showPairing = false
    @Published var showAudit = false
    @Published var showRenameDevice = false
    @Published var renameDraft = ""
    @Published var showConfirmPanicLock = false
}

struct AICenterSettingsView: View {
    @Binding var config: AICenterConfig
    @ObservedObject var controller: AIWorkbenchController
    @ObservedObject var configStore: ConfigStore
    let otherShortcuts: [WinShortcut]
    @EnvironmentObject private var selection: SettingsSelection
    @StateObject private var syncUI = AICenterSyncSheetState()
    @Environment(\.colorScheme) private var colorScheme

    private var statusColor: Color {
        switch controller.unifiedStatus {
        case .runningManaged: .green
        case .attachedExternal: .teal
        case .ollamaNotInstalled, .ollamaStopped: .orange
        case .error, .coreUnavailable: .red
        case .bootingCore, .ollamaStarting: .blue
        }
    }

    var body: some View {
        SettingsScrollPage(
            tab: .aiCenter,
            subtitle: L("管理本机 Ollama 模型、多源下载、记忆与扩展能力"),
            heroAnchor: .aiCenterEnabled
        ) {
            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("启用 AI 中心"))
        } content: {
            SettingsCard(title: L("工作台与快捷键")) {
                SettingsRow(
                    symbol: "cpu.fill",
                    symbolColor: .purple,
                    title: L("AI 工作台"),
                    subtitle: L("管理本地模型、试聊测速与后续 Skill/MCP/记忆")
                ) {
                    HStack(spacing: 8) {
                        Button(L("Agent 设置")) {
                            AIWorkbenchWindowController.shared.show(domain: .agents)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)

                        Button(L("探索与下载")) {
                            AIWorkbenchWindowController.shared.show(domain: .localModels, segment: .explore)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)

                        Button(L("打开 AI 工作台…")) {
                            AIWorkbenchWindowController.shared.show(domain: .localModels, segment: .hub)
                        }
                        .buttonStyle(.borderedProminent)
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "keyboard",
                    title: L("打开 AI 工作台快捷键"),
                    subtitle: L("可选，自动检测全应用快捷键冲突"),
                    shortcut: $config.openShortcut
                ) { value in
                    if otherShortcuts.contains(value) {
                        return L("该快捷键已被其他功能占用，请换一组快捷键。")
                    }
                    if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                        return L("请使用带修饰键的组合或功能键。")
                    }
                    return nil
                }
                .settingsAnchor(.aiCenterShortcut)
            }
            .disabled(!config.enabled)

            SettingsCard(
                title: L("Ollama 服务与路径"),
                footer: L("提示：建议仅安装 Homebrew 版 ollama CLI，避免与官方 Ollama.app 争抢 11434 端口。")
            ) {
                SettingsRow(
                    symbol: "terminal.fill",
                    symbolColor: statusColor,
                    title: L("Ollama CLI 状态"),
                    subtitle: controller.runtimeStatus?.cliPath ?? L("点击右侧检测本机环境")
                ) {
                    HStack(spacing: 8) {
                        SettingsStatusPill(
                            text: controller.unifiedStatus.shortLabel,
                            dotColor: statusColor,
                            tint: statusColor
                        )
                        Button(L("重新检测")) {
                            controller.ensureStarted()
                            Task { await controller.refreshAll() }
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
                .settingsAnchor(.aiCenterEngine)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "folder",
                    symbolColor: .secondary,
                    title: L("自定义 ollama 路径（可选）"),
                    subtitle: config.customOllamaPath.isEmpty ? L("留空则自动探测 Homebrew 与本机 PATH") : config.customOllamaPath
                ) {
                    HStack(spacing: 6) {
                        if !config.customOllamaPath.isEmpty {
                            Button(L("清除")) {
                                config.customOllamaPath = ""
                                Task { await controller.pushRuntimeConfigToCore() }
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                        Button(L("选择…")) {
                            let panel = NSOpenPanel()
                            panel.title = L("选择 ollama 可执行文件")
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = false
                            panel.showsHiddenFiles = true
                            if panel.runModal() == .OK, let url = panel.url {
                                config.customOllamaPath = url.path
                                Task {
                                    await controller.pushRuntimeConfigToCore()
                                    await controller.refreshAll()
                                }
                            }
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "bolt.fill",
                    symbolColor: .blue,
                    title: L("打开工作台时自动启动服务"),
                    subtitle: L("关闭时保持按需手动启动，零后台占用"),
                    isOn: $config.autoStartOllama
                )
                .onChange(of: config.autoStartOllama) {
                    Task { await controller.pushRuntimeConfigToCore() }
                }

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "power",
                    symbolColor: .orange,
                    title: L("退出 PrismKit 时停止托管服务"),
                    subtitle: L("仅影响 PrismKit 自己启动的实例，绝不关闭外部服务"),
                    isOn: $config.stopManagedOnQuit
                )
                .onChange(of: config.stopManagedOnQuit) {
                    Task { await controller.pushRuntimeConfigToCore() }
                }

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "clock",
                    symbolColor: .secondary,
                    title: L("模型空闲自动卸载（OLLAMA_KEEP_ALIVE）"),
                    subtitle: L("仅对 PrismKit 托管启动的实例生效"),
                    selection: $config.keepAlive
                ) {
                    ForEach(AIKeepAliveOption.allCases) { opt in
                        Text(opt.title).tag(opt)
                    }
                }
                .onChange(of: config.keepAlive) {
                    Task { await controller.pushRuntimeConfigToCore() }
                }
            }
            .disabled(!config.enabled)

            SettingsCard(title: L("下载镜像与跨模块联动")) {
                SettingsRow(
                    symbol: "globe",
                    symbolColor: .teal,
                    title: L("Hugging Face 默认下载源"),
                    subtitle: config.hfMirrorMode == .hfMirror ? "https://hf-mirror.com" : (config.hfMirrorMode == .official ? "https://huggingface.co" : config.customHFMirrorURL)
                ) {
                    Picker("", selection: $config.hfMirrorMode) {
                        ForEach(AIHFMirrorMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                    .onChange(of: config.hfMirrorMode) {
                        Task { await controller.pushRuntimeConfigToCore() }
                    }
                }
                .settingsAnchor(.aiCenterMirrors)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "waveform.and.mic",
                    symbolColor: .teal,
                    title: L("语音输入润色默认模型"),
                    subtitle: configStore.config.voiceInput.aiPolishModelID.isEmpty ? L("未绑定") : configStore.config.voiceInput.aiPolishModelID
                ) {
                    Button(L("前往…")) {
                        selection.reveal(.voiceInputAIPolish, in: .voiceInput)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "character.book.closed.fill",
                    symbolColor: .indigo,
                    title: L("划词翻译本地模型"),
                    subtitle: configStore.config.translation.provider == .openAI && !configStore.config.translation.openAIModel.isEmpty
                        ? configStore.config.translation.openAIModel
                        : L("未绑定")
                ) {
                    Button(L("前往…")) {
                        selection.reveal(.translationProvider, in: .translation)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .disabled(!config.enabled)

            SettingsCard(title: L("局域网安全同步")) {
                SettingsRow(
                    symbol: "arrow.left.arrow.right",
                    symbolColor: .blue,
                    title: L("启用局域网安全同步"),
                    subtitle: L("同网端到端加密同步「记忆」与「会话」（与跨设备剪贴板共享独立），不经过任何云端")
                ) {
                    HStack(spacing: 8) {
                        if controller.syncStatus?.enabled == false {
                            SettingsStatusPill(
                                text: L("未开启"),
                                dotColor: .secondary,
                                tint: .secondary
                            )
                        }
                        Toggle("", isOn: Binding(
                            get: { controller.syncStatus?.enabled ?? false },
                            set: { val in
                                Task { await controller.updateSyncSettings(["enabled": val]) }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityLabel(L("启用局域网安全同步"))
                    }
                }
                .settingsAnchor(.aiCenterLanSync)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "lock.shield.fill",
                    symbolColor: (controller.syncStatus?.enabled == true) ? .green : .secondary,
                    title: L("零信任网络防护（永久开启）"),
                    subtitle: L("永远不信任任何网络：零广播隐身 · 隐身敲门静默丢弃 · TLS 1.3 + 双层加密填充 · 强制 128 位配对")
                ) {
                    let active = controller.syncStatus?.enabled == true
                    SettingsStatusPill(
                        text: active ? L("零信任隐身") : L("未开启"),
                        dotColor: active ? .green : .secondary,
                        tint: active ? .green : .secondary
                    )
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "laptopcomputer",
                    symbolColor: .secondary,
                    title: L("本机设备名"),
                    subtitle: controller.syncStatus?.deviceName ?? Host.current().localizedName ?? "Mac"
                ) {
                    Button(L("改名")) {
                        syncUI.renameDraft = controller.syncStatus?.deviceName ?? ""
                        syncUI.showRenameDevice = true
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "person.2.fill",
                    symbolColor: .indigo,
                    title: L("已配对设备（%ld）", controller.syncPeers.count),
                    subtitle: controller.syncPeers.isEmpty
                        ? L("尚未配对任何局域网设备")
                        : controller.syncPeers.prefix(2).map { "\($0.deviceName) (\($0.status == "online" ? L("在线") : L("离线")))" }.joined(separator: " · ")
                ) {
                    HStack(spacing: 6) {
                        Button(L("管理全部…")) {
                            syncUI.showDevices = true
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                        Button(L("配对新设备…")) {
                            syncUI.showPairing = true
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "key.slash",
                    symbolColor: .orange,
                    title: L("出站疑似密钥自动脱敏（私钥硬阻断）"),
                    subtitle: L("PEM 私钥与凭证文件引用始终不可绕过硬阻断")
                ) {
                    Picker("", selection: Binding(
                        get: { AISyncOutboundMode(rawValue: controller.syncStatus?.outboundSecretMode ?? "hold") ?? .hold },
                        set: { val in
                            Task { await controller.updateSyncSettings(["outbound_secret_mode": val.rawValue]) }
                        }
                    )) {
                        ForEach(AISyncOutboundMode.allCases) { m in Text(m.title).tag(m) }
                    }
                    .labelsHidden()
                    .frame(width: 175)
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "tray.full",
                    symbolColor: .purple,
                    title: L("入站记忆默认隔离策略"),
                    subtitle: L("即使高信任直接合并，提示词注入仍强制降级待审")
                ) {
                    Picker("", selection: Binding(
                        get: { AISyncInboundMemoryMode(rawValue: controller.syncStatus?.inboundMemoryMode ?? "staging") ?? .staging },
                        set: { val in
                            Task { await controller.updateSyncSettings(["inbound_memory_mode": val.rawValue]) }
                        }
                    )) {
                        ForEach(AISyncInboundMemoryMode.allCases) { m in Text(m.title).tag(m) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "checkmark.shield.fill",
                    symbolColor: .green,
                    title: L("同步与脱敏审计记录"),
                    subtitle: L("零明文存储，支持 30 天内批次一键回滚")
                ) {
                    HStack(spacing: 6) {
                        Button(L("查看最近 30 天…")) {
                            syncUI.showAudit = true
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                        Button(L("紧急冻结同步")) {
                            syncUI.showConfirmPanicLock = true
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                        .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                    }
                }
            }
            .disabled(!config.enabled)

            SettingsDisclosureCard(
                symbol: "info.circle",
                title: L("核心组件诊断与路线图"),
                subtitle: L("prism-ai 二进制路径、SHA-256 校验与后续阶段规划")
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(L("核心路径"))：\(controller.sidecarPathSummary)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("SHA-256：\(controller.sidecarSHASummary)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    SettingsCardDivider().padding(.vertical, 4)
                    Text(L("Phase 1：本地模型管理、多源搜索下载与轻量测速（已上线）"))
                        .font(.system(size: 11.5))
                    Text(L("Phase 2：Skill 多工具部署矩阵与 MCP 配置/钥匙串管理（已上线）"))
                        .font(.system(size: 11.5))
                    Text(L("Phase 3：跨工具会话 FTS5 检索、记忆总线与零信任局域网同步（已上线）"))
                        .font(.system(size: 11.5))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .onAppear {
            if config.enabled {
                controller.ensureStarted()
                Task { await controller.refreshLanSync() }
            }
        }
        .sheet(isPresented: $syncUI.showDevices) {
            AILanSyncDevicesSheet(controller: controller, isPresented: $syncUI.showDevices)
        }
        .sheet(isPresented: $syncUI.showPairing) {
            AILanSyncPairingSheet(controller: controller, isPresented: $syncUI.showPairing)
        }
        .sheet(isPresented: $syncUI.showAudit) {
            AILanSyncAuditSheet(controller: controller, isPresented: $syncUI.showAudit)
        }
        .sheet(isPresented: $syncUI.showRenameDevice) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("修改本机同步设备名")).font(.headline)
                TextField(L("设备昵称"), text: $syncUI.renameDraft)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button(L("取消")) { syncUI.showRenameDevice = false }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    Button(L("保存")) {
                        let name = syncUI.renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        syncUI.showRenameDevice = false
                        if !name.isEmpty {
                            Task { await controller.updateSyncSettings(["device_name": name]) }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(20)
            .frame(width: 380)
        }
        .sheet(isPresented: $syncUI.showConfirmPanicLock) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("确认紧急冻结局域网同步？")).font(.headline)
                Text(L("将立即停用同步、取消配对窗口、强断全部活跃加密连接、关闭监听端口并注销局域网广播。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L("取消")) { syncUI.showConfirmPanicLock = false }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    Button(L("立即冻结")) {
                        syncUI.showConfirmPanicLock = false
                        Task { await controller.panicLockLanSync() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(20)
            .frame(width: 440)
        }
    }
}
