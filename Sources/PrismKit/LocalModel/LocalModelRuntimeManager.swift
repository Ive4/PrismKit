// SPDX-License-Identifier: MIT

import Darwin
import Foundation

// MARK: - Runtime Errors

enum LocalModelRuntimeError: LocalizedError, Sendable {
    case runtimeMissing(LocalModelBackend)
    case processExited(Int32, String)
    case startupTimeout(String)
    case portAllocationFailed
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .runtimeMissing(let backend):
            switch backend {
            case .llamaCpp:
                return L("未检测到 llama-server，请先安装 llama.cpp 或指定可执行文件路径。")
            case .mlx:
                return L("未检测到 MLX 运行环境（vllm-mlx / oMLX / mlx-lm），请先一键配置或指定路径。")
            }
        case .processExited(let code, let tail):
            let summary = LocalModelRuntimeManager.summarizeErrorTail(tail)
            if summary.isEmpty {
                return L("推理进程已意外退出（退出码 %ld）。", Int(code))
            }
            return L("推理进程启动失败（退出码 %ld）：%@", Int(code), summary)
        case .startupTimeout(let name):
            return L("模型 %@ 加载超时，请查看诊断日志确认内存与参数。", name)
        case .portAllocationFailed:
            return L("无法为本地推理引擎分配空闲端口。")
        case .installFailed(let msg):
            return msg
        }
    }
}

// MARK: - Worker Session Handle

struct LocalWorkerLease: Sendable {
    let worker: LocalRunningWorker
    let upstreamModelID: String
    let isOMLXOrVLM: Bool
}

struct LocalWorkerLaunchSpec: Equatable, Sendable {
    let executable: String
    let args: [String]
    let engineLabel: String
    let healthPaths: [String]
    let environment: [String: String]

    init(
        executable: String,
        args: [String],
        engineLabel: String,
        healthPaths: [String],
        environment: [String: String] = [:]
    ) {
        self.executable = executable
        self.args = args
        self.engineLabel = engineLabel
        self.healthPaths = healthPaths
        self.environment = environment
    }
}

enum LocalWorkerHealthProbe: Equatable, Sendable {
    case notReady
    case ready
    case failed(String)
}

// MARK: - Runtime Manager & Process Supervisor

final class LocalModelRuntimeManager: @unchecked Sendable {
    private let lock = NSLock()
    private let session: URLSession
    private var processesByModelID: [String: Process] = [:]
    private var workersByModelID: [String: LocalRunningWorker] = [:]
    private var startingTasks: [String: Task<LocalRunningWorker, Error>] = [:]
    private var stderrTails: [String: String] = [:]
    private var helpOutputCache: [String: String] = [:]
    private var idleTimer: DispatchSourceTimer?
    private var currentConfigProvider: @Sendable () -> LocalModelConfig

    var onWorkersChanged: (@Sendable ([LocalRunningWorker]) -> Void)?
    var onLogLine: (@Sendable (_ source: String, _ level: String, _ message: String) -> Void)?

