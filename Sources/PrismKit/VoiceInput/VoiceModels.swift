// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation

enum VoiceTriggerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case holdModifier
    case toggleShortcut
    case doubleTapModifier

    var id: Self { self }

    var title: String {
        switch self {
        case .holdModifier: L("按住修饰键说话")
        case .toggleShortcut: L("快捷键切换")
        case .doubleTapModifier: L("双击修饰键")
        }
    }
}

enum VoiceModifierKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case rightOption
    case leftOption
    case rightCommand
    case rightControl
    case rightShift

    var id: Self { self }

    var title: String {
        switch self {
        case .rightOption: L("右 Option (⌥)")
        case .leftOption: L("左 Option (⌥)")
        case .rightCommand: L("右 Command (⌘)")
        case .rightControl: L("右 Control (⌃)")
        case .rightShift: L("右 Shift (⇧)")
        }
    }

    var shortSymbol: String {
        switch self {
        case .rightOption: "R⌥"
        case .leftOption: "L⌥"
        case .rightCommand: "R⌘"
        case .rightControl: "R⌃"
        case .rightShift: "R⇧"
        }
    }

    var keyCode: CGKeyCode {
        switch self {
        case .rightOption: KeyCode.rightOption
        case .leftOption: KeyCode.option
        case .rightCommand: KeyCode.rightCommand
        case .rightControl: KeyCode.rightControl
        case .rightShift: KeyCode.rightShift
        }
    }

    var flag: CGEventFlags {
        switch self {
        case .rightOption, .leftOption: .maskAlternate
        case .rightCommand: .maskCommand
        case .rightControl: .maskControl
        case .rightShift: .maskShift
        }
    }

    var otherModifierFlags: CGEventFlags {
        CGEventFlags.modifierKeys.subtracting(flag).union(.maskSecondaryFn)
    }
}

enum VoiceASRSourceSelection: Codable, Equatable, Hashable, Sendable {
    case appleBuiltIn
    case openBotLocal(id: String)
    case huggingFace(repoID: String)
    case customLocal(id: String)
    case localHTTP(url: String)

    var isLocal: Bool {
        switch self {
        case .appleBuiltIn, .openBotLocal, .huggingFace, .customLocal: true
        case .localHTTP(let raw):
            VoiceURLPolicy.isLoopbackURLString(raw)
        }
    }

    var displayBadge: String {
        switch self {
        case .appleBuiltIn: L("Apple 本地")
        case .openBotLocal(let id): id.isEmpty ? "OpenBot" : id
        case .huggingFace(let repoID): repoID.split(separator: "/").last.map(String.init) ?? repoID
        case .customLocal(let id): id.isEmpty ? L("本地模型") : id
        case .localHTTP: L("本地服务")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind, value
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = (try? c.decode(String.self, forKey: .kind)) ?? "appleBuiltIn"
        let value = (try? c.decode(String.self, forKey: .value)) ?? ""
        switch kind {
        case "openBotLocal": self = value.isEmpty ? .appleBuiltIn : .openBotLocal(id: value)
        case "huggingFace": self = value.isEmpty ? .appleBuiltIn : .huggingFace(repoID: value)
        case "customLocal": self = value.isEmpty ? .appleBuiltIn : .customLocal(id: value)
        case "localHTTP": self = value.isEmpty ? .appleBuiltIn : .localHTTP(url: value)
        default: self = .appleBuiltIn
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .appleBuiltIn:
            try c.encode("appleBuiltIn", forKey: .kind)
        case .openBotLocal(let id):
            try c.encode("openBotLocal", forKey: .kind)
            try c.encode(id, forKey: .value)
        case .huggingFace(let repoID):
            try c.encode("huggingFace", forKey: .kind)
            try c.encode(repoID, forKey: .value)
        case .customLocal(let id):
            try c.encode("customLocal", forKey: .kind)
            try c.encode(id, forKey: .value)
        case .localHTTP(let url):
            try c.encode("localHTTP", forKey: .kind)
            try c.encode(url, forKey: .value)
        }
    }
}

enum VoicePunctuationStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard
    case spaceSeparated
    case minimal

    var id: Self { self }

    var title: String {
        switch self {
        case .standard: L("标准标点")
        case .spaceSeparated: L("空格断句")
        case .minimal: L("极简留空")
        }
    }
}

enum VoiceAIPolishSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case ollama
    case lmStudio
    case translationReuse
    case manualEndpoint

    var id: Self { self }

    var title: String {
        switch self {
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .translationReuse: L("复用翻译页配置")
        case .manualEndpoint: L("手动接口")
        }
    }
}

