// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class VoiceSettingsUIState: ObservableObject {
    @Published var glossarySearch = ""
    @Published var newAlias = ""
    @Published var newReplacement = ""
    @Published var showManualModelSheet = false
    @Published var manualSheetTab: VoiceManualSheetTab = .localFolder
    @Published var showHFCatalog = true
    @Published var hfCustomRepo = ""
    @Published var mirrorMode: MirrorMode = .official
    @Published var feedback: String?
    @Published var isTestingPolish = false
    @Published var polishTestFeedback: String?
    @Published var polishTestIsError = false

    enum MirrorMode: String, CaseIterable, Identifiable {
        case official
        case hfMirror
        case custom
        var id: Self { self }
        var title: String {
            switch self {
            case .official: L("官方源")
            case .hfMirror: "hf-mirror"
            case .custom: L("自定义")
            }
        }
    }

    enum VoiceManualSheetTab: String, CaseIterable, Identifiable {
        case localFolder
        case huggingFaceRepo
        var id: Self { self }
        var title: String {
            switch self {
            case .localFolder: L("本地文件夹 / 文件")
            case .huggingFaceRepo: "Hugging Face Repo"
            }
        }
    }
}

struct VoiceInputSettingsView: View {
    @Binding var config: VoiceInputConfig
    @ObservedObject var controller: VoiceInputController
    @ObservedObject var state: AppState
    let otherShortcuts: [WinShortcut]
    @StateObject private var ui = VoiceSettingsUIState()
    @ObservedObject private var micLocker = MicrophoneLocker.shared
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var selection: SettingsSelection

    private var filteredDictionary: [VoiceDictionaryEntry] {
        VoiceTextProcessor.filterDictionary(config.dictionary, query: ui.glossarySearch)
    }

    private var permissionRequirements: VoicePermissionRequirements {
        VoicePermissionRequirements.evaluate(
            selectedSource: config.selectedASRSource,
            micGranted: controller.micPermissionGranted,
            speechStatus: controller.speechPermissionStatus
        )
    }

    private var shouldPollVoicePermissions: Bool {
        permissionRequirements.needsAnyPermission
    }

    var body: some View {
        SettingsScrollPage(
            tab: .voiceInput,
            subtitle: L("按下全局热键即可本地听写，默认零下载直连 Apple 语音，安全无感上屏。"),
            heroAnchor: .voiceInputEnabled
        ) {
            heroStatusPill
        } content: {
            permissionBanner

            triggerAndInsertCard
            asrEngineCenterCard
            rulesAndDictionaryCard
            privacyDisclosureCard
            optionalAIPolishCard
            recentHistoryCard
        }
        .onAppear {
            controller.refreshPermissions()
            micLocker.refreshDevices()
            syncMirrorModeFromConfig()
            Task {
                await controller.refreshDiscovery()
                if config.aiPolishEnabled {
                    await controller.refreshLLMDiscovery()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshPermissions()
        }
        .task(id: shouldPollVoicePermissions) {
            guard shouldPollVoicePermissions else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }
                controller.refreshPermissions()
            }
        }
        .sheet(isPresented: $ui.showManualModelSheet) {
            VoiceManualModelSheet(
                config: $config,
                controller: controller,
                initialTab: ui.manualSheetTab,
                onDismiss: { ui.showManualModelSheet = false }
            )
        }
    }

    // MARK: - 页眉状态胶囊与权限横幅

    @ViewBuilder
    private var heroStatusPill: some View {
        if !config.enabled {
            SettingsStatusPill(text: L("未启用"))
        } else if permissionRequirements.needsAnyPermission {
            SettingsStatusPill(
                text: L("权限待授权"),
                dotColor: .orange,
                tint: VoiceContrastColor.warningText(colorScheme)
            )
        } else if let pct = controller.downloadingRepos.values.first {
            SettingsStatusPill(
                text: L("下载中 %ld%%", Int((pct * 100).rounded())),
                symbol: "arrow.down.circle",
                tint: .blue
            )
        } else if case .openBotLocal = config.selectedASRSource {
            SettingsStatusPill(
                text: L("OpenBot 复用就绪"),
                dotColor: .green,
                tint: VoiceContrastColor.successText(colorScheme)
            )
        } else if config.selectedASRSource == .appleBuiltIn {
            SettingsStatusPill(
                text: L("Apple 本地就绪"),
                dotColor: .green,
                tint: VoiceContrastColor.successText(colorScheme)
            )
        } else if !state.accessibilityGranted {
            SettingsStatusPill(
                text: L("可听写 · 待授粘贴"),
                dotColor: .orange,
                tint: VoiceContrastColor.warningText(colorScheme)
            )
        } else {
            SettingsStatusPill(
                text: L("本地模型就绪"),
                dotColor: .green,
                tint: VoiceContrastColor.successText(colorScheme)
            )
        }
    }

