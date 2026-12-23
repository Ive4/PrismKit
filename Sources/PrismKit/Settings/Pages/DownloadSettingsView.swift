// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct DownloadSettingsView: View {
    @Binding var config: DownloadConfig
    @ObservedObject var controller: DownloadWorkbenchController
    @ObservedObject var configStore: ConfigStore
    let otherShortcuts: [WinShortcut]
    @EnvironmentObject private var selection: SettingsSelection
    @Environment(\.colorScheme) private var colorScheme

    private var detectedBinary: Aria2DetectedBinary? {
        controller.detectedBinary
    }

    private var detectedProxy: DownloadDetectedProxy {
        DownloadProxyDetector.detect(config: config)
    }

    private var customProxyIsSOCKS: Bool {
        config.proxyMode == .custom && config.customProxyURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("socks")
    }

    private var hfMirrorSubtitle: String {
        switch configStore.config.aiCenter.hfMirrorMode {
        case .official: "https://huggingface.co"
        case .hfMirror: "https://hf-mirror.com"
        case .custom:
            configStore.config.aiCenter.customHFMirrorURL.isEmpty
                ? L("自定义镜像（未填写）")
                : configStore.config.aiCenter.customHFMirrorURL
        }
    }

    var body: some View {
        SettingsScrollPage(
            tab: .downloads,
            subtitle: L("轻量 aria2 共享下载引擎，加速大模型、语音模型与日常文件"),
            heroAnchor: .downloadsEnabled
        ) {
            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("启用下载工具"))
        } content: {
            // Card 1: Workbench & aria2 Engine
            SettingsCard(title: L("工作台与 aria2 引擎")) {
                SettingsRow(
                    symbol: "arrow.down.circle.fill",
                    symbolColor: .cyan,
                    title: L("下载中心"),
                    subtitle: L("统一管理大模型、语音模型、应用更新与文件下载")
                ) {
                    HStack(spacing: 8) {
                        Button(L("新建下载…")) {
                            DownloadWorkbenchWindowController.shared.show(openNewDownload: true)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)

                        Button(L("打开下载中心…")) {
                            DownloadWorkbenchWindowController.shared.show()
                        }
                        .buttonStyle(.borderedProminent)
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "terminal.fill",
                    symbolColor: detectedBinary != nil ? .green : .orange,
                    title: L("aria2c 引擎状态"),
                    subtitle: detectedBinary.map { "\($0.source.title) · v\($0.version) · \($0.path)" } ?? L("未安装 aria2c，当前使用原生单连接下载。")
                ) {
                    HStack(spacing: 8) {
                        if let bin = detectedBinary {
                            SettingsStatusPill(
                                text: L("已就绪 v%@", bin.version),
                                dotColor: .green,
                                tint: DownloadContrastColor.successText(colorScheme)
                            )
                        } else {
                            SettingsStatusPill(
                                text: L("未安装 · 回退模式"),
                                dotColor: .orange,
                                tint: DownloadContrastColor.warningText(colorScheme)
                            )
                            Button(L("复制 brew install aria2")) {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString("brew install aria2", forType: .string)
                                controller.showToast(L("已复制命令，请在终端粘贴执行"), symbol: "checkmark.circle.fill", tint: .green)
                            }
                            .buttonStyle(.bordered)
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }

                        Button(L("重新检测")) {
                            controller.refreshEngineStatus()
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
                .settingsAnchor(.downloadsEngine)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "folder",
                    symbolColor: .secondary,
                    title: L("自定义 aria2c 路径（可选）"),
                    subtitle: config.customAria2Path.isEmpty ? L("留空则自动探测 Homebrew 与本机 PATH") : config.customAria2Path
                ) {
                    HStack(spacing: 6) {
                        if !config.customAria2Path.isEmpty {
                            Button(L("清除")) {
                                config.customAria2Path = ""
                                syncConfig()
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                        Button(L("选择…")) {
                            chooseCustomAria2Path()
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "power",
                    symbolColor: .secondary,
                    title: L("空闲自动回收进程"),
                    subtitle: L("队列清空 5 分钟后自动退出 aria2c，保持零后台内存占用"),
                    isOn: $config.idleAutoShutdownEnabled
                )
            }
            .disabled(!config.enabled)

            // Card 2: Directory & Speed Limit
            SettingsCard(
                title: L("默认下载目录与限速"),
                footer: L("大模型与语音模型仍存入各自模块专属目录，不受默认下载目录影响。")
            ) {
                SettingsRow(
                    symbol: "folder.fill",
                    symbolColor: .cyan,
                    title: L("默认下载目录"),
                    subtitle: abbreviateHome(config.resolvedDirectoryURL.path)
                ) {
                    HStack(spacing: 6) {
                        Button(L("访达打开")) {
                            NSWorkspace.shared.open(config.resolvedDirectoryURL)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                        Button(L("更改…")) {
                            chooseDefaultDirectory()
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
                .settingsAnchor(.downloadsDirectory)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "speedometer",
                    symbolColor: config.speedLimitEnabled ? .orange : .secondary,
                    title: L("全局下行限速"),
                    subtitle: config.speedLimitEnabled ? L("当前上限：%ld MB/s", config.speedLimitMBps) : L("关闭时不限制下载带宽"),
                    isOn: $config.speedLimitEnabled
                )

                if config.speedLimitEnabled {
                    SettingsCardDivider()
                    SettingsSliderRow(
                        title: L("限速阈值"),
                        valueText: "\(config.speedLimitMBps) MB/s",
                        value: Binding(
                            get: { Double(config.speedLimitMBps) },
                            set: { config.speedLimitMBps = Int($0.rounded()) }
                        ),
                        in: 1...200,
                        step: 1,
                        minLabel: "1 MB/s",
                        maxLabel: "200 MB/s"
                    ) {
                        Text(L("开启后工作台底栏「限速」预设与此同步"))
                    }
                }
            }
            .disabled(!config.enabled)

            // Card 3: Proxy, Clipboard, Notifications & Shortcut
            SettingsCard(title: L("代理模式、通知与快捷键")) {
                SettingsPickerRow(
                    symbol: "globe",
                    symbolColor: .blue,
                    title: L("代理模式"),
                    subtitle: L("支持 http:// 与 https:// 代理；自定义模式下展开地址输入框"),
                    selection: $config.proxyMode
                ) {
                    ForEach(DownloadProxyMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .settingsAnchor(.downloadsProxy)

                if config.proxyMode == .custom {
                    SettingsCardDivider()
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("http://127.0.0.1:7890", text: $config.customProxyURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                        if customProxyIsSOCKS {
                            Text(L("aria2c 原生仅支持 HTTP/HTTPS 代理，已自动跳过直连，可改为 HTTP 端口。"))
                                .font(.system(size: 11))
                                .foregroundStyle(DownloadContrastColor.warningText(colorScheme))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                if case .socks5Only(let socks) = detectedProxy, config.proxyMode == .systemHTTP {
                    SettingsCardDivider()
                    SettingsRow(
                        symbol: "exclamationmark.triangle.fill",
                        symbolColor: DownloadContrastColor.warningText(colorScheme),
                        title: L("检测到系统配置了 SOCKS5 代理（%@）", socks),
                        subtitle: L("aria2c 原生仅支持 HTTP/HTTPS 代理，已自动跳过直连，可改为 HTTP 端口。")
                    ) {
                        Button(L("改填 HTTP…")) {
                            config.proxyMode = .custom
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "arrow.left.arrow.right",
                    symbolColor: .teal,
                    title: L("模型镜像源联动"),
                    subtitle: hfMirrorSubtitle
                ) {
                    Button(L("前往 AI 中心调整…")) {
                        selection.reveal(.aiCenterMirrors, in: .aiCenter)
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "doc.on.clipboard",
                    symbolColor: .secondary,
                    title: L("剪贴板链接轻量识别"),
                    subtitle: L("零后台轮询、不弹窗打断；仅在主动打开窗口时识别有效 HTTP(S) 链接"),
                    selection: $config.clipboardDetectionMode
                ) {
                    ForEach(DownloadClipboardMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .settingsAnchor(.downloadsClipboard)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "bell.fill",
                    symbolColor: .secondary,
                    title: L("下载完成系统通知"),
                    subtitle: L("演示/会议模式下可自动静音通知"),
                    isOn: $config.notifyOnComplete
                )

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "keyboard",
                    title: L("打开下载中心快捷键"),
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
                .settingsAnchor(.downloadsShortcut)
            }
            .disabled(!config.enabled)

            // Collapsible Card 4: Advanced & Experimental
            SettingsDisclosureCard(
                symbol: "lock.shield.fill",
                title: L("高级与实验性选项"),
                subtitle: L("并发分片细调、RPC 安全边界诊断与 Phase 2 Magnet 预留")
            ) {
                SettingsSliderRow(
                    title: L("最大同时下载任务数"),
                    valueText: "\(config.maxConcurrentDownloads)",
                    value: Binding(
                        get: { Double(config.maxConcurrentDownloads) },
                        set: { config.maxConcurrentDownloads = Int($0.rounded()) }
                    ),
                    in: 1...5,
                    step: 1,
                    minLabel: "1",
                    maxLabel: "5"
                ) {
                    Text(L("限制同时活跃的 HTTP(S) 下载槽位"))
                }

                SettingsCardDivider()

                SettingsSliderRow(
                    title: L("单任务最大分片 / 连接数"),
                    valueText: "\(config.maxConnectionsPerServer)",
                    value: Binding(
                        get: { Double(config.maxConnectionsPerServer) },
                        set: { config.maxConnectionsPerServer = Int($0.rounded()) }
                    ),
                    in: 1...16,
                    step: 1,
                    minLabel: "1",
                    maxLabel: "16"
                ) {
                    Text(L("遇到 429 限流时自动指数退避并降至 4 连接"))
                }

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "arrow.counterclockwise",
                    symbolColor: .secondary,
                    title: L("重启后未完成任务"),
                    selection: $config.restartResumePolicy
                ) {
                    ForEach(DownloadRestartPolicy.allCases) { p in
                        Text(p.title).tag(p)
                    }
                }

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "questionmark.circle",
                    symbolColor: .secondary,
                    title: L("有活跃下载时退出前确认"),
                    subtitle: L("通知 aria2c 刷盘保留断点控制文件"),
                    isOn: $config.confirmOnQuitWithActiveDownloads
                )

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "antenna.radiowaves.left.and.right",
                    symbolColor: .secondary,
                    title: L("Magnet / BitTorrent 支持（Phase 2 预留）"),
                    subtitle: L("实验性开关位，当前版本主窗口默认折叠"),
                    isOn: $config.enableMagnetBT
                )

                SettingsCardDivider()

                SettingsInfoRow(
                    symbol: "lock.fill",
                    symbolColor: .teal,
                    title: L("安全边界与 RPC 诊断"),
                    detail: L("仅监听 127.0.0.1 随机本地端口，每次启动生成随机 rpc-secret，临时配置文件权限 0600，绝不通过命令行传参。当前代理：%@", controller.proxyDiagnosticDescription())
                )
            }
            .disabled(!config.enabled)
        }
        .onChange(of: config) {
            syncConfig()
        }
        .onAppear {
            controller.refreshEngineStatus()
        }
    }

    private func syncConfig() {
        controller.applyConfig(config)
        if AIWorkbenchController.isInstantiated {
            Task { await AIWorkbenchController.shared.pushRuntimeConfigToCore() }
        }
    }

    private func chooseCustomAria2Path() {
        let panel = NSOpenPanel()
        panel.title = L("选择 aria2c 可执行文件")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            config.customAria2Path = url.path
            controller.refreshEngineStatus()
            syncConfig()
        }
    }

    private func chooseDefaultDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = config.resolvedDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            config.defaultDirectory = url.path
            syncConfig()
        }
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
