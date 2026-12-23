// SPDX-License-Identifier: MIT

import AppKit
import AVFoundation
import Foundation
import Speech
import Testing
@testable import PrismKit

@Suite("语音输入")
struct VoiceInputTests {
    @Test func configDefaultsAndDefensiveDecoding() throws {
        let d = VoiceInputConfig()
        #expect(d.enabled == true)
        #expect(d.selectedASRSource == .appleBuiltIn)
        #expect(d.aiPolishEnabled == false)
        #expect(d.triggerMode == .holdModifier)
        #expect(d.holdModifier == .rightOption)
        #expect(d.autoInsertText == true)
        #expect(d.localRulesEnabled == true)
        #expect(d.workerIdleTimeoutSeconds == 300)
        #expect(d.privateAppBundleIDs.contains("com.1password.1password"))

        // 旧版本或异常字段 JSON 防御性解码并做边界裁剪。
        let legacyJSON = """
        {
          "workerIdleTimeoutSeconds": 5,
          "aiPolishTimeoutSeconds": 99.0,
          "maxHistoryCount": 9999,
          "triggerMode": "unknownMode"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(VoiceInputConfig.self, from: legacyJSON)
        #expect(decoded.selectedASRSource == .appleBuiltIn)
        #expect(decoded.aiPolishEnabled == false)
        #expect(decoded.triggerMode == .holdModifier)
        #expect(decoded.workerIdleTimeoutSeconds == 30)
        #expect(decoded.aiPolishTimeoutSeconds == 15.0)
        #expect(decoded.maxHistoryCount == 500)

        // ConfigBackup 导出导入往返
        var appConfig = AppConfig()
        appConfig.voiceInput.selectedASRSource = .openBotLocal(id: "sense-voice-small-int8-2024-07-17")
        appConfig.voiceInput.dictionary = [VoiceDictionaryEntry(alias: "prism kit", replacement: "PrismKit")]
        appConfig.voiceInput.aiPolishEnabled = false
        let suiteName = "PrismKitVoiceBackupTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let backupData = try ConfigBackup.exportJSON(config: appConfig, defaults: defaults)
        let restored = try ConfigBackup.importJSON(backupData)
        #expect(restored.config.voiceInput.selectedASRSource == .openBotLocal(id: "sense-voice-small-int8-2024-07-17"))
        #expect(restored.config.voiceInput.dictionary.first?.replacement == "PrismKit")
        #expect(restored.config.voiceInput.aiPolishEnabled == false)
    }

    @Test func localModelInspectorAndDiscoveryFiltering() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("PrismKitVoiceDisc-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let openBotDir = tempRoot.appendingPathComponent("openbot", isDirectory: true)
        let managedDir = tempRoot.appendingPathComponent("managed", isDirectory: true)
        let hfDir = tempRoot.appendingPathComponent("hf", isDirectory: true)
        let msDir = tempRoot.appendingPathComponent("ms", isDirectory: true)
        let whisperDir = tempRoot.appendingPathComponent("whisper", isDirectory: true)
        for d in [openBotDir, managedDir, hfDir, msDir, whisperDir] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }

        // 1. 合法 SenseVoice 模型
        let senseDir = openBotDir.appendingPathComponent("sense-voice-small-int8-2024-07-17", isDirectory: true)
        try fm.createDirectory(at: senseDir, withIntermediateDirectories: true)
        try Data("onnx".utf8).write(to: senseDir.appendingPathComponent("model.int8.onnx"))
        try Data("tok".utf8).write(to: senseDir.appendingPathComponent("tokens.txt"))

        // 2. OpenBot TTS 模型（必须排除）
        let ttsDir = openBotDir.appendingPathComponent("supertonic-3-int8", isDirectory: true)
        try fm.createDirectory(at: ttsDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: ttsDir.appendingPathComponent("tts.json"))
        try Data("v".utf8).write(to: ttsDir.appendingPathComponent("vocoder.int8.onnx"))

        // 3. HuggingFace 向量与非语音模型（必须排除）
        for nonASR in ["models--Qdrant--bge-small-en-v1.5-onnx-Q", "models--answerdotai--ModernBERT-base", "models--chopratejas--kompress-v2-base"] {
            let dir = hfDir.appendingPathComponent(nonASR, isDirectory: true)
            let snap = dir.appendingPathComponent("snapshots/abc123", isDirectory: true)
            try fm.createDirectory(at: snap, withIntermediateDirectories: true)
            try Data("{\"model_type\":\"bert\"}".utf8).write(to: snap.appendingPathComponent("config.json"))
            try Data("onnx".utf8).write(to: snap.appendingPathComponent("model_optimized.onnx"))
        }

        // 4. Whisper ggml-*.bin（标注暂不支持格式）
        let ggmlURL = whisperDir.appendingPathComponent("ggml-tiny.bin")
        try Data("ggml".utf8).write(to: ggmlURL)

        let dirs = VoiceDiscoveryDirectories(
            openBotRuntimes: openBotDir,
            managedModels: managedDir,
            huggingFaceHub: hfDir,
            modelScopeHub: msDir,
            whisperCache: whisperDir,
            customDirectories: []
        )
        let scanned = VoiceModelDiscovery.scanLocalModels(directories: dirs)
        #expect(scanned.contains { $0.id == "sense-voice-small-int8-2024-07-17" && $0.origin == .openBotRuntime && $0.isReady })
        #expect(!scanned.contains { $0.displayName.lowercased().contains("supertonic") })
        #expect(!scanned.contains { $0.displayName.lowercased().contains("bge-small") })
        #expect(!scanned.contains { $0.displayName.lowercased().contains("modernbert") })
        #expect(!scanned.contains { $0.displayName.lowercased().contains("kompress") })
        #expect(scanned.contains { $0.architecture == .unsupportedFormat && !$0.isReady })

        // 5. 手动导入缺失 tokens.txt 诊断 + 人工覆盖纠偏
        let brokenDir = tempRoot.appendingPathComponent("custom-model", isDirectory: true)
        try fm.createDirectory(at: brokenDir, withIntermediateDirectories: true)
        let customWeight = brokenDir.appendingPathComponent("weights.int8.onnx")
        try Data("onnx".utf8).write(to: customWeight)
        let externalTokens = tempRoot.appendingPathComponent("external-tokens.txt")
        try Data("tok".utf8).write(to: externalTokens)

        let missingReport = LocalModelInspector.inspect(path: brokenDir.path, overrideArchitecture: .senseVoice)
        #expect(!missingReport.isReady)
        #expect(missingReport.missingFiles.contains("tokens.txt"))

        let fixedReport = LocalModelInspector.inspect(
            path: brokenDir.path,
            overrideArchitecture: .senseVoice,
            overrides: VoiceModelFileOverrides(model: customWeight.path, tokens: externalTokens.path)
        )
        #expect(fixedReport.isReady)
        #expect(fixedReport.missingFiles.isEmpty)
    }

    @Test func localLLMDetectorOfflineManifestsAndHotLoadedSorting() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("PrismKitOllama-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        // 1. 离线 manifests 解析
        let manifestFile = tempRoot.appendingPathComponent("manifests/registry.ollama.ai/library/qwen2.5/7b")
        try fm.createDirectory(at: manifestFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let manifestJSON = """
        {"schemaVersion":2,"config":{"size":100},"layers":[{"size":4096}]}
        """.data(using: .utf8)!
        try manifestJSON.write(to: manifestFile)

        let offline = await LocalLLMDetector.detectOllama(modelsDir: tempRoot) { _ in
            throw URLError(.cannotConnectToHost)
        }
        #expect(offline.count == 1)
        #expect(offline[0].modelID == "qwen2.5:7b")
        #expect(offline[0].origin == .ollamaOffline)
        #expect(offline[0].isServiceOnline == false)

        // 1b. 双扫 manifests/ + manifests-v2/ 并按标签去重
        let v2OnlyFile = tempRoot.appendingPathComponent("manifests-v2/registry.ollama.ai/library/gemma4/4b")
        try fm.createDirectory(at: v2OnlyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{\"schemaVersion\":2,\"config\":{\"size\":100},\"layers\":[{\"size\":8192}]}".data(using: .utf8)!.write(to: v2OnlyFile)
        let dupV2File = tempRoot.appendingPathComponent("manifests-v2/registry.ollama.ai/library/qwen2.5/7b")
        try fm.createDirectory(at: dupV2File.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{\"schemaVersion\":2,\"config\":{\"size\":100},\"layers\":[{\"size\":9999}]}".data(using: .utf8)!.write(to: dupV2File)

        let dualOffline = LocalLLMDetector.scanOllamaOfflineManifests(at: tempRoot)
        #expect(dualOffline.count == 2)
        #expect(dualOffline.first(where: { $0.modelID == "gemma4:4b" })?.sizeBytes == 8192)
        #expect(dualOffline.first(where: { $0.modelID == "qwen2.5:7b" })?.sizeBytes == 9999)

        // 2. 在线 /api/ps 热加载排最前，同时静默忽略非 OpenAI 签名的响应
        let online = await LocalLLMDetector.detectOllama(modelsDir: tempRoot) { url in
            if url.path == "/api/tags" {
                let d = """
                {"models":[{"name":"alpha:7b","size":100},{"name":"hot:3b","size":50}]}
                """.data(using: .utf8)!
                return (d, 200)
            }
            if url.path == "/api/ps" {
                let d = """
                {"models":[{"name":"hot:3b"}]}
                """.data(using: .utf8)!
                return (d, 200)
            }
            return (Data(), 404)
        }
        #expect(online.count == 2)
        #expect(online[0].modelID == "hot:3b")
        #expect(online[0].isHotLoaded == true)

        // 伪造非 OpenAI 端口 JSON 必须被静默忽略
        let nonLMStudio = await LocalLLMDetector.detectLMStudio(modelDirs: []) { _ in
            (Data("{\"status\":\"kiri\"}".utf8), 200)
        }
        #expect(nonLMStudio.isEmpty)

        // 3. 翻译页复用
        var tCfg = TranslationConfig()
        tCfg.provider = .openAI
        tCfg.openAIBaseURL = "http://127.0.0.1:11434/v1"
        tCfg.openAIModel = "qwen2.5:7b"
        let reused = LocalLLMDetector.detectTranslationReuse(config: tCfg)
        #expect(reused?.origin == .translationReuse)
        #expect(reused?.modelID == "qwen2.5:7b")
    }

    @Test func localLLMDetectorPreservesThirdPartyRegistryAndNamespace() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("PrismKitOllamaNS-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let cases: [(rel: String, expected: String)] = [
            ("manifests/registry.ollama.ai/library/qwen3.5/4b", "qwen3.5:4b"),
            ("manifests/registry.ollama.ai/alice/my-model/q4", "alice/my-model:q4"),
            ("manifests-v2/registry.ollama.ai/hf-mirror/Qwen/Qwen3-8B-GGUF/Q4_K_M", "hf-mirror/Qwen/Qwen3-8B-GGUF:Q4_K_M"),
            ("manifests-v2/modelscope.cn/unsloth/Muse-Glimmer-1.5-30B-GGUF/UD-Q4_K_XL", "modelscope.cn/unsloth/Muse-Glimmer-1.5-30B-GGUF:UD-Q4_K_XL"),
            ("manifests-v2/hf.co/Org/Repo/Q4_K_M", "hf.co/Org/Repo:Q4_K_M"),
        ]
        let payload = #"{"schemaVersion":2,"config":{"size":100},"layers":[{"size":1024}]}"#.data(using: .utf8)!
        for item in cases {
            let fileURL = tempRoot.appendingPathComponent(item.rel)
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.write(to: fileURL)
        }

        let scanned = LocalLLMDetector.scanOllamaOfflineManifests(at: tempRoot)
        #expect(scanned.count == cases.count)
        let names = Set(scanned.map(\.modelID))
        for item in cases {
            #expect(names.contains(item.expected), "Expected \(item.expected) in \(names)")
        }
    }

    @Test func textProcessorRulesAndNoPolishByDefault() async {
        var config = VoiceInputConfig()
        config.dictionary = [
            VoiceDictionaryEntry(alias: "A", replacement: "B"),
            VoiceDictionaryEntry(alias: "B", replacement: "C"),
            VoiceDictionaryEntry(alias: "prism kit", replacement: "PrismKit"),
        ]

        // 单遍替换：A->B, B->C 时 "A" 只变成 "B"，杜绝链式替换。
        let nonChained = VoiceTextProcessor.applyDictionarySinglePass("A and prism kit", entries: config.dictionary)
        #expect(nonChained == "B and PrismKit")

        // 口水词清理保护引号与反引号内原文
        let fillerText = "\u{55EF}\u{FF0C}hello world \"\u{55EF}\" `\u{90A3}\u{4E2A}`"
        let cleaned = VoiceTextProcessor.filterFillersOutsideProtectedSpans(fillerText)
        #expect(cleaned.contains("\"\u{55EF}\""))
        #expect(cleaned.contains("`\u{90A3}\u{4E2A}`"))
        #expect(!cleaned.hasPrefix("\u{55EF}"))

        // 术语规范与中英空格（使用独立配置避免上面单字母 A->B 测试规则替换 "a p i" 中的 "a"）
        let rulesConfig = VoiceInputConfig()
        let spaced = VoiceTextProcessor.applyLocalRules("Use git hub and a p i\u{6765}\u{67E5}\u{8BE2}123\u{4E2A}", config: rulesConfig)
        #expect(spaced.contains("GitHub"))
        #expect(spaced.contains("API"))
        #expect(spaced.contains("123 \u{4E2A}"))

        // aiPolishEnabled == false 时绝不调用 LLM
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let publicPrivacy = VoiceASRPrivacyContext.evaluate(
            bundleID: "com.apple.TextEdit", appName: "TextEdit", isSecureField: false, privateBundleIDs: config.privateAppBundleIDs
        )
        let resultOff = await VoiceTextProcessor.process("hello git hub", config: config, privacy: publicPrivacy) { text, _ in
            counter.calls += 1
            return "POLISHED: \(text)"
        }
        #expect(counter.calls == 0)
        #expect(!resultOff.usedAIPolish)

        // 隐私应用强制跳过 AI 润色
        config.aiPolishEnabled = true
        let privatePrivacy = VoiceASRPrivacyContext.evaluate(
            bundleID: "com.1password.1password", appName: "1Password", isSecureField: false, privateBundleIDs: config.privateAppBundleIDs
        )
        let resultPrivate = await VoiceTextProcessor.process("secret", config: config, privacy: privatePrivacy) { text, _ in
            counter.calls += 1
            return "POLISHED: \(text)"
        }
        #expect(counter.calls == 0)
        #expect(!resultPrivate.usedAIPolish)

        // 非本地 HTTP 源在隐私上下文下强制切回 Apple 本地
        let routed = VoiceASRRouter.resolveEffectiveSource(
            configured: .localHTTP(url: "https://example.com/asr"),
            privacy: privatePrivacy
        )
        #expect(routed == .appleBuiltIn)
    }

    @MainActor
    @Test func focusGuardAndTransientClipboardMarkers() {
        #expect(
            VoiceTextInjector.evaluateFocusGuard(targetIsCurrent: true, targetWasSecure: false, currentIsSecure: false, originalAppName: "Notes")
                == .proceed
        )
        #expect(
            VoiceTextInjector.evaluateFocusGuard(targetIsCurrent: true, targetWasSecure: true, currentIsSecure: false, originalAppName: "1Password")
                == .blockedSecureField
        )
        #expect(
            VoiceTextInjector.evaluateFocusGuard(targetIsCurrent: false, targetWasSecure: false, currentIsSecure: false, originalAppName: "Slack")
                == .focusChanged(originalAppName: "Slack")
        )

        let pb = NSPasteboard(name: NSPasteboard.Name("PrismKitVoiceTest-\(UUID().uuidString)"))
        pb.clearContents()
        let item = VoiceTextInjector.makeTransientPasteboardItem(for: "voice secret")
        pb.writeObjects([item])
        let captured = ClipboardWatcher.capture(from: pb, recordImages: true)
        #expect(captured == nil)
        pb.releaseGlobally()
    }

    @Test func permissionActionMappingAndBannerRequirements() {
        #expect(VoicePermissionAction.forMicrophone(.notDetermined) == .requestSystemPrompt)
        #expect(VoicePermissionAction.forMicrophone(.denied) == .openSystemSettings)
        #expect(VoicePermissionAction.forMicrophone(.restricted) == .openSystemSettings)
        #expect(VoicePermissionAction.forMicrophone(.authorized) == .alreadyGranted)

        #expect(VoicePermissionAction.forSpeechRecognition(.notDetermined) == .requestSystemPrompt)
        #expect(VoicePermissionAction.forSpeechRecognition(.denied) == .openSystemSettings)
        #expect(VoicePermissionAction.forSpeechRecognition(.restricted) == .openSystemSettings)
        #expect(VoicePermissionAction.forSpeechRecognition(.authorized) == .alreadyGranted)

        let appleNotDetermined = VoicePermissionRequirements.evaluate(
            selectedSource: .appleBuiltIn,
            micGranted: true,
            speechStatus: .notDetermined
        )
        #expect(!appleNotDetermined.needsMicrophone)
        #expect(appleNotDetermined.needsSpeech)
        #expect(appleNotDetermined.needsAnyPermission)
        #expect(VoicePermissionRequirements.shouldShowPermissionBanner(
            enabled: true,
            selectedSource: .appleBuiltIn,
            micGranted: true,
            speechStatus: .notDetermined
        ))
        #expect(!VoicePermissionRequirements.shouldShowPermissionBanner(
            enabled: false,
            selectedSource: .appleBuiltIn,
            micGranted: true,
            speechStatus: .notDetermined
        ))

        let appleDenied = VoicePermissionRequirements.evaluate(
            selectedSource: .appleBuiltIn,
            micGranted: false,
            speechStatus: .denied
        )
        #expect(appleDenied.needsMicrophone)
        #expect(appleDenied.needsSpeech)

        let appleRestricted = VoicePermissionRequirements.evaluate(
            selectedSource: .appleBuiltIn,
            micGranted: true,
            speechStatus: .restricted
        )
        #expect(appleRestricted.needsSpeech)

        let appleReady = VoicePermissionRequirements.evaluate(
            selectedSource: .appleBuiltIn,
            micGranted: true,
            speechStatus: .authorized
        )
        #expect(!appleReady.needsAnyPermission)
        #expect(!VoicePermissionRequirements.shouldShowPermissionBanner(
            enabled: true,
            selectedSource: .appleBuiltIn,
            micGranted: true,
            speechStatus: .authorized
        ))

        let openBotSource = VoiceASRSourceSelection.openBotLocal(id: "sense-voice-small-int8-2024-07-17")
        let openBotMicGranted = VoicePermissionRequirements.evaluate(
            selectedSource: openBotSource,
            micGranted: true,
            speechStatus: .notDetermined
        )
        #expect(!openBotMicGranted.needsMicrophone)
        #expect(!openBotMicGranted.needsSpeech)
        #expect(!VoicePermissionRequirements.shouldShowPermissionBanner(
            enabled: true,
            selectedSource: openBotSource,
            micGranted: true,
            speechStatus: .denied
        ))

        let openBotMicMissing = VoicePermissionRequirements.evaluate(
            selectedSource: openBotSource,
            micGranted: false,
            speechStatus: .authorized
        )
        #expect(openBotMicMissing.needsMicrophone)
        #expect(!openBotMicMissing.needsSpeech)
        #expect(VoicePermissionRequirements.shouldShowPermissionBanner(
            enabled: true,
            selectedSource: openBotSource,
            micGranted: false,
            speechStatus: .authorized
        ))
    }

    @Test func keyMapperToggleShortcutAndConflictDetection() {
        var config = AppConfig()
        let toggle = WinShortcut(keyCode: KeyCode.space, modifiers: [.alt])
        config.voiceInput.toggleShortcut = toggle
        config.voiceInput.triggerMode = .toggleShortcut

        let mapper = KeyMapper(config: config.keyboard)
        var ctx = KeyContext(appKind: .normal, clipboardEnabled: true)
        ctx.voiceInputEnabled = true
        ctx.voiceInputTriggerMode = .toggleShortcut
        ctx.voiceInputToggleShortcut = toggle
        let flags = WinShortcut.flags(for: toggle.winModifiers, layout: config.keyboard.layout)
        #expect(mapper.action(keyCode: KeyCode.space, flags: flags, context: ctx) == .command(.voiceInputToggle))

        let excludingOther = config.otherGlobalShortcuts(excluding: .openSettings)
        #expect(excludingOther.contains(toggle))
        let excludingSelf = config.otherGlobalShortcuts(excluding: .voiceInputToggle)
        #expect(!excludingSelf.contains(toggle))
    }

    @Test func realOpenBotVoiceWorkerSmokeIfInstalled() throws {
        let runtimeDir = VoicePaths.openBotRuntimeDirectory
        let modelDir = VoicePaths.openBotModelsDirectory().appendingPathComponent("sense-voice-small-int8-2024-07-17")
        let fm = FileManager.default
        guard fm.fileExists(atPath: runtimeDir.appendingPathComponent("libsherpa-onnx-c-api.dylib").path),
              fm.fileExists(atPath: modelDir.appendingPathComponent("model.int8.onnx").path) else {
            return
        }
        let exec = try #require(SherpaOnnxRuntimeBridge.workerExecutableURL())

        let probe = SherpaOnnxRuntimeBridge.probeRuntimeDirectory(runtimeDir, executable: exec)
        #expect(probe.ok)
        #expect(probe.abiCompatible)
        #expect(probe.version == "2.0.3")

        let report = LocalModelInspector.inspect(path: modelDir.path)
        #expect(report.isReady)
        let model = VoiceDiscoveredASRModel(
            id: modelDir.lastPathComponent,
            selection: .openBotLocal(id: modelDir.lastPathComponent),
            displayName: report.displayName,
            origin: .openBotRuntime,
            rootPath: modelDir.path,
            architecture: report.architecture ?? .senseVoice,
            files: report.files,
            sizeBytes: report.sizeBytes,
            isReady: true,
            missingFiles: [],
            diagnosticSummary: report.summary
        )

        let tempAIFF = fm.temporaryDirectory.appendingPathComponent("PrismKit-voicetest-\(UUID().uuidString).aiff")
        let tempWAV = fm.temporaryDirectory.appendingPathComponent("PrismKit-voicetest-\(UUID().uuidString).wav")
        defer {
            try? fm.removeItem(at: tempAIFF)
            try? fm.removeItem(at: tempWAV)
            SherpaOnnxRuntimeBridge.shared.shutdownWorker()
        }

        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", tempAIFF.path, "hello world"]
        try say.run()
        say.waitUntilExit()
        #expect(say.terminationStatus == 0)

        let convert = Process()
        convert.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        convert.arguments = ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", tempAIFF.path, tempWAV.path]
        try convert.run()
        convert.waitUntilExit()
        #expect(convert.terminationStatus == 0)

        let text = try SherpaOnnxRuntimeBridge.shared.transcribeWAV(
            runtimeDir: runtimeDir.path,
            model: model,
            wavURL: tempWAV,
            language: "en",
            idleTimeoutSeconds: 60,
            timeout: 30
        )
        #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func appleSpeechFormattingAndHUDDurationHelpers() {
        #expect(VoiceTextProcessor.collapseRedundantSpaces("你好 ，这是测试 。") == "你好，这是测试。")
        #expect(AppleSpeechEngine.joinSegments("你好。", "今天不错") == "你好。今天不错")
        #expect(AppleSpeechEngine.joinSegments("Hello.", "World") == "Hello. World")
        #expect(VoiceHUDController.formatDuration(0) == "0:00")
        #expect(VoiceHUDController.formatDuration(4) == "0:04")
        #expect(VoiceHUDController.formatDuration(65) == "1:05")
        #expect(VoiceHUDController.formatDuration(3665) == "1:01:05")
    }

    @Test func sanitizeEmptyOrPunctuationOnlyAndFillerCleanup() async {
        for emptyCase in ["", "  \n\t ", "。", "，。？！", "...", ".", "、", "<|zh|><|NEUTRAL|>。"] {
            #expect(VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(emptyCase) == "")
            #expect(VoiceTextProcessor.hasMeaningfulContent(emptyCase) == false)
        }

        for meaningful in ["好", "1", "OK", "你好 ，世界"] {
            #expect(VoiceTextProcessor.hasMeaningfulContent(meaningful) == true)
            #expect(!VoiceTextProcessor.sanitizeEmptyOrPunctuationOnly(meaningful).isEmpty)
        }

        let config = VoiceInputConfig()
        #expect(VoiceTextProcessor.applyLocalRules("你好 ，世界", config: config) == "你好，世界")
        #expect(VoiceTextProcessor.applyLocalRules("嗯。", config: config) == "")
        #expect(VoiceTextProcessor.applyLocalRules("嗯。你好", config: config) == "你好")
        #expect(VoiceTextProcessor.applyLocalRules("\"好\"。谢谢", config: config) == "\"好\"。谢谢")

        var rulesOff = VoiceInputConfig()
        rulesOff.localRulesEnabled = false
        let publicPrivacy = VoiceASRPrivacyContext.evaluate(
            bundleID: "com.apple.TextEdit", appName: "TextEdit", isSecureField: false, privateBundleIDs: []
        )
        let processed = await VoiceTextProcessor.process("。", config: rulesOff, privacy: publicPrivacy)
        #expect(processed.finalText == "")
    }

    @Test func pcmInt16Base64RoundTrip() {
        #expect(VoicePCMCodec.encodePCMInt16Base64([]) == "")
        #expect(VoicePCMCodec.decodePCMInt16Base64("").isEmpty)
        #expect(VoicePCMCodec.decodePCMInt16Base64("!!!not-base64!!!").isEmpty)

        let input: [Float] = [-1.0, -0.5, 0.0, 0.5, 1.0, .nan, 2.0, -2.0]
        let encoded = VoicePCMCodec.encodePCMInt16Base64(input)
        #expect(!encoded.isEmpty)
        let decoded = VoicePCMCodec.decodePCMInt16Base64(encoded)
        #expect(decoded.count == input.count)

        let expected: [Float] = [-1.0, -0.5, 0.0, 0.5, 1.0, 0.0, 1.0, -1.0]
        for i in 0 ..< expected.count {
            #expect(abs(decoded[i] - expected[i]) < 0.001)
        }
    }

    @Test func realOpenBotStreamingSessionSmokeIfInstalled() async throws {
        let runtimeDir = VoicePaths.openBotRuntimeDirectory
        let modelDir = VoicePaths.openBotModelsDirectory().appendingPathComponent("sense-voice-small-int8-2024-07-17")
        let fm = FileManager.default
        guard fm.fileExists(atPath: runtimeDir.appendingPathComponent("libsherpa-onnx-c-api.dylib").path),
              fm.fileExists(atPath: modelDir.appendingPathComponent("model.int8.onnx").path) else {
            return
        }
        _ = try #require(SherpaOnnxRuntimeBridge.workerExecutableURL())

        let report = LocalModelInspector.inspect(path: modelDir.path)
        #expect(report.isReady)
        let model = VoiceDiscoveredASRModel(
            id: modelDir.lastPathComponent,
            selection: .openBotLocal(id: modelDir.lastPathComponent),
            displayName: report.displayName,
            origin: .openBotRuntime,
            rootPath: modelDir.path,
            architecture: report.architecture ?? .senseVoice,
            files: report.files,
            sizeBytes: report.sizeBytes,
            isReady: true,
            missingFiles: [],
            diagnosticSummary: report.summary
        )

        let tempAIFF = fm.temporaryDirectory.appendingPathComponent("PrismKit-streamtest-\(UUID().uuidString).aiff")
        let tempWAV = fm.temporaryDirectory.appendingPathComponent("PrismKit-streamtest-\(UUID().uuidString).wav")
        defer {
            try? fm.removeItem(at: tempAIFF)
            try? fm.removeItem(at: tempWAV)
            SherpaOnnxRuntimeBridge.shared.shutdownWorker()
        }

        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", tempAIFF.path, "Hello, this is a streaming voice input test for PrismKit."]
        try say.run()
        say.waitUntilExit()
        #expect(say.terminationStatus == 0)

        let convert = Process()
        convert.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        convert.arguments = ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", tempAIFF.path, tempWAV.path]
        try convert.run()
        convert.waitUntilExit()
        #expect(convert.terminationStatus == 0)

        let audio = try VoiceWAVCodec.readMonoFloatSamples(from: tempWAV)
        #expect(audio.sampleRate == 16_000)
        #expect(!audio.samples.isEmpty)

        // 1. warmup + transcribePCM
        try SherpaOnnxRuntimeBridge.shared.warmup(
            runtimeDir: runtimeDir.path,
            model: model,
            language: "en",
            idleTimeoutSeconds: 60
        )
        let pcmText = try SherpaOnnxRuntimeBridge.shared.transcribePCM(
            runtimeDir: runtimeDir.path,
            model: model,
            samples: audio.samples,
            sampleRate: 16_000,
            language: "en",
            idleTimeoutSeconds: 60
        )
        #expect(!pcmText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        // 2. SherpaOnnxASRSession 流式增量回调
        final class PartialBox: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [String] = []
            func append(_ value: String) { lock.withLock { values.append(value) } }
            var snapshot: [String] { lock.withLock { values } }
        }
        let partials = PartialBox()
        let session = SherpaOnnxASRSession(
            model: model,
            language: "en",
            preferManagedRuntime: false,
            idleTimeoutSeconds: 60
        )
        #expect(session.supportsPartialResults == true)
        try await session.start { partial in
            partials.append(partial)
        }

        let chunkSize = 3_200 // 0.2s
        var offset = 0
        while offset < audio.samples.count {
            let end = min(audio.samples.count, offset + chunkSize)
            session.appendPCM16k(Array(audio.samples[offset ..< end]))
            offset = end
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        try? await Task.sleep(nanoseconds: 450_000_000)

        let finalResult = try await session.finish()
        #expect(!finalResult.isEmpty)
        #expect(!partials.snapshot.isEmpty)

        // 3. 纯静音返回空串且无草稿回调
        let silentPartials = PartialBox()
        let silentSession = SherpaOnnxASRSession(
            model: model,
            language: "en",
            preferManagedRuntime: false,
            idleTimeoutSeconds: 60
        )
        try await silentSession.start { partial in
            silentPartials.append(partial)
        }
        silentSession.appendPCM16k([Float](repeating: 0, count: 24_000))
        try? await Task.sleep(nanoseconds: 350_000_000)
        let silentFinal = try await silentSession.finish()
        #expect(silentFinal == "")
        #expect(silentPartials.snapshot.isEmpty)
    }

    @Test func realAppleSpeechTranscriptionIfInstalled() async throws {
        guard #available(macOS 26.0, *), SpeechTranscriber.isAvailable else { return }
        let installed = await SpeechTranscriber.installedLocales
        let installedIDs = Set(installed.map { AppleSpeechEngine.normalizeLocaleID($0.identifier) })
        guard installedIDs.contains("zh-cn") else { return }

        let fm = FileManager.default
        let tempAIFF = fm.temporaryDirectory.appendingPathComponent("PrismKit-apple-asr-\(UUID().uuidString).aiff")
        let tempWAV = fm.temporaryDirectory.appendingPathComponent("PrismKit-apple-asr-\(UUID().uuidString).wav")
        defer {
            try? fm.removeItem(at: tempAIFF)
            try? fm.removeItem(at: tempWAV)
        }

        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Tingting", "-o", tempAIFF.path, "你好，这是苹果语音识别测试"]
        try say.run()
        say.waitUntilExit()
        #expect(say.terminationStatus == 0)

        let convert = Process()
        convert.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        convert.arguments = ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", tempAIFF.path, tempWAV.path]
        try convert.run()
        convert.waitUntilExit()
        #expect(convert.terminationStatus == 0)

        let audio = try VoiceWAVCodec.readMonoFloatSamples(from: tempWAV)
        #expect(audio.sampleRate == 16_000)
        #expect(!audio.samples.isEmpty)

        let session = AppleSpeechEngine.makeSession(preferredLanguage: "zh-CN")
        final class PartialBox: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [String] = []
            func append(_ value: String) { lock.withLock { values.append(value) } }
            var count: Int { lock.withLock { values.count } }
        }
        let partials = PartialBox()

        let chunkSize = 1_024
        var chunks: [[Float]] = []
        var offset = 0
        while offset < audio.samples.count {
            let end = min(audio.samples.count, offset + chunkSize)
            chunks.append(Array(audio.samples[offset ..< end]))
            offset = end
        }

        // 模拟真实按键录音：先喂入前几帧 16kHz PCM，再异步启动 session，确保不丢开头字也不发生竞态。
        let splitIndex = min(20, chunks.count)
        for chunk in chunks[0 ..< splitIndex] {
            session.appendPCM16k(chunk)
        }
        let startTask = Task {
            try await session.start { partial in
                partials.append(partial)
            }
        }
        for chunk in chunks[splitIndex...] {
            session.appendPCM16k(chunk)
        }
        try await startTask.value

        let raw = try await session.finish()
        let cleaned = VoiceTextProcessor.applyLocalRules(raw, config: VoiceInputConfig())
        #expect(!cleaned.isEmpty)
        #expect(cleaned.contains("苹果") || cleaned.contains("语音") || cleaned.contains("测试"))
        #expect(partials.count > 0)
    }

    @Test func voiceConfigNewFieldsAndMicResolution() throws {
        let d = VoiceInputConfig()
        #expect(d.preferredInputDeviceUID == "")
        #expect(d.soundFeedbackEnabled == true)
        #expect(d.prewarmModelOnLaunch == true)

        let legacy = try JSONDecoder().decode(VoiceInputConfig.self, from: Data("{}".utf8))
        #expect(legacy.preferredInputDeviceUID == "")
        #expect(legacy.soundFeedbackEnabled == true)
        #expect(legacy.prewarmModelOnLaunch == true)

        let builtIn = AudioInputDevice(id: "built-in", deviceID: 1, name: "MacBook Pro Mic", isBuiltIn: true, isBluetooth: false)
        let airpods = AudioInputDevice(id: "airpods", deviceID: 2, name: "AirPods Pro", isBuiltIn: false, isBluetooth: true)
        let usb = AudioInputDevice(id: "usb-mic", deviceID: 3, name: "USB Condenser", isBuiltIn: false, isBluetooth: false)
        let all = [builtIn, airpods, usb]

        // Auto avoids Bluetooth default -> built-in
        #expect(VoiceAudioCapture.resolveInputDeviceID(preferredUID: "", devices: all, defaultDeviceID: 2) == 1)
        // Auto keeps non-Bluetooth USB default
        #expect(VoiceAudioCapture.resolveInputDeviceID(preferredUID: "", devices: all, defaultDeviceID: 3) == nil)
        // System default sentinel always leaves OS default intact
        #expect(VoiceAudioCapture.resolveInputDeviceID(preferredUID: VoiceInputConfig.systemDefaultMicrophoneSentinel, devices: all, defaultDeviceID: 2) == nil)
        // Explicit UID resolves matching device or nil if unplugged
        #expect(VoiceAudioCapture.resolveInputDeviceID(preferredUID: "usb-mic", devices: all, defaultDeviceID: 1) == 3)
        #expect(VoiceAudioCapture.resolveInputDeviceID(preferredUID: "missing-mic", devices: all, defaultDeviceID: 1) == nil)
    }

    @MainActor
    @Test func clipboardBackupPreservesOversizedAndAXVerification() {
        let pb = NSPasteboard(name: NSPasteboard.Name("PrismKitVoiceBackup-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        pb.clearContents()
        #expect(VoiceTextInjector.captureBackup(of: pb) == .empty)

        pb.setString("small text", forType: .string)
        let smallBackup = VoiceTextInjector.captureBackup(of: pb, maxBytes: 1024)
        if case .snapshot = smallBackup {
            // ok
        } else {
            Issue.record("Expected snapshot backup")
        }
        pb.clearContents()
        pb.setString("transient", forType: .string)
        VoiceTextInjector.restoreBackup(smallBackup, to: pb)
        #expect(pb.string(forType: .string) == "small text")

        // Oversized (> maxBytes) returns .skippedOversized and restoreBackup MUST NOT clear the clipboard.
        let oversizedBackup = VoiceTextInjector.captureBackup(of: pb, maxBytes: 2)
        #expect(oversizedBackup == .skippedOversized)
        pb.clearContents()
        pb.setString("big screenshot sentinel", forType: .string)
        VoiceTextInjector.restoreBackup(oversizedBackup, to: pb)
        #expect(pb.string(forType: .string) == "big screenshot sentinel")

        // AX direct insertion verifier
        #expect(VoiceTextInjector.verifyDirectInsertion(before: "hello ", after: "hello world", inserted: "world", selectedBefore: "", insertionLocation: 6) == true)
        #expect(VoiceTextInjector.verifyDirectInsertion(before: "hello old", after: "hello new", inserted: "new", selectedBefore: "old", insertionLocation: 6) == true)
        #expect(VoiceTextInjector.verifyDirectInsertion(before: "hello", after: "hello", inserted: "world", selectedBefore: "", insertionLocation: 5) == false)
        #expect(VoiceTextInjector.verifyDirectInsertion(before: "hello", after: "hello xyz", inserted: "world", selectedBefore: "", insertionLocation: 6) == false)
        #expect(VoiceTextInjector.shouldAttemptDirectAXInsert(bundleID: "com.apple.Terminal") == false)
        #expect(VoiceTextInjector.shouldAttemptDirectAXInsert(bundleID: "com.apple.TextEdit") == true)
    }

    @Test func voiceHoldGuardComboAndCancelBehavior() {
        var guardState = VoiceHoldGuard()

        // 1. Key pressed before 0.16s timer cancels start cleanly
        guard case .scheduleStart(let t1) = guardState.handleTargetModifierDown(KeyCode.rightCommand, otherModifiersPresent: false) else {
            Issue.record("Expected scheduleStart"); return
        }
        #expect(guardState.handleOtherModifierOrKey() == .none)
        #expect(guardState.handleTimerFired(expectedToken: t1, targetKeyCode: KeyCode.rightCommand) == .none)
        #expect(guardState.handleTargetModifierUp() == .none)

        // 2. Slow Right Command + C cancels active recording and suppresses holdEnd on release
        guard case .scheduleStart(let t2) = guardState.handleTargetModifierDown(KeyCode.rightCommand, otherModifiersPresent: false) else {
            Issue.record("Expected scheduleStart"); return
        }
        #expect(guardState.handleTimerFired(expectedToken: t2, targetKeyCode: KeyCode.rightCommand) == .emitStart)
        #expect(guardState.handleOtherModifierOrKey() == .emitCancel)
        #expect(guardState.handleTargetModifierUp() == .none)

        // 3. Clean hold -> release emits start then end
        guard case .scheduleStart(let t3) = guardState.handleTargetModifierDown(KeyCode.rightOption, otherModifiersPresent: false) else {
            Issue.record("Expected scheduleStart"); return
        }
        #expect(guardState.handleTimerFired(expectedToken: t3, targetKeyCode: KeyCode.rightOption) == .emitStart)
        #expect(guardState.handleTargetModifierUp() == .emitEnd)
    }

    @Test func adaptiveIncrementSamplesAndAIPolisher() throws {
        #expect(SherpaOnnxASRSession.adaptiveIncrementSamples(architecture: .senseVoice, activeWindowSamples: 32_000) == 6_400)
        #expect(SherpaOnnxASRSession.adaptiveIncrementSamples(architecture: .senseVoice, activeWindowSamples: 80_000) == 8_800)
        #expect(SherpaOnnxASRSession.adaptiveIncrementSamples(architecture: .senseVoice, activeWindowSamples: 160_000) == 11_200)
        #expect(SherpaOnnxASRSession.adaptiveIncrementSamples(architecture: .whisper, activeWindowSamples: 32_000) == 14_400)
        #expect(SherpaOnnxASRSession.adaptiveIncrementSamples(architecture: .whisper, activeWindowSamples: 96_000) == 20_800)

        var cfg = VoiceInputConfig()
        cfg.aiPolishSource = .ollama
        cfg.aiPolishModelID = "qwen2.5:7b"
        let ollamaSpec = try VoiceAIPolisher.buildRequestSpec(text: "hello", config: cfg, translationConfig: TranslationConfig())
        #expect(ollamaSpec.isOllamaNative == true)
        #expect(ollamaSpec.url.absoluteString == "http://127.0.0.1:11434/api/chat")

        cfg.aiPolishSource = .lmStudio
        cfg.aiPolishEndpoint = ""
        cfg.aiPolishModelID = "local-model"
        let lmSpec = try VoiceAIPolisher.buildRequestSpec(text: "hello", config: cfg, translationConfig: TranslationConfig())
        #expect(lmSpec.isOllamaNative == false)
        #expect(lmSpec.url.absoluteString == "http://127.0.0.1:1234/v1/chat/completions")

        var transCfg = TranslationConfig()
        transCfg.provider = .openAI
        transCfg.openAIBaseURL = "http://127.0.0.1:11434/v1"
        transCfg.openAIModel = "qwen2.5:7b"
        cfg.aiPolishSource = .translationReuse
        let reuseSpec = try VoiceAIPolisher.buildRequestSpec(text: "hello", config: cfg, translationConfig: transCfg)
        #expect(reuseSpec.url.absoluteString == "http://127.0.0.1:11434/v1/chat/completions")

        cfg.aiPolishSource = .manualEndpoint
        cfg.aiPolishEndpoint = "http://127.0.0.1:9000/v1"
        cfg.aiPolishModelID = "my-llm"
        let manualSpec = try VoiceAIPolisher.buildRequestSpec(text: "hello", config: cfg, translationConfig: TranslationConfig())
        #expect(manualSpec.url.absoluteString == "http://127.0.0.1:9000/v1/chat/completions")

        #expect(VoiceAIPolisher.parseResponseData(Data(#"{"message":{"content":"Hi!"}}"#.utf8), isOllamaNative: true) == "Hi!")
        #expect(VoiceAIPolisher.parseResponseData(Data(#"{"choices":[{"message":{"content":"Hello!"}}]}"#.utf8), isOllamaNative: false) == "Hello!")

        #expect(VoiceAIPolisher.sanitizePolishOutput(original: "hello", polished: "<think>reasoning</think>\n```\n\"Hello.\"\n```") == "Hello.")
        let runaway = String(repeating: "a", count: 500)
        #expect(VoiceAIPolisher.sanitizePolishOutput(original: "hi", polished: runaway) == nil)
    }

    @Test func realOpenBotCachedProbeAndSileroVADIfInstalled() throws {
        let runtimeDir = VoicePaths.openBotRuntimeDirectory
        let modelDir = VoicePaths.openBotModelsDirectory().appendingPathComponent("sense-voice-small-int8-2024-07-17")
        let fm = FileManager.default
        guard fm.fileExists(atPath: runtimeDir.appendingPathComponent("libsherpa-onnx-c-api.dylib").path),
              fm.fileExists(atPath: runtimeDir.appendingPathComponent("silero_vad_v5.onnx").path),
              fm.fileExists(atPath: modelDir.appendingPathComponent("model.int8.onnx").path) else {
            return
        }
        defer { SherpaOnnxRuntimeBridge.shared.shutdownWorker() }

        SherpaOnnxRuntimeBridge.shared.invalidateRuntimeProbeCache()
        let first = try #require(SherpaOnnxRuntimeBridge.shared.resolveBestRuntime(preferManaged: false))
        #expect(first.hasVAD == true)
        let t0 = ProcessInfo.processInfo.systemUptime
        let second = try #require(SherpaOnnxRuntimeBridge.shared.resolveBestRuntime(preferManaged: false))
        let cacheElapsed = ProcessInfo.processInfo.systemUptime - t0
        #expect(second.runtimeDir == first.runtimeDir)
        #expect(second.version == first.version)
        #expect(cacheElapsed < 0.05)

        let report = LocalModelInspector.inspect(path: modelDir.path)
        let model = VoiceDiscoveredASRModel(
            id: modelDir.lastPathComponent,
            selection: .openBotLocal(id: modelDir.lastPathComponent),
            displayName: report.displayName,
            origin: .openBotRuntime,
            rootPath: modelDir.path,
            architecture: report.architecture ?? .senseVoice,
            files: report.files,
            sizeBytes: report.sizeBytes,
            isReady: true,
            missingFiles: [],
            diagnosticSummary: report.summary
        )

        let silentRes = try SherpaOnnxRuntimeBridge.shared.transcribePCMWithVAD(
            runtimeDir: first.runtimeDir,
            model: model,
            samples: [Float](repeating: 0, count: 16_000),
            sampleRate: 16_000,
            language: "en",
            useVAD: true,
            idleTimeoutSeconds: 60
        )
        #expect(silentRes.vadUsed == true)
        #expect(silentRes.hasSpeech == false)
        #expect(silentRes.text == "")

        let tempAIFF = fm.temporaryDirectory.appendingPathComponent("PrismKit-vadtest-\(UUID().uuidString).aiff")
        let tempWAV = fm.temporaryDirectory.appendingPathComponent("PrismKit-vadtest-\(UUID().uuidString).wav")
        defer {
            try? fm.removeItem(at: tempAIFF)
            try? fm.removeItem(at: tempWAV)
        }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", tempAIFF.path, "Testing Silero voice activity detection."]
        try say.run()
        say.waitUntilExit()
        let convert = Process()
        convert.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        convert.arguments = ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", tempAIFF.path, tempWAV.path]
        try convert.run()
        convert.waitUntilExit()
        let audio = try VoiceWAVCodec.readMonoFloatSamples(from: tempWAV)
        let speechRes = try SherpaOnnxRuntimeBridge.shared.transcribePCMWithVAD(
            runtimeDir: first.runtimeDir,
            model: model,
            samples: audio.samples,
            sampleRate: 16_000,
            language: "en",
            useVAD: true,
            idleTimeoutSeconds: 60
        )
        #expect(speechRes.vadUsed == true)
        #expect(speechRes.hasSpeech == true)
        #expect(!speechRes.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
