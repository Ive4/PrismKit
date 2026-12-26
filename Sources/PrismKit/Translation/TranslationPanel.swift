// SPDX-License-Identifier: MIT

import AppKit
import AVFoundation
import SwiftUI

/// 翻译弹窗的共享状态（严格避免在 SwiftUI 视图内使用 @State）。
@MainActor
final class TranslationViewModel: ObservableObject {
    @Published var sourceText = "" {
        didSet {
            guard sourceText != oldValue else { return }
            scheduleTranslation()
        }
    }
    @Published var sourceLanguage: TranslationLanguage = .auto {
        didSet {
            guard sourceLanguage != oldValue else { return }
            triggerTranslationNow()
        }
    }
    @Published var targetLanguage: TranslationLanguage = .zhCN {
        didSet {
            guard targetLanguage != oldValue else { return }
            triggerTranslationNow()
        }
    }
    @Published var result: TranslationResult?
    @Published var errorMessage: String?
    @Published var isTranslating = false
    @Published var isPinned = false
    @Published var copiedFeedback = false
    @Published var currentConfig = TranslationConfig()
    @Published var isConfigurationError = false

    var activeProvider: TranslationProviderKind { currentConfig.provider }

    var configProvider: () -> TranslationConfig = { ConfigStore.shared.config.translation }
    var onClose: () -> Void = {}
    var onPinnedChanged: (Bool) -> Void = { _ in }
    var onSelectProvider: (TranslationProviderKind) -> Void = { _ in }
    var onOpenSettings: () -> Void = {}

    private var debounceTask: Task<Void, Never>?
    private var translateTask: Task<Void, Never>?
    private var copiedResetTask: Task<Void, Never>?
    private let synthesizer = AVSpeechSynthesizer()
    private var suppressAutoTranslate = false

    func applyConfig(_ config: TranslationConfig) {
        currentConfig = config
        if sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            suppressAutoTranslate = true
            targetLanguage = config.defaultTargetLanguage == .auto ? .zhCN : config.defaultTargetLanguage
            suppressAutoTranslate = false
        }
    }

    func prepare(text: String, target: TranslationLanguage? = nil, prefilledResult: TranslationResult? = nil) {
        let cfg = configProvider()
        currentConfig = cfg
        debounceTask?.cancel()
        translateTask?.cancel()

        suppressAutoTranslate = true
        sourceText = text
        sourceLanguage = .auto
        if let prefilledResult {
            targetLanguage = prefilledResult.targetLanguage
            result = prefilledResult
            errorMessage = nil
            isConfigurationError = false
            isTranslating = false
            suppressAutoTranslate = false
            return
        }
        if let target, target != .auto {
            targetLanguage = target
        } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            targetLanguage = TranslationLanguage.resolveTarget(
                for: text,
                preferred: cfg.defaultTargetLanguage,
                secondary: cfg.secondaryTargetLanguage
            )
        } else {
            targetLanguage = cfg.defaultTargetLanguage == .auto ? .zhCN : cfg.defaultTargetLanguage
        }
        result = nil
        errorMessage = nil
        isConfigurationError = false
        suppressAutoTranslate = false

        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerTranslationNow()
        }
    }

    func togglePinned() {
        isPinned.toggle()
        onPinnedChanged(isPinned)
    }

    func swapLanguages() {
        let newSource = targetLanguage
        let newTarget: TranslationLanguage
        if sourceLanguage != .auto {
            newTarget = sourceLanguage
        } else if let detected = result?.detectedSource, detected != .auto {
            newTarget = detected
        } else {
            let cfg = configProvider()
            newTarget = newSource == cfg.defaultTargetLanguage ? cfg.secondaryTargetLanguage : cfg.defaultTargetLanguage
        }
        let nextText = result?.translatedText ?? sourceText
        suppressAutoTranslate = true
        sourceLanguage = newSource
        targetLanguage = newTarget == .auto ? .en : newTarget
        if !nextText.isEmpty {
            sourceText = nextText
        }
        suppressAutoTranslate = false
        triggerTranslationNow()
    }

    func clear() {
        debounceTask?.cancel()
        translateTask?.cancel()
        suppressAutoTranslate = true
        sourceText = ""
        result = nil
        errorMessage = nil
        isConfigurationError = false
        isTranslating = false
        suppressAutoTranslate = false
    }

    func copyTranslation() {
        guard let text = result?.translatedText, !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        copiedFeedback = true
        copiedResetTask?.cancel()
        copiedResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            self?.copiedFeedback = false
        }
    }

    func speakTranslation() {
        guard let res = result, !res.translatedText.isEmpty else { return }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: res.translatedText)
        utterance.voice = AVSpeechSynthesisVoice(language: res.targetLanguage.speechLocale)
        synthesizer.speak(utterance)
    }

    func cancelPending() {
        debounceTask?.cancel()
        translateTask?.cancel()
        isTranslating = false
    }

    private func scheduleTranslation() {
        guard !suppressAutoTranslate else { return }
        debounceTask?.cancel()
        translateTask?.cancel()
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            result = nil
            errorMessage = nil
            isTranslating = false
            return
        }
        let cfg = configProvider()
        if sourceLanguage == .auto {
            let smartTarget = TranslationLanguage.resolveTarget(
                for: trimmed,
                preferred: cfg.defaultTargetLanguage,
                secondary: cfg.secondaryTargetLanguage
            )
            if smartTarget != targetLanguage {
                suppressAutoTranslate = true
                targetLanguage = smartTarget
                suppressAutoTranslate = false
            }
        }
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 320_000_000)
            guard !Task.isCancelled else { return }
            self?.triggerTranslationNow()
        }
    }

    func triggerTranslationNow() {
        guard !suppressAutoTranslate else { return }
        debounceTask?.cancel()
        translateTask?.cancel()
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            result = nil
            errorMessage = nil
            isTranslating = false
            return
        }
        let src = sourceLanguage
        let dst = targetLanguage
        let cfg = configProvider()
        currentConfig = cfg
        isTranslating = true
        errorMessage = nil
        isConfigurationError = false

        translateTask = Task { @MainActor [weak self] in
            do {
                let translated = try await TranslationService.shared.translate(
                    text: trimmed,
                    source: src,
                    target: dst,
                    config: cfg
                )
                guard !Task.isCancelled, let self else { return }
                self.result = translated
                self.errorMessage = nil
                self.isConfigurationError = false
                self.isTranslating = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.errorMessage = error.localizedDescription
                self.isConfigurationError = (error as? TranslationError)?.isConfigurationError == true
                self.isTranslating = false
            }
        }
    }
}