enum VoiceAIPolishLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case light
    case standard
    case concise

    var id: Self { self }

    var title: String {
        switch self {
        case .light: L("轻量纠错")
        case .standard: L("标准润色")
        case .concise: L("精简去赘")
        }
    }
}

struct VoiceDictionaryEntry: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id: String
    var alias: String
    var replacement: String
    var note: String

    init(id: String = UUID().uuidString, alias: String, replacement: String, note: String = "") {
        self.id = id
        self.alias = alias
        self.replacement = replacement
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, default: UUID().uuidString)
        alias = c.value(.alias, default: "")
        replacement = c.value(.replacement, default: "")
        note = c.value(.note, default: "")
    }
}

enum VoiceONNXArchitecture: String, Codable, CaseIterable, Identifiable, Sendable {
    case senseVoice
    case qwen3ASR
    case fireRedAsrCtc
    case fireRedAsrEncDec
    case zipformerStreaming
    case whisper
    case nemoTransducer
    case paraformer
    case unsupportedFormat

    var id: Self { self }

    var title: String {
        switch self {
        case .senseVoice: "SenseVoice"
        case .qwen3ASR: "Qwen3-ASR"
        case .fireRedAsrCtc: "FireRedASR CTC"
        case .fireRedAsrEncDec: "FireRedASR EncDec"
        case .zipformerStreaming: "Zipformer Streaming"
        case .whisper: "Whisper"
        case .nemoTransducer: "NeMo Parakeet"
        case .paraformer: "Paraformer"
        case .unsupportedFormat: L("暂不支持的格式")
        }
    }

    var isStreaming: Bool { self == .zipformerStreaming }
}

struct VoiceModelFileOverrides: Codable, Equatable, Hashable, Sendable {
    var model: String?
    var tokens: String?
    var encoder: String?
    var decoder: String?
    var joiner: String?
    var convFrontend: String?
    var tokenizer: String?

    init(
        model: String? = nil,
        tokens: String? = nil,
        encoder: String? = nil,
        decoder: String? = nil,
        joiner: String? = nil,
        convFrontend: String? = nil,
        tokenizer: String? = nil
    ) {
        self.model = model
        self.tokens = tokens
        self.encoder = encoder
        self.decoder = decoder
        self.joiner = joiner
        self.convFrontend = convFrontend
        self.tokenizer = tokenizer
    }
}

struct VoiceCustomModelRecord: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id: String
    var displayName: String
    var rootPath: String
    var architectureOverride: VoiceONNXArchitecture?
    var fileOverrides: VoiceModelFileOverrides

    init(
        id: String = UUID().uuidString,
        displayName: String,
        rootPath: String,
        architectureOverride: VoiceONNXArchitecture? = nil,
        fileOverrides: VoiceModelFileOverrides = VoiceModelFileOverrides()
    ) {
        self.id = id
        self.displayName = displayName
        self.rootPath = rootPath
        self.architectureOverride = architectureOverride
        self.fileOverrides = fileOverrides
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, default: UUID().uuidString)
        displayName = c.value(.displayName, default: "")
        rootPath = c.value(.rootPath, default: "")
        architectureOverride = try? c.decodeIfPresent(VoiceONNXArchitecture.self, forKey: .architectureOverride)
        fileOverrides = c.value(.fileOverrides, default: VoiceModelFileOverrides())
    }
}

struct VoiceInputConfig: Codable, Equatable, Sendable {
    static let systemDefaultMicrophoneSentinel = "__system_default__"

