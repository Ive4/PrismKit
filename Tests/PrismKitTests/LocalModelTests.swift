// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import PrismKit

@Suite struct LocalModelTests {

    @Test func configDefaultsAndLegacyDecoding() throws {
        let defaults = LocalModelConfig()
        #expect(defaults.enabled == true)
        #expect(defaults.gatewayAutoStart == true)
        #expect(defaults.gatewayPort == 11435)
        #expect(defaults.activeToolModelID.isEmpty)
        #expect(defaults.activeVisionModelID.isEmpty)
        #expect(defaults.disableThinkingForToolAlias == true)
        #expect(defaults.preferredMLXEngine == .auto)

        // Legacy JSON missing all new keys should decode cleanly with safe defaults
        let legacyJSON = Data(#"{"enabled":true,"gatewayPort":99999,"activeToolModelID":"mlx:legacy-model"}"#.utf8)
        let decoded = try JSONDecoder().decode(LocalModelConfig.self, from: legacyJSON)
        #expect(decoded.enabled == true)
        #expect(decoded.gatewayPort == 65535)
        #expect(decoded.activeToolModelID == "mlx-legacy-model")
        #expect(decoded.idleTimeoutSeconds == 300)

        // AppConfig missing `localModels` section must decode safely
        let appLegacy = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        #expect(appLegacy.localModels.gatewayPort == 11435)
    }

    @Test func scannerDetectsMLXDirectoryAndGGUFWithMMProjAndShards() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PrismKit-LocalModelScan-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        // Create managed MLX directory mimicking Hugging Face structure
        let mlxDir = root.appendingPathComponent("mlx/models--org--Demo-VL-4bit/snapshots/abc123", isDirectory: true)
        try fm.createDirectory(at: mlxDir, withIntermediateDirectories: true)
        try Data(#"{"model_type":"qwen2_vl","max_position_embeddings":32768,"quantization":{"bits":4},"vision_config":{}}"#.utf8)
            .write(to: mlxDir.appendingPathComponent("config.json"))
        try Data(#"{"chat_template":"<tool_call>"}"#.utf8)
            .write(to: mlxDir.appendingPathComponent("tokenizer_config.json"))
        try Data([0x01, 0x02, 0x03]).write(to: mlxDir.appendingPathComponent("model.safetensors"))

        // Create managed GGUF directory with 2 shards + companion mmproj
        let ggufDir = root.appendingPathComponent("gguf/demo-vision", isDirectory: true)
        try fm.createDirectory(at: ggufDir, withIntermediateDirectories: true)
        let ggufHeader = makeSyntheticGGUFv3Header(arch: "qwen2vl", name: "Demo Vision", sizeLabel: "3B", contextLength: 8192, hasTools: true)
        let shard1 = ggufDir.appendingPathComponent("Demo-Vision-3B-Q4_K_M-00001-of-00002.gguf")
        let shard2 = ggufDir.appendingPathComponent("Demo-Vision-3B-Q4_K_M-00002-of-00002.gguf")
        let mmproj = ggufDir.appendingPathComponent("mmproj-Demo-Vision-3B-Q8_0.gguf")
        try ggufHeader.write(to: shard1)
        try Data(repeating: 0xAA, count: 64).write(to: shard2)
        try Data(repeating: 0xBB, count: 32).write(to: mmproj)

        var cfg = LocalModelConfig()
        cfg.modelsDirectory = root.path
        cfg.scanExternalCaches = false
        let scanner = LocalModelScanner(registryURL: root.appendingPathComponent("registry.json"))
        let res = scanner.scan(config: cfg)

        #expect(res.installedModels.count == 2)

        let mlxModel = try #require(res.installedModels.first { $0.backend == .mlx })
        #expect(!mlxModel.id.contains(":"))
        #expect(mlxModel.displayName == "org/Demo-VL-4bit")
        #expect(mlxModel.supportsVision == true)
        #expect(mlxModel.supportsTools == true)
        #expect(mlxModel.quantization == "4-bit")
        #expect(mlxModel.contextLength == 32768)

        let ggufModel = try #require(res.installedModels.first { $0.backend == .llamaCpp })
        #expect(!ggufModel.id.contains(":"))
        #expect(ggufModel.shardCount == 2)
        #expect(ggufModel.mmprojPath != nil)
        #expect(ggufModel.supportsVision == true)
        #expect(ggufModel.supportsTools == true)
        #expect(ggufModel.architecture == "qwen2vl")
        #expect(ggufModel.quantization == "Q4_K_M")
        #expect(ggufModel.parameterSize == "3B")
        #expect(ggufModel.contextLength == 8192)
    }

    @Test func gatewayRoutesToolAliasStripsThinkAndBlocksCSRF() async throws {
        // Pure helper checks
        #expect(LocalInstalledModel.conciseDisplayTitle(from: "OpenBMB--MiniCPM5-15B-A2.5B-MLX") == "MiniCPM5-15B-A2.5B")
        #expect(LocalInstalledModel.shortBadgeTitle(from: "OpenBMB--MiniCPM5-15B-A2.5B-MLX") == "MiniCPM5-15B")
        #expect(LocalInstalledModel.shortBadgeTitle(from: "models--org--Qwen3-14B-Instruct-GGUF") == "Qwen3-14B")

        var payload: [String: Any] = [
            "model": "local-tool",
            "messages": [["role": "user", "content": "hi"]],
            "reasoning_effort": "medium",
            "reasoning": ["effort": "low"],
            "thinking": ["type": "enabled"],
        ]
        payload = LocalModelGatewayServer.injectDisableThinking(into: payload)
        #expect((payload["enable_thinking"] as? Bool) == false)
        let kwargs = payload["chat_template_kwargs"] as? [String: Any]
        #expect((kwargs?["enable_thinking"] as? Bool) == false)
        #expect(payload["reasoning_effort"] == nil)
        #expect(payload["reasoning"] == nil)
        #expect(payload["thinking"] == nil)

        let toolCfg = LocalModelConfig()
        #expect(LocalModelGatewayServer.shouldDisableThinking(
            payload: ["reasoning_effort": "medium"],
            isToolAlias: false,
            isActiveToolModel: true,
            config: toolCfg
        ) == true)
        #expect(LocalModelGatewayServer.shouldDisableThinking(
            payload: ["reasoning_effort": "high"],
            isToolAlias: false,
            isActiveToolModel: true,
            config: toolCfg
        ) == false)

        let rawResp = Data(#"{"choices":[{"message":{"role":"assistant","content":"<think>reasoning here</think>\n{\"title\":\"Test\"}"}}]}"#.utf8)
        let strippedData = LocalModelGatewayServer.stripLeadingThinkBlocks(inOpenAIResponseData: rawResp)
        let parsed = try JSONSerialization.jsonObject(with: strippedData) as? [String: Any]
        let choices = parsed?["choices"] as? [[String: Any]]
        let msg = choices?.first?["message"] as? [String: Any]
        #expect((msg?["content"] as? String) == #"{"title":"Test"}"#)

        // Legacy colon-prefixed ID resolves to normalized model ID
        let normalizedDemo = LocalInstalledModel(
            id: "mlx-demo",
            displayName: "Demo",
            backend: .mlx,
            canonicalPath: "/tmp/demo",
            sizeBytes: 1_000_000,
            supportsVision: false,
            supportsTools: true,
            sourceOrigin: "managed"
        )
        let snapForResolve = LocalGatewaySnapshot(
            config: LocalModelConfig(),
            installedModels: [normalizedDemo],
            runningWorkers: [],
            runtimes: LocalRuntimeStatus()
        )
        #expect(LocalModelGatewayServer.resolveTargetModel(requestedModel: "mlx:demo", snapshot: snapForResolve)?.id == "mlx-demo")

        // Live ephemeral port gateway test
        let delegate = MockGatewayDelegate()
        let server = LocalModelGatewayServer()
        server.delegate = delegate
        try server.start(port: 0)
        defer { server.stop() }
        let port = server.boundPort
        #expect(port > 0)

        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        // 1. /v1/status returns ok:true
        let (statusData, statusResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/v1/status")!)
        #expect((statusResp as? HTTPURLResponse)?.statusCode == 200)
        let statusObj = try JSONSerialization.jsonObject(with: statusData) as? [String: Any]
        #expect((statusObj?["ok"] as? Bool) == true)

        // 2. /v1/models omits local-tool when unbound
        let (modelsData, _) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/v1/models")!)
        let modelsObj = try JSONSerialization.jsonObject(with: modelsData) as? [String: Any]
        let modelList = (modelsObj?["data"] as? [[String: Any]]) ?? []
        #expect(!modelList.contains { ($0["id"] as? String) == "local-tool" })

        // 3. POST /v1/chat/completions with unbound local-tool returns clear 404
        var chatReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!)
        chatReq.httpMethod = "POST"
        chatReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        chatReq.httpBody = try JSONSerialization.data(withJSONObject: ["model": "local-tool", "messages": []])
        let (_, chatResp) = try await session.data(for: chatReq)
        #expect((chatResp as? HTTPURLResponse)?.statusCode == 404)

        // 4. CSRF Origin header rejected on mutating admin route
        var csrfReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/workers/unload")!)
        csrfReq.httpMethod = "POST"
        csrfReq.setValue("https://evil.example.com", forHTTPHeaderField: "Origin")
        let (_, csrfResp) = try await session.data(for: csrfReq)
        #expect((csrfResp as? HTTPURLResponse)?.statusCode == 403)

        // 5. Local non-browser unload succeeds
        var localReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/workers/unload")!)
        localReq.httpMethod = "POST"
        let (_, localResp) = try await session.data(for: localReq)
        #expect((localResp as? HTTPURLResponse)?.statusCode == 200)

        // 5b. /v1/alma/sync rejects browser CSRF Origin and allows local requests
        var syncCSRFReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/alma/sync")!)
        syncCSRFReq.httpMethod = "POST"
        syncCSRFReq.setValue("https://evil.example.com", forHTTPHeaderField: "Origin")
        let (_, syncCSRFResp) = try await session.data(for: syncCSRFReq)
        #expect((syncCSRFResp as? HTTPURLResponse)?.statusCode == 403)

        var syncLocalReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/alma/sync")!)
        syncLocalReq.httpMethod = "POST"
        let (_, syncLocalResp) = try await session.data(for: syncLocalReq)
        #expect((syncLocalResp as? HTTPURLResponse)?.statusCode == 200)

        // 6. Calling start(port:) again on the already-bound port is idempotent
        try server.start(port: port)
        let (_, idempResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/v1/status")!)
        #expect((idempResp as? HTTPURLResponse)?.statusCode == 200)

        // 7. stop() followed immediately by start(port:) rebinds cleanly without EADDRINUSE
        server.stop()
        try server.start(port: port)
        let (_, rebindResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/v1/status")!)
        #expect((rebindResp as? HTTPURLResponse)?.statusCode == 200)
    }

    @Test func almaIntegratorPayloadsPreserveFullSettings() {
        var cfg = LocalModelConfig()
        cfg.activeToolModelID = "mlx-minicpm5-4bit"
        let demoModel = LocalInstalledModel(
            id: "mlx-minicpm5-4bit",
            displayName: "OpenBMB--MiniCPM5-15B-A2.5B-MLX",
            backend: .mlx,
            canonicalPath: "/tmp/demo",
            sizeBytes: 2_000_000_000,
            supportsVision: false,
            supportsTools: true,
            sourceOrigin: "managed"
        )
        let (ids, avail) = LocalModelAlmaIntegrator.buildProviderModelsPayload(config: cfg, installedModels: [demoModel])
        #expect(!ids.contains("local-tool"))
        #expect(!ids.contains("local-vision"))
        #expect(ids == ["mlx-minicpm5-4bit"])
        #expect(avail.count == 1)
        let modelEntry = avail.first { ($0["id"] as? String) == "mlx-minicpm5-4bit" }
        #expect(modelEntry?["name"] as? String == "MiniCPM5-15B · MLX")
        for entry in avail {
            #expect((entry["isManual"] as? Bool) == true)
            #expect((entry["apiFormat"] as? String) == "openai-chat")
            let overrides = entry["capabilityOverrides"] as? [String: Any]
            #expect((overrides?["functionCalling"] as? Bool) == true)
            #expect((overrides?["reasoning"] as? Bool) == false)
        }

        let existing: [String: Any] = [
            "general": ["language": "zh"],
            "chat": ["defaultModel": "antigravity-acp:gemini"],
            "toolModel": NSNull(),
        ]
        let updated = LocalModelAlmaIntegrator.applyingBinding(
            role: "tool",
            providerID: "prismkit-local",
            modelID: "mlx-minicpm5-4bit",
            to: existing
        )
        #expect((updated["general"] as? [String: Any])?["language"] as? String == "zh")
        #expect((updated["chat"] as? [String: Any])?["defaultModel"] as? String == "antigravity-acp:gemini")
        let tm = updated["toolModel"] as? [String: Any]
        #expect((tm?["model"] as? String) == "prismkit-local:mlx-minicpm5-4bit")
        #expect((tm?["thinking"] as? String) == "least")

        let fallback = LocalModelAlmaIntegrator.applyingBinding(role: "tool", providerID: "prismkit-local", to: existing)
        #expect((fallback["toolModel"] as? [String: Any])?["model"] as? String == "prismkit-local:local-tool")
    }

    @Test func registryDirectInputParsing() {
        let hf = LocalModelRegistryClient.parseDirectInput("mlx-community/Demo-Model-4bit")
        #expect(hf?.repoID == "mlx-community/Demo-Model-4bit")
        #expect(hf?.source == nil)

        let hfURL = LocalModelRegistryClient.parseDirectInput("https://hf-mirror.com/org/repo-GGUF/tree/main")
        #expect(hfURL?.repoID == "org/repo-GGUF")
        #expect(hfURL?.source == .huggingface)

        let msURL = LocalModelRegistryClient.parseDirectInput("https://modelscope.cn/models/org/repo")
        #expect(msURL?.repoID == "org/repo")
        #expect(msURL?.source == .modelscope)
    }

    @Test func runtimeManagerLaunchSpecFixesVLLMServeAndRoutesMLXVLM() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PrismKit-RuntimeSpec-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let venvBin = root.appendingPathComponent(".venv/bin", isDirectory: true)
        let sitePackages = root.appendingPathComponent(".venv/lib/python3.13/site-packages", isDirectory: true)
        let lmModels = sitePackages.appendingPathComponent("mlx_lm/models", isDirectory: true)
        let vlmModels = sitePackages.appendingPathComponent("mlx_vlm/models/minicpm5_moe", isDirectory: true)
        try fm.createDirectory(at: venvBin, withIntermediateDirectories: true)
        try fm.createDirectory(at: lmModels, withIntermediateDirectories: true)
        try fm.createDirectory(at: vlmModels, withIntermediateDirectories: true)

        let vllmBin = venvBin.appendingPathComponent("vllm-mlx")
        let lmBin = venvBin.appendingPathComponent("mlx_lm.server")
        let vlmBin = venvBin.appendingPathComponent("mlx_vlm.server")
        let pyBin = venvBin.appendingPathComponent("python3")
        for bin in [vllmBin, lmBin, vlmBin, pyBin] {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: bin)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        }
        try Data("# stub\n".utf8).write(to: lmModels.appendingPathComponent("qwen3.py"))
        try Data("# stub\n".utf8).write(to: vlmModels.appendingPathComponent("minicpm5_moe.py"))

        let qwenDir = root.appendingPathComponent("models/qwen3-4bit", isDirectory: true)
        let miniCPMDir = root.appendingPathComponent("models/minicpm5-moe", isDirectory: true)
        let vlDir = root.appendingPathComponent("models/vision-vl", isDirectory: true)
        for dir in [qwenDir, miniCPMDir, vlDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data(#"{"model_type":"qwen3","architectures":["Qwen3ForCausalLM"]}"#.utf8)
            .write(to: qwenDir.appendingPathComponent("config.json"))
        try Data(#"{"model_type":"minicpm5_moe","architectures":["MiniCPM5MoEForCausalLM"]}"#.utf8)
            .write(to: miniCPMDir.appendingPathComponent("config.json"))
        try Data(#"{"model_type":"qwen3","architectures":["Qwen3VLForConditionalGeneration"]}"#.utf8)
            .write(to: vlDir.appendingPathComponent("config.json"))

        let manager = LocalModelRuntimeManager()
        let autoRuntimes = LocalRuntimeStatus(
            llamaServerPath: nil,
            llamaServerVersion: nil,
            mlxEngineKind: .vllmMLX,
            mlxExecutablePath: vllmBin.path,
            mlxEngineLabel: "vllm-mlx",
            mlxPythonPath: pyBin.path,
            mlxVLMServerPath: vlmBin.path,
            hasMLXVLM: true,
            uvPath: nil,
            brewPath: nil
        )
        let qwenModel = LocalInstalledModel(
            id: "mlx-qwen3",
            displayName: "Qwen3",
            backend: .mlx,
            canonicalPath: qwenDir.path,
            sizeBytes: 1_000_000,
            supportsVision: false,
            supportsTools: true,
            sourceOrigin: "managed"
        )
        let miniCPMModel = LocalInstalledModel(
            id: "mlx-minicpm5",
            displayName: "MiniCPM5",
            backend: .mlx,
            canonicalPath: miniCPMDir.path,
            sizeBytes: 1_000_000,
            supportsVision: false,
            supportsTools: true,
            sourceOrigin: "managed"
        )
        let visionModel = LocalInstalledModel(
            id: "mlx-vl",
            displayName: "VisionVL",
            backend: .mlx,
            canonicalPath: vlDir.path,
            sizeBytes: 1_000_000,
            supportsVision: true,
            supportsTools: true,
            sourceOrigin: "managed"
        )

        var autoCfg = LocalModelConfig()
        autoCfg.preferredMLXEngine = .auto

        let qwenSpec = try manager.buildLaunchSpec(model: qwenModel, runtimes: autoRuntimes, config: autoCfg, port: 18001, contextLength: 8192)
        #expect(qwenSpec.engineLabel == "vllm-mlx")
        #expect(qwenSpec.executable == vllmBin.path)
        #expect(qwenSpec.args.first == "serve")
        #expect(!qwenSpec.args.contains("--model"))
        #expect(qwenSpec.args.contains("--host"))
        #expect(qwenSpec.args.contains("127.0.0.1"))
        #expect(qwenSpec.args.contains("--enable-auto-tool-choice"))
        #expect(qwenSpec.args.contains("--tool-call-parser"))
        #expect(qwenSpec.args.contains("auto"))

        let miniSpecAuto = try manager.buildLaunchSpec(model: miniCPMModel, runtimes: autoRuntimes, config: autoCfg, port: 18002, contextLength: 8192)
        #expect(miniSpecAuto.engineLabel == "mlx-vlm")
        #expect(miniSpecAuto.executable == vlmBin.path)
        #expect(miniSpecAuto.args == ["--host", "127.0.0.1", "--port", "18002", "--model", miniCPMDir.path])
        #expect(miniSpecAuto.healthPaths == ["/health"])
        #expect(miniSpecAuto.environment["APC_ENABLED"] == "1")
        #expect(miniSpecAuto.environment["APC_DISK_MAX_GB"] == "1.5")
        #expect(miniSpecAuto.environment["PREFILL_STEP_SIZE"] == "4096")

        var mlxLMCfg = LocalModelConfig()
        mlxLMCfg.preferredMLXEngine = .mlxLM
        let mlxLMRuntimes = LocalRuntimeStatus(
            llamaServerPath: nil,
            llamaServerVersion: nil,
            mlxEngineKind: .mlxLM,
            mlxExecutablePath: lmBin.path,
            mlxEngineLabel: "mlx-lm",
            mlxPythonPath: pyBin.path,
            mlxVLMServerPath: vlmBin.path,
            hasMLXVLM: true,
            uvPath: nil,
            brewPath: nil
        )
        let miniSpecLM = try manager.buildLaunchSpec(model: miniCPMModel, runtimes: mlxLMRuntimes, config: mlxLMCfg, port: 18003, contextLength: 8192)
        #expect(miniSpecLM.engineLabel == "mlx-vlm")
        #expect(miniSpecLM.executable == vlmBin.path)
        #expect(miniSpecLM.args == ["--host", "127.0.0.1", "--port", "18003", "--model", miniCPMDir.path])
        #expect(miniSpecLM.healthPaths == ["/health"])
        #expect(miniSpecLM.environment["APC_ENABLED"] == "1")
        #expect(miniSpecLM.environment["APC_DISK_MAX_GB"] == "1.5")
        #expect(miniSpecLM.environment["PREFILL_STEP_SIZE"] == "4096")

        let vlSpec = try manager.buildLaunchSpec(model: visionModel, runtimes: autoRuntimes, config: autoCfg, port: 18004, contextLength: 8192)
        #expect(vlSpec.engineLabel == "mlx-vlm")
        #expect(vlSpec.executable == vlmBin.path)
        #expect(vlSpec.args == ["--host", "127.0.0.1", "--port", "18004", "--model", vlDir.path])
        #expect(vlSpec.healthPaths == ["/health"])
    }

    @Test func healthProbeAndErrorTailSummarizer() {
        #expect(LocalModelRuntimeManager.evaluateHealthResponse(statusCode: 503, data: Data(#"{"status":"loading"}"#.utf8)) == .notReady)
        #expect(LocalModelRuntimeManager.evaluateHealthResponse(statusCode: 200, data: Data(#"{"status":"healthy","preload_in_progress":true,"model_ready":false}"#.utf8)) == .notReady)
        #expect(LocalModelRuntimeManager.evaluateHealthResponse(statusCode: 200, data: Data(#"{"status":"healthy","model_ready":false,"preload_failures":{}}"#.utf8)) == .notReady)
        #expect(LocalModelRuntimeManager.evaluateHealthResponse(statusCode: 200, data: Data(#"{"status":"healthy","model_loaded":false}"#.utf8)) == .notReady)
        #expect(LocalModelRuntimeManager.evaluateHealthResponse(statusCode: 200, data: Data(#"{"status":"healthy","preload_failures":{"text_generation":{"error":"Model weights corrupted"}}}"#.utf8)) == .failed("Model weights corrupted"))
        #expect(LocalModelRuntimeManager.evaluateHealthResponse(statusCode: 200, data: Data(#"{"status":"healthy","model_ready":true,"preload_in_progress":false,"preload_failures":{}}"#.utf8)) == .ready)
        #expect(LocalModelRuntimeManager.evaluateHealthResponse(statusCode: 200, data: Data(#"{"status":"ok"}"#.utf8)) == .ready)

        let pyTraceback = """
        INFO:vllm_mlx.models.llm:Loading model
        Traceback (most recent call last):
          File "/venv/lib/python3.13/site-packages/mlx_lm/utils.py", line 225, in _get_classes
            raise ValueError(msg) from e
        ValueError: Model type minicpm5_moe not supported.
        INFO:     Finished server process [1234]
        """
        #expect(LocalModelRuntimeManager.summarizeErrorTail(pyTraceback) == "ValueError: Model type minicpm5_moe not supported.")

        let argparseErr = """
        usage: vllm-mlx [-h] {serve,bench} ...
        vllm-mlx: error: argument command: invalid choice: '/tmp/OpenBMB--MiniCPM5'
        """
        #expect(LocalModelRuntimeManager.summarizeErrorTail(argparseErr) == "vllm-mlx: error: argument command: invalid choice: '/tmp/OpenBMB--MiniCPM5'")
    }

    @Test func profileClassifierHandlesCapabilitiesDensityAndTraits() {
        // 1. Dense text instruct LLM
        let qwen = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: "Qwen2.5-7B-Instruct-4bit",
                repoID: "mlx-community/Qwen2.5-7B-Instruct-4bit",
                architecture: "qwen2",
                pipelineTag: "text-generation",
                hasDenseTextConfig: true,
                hasChatTemplate: true
            )
        )
        #expect(qwen.capabilities == [.text])
        #expect(qwen.density == .dense)
        #expect(qwen.traits.contains(.instruct))
        #expect(!qwen.traits.contains(.base))

        // 2. Vision-Language MoE model (30B-A3B)
        let vlMoE = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: "Qwen3-VL-30B-A3B-Instruct",
                repoID: "mlx-community/Qwen3-VL-30B-A3B-Instruct-4bit",
                architecture: "qwen3_vl_moe",
                pipelineTag: "image-text-to-text",
                hasVisionConfig: true
            )
        )
        #expect(vlMoE.capabilities.contains(.text))
        #expect(vlMoE.capabilities.contains(.vision))
        #expect(vlMoE.density == .moe)
        #expect(vlMoE.activeParameterSize == "A3B")
        #expect(vlMoE.density.badgeText(activeParameterSize: vlMoE.activeParameterSize) == "MoE · A3B")

        // 3. Pure Audio ASR (Whisper) must NOT be labeled text or vision
        let whisper = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: "whisper-large-v3-turbo",
                repoID: "mlx-community/whisper-large-v3-turbo",
                architecture: "whisper",
                pipelineTag: "automatic-speech-recognition",
                hasAudioConfig: true
            )
        )
        #expect(whisper.capabilities == [.audio])
        #expect(!whisper.capabilities.contains(.vision))
        #expect(!whisper.capabilities.contains(.text))

        // 4. Omni multimodal model gets text + vision + audio
        let omni = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: "Qwen2.5-Omni-7B",
                repoID: "Qwen/Qwen2.5-Omni-7B",
                architecture: "qwen2_5_omni",
                pipelineTag: "any-to-any",
                hasVisionConfig: true,
                hasAudioConfig: true
            )
        )
        #expect(omni.capabilities.contains(.text))
        #expect(omni.capabilities.contains(.vision))
        #expect(omni.capabilities.contains(.audio))

        // 5. DeepSeek-R1-Distill is Dense + Reasoning + Distill (NOT MoE)
        let distill = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: "DeepSeek-R1-Distill-Qwen-7B",
                repoID: "mlx-community/DeepSeek-R1-Distill-Qwen-7B-4bit",
                architecture: "qwen2",
                pipelineTag: "text-generation"
            )
        )
        #expect(distill.density == .dense)
        #expect(distill.capabilities.contains(.reasoning))
        #expect(distill.traits.contains(.distill))

        // 6. Code, Embedding, Image Generation, and Base vs Uncensored
        let coder = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: "Qwen2.5-Coder-14B-Instruct",
                repoID: "mlx-community/Qwen2.5-Coder-14B-Instruct-4bit",
                architecture: "qwen2"
            )
        )
        #expect(coder.capabilities.contains(.code))
        #expect(coder.capabilities.contains(.text))

        let embed = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: "bge-m3",
                repoID: "BAAI/bge-m3",
                pipelineTag: "feature-extraction",
                hasPoolingOrEmbeddingFiles: true
            )
        )
        #expect(embed.capabilities == [.embedding])

        let flux = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: "FLUX.1-dev",
                repoID: "black-forest-labs/FLUX.1-dev",
                pipelineTag: "text-to-image"
            )
        )
        #expect(flux.capabilities == [.imageGeneration])
        #expect(flux.density == .unknown)

        let baseModel = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: "Llama-3.1-8B-Base",
                repoID: "meta-llama/Llama-3.1-8B-Base",
                finetuneHint: "base"
            )
        )
        #expect(baseModel.traits.contains(.base))
        #expect(!baseModel.traits.contains(.instruct))

        // 7. Mixtral 8x7B MoE
        let mixtral = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: "Mixtral-8x7B-Instruct-v0.1",
                repoID: "mistralai/Mixtral-8x7B-Instruct-v0.1"
            )
        )
        #expect(mixtral.density == .moe)

        // 8. Local GGUF without mmproj does NOT infer vision from name
        let ggufNoMM = LocalModelProfileClassifier.classify(
            LocalModelClassificationSignals(
                name: "Qwen2.5-VL-7B-Instruct-Q4_K_M",
                architecture: "qwen2vl",
                hasMMProj: false,
                isLocalGGUFWithoutMMProj: true
            )
        )
        #expect(!ggufNoMM.capabilities.contains(.vision))
        #expect(ggufNoMM.capabilities.contains(.text))
    }

    @Test func scannerDetectsMoEWhisperPreprocessorJinjaAndGGUFExperts() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PrismKit-ProfileScan-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        // MLX MoE model with chat_template.jinja containing thinking & tools
        let moeDir = root.appendingPathComponent("mlx/Demo-MoE-30B-A3B", isDirectory: true)
        try fm.createDirectory(at: moeDir, withIntermediateDirectories: true)
        try Data(#"{"model_type":"qwen3_moe","num_local_experts":128,"num_experts_per_tok":8,"max_position_embeddings":65536,"quantization":{"bits":4}}"#.utf8)
            .write(to: moeDir.appendingPathComponent("config.json"))
        try Data(#"{% if tools %}<tool_call>{% endif %}<think>"#.utf8)
            .write(to: moeDir.appendingPathComponent("chat_template.jinja"))
        try Data([0x01]).write(to: moeDir.appendingPathComponent("model.safetensors"))

        // Whisper MLX folder with audio preprocessor_config.json (must NOT be labeled vision)
        let whisperDir = root.appendingPathComponent("mlx/whisper-large-v3-turbo", isDirectory: true)
        try fm.createDirectory(at: whisperDir, withIntermediateDirectories: true)
        try Data(#"{"model_type":"whisper","num_mel_bins":128}"#.utf8)
            .write(to: whisperDir.appendingPathComponent("config.json"))
        try Data(#"{"feature_extractor_type":"WhisperFeatureExtractor","sampling_rate":16000,"n_mels":128}"#.utf8)
            .write(to: whisperDir.appendingPathComponent("preprocessor_config.json"))
        try Data([0x02]).write(to: whisperDir.appendingPathComponent("model.safetensors"))

        // GGUF with expert_count / expert_used_count / general.finetune
        let ggufDir = root.appendingPathComponent("gguf/moe-gguf", isDirectory: true)
        try fm.createDirectory(at: ggufDir, withIntermediateDirectories: true)
        let ggufData = makeSyntheticGGUFv3Header(
            arch: "qwen3moe",
            name: "Demo MoE",
            sizeLabel: "30B",
            contextLength: 32768,
            hasTools: true,
            finetune: "Instruct",
            expertCount: 64,
            activeExpertCount: 8,
            hasThinking: true
        )
        try ggufData.write(to: ggufDir.appendingPathComponent("Demo-MoE-30B-Q4_K_M.gguf"))

        var cfg = LocalModelConfig()
        cfg.modelsDirectory = root.path
        cfg.scanExternalCaches = false
        let scanner = LocalModelScanner(registryURL: root.appendingPathComponent("registry.json"))
        let res = scanner.scan(config: cfg)

        let moeMLX = try #require(res.installedModels.first { $0.displayName == "Demo-MoE-30B-A3B" })
        #expect(moeMLX.architectureDensity == .moe)
        #expect(moeMLX.expertCount == 128)
        #expect(moeMLX.activeExpertCount == 8)
        #expect(moeMLX.capabilities.contains(.tools))
        #expect(moeMLX.capabilities.contains(.reasoning))
        #expect(moeMLX.traits.contains(.instruct))

        let whisperMLX = try #require(res.installedModels.first { $0.displayName == "whisper-large-v3-turbo" })
        #expect(whisperMLX.capabilities == [.audio])
        #expect(!whisperMLX.supportsVision)

        let moeGGUF = try #require(res.installedModels.first { $0.backend == .llamaCpp })
        #expect(moeGGUF.architectureDensity == .moe)
        #expect(moeGGUF.expertCount == 64)
        #expect(moeGGUF.activeExpertCount == 8)
        #expect(moeGGUF.capabilities.contains(.reasoning))
        #expect(moeGGUF.traits.contains(.instruct))
    }

    @Test func quantizationGuideRecommendsBalancedFittingVariant() {
        #expect(LocalQuantizationGuide.info(for: "Q4_K_M")?.isRecommendedBalance == true)
        #expect(LocalQuantizationGuide.info(for: "4-bit")?.isRecommendedBalance == true)
        #expect(LocalQuantizationGuide.info(for: "Q8_0")?.isRecommendedBalance == false)
        #expect(LocalQuantizationGuide.formatContextLength(32768) == "32K")
        #expect(LocalQuantizationGuide.formatContextLength(131072) == "128K")

        let q2 = LocalRemoteVariant(
            id: "q2", repoID: "org/m", backend: .llamaCpp, label: "Q2_K", quantization: "Q2_K",
            sizeBytes: 1_000_000_000, shardCount: 1, includesMMProj: false, files: []
        )
        let q4 = LocalRemoteVariant(
            id: "q4", repoID: "org/m", backend: .llamaCpp, label: "Q4_K_M", quantization: "Q4_K_M",
            sizeBytes: 2_000_000_000, shardCount: 1, includesMMProj: false, files: []
        )
        let q8 = LocalRemoteVariant(
            id: "q8", repoID: "org/m", backend: .llamaCpp, label: "Q8_0", quantization: "Q8_0",
            sizeBytes: 4_000_000_000, shardCount: 1, includesMMProj: false, files: []
        )
        #expect(LocalQuantizationGuide.recommendedVariantID(in: [q2, q4, q8]) == "q4")
        #expect(LocalQuantizationGuide.recommendedVariantID(in: [q2, q8]) == "q8")

        let huge = LocalRemoteVariant(
            id: "huge", repoID: "org/m", backend: .llamaCpp, label: "Q4_K_M", quantization: "Q4_K_M",
            sizeBytes: Int64(ProcessInfo.processInfo.physicalMemory) * 2, shardCount: 1, includesMMProj: false, files: []
        )
        #expect(LocalQuantizationGuide.recommendedVariantID(in: [huge]) == nil)
    }

    // MARK: - Helpers

    private func makeSyntheticGGUFv3Header(
        arch: String,
        name: String,
        sizeLabel: String,
        contextLength: UInt32,
        hasTools: Bool,
        finetune: String? = nil,
        expertCount: UInt32? = nil,
        activeExpertCount: UInt32? = nil,
        hasThinking: Bool = false
    ) -> Data {
        var d = Data()
        func appendU32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { d.append(contentsOf: $0) } }
        func appendU64(_ v: UInt64) { var le = v.littleEndian; withUnsafeBytes(of: &le) { d.append(contentsOf: $0) } }
        func appendStr(_ s: String) {
            let utf8 = Data(s.utf8)
            appendU64(UInt64(utf8.count))
            d.append(utf8)
        }
        var kvCount: UInt64 = 4
        if hasTools || hasThinking { kvCount += 1 }
        if finetune != nil { kvCount += 1 }
        if expertCount != nil { kvCount += 1 }
        if activeExpertCount != nil { kvCount += 1 }

        d.append(contentsOf: [0x47, 0x47, 0x55, 0x46]) // "GGUF"
        appendU32(3) // version 3
        appendU64(0) // tensor count
        appendU64(kvCount)
        appendStr("general.architecture"); appendU32(8); appendStr(arch)
        appendStr("general.name"); appendU32(8); appendStr(name)
        appendStr("general.size_label"); appendU32(8); appendStr(sizeLabel)
        appendStr("\(arch).context_length"); appendU32(4); appendU32(contextLength)
        if let finetune {
            appendStr("general.finetune"); appendU32(8); appendStr(finetune)
        }
        if let expertCount {
            appendStr("\(arch).expert_count"); appendU32(4); appendU32(expertCount)
        }
        if let activeExpertCount {
            appendStr("\(arch).expert_used_count"); appendU32(4); appendU32(activeExpertCount)
        }
        if hasTools || hasThinking {
            let tpl = (hasTools ? "{{ tools }} <tool_call> " : "") + (hasThinking ? "<think></think>" : "")
            appendStr("tokenizer.chat_template"); appendU32(8); appendStr(tpl)
        }
        return d
    }
}

private final class MockGatewayDelegate: LocalGatewayDelegate, @unchecked Sendable {
    var snapshot = LocalGatewaySnapshot(
        config: LocalModelConfig(),
        installedModels: [],
        runningWorkers: [],
        runtimes: LocalRuntimeStatus()
    )

    func gatewaySnapshot() -> LocalGatewaySnapshot { snapshot }

    func gatewayAcquireWorker(for model: LocalInstalledModel) async throws -> LocalWorkerLease {
        throw LocalModelRuntimeError.runtimeMissing(model.backend)
    }

    func gatewayReleaseLease(modelID: String, tokensPerSec: Double?) {}
    func gatewayUnloadAll() -> (count: Int, freedBytes: Int64) { (0, 0) }
    func gatewayUpdateBinding(role: String, modelID: String) async throws {}
    func gatewaySyncAlma() async throws {}
}
