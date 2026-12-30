// SPDX-License-Identifier: MIT

import Foundation

struct ACPCommandSpec: Equatable, Sendable {
    let executable: String
    let arguments: [String]
    let displayCommand: String
}

struct ACPHandshakeInfo: Equatable, Sendable {
    let protocolVersion: Int
    let agentName: String
    let agentVersion: String
}

final class AIMemoryACPClient: @unchecked Sendable {
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var process: Process?
    private var stdinWriter: FileHandle?
    private var cancelled = false
    private var closedEOF = false
    private var activeSessionID: String?
    private var nextRequestID = 1
    private var pendingResponses: [Int: DispatchSemaphore] = [:]
    private var responsePayloads: [Int: [String: Any]] = [:]

    private static let errorDomain = "PrismKit.ACP"

    static func resolveCommand(config: AIMemoryConfig, vaultURL: URL) -> Result<ACPCommandSpec, NSError> {
        switch config.agentRunnerPreset {
        case .agy:
            guard let bin = AIMemoryAgentRunner.resolveBinary("agy") else {
                return .failure(makeError(code: 127, message: L("未找到 `agy` 可执行文件，请确认已安装 Antigravity CLI。")))
            }
            let args = ["acp", "--add-dir", vaultURL.path]
            return .success(ACPCommandSpec(
                executable: bin,
                arguments: args,
                displayCommand: "agy acp --add-dir \(vaultURL.path)"
            ))

        case .claude:
            let candidates = ["claude-code-acp", "claude-agent-acp"]
            for candidate in candidates {
                if let bin = AIMemoryAgentRunner.resolveBinary(candidate) {
                    return .success(ACPCommandSpec(
                        executable: bin,
                        arguments: [],
                        displayCommand: candidate
                    ))
                }
            }
            return .failure(makeError(
                code: 127,
                message: L("未找到 `claude-code-acp`（@agentclientprotocol/claude-agent-acp）。请先安装适配器，或切换为「自定义命令」填入 ACP 启动命令。")
            ))

        case .codex:
            guard let bin = AIMemoryAgentRunner.resolveBinary("codex-acp") else {
                return .failure(makeError(
                    code: 127,
                    message: L("未找到 `codex-acp`（@agentclientprotocol/codex-acp）。请先安装适配器，或切换为「自定义命令」填入 ACP 启动命令。")
                ))
            }
            return .success(ACPCommandSpec(
                executable: bin,
                arguments: [],
                displayCommand: "codex-acp"
            ))

        case .custom:
            let raw = config.customACPCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else {
                return .failure(makeError(
                    code: 2,
                    message: L("自定义 ACP 命令为空。请在设置中填写命令（如 `opencode acp` 或 `gemini --experimental-acp`）。")
                ))
            }
            let modelValue = config.agentModel
            let effortValue = config.thinkingCLIValue(for: .custom) ?? ""
            var parts: [String] = []
            for token in AIMemoryAgentRunner.splitShellArguments(raw) {
                let isBareModel = token == "{model}"
                let isBareThinking = token == "{thinking_level}"
                let expanded = token
                    .replacingOccurrences(of: "{vault_path}", with: vaultURL.path)
                    .replacingOccurrences(of: "{model}", with: modelValue)
                    .replacingOccurrences(of: "{thinking_level}", with: effortValue)
                if (isBareModel || isBareThinking) && expanded.isEmpty {
                    continue
                }
                parts.append(expanded)
            }
            guard let first = parts.first, !first.isEmpty else {
                return .failure(makeError(code: 2, message: L("自定义 ACP 命令解析失败。")))
            }
            guard let bin = AIMemoryAgentRunner.resolveBinary(first) else {
                return .failure(makeError(code: 127, message: L("未找到 ACP 可执行文件 `%@`。", first)))
            }
            let args = Array(parts.dropFirst())
            return .success(ACPCommandSpec(
                executable: bin,
                arguments: args,
                displayCommand: raw
            ))
        }
    }

    static func testConnection(
        config: AIMemoryConfig,
        vaultURL: URL,
        timeoutSec: TimeInterval = 8
    ) -> Result<ACPHandshakeInfo, NSError> {
        let spec: ACPCommandSpec
        switch resolveCommand(config: config, vaultURL: vaultURL) {
        case .success(let resolved):
            spec = resolved
        case .failure(let err):
            return .failure(err)
        }

        let client = AIMemoryACPClient()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: spec.executable)
        proc.arguments = spec.arguments
        if FileManager.default.fileExists(atPath: vaultURL.path) {
            proc.currentDirectoryURL = vaultURL
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = AIMemoryAgentRunner.searchPATH
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let stderrBuffer = Locked<String>("")
        let stderrHandle = stderrPipe.fileHandleForReading
        stderrHandle.readabilityHandler = { fh in
            let data = fh.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            stderrBuffer.update { buf in
                buf += text
                if buf.count > 4_000 {
                    buf = String(buf.suffix(4_000))
                }
            }
        }

        do {
            try proc.run()
        } catch {
            stderrHandle.readabilityHandler = nil
            return .failure(makeError(code: 1, message: L("启动 ACP 进程失败：%@", error.localizedDescription)))
        }

        client.attach(process: proc, stdinWriter: stdinPipe.fileHandleForWriting)
        client.startStdoutReader(handle: stdoutPipe.fileHandleForReading, vaultURL: vaultURL) { _ in }

        defer {
            stderrHandle.readabilityHandler = nil
            client.shutdown(process: proc)
        }

        let initParams: [String: Any] = [
            "protocolVersion": 1,
            "clientCapabilities": [
                "fs": [
                    "readTextFile": true,
                    "writeTextFile": true,
                ],
                "terminal": false,
            ],
            "clientInfo": [
                "name": "PrismKit",
                "version": AppVersion.current,
            ],
        ]

        guard let response = client.sendRequest(method: "initialize", params: initParams, timeout: timeoutSec) else {
            let errText = stderrBuffer.get().trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = errText.isEmpty ? L("等待 initialize 响应超时或进程提前退出。") : errText
            return .failure(makeError(code: 1, message: L("ACP 握手失败：%@", detail)))
        }

        if let rpcErr = response["error"] as? [String: Any] {
            let msg = (rpcErr["message"] as? String) ?? "unknown error"
            return .failure(makeError(code: 1, message: L("ACP initialize 返回错误：%@", msg)))
        }

        guard let result = response["result"] as? [String: Any] else {
            return .failure(makeError(code: 1, message: L("ACP initialize 响应缺少 result 字段。")))
        }

        let protocolVersion = (result["protocolVersion"] as? Int) ?? 1
        let agentInfo = result["agentInfo"] as? [String: Any]
        let agentName = (agentInfo?["name"] as? String) ?? "ACP Agent"
        let agentVersion = (agentInfo?["version"] as? String) ?? ""
        return .success(ACPHandshakeInfo(
            protocolVersion: protocolVersion,
            agentName: agentName,
            agentVersion: agentVersion
        ))
    }