/// 独立悬浮翻译面板（无标题栏圆角毛玻璃窗口，支持钉住与 Esc 关闭）。
final class TranslationPanel: NSPanel {
    var onEscape: () -> Void = {}
    var onResignKey: () -> Void = {}

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == KeyCode.escape {
            onEscape()
            return
        }
        super.sendEvent(event)
    }

    override func resignKey() {
        super.resignKey()
        onResignKey()
    }
}

/// 独立翻译窗口控制器，同时管理「划词翻译」与「选中文字右键浮钮」。
@MainActor
final class TranslationController {
    private static let idleTearDownDelay: TimeInterval = 60

    private let configStore: ConfigStore
    private let model = TranslationViewModel()
    private var panel: TranslationPanel?
    private var idleTearDownWork: DispatchWorkItem?
    private let rightClickBubble = TranslationRightClickBubble()

    var isVisible: Bool { panel?.isVisible == true }
    var isPanelLoaded: Bool { panel != nil }
    var hasScheduledIdleTearDown: Bool { idleTearDownWork != nil }
    var onOpenSettings: () -> Void = {}

    deinit {
        idleTearDownWork?.cancel()
    }

    init(configStore: ConfigStore) {
        self.configStore = configStore
        model.configProvider = { [weak configStore] in
            configStore?.config.translation ?? TranslationConfig()
        }
        model.onClose = { [weak self] in self?.hide() }
        model.onPinnedChanged = { [weak self] pinned in
            self?.panel?.level = pinned ? .floating : .popUpMenu
        }
        model.onSelectProvider = { [weak self] provider in
            self?.switchProvider(to: provider)
        }
        model.onOpenSettings = { [weak self] in self?.onOpenSettings() }
        rightClickBubble.onTranslate = { [weak self] text in
            self?.show(text: text)
        }
    }

