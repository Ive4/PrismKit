// SPDX-License-Identifier: MIT

import AppKit
import AVFoundation
import Combine
import Foundation
import Speech

/// 语音相关系统权限下一步动作的纯决策结果（便于单元测试覆盖全部授权状态）。
enum VoicePermissionAction: Equatable, Sendable {
    case alreadyGranted
    case requestSystemPrompt
    case openSystemSettings

    static func forMicrophone(_ status: AVAuthorizationStatus) -> VoicePermissionAction {
        switch status {
        case .authorized:
            return .alreadyGranted
        case .notDetermined:
            return .requestSystemPrompt
        case .denied, .restricted:
            return .openSystemSettings
        @unknown default:
            return .openSystemSettings
        }
    }

    static func forSpeechRecognition(_ status: SFSpeechRecognizerAuthorizationStatus) -> VoicePermissionAction {
        switch status {
        case .authorized:
            return .alreadyGranted
        case .notDetermined:
            return .requestSystemPrompt
        case .denied, .restricted:
            return .openSystemSettings
        @unknown default:
            return .openSystemSettings
        }
    }
}

/// 语音输入设置页横幅与状态胶囊共用的权限缺失判定。
struct VoicePermissionRequirements: Equatable, Sendable {
    let needsMicrophone: Bool
    let needsSpeech: Bool

    var needsAnyPermission: Bool {
        needsMicrophone || needsSpeech
    }

    static func evaluate(
        selectedSource: VoiceASRSourceSelection,
        micGranted: Bool,
        speechStatus: SFSpeechRecognizerAuthorizationStatus
    ) -> VoicePermissionRequirements {
        VoicePermissionRequirements(
            needsMicrophone: !micGranted,
            needsSpeech: selectedSource == .appleBuiltIn && speechStatus != .authorized
        )
    }

    static func shouldShowPermissionBanner(
        enabled: Bool,
        selectedSource: VoiceASRSourceSelection,
        micGranted: Bool,
        speechStatus: SFSpeechRecognizerAuthorizationStatus
    ) -> Bool {
        enabled && evaluate(
            selectedSource: selectedSource,
            micGranted: micGranted,
            speechStatus: speechStatus
        ).needsAnyPermission
    }
}

@MainActor
private enum VoiceSoundFeedback {
    private static let startSound: NSSound? = {
        guard let s = NSSound(named: NSSound.Name("Tink"))?.copy() as? NSSound else { return nil }
        s.volume = 0.22
        return s
    }()
    private static let stopSound: NSSound? = {
        guard let s = NSSound(named: NSSound.Name("Pop"))?.copy() as? NSSound else { return nil }
        s.volume = 0.18
        return s
    }()

    static func playStart(enabled: Bool) {
        guard enabled, let sound = startSound else { return }
        sound.stop()
        sound.play()
    }

    static func playStop(enabled: Bool) {
        guard enabled, let sound = stopSound else { return }
        sound.stop()
        sound.play()
    }
}

@MainActor
final class VoiceInputController: ObservableObject {
    private(set) static var isInstantiated = false
    static let shared = VoiceInputController()

    @Published private(set) var sessionState: VoiceSessionState = .idle
    @Published private(set) var appleLanguages: [VoiceAppleLanguageStatus] = []
    @Published private(set) var discoveredModels: [VoiceDiscoveredASRModel] = []
    @Published private(set) var hasOpenBotSenseVoice = false
    @Published private(set) var discoveredLLMModels: [VoiceDiscoveredLLMModel] = []
    @Published private(set) var activeRuntime: VoiceRuntimeProbeResult?
    @Published private(set) var isDiscovering = false
    @Published private(set) var isInstallingRuntime = false
    @Published private(set) var runtimeInstallProgress: Double = 0
    @Published private(set) var runtimeInstallError: String?
    @Published private(set) var downloadingRepos: [String: Double] = [:]
    @Published private(set) var downloadSnapshots: [String: SharedDownloadBadgeSnapshot] = [:]
    @Published private(set) var downloadStatusText: [String: String] = [:]
    @Published private(set) var downloadErrors: [String: String] = [:]
    @Published private(set) var history: [VoiceHistoryEntry] = []
    @Published private(set) var testRunFeedback: [String: String] = [:]
    @Published private(set) var testingModelIDs: Set<String> = []
    @Published private(set) var micPermissionGranted = Permissions.microphoneGranted
    @Published private(set) var speechPermissionStatus: SFSpeechRecognizerAuthorizationStatus = Permissions.speechRecognitionStatus
    @Published private(set) var isRequestingPermission = false