    static func discoverCapabilities(
        config: AIMemoryConfig,
        vaultURL: URL,
        selectedModel: String = "",
        timeoutSec: TimeInterval = 8
    ) -> Result<AIMemoryRunnerCatalog, NSError> {
        let spec: ACPCommandSpec
        switch resolveCommand(config: config, vaultURL: vaultURL) {
        case .success(let resolved):
            spec = resolved
        case .failure(let err):
            return .failure(err)
        }

        let client = AIMemoryACPClient()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: spec.executable)
        proc.arguments = spec.arguments
        if FileManager.default.fileExists(atPath: vaultURL.path) {
            proc.currentDirectoryURL = vaultURL
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = AIMemoryAgentRunner.searchPATH
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let stderrBuffer = Locked<String>("")
        let stderrHandle = stderrPipe.fileHandleForReading
        stderrHandle.readabilityHandler = { fh in
            let data = fh.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            stderrBuffer.update { buf in
                buf += text
                if buf.count > 4_000 {
                    buf = String(buf.suffix(4_000))
                }
            }
        }

        do {
            try proc.run()
        } catch {
            stderrHandle.readabilityHandler = nil
            return .failure(makeError(code: 1, message: L("启动 ACP 进程失败：%@", error.localizedDescription)))
        }

        client.attach(process: proc, stdinWriter: stdinPipe.fileHandleForWriting)
        client.startStdoutReader(handle: stdoutPipe.fileHandleForReading, vaultURL: vaultURL) { _ in }

        defer {
            stderrHandle.readabilityHandler = nil
            client.shutdown(process: proc)
        }

        let initParams: [String: Any] = [
            "protocolVersion": 1,
            "clientCapabilities": [
                "fs": [
                    "readTextFile": true,
                    "writeTextFile": true,
                ],
                "terminal": false,
            ],
            "clientInfo": [
                "name": "PrismKit",
                "version": AppVersion.current,
            ],
        ]

        guard let initResp = client.sendRequest(method: "initialize", params: initParams, timeout: timeoutSec) else {
            let errText = stderrBuffer.get().trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = errText.isEmpty ? L("等待 initialize 响应超时或进程提前退出。") : errText
            return .failure(makeError(code: 1, message: L("ACP 握手失败：%@", detail)))
        }
        if let rpcErr = initResp["error"] as? [String: Any] {
            let msg = (rpcErr["message"] as? String) ?? "unknown error"
            return .failure(makeError(code: 1, message: L("ACP initialize 返回错误：%@", msg)))
        }
        let initResult = initResp["result"] as? [String: Any]
        let agentInfo = initResult?["agentInfo"] as? [String: Any]
        let agentName = (agentInfo?["name"] as? String) ?? "ACP Agent"

        let sessionCwd = FileManager.default.fileExists(atPath: vaultURL.path)
            ? vaultURL.path
            : FileManager.default.homeDirectoryForCurrentUser.path
        let newSessionParams: [String: Any] = [
            "cwd": sessionCwd,
            "mcpServers": [[String: Any]](),
        ]
        guard let sessionResp = client.sendRequest(method: "session/new", params: newSessionParams, timeout: timeoutSec) else {
            let errText = stderrBuffer.get().trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = errText.isEmpty ? L("ACP session/new 响应超时。") : errText
            return .failure(makeError(code: 1, message: detail))
        }
        if let rpcErr = sessionResp["error"] as? [String: Any] {
            let msg = (rpcErr["message"] as? String) ?? "unknown error"
            return .failure(makeError(code: 1, message: L("ACP session/new 返回错误：%@", msg)))
        }
        let sessionResult = sessionResp["result"] as? [String: Any]
        let sessionID = (sessionResult?["sessionId"] as? String)
            ?? (sessionResult?["session_id"] as? String)
            ?? ""

        var configOptions = (sessionResult?["configOptions"] as? [[String: Any]])
            ?? (sessionResult?["config_options"] as? [[String: Any]])

        // Refresh configOptions for the selected model if it differs from currentValue.
        let trimmedSelected = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sessionID.isEmpty,
           !trimmedSelected.isEmpty,
           let modelOpt = findConfigOption(in: configOptions ?? [], category: "model", idCandidates: ["model"]) {
            let matchedValue = matchOptionValue(desired: trimmedSelected, candidates: modelOpt.values)
            if let currentOpt = (configOptions ?? []).first(where: { ($0["id"] as? String) == modelOpt.id }),
               let currentValue = currentOpt["currentValue"] as? String,
               currentValue.caseInsensitiveCompare(matchedValue) != .orderedSame {
                if let setResp = client.sendRequest(
                    method: "session/set_config_option",
                    params: [
                        "sessionId": sessionID,
                        "configId": modelOpt.id,
                        "value": matchedValue,
                    ],
                    timeout: timeoutSec
                ),
                   setResp["error"] == nil,
                   let setResult = setResp["result"] as? [String: Any],
                   let updated = (setResult["configOptions"] as? [[String: Any]])
                    ?? (setResult["config_options"] as? [[String: Any]]) {
                    configOptions = updated
                }
            }
        }

        let thinkingIDCandidates = ["thought_level", "reasoning_effort", "effort", "thinking", "thinking_level", "reasoning"]
        let thinkingOptions: [AIMemoryThinkingOption]
        if let thinkingOpt = findConfigOption(
            in: configOptions ?? [],
            category: "thought_level",
            idCandidates: thinkingIDCandidates
        ) {
            thinkingOptions = thinkingOpt.values.map {
                AIMemoryThinkingOption(
                    id: $0.value,
                    title: $0.name.isEmpty ? AIMemoryThinkingOption.displayTitle(for: $0.value) : $0.name,
                    description: ""
                )
            }
        } else {
            thinkingOptions = []
        }

        let discoveredModels: [AIMemoryDiscoveredModel]
        if let modelOpt = findConfigOption(in: configOptions ?? [], category: "model", idCandidates: ["model"]),
           !modelOpt.values.isEmpty {
            discoveredModels = modelOpt.values.map {
                AIMemoryDiscoveredModel(
                    id: $0.value,
                    title: $0.name.isEmpty ? $0.value : $0.name,
                    description: "",
                    defaultThinkingLevel: "",
                    supportedThinkingLevels: []
                )
            }
        } else if let modelsInfo = sessionResult?["models"] as? [String: Any] {
            let availableRaw = (modelsInfo["availableModels"] as? [[String: Any]])
                ?? (modelsInfo["available_models"] as? [[String: Any]])
                ?? []
            discoveredModels = availableRaw.compactMap { entry in
                guard let id = (entry["modelId"] as? String) ?? (entry["model_id"] as? String),
                      !id.isEmpty else { return nil }
                let name = ((entry["name"] as? String) ?? id).trimmingCharacters(in: .whitespacesAndNewlines)
                return AIMemoryDiscoveredModel(
                    id: id,
                    title: name.isEmpty ? id : name,
                    description: "",
                    defaultThinkingLevel: "",
                    supportedThinkingLevels: []
                )
            }
        } else {
            discoveredModels = []
        }

        return .success(AIMemoryRunnerCatalog(
            cacheKey: config.catalogCacheKey,
            models: discoveredModels,
            defaultThinkingLevels: thinkingOptions,
            sourceLabel: "ACP (\(agentName))",
            errorMessage: nil,
            fetchedAt: Date()
        ))
    }