    static let defaultPrivateBundleIDs: [String] = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
    ]

    var enabled = true
    var triggerMode: VoiceTriggerMode = .holdModifier
    var holdModifier: VoiceModifierKey = .rightOption
    var doubleTapModifier: VoiceModifierKey = .rightOption
    var toggleShortcut: WinShortcut? = nil
    var autoInsertText = true
    var preferredInputDeviceUID = ""
    var soundFeedbackEnabled = true
    var prewarmModelOnLaunch = true
    var selectedASRSource: VoiceASRSourceSelection = .appleBuiltIn
    var preferredLanguage = "auto"
    var hfMirrorURL = ""
    var customScanDirectories: [String] = []
    var customModels: [VoiceCustomModelRecord] = []
    var preferManagedRuntime = false
    var workerIdleTimeoutSeconds = 300
    var localRulesEnabled = true
    var autoCJKLatinSpacing = true
    var filterFillerWords = true
    var normalizeTechTerms = true
    var punctuationStyle: VoicePunctuationStyle = .standard
    var dictionary: [VoiceDictionaryEntry] = []
    var privateAppBundleIDs: [String] = defaultPrivateBundleIDs
    var saveHistory = true
    var maxHistoryCount = 100
    var hudOriginX: Double? = nil
    var hudOriginY: Double? = nil
    /// 严格可选增强：默认关闭，关闭时零 LLM 调用、零网络请求。
    var aiPolishEnabled = false
    var aiPolishSource: VoiceAIPolishSource = .ollama
    var aiPolishEndpoint = ""
    var aiPolishModelID = ""
    var aiPolishLevel: VoiceAIPolishLevel = .light
    var aiPolishTimeoutSeconds: Double = 4.0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = VoiceInputConfig()
        enabled = c.value(.enabled, default: d.enabled)
        triggerMode = c.value(.triggerMode, default: d.triggerMode)
        holdModifier = c.value(.holdModifier, default: d.holdModifier)
        doubleTapModifier = c.value(.doubleTapModifier, default: d.doubleTapModifier)
        toggleShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .toggleShortcut)
        autoInsertText = c.value(.autoInsertText, default: d.autoInsertText)
        preferredInputDeviceUID = c.value(.preferredInputDeviceUID, default: d.preferredInputDeviceUID)
        soundFeedbackEnabled = c.value(.soundFeedbackEnabled, default: d.soundFeedbackEnabled)
        prewarmModelOnLaunch = c.value(.prewarmModelOnLaunch, default: d.prewarmModelOnLaunch)
        selectedASRSource = c.value(.selectedASRSource, default: d.selectedASRSource)
        preferredLanguage = c.value(.preferredLanguage, default: d.preferredLanguage)
        hfMirrorURL = c.value(.hfMirrorURL, default: d.hfMirrorURL)
        customScanDirectories = c.value(.customScanDirectories, default: d.customScanDirectories)
        customModels = c.value(.customModels, default: d.customModels)
        preferManagedRuntime = c.value(.preferManagedRuntime, default: d.preferManagedRuntime)
        workerIdleTimeoutSeconds = min(max(c.value(.workerIdleTimeoutSeconds, default: d.workerIdleTimeoutSeconds), 30), 3600)
        localRulesEnabled = c.value(.localRulesEnabled, default: d.localRulesEnabled)
        autoCJKLatinSpacing = c.value(.autoCJKLatinSpacing, default: d.autoCJKLatinSpacing)
        filterFillerWords = c.value(.filterFillerWords, default: d.filterFillerWords)
        normalizeTechTerms = c.value(.normalizeTechTerms, default: d.normalizeTechTerms)
        punctuationStyle = c.value(.punctuationStyle, default: d.punctuationStyle)
        dictionary = c.value(.dictionary, default: d.dictionary)
        privateAppBundleIDs = c.value(.privateAppBundleIDs, default: d.privateAppBundleIDs)
        saveHistory = c.value(.saveHistory, default: d.saveHistory)
        maxHistoryCount = min(max(c.value(.maxHistoryCount, default: d.maxHistoryCount), 10), 500)
        hudOriginX = try? c.decodeIfPresent(Double.self, forKey: .hudOriginX)
        hudOriginY = try? c.decodeIfPresent(Double.self, forKey: .hudOriginY)
        aiPolishEnabled = c.value(.aiPolishEnabled, default: false)
        aiPolishSource = c.value(.aiPolishSource, default: d.aiPolishSource)
        aiPolishEndpoint = c.value(.aiPolishEndpoint, default: d.aiPolishEndpoint)
        aiPolishModelID = c.value(.aiPolishModelID, default: d.aiPolishModelID)
        aiPolishLevel = c.value(.aiPolishLevel, default: d.aiPolishLevel)
        aiPolishTimeoutSeconds = min(max(c.value(.aiPolishTimeoutSeconds, default: d.aiPolishTimeoutSeconds), 1.0), 15.0)
    }
}

enum VoiceModelOrigin: String, Codable, Equatable, Sendable {
    case appleBuiltIn
    case openBotRuntime
    case prismKitManaged
    case huggingFaceCache
    case modelScopeCache
    case whisperCache
    case customDirectory
    case manualImport

    var label: String {
        switch self {
        case .appleBuiltIn: L("Apple 系统")
        case .openBotRuntime: L("OpenBot 零拷贝")
        case .prismKitManaged: L("已下载")
        case .huggingFaceCache: "HF Cache"
        case .modelScopeCache: "ModelScope"
        case .whisperCache: "Whisper Cache"
        case .customDirectory: L("自定义目录")
        case .manualImport: L("手动导入")
        }
    }
}

struct VoiceONNXModelFiles: Codable, Equatable, Hashable, Sendable {
    var model: String?
    var tokens: String?
    var encoder: String?
    var decoder: String?
    var joiner: String?
    var convFrontend: String?
    var tokenizer: String?
    var modelTypeHint: String?