    var onOpenSettings: (() -> Void)?
    var onNotifyClipboardOwnWrite: (() -> Void)? {
        didSet { injector.onNotifyClipboardOwnWrite = onNotifyClipboardOwnWrite }
    }

    private let capture = VoiceAudioCapture()
    private let injector = VoiceTextInjector()
    private let runtimeBridge = SherpaOnnxRuntimeBridge.shared
    private let downloader = HuggingFaceDownloader.shared
    private var activeSession: (any VoiceASRSession)?
    private var activeStartTask: Task<Void, Error>?
    private var currentTarget: VoiceInjectionTarget?
    private var currentPrivacy: VoiceASRPrivacyContext?
    private var recordingStartedAt: TimeInterval = 0
    private var levelTimer: Timer?
    private var lastPartialText = ""
    private var lastDraft: VoiceLiveDraft = .empty
    private var lastEngineLabel = ""
    private var lastInsertedText = ""
    private var lastTargetForUndo: VoiceInjectionTarget?
    private var sessionToken: UInt64 = 0
    private var isProcessing = false
    private var warmupTask: Task<Void, Never>?
    private var lastConfig: VoiceInputConfig = ConfigStore.shared.config.voiceInput

    private init() {
        Self.isInstantiated = true
        loadHistory()
    }

    func applyConfig(_ config: VoiceInputConfig) {
        let previousSource = lastConfig.selectedASRSource
        let previousPrewarm = lastConfig.prewarmModelOnLaunch
        lastConfig = config
        if !config.enabled {
            warmupTask?.cancel()
            warmupTask = nil
            cancelActiveSession()
            runtimeBridge.shutdownWorker()
        } else if config.prewarmModelOnLaunch && (config.selectedASRSource != previousSource || !previousPrewarm) {
            scheduleIdleWarmupIfNeeded(delaySeconds: 0.4)
        }
    }