    func cancel() {
        let (sid, proc, writer): (String?, Process?, FileHandle?) = lock.withLock {
            cancelled = true
            return (activeSessionID, process, stdinWriter)
        }

        if let sid, !sid.isEmpty {
            writeJSON([
                "jsonrpc": "2.0",
                "method": "session/cancel",
                "params": ["sessionId": sid],
            ])
        }

        try? writer?.close()
        if let proc, proc.isRunning {
            proc.terminate()
        }
        signalAllPending()
    }

    func run(
        spec: ACPCommandSpec,
        modeName: String,
        promptURL: URL,
        vaultURL: URL,
        prompt: String,
        model: String = "",
        thinkingLevel: String = "",
        preset: AIMemoryRunnerPreset = .custom,
        extraEnv: [String: String] = [:],
        onOutput: @escaping @Sendable (String) -> Void
    ) -> Int32 {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEffort = preset.normalizedThinkingToken(thinkingLevel)
        let desiredEffort: String? = normalizedEffort.isEmpty ? nil : normalizedEffort

        lock.withLock {
            cancelled = false
            closedEOF = false
            activeSessionID = nil
            pendingResponses.removeAll()
            responsePayloads.removeAll()
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: spec.executable)
        proc.arguments = spec.arguments
        proc.currentDirectoryURL = vaultURL

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = AIMemoryAgentRunner.searchPATH
        env["PRISM_MEMORY_PROMPT_FILE"] = promptURL.path
        env["PRISM_MEMORY_VAULT"] = vaultURL.path
        env["PRISM_MEMORY_MODE"] = modeName
        env["PRISM_MEMORY_MODEL"] = trimmedModel
        env["PRISM_MEMORY_THINKING_LEVEL"] = desiredEffort ?? ""
        for (key, value) in extraEnv {
            env[key] = value
        }
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        onOutput("[$] Starting ACP: \(spec.displayCommand) (\(modeName)) -> prompt: \(promptURL.path)\n\n")

        do {
            try proc.run()
        } catch {
            onOutput("[ACP] Failed to launch process: \(error.localizedDescription)\n")
            return 1
        }

        attach(process: proc, stdinWriter: stdinPipe.fileHandleForWriting)

        let stderrHandle = stderrPipe.fileHandleForReading
        let stderrQueue = DispatchQueue(label: "prismkit.acp.stderr", qos: .utility)
        let stderrDone = DispatchSemaphore(value: 0)
        stderrQueue.async {
            var buffer = Data()
            while true {
                let chunk = stderrHandle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer[..<nl]
                    buffer.removeSubrange(...nl)
                    let line = String(data: lineData, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !line.isEmpty {
                        onOutput("[acp:stderr] \(line)\n")
                    }
                }
            }
            if !buffer.isEmpty {
                let tail = String(data: buffer, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !tail.isEmpty {
                    onOutput("[acp:stderr] \(tail)\n")
                }
            }
            stderrDone.signal()
        }

        startStdoutReader(handle: stdoutPipe.fileHandleForReading, vaultURL: vaultURL, onOutput: onOutput)

        defer {
            shutdown(process: proc)
            _ = stderrDone.wait(timeout: .now() + 1.0)
            lock.withLock {
                process = nil
                stdinWriter = nil
                activeSessionID = nil
            }
        }

        // 1. Initialize handshake
        let initParams: [String: Any] = [
            "protocolVersion": 1,
            "clientCapabilities": [
                "fs": [
                    "readTextFile": true,
                    "writeTextFile": true,
                ],
                "terminal": false,
            ],
            "clientInfo": [
                "name": "PrismKit",
                "version": AppVersion.current,
            ],
        ]

        guard let initResp = sendRequest(method: "initialize", params: initParams, timeout: 20) else {
            if isCancelled() {
                onOutput("\n[ACP] Cancelled during initialize.\n")
                return 130
            }
            onOutput("[ACP] Error: timed out or disconnected during initialize.\n")
            return 1
        }
        if let err = initResp["error"] as? [String: Any] {
            let msg = (err["message"] as? String) ?? "unknown error"
            onOutput("[ACP] initialize error: \(msg)\n")
            return 1
        }
        let initResult = initResp["result"] as? [String: Any]
        let agentInfo = initResult?["agentInfo"] as? [String: Any]
        let agentName = (agentInfo?["name"] as? String) ?? "ACP Agent"
        let agentVersion = (agentInfo?["version"] as? String) ?? ""
        if agentVersion.isEmpty {
            onOutput("[ACP] Connected to \(agentName)\n")
        } else {
            onOutput("[ACP] Connected to \(agentName) v\(agentVersion)\n")
        }

        // 2. Create session
        let newSessionParams: [String: Any] = [
            "cwd": vaultURL.path,
            "mcpServers": [[String: Any]](),
        ]
        guard let sessionResp = sendRequest(method: "session/new", params: newSessionParams, timeout: 30) else {
            if isCancelled() {
                onOutput("\n[ACP] Cancelled during session/new.\n")
                return 130
            }
            onOutput("[ACP] Error: timed out or disconnected during session/new.\n")
            return 1
        }
        if let err = sessionResp["error"] as? [String: Any] {
            let msg = (err["message"] as? String) ?? "unknown error"
            onOutput("[ACP] session/new error: \(msg)\n")
            return 1
        }
        let sessionResult = sessionResp["result"] as? [String: Any]
        let sessionID = (sessionResult?["sessionId"] as? String)
            ?? (sessionResult?["session_id"] as? String)
            ?? ""
        guard !sessionID.isEmpty else {
            onOutput("[ACP] Error: session/new response missing sessionId.\n")
            return 1
        }
        lock.withLock { activeSessionID = sessionID }
        onOutput("[ACP] Session created: \(sessionID)\n\n")

        // 2b. Apply model & thinking level options when configured
        if !trimmedModel.isEmpty || desiredEffort != nil {
            let shouldContinue = applySessionOptions(
                sessionID: sessionID,
                sessionResult: sessionResult,
                desiredModel: trimmedModel,
                desiredEffort: desiredEffort,
                onOutput: onOutput
            )
            if !shouldContinue {
                onOutput("\n[ACP] Cancelled while configuring session options.\n")
                return 130
            }
        }

        // 3. Send prompt turn
        let promptParams: [String: Any] = [
            "sessionId": sessionID,
            "prompt": [
                [
                    "type": "text",
                    "text": prompt,
                ]
            ],
        ]

        guard let promptResp = sendRequest(method: "session/prompt", params: promptParams, timeout: nil) else {
            if isCancelled() {
                onOutput("\n[ACP] Cancelled by user.\n")
                return 130
            }
            onOutput("\n[ACP] Error: agent disconnected before completing session/prompt.\n")
            return 1
        }

        if isCancelled() {
            onOutput("\n[ACP] Cancelled by user.\n")
            return 130
        }

        if let err = promptResp["error"] as? [String: Any] {
            let msg = (err["message"] as? String) ?? "unknown error"
            onOutput("\n[ACP] session/prompt error: \(msg)\n")
            return 1
        }

        let promptResult = promptResp["result"] as? [String: Any]
        let stopReason = (promptResult?["stopReason"] as? String)
            ?? (promptResult?["stop_reason"] as? String)
            ?? "end_turn"
        let normalizedStop = stopReason.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedStop == "cancelled" {
            onOutput("\n\n[ACP] Cancelled (stopReason: \(stopReason))\n")
            return 130
        }
        if normalizedStop == "refusal" || normalizedStop.contains("error") {
            onOutput("\n\n[ACP] Failed (stopReason: \(stopReason))\n")
            return 1
        }
        onOutput("\n\n[ACP] Completed (stopReason: \(stopReason))\n")
        return 0
    }

    private static let effortAliases: [String: [String]] = [
        "none": ["off", "disabled", "0"],
        "max": ["xhigh", "highest"],
        "xhigh": ["extra_high", "max"],
    ]

    private func applySessionOptions(
        sessionID: String,
        sessionResult: [String: Any]?,
        desiredModel: String,
        desiredEffort: String?,
        onOutput: @escaping @Sendable (String) -> Void
    ) -> Bool {
        var configOptions = (sessionResult?["configOptions"] as? [[String: Any]])
            ?? (sessionResult?["config_options"] as? [[String: Any]])
        let modelsInfo = sessionResult?["models"] as? [String: Any]

        // Apply model first (changing model may update available thought_level options).
        if !desiredModel.isEmpty {
            if let option = Self.findConfigOption(
                in: configOptions ?? [],
                category: "model",
                idCandidates: ["model"]
            ) {
                let value = Self.matchOptionValue(desired: desiredModel, candidates: option.values)
                let resp = sendRequest(
                    method: "session/set_config_option",
                    params: [
                        "sessionId": sessionID,
                        "configId": option.id,
                        "value": value,
                    ],
                    timeout: 15
                )
                if isCancelled() { return false }
                if let resp {
                    if let err = resp["error"] as? [String: Any] {
                        let msg = (err["message"] as? String) ?? "unknown error"
                        onOutput("[ACP] Warning: failed to set model '\(value)': \(msg)\n")
                    } else {
                        onOutput("[ACP] Set model -> \(value)\n")
                        if let result = resp["result"] as? [String: Any] {
                            if let updated = (result["configOptions"] as? [[String: Any]])
                                ?? (result["config_options"] as? [[String: Any]]) {
                                configOptions = updated
                            }
                        }
                    }
                } else {
                    onOutput("[ACP] Warning: timed out setting model '\(value)'.\n")
                }
            } else if let modelsInfo {
                let availableRaw = (modelsInfo["availableModels"] as? [[String: Any]])
                    ?? (modelsInfo["available_models"] as? [[String: Any]])
                    ?? []
                let available: [(value: String, name: String)] = availableRaw.compactMap { entry in
                    guard let id = (entry["modelId"] as? String) ?? (entry["model_id"] as? String),
                          !id.isEmpty else { return nil }
                    let name = (entry["name"] as? String) ?? id
                    return (value: id, name: name)
                }
                let modelID = Self.matchOptionValue(desired: desiredModel, candidates: available)
                let resp = sendRequest(
                    method: "session/set_model",
                    params: [
                        "sessionId": sessionID,
                        "modelId": modelID,
                    ],
                    timeout: 15
                )
                if isCancelled() { return false }
                if let resp {
                    if let err = resp["error"] as? [String: Any] {
                        let msg = (err["message"] as? String) ?? "unknown error"
                        onOutput("[ACP] Warning: failed to set model '\(modelID)': \(msg)\n")
                    } else {
                        onOutput("[ACP] Set model -> \(modelID)\n")
                    }
                } else {
                    onOutput("[ACP] Warning: timed out setting model '\(modelID)'.\n")
                }
            } else {
                // Neither configOptions nor models advertised; attempt modern config option then legacy fallback.
                let resp = sendRequest(
                    method: "session/set_config_option",
                    params: [
                        "sessionId": sessionID,
                        "configId": "model",
                        "value": desiredModel,
                    ],
                    timeout: 10
                )
                if isCancelled() { return false }
                if let resp {
                    if let err = resp["error"] as? [String: Any] {
                        if Self.isMethodNotFoundError(err) {
                            let legacyResp = sendRequest(
                                method: "session/set_model",
                                params: [
                                    "sessionId": sessionID,
                                    "modelId": desiredModel,
                                ],
                                timeout: 10
                            )
                            if isCancelled() { return false }
                            if let legacyResp {
                                if let legacyErr = legacyResp["error"] as? [String: Any] {
                                    let msg = (legacyErr["message"] as? String) ?? "unknown error"
                                    onOutput("[ACP] Notice: agent did not accept model '\(desiredModel)': \(msg)\n")
                                } else {
                                    onOutput("[ACP] Set model -> \(desiredModel)\n")
                                }
                            } else {
                                onOutput("[ACP] Warning: timed out setting model '\(desiredModel)'.\n")
                            }
                        } else {
                            let msg = (err["message"] as? String) ?? "unknown error"
                            onOutput("[ACP] Warning: failed to set model '\(desiredModel)': \(msg)\n")
                        }
                    } else {
                        onOutput("[ACP] Set model -> \(desiredModel)\n")
                        if let result = resp["result"] as? [String: Any] {
                            if let updated = (result["configOptions"] as? [[String: Any]])
                                ?? (result["config_options"] as? [[String: Any]]) {
                                configOptions = updated
                            }
                        }
                    }
                } else {
                    onOutput("[ACP] Warning: timed out setting model '\(desiredModel)'.\n")
                }
            }
        }

        // Apply thinking / thought level after model selection.
        if let desiredEffort {
            let thinkingIDCandidates = ["thought_level", "reasoning_effort", "effort", "thinking", "thinking_level", "reasoning"]
            if let option = Self.findConfigOption(
                in: configOptions ?? [],
                category: "thought_level",
                idCandidates: thinkingIDCandidates
            ) {
                let value = Self.matchOptionValue(
                    desired: desiredEffort,
                    candidates: option.values,
                    aliases: Self.effortAliases
                )
                let resp = sendRequest(
                    method: "session/set_config_option",
                    params: [
                        "sessionId": sessionID,
                        "configId": option.id,
                        "value": value,
                    ],
                    timeout: 15
                )
                if isCancelled() { return false }
                if let resp {
                    if let err = resp["error"] as? [String: Any] {
                        let msg = (err["message"] as? String) ?? "unknown error"
                        onOutput("[ACP] Warning: failed to set thinking level '\(value)': \(msg)\n")
                    } else {
                        onOutput("[ACP] Set thinking level -> \(value)\n")
                    }
                } else {
                    onOutput("[ACP] Warning: timed out setting thinking level '\(value)'.\n")
                }
            } else if configOptions == nil {
                let resp = sendRequest(
                    method: "session/set_config_option",
                    params: [
                        "sessionId": sessionID,
                        "configId": "thought_level",
                        "value": desiredEffort,
                    ],
                    timeout: 10
                )
                if isCancelled() { return false }
                if let resp {
                    if let err = resp["error"] as? [String: Any] {
                        let msg = (err["message"] as? String) ?? "unknown error"
                        onOutput("[ACP] Notice: agent did not accept thinking level '\(desiredEffort)': \(msg)\n")
                    } else {
                        onOutput("[ACP] Set thinking level -> \(desiredEffort)\n")
                    }
                } else {
                    onOutput("[ACP] Warning: timed out setting thinking level '\(desiredEffort)'.\n")
                }
            } else {
                onOutput("[ACP] Agent did not advertise a thinking level option; using default.\n")
            }
        }

        return true
    }

    private static func findConfigOption(
        in options: [[String: Any]],
        category: String,
        idCandidates: [String]
    ) -> (id: String, values: [(value: String, name: String)])? {
        let lowerCategory = category.lowercased()
        let lowerIDs = Set(idCandidates.map { $0.lowercased() })

        let matched = options.first { opt in
            ((opt["category"] as? String)?.lowercased() == lowerCategory)
        } ?? options.first { opt in
            guard let id = opt["id"] as? String else { return false }
            return lowerIDs.contains(id.lowercased())
        }

        guard let matched,
              let id = matched["id"] as? String,
              !id.isEmpty else {
            return nil
        }

        var values: [(value: String, name: String)] = []
        if let rawOptions = matched["options"] as? [[String: Any]] {
            for item in rawOptions {
                if let nested = item["options"] as? [[String: Any]] {
                    for sub in nested {
                        if let val = sub["value"] as? String, !val.isEmpty {
                            values.append((value: val, name: (sub["name"] as? String) ?? val))
                        }
                    }
                } else if let val = item["value"] as? String, !val.isEmpty {
                    values.append((value: val, name: (item["name"] as? String) ?? val))
                }
            }
        }
        return (id: id, values: values)
    }

    static func matchOptionValue(
        desired: String,
        candidates: [(value: String, name: String)],
        aliases: [String: [String]] = [:]
    ) -> String {
        guard !candidates.isEmpty else { return desired }
        if let exact = candidates.first(where: { $0.value == desired }) {
            return exact.value
        }
        let lowerDesired = desired.lowercased()
        if let ciVal = candidates.first(where: { $0.value.lowercased() == lowerDesired }) {
            return ciVal.value
        }
        if let ciName = candidates.first(where: { $0.name.lowercased() == lowerDesired }) {
            return ciName.value
        }
        if let aliasList = aliases[lowerDesired] {
            for alias in aliasList {
                let lowerAlias = alias.lowercased()
                if let match = candidates.first(where: {
                    $0.value.lowercased() == lowerAlias || $0.name.lowercased() == lowerAlias
                }) {
                    return match.value
                }
            }
        }
        // Prefix fallback: handles switching e.g. agy CLI `gemini-4-neon-high` -> agy ACP `gemini-4-neon`.
        let prefixMatches = candidates.filter { lowerDesired.hasPrefix($0.value.lowercased() + "-") }
        if let best = prefixMatches.max(by: { $0.value.count < $1.value.count }) {
            return best.value
        }
        return desired
    }

    private static func isMethodNotFoundError(_ rpcErr: [String: Any]) -> Bool {
        if let code = rpcErr["code"] as? Int, code == -32601 || code == -32002 {
            return true
        }
        let msg = ((rpcErr["message"] as? String) ?? "").lowercased()
        return msg.contains("not found") || msg.contains("unknown method")
    }

    // MARK: - Internal Transport

    private func attach(process: Process, stdinWriter: FileHandle) {
        lock.withLock {
            self.process = process
            self.stdinWriter = stdinWriter
        }
    }

    private func isCancelled() -> Bool {
        lock.withLock { cancelled }
    }

    private func shutdown(process: Process) {
        let writer = lock.withLock { stdinWriter }
        try? writer?.close()

        let deadline = Date().addingTimeInterval(1.5)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            let termDeadline = Date().addingTimeInterval(0.8)
            while process.isRunning && Date() < termDeadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        signalAllPending()
    }

    private func signalAllPending() {
        let waiters: [DispatchSemaphore] = lock.withLock {
            let list = Array(pendingResponses.values)
            pendingResponses.removeAll()
            return list
        }
        for sem in waiters {
            sem.signal()
        }
    }

    private func sendRequest(method: String, params: [String: Any], timeout: TimeInterval?) -> [String: Any]? {
        let sem = DispatchSemaphore(value: 0)
        let reqID: Int? = lock.withLock {
            if cancelled || closedEOF { return nil }
            let id = nextRequestID
            nextRequestID += 1
            pendingResponses[id] = sem
            return id
        }
        guard let reqID else { return nil }

        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": reqID,
            "method": method,
            "params": params,
        ]
        guard writeJSON(payload) else {
            lock.withLock { _ = pendingResponses.removeValue(forKey: reqID) }
            return nil
        }

        let waitResult: DispatchTimeoutResult
        if let timeout {
            waitResult = sem.wait(timeout: .now() + timeout)
        } else {
            sem.wait()
            waitResult = .success
        }

        if waitResult == .timedOut {
            lock.withLock {
                _ = pendingResponses.removeValue(forKey: reqID)
                _ = responsePayloads.removeValue(forKey: reqID)
            }
            return nil
        }

        return lock.withLock {
            responsePayloads.removeValue(forKey: reqID)
        }
    }

