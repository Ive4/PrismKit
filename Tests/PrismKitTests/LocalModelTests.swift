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
        let legacyJSON = Data(#"{"enabled":true,"gatewayPort":99999}"#.utf8)
        let decoded = try JSONDecoder().decode(LocalModelConfig.self, from: legacyJSON)
        #expect(decoded.enabled == true)
        #expect(decoded.gatewayPort == 65535)
        #expect(decoded.activeToolModelID.isEmpty)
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
        #expect(mlxModel.displayName == "org/Demo-VL-4bit")
        #expect(mlxModel.supportsVision == true)
        #expect(mlxModel.supportsTools == true)
        #expect(mlxModel.quantization == "4-bit")
        #expect(mlxModel.contextLength == 32768)

        let ggufModel = try #require(res.installedModels.first { $0.backend == .llamaCpp })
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
        var payload: [String: Any] = ["model": "local-tool", "messages": [["role": "user", "content": "hi"]]]
        payload = LocalModelGatewayServer.injectDisableThinking(into: payload)
        let kwargs = payload["chat_template_kwargs"] as? [String: Any]
        #expect((kwargs?["enable_thinking"] as? Bool) == false)

        let rawResp = Data(#"{"choices":[{"message":{"role":"assistant","content":"<think>reasoning here</think>\n{\"title\":\"Test\"}"}}]}"#.utf8)
        let strippedData = LocalModelGatewayServer.stripLeadingThinkBlocks(inOpenAIResponseData: rawResp)
        let parsed = try JSONSerialization.jsonObject(with: strippedData) as? [String: Any]
        let choices = parsed?["choices"] as? [[String: Any]]
        let msg = choices?.first?["message"] as? [String: Any]
        #expect((msg?["content"] as? String) == #"{"title":"Test"}"#)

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
        cfg.activeToolModelID = "mlx:demo-4bit"
        let demoModel = LocalInstalledModel(
            id: "mlx:demo-4bit",
            displayName: "Demo 4bit",
            backend: .mlx,
            canonicalPath: "/tmp/demo",
            sizeBytes: 2_000_000_000,
            supportsVision: false,
            supportsTools: true,
            sourceOrigin: "managed"
        )
        let (ids, avail) = LocalModelAlmaIntegrator.buildProviderModelsPayload(config: cfg, installedModels: [demoModel])
        #expect(ids.contains("local-tool"))
        #expect(ids.contains("mlx:demo-4bit"))
        #expect(avail.contains { ($0["id"] as? String) == "local-tool" })

        let existing: [String: Any] = [
            "general": ["language": "zh"],
            "chat": ["defaultModel": "antigravity-acp:gemini"],
            "toolModel": NSNull(),
        ]
        let updated = LocalModelAlmaIntegrator.applyingBinding(role: "tool", providerID: "prism-local-1", to: existing)
        #expect((updated["general"] as? [String: Any])?["language"] as? String == "zh")
        #expect((updated["chat"] as? [String: Any])?["defaultModel"] as? String == "antigravity-acp:gemini")
        let tm = updated["toolModel"] as? [String: Any]
        #expect((tm?["model"] as? String) == "prism-local-1:local-tool")
        #expect((tm?["thinking"] as? String) == "off")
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

    // MARK: - Helpers

    private func makeSyntheticGGUFv3Header(arch: String, name: String, sizeLabel: String, contextLength: UInt32, hasTools: Bool) -> Data {
        var d = Data()
        func appendU32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { d.append(contentsOf: $0) } }
        func appendU64(_ v: UInt64) { var le = v.littleEndian; withUnsafeBytes(of: &le) { d.append(contentsOf: $0) } }
        func appendStr(_ s: String) {
            let utf8 = Data(s.utf8)
            appendU64(UInt64(utf8.count))
            d.append(utf8)
        }
        d.append(contentsOf: [0x47, 0x47, 0x55, 0x46]) // "GGUF"
        appendU32(3) // version 3
        appendU64(0) // tensor count
        appendU64(hasTools ? 5 : 4) // kv count
        appendStr("general.architecture"); appendU32(8); appendStr(arch)
        appendStr("general.name"); appendU32(8); appendStr(name)
        appendStr("general.size_label"); appendU32(8); appendStr(sizeLabel)
        appendStr("\(arch).context_length"); appendU32(4); appendU32(contextLength)
        if hasTools {
            appendStr("tokenizer.chat_template"); appendU32(8); appendStr("{{ tools }} <tool_call>")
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
}