    /// 应用启动后静默预热本地模型或预留已授权的 Apple 语言包，绝不在启动时弹权限请求。
    func scheduleIdleWarmupIfNeeded(delaySeconds: Double = 3.5) {
        warmupTask?.cancel()
        warmupTask = nil
        let config = ConfigStore.shared.config.voiceInput
        guard config.enabled, config.prewarmModelOnLaunch else { return }

        let targetSource = config.selectedASRSource
        let preferredLang = config.preferredLanguage
        let preferManaged = config.preferManagedRuntime
        let idleTimeout = config.workerIdleTimeoutSeconds
        let customDirs = config.customScanDirectories
        let customModels = config.customModels

        warmupTask = Task { [weak self, runtimeBridge] in
            if delaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }

            switch targetSource {
            case .appleBuiltIn:
                guard Permissions.speechRecognitionStatus == .authorized else { return }
                if #available(macOS 26.0, *), SpeechTranscriber.isAvailable {
                    let locale = AppleSpeechEngine.resolveLocale(preferredLanguage: preferredLang)
                    if let matched = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
                        _ = try? await AppleSpeechEngine.reserveLocaleIfNeeded(matched)
                    }
                }
            case .openBotLocal, .huggingFace, .customLocal:
                let dirs = VoiceDiscoveryDirectories.defaultDirectories(customPaths: customDirs)
                await Task.detached(priority: .utility) {
                    let model = VoiceModelDiscovery.scanLocalModels(directories: dirs, customModels: customModels)
                        .first { $0.selection == targetSource && $0.isReady }
                    guard let model,
                          let runtime = runtimeBridge.resolveBestRuntime(preferManaged: preferManaged) else {
                        return
                    }
                    try? runtimeBridge.warmup(
                        runtimeDir: runtime.runtimeDir,
                        model: model,
                        language: preferredLang,
                        idleTimeoutSeconds: idleTimeout
                    )
                    Log.voice.notice("Voice model prewarmed: \(model.displayName, privacy: .public)")
                }.value
            case .localHTTP:
                break
            }

            await MainActor.run { [weak self] in
                self?.warmupTask = nil
            }
        }
    }

    func testAIPolish(config: VoiceInputConfig) async -> Result<String, Error> {
        let translationConfig = ConfigStore.shared.config.translation
        let sample = "um hello git hub, this is a  test test for prism kit."
        do {
            let output = try await VoiceAIPolisher.polish(
                sample,
                config: config,
                translationConfig: translationConfig
            )
            return .success(output)
        } catch {
            return .failure(error)
        }
    }

    func refreshPermissions() {
        let micGranted = Permissions.microphoneGranted
        if micPermissionGranted != micGranted {
            micPermissionGranted = micGranted
        }
        let speechStatus = Permissions.speechRecognitionStatus
        if speechPermissionStatus != speechStatus {
            speechPermissionStatus = speechStatus
        }
    }

    func requestOrOpenMicrophonePermission() {
        refreshPermissions()
        switch VoicePermissionAction.forMicrophone(Permissions.microphoneStatus) {
        case .requestSystemPrompt:
            guard !isRequestingPermission else { return }
            isRequestingPermission = true
            Task { @MainActor in
                defer { self.isRequestingPermission = false }
                NSApp.activate(ignoringOtherApps: true)
                _ = await Permissions.requestMicrophone()
                self.refreshPermissions()
            }
        case .alreadyGranted, .openSystemSettings:
            Permissions.openMicrophoneSettings()
        }
    }

    func requestOrOpenSpeechPermission() {
        refreshPermissions()
        switch VoicePermissionAction.forSpeechRecognition(Permissions.speechRecognitionStatus) {
        case .requestSystemPrompt:
            guard !isRequestingPermission else { return }
            isRequestingPermission = true
            Task { @MainActor in
                defer { self.isRequestingPermission = false }
                NSApp.activate(ignoringOtherApps: true)
                _ = await Permissions.requestSpeechRecognition()
                self.refreshPermissions()
            }
        case .alreadyGranted, .openSystemSettings:
            Permissions.openSpeechRecognitionSettings()
        }
    }

    func requestMissingPermissions(includeSpeech: Bool) {
        guard !isRequestingPermission else { return }
        refreshPermissions()
        switch VoicePermissionAction.forMicrophone(Permissions.microphoneStatus) {
        case .openSystemSettings:
            Permissions.openMicrophoneSettings()
            return
        case .requestSystemPrompt:
            isRequestingPermission = true
            Task { @MainActor in
                defer { self.isRequestingPermission = false }
                NSApp.activate(ignoringOtherApps: true)
                let granted = await Permissions.requestMicrophone()
                self.refreshPermissions()
                guard granted, includeSpeech else { return }
                switch VoicePermissionAction.forSpeechRecognition(Permissions.speechRecognitionStatus) {
                case .requestSystemPrompt:
                    NSApp.activate(ignoringOtherApps: true)
                    _ = await Permissions.requestSpeechRecognition()
                    self.refreshPermissions()
                case .openSystemSettings:
                    Permissions.openSpeechRecognitionSettings()
                case .alreadyGranted:
                    break
                }
            }
        case .alreadyGranted:
            guard includeSpeech else { return }
            switch VoicePermissionAction.forSpeechRecognition(Permissions.speechRecognitionStatus) {
            case .requestSystemPrompt:
                isRequestingPermission = true
                Task { @MainActor in
                    defer { self.isRequestingPermission = false }
                    NSApp.activate(ignoringOtherApps: true)
                    _ = await Permissions.requestSpeechRecognition()
                    self.refreshPermissions()
                }
            case .openSystemSettings:
                Permissions.openSpeechRecognitionSettings()
            case .alreadyGranted:
                break
            }
        }
    }

    func refreshDiscovery() async {
        guard !isDiscovering else { return }
        isDiscovering = true
        defer { isDiscovering = false }

        let config = ConfigStore.shared.config.voiceInput
        let dirs = VoiceDiscoveryDirectories.defaultDirectories(customPaths: config.customScanDirectories)
        let result = await VoiceModelDiscovery.discoverAll(
            directories: dirs,
            customModels: config.customModels,
            includeAppleLanguages: true
        )
        appleLanguages = result.appleLanguages
        discoveredModels = result.models
        hasOpenBotSenseVoice = result.hasOpenBotSenseVoice

        let runtime = await Task.detached(priority: .utility) { [runtimeBridge] in
            runtimeBridge.resolveBestRuntime(preferManaged: config.preferManagedRuntime, bypassCache: true)
        }.value
        activeRuntime = runtime
    }

    func refreshLLMDiscovery() async {
        let translationConfig = ConfigStore.shared.config.translation
        discoveredLLMModels = await LocalLLMDetector.detectAll(translationConfig: translationConfig)
    }

    func installManagedRuntime() async {
        guard !isInstallingRuntime else { return }
        isInstallingRuntime = true
        runtimeInstallProgress = 0
        runtimeInstallError = nil
        defer { isInstallingRuntime = false }

        do {
            let probe = try await runtimeBridge.installManagedRuntime { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.runtimeInstallProgress = progress
                }
            }
            activeRuntime = probe
        } catch {
            runtimeInstallError = error.localizedDescription
        }
    }

    func downloadAppleLanguage(_ localeID: String) async {
        do {
            try await AppleSpeechEngine.downloadLanguageAsset(localeID: localeID)
            await refreshDiscovery()
        } catch {
            presentError(error.localizedDescription, canOpenPermissions: false)
        }
    }

    func downloadHFModel(repoID: String) async {
        guard downloadingRepos[repoID] == nil else { return }
        let mirror = ConfigStore.shared.config.voiceInput.hfMirrorURL
        downloadingRepos[repoID] = 0
        downloadErrors.removeValue(forKey: repoID)
        downloadStatusText[repoID] = L("正在获取仓库信息…")
        defer {
            downloadingRepos.removeValue(forKey: repoID)
            downloadSnapshots.removeValue(forKey: repoID)
            downloadStatusText.removeValue(forKey: repoID)
        }

        do {
            _ = try await downloader.downloadModel(
                repoID: repoID,
                mirrorURL: mirror,
                onSnapshot: { [weak self] snapshot in
                    Task { @MainActor [weak self] in
                        if let snapshot {
                            self?.downloadSnapshots[repoID] = snapshot
                        } else {
                            self?.downloadSnapshots.removeValue(forKey: repoID)
                        }
                    }
                }
            ) { [weak self] progress, file in
                Task { @MainActor [weak self] in
                    self?.downloadingRepos[repoID] = progress
                    self?.downloadStatusText[repoID] = file
                }
            }
            await refreshDiscovery()
        } catch VoiceASRError.cancelled {
            return
        } catch {
            downloadErrors[repoID] = error.localizedDescription
        }
    }

    func cancelHFDownload(repoID: String) {
        downloader.cancel(repoID: repoID)
    }

    func deleteManagedModel(_ model: VoiceDiscoveredASRModel) async {
        guard model.origin == .prismKitManaged else { return }
        do {
            try HuggingFaceDownloader.deleteManagedModel(at: URL(fileURLWithPath: model.rootPath))
            if ConfigStore.shared.config.voiceInput.selectedASRSource == model.selection {
                ConfigStore.shared.config.voiceInput.selectedASRSource = .appleBuiltIn
            }
            await refreshDiscovery()
        } catch {
            presentError(error.localizedDescription, canOpenPermissions: false)
        }
    }

    func testModel(_ model: VoiceDiscoveredASRModel) async {
        guard model.isReady, !testingModelIDs.contains(model.id) else { return }
        testingModelIDs.insert(model.id)
        testRunFeedback.removeValue(forKey: model.id)
        defer { testingModelIDs.remove(model.id) }

        let config = ConfigStore.shared.config.voiceInput
        guard let runtime = await Task.detached(priority: .userInitiated, operation: { [runtimeBridge] in
            runtimeBridge.resolveBestRuntime(preferManaged: config.preferManagedRuntime)
        }).value else {
            testRunFeedback[model.id] = L("未找到兼容运行时，请先安装或检测 sherpa-onnx。")
            return
        }

        let tempAIFF = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKit-probe-\(UUID().uuidString).aiff")
        let tempWAV = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKit-probe-\(UUID().uuidString).wav")
        defer {
            try? FileManager.default.removeItem(at: tempAIFF)
            try? FileManager.default.removeItem(at: tempWAV)
        }

        let outcome = await Task.detached(priority: .userInitiated) { [runtimeBridge] () -> Result<String, Error> in
            do {
                let say = Process()
                say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                say.arguments = ["-o", tempAIFF.path, "Hello PrismKit"]
                try say.run()
                say.waitUntilExit()

                let convert = Process()
                convert.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
                convert.arguments = ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", tempAIFF.path, tempWAV.path]
                try convert.run()
                convert.waitUntilExit()

                let text = try runtimeBridge.transcribeWAV(
                    runtimeDir: runtime.runtimeDir,
                    model: model,
                    wavURL: tempWAV,
                    language: "auto",
                    idleTimeoutSeconds: config.workerIdleTimeoutSeconds,
                    timeout: 30
                )
                return .success(text)
            } catch {
                return .failure(error)
            }
        }.value

        switch outcome {
        case .success(let text):
            testRunFeedback[model.id] = text.isEmpty ? L("试跑完成，但未返回文本。") : L("试跑成功：%@", text)
        case .failure(let error):
            testRunFeedback[model.id] = L("试跑失败：%@", error.localizedDescription)
        }
    }

    // MARK: - 会话控制

    func handleHoldStart() {
        guard ConfigStore.shared.config.voiceInput.enabled else { return }
        if case .recording = sessionState { return }
        startRecordingSession()
    }

    func handleHoldEnd() {
        guard case .recording = sessionState else { return }
        stopRecordingAndTranscribe()
    }

    func handleToggle() {
        guard ConfigStore.shared.config.voiceInput.enabled else { return }
        switch sessionState {
        case .recording:
            stopRecordingAndTranscribe()
        case .transcribing:
            break
        default:
            startRecordingSession()
        }
    }

    func cancelActiveSession() {
        sessionToken &+= 1
        levelTimer?.invalidate()
        levelTimer = nil
        capture.cancel()
        activeStartTask?.cancel()
        activeStartTask = nil
        activeSession?.cancel()
        activeSession = nil
        isProcessing = false
        currentTarget = nil
        currentPrivacy = nil
        FrontAppTracker.shared.voiceInputActive.set(false)
        sessionState = .idle
        VoiceHUDController.shared.hide()
    }

    func startRecordingSession() {
        guard !isProcessing, !isRequestingPermission else { return }
        let config = ConfigStore.shared.config.voiceInput
        guard config.enabled else { return }

        refreshPermissions()
        switch VoicePermissionAction.forMicrophone(Permissions.microphoneStatus) {
        case .requestSystemPrompt:
            isRequestingPermission = true
            Task { @MainActor in
                defer { self.isRequestingPermission = false }
                NSApp.activate(ignoringOtherApps: true)
                let granted = await Permissions.requestMicrophone()
                self.refreshPermissions()
                if !granted {
                    self.presentError(L("请先授予“麦克风”权限以使用语音输入。"), canOpenPermissions: true)
                }
            }
            return
        case .openSystemSettings:
            presentError(L("请先授予“麦克风”权限以使用语音输入。"), canOpenPermissions: true)
            return
        case .alreadyGranted:
            break
        }

        let target = VoiceInjectionTarget.captureCurrent()
        let privacy = VoiceASRPrivacyContext.evaluate(
            bundleID: target.bundleID,
            appName: target.appName,
            isSecureField: target.wasSecureField,
            privateBundleIDs: config.privateAppBundleIDs
        )
        let effectiveSource = VoiceASRRouter.resolveEffectiveSource(
            configured: config.selectedASRSource,
            privacy: privacy
        )

        if effectiveSource == .appleBuiltIn {
            switch VoicePermissionAction.forSpeechRecognition(speechPermissionStatus) {
            case .requestSystemPrompt:
                isRequestingPermission = true
                Task { @MainActor in
                    defer { self.isRequestingPermission = false }
                    NSApp.activate(ignoringOtherApps: true)
                    _ = await Permissions.requestSpeechRecognition()
                    self.refreshPermissions()
                    if self.speechPermissionStatus != .authorized {
                        self.presentError(L("请先授予“语音识别”权限，或切换到本地 ONNX 模型。"), canOpenPermissions: true)
                    }
                }
                return
            case .openSystemSettings:
                presentError(L("请先授予“语音识别”权限，或切换到本地 ONNX 模型。"), canOpenPermissions: true)
                return
            case .alreadyGranted:
                break
            }
        }

        let session: any VoiceASRSession
        do {
            session = try buildASRSession(for: effectiveSource, config: config)
        } catch {
            presentError(error.localizedDescription, canOpenPermissions: false)
            return
        }

        sessionToken &+= 1
        let token = sessionToken
        currentTarget = target
        currentPrivacy = privacy
        activeSession = session
        lastPartialText = ""
        lastDraft = .empty
        lastEngineLabel = session.engineLabel
        recordingStartedAt = ProcessInfo.processInfo.systemUptime
        FrontAppTracker.shared.voiceInputActive.set(true)

        capture.onRawBuffer = { [weak session] buffer in
            session?.appendRawBuffer(buffer)
        }
        capture.onPCM16kChunk = { [weak session] samples in
            session?.appendPCM16k(samples)
        }
        capture.onLevelChanged = nil

        sessionState = .recording(elapsed: 0, level: 0, engineLabel: session.engineLabel, draft: .empty)
        VoiceHUDController.shared.show(
            state: sessionState,
            caretRect: target.caretRect,
            isPrivacyLocked: privacy.requiresStrictLocal
        )

        do {
            try capture.start(
                preferredInputDeviceUID: config.preferredInputDeviceUID,
                devices: MicrophoneLocker.enumerateInputDevices(),
                defaultDeviceID: MicrophoneLocker.defaultInputDeviceID()
            )
        } catch {
            cancelActiveSession()
            presentError(error.localizedDescription, canOpenPermissions: false)
            return
        }

        VoiceSoundFeedback.playStart(enabled: config.soundFeedbackEnabled)
        startLevelTimer(token: token, engineLabel: session.engineLabel)

        session.setOnDraftUpdate { [weak self] draft in
            let cleanCommitted = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
                VoiceTextProcessor.collapseRedundantSpaces(draft.committed)
            )
            let cleanVolatile = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
                VoiceTextProcessor.collapseRedundantSpaces(draft.volatile)
            )
            let cleanedDraft = VoiceLiveDraft(committed: cleanCommitted, volatile: cleanVolatile)
            guard !cleanedDraft.isEmpty else { return }
            let combined = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
                VoiceTextProcessor.collapseRedundantSpaces(cleanedDraft.combinedText)
            )
            Task { @MainActor [weak self] in
                guard let self, self.sessionToken == token else { return }
                self.lastDraft = cleanedDraft
                self.lastPartialText = combined
                if case .recording(let elapsed, let level, let label, _) = self.sessionState {
                    self.sessionState = .recording(elapsed: elapsed, level: level, engineLabel: label, draft: cleanedDraft)
                    VoiceHUDController.shared.update(state: self.sessionState)
                }
            }
        }

        activeStartTask?.cancel()
        activeStartTask = Task { [weak self, session] in
            do {
                try await session.start { [weak self] partial in
                    let cleaned = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(
                        VoiceTextProcessor.collapseRedundantSpaces(partial)
                    )
                    guard !cleaned.isEmpty else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionToken == token else { return }
                        self.lastPartialText = cleaned
                        if self.lastDraft.isEmpty {
                            self.lastDraft = VoiceLiveDraft(committed: "", volatile: cleaned)
                        }
                        if case .recording(let elapsed, let level, let label, _) = self.sessionState {
                            self.sessionState = .recording(elapsed: elapsed, level: level, engineLabel: label, draft: self.lastDraft)
                            VoiceHUDController.shared.update(state: self.sessionState)
                        }
                    }
                }
            } catch VoiceASRError.cancelled {
                throw VoiceASRError.cancelled
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.sessionToken == token, !self.isProcessing else { return }
                    Log.voice.error("Voice session failed during start: \(error.localizedDescription, privacy: .public)")
                    self.cancelActiveSession()
                    let canOpen = (error as? VoiceASRError)?.canOpenPermissions ?? false
                    self.presentError(error.localizedDescription, canOpenPermissions: canOpen)
                }
                throw error
            }
        }
    }

    func stopRecordingAndTranscribe() {
        guard case .recording = sessionState, let session = activeSession else { return }
        let token = sessionToken
        let startTask = activeStartTask
        activeStartTask = nil
        let target = currentTarget
        let privacy = currentPrivacy ?? VoiceASRPrivacyContext.evaluate(
            bundleID: nil, appName: nil, isSecureField: false, privateBundleIDs: []
        )
        let elapsed = ProcessInfo.processInfo.systemUptime - recordingStartedAt

        levelTimer?.invalidate()
        levelTimer = nil
        _ = capture.stop()
        capture.onRawBuffer = nil
        capture.onPCM16kChunk = nil
        isProcessing = true

        let config = ConfigStore.shared.config.voiceInput
        let translationConfig = ConfigStore.shared.config.translation
        VoiceSoundFeedback.playStop(enabled: config.soundFeedbackEnabled)

        sessionState = .transcribing(engineLabel: session.engineLabel, draft: lastDraft, isPolishing: false)
        VoiceHUDController.shared.update(state: sessionState)

        Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    if self?.sessionToken == token {
                        self?.isProcessing = false
                        self?.activeSession = nil
                        FrontAppTracker.shared.voiceInputActive.set(false)
                    }
                }
            }
            do {
                if let startTask {
                    try await startTask.value
                }
                guard let self, self.sessionToken == token else { return }
                let rawText = try await session.finish()
                guard self.sessionToken == token else { return }
                let trimmedRaw = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(rawText)
                guard !trimmedRaw.isEmpty else {
                    self.sessionState = .idle
                    VoiceHUDController.shared.hide()
                    return
                }

                let polishRunner: VoiceAIPolishRunner?
                if config.aiPolishEnabled && privacy.allowsAIPolish {
                    polishRunner = { [weak self] localText, cfg in
                        await MainActor.run { [weak self] in
                            guard let self, self.sessionToken == token else { return }
                            self.sessionState = .transcribing(
                                engineLabel: session.engineLabel,
                                draft: VoiceLiveDraft(committed: localText, volatile: ""),
                                isPolishing: true
                            )
                            VoiceHUDController.shared.update(state: self.sessionState)
                        }
                        return try await VoiceAIPolisher.polish(
                            localText,
                            config: cfg,
                            translationConfig: translationConfig
                        )
                    }
                } else {
                    polishRunner = nil
                }

                let processed = await VoiceTextProcessor.process(
                    trimmedRaw,
                    config: config,
                    privacy: privacy,
                    aiPolishRunner: polishRunner
                )
                guard self.sessionToken == token else { return }
                let finalText = VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(processed.finalText)
                guard !finalText.isEmpty else {
                    self.sessionState = .idle
                    VoiceHUDController.shared.hide()
                    return
                }
                let safeTarget = target ?? VoiceInjectionTarget.captureCurrent()
                let outcome = self.injector.inject(
                    text: finalText,
                    into: safeTarget,
                    autoInsert: config.autoInsertText
                )

                switch outcome {
                case .inserted:
                    self.lastInsertedText = finalText
                    self.lastTargetForUndo = safeTarget
                    if config.saveHistory && privacy.allowsHistoryRecording {
                        self.appendHistory(VoiceHistoryEntry(
                            rawText: trimmedRaw,
                            finalText: finalText,
                            engineLabel: session.engineLabel,
                            durationSeconds: elapsed,
                            targetAppName: safeTarget.appName
                        ), maxCount: config.maxHistoryCount)
                    }
                    self.sessionState = .completed(text: finalText, canUndo: true, usedPolish: processed.usedAIPolish)
                    VoiceHUDController.shared.update(state: self.sessionState, autoDismissAfter: 2.5)
                case .copiedOnly:
                    self.injector.copyPlainText(finalText)
                    self.onNotifyClipboardOwnWrite?()
                    self.sessionState = .completed(text: finalText, canUndo: false, usedPolish: processed.usedAIPolish)
                    VoiceHUDController.shared.update(state: self.sessionState, autoDismissAfter: 2.5)
                case .focusMismatch(let appName):
                    self.lastInsertedText = finalText
                    self.lastTargetForUndo = safeTarget
                    self.sessionState = .focusMismatch(originalAppName: appName, text: finalText)
                    VoiceHUDController.shared.update(state: self.sessionState, autoDismissAfter: nil)
                case .blockedSecureField:
                    self.injector.copyPlainText(finalText)
                    self.onNotifyClipboardOwnWrite?()
                    self.presentError(L("检测到密码框，已改为仅复制且不记录历史。"), canOpenPermissions: false)
                case .permissionRequired:
                    self.injector.copyPlainText(finalText)
                    self.onNotifyClipboardOwnWrite?()
                    self.presentError(L("未授予辅助功能权限，已复制文字，请手动粘贴。"), canOpenPermissions: true)
                }
            } catch VoiceASRError.cancelled {
                return
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.sessionToken == token else { return }
                    let canOpen = (error as? VoiceASRError)?.canOpenPermissions ?? false
                    self.presentError(error.localizedDescription, canOpenPermissions: canOpen)
                }
            }
        }
    }

    // MARK: - HUD 操作回调

    func undoLastInjection() {
        injector.undoLastInjection(target: lastTargetForUndo)
        sessionState = .idle
        VoiceHUDController.shared.hide()
    }

    func copyTextOnly(_ text: String) {
        injector.copyPlainText(text)
        sessionState = .idle
        VoiceHUDController.shared.hide()
    }

    func reactivateOriginalAndPaste() {
        guard case .focusMismatch(_, let text) = sessionState, let target = lastTargetForUndo else { return }
        _ = injector.reactivateAndPaste(text: text, target: target)
        sessionState = .completed(text: text, canUndo: true, usedPolish: false)
        VoiceHUDController.shared.update(state: sessionState, autoDismissAfter: 2.5)
    }

    func pasteIntoCurrentWindow() {
        guard case .focusMismatch(_, let text) = sessionState else { return }
        _ = injector.pasteIntoCurrentWindow(text: text)
        sessionState = .completed(text: text, canUndo: true, usedPolish: false)
        VoiceHUDController.shared.update(state: sessionState, autoDismissAfter: 2.5)
    }

    func releaseIdleMemory() {
        if case .idle = sessionState {
            runtimeBridge.shutdownWorker()
        }
    }

    func shutdown() {
        warmupTask?.cancel()
        warmupTask = nil
        cancelActiveSession()
        runtimeBridge.shutdownWorker()
    }

    func clearHistory() {
        history.removeAll()
        saveHistory()
    }

    // MARK: - 私有辅助

    private func buildASRSession(for source: VoiceASRSourceSelection, config: VoiceInputConfig) throws -> any VoiceASRSession {
        switch source {
        case .appleBuiltIn:
            return AppleSpeechEngine.makeSession(preferredLanguage: config.preferredLanguage)
        case .openBotLocal, .huggingFace, .customLocal:
            if let matched = discoveredModels.first(where: { $0.selection == source && $0.isReady }) {
                return SherpaOnnxASRSession(
                    model: matched,
                    language: config.preferredLanguage,
                    preferManagedRuntime: config.preferManagedRuntime,
                    idleTimeoutSeconds: config.workerIdleTimeoutSeconds,
                    bridge: runtimeBridge
                )
            }
            // 若内存尚未刷新，立即做一次本地扫描匹配。
            let dirs = VoiceDiscoveryDirectories.defaultDirectories(customPaths: config.customScanDirectories)
            let local = VoiceModelDiscovery.scanLocalModels(directories: dirs, customModels: config.customModels)
            discoveredModels = local
            guard let matched = local.first(where: { $0.selection == source && $0.isReady }) else {
                throw VoiceASRError.modelMissing(source.displayBadge)
            }
            return SherpaOnnxASRSession(
                model: matched,
                language: config.preferredLanguage,
                preferManagedRuntime: config.preferManagedRuntime,
                idleTimeoutSeconds: config.workerIdleTimeoutSeconds,
                bridge: runtimeBridge
            )
        case .localHTTP:
            throw VoiceASRError.engineUnavailable(L("本地 HTTP 服务接入将在下一阶段提供。"))
        }
    }

    private func startLevelTimer(token: UInt64, engineLabel: String) {
        levelTimer?.invalidate()
        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.sessionToken == token, case .recording = self.sessionState else { return }
                let elapsed = ProcessInfo.processInfo.systemUptime - self.recordingStartedAt
                let level = self.capture.currentLevel
                self.sessionState = .recording(elapsed: elapsed, level: level, engineLabel: engineLabel, draft: self.lastDraft)
                VoiceHUDController.shared.update(state: self.sessionState)
            }
        }
    }

    private func presentError(_ message: String, canOpenPermissions: Bool) {
        FrontAppTracker.shared.voiceInputActive.set(false)
        sessionState = .error(message: message, canOpenPermissions: canOpenPermissions)
        VoiceHUDController.shared.show(state: sessionState, caretRect: currentTarget?.caretRect, autoDismissAfter: 4.0)
    }

    private func appendHistory(_ entry: VoiceHistoryEntry, maxCount: Int) {
        history.insert(entry, at: 0)
        if history.count > maxCount {
            history = Array(history.prefix(maxCount))
        }
        saveHistory()
    }

    private func loadHistory() {
        let url = VoicePaths.historyFileURL()
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([VoiceHistoryEntry].self, from: data) else {
            return
        }
        history = decoded
    }

    private func saveHistory() {
        let url = VoicePaths.historyFileURL()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(history) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