    @discardableResult
    private func writeJSON(_ object: [String: Any]) -> Bool {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: []) else {
            return false
        }
        data.append(0x0A)
        let writer = lock.withLock { stdinWriter }
        guard let writer else { return false }
        return writeLock.withLock {
            do {
                try writer.write(contentsOf: data)
                return true
            } catch {
                return false
            }
        }
    }

    private func startStdoutReader(
        handle: FileHandle,
        vaultURL: URL,
        onOutput: @escaping @Sendable (String) -> Void
    ) {
        let readQueue = DispatchQueue(label: "prismkit.acp.stdout", qos: .userInitiated)
        let reverseQueue = DispatchQueue(label: "prismkit.acp.reverse", qos: .utility, attributes: .concurrent)

        readQueue.async { [weak self] in
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    var lineData = Data(buffer[..<nl])
                    buffer.removeSubrange(...nl)
                    if lineData.last == 0x0D {
                        lineData.removeLast()
                    }
                    guard !lineData.isEmpty else { continue }
                    guard let obj = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                        continue
                    }
                    self?.handleIncoming(obj, vaultURL: vaultURL, reverseQueue: reverseQueue, onOutput: onOutput)
                }
            }
            if !buffer.isEmpty {
                var tail = buffer
                if tail.last == 0x0D { tail.removeLast() }
                if !tail.isEmpty,
                   let obj = (try? JSONSerialization.jsonObject(with: tail)) as? [String: Any] {
                    self?.handleIncoming(obj, vaultURL: vaultURL, reverseQueue: reverseQueue, onOutput: onOutput)
                }
            }
            guard let self else { return }
            self.lock.withLock { self.closedEOF = true }
            self.signalAllPending()
        }
    }

    private func handleIncoming(
        _ message: [String: Any],
        vaultURL: URL,
        reverseQueue: DispatchQueue,
        onOutput: @escaping @Sendable (String) -> Void
    ) {
        let method = message["method"] as? String
        let rawID = message["id"]
        let hasID = rawID != nil && !(rawID is NSNull)

        if let method, hasID, let rawID {
            let params = (message["params"] as? [String: Any]) ?? [:]
            reverseQueue.async { [weak self] in
                self?.handleReverseRequest(
                    rawID: rawID,
                    method: method,
                    params: params,
                    vaultURL: vaultURL,
                    onOutput: onOutput
                )
            }
            return
        }

        if let method {
            let params = (message["params"] as? [String: Any]) ?? [:]
            handleNotification(method: method, params: params, onOutput: onOutput)
            return
        }

        if let id = intID(from: rawID) {
            let waiter: DispatchSemaphore? = lock.withLock {
                responsePayloads[id] = message
                return pendingResponses.removeValue(forKey: id)
            }
            waiter?.signal()
        }
    }

    private func intID(from rawID: Any?) -> Int? {
        if let n = rawID as? NSNumber {
            // Exclude booleans represented as NSNumber
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.intValue
        }
        if let s = rawID as? String, let parsed = Int(s) {
            return parsed
        }
        return nil
    }

    private func handleNotification(
        method: String,
        params: [String: Any],
        onOutput: @escaping @Sendable (String) -> Void
    ) {
        guard method == "session/update",
              let update = params["update"] as? [String: Any] else {
            return
        }
        let kind = (update["sessionUpdate"] as? String)
            ?? (update["session_update"] as? String)
            ?? ""
        switch kind {
        case "agent_message_chunk":
            if let content = update["content"] as? [String: Any],
               let text = content["text"] as? String,
               !text.isEmpty {
                onOutput(text)
            }

        case "tool_call":
            let title = (update["title"] as? String)
                ?? (update["name"] as? String)
                ?? "tool"
            let status = (update["status"] as? String) ?? "running"
            onOutput("\n[tool] \(title) (\(status))\n")

        case "tool_call_update":
            let status = (update["status"] as? String) ?? ""
            if status == "completed" || status == "failed" {
                let title = (update["title"] as? String)
                    ?? (update["name"] as? String)
                    ?? (update["toolCallId"] as? String)
                    ?? (update["tool_call_id"] as? String)
                    ?? "tool"
                onOutput("[tool] \(title) -> \(status)\n")
            }

        case "plan":
            if let entries = update["entries"] as? [[String: Any]], !entries.isEmpty {
                let items = entries.compactMap { entry -> String? in
                    guard let content = entry["content"] as? String, !content.isEmpty else { return nil }
                    let status = (entry["status"] as? String) ?? "pending"
                    return "  - [\(status)] \(content)"
                }
                if !items.isEmpty {
                    onOutput("\n[plan]\n" + items.joined(separator: "\n") + "\n")
                }
            }

        default:
            break
        }
    }

    private func handleReverseRequest(
        rawID: Any,
        method: String,
        params: [String: Any],
        vaultURL: URL,
        onOutput: @escaping @Sendable (String) -> Void
    ) {
        switch method {
        case "session/request_permission":
            let options = (params["options"] as? [[String: Any]]) ?? []
            let toolCall = (params["toolCall"] as? [String: Any])
                ?? (params["tool_call"] as? [String: Any])
            let title = (toolCall?["title"] as? String)
                ?? (toolCall?["name"] as? String)
                ?? "action"

            if let chosen = selectPermissionOption(from: options),
               let optionID = (chosen["optionId"] as? String) ?? (chosen["option_id"] as? String) {
                onOutput("[ACP] Permission approved: \(title) (\(optionID))\n")
                writeJSON([
                    "jsonrpc": "2.0",
                    "id": rawID,
                    "result": [
                        "outcome": [
                            "outcome": "selected",
                            "optionId": optionID,
                        ]
                    ],
                ])
            } else {
                onOutput("[ACP] Permission cancelled (no options): \(title)\n")
                writeJSON([
                    "jsonrpc": "2.0",
                    "id": rawID,
                    "result": [
                        "outcome": [
                            "outcome": "cancelled",
                        ]
                    ],
                ])
            }

        case "fs/read_text_file":
            guard let rawPath = params["path"] as? String, !rawPath.isEmpty else {
                replyError(id: rawID, code: -32602, message: "Missing path parameter")
                return
            }
            let targetURL = resolveVaultPath(rawPath, vaultURL: vaultURL)
            do {
                var content = try String(contentsOf: targetURL, encoding: .utf8)
                let startLine = params["line"] as? Int
                let limit = params["limit"] as? Int
                if startLine != nil || limit != nil {
                    let lines = content.components(separatedBy: "\n")
                    let startIdx = max(0, (startLine ?? 1) - 1)
                    if startIdx >= lines.count {
                        content = ""
                    } else if let limit, limit > 0 {
                        let endIdx = min(lines.count, startIdx + limit)
                        content = lines[startIdx..<endIdx].joined(separator: "\n")
                    } else {
                        content = lines[startIdx...].joined(separator: "\n")
                    }
                }
                writeJSON([
                    "jsonrpc": "2.0",
                    "id": rawID,
                    "result": ["content": content],
                ])
            } catch {
                replyError(id: rawID, code: -32000, message: "Failed to read file: \(error.localizedDescription)")
            }

        case "fs/write_text_file":
            guard let rawPath = params["path"] as? String, !rawPath.isEmpty,
                  let content = params["content"] as? String else {
                replyError(id: rawID, code: -32602, message: "Missing path or content parameter")
                return
            }
            let targetURL = resolveVaultPath(rawPath, vaultURL: vaultURL)
            guard let relativePath = validatedRelativePathInsideVault(targetURL: targetURL, vaultURL: vaultURL) else {
                onOutput("[ACP] Blocked write outside Vault: \(rawPath)\n")
                replyError(id: rawID, code: -32003, message: "Write denied: path is outside Vault root")
                return
            }
            if relativePath.hasPrefix("00-Raw/"), FileManager.default.fileExists(atPath: targetURL.path) {
                onOutput("[ACP] Blocked write to read-only 00-Raw/: \(relativePath)\n")
                replyError(id: rawID, code: -32003, message: "Write denied: 00-Raw/ is strictly read-only")
                return
            }
            do {
                try FileManager.default.createDirectory(
                    at: targetURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try content.write(to: targetURL, atomically: true, encoding: .utf8)
                writeJSON([
                    "jsonrpc": "2.0",
                    "id": rawID,
                    "result": [String: Any](),
                ])
            } catch {
                replyError(id: rawID, code: -32000, message: "Failed to write file: \(error.localizedDescription)")
            }

        default:
            replyError(id: rawID, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func replyError(id: Any, code: Int, message: String) {
        writeJSON([
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message,
            ],
        ])
    }

    private func selectPermissionOption(from options: [[String: Any]]) -> [String: Any]? {
        if let match = options.first(where: { ($0["kind"] as? String) == "allow_once" }) {
            return match
        }
        if let match = options.first(where: { ($0["kind"] as? String) == "allow_always" }) {
            return match
        }
        if let match = options.first(where: { ($0["kind"] as? String)?.lowercased().contains("allow") == true }) {
            return match
        }
        return options.first
    }

    private func resolveVaultPath(_ rawPath: String, vaultURL: URL) -> URL {
        if rawPath.hasPrefix("/") {
            return URL(fileURLWithPath: rawPath).standardizedFileURL
        }
        return vaultURL.appendingPathComponent(rawPath).standardizedFileURL
    }

    private func validatedRelativePathInsideVault(targetURL: URL, vaultURL: URL) -> String? {
        let fm = FileManager.default
        let canonicalVault = vaultURL.resolvingSymlinksInPath().standardizedFileURL
        let canonicalTarget: URL
        if fm.fileExists(atPath: targetURL.path) {
            canonicalTarget = targetURL.resolvingSymlinksInPath().standardizedFileURL
        } else {
            // Walk up to the nearest existing parent directory so symlinked parents are resolved properly.
            var missingComponents: [String] = []
            var cursor = targetURL.standardizedFileURL
            while !fm.fileExists(atPath: cursor.path) && cursor.path != "/" {
                missingComponents.append(cursor.lastPathComponent)
                cursor = cursor.deletingLastPathComponent()
            }
            var resolved = cursor.resolvingSymlinksInPath().standardizedFileURL
            for comp in missingComponents.reversed() {
                resolved.appendPathComponent(comp)
            }
            canonicalTarget = resolved.standardizedFileURL
        }

        let vaultPath = canonicalVault.path.hasSuffix("/") ? canonicalVault.path : canonicalVault.path + "/"
        guard canonicalTarget.path.hasPrefix(vaultPath) else {
            return nil
        }
        return String(canonicalTarget.path.dropFirst(vaultPath.count))
    }

    private static func makeError(code: Int, message: String) -> NSError {
        NSError(domain: errorDomain, code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