    private func switchProvider(to provider: TranslationProviderKind) {
        configStore.config.translation.provider = provider
        let cfg = configStore.config.translation
        model.applyConfig(cfg)
        if provider.isConfigured(in: cfg) {
            if !model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.triggerTranslationNow()
            }
        } else {
            onOpenSettings()
        }
    }

    func applyConfig() {
        let cfg = configStore.config.translation
        model.applyConfig(cfg)
        let enableContext = cfg.enabled && cfg.contextMenuEnabled
        rightClickBubble.setEnabled(enableContext)
        TranslationServicesProvider.shared.isEnabled = enableContext
        TranslationServicesProvider.shared.onTranslate = { [weak self] text in
            self?.show(text: text)
        }
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show(text: String? = nil, target: TranslationLanguage? = nil, prefilledResult: TranslationResult? = nil) {
        guard configStore.config.translation.enabled else { return }
        cancelIdleTearDown()
        rightClickBubble.hide()
        let panel = ensurePanel()
        if let text {
            model.prepare(text: text, target: target, prefilledResult: prefilledResult)
        } else {
            model.applyConfig(configStore.config.translation)
        }
        if !panel.isVisible {
            positionPanel(panel)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        model.cancelPending()
        panel?.orderOut(nil)
        scheduleIdleTearDown()
    }

    func releaseIdleMemory() {
        guard !isVisible else { return }
        tearDownPanel()
        Task { await TranslationService.shared.clearCache() }
    }

    private func cancelIdleTearDown() {
        idleTearDownWork?.cancel()
        idleTearDownWork = nil
    }

    private func scheduleIdleTearDown() {
        cancelIdleTearDown()
        guard panel != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible else { return }
                self.tearDownPanel()
            }
        }
        idleTearDownWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleTearDownDelay, execute: work)
    }

    func tearDownPanel() {
        cancelIdleTearDown()
        guard let panel else { return }
        panel.onEscape = {}
        panel.onResignKey = {}
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
        self.panel = nil
        MemoryReclaimer.scheduleRelief()
    }

    /// 划词翻译：优先直接通过 AX 读取选中文本（零副作用）；读不到时模拟 ⌘C 读取剪贴板。
    func translateSelection() {
        guard configStore.config.translation.enabled else { return }
        if let axText = FocusInspector().selectedText() {
            show(text: axText)
            return
        }
        let pb = NSPasteboard.general
        let previousCount = pb.changeCount
        Synthetic.afterModifiersReleased { [weak self] in
            Synthetic.tap(KeyStroke(KeyCode.c, .maskCommand))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                guard let self else { return }
                let captured: String?
                if pb.changeCount != previousCount,
                   let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !str.isEmpty {
                    captured = str
                } else {
                    captured = nil
                }
                self.show(text: captured ?? "")
            }
        }
    }

    private func ensurePanel() -> TranslationPanel {
        if let panel { return panel }
        let frame = NSRect(x: 0, y: 0, width: 520, height: 390)
        let panel = TranslationPanel(contentRect: frame)
        panel.onEscape = { [weak self] in self?.hide() }
        panel.onResignKey = { [weak self] in
            guard let self, !self.model.isPinned else { return }
            self.hide()
        }
        let host = NSHostingView(rootView: TranslationView(model: model))
        panel.contentView = host
        self.panel = panel
        return panel
    }

    private func positionPanel(_ panel: TranslationPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let size = panel.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.minY + (visible.height - size.height) * 0.62
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }
}