    @ViewBuilder
    private var permissionBanner: some View {
        let reqs = permissionRequirements
        if config.enabled && reqs.needsAnyPermission {
            let parts = [reqs.needsMicrophone ? L("麦克风") : nil, reqs.needsSpeech ? L("语音识别") : nil].compactMap { $0 }
            SettingsBanner(
                tone: .warning,
                symbol: "mic.slash.fill",
                title: L("需要授予“%@”权限", parts.joined(separator: "、")),
                detail: L("麦克风用于录制语音；语音识别用于本机转写为文字，不会在未经允许时上传音频。"),
                primaryTitle: L("去授权"),
                primaryAction: {
                    controller.requestMissingPermissions(includeSpeech: config.selectedASRSource == .appleBuiltIn)
                }
            )
            .disabled(controller.isRequestingPermission)
        } else if config.enabled && config.autoInsertText && !state.accessibilityGranted {
            SettingsBanner(
                tone: .info,
                symbol: "accessibility",
                title: L("未授予“%@”权限", PermissionKind.accessibility.paneTitle),
                detail: L("未授权时仍可正常录音识别并在悬浮窗一键复制；授权后支持光标定位与自动上屏。"),
                primaryTitle: L("去授权"),
                primaryAction: {
                    PermissionGuide.shared.start([.accessibility], state: state)
                }
            )
        }
    }

    // MARK: - 卡片 1：触发与上屏

    private var triggerAndInsertCard: some View {
        SettingsCard(
            title: L("触发与上屏"),
            footer: L("录音、识别或润色途中按 Esc 可随时取消，不改动剪贴板。")
        ) {
            SettingsToggleRow(
                symbol: "waveform.and.mic",
                symbolColor: .teal,
                title: L("启用语音输入"),
                subtitle: L("按下热键即可在任意输入框本地口述上屏"),
                isOn: $config.enabled
            )
            .settingsAnchor(.voiceInputEnabled)

            SettingsCardDivider()

            SettingsRow(
                symbol: "keyboard",
                title: L("触发方式"),
                subtitle: L("默认长按右 Option 说话，松开即完成上屏")
            ) {
                SettingsSegmentedControl(
                    items: VoiceTriggerMode.allCases,
                    selection: $config.triggerMode,
                    title: \.title,
                    equalWidth: false
                )
            }
            .settingsAnchor(.voiceInputShortcut)
            .disabled(!config.enabled)

            SettingsCardDivider()

            switch config.triggerMode {
            case .holdModifier:
                SettingsPickerRow(
                    symbol: "hand.tap.fill",
                    title: L("长按热键"),
                    subtitle: L("避免与系统聚焦或文件搜索双击 Ctrl 冲突"),
                    selection: $config.holdModifier
                ) {
                    ForEach(VoiceModifierKey.allCases) { key in
                        Text(key.title).tag(key)
                    }
                }
                .disabled(!config.enabled)
            case .toggleShortcut:
                SettingsShortcutRow(
                    symbol: "keyboard",
                    title: L("切换热键"),
                    subtitle: L("按一次开始录音，再按一次结束并上屏"),
                    shortcut: $config.toggleShortcut
                ) { value in
                    if otherShortcuts.contains(value) {
                        return L("该快捷键已被其他功能占用，请换一组快捷键。")
                    }
                    if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                        return L("请使用带修饰键的组合或功能键。")
                    }
                    return nil
                }
                .disabled(!config.enabled)
            case .doubleTapModifier:
                SettingsPickerRow(
                    symbol: "square.on.square",
                    title: L("双击修饰键"),
                    subtitle: L("建议选右 Option，避免与双击 Ctrl 文件搜索冲突"),
                    selection: $config.doubleTapModifier
                ) {
                    ForEach(VoiceModifierKey.allCases) { key in
                        Text(key.title).tag(key)
                    }
                }
                .disabled(!config.enabled)
            }

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "return",
                title: L("识别后直接上屏"),
                subtitle: L("关闭后结果将停留在悬浮胶囊中等待确认"),
                isOn: $config.autoInsertText
            )
            .disabled(!config.enabled)

            SettingsCardDivider()

