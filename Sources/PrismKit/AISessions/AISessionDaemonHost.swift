// SPDX-License-Identifier: MIT

import AppKit
import Combine
import Darwin
import Foundation

/// PrismKit.app 的轻量级 AI 会话外壳控制器。
/// 负责托管内嵌的 Go `prism-node` / `prism-node-ui` 子进程，并通过本地回环 HTTP 网关通信。
@MainActor
final class AISessionShellController: ObservableObject {
    static private(set) var isInstantiated = false
    static let shared: AISessionShellController = {
        isInstantiated = true
        return AISessionShellController()
    }()

    static let cliFlag = "--sessions-cli"

    @Published var daemonRunning: Bool = false
    @Published var roleMode: AISessionRoleMode = .multiMaster
    @Published var sessionCount: Int = 0
    @Published var pairedNodeCount: Int = 0
    @Published var onlineNodeCount: Int = 0
    @Published var toolStats: [AISessionToolStat] = []
    @Published var isSyncing: Bool = false
    @Published var lastError: String? = nil
    @Published var uiCapable: Bool = false
    @Published var gatewayBoundPort: Int = AISessionConfig.defaultGatewayPort
    @Published var cliInstalled: Bool = false
    @Published var skillInstalled: Bool = false
    @Published var helperAvailable: Bool = false
    @Published var uiHelperAvailable: Bool = false
    @Published var toast: AISessionToast? = nil

    private let configBox: Locked<AISessionConfig>
    private let processBox = Locked<Process?>(nil)
    private let intentionalStopBox = Locked<Bool>(false)
    private var started = false
    private var pollTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?

    var currentConfig: AISessionConfig { configBox.get() }

    init(config: AISessionConfig = ConfigStore.shared.config.aiSessions) {
        let clamped = config.clampedPorts()
        self.configBox = Locked(clamped)
        self.roleMode = clamped.roleMode
        self.gatewayBoundPort = clamped.gatewayPort
        refreshInstallStatus()
    }

    // MARK: - CLI Pass-through (called before NSApplication startup)

    nonisolated static func isCLIInvocation(_ args: [String]) -> Bool {
        if args.contains(cliFlag) { return true }
        if let first = args.first, URL(fileURLWithPath: first).lastPathComponent == "prism-sessions" {
            return true
        }
        return false
    }

    nonisolated static func normalizedCLIArguments(_ args: [String]) -> [String] {
        var rest = Array(args.dropFirst())
        if let idx = rest.firstIndex(of: cliFlag) {
            rest.remove(at: idx)
        }
        return rest
    }

    nonisolated static func runCLI(_ args: [String] = CommandLine.arguments) -> Never {
        guard let binaryURL = AISessionShellPaths.resolveHelper(named: AISessionShellPaths.daemonBinaryName) else {
            fputs("prism-sessions: bundled prism-node helper binary not found.\n", stderr)
            exit(127)
        }
        let forwarded = ["sessions"] + normalizedCLIArguments(args)
        let fullArgs = [binaryURL.path] + forwarded
        var cArgs: [UnsafeMutablePointer<CChar>?] = fullArgs.map { strdup($0) }
        cArgs.append(nil)
        cArgs.withUnsafeBufferPointer { buf in
            _ = Darwin.execv(binaryURL.path, buf.baseAddress)
        }
        let errNo = errno
        for ptr in cArgs { if let ptr { free(ptr) } }
        let errText = String(cString: strerror(errNo))
        fputs("prism-sessions: failed to exec \(binaryURL.path): \(errText)\n", stderr)
        exit(127)
    }

    // MARK: - Lifecycle