/// 翻译弹窗 SwiftUI 内容视图（不使用 @State）。
struct TranslationView: View {
    @ObservedObject var model: TranslationViewModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        VStack(spacing: 0) {
            headerBar
            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)
            sourceEditor
            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)
            resultSection
        }
        .frame(width: 520, height: 390)
        .background(shape.fill(PrismColors.surfaceBase))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .clipShape(shape)
    }

    private var headerBar: some View {
        HStack(spacing: PrismSpacing.xSmall) {
            RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                .fill(PrismColors.fillSecondary)
                .frame(width: 24, height: 24)
                .overlay(
                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
                .overlay {
                    Image(systemName: "character.book.closed.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                }

            Picker("", selection: $model.sourceLanguage) {
                ForEach(TranslationLanguage.allCases) { lang in
                    Text(lang.title).tag(lang)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.regular)
            .frame(maxWidth: 120)

            Button {
                model.swapLanguages()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("互换源语种与目标语种"))

            Picker("", selection: $model.targetLanguage) {
                ForEach(TranslationLanguage.targetLanguages) { lang in
                    Text(lang.title).tag(lang)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.regular)
            .frame(maxWidth: 120)

            Spacer(minLength: PrismSpacing.xxSmall)

            Menu {
                ForEach(TranslationProviderKind.freeProviders) { provider in
                    providerMenuItem(provider)
                }
                Divider()
                ForEach(TranslationProviderKind.apiProviders) { provider in
                    providerMenuItem(provider)
                }
            } label: {
                HStack(spacing: 3) {
                    Text(model.activeProvider.shortTitle)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PrismColors.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(PrismColors.fillSecondary)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(L("切换翻译引擎"))

            Button {
                model.togglePinned()
            } label: {
                Image(systemName: model.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(model.isPinned ? PrismColors.textPrimary : PrismColors.textSecondary)
            }
            .buttonStyle(.prism(model.isPinned ? .soft : .quiet, size: .small, width: .square))
            .help(model.isPinned ? L("取消钉住窗口") : L("钉住窗口（失去焦点不关闭）"))

            Button {
                model.onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("关闭（Esc）"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(PrismColors.surfaceCard)
    }

    private var sourceEditor: some View {
        VStack(alignment: .leading, spacing: PrismSpacing.xxSmallPlus) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $model.sourceText)
                    .font(.system(size: 14))
                    .foregroundStyle(PrismColors.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .frame(height: 112)

                if model.sourceText.isEmpty {
                    Text(L("输入或粘贴要翻译的文字…"))
                        .font(.system(size: 14))
                        .foregroundStyle(PrismColors.textTertiary)
                        .padding(.horizontal, 15)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
            }

            HStack(spacing: PrismSpacing.xSmall) {
                if let detected = model.result?.detectedSource, model.sourceLanguage == .auto {
                    Text(L("检测到：%@", detected.title))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                }
                Spacer(minLength: 0)
                if !model.sourceText.isEmpty {
                    Button(L("清空")) {
                        model.clear()
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }
                Button(L("翻译")) {
                    model.triggerTranslationNow()
                }
                .buttonStyle(.prism(.primary, size: .regular))
                .disabled(model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isTranslating)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
        .background(PrismColors.surfaceBase)
    }

    private var resultSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if model.isTranslating && model.result == nil {
                        HStack(spacing: PrismSpacing.xSmall) {
                            ProgressView().controlSize(.small)
                            Text(L("正在翻译…"))
                                .font(.system(size: 13.5))
                                .foregroundStyle(PrismColors.textSecondary)
                        }
                        .padding(.top, 4)
                    } else if let error = model.errorMessage {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top, spacing: PrismSpacing.xSmall) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(PrismColors.statusCheckText)
                                    .padding(.top, 2)
                                Text(error)
                                    .font(PrismTypography.body)
                                    .foregroundStyle(PrismColors.textSecondary)
                                    .textSelection(.enabled)
                            }
                            HStack(spacing: PrismSpacing.xSmall) {
                                Button {
                                    model.triggerTranslationNow()
                                } label: {
                                    Label(L("重试"), systemImage: "arrow.clockwise")
                                }
                                .buttonStyle(.prism(.secondary, size: .small))

                                settingsErrorActionButton
                            }
                        }
                        .padding(.top, 4)
                    } else if let result = model.result {
                        Text(result.translatedText)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if let phonetic = result.pronunciation, !phonetic.isEmpty {
                            Text("/ \(phonetic) /")
                                .font(PrismTypography.callout)
                                .foregroundStyle(PrismColors.textSecondary)
                                .textSelection(.enabled)
                        }

                        if !result.dictionaryEntries.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(result.dictionaryEntries.prefix(4), id: \.partOfSpeech) { entry in
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(entry.partOfSpeech)
                                            .font(PrismTypography.metadata.weight(.semibold))
                                            .foregroundStyle(PrismColors.statusInfoText)
                                            .frame(width: 44, alignment: .leading)
                                        Text(entry.terms.joined(separator: "、"))
                                            .font(PrismTypography.callout)
                                            .foregroundStyle(PrismColors.textSecondary)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                            .padding(.top, 2)
                        }
                    } else {
                        Text(L("译文将显示在这里"))
                            .font(.system(size: 13.5))
                            .foregroundStyle(PrismColors.textTertiary)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)

            HStack(spacing: 10) {
                if model.isTranslating && model.result != nil {
                    ProgressView().controlSize(.mini)
                }
                if let result = model.result {
                    Text("\(result.languageSummary) · \(result.providerName)")
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textSecondary)
                }
                Spacer(minLength: 0)
                Button {
                    model.speakTranslation()
                } label: {
                    Label(L("朗读"), systemImage: "speaker.wave.2")
                }
                .buttonStyle(.prism(.secondary, size: .regular))
                .disabled(model.result == nil)

                Button {
                    model.copyTranslation()
                } label: {
                    Label(model.copiedFeedback ? L("已复制") : L("复制译文"),
                          systemImage: model.copiedFeedback ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.prism(.secondary, size: .regular))
                .disabled(model.result == nil)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(PrismColors.surfaceCard)
    }

    @ViewBuilder
    private func providerMenuItem(_ provider: TranslationProviderKind) -> some View {
        let selected = model.activeProvider == provider
        let configured = provider.isConfigured(in: model.currentConfig)
        Button {
            model.onSelectProvider(provider)
        } label: {
            HStack {
                Text(configured ? provider.title : "\(provider.title) · \(L("未配置"))")
                if selected {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private var settingsErrorActionButton: some View {
        Button {
            model.onOpenSettings()
        } label: {
            Label(L("引擎设置"), systemImage: "gearshape")
        }
        .buttonStyle(.prism(model.isConfigurationError ? .primary : .secondary, size: .small))
    }
}

/// 选中文字后右键弹出的轻量「翻译」悬浮胶囊按钮（不抢焦点、不干扰原右键菜单，受设置开关控制）。
@MainActor
final class TranslationRightClickBubble {
    var onTranslate: (String) -> Void = { _ in }

    private var enabled = false
    private var rightClickMonitor: Any?
    private var dismissMonitor: Any?
    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?
    private var pendingText: String = ""

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        if enabled {
            installMonitors()
        } else {
            removeMonitors()
            hide()
        }
    }

    func hide() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        panel?.orderOut(nil)
        pendingText = ""
    }

    private func installMonitors() {
        guard rightClickMonitor == nil else { return }
        rightClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .rightMouseDown) { [weak self] _ in
            let mouse = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleGlobalRightClick(at: mouse)
            }
        }
        dismissMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .keyDown, .scrollWheel]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hide()
            }
        }
    }

    private func removeMonitors() {
        if let rightClickMonitor {
            NSEvent.removeMonitor(rightClickMonitor)
            self.rightClickBubbleCleanup(monitor: rightClickMonitor)
            self.rightClickMonitor = nil
        }
        if let dismissMonitor {
            NSEvent.removeMonitor(dismissMonitor)
            self.dismissMonitor = nil
        }
    }

    private func rightClickBubbleCleanup(monitor: Any) {
        _ = monitor
    }

    private func handleGlobalRightClick(at mouse: NSPoint) {
        guard enabled else { return }
        hide()
        // 通过 AX 只读读取当前焦点控件的选中文字（不发 ⌘C、不碰剪贴板）
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let selected = FocusInspector().selectedText()
            guard let selected, !selected.isEmpty, selected.count <= 2000 else { return }
            DispatchQueue.main.async { [weak self] in
                self?.showBubble(text: selected, near: mouse)
            }
        }
    }

    private func showBubble(text: String, near mouse: NSPoint) {
        guard enabled else { return }
        pendingText = text
        let panel = ensurePanel()
        let size = NSSize(width: 92, height: 32)
        // 放在鼠标右上方偏一点，避开正下方展开的系统右键菜单
        var origin = NSPoint(x: mouse.x + 12, y: mouse.y + 12)
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()

        let work = DispatchWorkItem { [weak self] in
            self?.hide()
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: work)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 92, height: 32),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.contentView = NSHostingView(rootView: RightClickTranslatePill { [weak self] in
            guard let self else { return }
            let text = self.pendingText
            self.hide()
            if !text.isEmpty {
                self.onTranslate(text)
            }
        })
        self.panel = p
        return p
    }
}

private struct RightClickTranslatePill: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: 5) {
                    Image(systemName: "character.book.closed.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(L("翻译"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                }
                .padding(.horizontal, 11)
                .frame(width: 92, height: 32)
                .background(
                    Capsule(style: .continuous)
                        .fill(hovering ? PrismColors.surfaceCardHover : PrismColors.surfaceRaised)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(hovering ? PrismColors.borderStrong : PrismColors.borderSubtle, lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
                .contentShape(Capsule(style: .continuous))
            }
        }
        .buttonStyle(.plain)
    }
}

/// macOS 系统「服务」提供者：响应原生右键菜单中的「使用 PrismKit 翻译」。
final class TranslationServicesProvider: NSObject {
    static let shared = TranslationServicesProvider()

    @MainActor var isEnabled = true
    @MainActor var onTranslate: ((String) -> Void)?

    @objc func translateSelectedText(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let text = pboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { return }
        Task { @MainActor in
            guard self.isEnabled else { return }
            self.onTranslate?(text)
        }
    }
}
