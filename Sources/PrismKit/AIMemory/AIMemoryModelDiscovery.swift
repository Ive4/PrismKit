// SPDX-License-Identifier: MIT

import Foundation

enum AIMemoryModelDiscovery {
    static func discover(
        config: AIMemoryConfig,
        vaultURL: URL,
        sessionModels: [String] = []
    ) -> AIMemoryRunnerCatalog {
        let key = config.catalogCacheKey
        let now = Date()

        if config.agentRunnerTransport == .acp {
            switch AIMemoryACPClient.discoverCapabilities(
                config: config,
                vaultURL: vaultURL,
                selectedModel: config.agentModel
            ) {
            case .success(let catalog):
                return catalog
            case .failure(let err):
                return AIMemoryRunnerCatalog(
                    cacheKey: key,
                    models: [],
                    defaultThinkingLevels: [],
                    sourceLabel: "ACP",
                    errorMessage: err.localizedDescription,
                    fetchedAt: now
                )
            }
        }

        switch config.agentRunnerPreset {
        case .agy:
            return discoverAgyCLI(cacheKey: key, vaultURL: vaultURL)
        case .codex:
            return discoverCodexCLI(cacheKey: key, vaultURL: vaultURL)
        case .claude:
            return discoverClaudeCLI(cacheKey: key, sessionModels: sessionModels)
        case .custom:
            return discoverCustomCLI(cacheKey: key, command: config.customRunnerCommand, vaultURL: vaultURL)
        }
    }

    // MARK: - CLI Discovery Backends

    private static func discoverAgyCLI(cacheKey: String, vaultURL: URL) -> AIMemoryRunnerCatalog {
        guard let bin = AIMemoryAgentRunner.resolveBinary("agy") else {
            return AIMemoryRunnerCatalog(
                cacheKey: cacheKey,
                models: [],
                defaultThinkingLevels: [],
                sourceLabel: "agy",
                errorMessage: L("未找到 `agy` 可执行文件，请确认已安装 Antigravity CLI。"),
                fetchedAt: Date()
            )
        }
        let result = runProcessCapturingOutput(
            executable: bin,
            arguments: ["models"],
            cwd: FileManager.default.fileExists(atPath: vaultURL.path) ? vaultURL : nil,
            timeoutSec: 10
        )
        let models = parseAgyModelsOutput(result.stdout)
        if !models.isEmpty {
            return AIMemoryRunnerCatalog(
                cacheKey: cacheKey,
                models: models,
                defaultThinkingLevels: [],
                sourceLabel: "agy models",
                errorMessage: nil,
                fetchedAt: Date()
            )
        }
        let errDetail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return AIMemoryRunnerCatalog(
            cacheKey: cacheKey,
            models: [],
            defaultThinkingLevels: [],
            sourceLabel: "agy models",
            errorMessage: result.timedOut
                ? L("执行 `agy models` 超时，请稍后重试")
                : (errDetail.isEmpty ? L("`agy models` 未返回可用模型，请确认已登录并可访问网络") : errDetail),
            fetchedAt: Date()
        )
    }