            SettingsPickerRow(
                symbol: "mic.fill",
                title: L("录音麦克风"),
                subtitle: L("默认自动避开蓝牙耳机，防止听歌时切到低音质通话模式"),
                selection: $config.preferredInputDeviceUID
            ) {
                Text(L("自动（避免蓝牙耳机降音质）")).tag("")
                Text(L("跟随系统默认（含蓝牙耳机）")).tag(VoiceInputConfig.systemDefaultMicrophoneSentinel)
                if !micLocker.inputDevices.isEmpty {
                    Divider()
                    ForEach(micLocker.inputDevices) { device in
                        let suffix = device.isBuiltIn ? " (\(L("内置")))" : (device.isBluetooth ? " (\(L("蓝牙")))" : "")
                        Text("\(device.name)\(suffix)").tag(device.id)
                    }
                }
            }
            .disabled(!config.enabled)

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "speaker.wave.1.fill",
                title: L("录音提示音"),
                subtitle: L("开始与结束录音时播放轻提示音，无需盯住悬浮胶囊"),
                isOn: $config.soundFeedbackEnabled
            )
            .disabled(!config.enabled)

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "bolt.fill",
                title: L("启动后静默预热本地模型"),
                subtitle: L("空闲时提前加载模型权重，显著减少首次开麦等待时间"),
                isOn: $config.prewarmModelOnLaunch
            )
            .disabled(!config.enabled)

            SettingsCardDivider()

            SettingsRow(
                symbol: "checkmark.shield",
                title: L("权限状态"),
                subtitle: L("点击权限项可弹出系统授权或前往系统设置")
            ) {
                HStack(spacing: 6) {
                    Button {
                        controller.requestOrOpenMicrophonePermission()
                    } label: {
                        SettingsStatusPill(
                            text: L("麦克风"),
                            dotColor: controller.micPermissionGranted ? .green : .orange,
                            tint: controller.micPermissionGranted ? VoiceContrastColor.successText(colorScheme) : VoiceContrastColor.warningText(colorScheme)
                        )
                    }
                    .buttonStyle(.plain)
                    .contentShape(Capsule())
                    .disabled(controller.isRequestingPermission)
                    .help(controller.micPermissionGranted ? L("麦克风已授权，点击打开系统设置") : L("点击弹出麦克风授权或前往系统设置"))

                    Button {
                        controller.requestOrOpenSpeechPermission()
                    } label: {
                        SettingsStatusPill(
                            text: L("语音识别"),
                            dotColor: controller.speechPermissionStatus == .authorized ? .green : .orange,
                            tint: controller.speechPermissionStatus == .authorized ? VoiceContrastColor.successText(colorScheme) : VoiceContrastColor.warningText(colorScheme)
                        )
                    }
                    .buttonStyle(.plain)
                    .contentShape(Capsule())
                    .disabled(controller.isRequestingPermission)
                    .help(controller.speechPermissionStatus == .authorized ? L("语音识别已授权，点击打开系统设置") : L("点击弹出语音识别授权或前往系统设置"))

                    Button {
                        if state.accessibilityGranted {
                            Permissions.openAccessibilitySettings()
                        } else {
                            PermissionGuide.shared.start([.accessibility], state: state)
                        }
                    } label: {
                        SettingsStatusPill(
                            text: L("辅助功能"),
                            dotColor: state.accessibilityGranted ? .green : .orange,
                            tint: state.accessibilityGranted ? VoiceContrastColor.successText(colorScheme) : VoiceContrastColor.warningText(colorScheme)
                        )
                    }
                    .buttonStyle(.plain)
                    .contentShape(Capsule())
                    .help(state.accessibilityGranted ? L("辅助功能已授权，点击打开系统设置") : L("点击启动辅助功能授权引导"))

                    if config.hudOriginX != nil || config.hudOriginY != nil {
                        Button(L("重置浮窗位置")) {
                            VoiceHUDController.shared.resetSavedPosition()
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
            }
        }
    }

    // MARK: - 卡片 2：语音识别引擎（ASR）

    private var asrEngineCenterCard: some View {
        let palette = SettingsPalette(colorScheme)
        return SettingsCard(
            title: L("语音识别引擎（ASR）"),
            headerTrailing: {
                HStack(spacing: 6) {
                    Button(L("重新扫描")) {
                        Task { await controller.refreshDiscovery() }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .disabled(controller.isDiscovering)

                    Button(L("+ 手动添加…")) {
                        ui.manualSheetTab = .localFolder
                        ui.showManualModelSheet = true
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 0) {
                Text(L("此区域仅列出语音识别（ASR）引擎，已自动过滤向量与语音合成（TTS）模型。文本润色 LLM 请在下方“AI 润色”卡片配置。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.nestedCardFill))
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                appleBuiltInRow
                    .settingsAnchor(.voiceInputEngine)

                ForEach(controller.discoveredModels) { model in
                    SettingsCardDivider()
                    discoveredModelRow(model)
                }

                SettingsCardDivider()
                runtimeStatusRow

                SettingsCardDivider()
                customScanDirectoriesSection

                SettingsCardDivider()
                huggingFaceCatalogSection
            }
        }
        .disabled(!config.enabled)
    }

    private var appleBuiltInRow: some View {
        let selected = config.selectedASRSource == .appleBuiltIn
        let currentLang = controller.appleLanguages.first { $0.id == config.preferredLanguage }
            ?? controller.appleLanguages.first
        let isReady = currentLang?.isOnDeviceInstalled ?? false

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    config.selectedASRSource = .appleBuiltIn
                } label: {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.6))
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(L("Apple 系统语音"))
                            .font(.system(size: 13, weight: .medium))
                        SettingsStatusPill(text: L("默认"))
                        SettingsStatusPill(text: L("零下载"), tint: VoiceContrastColor.tealText(colorScheme))
                    }
                    Text(appleCapabilityHint)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                SettingsStatusPill(
                    text: isReady ? L("本地就绪") : L("待下载语言包"),
                    dotColor: isReady ? .green : .orange,
                    tint: isReady ? VoiceContrastColor.successText(colorScheme) : VoiceContrastColor.warningText(colorScheme)
                )
            }

            if selected {
                HStack(spacing: 10) {
                    Picker(L("识别语种"), selection: $config.preferredLanguage) {
                        Text(L("跟随系统")).tag("auto")
                        ForEach(AppleSpeechEngine.curatedLocaleIDs, id: \.self) { id in
                            Text(Locale.current.localizedString(forIdentifier: id) ?? id).tag(id)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 180)

                    Spacer(minLength: 8)

                    if let currentLang, !currentLang.isOnDeviceInstalled {
                        if currentLang.supportsModernAnalyzer {
                            Button(L("准备语言包")) {
                                Task { await controller.downloadAppleLanguage(currentLang.id) }
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        } else {
                            Button(L("前往系统设置…")) {
                                Permissions.openSpeechRecognitionSettings()
                            }
                            .buttonStyle(.hoverLink)
                            .font(.system(size: 11.5))
                        }
                    }
                }
                .padding(.leading, 26)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var appleCapabilityHint: String {
        if #available(macOS 26.0, *) {
            return L("支持 SpeechAnalyzer 实时流式预览，无 60 秒时长上限")
        }
        return L("本地离线 SFSpeechRecognizer，接近 55 秒自动分段续录")
    }

    private func discoveredModelRow(_ model: VoiceDiscoveredASRModel) -> some View {
        let selected = config.selectedASRSource == model.selection
        let isSelectable = model.isReady && model.architecture != .unsupportedFormat
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button {
                    guard isSelectable else { return }
                    config.selectedASRSource = model.selection
                } label: {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(isSelectable ? (selected ? Color.accentColor : Color.secondary.opacity(0.6)) : Color.secondary.opacity(0.3))
                }
                .buttonStyle(.plain)
                .disabled(!isSelectable)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(model.displayName)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        if model.origin == .openBotRuntime {
                            SettingsStatusPill(
                                text: L("零拷贝复用"),
                                symbol: "link.circle.fill",
                                tint: VoiceContrastColor.tealText(colorScheme)
                            )
                        } else {
                            SettingsStatusPill(text: model.origin.label)
                        }
                        Text(model.architecture.title)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Text(VoicePaths.formatBytes(model.sizeBytes))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(model.diagnosticSummary)
                            .font(.system(size: 11))
                            .foregroundStyle(model.isReady ? Color.secondary : VoiceContrastColor.warningText(colorScheme))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 8)

                if controller.testingModelIDs.contains(model.id) {
                    ProgressView().controlSize(.small)
                }

                Menu {
                    if model.isReady {
                        Button(L("试跑测试")) {
                            Task { await controller.testModel(model) }
                        }
                    }
                    Button(L("在访达中显示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.rootPath)])
                    }
                    if model.origin == .manualImport {
                        Button(L("移除引用")) {
                            config.customModels.removeAll { $0.id == model.id }
                            Task { await controller.refreshDiscovery() }
                        }
                    }
                    if model.origin == .prismKitManaged {
                        Divider()
                        Button(L("删除模型释放空间"), role: .destructive) {
                            Task { await controller.deleteManagedModel(model) }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14))
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
            }

            if let feedback = controller.testRunFeedback[model.id] {
                Text(feedback)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 26)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .help(model.rootPath)
    }

    private var runtimeStatusRow: some View {
        SettingsRow(
            symbol: "cpu",
            symbolColor: controller.activeRuntime?.ok == true ? VoiceContrastColor.successText(colorScheme) : .secondary,
            title: L("sherpa-onnx 隔离运行时"),
            subtitle: runtimeSubtitle
        ) {
            HStack(spacing: 8) {
                if controller.isInstallingRuntime {
                    ProgressView(value: controller.runtimeInstallProgress)
                        .frame(width: 80)
                } else if let rt = controller.activeRuntime, rt.ok {
                    SettingsStatusPill(
                        text: rt.isManaged ? "v\(rt.version)" : L("复用 OpenBot v%@", rt.version),
                        dotColor: .green,
                        tint: VoiceContrastColor.successText(colorScheme)
                    )
                } else {
                    Button(L("安装运行时")) {
                        Task { await controller.installManagedRuntime() }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
                Button(L("重新检测")) {
                    Task { await controller.refreshDiscovery() }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
    }

    private var runtimeSubtitle: String {
        if controller.isInstallingRuntime {
            return L("正在下载官方固定版本 %@…", SherpaOnnxRuntimeBridge.pinnedVersion)
        }
        if let err = controller.runtimeInstallError {
            return err
        }
        if let rt = controller.activeRuntime, rt.ok {
            return L("隔离子进程空闲 %ld 分钟自动释放", max(1, config.workerIdleTimeoutSeconds / 60))
        }
        return L("托管版 sherpa-onnx（9–30 MB）仅在启用本地 ONNX 模型时按需下载")
    }

    private var customScanDirectoriesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsRow(
                symbol: "folder.badge.gearshape",
                title: L("本地缓存与自定义扫描目录"),
                subtitle: L("已自动扫描 OpenBot、Hugging Face、ModelScope、Whisper 缓存（排除 bge-small / ModernBERT / supertonic TTS）")
            ) {
                Button(L("添加目录…")) {
                    addScanDirectory()
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }

            ForEach(config.customScanDirectories, id: \.self) { dir in
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text((dir as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer()
                    Button {
                        config.customScanDirectories.removeAll { $0 == dir }
                        Task { await controller.refreshDiscovery() }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(HoverIconStyle(color: .red, size: .row))
                    .accessibilityLabel(L("移除"))
                }
                .padding(.leading, 46)
                .padding(.trailing, 14)
                .padding(.bottom, 6)
            }
        }
    }

    private var huggingFaceCatalogSection: some View {
        let palette = SettingsPalette(colorScheme)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L("Hugging Face 精选模型库"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                SettingsSegmentedControl(
                    items: VoiceSettingsUIState.MirrorMode.allCases,
                    selection: $ui.mirrorMode,
                    title: \.title,
                    equalWidth: false
                )
                .onChange(of: ui.mirrorMode) {
                    switch ui.mirrorMode {
                    case .official: config.hfMirrorURL = ""
                    case .hfMirror: config.hfMirrorURL = HuggingFaceDownloader.mirrorChinaEndpoint
                    case .custom: break
                    }
                }
                Button(L("按 Repo ID 下载…")) {
                    ui.manualSheetTab = .huggingFaceRepo
                    ui.showManualModelSheet = true
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }

            if ui.mirrorMode == .custom {
                TextField("https://hf-mirror.com", text: $config.hfMirrorURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
            }

            VStack(spacing: 0) {
                ForEach(Array(HuggingFaceDownloader.curatedCatalog.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { SettingsCardDivider() }
                    curatedModelRow(item)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.nestedCardFill))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func curatedModelRow(_ item: VoiceCuratedHFModel) -> some View {
        let openBotMatch = controller.discoveredModels.first {
            $0.origin == .openBotRuntime && $0.architecture == item.architecture && $0.isReady
        }
        let downloadedMatch = controller.discoveredModels.first {
            $0.origin == .prismKitManaged && $0.selection == .huggingFace(repoID: item.repoID)
        }
        let progress = controller.downloadingRepos[item.repoID]
        let errorText = controller.downloadErrors[item.repoID]

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.displayName)
                            .font(.system(size: 12.5, weight: .medium))
                        Text(item.languages)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text("~\(VoicePaths.formatBytes(item.approximateBytes))")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(errorText ?? controller.downloadStatusText[item.repoID] ?? item.summary)
                        .font(.system(size: 11))
                        .foregroundStyle(errorText != nil ? VoiceContrastColor.dangerText(colorScheme) : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                if let progress {
                    HStack(spacing: 6) {
                        ProgressView(value: progress)
                            .frame(width: 72)
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button(L("取消")) {
                            controller.cancelHFDownload(repoID: item.repoID)
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                } else if let openBotMatch {
                    HStack(spacing: 6) {
                        SettingsStatusPill(
                            text: L("已在 OpenBot 就绪"),
                            symbol: "link.circle.fill",
                            tint: VoiceContrastColor.tealText(colorScheme)
                        )
                        Button(L("直接使用")) {
                            config.selectedASRSource = openBotMatch.selection
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                } else if let downloadedMatch {
                    Button(config.selectedASRSource == downloadedMatch.selection ? L("已启用") : L("设为当前")) {
                        config.selectedASRSource = downloadedMatch.selection
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                } else {
                    Button(errorText != nil ? L("继续下载") : L("下载")) {
                        Task { await controller.downloadHFModel(repoID: item.repoID) }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }

            if let progress {
                let snapshot = controller.downloadSnapshots[item.repoID] ?? SharedDownloadBadgeSnapshot(
                    taskID: UUID(),
                    engineKind: .nativeURLSession,
                    connections: 1,
                    bytesPerSec: 0,
                    progress: progress,
                    resumable: true
                )
                SharedDownloadEngineCaption(snapshot: snapshot) { _ in
                    DownloadWorkbenchWindowController.shared.show(
                        selectedTaskID: controller.downloadSnapshots[item.repoID]?.taskID
                    )
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - 卡片 3：本地规则整理与个人词库

    private var rulesAndDictionaryCard: some View {
        let palette = SettingsPalette(colorScheme)
        return SettingsCard(
            title: L("本地整理与个人词库"),
            headerTrailing: {
                SettingsStatusPill(text: L("%ld 条词条", config.dictionary.count))
            },
            footer: L("词库采用最长匹配优先与单遍扫描，防止规则之间产生链式循环替换。")
        ) {
            SettingsToggleRow(
                symbol: "text.badge.checkmark",
                title: L("本地规则整理（纯离线 · 零延迟）"),
                subtitle: L("开启后按下列规则轻量清洗口述文本"),
                isOn: $config.localRulesEnabled
            )
            .settingsAnchor(.voiceInputRules)

            SettingsCardDivider()
            SettingsToggleRow(
                symbol: "textformat.size",
                title: L("中英与数字间自动补空格"),
                isOn: $config.autoCJKLatinSpacing
            )
            .disabled(!config.localRulesEnabled)

            SettingsCardDivider()
            SettingsToggleRow(
                symbol: "scissors",
                title: L("口水词轻量过滤（保护引号与反引号内原文）"),
                isOn: $config.filterFillerWords
            )
            .disabled(!config.localRulesEnabled)

            SettingsCardDivider()
            SettingsToggleRow(
                symbol: "character.textbox",
                title: L("常见技术术语规范（如 Git Hub → GitHub）"),
                isOn: $config.normalizeTechTerms
            )
            .disabled(!config.localRulesEnabled)

            SettingsCardDivider()
            SettingsRow(
                symbol: "text.quote",
                title: L("标点风格")
            ) {
                SettingsSegmentedControl(
                    items: VoicePunctuationStyle.allCases,
                    selection: $config.punctuationStyle,
                    title: \.title,
                    equalWidth: false
                )
            }
            .disabled(!config.localRulesEnabled)

            SettingsCardDivider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "book.closed.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text(L("个人词库"))
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    TextField(L("搜原词、别名或拼音…"), text: $ui.glossarySearch)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 170)
                    Menu {
                        Button(L("导入 JSON…"), action: importDictionary)
                        Button(L("导出 JSON…"), action: exportDictionary)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 24)
                }

                HStack(spacing: 6) {
                    TextField(L("误听别名（如 prism kit）"), text: $ui.newAlias)
                        .textFieldStyle(.roundedBorder)
                    Text("→").foregroundStyle(.secondary)
                    TextField(L("标准词（如 PrismKit）"), text: $ui.newReplacement)
                        .textFieldStyle(.roundedBorder)
                    Button(L("+ 新增")) {
                        let a = ui.newAlias.trimmingCharacters(in: .whitespacesAndNewlines)
                        let r = ui.newReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !a.isEmpty, !r.isEmpty else { return }
                        config.dictionary.insert(VoiceDictionaryEntry(alias: a, replacement: r), at: 0)
                        ui.newAlias = ""
                        ui.newReplacement = ""
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }

                if filteredDictionary.isEmpty {
                    Text(L("暂无词条"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.nestedCardFill))
                } else {
                    ScrollView(.vertical) {
                        VStack(spacing: 0) {
                            ForEach(Array(filteredDictionary.enumerated()), id: \.element.id) { index, entry in
                                if index > 0 { SettingsCardDivider() }
                                HStack(spacing: 8) {
                                    Text(entry.alias)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.secondary)
                                    Text("→")
                                        .foregroundStyle(.tertiary)
                                    Text(entry.replacement)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Spacer()
                                    Button {
                                        config.dictionary.removeAll { $0.id == entry.id }
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .font(.system(size: 13, weight: .medium))
                                            .frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(HoverIconStyle(color: .red, size: .row))
                                    .accessibilityLabel(L("移除"))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                            }
                        }
                    }
                    .frame(maxHeight: 200)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.nestedCardFill))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .disabled(!config.enabled)
    }

    // MARK: - 隐私应用折叠区

    private var privacyDisclosureCard: some View {
        SettingsDisclosureCard(
            symbol: "lock.shield.fill",
            symbolColor: VoiceContrastColor.tealText(colorScheme),
            title: L("隐私应用与密码框保护"),
            subtitle: L("命中密码框或下方名单时，强制纯本地识别并跳过 AI 润色")
        ) {
            ExcludedAppsCardContent(
                bundleIDs: $config.privateAppBundleIDs,
                title: L("添加隐私应用…"),
                emptyTitle: L("暂无额外隐私应用"),
                emptySubtitle: L("系统密码框始终自动受保护")
            )
        }
    }

    // MARK: - 卡片 4：AI 润色（默认关闭折叠）

    private var optionalAIPolishCard: some View {
        let palette = SettingsPalette(colorScheme)
        return SettingsCard(
            title: L("AI 润色"),
            headerTrailing: {
                SettingsStatusPill(
                    text: config.aiPolishEnabled ? L("已开启") : L("可选 · 默认关闭"),
                    dotColor: config.aiPolishEnabled ? .indigo : nil,
                    tint: config.aiPolishEnabled ? .indigo : .secondary
                )
            }
        ) {
            SettingsToggleRow(
                symbol: "sparkles",
                symbolColor: config.aiPolishEnabled ? .indigo : .secondary,
                title: L("AI 润色"),
                subtitle: L("可选增强：关闭时仅使用纯本地识别与规则整理，零额外等待与网络请求"),
                isOn: $config.aiPolishEnabled
            )
            .settingsAnchor(.voiceInputAIPolish)
            .onChange(of: config.aiPolishEnabled) {
                if config.aiPolishEnabled {
                    Task { await controller.refreshLLMDiscovery() }
                }
            }

            if config.aiPolishEnabled {
                SettingsCardDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("安全规则：遇到密码框或隐私名单应用时，本次听写自动跳过润色并强制纯本地识别。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    HStack {
                        SettingsSegmentedControl(
                            items: VoiceAIPolishSource.allCases,
                            selection: $config.aiPolishSource,
                            title: \.title,
                            equalWidth: false
                        )
                        Spacer()
                        Button(L("重新探测")) {
                            Task { await controller.refreshLLMDiscovery() }
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }

                    HStack(spacing: 8) {
                        Text(L("润色强度"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        SettingsSegmentedControl(
                            items: VoiceAIPolishLevel.allCases,
                            selection: $config.aiPolishLevel,
                            title: \.title,
                            equalWidth: false
                        )
                        Spacer()
                        Button(ui.isTestingPolish ? L("测试中…") : L("测试润色")) {
                            ui.isTestingPolish = true
                            ui.polishTestFeedback = nil
                            let cfgSnapshot = config
                            Task {
                                let res = await controller.testAIPolish(config: cfgSnapshot)
                                ui.isTestingPolish = false
                                switch res {
                                case .success(let out):
                                    ui.polishTestIsError = false
                                    ui.polishTestFeedback = L("润色成功：%@", out)
                                case .failure(let err):
                                    ui.polishTestIsError = true
                                    ui.polishTestFeedback = err.localizedDescription
                                }
                            }
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                        .disabled(ui.isTestingPolish)
                    }

                    if let feedback = ui.polishTestFeedback {
                        Text(feedback)
                            .font(.system(size: 11.5))
                            .foregroundStyle(ui.polishTestIsError ? VoiceContrastColor.dangerText(colorScheme) : VoiceContrastColor.successText(colorScheme))
                            .lineLimit(2)
                    }

                    if config.aiPolishSource == .manualEndpoint || controller.discoveredLLMModels.isEmpty {
                        HStack(spacing: 8) {
                            TextField(L("接口地址"), text: $config.aiPolishEndpoint)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))
                            TextField(L("模型名称"), text: $config.aiPolishModelID)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))
                                .frame(width: 180)
                        }
                    }

                    if !controller.discoveredLLMModels.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(Array(controller.discoveredLLMModels.enumerated()), id: \.element.id) { idx, llm in
                                if idx > 0 { SettingsCardDivider() }
                                HStack(spacing: 8) {
                                    Text(llm.displayName)
                                        .font(.system(size: 12))
                                    if llm.isHotLoaded {
                                        SettingsStatusPill(
                                            text: L("已热加载"),
                                            symbol: "flame.fill",
                                            tint: VoiceContrastColor.successText(colorScheme)
                                        )
                                    } else if !llm.isServiceOnline {
                                        SettingsStatusPill(
                                            text: llm.origin.label,
                                            symbol: "moon.zzz.fill",
                                            tint: VoiceContrastColor.warningText(colorScheme)
                                        )
                                    } else {
                                        SettingsStatusPill(text: llm.origin.label)
                                    }
                                    Spacer()
                                    Button(config.aiPolishModelID == llm.modelID ? L("已选择") : L("选择")) {
                                        config.aiPolishModelID = llm.modelID
                                        config.aiPolishEndpoint = llm.endpoint
                                    }
                                    .nativeButtonHover()
                                    .controlSize(.regular)
                                    .frame(minHeight: 28)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.nestedCardFill))
                    } else {
                        Text(L("未发现本机 Ollama / LM Studio 模型，可在下方手动填写接口或前往翻译页配置。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }

                    if config.aiPolishSource == .translationReuse && selection.tab == .voiceInput {
                        Button(L("前往翻译页配置…")) {
                            selection.reveal(.translationProvider, in: .translation)
                        }
                        .buttonStyle(.hoverLink)
                        .font(.system(size: 11.5))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .disabled(!config.enabled)
    }

    // MARK: - 最近听写历史

    private var recentHistoryCard: some View {
        SettingsCard(
            title: L("最近听写记录"),
            headerTrailing: {
                if !controller.history.isEmpty {
                    Button(L("清空")) {
                        controller.clearHistory()
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
        ) {
            if controller.history.isEmpty {
                SettingsRow(
                    symbol: "clock",
                    title: L("暂无听写记录"),
                    subtitle: L("隐私应用与密码框内的听写不会记录")
                ) {
                    EmptyView()
                }
            } else {
                ForEach(Array(controller.history.prefix(8).enumerated()), id: \.element.id) { idx, entry in
                    if idx > 0 { SettingsCardDivider() }
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.finalText)
                                .font(.system(size: 12.5))
                                .lineLimit(2)
                            Text("\(entry.engineLabel) · \(entry.targetAppName) · \(String(format: "%.1fs", entry.durationSeconds))")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(entry.finalText, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(HoverIconStyle(size: .row))
                        .accessibilityLabel(L("复制"))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    // MARK: - 辅助方法

    private func syncMirrorModeFromConfig() {
        let trimmed = config.hfMirrorURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            ui.mirrorMode = .official
        } else if trimmed == HuggingFaceDownloader.mirrorChinaEndpoint {
            ui.mirrorMode = .hfMirror
        } else {
            ui.mirrorMode = .custom
        }
    }

    private func addScanDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !config.customScanDirectories.contains(url.path) {
            config.customScanDirectories.append(url.path)
            Task { await controller.refreshDiscovery() }
        }
    }

    private func importDictionary() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url),
              let imported = try? VoiceTextProcessor.importDictionaryJSON(data) else {
            return
        }
        config.dictionary.append(contentsOf: imported)
    }

    private func exportDictionary() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "prismkit-voice-dictionary.json"
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? VoiceTextProcessor.exportDictionaryJSON(config.dictionary) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - 手动添加与纠偏弹窗

@MainActor
private final class VoiceManualModelSheetState: ObservableObject {
    @Published var tab: VoiceSettingsUIState.VoiceManualSheetTab
    @Published var selectedPath = ""
    @Published var customName = ""
    @Published var archOverride: VoiceONNXArchitecture?
    @Published var modelOverridePath = ""
    @Published var tokensOverridePath = ""
    @Published var report: VoiceModelInspectionResult?
    @Published var repoInput = ""
    @Published var repoInspection: VoiceHFRepoInspection?
    @Published var isProbingRepo = false
    @Published var repoError: String?

    init(initialTab: VoiceSettingsUIState.VoiceManualSheetTab) {
        self.tab = initialTab
    }
}

private struct VoiceManualModelSheet: View {
    @Binding var config: VoiceInputConfig
    @ObservedObject var controller: VoiceInputController
    let onDismiss: () -> Void
    @StateObject private var state: VoiceManualModelSheetState
    @Environment(\.colorScheme) private var colorScheme

    init(
        config: Binding<VoiceInputConfig>,
        controller: VoiceInputController,
        initialTab: VoiceSettingsUIState.VoiceManualSheetTab,
        onDismiss: @escaping () -> Void
    ) {
        self._config = config
        self.controller = controller
        self.onDismiss = onDismiss
        self._state = StateObject(wrappedValue: VoiceManualModelSheetState(initialTab: initialTab))
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            Text(L("手动添加语音模型"))
                .font(.headline)

            SettingsSegmentedControl(
                items: VoiceSettingsUIState.VoiceManualSheetTab.allCases,
                selection: $state.tab,
                title: \.title,
                equalWidth: true
            )

            if state.tab == .localFolder {
                HStack(spacing: 8) {
                    Text(state.selectedPath.isEmpty ? L("尚未选择文件夹或模型文件") : state.selectedPath)
                        .font(.system(size: 12))
                        .foregroundStyle(state.selectedPath.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer()
                    Button(L("选择文件夹…")) { chooseLocal(directory: true) }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    Button(L("选择文件…")) { chooseLocal(directory: false) }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.nestedCardFill))

                if let report = state.report {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: report.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(report.isReady ? VoiceContrastColor.successText(colorScheme) : VoiceContrastColor.warningText(colorScheme))
                            Text(report.summary)
                                .font(.system(size: 12.5, weight: .medium))
                        }

                        if !report.isExcludedNonASR {
                            Picker(L("手动指定架构"), selection: Binding(
                                get: { state.archOverride ?? report.architecture ?? .senseVoice },
                                set: {
                                    state.archOverride = $0
                                    reinspect()
                                }
                            )) {
                                ForEach(VoiceONNXArchitecture.allCases.filter { $0 != .unsupportedFormat }) { arch in
                                    Text(arch.title).tag(arch)
                                }
                            }
                            .frame(maxWidth: 260)

                            HStack {
                                Text(L("主模型权重"))
                                    .font(.system(size: 12))
                                Spacer()
                                Button(L("补选 *.onnx…")) {
                                    if let p = pickFile(allowed: ["onnx"]) {
                                        state.modelOverridePath = p
                                        reinspect()
                                    }
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                            }
                            HStack {
                                Text(L("词表 tokens.txt"))
                                    .font(.system(size: 12))
                                Spacer()
                                Button(L("补选 tokens.txt…")) {
                                    if let p = pickFile(allowed: ["txt"]) {
                                        state.tokensOverridePath = p
                                        reinspect()
                                    }
                                }
                                .nativeButtonHover()
                                .controlSize(.regular)
                                .frame(minHeight: 28)
                            }
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.nestedCardFill))
                }
            } else {
                HStack(spacing: 8) {
                    TextField("owner/repo", text: $state.repoInput)
                        .textFieldStyle(.roundedBorder)
                    Button(L("探查仓库文件")) {
                        Task { await probeRepo() }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .disabled(state.isProbingRepo)
                }

                if let err = state.repoError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(VoiceContrastColor.dangerText(colorScheme))
                }
                if let info = state.repoInspection {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("发现 %ld 个必需文件 · 约 %@", info.files.count, VoicePaths.formatBytes(info.totalBytes)))
                            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        if let arch = info.architecture {
                            Text(L("预测架构：%@", arch.title))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.nestedCardFill))
                }
            }

            Spacer(minLength: 4)

            HStack {
                Spacer()
                Button(L("取消"), action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                if state.tab == .localFolder {
                    Button(L("添加并使用")) {
                        guard let report = state.report, report.isReady else { return }
                        let record = VoiceCustomModelRecord(
                            displayName: state.customName.isEmpty ? report.displayName : state.customName,
                            rootPath: report.rootPath,
                            architectureOverride: state.archOverride,
                            fileOverrides: VoiceModelFileOverrides(
                                model: state.modelOverridePath.isEmpty ? nil : state.modelOverridePath,
                                tokens: state.tokensOverridePath.isEmpty ? nil : state.tokensOverridePath
                            )
                        )
                        config.customModels.removeAll { $0.rootPath == record.rootPath }
                        config.customModels.insert(record, at: 0)
                        config.selectedASRSource = .customLocal(id: record.id)
                        Task { await controller.refreshDiscovery() }
                        onDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.report?.isReady != true)
                } else {
                    Button(L("开始下载")) {
                        let repo = state.repoInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard HuggingFaceDownloader.isValidRepoID(repo) else { return }
                        Task { await controller.downloadHFModel(repoID: repo) }
                        onDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.repoInspection?.files.isEmpty != false)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .frame(minHeight: 360)
    }

    private func chooseLocal(directory: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !directory
        panel.canChooseDirectories = directory
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.selectedPath = url.path
        state.modelOverridePath = ""
        state.tokensOverridePath = ""
        reinspect()
    }

    private func pickFile(allowed: [String]) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = allowed.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK else { return nil }
        return panel.url?.path
    }

    private func reinspect() {
        guard !state.selectedPath.isEmpty else { return }
        state.report = LocalModelInspector.inspect(
            path: state.selectedPath,
            overrideArchitecture: state.archOverride,
            overrides: VoiceModelFileOverrides(
                model: state.modelOverridePath.isEmpty ? nil : state.modelOverridePath,
                tokens: state.tokensOverridePath.isEmpty ? nil : state.tokensOverridePath
            )
        )
    }

    private func probeRepo() async {
        let repo = state.repoInput.trimmingCharacters(in: .whitespacesAndNewlines)
        state.isProbingRepo = true
        state.repoError = nil
        defer { state.isProbingRepo = false }
        do {
            state.repoInspection = try await HuggingFaceDownloader.shared.inspectRepo(
                repoID: repo,
                mirrorURL: config.hfMirrorURL
            )
        } catch {
            state.repoError = error.localizedDescription
            state.repoInspection = nil
        }
    }
}