    init(
        model: String? = nil,
        tokens: String? = nil,
        encoder: String? = nil,
        decoder: String? = nil,
        joiner: String? = nil,
        convFrontend: String? = nil,
        tokenizer: String? = nil,
        modelTypeHint: String? = nil
    ) {
        self.model = model
        self.tokens = tokens
        self.encoder = encoder
        self.decoder = decoder
        self.joiner = joiner
        self.convFrontend = convFrontend
        self.tokenizer = tokenizer
        self.modelTypeHint = modelTypeHint
    }
}

struct VoiceDiscoveredASRModel: Identifiable, Equatable, Sendable {
    var id: String
    var selection: VoiceASRSourceSelection
    var displayName: String
    var origin: VoiceModelOrigin
    var rootPath: String
    var architecture: VoiceONNXArchitecture
    var files: VoiceONNXModelFiles
    var sizeBytes: Int64
    var isReady: Bool
    var missingFiles: [String]
    var diagnosticSummary: String
}

struct VoiceAppleLanguageStatus: Identifiable, Equatable, Sendable {
    var id: String
    var displayName: String
    var isSupported: Bool
    var isOnDeviceInstalled: Bool
    var supportsModernAnalyzer: Bool
}

enum VoiceLLMOrigin: String, Codable, Equatable, Sendable {
    case ollamaOnline
    case ollamaOffline
    case lmStudioOnline
    case lmStudioOffline
    case translationReuse

    var label: String {
        switch self {
        case .ollamaOnline: L("Ollama 在线")
        case .ollamaOffline: L("Ollama 离线")
        case .lmStudioOnline: L("LM Studio 在线")
        case .lmStudioOffline: L("LM Studio 离线")
        case .translationReuse: L("翻译页复用")
        }
    }
}

struct VoiceDiscoveredLLMModel: Identifiable, Equatable, Sendable {
    var id: String
    var modelID: String
    var displayName: String
    var origin: VoiceLLMOrigin
    var endpoint: String
    var isServiceOnline: Bool
    var isHotLoaded: Bool
    var sizeBytes: Int64?
}

struct VoiceHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var createdAt: Date
    var rawText: String
    var finalText: String
    var engineLabel: String
    var durationSeconds: Double
    var targetAppName: String

    init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        rawText: String,
        finalText: String,
        engineLabel: String,
        durationSeconds: Double,
        targetAppName: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.rawText = rawText
        self.finalText = finalText
        self.engineLabel = engineLabel
        self.durationSeconds = durationSeconds
        self.targetAppName = targetAppName
    }
}

enum VoiceURLPolicy {
    static func isLoopbackURLString(_ raw: String) -> Bool {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host?.lowercased(),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }
}

enum VoicePaths {
    static func voiceSupportDirectory(
        appSupportBase: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> URL {
        let base = appSupportBase ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("PrismKit/Voice", isDirectory: true)
    }

    static func managedRuntimeDirectory(
        appSupportBase: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> URL {
        voiceSupportDirectory(appSupportBase: appSupportBase).appendingPathComponent("Runtime", isDirectory: true)
    }

    static func managedModelsDirectory(
        appSupportBase: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> URL {
        voiceSupportDirectory(appSupportBase: appSupportBase).appendingPathComponent("Models", isDirectory: true)
    }

    static func historyFileURL(
        appSupportBase: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> URL {
        voiceSupportDirectory(appSupportBase: appSupportBase).appendingPathComponent("history.json", isDirectory: false)
    }

    static let openBotRuntimeDirectory = URL(
        fileURLWithPath: "/Applications/OpenBot.app/Contents/Resources/voice/runtime",
        isDirectory: true
    )

    static func openBotModelsDirectory(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory.appendingPathComponent("Library/Application Support/OpenBot/runtimes", isDirectory: true)
    }

    static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

struct VoiceLiveDraft: Equatable, Sendable {
    var committed: String
    var volatile: String

    static let empty = VoiceLiveDraft(committed: "", volatile: "")

    var isEmpty: Bool {
        committed.isEmpty && volatile.isEmpty
    }

    var combinedText: String {
        AppleSpeechEngine.joinSegments(committed, volatile)
    }
}

enum VoiceSessionState: Equatable, Sendable {
    case idle
    case recording(elapsed: TimeInterval, level: Float, engineLabel: String, draft: VoiceLiveDraft)
    case transcribing(engineLabel: String, draft: VoiceLiveDraft, isPolishing: Bool)
    case completed(text: String, canUndo: Bool, usedPolish: Bool)
    case focusMismatch(originalAppName: String, text: String)
    case error(message: String, canOpenPermissions: Bool)
}