    func startIfNeeded() {
        let cfg = configBox.get()
        refreshInstallStatus()
        guard cfg.enabled else { return }
        if started && isManagedProcessRunning {
            Task { [weak self] in await self?.refreshStatus() }
            return
        }
        started = true
        roleMode = cfg.roleMode
        gatewayBoundPort = cfg.gatewayPort
        launchDaemonProcess(for: cfg)
        startPollingLoop()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            await self?.refreshStatus()
        }
    }

    func applyConfig(_ config: AISessionConfig) {
        let clamped = config.clampedPorts()
        let previous = configBox.get()
        configBox.set(clamped)
        roleMode = clamped.roleMode
        gatewayBoundPort = clamped.gatewayPort

        if !clamped.enabled {
            started = false
            pollTask?.cancel()
            pollTask = nil
            terminateDaemonSync()
            daemonRunning = false
            isSyncing = false
            uiCapable = false
            lastError = nil
            return
        }

        let needsRestart =
            previous.roleMode != clamped.roleMode ||
            previous.gatewayPort != clamped.gatewayPort ||
            previous.workerPort != clamped.workerPort ||
            !previous.enabled

        if needsRestart && (started || isManagedProcessRunning) {
            restartDaemon()
        } else if !started {
            startIfNeeded()
        }
    }

    func restartDaemon() {
        let cfg = configBox.get()
        guard cfg.enabled else { return }
        terminateDaemonSync()
        daemonRunning = false
        uiCapable = false
        lastError = nil
        started = true
        launchDaemonProcess(for: cfg)
        startPollingLoop()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            await self?.refreshStatus()
            guard let self else { return }
            if self.daemonRunning {
                self.showToast(L("已重启 PrismNode 核心服务"), symbol: "arrow.clockwise.circle.fill")
            }
        }
    }

    func shutdownSync() {
        started = false
        pollTask?.cancel()
        pollTask = nil
        toastClearTask?.cancel()
        toastClearTask = nil
        terminateDaemonSync()
        daemonRunning = false
        uiCapable = false
        isSyncing = false
    }

    // MARK: - Process Management

    private var isManagedProcessRunning: Bool {
        processBox.withLock { $0?.isRunning == true }
    }

    private func launchDaemonProcess(for config: AISessionConfig) {
        if isManagedProcessRunning { return }
        refreshInstallStatus()

        let uiURL = AISessionShellPaths.resolveHelper(named: AISessionShellPaths.uiBinaryName)
        let daemonURL = AISessionShellPaths.resolveHelper(named: AISessionShellPaths.daemonBinaryName)

        let executableURL: URL
        let arguments: [String]
        let isUICapableBinary: Bool

        if let uiURL {
            executableURL = uiURL
            arguments = ["--daemon", "--managed-by-prismkit"]
            isUICapableBinary = true
        } else if let daemonURL {
            executableURL = daemonURL
            arguments = [
                "daemon",
                "--role", config.roleMode.rawValue,
                "--gateway-port", String(config.gatewayPort),
                "--port", String(config.workerPort),
            ]
            isUICapableBinary = false
        } else {
            daemonRunning = false
            uiCapable = false
            lastError = L("未找到内嵌的 prism-node 核心程序，请在开发环境中编译或安装后重试。")
            Log.sync.warning("PrismNode helper binary not found in bundle or standard paths")
            return
        }

        let proc = Process()
        proc.executableURL = executableURL
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PRISMNODE_ROLE"] = config.roleMode.rawValue
        env["PRISMNODE_GATEWAY_PORT"] = String(config.gatewayPort)
        env["PRISMNODE_WORKER_PORT"] = String(config.workerPort)
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        intentionalStopBox.set(false)
        proc.terminationHandler = { [weak self] exited in
            guard let self else { return }
            let wasIntentional = self.intentionalStopBox.get()
            self.processBox.update { current in
                if current === exited { current = nil }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.daemonRunning = false
                self.uiCapable = false
                if !wasIntentional && self.configBox.get().enabled && exited.terminationStatus != 0 {
                    self.lastError = L("PrismNode 核心服务异常退出（退出码 %ld）", Int(exited.terminationStatus))
                    Log.sync.error("PrismNode daemon exited unexpectedly with code \(exited.terminationStatus, privacy: .public)")
                }
            }
        }

        do {
            try proc.run()
            processBox.set(proc)
            daemonRunning = true
            uiCapable = isUICapableBinary
            lastError = nil
            Log.sync.info("Started PrismNode helper: \(executableURL.lastPathComponent, privacy: .public) pid=\(proc.processIdentifier, privacy: .public)")
        } catch {
            processBox.set(nil)
            daemonRunning = false
            uiCapable = false
            lastError = L("无法启动 PrismNode 核心服务：%@", error.localizedDescription)
            Log.sync.error("Failed to launch PrismNode helper: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func terminateDaemonSync() {
        intentionalStopBox.set(true)
        let proc: Process? = processBox.update { current in
            let existing = current
            current = nil
            return existing
        }
        guard let proc, proc.isRunning else { return }
        proc.terminate()
        let deadline = Date().addingTimeInterval(1.5)
        while proc.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
            let killDeadline = Date().addingTimeInterval(0.3)
            while proc.isRunning && Date() < killDeadline {
                usleep(20_000)
            }
        }
    }

    private func startPollingLoop() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self else { break }
                if self.configBox.get().enabled {
                    await self.refreshStatus()
                }
            }
        }
    }

    // MARK: - Loopback Gateway Client

    func refreshStatus() async {
        let cfg = configBox.get()
        refreshInstallStatus()
        guard cfg.enabled else {
            daemonRunning = false
            return
        }

        if cfg.roleMode == .node {
            // Node 模式仅监听 Worker 端口（不启动 127.0.0.1 检索网关）
            let workerAlive = await probeWorkerHealth(port: cfg.workerPort)
            daemonRunning = workerAlive || isManagedProcessRunning
            roleMode = .node
            gatewayBoundPort = cfg.gatewayPort
            if daemonRunning {
                lastError = nil
            }
            return
        }

        let port = cfg.gatewayPort
        guard let statusResult = await loopbackRequest(port: port, method: "GET", path: "/v1/sessions/status", timeout: 3.0) else {
            daemonRunning = isManagedProcessRunning
            if !daemonRunning && helperAvailable {
                lastError = L("无法连接到本地检索网关（127.0.0.1:%ld）", port)
            }
            return
        }

        guard (200..<300).contains(statusResult.statusCode) else {
            daemonRunning = isManagedProcessRunning
            lastError = L("本地网关返回异常状态（HTTP %ld）", statusResult.statusCode)
            return
        }

        if let dto = try? JSONDecoder().decode(AISessionGatewayStatusDTO.self, from: statusResult.data) {
            daemonRunning = true
            roleMode = dto.roleMode
            sessionCount = dto.sessionCount
            pairedNodeCount = dto.pairedNodeCount
            onlineNodeCount = dto.onlineNodeCount
            toolStats = dto.toolStats
            gatewayBoundPort = dto.gatewayPort > 0 ? dto.gatewayPort : port
            if dto.uiCapable {
                uiCapable = true
            }
            lastError = nil
        } else {
            daemonRunning = true
            gatewayBoundPort = port
            lastError = nil
        }

        if let healthResult = await loopbackRequest(port: port, method: "GET", path: "/v1/control/health", timeout: 2.0),
           (200..<300).contains(healthResult.statusCode),
           let health = try? JSONDecoder().decode(AISessionControlHealthDTO.self, from: healthResult.data),
           health.ok {
            uiCapable = health.uiCapable
            roleMode = health.roleMode
        }
    }

    func syncNow() async {
        let cfg = configBox.get()
        guard cfg.enabled else { return }
        if !isManagedProcessRunning && !daemonRunning {
            startIfNeeded()
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        guard cfg.roleMode != .node else {
            await refreshStatus()
            showToast(L("子节点模式仅响应主控拉取，无需主动汇总同步"), symbol: "info.circle")
            return
        }

        isSyncing = true
        defer { isSyncing = false }

        let port = gatewayBoundPort > 0 ? gatewayBoundPort : cfg.gatewayPort
        guard let res = await loopbackRequest(port: port, method: "POST", path: "/v1/sessions/sync", timeout: 20.0) else {
            let msg = L("同步失败：无法连接本地网关 127.0.0.1:%ld", port)
            lastError = msg
            showToast(msg, symbol: "exclamationmark.triangle.fill", isError: true)
            return
        }

        if (200..<300).contains(res.statusCode) {
            lastError = nil
            await refreshStatus()
            showToast(L("已同步 %ld 条会话", sessionCount), symbol: "checkmark.circle.fill")
        } else {
            let msg = L("同步失败（HTTP %ld）", res.statusCode)
            lastError = msg
            showToast(msg, symbol: "exclamationmark.triangle.fill", isError: true)
        }
    }

    // MARK: - Actions

    func openWorkbench() {
        let cfg = configBox.get()
        guard cfg.enabled else { return }

        Task { [weak self] in
            guard let self else { return }
            let port = self.gatewayBoundPort > 0 ? self.gatewayBoundPort : cfg.gatewayPort
            if self.daemonRunning {
                if let res = await self.loopbackRequest(port: port, method: "POST", path: "/v1/control/open-ui", timeout: 2.5),
                   (200..<300).contains(res.statusCode) {
                    return
                }
            }

            if let uiURL = AISessionShellPaths.resolveHelper(named: AISessionShellPaths.uiBinaryName) {
                let proc = Process()
                proc.executableURL = uiURL
                proc.arguments = []
                var env = ProcessInfo.processInfo.environment
                env["PRISMNODE_ROLE"] = cfg.roleMode.rawValue
                env["PRISMNODE_GATEWAY_PORT"] = String(cfg.gatewayPort)
                env["PRISMNODE_WORKER_PORT"] = String(cfg.workerPort)
                proc.environment = env
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                    return
                } catch {
                    let msg = L("无法启动工作台程序：%@", error.localizedDescription)
                    self.lastError = msg
                    self.showToast(msg, symbol: "exclamationmark.triangle.fill", isError: true)
                    return
                }
            }

            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = L("尚未内置 AI 会话工作台组件")
            alert.informativeText = L("当前构建未包含 prism-node-ui 桌面工作台二进制（开发模式或缺少 Go 1.27+ 构建环境）。您仍可通过本地网关与 prism-sessions CLI 检索会话，或在完整编译后重新打开。")
            alert.addButton(withTitle: L("好的"))
            alert.runModal()
        }
    }

    func installCLIAndSkill() {
        guard let daemonURL = AISessionShellPaths.resolveHelper(named: AISessionShellPaths.daemonBinaryName) else {
            let msg = L("未找到内嵌的 prism-node 核心程序，无法安装 CLI 与 Skill。")
            lastError = msg
            showToast(msg, symbol: "exclamationmark.triangle.fill", isError: true)
            return
        }

        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
                do {
                    try Self.runHelperCommandSync(executable: daemonURL, arguments: ["install-cli"])
                    try Self.runHelperCommandSync(executable: daemonURL, arguments: ["install-skill"])
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            self.refreshInstallStatus()
            switch outcome {
            case .success:
                self.lastError = nil
                self.showToast(L("已安装 prism-sessions CLI 与 Skill。"), symbol: "terminal")
            case .failure(let error):
                let msg = L("安装 CLI 与 Skill 失败：%@", error.localizedDescription)
                self.lastError = msg
                self.showToast(msg, symbol: "exclamationmark.triangle.fill", isError: true)
            }
        }
    }

    func openDataDirectory() {
        let dir = AISessionShellPaths.defaultDataDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    func refreshInstallStatus() {
        let fm = FileManager.default
        helperAvailable = AISessionShellPaths.resolveHelper(named: AISessionShellPaths.daemonBinaryName, fileManager: fm) != nil
        uiHelperAvailable = AISessionShellPaths.resolveHelper(named: AISessionShellPaths.uiBinaryName, fileManager: fm) != nil
        cliInstalled = fm.isExecutableFile(atPath: AISessionShellPaths.cliWrapperURL().path)
        skillInstalled = AISessionShellPaths.skillCandidateURLs().contains { fm.fileExists(atPath: $0.path) }
    }

    func showToast(_ message: String, symbol: String = "checkmark.circle", isError: Bool = false) {
        toast = AISessionToast(message: message, symbol: symbol, isError: isError)
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: - Private HTTP & Subprocess Helpers

    private func probeWorkerHealth(port: Int) async -> Bool {
        guard let res = await loopbackRequest(port: port, method: "GET", path: "/v1/health", timeout: 2.0) else {
            return false
        }
        return (200..<300).contains(res.statusCode)
    }

    private func loopbackRequest(
        port: Int,
        method: String,
        path: String,
        timeout: TimeInterval
    ) async -> (statusCode: Int, data: Data)? {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout

        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = timeout
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { return nil }
            return (http.statusCode, data)
        } catch {
            return nil
        }
    }

    nonisolated private static func runHelperCommandSync(executable: URL, arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = arguments
        let stderrPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = stderrPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = errText.isEmpty ? "exit \(proc.terminationStatus)" : errText
            throw NSError(domain: "AISessionShell", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: detail])
        }
    }
}
