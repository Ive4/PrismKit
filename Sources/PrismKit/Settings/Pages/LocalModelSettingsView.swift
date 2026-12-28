// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct LocalModelSettingsView: View {
    @Binding var config: LocalModelConfig
    @ObservedObject var controller: LocalModelController
    @ObservedObject var configStore: ConfigStore
    let otherShortcuts: [WinShortcut]
    @EnvironmentObject private var selection: SettingsSelection

    private var activeToolModelName: String {
        controller.installedModels.first { $0.id == config.activeToolModelID }?.displayName ?? L("未选择")
    }

    private var activeVisionModelName: String {
        controller.installedModels.first { $0.id == config.activeVisionModelID }?.displayName ?? L("未选择")
    }

    var body: some View {
        SettingsScrollPage(
            tab: .localModels,
            subtitle: L("以 llama.cpp 与 MLX 驱动按需唤醒的本地网关，为 Alma 提供零常驻内存工具模型"),
            heroAnchor: .localModelsEnabled
        ) {
            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("启用本地模型"))
        } content: {
            // Card 1: Workbench, Gateway & Shortcut
            SettingsCard(title: L("工作台、统一网关与快捷键")) {
                SettingsRow(
                    symbol: "cpu.fill",
                    symbolColor: .purple,
                    title: L("本地模型工作台"),
                    subtitle: L("管理已安装模型、多源下载、本机扫描与试聊测速")
                ) {
                    HStack(spacing: 8) {
                        Button(L("探索与下载")) {
                            LocalModelWindowController.shared.show(section: .explore)
                        }
                        .buttonStyle(.prism(.secondary, size: .small))

                        Button(L("打开")) {
                            LocalModelWindowController.shared.show(section: .installed)
                        }
                        .buttonStyle(.prism(.primary, size: .small))
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "network",
                    symbolColor: controller.gatewayRunning ? .green : .secondary,
                    title: L("统一 OpenAI 兼容网关"),
                    subtitle: controller.gatewayRunning ? config.resolvedGatewayBaseURL : (controller.gatewayError ?? L("未启动（仅占监听端口，0 MB 模型内存）"))
                ) {
                    HStack(spacing: 8) {
                        SettingsStatusPill(
                            text: controller.gatewayRunning ? L("运行中") : L("未启动"),
                            dotColor: controller.gatewayRunning ? .green : .secondary,
                            tint: controller.gatewayRunning ? PrismColors.statusSafeText : PrismColors.statusNeutralText
                        )
                        Button(L("复制地址")) {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(config.resolvedGatewayBaseURL, forType: .string)
                            controller.showToast(L("已复制网关地址"), symbol: "doc.on.doc", tint: .green)
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }
                .settingsAnchor(.localModelsGateway)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "power.circle",
                    symbolColor: .blue,
                    title: L("随 PrismKit 启动本地网关监听"),
                    subtitle: L("平时零模型内存，仅在收到推理请求时按需拉起子进程"),
                    isOn: $config.gatewayAutoStart
                )

                SettingsCardDivider()

                SettingsRow(
                    symbol: "number",
                    symbolColor: .secondary,
                    title: L("网关监听端口"),
                    subtitle: L("默认 11435，修改后请同步到 Alma")
                ) {
                    TextField("11435", value: $config.gatewayPort, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .font(PrismTypography.monospaced(12))
                        .frame(width: 90)
                }

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "keyboard",
                    title: L("打开本地模型工作台快捷键"),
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
                .settingsAnchor(.localModelsShortcut)
            }
            .disabled(!config.enabled)

            // Card 2: Dual Runtimes (llama.cpp & MLX)
            SettingsCard(title: L("llama.cpp 与 MLX 推理引擎")) {
                SettingsRow(
                    symbol: "terminal.fill",
                    symbolColor: controller.runtimeStatus.hasLlamaCpp ? .green : .orange,
                    title: L("llama-server（llama.cpp）"),
                    subtitle: controller.runtimeStatus.llamaServerPath ?? L("未安装，点击右侧通过 Homebrew 安装或指定已有路径")
                ) {
                    HStack(spacing: 6) {
                        if controller.runtimeStatus.hasLlamaCpp {
                            SettingsStatusPill(text: L("已就绪"), dotColor: .green, tint: PrismColors.statusSafeText)
                        } else {
                            Button(controller.isInstallingRuntime ? L("安装中…") : L("安装")) {
                                Task { await controller.installLlamaCpp() }
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                            .disabled(controller.isInstallingRuntime)
                        }
                        Button(L("选择路径")) {
                            chooseBinary(title: L("选择 llama-server 可执行文件")) { path in
                                config.customLlamaServerPath = path
                                Task { await controller.refreshRuntimesOnly() }
                            }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }
                .settingsAnchor(.localModelsRuntimes)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "bolt.circle.fill",
                    symbolColor: controller.runtimeStatus.hasMLX ? .green : .orange,
                    title: L("MLX 推理后端"),
                    subtitle: controller.runtimeStatus.mlxExecutablePath.map { "\(controller.runtimeStatus.mlxEngineLabel ?? "MLX") · \($0)" } ?? L("未配置，推荐通过 uv 一键安装到独立虚拟环境")
                ) {
                    HStack(spacing: 6) {
                        if controller.runtimeStatus.hasMLX {
                            SettingsStatusPill(text: controller.runtimeStatus.mlxEngineLabel ?? "MLX", dotColor: .green, tint: PrismColors.statusSafeText)
                        } else {
                            Button(controller.isInstallingRuntime ? L("配置中…") : L("一键配置")) {
                                Task { await controller.installMLXEnvironment(includeVLLM: true) }
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                            .disabled(controller.isInstallingRuntime)
                        }
                        Button(L("选择路径")) {
                            chooseBinary(title: L("选择 MLX 服务可执行文件")) { path in
                                config.customMLXExecutablePath = path
                                Task { await controller.refreshRuntimesOnly() }
                            }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "slider.horizontal.3",
                    symbolColor: .secondary,
                    title: L("MLX 引擎优先级"),
                    subtitle: L("vllm-mlx 与 oMLX 支持更稳健的函数调用与持久化 KV 缓存"),
                    selection: $config.preferredMLXEngine
                ) {
                    ForEach(LocalMLXEnginePreference.allCases) { pref in
                        Text(pref.title).tag(pref)
                    }
                }
                .onChange(of: config.preferredMLXEngine) {
                    Task { await controller.refreshRuntimesOnly() }
                }
            }
            .disabled(!config.enabled)

            // Card 3: Memory & Tool-Model Optimization
            SettingsCard(title: L("内存回收与工具模型加速")) {
                SettingsToggleRow(
                    symbol: "clock.arrow.circlepath",
                    symbolColor: .teal,
                    title: L("空闲自动卸载推理进程"),
                    subtitle: L("无请求超过设定时长后自动退出子进程，100% 归还统一内存"),
                    isOn: $config.idleUnloadEnabled
                )
                .settingsAnchor(.localModelsMemory)

                if config.idleUnloadEnabled {
                    SettingsCardDivider()
                    SettingsPickerRow(
                        symbol: "timer",
                        symbolColor: .secondary,
                        title: L("空闲超时时长"),
                        selection: $config.idleTimeoutSeconds
                    ) {
                        Text(L("1 分钟")).tag(60)
                        Text(L("3 分钟")).tag(180)
                        Text(L("5 分钟")).tag(300)
                        Text(L("15 分钟")).tag(900)
                        Text(L("30 分钟")).tag(1800)
                    }
                }

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "memorychip",
                    symbolColor: .orange,
                    title: L("系统内存压力时自动释放"),
                    subtitle: L("联动 macOS 内存压力告警卸载空闲或全部模型进程"),
                    isOn: $config.unloadOnMemoryPressure
                )

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "bolt.fill",
                    symbolColor: .purple,
                    title: L("为 local-tool 自动关闭思考链"),
                    subtitle: L("注入 enable_thinking=false 并剔除前导 <think> 块，大幅降低后台任务延迟"),
                    isOn: $config.disableThinkingForToolAlias
                )

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "text.alignleft",
                    symbolColor: .secondary,
                    title: L("默认上下文窗口"),
                    selection: $config.contextLength
                ) {
                    Text("4096").tag(4096)
                    Text("8192").tag(8192)
                    Text("16384").tag(16384)
                    Text("32768").tag(32768)
                }

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "power",
                    symbolColor: .secondary,
                    title: L("退出 PrismKit 时停止托管子进程"),
                    subtitle: L("避免退出后遗留占用内存的 llama-server 或 MLX 进程"),
                    isOn: $config.stopWorkersOnQuit
                )
            }
            .disabled(!config.enabled)

            // Card 4: Alma & Storage
            SettingsCard(title: L("Alma 与跨模块联动")) {
                SettingsRow(
                    symbol: "sparkles",
                    symbolColor: controller.almaStatus.reachable ? .green : .secondary,
                    title: L("Alma 联动状态"),
                    subtitle: controller.almaStatus.reachable
                        ? L("在线 · 工具别名：%@ · 视觉别名：%@", activeToolModelName, activeVisionModelName)
                        : L("未检测到运行中的 Alma（127.0.0.1:23001）")
                ) {
                    HStack(spacing: 6) {
                        Button(L("重新检测")) {
                            Task { await controller.refreshAlmaStatus() }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                        Button(controller.isSyncingAlma ? L("同步中…") : L("同步到 Alma")) {
                            Task { await controller.syncAlmaProvider() }
                        }
                        .buttonStyle(.prism(.primary, size: .small))
                        .disabled(!controller.almaStatus.reachable || controller.isSyncingAlma)
                    }
                }
                .settingsAnchor(.localModelsAlma)

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "wrench.and.screwdriver.fill",
                    symbolColor: .green,
                    title: L("Alma 工具模型（local-tool）"),
                    subtitle: L("选择由 local-tool 别名按需唤醒的本地模型，并同步至 Alma"),
                    selection: Binding<String>(
                        get: { config.activeToolModelID },
                        set: { newID in
                            if newID.isEmpty {
                                config.activeToolModelID = ""
                                Task { await controller.syncAlmaProvider() }
                            } else if let m = controller.installedModels.first(where: { $0.id == newID }) {
                                Task { await controller.bindAsAlmaToolModel(m) }
                            }
                        }
                    )
                ) {
                    Text(L("未选择")).tag("")
                    ForEach(controller.installedModels.filter(\.enabled)) { m in
                        Text(m.pickerSummaryLabel).tag(m.id)
                    }
                }

                if controller.installedModels.contains(where: { $0.enabled && $0.supportsVision }) {
                    SettingsCardDivider()

                    SettingsPickerRow(
                        symbol: "eye.fill",
                        symbolColor: .blue,
                        title: L("Alma 视觉模型（local-vision）"),
                        subtitle: L("选择支持图像理解的多模态本地模型"),
                        selection: Binding<String>(
                            get: { config.activeVisionModelID },
                            set: { newID in
                                if newID.isEmpty {
                                    config.activeVisionModelID = ""
                                    Task { await controller.syncAlmaProvider() }
                                } else if let m = controller.installedModels.first(where: { $0.id == newID }) {
                                    Task { await controller.bindAsAlmaVisionModel(m) }
                                }
                            }
                        )
                    ) {
                        Text(L("未选择")).tag("")
                        ForEach(controller.installedModels.filter { $0.enabled && $0.supportsVision }) { m in
                            Text(m.pickerSummaryLabel).tag(m.id)
                        }
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "folder.fill",
                    symbolColor: .cyan,
                    title: L("模型托管目录"),
                    subtitle: config.resolvedModelsDirectoryURL.path
                ) {
                    HStack(spacing: 6) {
                        Button(L("访达打开")) {
                            let url = config.resolvedModelsDirectoryURL
                            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(url)
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                        Button(L("更改")) {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.allowsMultipleSelection = false
                            if panel.runModal() == .OK, let url = panel.url {
                                config.modelsDirectory = url.path
                                Task { await controller.refreshAll() }
                            }
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }
                .settingsAnchor(.localModelsDirectory)

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "globe",
                    symbolColor: .teal,
                    title: L("Hugging Face 默认下载源"),
                    subtitle: config.resolvedHFMirrorBaseURL,
                    selection: $config.hfMirrorMode
                ) {
                    ForEach(LocalHFMirrorMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "character.book.closed.fill",
                    symbolColor: .indigo,
                    title: L("PrismKit 划词/截图翻译"),
                    subtitle: configStore.config.translation.provider == .openAI && !configStore.config.translation.openAIModel.isEmpty
                        ? configStore.config.translation.openAIModel
                        : L("未绑定本地模型")
                ) {
                    Button(L("前往翻译设置")) {
                        selection.reveal(.translationProvider, in: .translation)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            }
            .disabled(!config.enabled)
        }
        .onAppear {
            if config.enabled {
                controller.ensureInitializedAndRefresh()
            }
        }
    }

    private func chooseBinary(title: String, onPick: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            onPick(url.path)
        }
    }
}