    static func managedMLXEnvURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("PrismKit/LocalModelEnv/.venv", isDirectory: true)
    }

    init(configProvider: @escaping @Sendable () -> LocalModelConfig = { ConfigStore.shared.snapshot.get().localModels }) {
        self.currentConfigProvider = configProvider
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 2.0
        cfg.timeoutIntervalForResource = 2.0
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        idleTimer?.cancel()
        session.invalidateAndCancel()
    }

    // MARK: - Binary Detection

    func detectRuntimes(config: LocalModelConfig? = nil) -> LocalRuntimeStatus {
        let cfg = config ?? currentConfigProvider()
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let venvBin = Self.managedMLXEnvURL().appendingPathComponent("bin", isDirectory: true).path

        let llamaPath = Self.resolveExecutable(
            custom: cfg.customLlamaServerPath,
            candidates: [
                "/opt/homebrew/bin/llama-server",
                "/usr/local/bin/llama-server",
                "\(home)/.local/bin/llama-server",
            ],
            commandName: "llama-server"
        )
        let llamaVersion = llamaPath.flatMap { Self.readFirstLine(executable: $0, args: ["--version"]) }

        let uvPath = Self.resolveExecutable(
            custom: "",
            candidates: [
                "/opt/homebrew/bin/uv",
                "/usr/local/bin/uv",
                "\(home)/.local/bin/uv",
                "\(home)/ComfyUI-Installs/ComfyUI/standalone-env/bin/uv",
            ],
            commandName: "uv"
        )
        let brewPath = Self.resolveExecutable(
            custom: "",
            candidates: ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"],
            commandName: "brew"
        )

        // MLX engine resolution honoring user preference
        var mlxKind: LocalMLXEnginePreference?
        var mlxPath: String?
        var mlxLabel: String?
        var mlxPython: String?

        let managedPython = "\(venvBin)/python3"
        let managedPythonAlt = "\(venvBin)/python"
        if fm.isExecutableFile(atPath: managedPython) {
            mlxPython = managedPython
        } else if fm.isExecutableFile(atPath: managedPythonAlt) {
            mlxPython = managedPythonAlt
        }

        func findVLLMMLX() -> String? {
            Self.resolveExecutable(
                custom: "",
                candidates: ["\(venvBin)/vllm-mlx", "/opt/homebrew/bin/vllm-mlx", "/usr/local/bin/vllm-mlx", "\(home)/.local/bin/vllm-mlx"],
                commandName: "vllm-mlx"
            )
        }
        func findOMLX() -> String? {
            Self.resolveExecutable(
                custom: "",
                candidates: ["/opt/homebrew/bin/omlx", "/usr/local/bin/omlx", "\(home)/.local/bin/omlx"],
                commandName: "omlx"
            )
        }
        func findMLXLMServer() -> String? {
            Self.resolveExecutable(
                custom: "",
                candidates: ["\(venvBin)/mlx_lm.server", "/opt/homebrew/bin/mlx_lm.server", "/usr/local/bin/mlx_lm.server", "\(home)/.local/bin/mlx_lm.server"],
                commandName: "mlx_lm.server"
            )
        }
        func findMLXVLMServer() -> String? {
            Self.resolveExecutable(
                custom: "",
                candidates: ["\(venvBin)/mlx_vlm.server", "/opt/homebrew/bin/mlx_vlm.server", "/usr/local/bin/mlx_vlm.server", "\(home)/.local/bin/mlx_vlm.server"],
                commandName: "mlx_vlm.server"
            )
        }

        let vlmServerPath = findMLXVLMServer()
        let customMLX = cfg.customMLXExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customMLX.isEmpty, fm.isExecutableFile(atPath: (customMLX as NSString).expandingTildeInPath) {
            let expanded = (customMLX as NSString).expandingTildeInPath
            mlxPath = expanded
            let lower = URL(fileURLWithPath: expanded).lastPathComponent.lowercased()
            if lower.contains("vllm") {
                mlxKind = .vllmMLX
                mlxLabel = "vllm-mlx"
            } else if lower.contains("omlx") {
                mlxKind = .omlx
                mlxLabel = "oMLX"
            } else if lower.contains("mlx_vlm") || lower.contains("mlx-vlm") {
                mlxKind = .mlxLM
                mlxLabel = "mlx-vlm"
            } else {
                mlxKind = .mlxLM
                mlxLabel = "mlx-lm"
            }
        } else {
            let order: [LocalMLXEnginePreference] = switch cfg.preferredMLXEngine {
            case .auto: [.vllmMLX, .omlx, .mlxLM]
            case .vllmMLX: [.vllmMLX, .omlx, .mlxLM]
            case .omlx: [.omlx, .vllmMLX, .mlxLM]
            case .mlxLM: [.mlxLM, .vllmMLX, .omlx]
            }
            for pref in order {
                if pref == .vllmMLX, let p = findVLLMMLX() {
                    mlxKind = .vllmMLX; mlxPath = p; mlxLabel = "vllm-mlx"; break
                }
                if pref == .omlx, let p = findOMLX() {
                    mlxKind = .omlx; mlxPath = p; mlxLabel = "oMLX"; break
                }
                if pref == .mlxLM, let p = findMLXLMServer() {
                    mlxKind = .mlxLM; mlxPath = p; mlxLabel = "mlx-lm"; break
                }
            }
            if mlxPath == nil, let vlm = vlmServerPath {
                mlxKind = .mlxLM
                mlxPath = vlm
                mlxLabel = "mlx-vlm"
            }
        }

        if mlxPython == nil, let scriptPath = mlxPath ?? vlmServerPath {
            mlxPython = Self.parseShebangPython(at: scriptPath)
        }

        let hasVLM: Bool = {
            if vlmServerPath != nil { return true }
            if let py = mlxPython {
                return Self.pythonHasModule(pythonPath: py, moduleName: "mlx_vlm")
            }
            return false
        }()

        return LocalRuntimeStatus(
            llamaServerPath: llamaPath,
            llamaServerVersion: llamaVersion,
            mlxEngineKind: mlxKind,
            mlxExecutablePath: mlxPath,
            mlxEngineLabel: mlxLabel,
            mlxPythonPath: mlxPython,
            mlxVLMServerPath: vlmServerPath,
            hasMLXVLM: hasVLM,
            uvPath: uvPath,
            brewPath: brewPath
        )
    }

    // MARK: - One-Click Install / Repair (User-Triggered)

    func installLlamaCpp() async throws {
        let status = detectRuntimes()
        guard let brew = status.brewPath else {
            throw LocalModelRuntimeError.installFailed(L("未检测到 Homebrew，请先安装 Homebrew 或手动指定 llama-server 路径。"))
        }
        onLogLine?("runtime", "INFO", "Running: \(brew) install llama.cpp")
        let code = try await runStreamingProcess(executable: brew, args: ["install", "llama.cpp"], source: "llama.cpp")
        guard code == 0 else {
            throw LocalModelRuntimeError.installFailed(L("Homebrew 安装 llama.cpp 失败（退出码 %ld），请查看诊断日志。", Int(code)))
        }
    }

    func installMLXEnvironment(includeVLLM: Bool, clearExisting: Bool = false) async throws {
        let status = detectRuntimes()
        guard let uv = status.uvPath else {
            throw LocalModelRuntimeError.installFailed(L("未检测到 uv，请先执行 brew install uv。"))
        }
        let venvURL = Self.managedMLXEnvURL()
        try FileManager.default.createDirectory(at: venvURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var venvArgs = ["venv", venvURL.path]
        if clearExisting {
            venvArgs.append("--clear")
        }
        onLogLine?("runtime", "INFO", "Running: \(uv) \(venvArgs.joined(separator: " "))")
        let venvCode = try await runStreamingProcess(executable: uv, args: venvArgs, source: "mlx-env")
        guard venvCode == 0 else {
            throw LocalModelRuntimeError.installFailed(L("创建 MLX 虚拟环境失败（退出码 %ld）。", Int(venvCode)))
        }

        let pyBin = venvURL.appendingPathComponent("bin/python").path
        var installArgs = ["pip", "install", "--python", pyBin, "-U", "mlx-lm", "mlx-vlm"]
        if includeVLLM {
            installArgs.append("vllm-mlx")
        }
        onLogLine?("runtime", "INFO", "Running: \(uv) \(installArgs.joined(separator: " "))")
        let pipCode = try await runStreamingProcess(executable: uv, args: installArgs, source: "mlx-env")
        if pipCode != 0 && includeVLLM {
            onLogLine?("mlx-env", "WARN", "vllm-mlx install failed (code \(pipCode)), retrying core mlx-lm + mlx-vlm")
            let fallbackArgs = ["pip", "install", "--python", pyBin, "-U", "mlx-lm", "mlx-vlm"]
            let fallbackCode = try await runStreamingProcess(executable: uv, args: fallbackArgs, source: "mlx-env")
            guard fallbackCode == 0 else {
                throw LocalModelRuntimeError.installFailed(L("安装 mlx-lm / mlx-vlm 失败（退出码 %ld）。", Int(fallbackCode)))
            }
            return
        }
        guard pipCode == 0 else {
            throw LocalModelRuntimeError.installFailed(L("安装 MLX 环境失败（退出码 %ld），请查看诊断日志。", Int(pipCode)))
        }
    }

    // MARK: - Worker Lease & Single-Flight Launch

    func currentWorkers() -> [LocalRunningWorker] {
        lock.withLock {
            var updated: [LocalRunningWorker] = []
            for (id, var worker) in workersByModelID {
                guard let proc = processesByModelID[id], proc.isRunning else {
                    processesByModelID.removeValue(forKey: id)
                    workersByModelID.removeValue(forKey: id)
                    continue
                }
                worker.rssBytes = Self.processRSSBytes(pid: worker.pid)
                workersByModelID[id] = worker
                updated.append(worker)
            }
            return updated.sorted { $0.lastUsedAt > $1.lastUsedAt }
        }
    }

    func acquireWorker(for model: LocalInstalledModel, contextLengthOverride: Int? = nil) async throws -> LocalWorkerLease {
        // Fast path: reuse healthy existing worker
        if let existing = lock.withLock({ () -> LocalRunningWorker? in
            guard var w = workersByModelID[model.id],
                  let p = processesByModelID[model.id],
                  p.isRunning else { return nil }
            w.activeRequests += 1
            w.lastUsedAt = Date()
            w.rssBytes = Self.processRSSBytes(pid: w.pid)
            workersByModelID[model.id] = w
            return w
        }) {
            notifyWorkersChanged()
            return buildLease(for: model, worker: existing)
        }

        // Single-flight spawn per modelID
        let task: Task<LocalRunningWorker, Error> = lock.withLock {
            if let inflight = startingTasks[model.id] {
                return inflight
            }
            let created = Task<LocalRunningWorker, Error> {
                try await self.spawnWorker(for: model, contextLengthOverride: contextLengthOverride)
            }
            startingTasks[model.id] = created
            return created
        }

        do {
            let worker = try await task.value
            let leased = lock.withLock { () -> LocalRunningWorker in
                startingTasks.removeValue(forKey: model.id)
                var w = workersByModelID[model.id] ?? worker
                w.activeRequests += 1
                w.lastUsedAt = Date()
                w.rssBytes = Self.processRSSBytes(pid: w.pid)
                workersByModelID[model.id] = w
                return w
            }
            ensureIdleTimerRunning()
            notifyWorkersChanged()
            return buildLease(for: model, worker: leased)
        } catch {
            _ = lock.withLock { startingTasks.removeValue(forKey: model.id) }
            throw error
        }
    }

    func releaseLease(modelID: String, tokensPerSec: Double? = nil) {
        lock.withLock {
            guard var w = workersByModelID[modelID] else { return }
            w.activeRequests = max(0, w.activeRequests - 1)
            w.lastUsedAt = Date()
            if let tps = tokensPerSec, tps > 0 {
                w.lastTokensPerSec = tps
            }
            w.rssBytes = Self.processRSSBytes(pid: w.pid)
            workersByModelID[modelID] = w
        }
        notifyWorkersChanged()
    }

    func preload(model: LocalInstalledModel) async throws -> LocalRunningWorker {
        let lease = try await acquireWorker(for: model)
        releaseLease(modelID: model.id)
        return lease.worker
    }

    @discardableResult
    func unloadWorker(modelID: String) -> Int64 {
        let entry = lock.withLock { () -> (Process?, Int64)? in
            let proc = processesByModelID.removeValue(forKey: modelID)
            let worker = workersByModelID.removeValue(forKey: modelID)
            guard proc != nil || worker != nil else { return nil }
            let rss = worker.map { Self.processRSSBytes(pid: $0.pid) } ?? 0
            return (proc, rss)
        }
        guard let (proc, rss) = entry else { return 0 }
        if let proc {
            Self.terminateGracefully(proc)
        }
        onLogLine?("worker", "INFO", "Unloaded model worker: \(modelID)")
        notifyWorkersChanged()
        return rss
    }

    @discardableResult
    func unloadAllWorkers() -> (count: Int, freedBytes: Int64) {
        let entries = lock.withLock { () -> [(String, Process, Int64)] in
            var list: [(String, Process, Int64)] = []
            for (id, proc) in processesByModelID {
                let rss = workersByModelID[id].map { Self.processRSSBytes(pid: $0.pid) } ?? 0
                list.append((id, proc, rss))
            }
            processesByModelID.removeAll()
            workersByModelID.removeAll()
            return list
        }
        var freed: Int64 = 0
        for (id, proc, rss) in entries {
            Self.terminateGracefully(proc)
            freed += rss
            onLogLine?("worker", "INFO", "Unloaded worker: \(id)")
        }
        if !entries.isEmpty {
            notifyWorkersChanged()
        }
        return (entries.count, freed)
    }

    func handleMemoryPressure(_ level: MemoryPressureResponder.Level) {
        let cfg = currentConfigProvider()
        guard cfg.unloadOnMemoryPressure else { return }
        if level == .critical {
            _ = unloadAllWorkers()
            return
        }
        let idleIDs = lock.withLock {
            workersByModelID.values.filter { $0.activeRequests == 0 }.map(\.modelID)
        }
        for id in idleIDs {
            unloadWorker(modelID: id)
        }
    }

    func shutdownSync() {
        idleTimer?.cancel()
        idleTimer = nil
        let cfg = currentConfigProvider()
        if cfg.stopWorkersOnQuit {
            _ = unloadAllWorkers()
        }
    }

    // MARK: - Spawning Logic

    private func spawnWorker(for model: LocalInstalledModel, contextLengthOverride: Int? = nil) async throws -> LocalRunningWorker {
        let cfg = currentConfigProvider()
        let runtimes = detectRuntimes(config: cfg)

        // Evict other idle workers to protect unified memory from double allocation
        let idleOthers = lock.withLock {
            workersByModelID.values.filter { $0.modelID != model.id && $0.activeRequests == 0 }.map(\.modelID)
        }
        for otherID in idleOthers {
            unloadWorker(modelID: otherID)
        }

        guard let port = Self.allocateFreeLoopbackPort() else {
            throw LocalModelRuntimeError.portAllocationFailed
        }
        let rawCtx = contextLengthOverride ?? cfg.contextLength
        let ctx = max(2048, min(rawCtx, model.contextLength ?? rawCtx))

        let spec = try buildLaunchSpec(
            model: model,
            runtimes: runtimes,
            config: cfg,
            port: port,
            contextLength: ctx
        )

        do {
            return try await launchAndAwaitWorker(model: model, spec: spec, port: port, contextLength: ctx)
        } catch LocalModelRuntimeError.processExited(let code, let tail) {
            let lowerTail = tail.lowercased()
            let canFallbackToVLM = model.backend == .mlx
                && spec.engineLabel != "mlx-vlm"
                && cfg.customMLXExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (runtimes.mlxVLMServerPath != nil || runtimes.hasMLXVLM)
                && (lowerTail.contains("not supported") || lowerTail.contains("mlx_lm.models"))
            guard canFallbackToVLM else {
                throw LocalModelRuntimeError.processExited(code, tail)
            }
            onLogLine?(model.backend.title, "WARN", "\(spec.engineLabel) failed to load \(model.displayName), retrying with mlx-vlm: \(Self.summarizeErrorTail(tail))")
            guard let retryPort = Self.allocateFreeLoopbackPort() else {
                throw LocalModelRuntimeError.portAllocationFailed
            }
            let retrySpec = try buildLaunchSpec(
                model: model,
                runtimes: runtimes,
                config: cfg,
                port: retryPort,
                contextLength: ctx,
                forceMLXVLM: true
            )
            return try await launchAndAwaitWorker(model: model, spec: retrySpec, port: retryPort, contextLength: ctx)
        }
    }

    private func launchAndAwaitWorker(
        model: LocalInstalledModel,
        spec: LocalWorkerLaunchSpec,
        port: Int,
        contextLength: Int
    ) async throws -> LocalRunningWorker {
        onLogLine?(model.backend.title, "INFO", "Spawning \(spec.engineLabel): \(spec.executable) \(spec.args.joined(separator: " "))")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: spec.executable)
        proc.arguments = spec.args
        var env = ProcessInfo.processInfo.environment
        let extraPath = ["/opt/homebrew/bin", "/usr/local/bin", Self.managedMLXEnvURL().appendingPathComponent("bin").path]
        env["PATH"] = (extraPath + [env["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        for (k, v) in spec.environment where env[k] == nil {
            env[k] = v
        }
        proc.environment = env

        let stderrPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardError = stderrPipe
        proc.standardOutput = stdoutPipe

        let modelID = model.id
        let logSource = model.backend.title
        lock.withLock { stderrTails[modelID] = "" }

        let captureOutput: @Sendable (Data) -> Void = { [weak self] data in
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            for line in lines where !line.isEmpty {
                self?.lock.withLock {
                    let existing = self?.stderrTails[modelID] ?? ""
                    let combined = existing.isEmpty ? line : "\(existing)\n\(line)"
                    self?.stderrTails[modelID] = String(combined.suffix(1200))
                }
                self?.onLogLine?(logSource, "INFO", line)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            captureOutput(handle.availableData)
        }
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            captureOutput(handle.availableData)
        }

        proc.terminationHandler = { [weak self] finished in
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            self?.onLogLine?(logSource, "INFO", "Worker exited (\(modelID)) status=\(finished.terminationStatus)")
            self?.lock.withLock {
                if self?.processesByModelID[modelID] === finished {
                    self?.processesByModelID.removeValue(forKey: modelID)
                    self?.workersByModelID.removeValue(forKey: modelID)
                }
            }
            self?.notifyWorkersChanged()
        }

        try proc.run()
        lock.withLock {
            processesByModelID[modelID] = proc
        }

        // Poll health endpoint up to 120s
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            if !proc.isRunning {
                let tail = lock.withLock { stderrTails[modelID] ?? "" }
                _ = lock.withLock { processesByModelID.removeValue(forKey: modelID) }
                throw LocalModelRuntimeError.processExited(proc.terminationStatus, tail)
            }
            for hp in spec.healthPaths {
                let probe = await probeHealth(urlString: "http://127.0.0.1:\(port)\(hp)")
                switch probe {
                case .ready:
                    let now = Date()
                    let worker = LocalRunningWorker(
                        modelID: model.id,
                        displayName: model.displayName,
                        backend: model.backend,
                        engineLabel: spec.engineLabel,
                        pid: proc.processIdentifier,
                        port: port,
                        rssBytes: Self.processRSSBytes(pid: proc.processIdentifier),
                        contextLength: contextLength,
                        activeRequests: 0,
                        startedAt: now,
                        lastUsedAt: now,
                        lastTokensPerSec: nil
                    )
                    lock.withLock {
                        workersByModelID[modelID] = worker
                    }
                    Log.localModel.notice("Worker ready model=\(model.displayName, privacy: .public) engine=\(spec.engineLabel, privacy: .public) port=\(port)")
                    return worker
                case .failed(let reason):
                    Self.terminateGracefully(proc)
                    _ = lock.withLock { processesByModelID.removeValue(forKey: modelID) }
                    throw LocalModelRuntimeError.processExited(1, reason)
                case .notReady:
                    break
                }
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }

        Self.terminateGracefully(proc)
        _ = lock.withLock { processesByModelID.removeValue(forKey: modelID) }
        throw LocalModelRuntimeError.startupTimeout(model.displayName)
    }

    func buildLaunchSpec(
        model: LocalInstalledModel,
        runtimes: LocalRuntimeStatus,
        config: LocalModelConfig = LocalModelConfig(),
        port: Int,
        contextLength: Int,
        forceMLXVLM: Bool = false
    ) throws -> LocalWorkerLaunchSpec {
        switch model.backend {
        case .llamaCpp:
            guard let llama = runtimes.llamaServerPath else {
                throw LocalModelRuntimeError.runtimeMissing(.llamaCpp)
            }
            var args = [
                "--host", "127.0.0.1",
                "--port", String(port),
                "-m", model.canonicalPath,
                "-c", String(contextLength),
                "--jinja",
                "-ngl", "99",
            ]
            if let mmproj = model.mmprojPath, FileManager.default.fileExists(atPath: mmproj) {
                args += ["--mmproj", mmproj]
            }
            return LocalWorkerLaunchSpec(executable: llama, args: args, engineLabel: "llama-server", healthPaths: ["/health"])

        case .mlx:
            let useVLM = forceMLXVLM || Self.shouldPreferMLXVLM(
                model: model,
                runtimes: runtimes,
                customMLXExecutablePath: config.customMLXExecutablePath,
                preferredEngine: config.preferredMLXEngine
            )
            if useVLM {
                let vlmEnv: [String: String] = [
                    "APC_ENABLED": "1",
                    "APC_DISK_MAX_GB": "1.5",
                    "PREFILL_STEP_SIZE": "4096",
                ]
                if let vlmBin = runtimes.mlxVLMServerPath ?? (runtimes.mlxEngineLabel == "mlx-vlm" ? runtimes.mlxExecutablePath : nil) {
                    let args = ["--host", "127.0.0.1", "--port", String(port), "--model", model.canonicalPath]
                    return LocalWorkerLaunchSpec(executable: vlmBin, args: args, engineLabel: "mlx-vlm", healthPaths: ["/health"], environment: vlmEnv)
                }
                if let py = runtimes.mlxPythonPath {
                    let args = ["-m", "mlx_vlm.server", "--host", "127.0.0.1", "--port", String(port), "--model", model.canonicalPath]
                    return LocalWorkerLaunchSpec(executable: py, args: args, engineLabel: "mlx-vlm", healthPaths: ["/health"], environment: vlmEnv)
                }
                throw LocalModelRuntimeError.runtimeMissing(.mlx)
            }

            guard let mlxPath = runtimes.mlxExecutablePath, let kind = runtimes.mlxEngineKind else {
                throw LocalModelRuntimeError.runtimeMissing(.mlx)
            }
            switch kind {
            case .vllmMLX, .auto:
                let execName = URL(fileURLWithPath: mlxPath).lastPathComponent.lowercased()
                let isKnownVLLMMLX = execName == "vllm-mlx"
                let helpText = isKnownVLLMMLX ? "" : cachedHelpOutput(executable: mlxPath)
                let usesServe = isKnownVLLMMLX || helpText.lowercased().contains("serve") || helpText.isEmpty
                if usesServe {
                    var args = ["serve", model.canonicalPath, "--host", "127.0.0.1", "--port", String(port)]
                    if model.supportsTools && (isKnownVLLMMLX || helpText.contains("--enable-auto-tool-choice")) {
                        args += ["--enable-auto-tool-choice", "--tool-call-parser", "auto"]
                    }
                    return LocalWorkerLaunchSpec(executable: mlxPath, args: args, engineLabel: "vllm-mlx", healthPaths: ["/health", "/v1/models"])
                }
                let args = ["--model", model.canonicalPath, "--host", "127.0.0.1", "--port", String(port)]
                return LocalWorkerLaunchSpec(executable: mlxPath, args: args, engineLabel: "vllm-mlx", healthPaths: ["/health", "/v1/models"])

            case .omlx:
                let parentDir = URL(fileURLWithPath: model.canonicalPath).deletingLastPathComponent().path
                let args = ["serve", "--host", "127.0.0.1", "--port", String(port), "--model-dir", parentDir]
                return LocalWorkerLaunchSpec(executable: mlxPath, args: args, engineLabel: "oMLX", healthPaths: ["/health", "/v1/models"])

            case .mlxLM:
                let args = ["--host", "127.0.0.1", "--port", String(port), "--model", model.canonicalPath]
                return LocalWorkerLaunchSpec(executable: mlxPath, args: args, engineLabel: "mlx-lm", healthPaths: ["/health", "/v1/models"])
            }
        }
    }

    static func shouldPreferMLXVLM(
        model: LocalInstalledModel,
        runtimes: LocalRuntimeStatus,
        customMLXExecutablePath: String = "",
        preferredEngine: LocalMLXEnginePreference = .auto
    ) -> Bool {
        guard model.backend == .mlx else { return false }
        let canUseVLM = runtimes.mlxVLMServerPath != nil || runtimes.hasMLXVLM || runtimes.mlxEngineLabel == "mlx-vlm"
        guard canUseVLM else { return false }
        if runtimes.mlxEngineLabel == "mlx-vlm" {
            return true
        }
        if !customMLXExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if preferredEngine == .omlx && runtimes.mlxEngineKind == .omlx {
            return false
        }
        if model.supportsVision {
            return true
        }
        guard let (modelType, architectures) = readModelConfigType(at: model.canonicalPath),
              let sitePackages = findSitePackagesURL(from: runtimes) else {
            return false
        }
        let fm = FileManager.default
        let resolvedLMType = resolveMLXLMMappedType(modelType: modelType, architectures: architectures)
        let lmModelsDir = sitePackages.appendingPathComponent("mlx_lm/models", isDirectory: true)
        let vlmModelsDir = sitePackages.appendingPathComponent("mlx_vlm/models", isDirectory: true)
        let hasLM = modelModuleExists(in: lmModelsDir, candidates: [resolvedLMType, modelType], fm: fm)
        let hasVLM = modelModuleExists(in: vlmModelsDir, candidates: [modelType], fm: fm)
        return !hasLM && hasVLM
    }

    static func evaluateHealthResponse(statusCode: Int, data: Data) -> LocalWorkerHealthProbe {
        guard statusCode == 200 else { return .notReady }
        if !data.isEmpty, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let failures = obj["preload_failures"] as? [String: Any], !failures.isEmpty {
                var detail = "Model preload failed"
                for (key, value) in failures {
                    if let dict = value as? [String: Any],
                       let err = dict["error"] as? String,
                       !err.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        detail = err.trimmingCharacters(in: .whitespacesAndNewlines)
                        break
                    } else if let str = value as? String, !str.isEmpty {
                        detail = str
                        break
                    } else {
                        detail = "\(key): \(value)"
                    }
                }
                return .failed(detail)
            }
            if (obj["preload_in_progress"] as? Bool) == true {
                return .notReady
            }
            if let ready = obj["model_ready"] as? Bool, !ready {
                return .notReady
            }
            if let loaded = obj["model_loaded"] as? Bool, !loaded {
                return .notReady
            }
            if let status = (obj["status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                if ["loading", "starting", "initializing"].contains(status) {
                    return .notReady
                }
                if ["error", "failed", "unhealthy"].contains(status) {
                    let msg = (obj["error"] as? String) ?? (obj["message"] as? String) ?? status
                    return .failed(msg)
                }
            }
        }
        return .ready
    }

    static func summarizeErrorTail(_ tail: String) -> String {
        let lines = tail
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "" }

        let noisePrefixes = [
            "info:",
            "warning:",
            "warnings.warn(",
            "shutting down",
            "application shutdown",
            "finished server process",
        ]
        let errorKeywords = [
            "error:",
            "exception:",
            "valueerror",
            "modulenotfounderror",
            "runtimeerror",
            "importerror",
            "keyerror",
            "out of memory",
            "invalid choice",
            "unrecognized arguments",
            "failed to load",
        ]

        func isNoise(_ lower: String) -> Bool {
            noisePrefixes.contains { lower.hasPrefix($0) }
        }

        for line in lines.reversed() {
            let lower = line.lowercased()
            if isNoise(lower) { continue }
            if errorKeywords.contains(where: { lower.contains($0) }) {
                return line.count > 240 ? String(line.prefix(240)) : line
            }
        }
        if let fallback = lines.reversed().first(where: { !$0.lowercased().hasPrefix("info:") }) {
            return fallback.count > 240 ? String(fallback.prefix(240)) : fallback
        }
        let last = lines.last ?? ""
        return last.count > 240 ? String(last.prefix(240)) : last
    }

    private func buildLease(for model: LocalInstalledModel, worker: LocalRunningWorker) -> LocalWorkerLease {
        let isVLMOrOMLX = worker.engineLabel == "mlx-vlm" || worker.engineLabel == "oMLX"
        let upstreamModel: String
        switch model.backend {
        case .llamaCpp:
            upstreamModel = model.displayName
        case .mlx:
            upstreamModel = (worker.engineLabel == "mlx-lm" || worker.engineLabel == "mlx-vlm" || worker.engineLabel == "vllm-mlx")
                ? model.canonicalPath
                : model.displayName
        }
        return LocalWorkerLease(worker: worker, upstreamModelID: upstreamModel, isOMLXOrVLM: isVLMOrOMLX)
    }

    private func probeHealth(urlString: String) async -> LocalWorkerHealthProbe {
        guard let url = URL(string: urlString) else { return .notReady }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse else { return .notReady }
        return Self.evaluateHealthResponse(statusCode: http.statusCode, data: data)
    }

    private func cachedHelpOutput(executable: String) -> String {
        if let cached = lock.withLock({ helpOutputCache[executable] }) {
            return cached
        }
        let output = Self.readCommandOutput(executable: executable, args: ["--help"], maxBytes: 4096) ?? ""
        lock.withLock {
            helpOutputCache[executable] = output
        }
        return output
    }

    private static func readModelConfigType(at modelPath: String) -> (String, [String])? {
        let configURL = URL(fileURLWithPath: modelPath).appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: configURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let rawType = (obj["model_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ((obj["text_config"] as? [String: Any])?["model_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let modelType = rawType, !modelType.isEmpty else { return nil }
        let architectures = (obj["architectures"] as? [String]) ?? []
        return (modelType, architectures)
    }

    private static func findSitePackagesURL(from runtimes: LocalRuntimeStatus) -> URL? {
        let fm = FileManager.default
        let candidates = [runtimes.mlxPythonPath, runtimes.mlxVLMServerPath, runtimes.mlxExecutablePath].compactMap { $0 }
        for path in candidates {
            let venvRoot = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
            let libDir = venvRoot.appendingPathComponent("lib", isDirectory: true)
            guard let items = try? fm.contentsOfDirectory(at: libDir, includingPropertiesForKeys: nil) else { continue }
            for item in items where item.lastPathComponent.hasPrefix("python") {
                let sp = item.appendingPathComponent("site-packages", isDirectory: true)
                if fm.fileExists(atPath: sp.path) {
                    return sp
                }
            }
        }
        return nil
    }

    private static func resolveMLXLMMappedType(modelType: String, architectures: [String]) -> String {
        for arch in architectures {
            if modelType == "bailing_hybrid" && arch == "BailingMoeV3ForCausalLM" {
                return "bailing_moe_v3"
            }
        }
        let remapping: [String: String] = [
            "mistral": "llama",
            "llava": "mistral3",
            "phi-msft": "phixtral",
            "falcon_mamba": "mamba",
            "joyai_llm_flash": "deepseek_v3",
            "kimi_k2": "deepseek_v3",
            "qwen2_5_vl": "qwen2_vl",
            "minimax_m2": "minimax",
            "iquestcoder": "llama",
            "xverse": "llama",
            "gemma4_unified": "gemma4",
            "deepseek_v41_text": "deepseek_v41",
        ]
        return remapping[modelType] ?? modelType
    }

    private static func modelModuleExists(in modelsDir: URL, candidates: [String], fm: FileManager) -> Bool {
        for raw in candidates where !raw.isEmpty {
            let variants = [raw, raw.replacingOccurrences(of: "-", with: "_")]
            for name in variants {
                if fm.fileExists(atPath: modelsDir.appendingPathComponent("\(name).py").path) {
                    return true
                }
                if fm.fileExists(atPath: modelsDir.appendingPathComponent(name, isDirectory: true).path) {
                    return true
                }
            }
        }
        return false
    }

    private func ensureIdleTimerRunning() {
        lock.withLock {
            guard idleTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + 5, repeating: 5)
            timer.setEventHandler { [weak self] in
                self?.reapIdleWorkersIfNeeded()
            }
            idleTimer = timer
            timer.resume()
        }
    }

    private func reapIdleWorkersIfNeeded() {
        let cfg = currentConfigProvider()
        let now = Date()
        let expired: [String] = lock.withLock {
            guard cfg.idleUnloadEnabled else { return [] }
            let timeout = Double(max(60, cfg.idleTimeoutSeconds))
            return workersByModelID.values.compactMap { w in
                guard w.activeRequests == 0 else { return nil }
                return now.timeIntervalSince(w.lastUsedAt) >= timeout ? w.modelID : nil
            }
        }
        for id in expired {
            onLogLine?("worker", "INFO", "Idle timeout reached, unloading \(id)")
            unloadWorker(modelID: id)
        }
        let hasAny = lock.withLock { !workersByModelID.isEmpty }
        if !hasAny {
            lock.withLock {
                idleTimer?.cancel()
                idleTimer = nil
            }
        }
    }

    private func notifyWorkersChanged() {
        let list = currentWorkers()
        onWorkersChanged?(list)
    }

    // MARK: - Subprocess & System Utilities

    private func runStreamingProcess(executable: String, args: [String], source: String) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(env["PATH"] ?? "/usr/bin:/bin")"
            proc.environment = env

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            let emit: @Sendable (Data) -> Void = { [weak self] data in
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                for line in text.split(whereSeparator: \.isNewline) where !line.isEmpty {
                    self?.onLogLine?(source, "INFO", String(line))
                }
            }
            outPipe.fileHandleForReading.readabilityHandler = { emit($0.availableData) }
            errPipe.fileHandleForReading.readabilityHandler = { emit($0.availableData) }

            proc.terminationHandler = { finished in
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try proc.run()
            } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }

    private static func resolveExecutable(custom: String, candidates: [String], commandName: String) -> String? {
        let fm = FileManager.default
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded = (trimmed as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) { return expanded }
        }
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in envPath.split(separator: ":") {
            let full = "\(dir)/\(commandName)"
            if fm.isExecutableFile(atPath: full) { return full }
        }
        return nil
    }

    private static func readFirstLine(executable: String, args: [String]) -> String? {
        guard let text = readCommandOutput(executable: executable, args: args, maxBytes: 2048) else {
            return nil
        }
        return text.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) }
    }

    private static func readCommandOutput(executable: String, args: [String], maxBytes: Int) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            var collected = Data()
            while true {
                let chunk = pipe.fileHandleForReading.readData(ofLength: 4096)
                if chunk.isEmpty { break }
                if collected.count < maxBytes {
                    let remaining = maxBytes - collected.count
                    collected.append(chunk.prefix(remaining))
                }
            }
            proc.waitUntilExit()
            return String(data: collected, encoding: .utf8)
        } catch {
            return nil
        }
    }

    private static func parseShebangPython(at scriptPath: String) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: scriptPath)) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256),
              let text = String(data: data, encoding: .utf8),
              let firstLine = text.split(whereSeparator: \.isNewline).first,
              firstLine.hasPrefix("#!") else {
            return nil
        }
        let parts = firstLine.dropFirst(2)
            .trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard let first = parts.first else { return nil }
        let fm = FileManager.default
        if URL(fileURLWithPath: first).lastPathComponent == "env", parts.count >= 2 {
            return resolveExecutable(custom: "", candidates: [], commandName: parts[1])
        }
        return fm.isExecutableFile(atPath: first) ? first : nil
    }

    private static func pythonHasModule(pythonPath: String, moduleName: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = ["-c", "import importlib.util, sys; sys.exit(0 if importlib.util.find_spec('\(moduleName)') else 1)"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func allocateFreeLoopbackPort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        guard nameResult == 0 else { return nil }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    static func processRSSBytes(pid: Int32) -> Int64 {
        guard pid > 0 else { return 0 }
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let ret = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size)
        guard ret == size else { return 0 }
        return Int64(info.pti_resident_size)
    }

    private static func terminateGracefully(_ proc: Process) {
        guard proc.isRunning else { return }
        proc.terminate()
        let deadline = Date().addingTimeInterval(1.5)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
        }
    }
}