    private static func codexHomeDirectory() -> URL {
        if let raw = ProcessInfo.processInfo.environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    private static func discoverCodexCLI(cacheKey: String, vaultURL: URL) -> AIMemoryRunnerCatalog {
        let codexHome = codexHomeDirectory()
        var models: [AIMemoryDiscoveredModel] = []
        var sourceParts: [String] = []

        if let bin = AIMemoryAgentRunner.resolveBinary("codex") {
            let live = fetchCodexAppServerModels(executable: bin, vaultURL: vaultURL, timeoutSec: 6)
            if !live.isEmpty {
                models = live
                sourceParts.append("codex app-server")
            }
        }

        if models.isEmpty {
            let cacheURL = codexHome.appendingPathComponent("models_cache.json")
            if let data = try? Data(contentsOf: cacheURL) {
                let cached = parseCodexModelsCache(data)
                if !cached.isEmpty {
                    models = cached
                    sourceParts.append("models_cache.json")
                }
            }
        }

        let configURL = codexHome.appendingPathComponent("config.toml")
        if let toml = try? String(contentsOf: configURL, encoding: .utf8),
           let configuredModel = parseCodexConfigModel(toml),
           !configuredModel.isEmpty,
           !models.contains(where: { $0.id.caseInsensitiveCompare(configuredModel) == .orderedSame }) {
            models.insert(
                AIMemoryDiscoveredModel(
                    id: configuredModel,
                    title: configuredModel,
                    description: "",
                    defaultThinkingLevel: "",
                    supportedThinkingLevels: []
                ),
                at: 0
            )
            sourceParts.append("config.toml")
        }

        if !models.isEmpty {
            return AIMemoryRunnerCatalog(
                cacheKey: cacheKey,
                models: models,
                defaultThinkingLevels: [],
                sourceLabel: sourceParts.joined(separator: " + "),
                errorMessage: nil,
                fetchedAt: Date()
            )
        }

        return AIMemoryRunnerCatalog(
            cacheKey: cacheKey,
            models: [],
            defaultThinkingLevels: [],
            sourceLabel: "codex",
            errorMessage: L("未获取到 Codex 模型列表，请先运行一次 codex 或手动输入模型 ID"),
            fetchedAt: Date()
        )
    }

    private static func fetchCodexAppServerModels(
        executable: String,
        vaultURL: URL,
        timeoutSec: TimeInterval
    ) -> [AIMemoryDiscoveredModel] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = ["app-server"]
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

        do {
            try proc.run()
        } catch {
            return []
        }

        let stateLock = NSLock()
        var modelListResult: [String: Any]? = nil
        let doneSem = DispatchSemaphore(value: 0)

        let writeJSON: ([String: Any]) -> Void = { obj in
            guard var data = try? JSONSerialization.data(withJSONObject: obj, options: []) else { return }
            data.append(0x0A)
            try? stdinPipe.fileHandleForWriting.write(contentsOf: data)
        }

        let readQueue = DispatchQueue(label: "prismkit.discovery.codex", qos: .utility)
        readQueue.async {
            let fh = stdoutPipe.fileHandleForReading
            var buffer = Data()
            while true {
                let chunk = fh.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    var lineData = Data(buffer[..<nl])
                    buffer.removeSubrange(...nl)
                    if lineData.last == 0x0D { lineData.removeLast() }
                    guard !lineData.isEmpty,
                          let obj = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] else {
                        continue
                    }
                    let id = (obj["id"] as? Int) ?? (obj["id"] as? NSNumber)?.intValue
                    if id == 1 {
                        writeJSON([
                            "jsonrpc": "2.0",
                            "id": 2,
                            "method": "model/list",
                            "params": [String: Any](),
                        ])
                    } else if id == 2 {
                        if let res = obj["result"] as? [String: Any] {
                            stateLock.withLock { modelListResult = res }
                        }
                        doneSem.signal()
                        return
                    }
                }
            }
            doneSem.signal()
        }

        // Drain stderr so the subprocess cannot block on a full pipe buffer.
        DispatchQueue.global(qos: .utility).async {
            _ = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        }

        writeJSON([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "clientInfo": [
                    "name": "PrismKit",
                    "version": AppVersion.current,
                ]
            ],
        ])

        _ = doneSem.wait(timeout: .now() + timeoutSec)
        try? stdinPipe.fileHandleForWriting.close()
        terminateQuietly(proc)

        guard let result = stateLock.withLock({ modelListResult }) else {
            return []
        }
        return parseCodexAppServerModelList(result)
    }

    private static func discoverClaudeCLI(cacheKey: String, sessionModels: [String]) -> AIMemoryRunnerCatalog {
        let settingsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json")
        let settings = (try? Data(contentsOf: settingsURL)).map(parseClaudeSettings) ?? (models: [], apiKey: nil, baseURL: nil)
        let procEnv = ProcessInfo.processInfo.environment

        var sources: [String] = []
        var seen = Set<String>()
        var result: [AIMemoryDiscoveredModel] = []

        func appendModel(_ model: AIMemoryDiscoveredModel) {
            let key = model.id.lowercased()
            guard !model.id.isEmpty, seen.insert(key).inserted else { return }
            result.append(model)
        }

        let apiKey = (procEnv["ANTHROPIC_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? settings.apiKey
        let rawBaseURL = (procEnv["ANTHROPIC_BASE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? settings.baseURL
            ?? "https://api.anthropic.com"

        if let apiKey, !apiKey.isEmpty {
            let apiModels = fetchAnthropicModels(baseURL: rawBaseURL, apiKey: apiKey, timeoutSec: 4)
            if !apiModels.isEmpty {
                sources.append("API /v1/models")
                apiModels.forEach(appendModel)
            }
        }

        if let envModel = procEnv["ANTHROPIC_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envModel.isEmpty {
            sources.append("ANTHROPIC_MODEL")
            appendModel(AIMemoryDiscoveredModel(
                id: envModel,
                title: envModel,
                description: "",
                defaultThinkingLevel: "",
                supportedThinkingLevels: []
            ))
        }

        if !settings.models.isEmpty {
            sources.append("settings.json")
            for m in settings.models {
                appendModel(AIMemoryDiscoveredModel(
                    id: m,
                    title: m,
                    description: "",
                    defaultThinkingLevel: "",
                    supportedThinkingLevels: []
                ))
            }
        }

        let cleanSessionModels = sessionModels
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanSessionModels.isEmpty {
            sources.append(L("历史会话"))
            for m in cleanSessionModels {
                appendModel(AIMemoryDiscoveredModel(
                    id: m,
                    title: m,
                    description: "",
                    defaultThinkingLevel: "",
                    supportedThinkingLevels: []
                ))
            }
        }

        if !result.isEmpty {
            return AIMemoryRunnerCatalog(
                cacheKey: cacheKey,
                models: result,
                defaultThinkingLevels: [],
                sourceLabel: sources.joined(separator: " + "),
                errorMessage: nil,
                fetchedAt: Date()
            )
        }

        return AIMemoryRunnerCatalog(
            cacheKey: cacheKey,
            models: [],
            defaultThinkingLevels: [],
            sourceLabel: "claude",
            errorMessage: L("未检测到本地 Claude 模型列表，可手动输入模型 ID 或切换 ACP 协议自动拉取"),
            fetchedAt: Date()
        )
    }

    private static func fetchAnthropicModels(
        baseURL: String,
        apiKey: String,
        timeoutSec: TimeInterval
    ) -> [AIMemoryDiscoveredModel] {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        let endpoint = trimmed.hasSuffix("/v1") ? "\(trimmed)/models" : "\(trimmed)/v1/models"
        guard let url = URL(string: endpoint) else { return [] }

        var request = URLRequest(url: url, timeoutInterval: timeoutSec)
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if url.host?.lowercased() != "api.anthropic.com" {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let sem = DispatchSemaphore(value: 0)
        let box = Locked<Data?>(nil)
        let task = URLSession.shared.dataTask(with: request) { data, response, _ in
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), let data {
                box.set(data)
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeoutSec) == .timedOut {
            task.cancel()
            return []
        }
        guard let data = box.get() else { return [] }
        return parseAnthropicModelsResponse(data)
    }

    private static func discoverCustomCLI(
        cacheKey: String,
        command: String,
        vaultURL: URL
    ) -> AIMemoryRunnerCatalog {
        let parts = AIMemoryAgentRunner.splitShellArguments(command)
        guard let first = parts.first, !first.isEmpty else {
            return AIMemoryRunnerCatalog(
                cacheKey: cacheKey,
                models: [],
                defaultThinkingLevels: [],
                sourceLabel: L("自定义命令"),
                errorMessage: nil,
                fetchedAt: Date()
            )
        }
        let baseName = URL(fileURLWithPath: first).lastPathComponent.lowercased()
        if baseName == "opencode", let bin = AIMemoryAgentRunner.resolveBinary(first) {
            let result = runProcessCapturingOutput(
                executable: bin,
                arguments: ["models"],
                cwd: FileManager.default.fileExists(atPath: vaultURL.path) ? vaultURL : nil,
                timeoutSec: 8
            )
            let models = parseLinePerModelOutput(result.stdout)
            return AIMemoryRunnerCatalog(
                cacheKey: cacheKey,
                models: models,
                defaultThinkingLevels: [],
                sourceLabel: "opencode models",
                errorMessage: models.isEmpty ? L("`opencode models` 未返回可用模型") : nil,
                fetchedAt: Date()
            )
        }
        return AIMemoryRunnerCatalog(
            cacheKey: cacheKey,
            models: [],
            defaultThinkingLevels: [],
            sourceLabel: L("自定义命令"),
            errorMessage: nil,
            fetchedAt: Date()
        )
    }

    // MARK: - Pure Parsers (Unit-Testable)

    static func parseAgyModelsOutput(_ output: String) -> [AIMemoryDiscoveredModel] {
        let strippedANSI = output.replacingOccurrences(
            of: #"\x1B\[[0-9;?]*[A-Za-z]"#,
            with: "",
            options: .regularExpression
        )
        var models: [AIMemoryDiscoveredModel] = []
        var seen = Set<String>()

        for rawLine in strippedANSI.components(separatedBy: .newlines) {
            let afterCR = rawLine.components(separatedBy: "\r").last ?? rawLine
            let line = afterCR.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.contains("Fetching available models")
                || line.hasPrefix("ERROR:")
                || line.range(of: #"^[IWEF]\d{4}\s"#, options: .regularExpression) != nil {
                continue
            }
            guard let wsRange = line.range(of: #"\s+"#, options: .regularExpression) else {
                continue
            }
            let id = String(line[..<wsRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let title = String(line[wsRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty,
                  id.range(of: #"^[A-Za-z0-9._:/\-\[\]]+$"#, options: .regularExpression) != nil,
                  seen.insert(id.lowercased()).inserted else {
                continue
            }
            models.append(AIMemoryDiscoveredModel(
                id: id,
                title: title.isEmpty ? id : title,
                description: "",
                defaultThinkingLevel: "",
                supportedThinkingLevels: []
            ))
        }
        return models
    }

    static func parseCodexAppServerModelList(_ result: [String: Any]) -> [AIMemoryDiscoveredModel] {
        guard let data = result["data"] as? [[String: Any]] else { return [] }
        var models: [AIMemoryDiscoveredModel] = []
        var seen = Set<String>()

        for entry in data {
            let rawID = (entry["model"] as? String)
                ?? (entry["id"] as? String)
                ?? (entry["slug"] as? String)
                ?? ""
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id.lowercased()).inserted else { continue }
            let displayName = ((entry["displayName"] as? String)
                ?? (entry["display_name"] as? String)
                ?? id).trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = ((entry["description"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let defaultEffort = ((entry["defaultReasoningEffort"] as? String)
                ?? (entry["default_reasoning_effort"] as? String)
                ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            var efforts: [AIMemoryThinkingOption] = []
            var seenEfforts = Set<String>()
            let rawEfforts = (entry["supportedReasoningEfforts"] as? [[String: Any]])
                ?? (entry["supported_reasoning_efforts"] as? [[String: Any]])
                ?? []
            for eff in rawEfforts {
                let token = ((eff["reasoningEffort"] as? String)
                    ?? (eff["effort"] as? String)
                    ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !token.isEmpty, seenEfforts.insert(token).inserted else { continue }
                let effDesc = ((eff["description"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                efforts.append(AIMemoryThinkingOption(
                    id: token,
                    title: AIMemoryThinkingOption.displayTitle(for: token),
                    description: effDesc
                ))
            }

            models.append(AIMemoryDiscoveredModel(
                id: id,
                title: displayName.isEmpty ? id : displayName,
                description: desc,
                defaultThinkingLevel: defaultEffort,
                supportedThinkingLevels: efforts
            ))
        }
        return models
    }

    static func parseCodexModelsCache(_ data: Data) -> [AIMemoryDiscoveredModel] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawModels = root["models"] as? [[String: Any]] else {
            return []
        }

        let hasListed = rawModels.contains { ($0["visibility"] as? String)?.lowercased() == "list" }
        let filtered = hasListed
            ? rawModels.filter { ($0["visibility"] as? String)?.lowercased() == "list" }
            : rawModels

        let sorted = filtered.sorted { lhs, rhs in
            let lp = (lhs["priority"] as? Int) ?? Int.max
            let rp = (rhs["priority"] as? Int) ?? Int.max
            if lp != rp { return lp < rp }
            let ls = (lhs["slug"] as? String) ?? ""
            let rs = (rhs["slug"] as? String) ?? ""
            return ls.localizedCaseInsensitiveCompare(rs) == .orderedAscending
        }

        var models: [AIMemoryDiscoveredModel] = []
        var seen = Set<String>()
        for entry in sorted {
            let id = ((entry["slug"] as? String) ?? (entry["id"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id.lowercased()).inserted else { continue }
            let title = ((entry["display_name"] as? String) ?? (entry["displayName"] as? String) ?? id)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = ((entry["description"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let defaultEffort = ((entry["default_reasoning_level"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            var efforts: [AIMemoryThinkingOption] = []
            var seenEfforts = Set<String>()
            if let rawLevels = entry["supported_reasoning_levels"] as? [[String: Any]] {
                for level in rawLevels {
                    let token = ((level["effort"] as? String) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !token.isEmpty, seenEfforts.insert(token).inserted else { continue }
                    let effDesc = ((level["description"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    efforts.append(AIMemoryThinkingOption(
                        id: token,
                        title: AIMemoryThinkingOption.displayTitle(for: token),
                        description: effDesc
                    ))
                }
            }

            models.append(AIMemoryDiscoveredModel(
                id: id,
                title: title.isEmpty ? id : title,
                description: desc,
                defaultThinkingLevel: defaultEffort,
                supportedThinkingLevels: efforts
            ))
        }
        return models
    }

    static func parseCodexConfigModel(_ toml: String) -> String? {
        for rawLine in toml.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") { break }
            guard let eqIdx = line.firstIndex(of: "=") else { continue }
            let key = line[..<eqIdx].trimmingCharacters(in: .whitespaces)
            guard key == "model" else { continue }
            var value = line[line.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
            if let hashIdx = value.firstIndex(of: "#") {
                value = value[..<hashIdx].trimmingCharacters(in: .whitespaces)
            }
            if (value.hasPrefix("\"") && value.hasSuffix("\""))
                || (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
            let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        }
        return nil
    }

    static func parseClaudeSettings(_ data: Data) -> (models: [String], apiKey: String?, baseURL: String?) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ([], nil, nil)
        }
        var models: [String] = []
        var seen = Set<String>()
        func add(_ raw: String?) {
            guard let v = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !v.isEmpty,
                  seen.insert(v.lowercased()).inserted else { return }
            models.append(v)
        }

        add(obj["model"] as? String)
        let env = obj["env"] as? [String: Any]
        add(env?["ANTHROPIC_MODEL"] as? String)
        add(env?["ANTHROPIC_SMALL_FAST_MODEL"] as? String)

        let apiKey = ((env?["ANTHROPIC_API_KEY"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = ((env?["ANTHROPIC_BASE_URL"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            models: models,
            apiKey: apiKey.isEmpty ? nil : apiKey,
            baseURL: baseURL.isEmpty ? nil : baseURL
        )
    }

    static func parseAnthropicModelsResponse(_ data: Data) -> [AIMemoryDiscoveredModel] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = root["data"] as? [[String: Any]] else {
            return []
        }
        var models: [AIMemoryDiscoveredModel] = []
        var seen = Set<String>()
        for entry in items {
            let id = ((entry["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id.lowercased()).inserted else { continue }
            let display = ((entry["display_name"] as? String) ?? id).trimmingCharacters(in: .whitespacesAndNewlines)
            models.append(AIMemoryDiscoveredModel(
                id: id,
                title: display.isEmpty ? id : display,
                description: "",
                defaultThinkingLevel: "",
                supportedThinkingLevels: []
            ))
        }
        return models
    }

    static func parseLinePerModelOutput(_ output: String) -> [AIMemoryDiscoveredModel] {
        let stripped = output.replacingOccurrences(
            of: #"\x1B\[[0-9;?]*[A-Za-z]"#,
            with: "",
            options: .regularExpression
        )
        var models: [AIMemoryDiscoveredModel] = []
        var seen = Set<String>()
        for rawLine in stripped.components(separatedBy: .newlines) {
            let afterCR = rawLine.components(separatedBy: "\r").last ?? rawLine
            let id = afterCR.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty,
                  !id.contains(" "),
                  id.range(of: #"^[A-Za-z0-9._:/\-\[\]]+$"#, options: .regularExpression) != nil,
                  seen.insert(id.lowercased()).inserted else {
                continue
            }
            models.append(AIMemoryDiscoveredModel(
                id: id,
                title: id,
                description: "",
                defaultThinkingLevel: "",
                supportedThinkingLevels: []
            ))
        }
        return models
    }

    // MARK: - Subprocess Helper

    private static func runProcessCapturingOutput(
        executable: String,
        arguments: [String],
        cwd: URL?,
        timeoutSec: TimeInterval
    ) -> (exitCode: Int32, stdout: String, stderr: String, timedOut: Bool) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        if let cwd {
            proc.currentDirectoryURL = cwd
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = AIMemoryAgentRunner.searchPATH
        env["NO_COLOR"] = "1"
        proc.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let stdoutData = Locked<Data>(Data())
        let stderrData = Locked<Data>(Data())
        let group = DispatchGroup()

        let doneSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in doneSem.signal() }

        do {
            try proc.run()
        } catch {
            return (1, "", error.localizedDescription, false)
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutData.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        let timedOut = doneSem.wait(timeout: .now() + timeoutSec) == .timedOut
        if timedOut {
            terminateQuietly(proc)
        }
        _ = group.wait(timeout: .now() + 1.0)

        let outText = String(data: stdoutData.get(), encoding: .utf8) ?? ""
        let errText = String(data: stderrData.get(), encoding: .utf8) ?? ""
        return (timedOut ? -1 : proc.terminationStatus, outText, errText, timedOut)
    }

    private static func terminateQuietly(_ proc: Process) {
        let deadline = Date().addingTimeInterval(0.6)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
        }
        if proc.isRunning {
            proc.terminate()
            let killDeadline = Date().addingTimeInterval(0.5)
            while proc.isRunning && Date() < killDeadline {
                Thread.sleep(forTimeInterval: 0.03)
            }
        }
        if proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
        }
    }
}
