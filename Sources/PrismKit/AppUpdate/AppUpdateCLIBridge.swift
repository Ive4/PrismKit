// SPDX-License-Identifier: MIT

import Darwin
import Foundation

enum AppUpdateCLIError: LocalizedError {
    case executableNotFound(String)
    case executionFailed(command: String, exitCode: Int32, stderr: String)
    case timedOut(command: String, seconds: Int)
    case invalidOutput(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .executableNotFound(let tool):
            return L("未检测到 %@，请先安装或指定可执行文件路径。", tool)
        case .executionFailed(let command, let code, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.isEmpty {
                return L("命令执行失败（%ld）：%@", Int(code), command)
            }
            return L("命令执行失败（%ld）：%@", Int(code), detail.components(separatedBy: .newlines).last ?? detail)
        case .timedOut(let command, let seconds):
            return L("命令超时（%ld 秒无输出）：%@", seconds, command)
        case .invalidOutput(let message):
            return L("输出解析失败：%@", message)
        case .cancelled:
            return L("已取消操作")
        }
    }
}

struct AppUpdateCommandOutput: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

/// 封装 Homebrew 与 mise 命令探测、子进程执行、流式日志及 JSON 解析。
actor AppUpdateCLIBridge {
    static let homebrewOfficialInstallCommand = #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#
    static let miseOfficialInstallURL = URL(string: "https://mise.run")!
    static let miseOfficialInstallCommand = "curl -fsSL https://mise.run | sh"
    static let masBrewInstallCommand = "brew install mas"

    private var runningProcesses: [String: Process] = [:]

    // MARK: - 工具链一键安装辅助（纯函数，可安全单测）

    static func validateMiseInstallScript(_ data: Data) -> Bool {
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#!") else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("<!doctype html") || lower.hasPrefix("<html") {
            return false
        }
        return lower.contains("mise")
    }

    static func buildHomebrewLauncherScript() -> String {
        let lines = [
            "#!/bin/bash",
            "clear",
            "echo \"PrismKit: Installing Homebrew (official script)...\"",
            "echo \"\"",
            homebrewOfficialInstallCommand,
            "STATUS=$?",
            "echo \"\"",
            "if [ $STATUS -eq 0 ]; then",
            "  echo \"Homebrew installation finished. Return to PrismKit to detect automatically.\"",
            "else",
            "  echo \"Homebrew installation exited with code $STATUS.\"",
            "fi",
            "echo \"\"",
            "read -r -p \"Press Return to close this window...\" _",
            "",
        ]
        return lines.joined(separator: "\n")
    }

    static func writeHomebrewLauncherScript(
        in directory: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("prismkit-install-homebrew-\(UUID().uuidString).command", isDirectory: false)
        let script = buildHomebrewLauncherScript()
        try script.write(to: url, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    static func masMissingBrewErrorMessage() -> String {
        L("安装 mas 需要先安装 Homebrew")
    }

    func installMise(
        brewPath: String?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        taskKey: String = "install-toolchain-mise",
        onStatus: @escaping @Sendable (String) -> Void,
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> ToolChainAvailability {
        try Task.checkCancellation()
        if let brewPath, !brewPath.isEmpty {
            onStatus(L("正在通过 Homebrew 安装 mise…"))
            onLogLine("\n$ brew install mise\n")
            let output = try await run(
                executablePath: brewPath,
                arguments: ["install", "mise"],
                taskKey: taskKey,
                noAutoUpdate: true,
                inactivityTimeout: 240,
                onLogLine: onLogLine
            )
            guard output.exitCode == 0 else {
                throw AppUpdateCLIError.executionFailed(
                    command: "brew install mise",
                    exitCode: output.exitCode,
                    stderr: output.stderr
                )
            }
        } else {
            onStatus(L("正在下载官方 mise 安装脚本…"))
            onLogLine("\n$ curl -fsSL https://mise.run | sh\n")
            var req = URLRequest(url: Self.miseOfficialInstallURL)
            req.timeoutInterval = 30
            let (data, response) = try await URLSession.shared.data(for: req)
            try Task.checkCancellation()
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw AppUpdateCLIError.executionFailed(
                    command: "GET https://mise.run",
                    exitCode: Int32(http.statusCode),
                    stderr: "HTTP \(http.statusCode)"
                )
            }
            guard Self.validateMiseInstallScript(data) else {
                throw AppUpdateCLIError.invalidOutput(L("mise 安装脚本格式无效，请检查网络或代理设置"))
            }
            let fm = FileManager.default
            let localBin = homeDirectory.appendingPathComponent(".local/bin", isDirectory: true)
            try? fm.createDirectory(at: localBin, withIntermediateDirectories: true)
            let tempScript = fm.temporaryDirectory
                .appendingPathComponent("prismkit-mise-install-\(UUID().uuidString).sh", isDirectory: false)
            try data.write(to: tempScript, options: .atomic)
            defer { try? fm.removeItem(at: tempScript) }

            onStatus(L("正在安装 mise 到 ~/.local/bin…"))
            let output = try await run(
                executablePath: "/bin/sh",
                arguments: [tempScript.path],
                taskKey: taskKey,
                noAutoUpdate: true,
                inactivityTimeout: 240,
                onLogLine: onLogLine
            )
            guard output.exitCode == 0 else {
                throw AppUpdateCLIError.executionFailed(
                    command: "sh mise.run",
                    exitCode: output.exitCode,
                    stderr: output.stderr
                )
            }
        }

        try Task.checkCancellation()
        let avail = await probeMise()
        if avail.isAvailable { return avail }
        throw AppUpdateCLIError.executableNotFound("mise")
    }

    func installMas(
        brewPath: String,
        taskKey: String = "install-toolchain-mas",
        onStatus: @escaping @Sendable (String) -> Void,
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> ToolChainAvailability {
        try Task.checkCancellation()
        onStatus(L("正在通过 Homebrew 安装 mas…"))
        onLogLine("\n$ brew install mas\n")
        let output = try await run(
            executablePath: brewPath,
            arguments: ["install", "mas"],
            taskKey: taskKey,
            noAutoUpdate: true,
            inactivityTimeout: 240,
            onLogLine: onLogLine
        )
        guard output.exitCode == 0 else {
            throw AppUpdateCLIError.executionFailed(
                command: "brew install mas",
                exitCode: output.exitCode,
                stderr: output.stderr
            )
        }
        try Task.checkCancellation()
        let avail = await probeMas()
        if avail.isAvailable { return avail }
        throw AppUpdateCLIError.executableNotFound("mas")
    }

    // MARK: - 路径探测与环境构建

    static func defaultEnvironment(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        noAutoUpdate: Bool = true
    ) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = homeDirectory.path
        let preferredPaths = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/local/sbin",
            "\(home)/.local/bin",
            "\(home)/.local/share/mise/shims",
            "/opt/homebrew/opt/mise/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var merged: [String] = []
        var seen: Set<String> = []
        for entry in preferredPaths + existing where !entry.isEmpty {
            if seen.insert(entry).inserted {
                merged.append(entry)
            }
        }
        env["PATH"] = merged.joined(separator: ":")
        env["HOME"] = home
        env["NONINTERACTIVE"] = "1"
        env["HOMEBREW_NO_COLOR"] = "1"
        env["HOMEBREW_NO_EMOJI"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        if noAutoUpdate {
            env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        } else {
            env.removeValue(forKey: "HOMEBREW_NO_AUTO_UPDATE")
        }
        if env["LANG"] == nil {
            env["LANG"] = "en_US.UTF-8"
        }
        return env
    }

    static func resolveBrewExecutable(
        customPath: String = "",
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let candidates = [
            customPath.trimmingCharacters(in: .whitespacesAndNewlines),
            "/opt/homebrew/bin/brew",
            "/usr/local/bin/brew",
            "\(homeDirectory.path)/.homebrew/bin/brew",
        ]
        return firstExecutable(in: candidates) ?? which("brew", homeDirectory: homeDirectory)
    }

    static func resolveMiseExecutable(
        customPath: String = "",
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let home = homeDirectory.path
        let candidates = [
            customPath.trimmingCharacters(in: .whitespacesAndNewlines),
            "\(home)/.local/bin/mise",
            "/opt/homebrew/bin/mise",
            "/opt/homebrew/opt/mise/bin/mise",
            "/usr/local/bin/mise",
            "/usr/local/opt/mise/bin/mise",
        ]
        return firstExecutable(in: candidates) ?? which("mise", homeDirectory: homeDirectory)
    }

    static func resolveMasExecutable(
        customPath: String = "",
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let candidates = [
            customPath.trimmingCharacters(in: .whitespacesAndNewlines),
            "/opt/homebrew/bin/mas",
            "/usr/local/bin/mas",
        ]
        return firstExecutable(in: candidates) ?? which("mas", homeDirectory: homeDirectory)
    }

    private static func firstExecutable(in paths: [String]) -> String? {
        let fm = FileManager.default
        for raw in paths where !raw.isEmpty {
            let expanded = MoleModuleParsers.expandHomePath(raw)
            if fm.isExecutableFile(atPath: expanded) {
                return expanded
            }
        }
        return nil
    }

    private static func which(_ name: String, homeDirectory: URL) -> String? {
        let pathValue = defaultEnvironment(homeDirectory: homeDirectory)["PATH"] ?? ""
        let fm = FileManager.default
        for dir in pathValue.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    func probeBrew(customPath: String = "") async -> ToolChainAvailability {
        guard let path = Self.resolveBrewExecutable(customPath: customPath) else {
            return .notFound
        }
        do {
            let output = try await run(
                executablePath: path,
                arguments: ["--version"],
                taskKey: "probe-brew",
                noAutoUpdate: true
            )
            guard output.exitCode == 0 else { return .notFound }
            let version = Self.parseBrewVersion(output.stdout) ?? "Homebrew"
            return .available(path: path, version: version)
        } catch {
            return .notFound
        }
    }

    func probeMise(customPath: String = "") async -> ToolChainAvailability {
        guard let path = Self.resolveMiseExecutable(customPath: customPath) else {
            return .notFound
        }
        do {
            let output = try await run(
                executablePath: path,
                arguments: ["--version"],
                taskKey: "probe-mise",
                noAutoUpdate: true,
                inactivityTimeout: 15
            )
            guard output.exitCode == 0 else { return .notFound }
            let version = Self.parseMiseVersion(output.stdout) ?? "mise"
            return .available(path: path, version: version)
        } catch {
            return .notFound
        }
    }

    func probeMas(customPath: String = "") async -> ToolChainAvailability {
        guard let path = Self.resolveMasExecutable(customPath: customPath) else {
            return .notFound
        }
        do {
            let output = try await run(
                executablePath: path,
                arguments: ["version"],
                taskKey: "probe-mas",
                noAutoUpdate: true,
                inactivityTimeout: 15
            )
            guard output.exitCode == 0 else { return .notFound }
            let version = output.stdout
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "mas"
            return .available(path: path, version: version)
        } catch {
            return .notFound
        }
    }

    func fetchMasOutdated(
        masPath: String,
        taskKey: String
    ) async throws -> [MasOutdatedItem] {
        let result = try await run(
            executablePath: masPath,
            arguments: ["outdated"],
            taskKey: taskKey,
            noAutoUpdate: true,
            inactivityTimeout: 90
        )
        guard result.exitCode == 0 else {
            throw AppUpdateCLIError.executionFailed(command: "mas outdated", exitCode: result.exitCode, stderr: result.stderr)
        }
        return Self.parseMasOutdatedOutput(result.stdout)
    }

    // MARK: - Homebrew 数据查询

    func fetchBrewOutdated(
        brewPath: String,
        greedy: Bool,
        taskKey: String,
        onLogLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> [BrewOutdatedItem] {
        var args = ["outdated", "--json=v2"]
        if greedy {
            args.append("--greedy")
        }
        let result = try await run(
            executablePath: brewPath,
            arguments: args,
            taskKey: taskKey,
            noAutoUpdate: true,
            onLogLine: onLogLine
        )
        guard result.exitCode == 0 else {
            throw AppUpdateCLIError.executionFailed(command: "brew \(args.joined(separator: " "))", exitCode: result.exitCode, stderr: result.stderr)
        }
        return try Self.parseBrewOutdatedJSON(result.stdout)
    }

    func fetchBrewInstalledPackages(
        brewPath: String,
        taskKey: String,
        onLogLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> [BrewInstalledPackage] {
        let result = try await run(
            executablePath: brewPath,
            arguments: ["info", "--installed", "--json=v2"],
            taskKey: taskKey,
            noAutoUpdate: true,
            onLogLine: onLogLine
        )
        guard result.exitCode == 0 else {
            throw AppUpdateCLIError.executionFailed(command: "brew info --installed --json=v2", exitCode: result.exitCode, stderr: result.stderr)
        }
        return try Self.parseBrewInstalledJSON(result.stdout)
    }

    func fetchBrewCaskInfo(
        brewPath: String,
        token: String,
        taskKey: String
    ) async throws -> BrewCaskCatalogEntry? {
        let result = try await run(
            executablePath: brewPath,
            arguments: ["info", "--cask", "--json=v2", token],
            taskKey: taskKey,
            noAutoUpdate: true
        )
        guard result.exitCode == 0 else {
            throw AppUpdateCLIError.executionFailed(command: "brew info --cask --json=v2 \(token)", exitCode: result.exitCode, stderr: result.stderr)
        }
        return Self.parseBrewCaskInfoJSON(result.stdout).first
    }

    func fetchBrewReverseDependents(
        brewPath: String,
        formulaName: String,
        taskKey: String
    ) async throws -> [String] {
        let result = try await run(
            executablePath: brewPath,
            arguments: ["uses", "--installed", formulaName],
            taskKey: taskKey,
            noAutoUpdate: true
        )
        guard result.exitCode == 0 else {
            throw AppUpdateCLIError.executionFailed(
                command: "brew uses --installed \(formulaName)",
                exitCode: result.exitCode,
                stderr: result.stderr
            )
        }
        return Self.parseBrewUsesOutput(result.stdout)
    }

    // MARK: - mise 数据查询

    func fetchMiseTools(
        misePath: String,
        includeBump: Bool,
        taskKey: String,
        onLogLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> [MiseToolItem] {
        async let listCall = run(
            executablePath: misePath,
            arguments: ["ls", "--json"],
            taskKey: "\(taskKey)-ls",
            noAutoUpdate: true,
            onLogLine: onLogLine
        )
        let outdatedArgs = includeBump ? ["outdated", "--json", "--bump"] : ["outdated", "--json"]
        async let outdatedCall = run(
            executablePath: misePath,
            arguments: outdatedArgs,
            taskKey: "\(taskKey)-outdated",
            noAutoUpdate: true,
            onLogLine: onLogLine
        )

        let listResult = try await listCall
        guard listResult.exitCode == 0 else {
            throw AppUpdateCLIError.executionFailed(command: "mise ls --json", exitCode: listResult.exitCode, stderr: listResult.stderr)
        }
        let outdatedResult = try await outdatedCall
        let outdatedRaw = outdatedResult.exitCode == 0 ? outdatedResult.stdout : "{}"
        return try Self.parseMiseTools(listJSON: listResult.stdout, outdatedJSON: outdatedRaw)
    }

    // MARK: - 执行写操作（升级 / 同步 / 清理 / 迁移）

    func runStreamingCommand(
        executablePath: String,
        arguments: [String],
        taskKey: String,
        noAutoUpdate: Bool = true,
        inactivityTimeout: TimeInterval? = 180,
        onLogLine: @escaping @Sendable (String) -> Void
    ) async throws -> AppUpdateCommandOutput {
        try await run(
            executablePath: executablePath,
            arguments: arguments,
            taskKey: taskKey,
            noAutoUpdate: noAutoUpdate,
            inactivityTimeout: inactivityTimeout,
            onLogLine: onLogLine
        )
    }

    func cancel(taskKey: String) {
        if let process = runningProcesses[taskKey], process.isRunning {
            Self.terminateWithKillFallback(process)
        }
        runningProcesses.removeValue(forKey: taskKey)
    }

    func cancelMatching(prefix: String) {
        let keys = runningProcesses.keys.filter { $0.hasPrefix(prefix) }
        for key in keys {
            if let process = runningProcesses[key], process.isRunning {
                Self.terminateWithKillFallback(process)
            }
            runningProcesses.removeValue(forKey: key)
        }
    }

    func cancelAll() {
        for (_, process) in runningProcesses where process.isRunning {
            Self.terminateWithKillFallback(process)
        }
        runningProcesses.removeAll()
    }

    private static func terminateWithKillFallback(_ process: Process) {
        let pid = process.processIdentifier
        process.terminate()
        Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if process.isRunning {
                kill(pid, SIGKILL)
            }
        }
    }

    // MARK: - 底层进程执行

    private func run(
        executablePath: String,
        arguments: [String],
        taskKey: String,
        noAutoUpdate: Bool,
        inactivityTimeout: TimeInterval? = 90,
        onLogLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> AppUpdateCommandOutput {
        if Task.isCancelled {
            throw AppUpdateCLIError.cancelled
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.environment = Self.defaultEnvironment(noAutoUpdate: noAutoUpdate)
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let accumulator = OutputAccumulator(onLine: onLogLine)
        let commandLabel = "\((executablePath as NSString).lastPathComponent) \(arguments.joined(separator: " "))"

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                accumulator.appendStdout(text)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                accumulator.appendStderr(text)
            }
        }

        runningProcesses[taskKey] = process

        let watchdogTask: Task<Void, Never>?
        if let timeout = inactivityTimeout, timeout > 0 {
            watchdogTask = Task.detached(priority: .utility) { [weak self] in
                let pollStepNs: UInt64 = timeout < 2 ? 100_000_000 : 1_000_000_000
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: pollStepNs)
                    if Task.isCancelled { break }
                    guard process.isRunning else { break }
                    if accumulator.elapsedSinceLastActivity() >= timeout {
                        accumulator.markTimedOut()
                        await self?.cancel(taskKey: taskKey)
                        break
                    }
                }
            }
        } else {
            watchdogTask = nil
        }

        let resumeGate = OnceResumeGate()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { proc in
                    watchdogTask?.cancel()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil

                    let tailOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    if !tailOut.isEmpty, let text = String(data: tailOut, encoding: .utf8) {
                        accumulator.appendStdout(text)
                    }
                    let tailErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    if !tailErr.isEmpty, let text = String(data: tailErr, encoding: .utf8) {
                        accumulator.appendStderr(text)
                    }

                    Task {
                        await self.clearRunningProcess(taskKey: taskKey, process: proc)
                        let result = accumulator.finish()
                        guard resumeGate.claim() else { return }
                        if result.cancelled {
                            continuation.resume(throwing: AppUpdateCLIError.cancelled)
                        } else if result.timedOut, let timeout = inactivityTimeout {
                            continuation.resume(throwing: AppUpdateCLIError.timedOut(
                                command: commandLabel,
                                seconds: max(1, Int(timeout.rounded()))
                            ))
                        } else {
                            continuation.resume(returning: AppUpdateCommandOutput(
                                exitCode: proc.terminationStatus,
                                stdout: result.stdout,
                                stderr: result.stderr
                            ))
                        }
                    }
                }

                do {
                    try process.run()
                } catch {
                    watchdogTask?.cancel()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    self.clearRunningProcess(taskKey: taskKey, process: process)
                    if resumeGate.claim() {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            watchdogTask?.cancel()
            accumulator.markCancelled()
            Task { await self.cancel(taskKey: taskKey) }
        }
    }

    private func clearRunningProcess(taskKey: String, process: Process) {
        if runningProcesses[taskKey] === process {
            runningProcesses.removeValue(forKey: taskKey)
        }
    }

    // MARK: - 纯函数解析器（供单元测试覆盖）

    static func parseBrewVersion(_ raw: String) -> String? {
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("Homebrew ") {
                return String(trimmed.dropFirst("Homebrew ".count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return raw.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseMiseVersion(_ raw: String) -> String? {
        for line in raw.components(separatedBy: .newlines).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if let firstToken = trimmed.split(separator: " ").first,
               firstToken.first?.isNumber == true {
                return String(firstToken)
            }
        }
        return nil
    }

    static func resolveBrewPrefix(brewPath: String) -> String {
        let std = CleanerByteCalculator.standardizedPath(brewPath)
        let url = URL(fileURLWithPath: std)
        let binDir = url.deletingLastPathComponent()
        if binDir.lastPathComponent == "bin" {
            let prefix = CleanerByteCalculator.standardizedPath(binDir.deletingLastPathComponent().path)
            if !prefix.isEmpty && prefix != "/" {
                return prefix
            }
        }
        return "/opt/homebrew"
    }

    static func resolveBrewInstallPaths(
        for package: BrewInstalledPackage,
        brewPrefix: String,
        fileManager: FileManager = .default
    ) -> [String] {
        let prefix = CleanerByteCalculator.standardizedPath(brewPrefix)
        var candidates: [String] = []
        switch package.kind {
        case .formula:
            let leaf = (package.name as NSString).lastPathComponent
            if !leaf.isEmpty && leaf != "." && leaf != ".." {
                candidates.append("\(prefix)/Cellar/\(leaf)")
            }
        case .cask:
            if !package.name.isEmpty && !package.name.contains("/") && package.name != "." && package.name != ".." {
                candidates.append("\(prefix)/Caskroom/\(package.name)")
            }
            candidates.append(contentsOf: package.appPaths)
        }
        var resolved: [String] = []
        var seen: Set<String> = []
        for raw in candidates {
            let std = CleanerByteCalculator.standardizedPath(raw)
            guard !std.isEmpty, fileManager.fileExists(atPath: std), seen.insert(std).inserted else { continue }
            resolved.append(std)
        }
        return resolved
    }

    static func parseBrewUsesOutput(_ raw: String) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("Warning:"),
                  !trimmed.hasPrefix("Error:")
            else { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    static func lastMeaningfulStderrLine(_ raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let errLine = lines.last(where: { !$0.hasPrefix("Warning:") && !$0.hasPrefix("Report this issue") && !$0.hasPrefix("http") }) {
            return String(errLine.prefix(120))
        }
        return String((lines.last ?? "").prefix(120))
    }

    static func detectsPasswordRequirement(stdout: String, stderr: String) -> Bool {
        let combined = (stdout + "\n" + stderr).lowercased()
        let markers = [
            "sudo: a password is required",
            "password is required",
            "sudo: a terminal is required",
            "requires sudo",
            "need to run this command with sudo",
        ]
        return markers.contains { combined.contains($0) }
    }

    static func parseUpgradeStage(from line: String) -> String? {
        let lower = line.lowercased()
        if lower.contains("==> downloading") || lower.contains("downloading ") {
            return L("下载中…")
        }
        if lower.contains("verifying") {
            return L("校验中…")
        }
        if lower.contains("pouring")
            || lower.contains("==> installing")
            || lower.contains("==> moving")
            || lower.contains("==> upgrading")
            || lower.contains("installing ") {
            return L("安装中…")
        }
        return nil
    }

    static func parseMasOutdatedOutput(_ raw: String) -> [MasOutdatedItem] {
        guard let regex = try? NSRegularExpression(pattern: #"^\s*(\d+)\s+(.+?)\s+\((.+?)\s*->\s*(.+?)\)\s*$"#) else {
            return []
        }
        var items: [MasOutdatedItem] = []
        var seen: Set<String> = []
        for line in raw.components(separatedBy: .newlines) {
            let ns = line as NSString
            guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges == 5 else { continue }
            let appID = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let name = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            let installed = ns.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces)
            let latest = ns.substring(with: match.range(at: 4)).trimmingCharacters(in: .whitespaces)
            guard !appID.isEmpty, !name.isEmpty, seen.insert(appID).inserted else { continue }
            items.append(MasOutdatedItem(appID: appID, name: name, installedVersion: installed, latestVersion: latest))
        }
        return items
    }

    static func parseBrewOutdatedJSON(_ raw: String) throws -> [BrewOutdatedItem] {
        guard let data = extractJSONObjectSlice(from: raw)?.data(using: .utf8) else {
            throw AppUpdateCLIError.invalidOutput("brew outdated JSON")
        }
        let decoded = try JSONDecoder().decode(BrewOutdatedV2Payload.self, from: data)
        var items: [BrewOutdatedItem] = []

        for cask in decoded.casks {
            items.append(BrewOutdatedItem(
                name: cask.name,
                displayName: cask.name,
                kind: .cask,
                installedVersions: cask.installedVersions,
                currentVersion: cask.currentVersion,
                pinned: cask.pinned ?? false,
                pinnedVersion: cask.pinnedVersion
            ))
        }
        for formula in decoded.formulae {
            items.append(BrewOutdatedItem(
                name: formula.name,
                displayName: formula.name,
                kind: .formula,
                installedVersions: formula.installedVersions,
                currentVersion: formula.currentVersion,
                pinned: formula.pinned ?? false,
                pinnedVersion: formula.pinnedVersion
            ))
        }
        return items.sorted { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind == .cask }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    static func parseBrewInstalledJSON(_ raw: String) throws -> [BrewInstalledPackage] {
        guard let data = extractJSONObjectSlice(from: raw)?.data(using: .utf8) else {
            throw AppUpdateCLIError.invalidOutput("brew info --installed JSON")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppUpdateCLIError.invalidOutput("brew info root object")
        }

        var result: [BrewInstalledPackage] = []
        if let casks = root["casks"] as? [[String: Any]] {
            for cask in casks {
                guard let token = cask["token"] as? String, !token.isEmpty else { continue }
                let names = cask["name"] as? [String] ?? []
                let version = cask["version"] as? String ?? ""
                let installed = stringValue(cask["installed"]) ?? version
                let outdated = cask["outdated"] as? Bool ?? false
                let pinned = cask["pinned"] as? Bool ?? false
                let autoUpdates = cask["auto_updates"] as? Bool ?? false
                let tap = cask["tap"] as? String ?? "homebrew/cask"
                let desc = cask["desc"] as? String
                let homepage = cask["homepage"] as? String
                let extracted = extractArtifactsFromBrewInfo(cask["artifacts"])

                result.append(BrewInstalledPackage(
                    name: token,
                    displayName: names.first ?? token,
                    kind: .cask,
                    installedVersion: installed,
                    latestVersion: version,
                    outdated: outdated,
                    pinned: pinned,
                    autoUpdates: autoUpdates,
                    tap: tap,
                    desc: desc,
                    homepage: homepage,
                    appBundleNames: extracted.appNames,
                    appPaths: resolveInstalledAppPaths(bundleNames: extracted.appNames, explicitTargets: extracted.explicitTargets),
                    uninstallBundleIDs: extracted.bundleIDs
                ))
            }
        }

        if let formulae = root["formulae"] as? [[String: Any]] {
            for formula in formulae {
                guard let name = formula["name"] as? String, !name.isEmpty else { continue }
                let versionsObj = formula["versions"] as? [String: Any]
                let latest = versionsObj?["stable"] as? String ?? ""
                let installedArr = formula["installed"] as? [[String: Any]] ?? []
                let installedVer = installedArr.compactMap { $0["version"] as? String }.first ?? latest
                let outdated = formula["outdated"] as? Bool ?? false
                let pinned = formula["pinned"] as? Bool ?? false
                let tap = formula["tap"] as? String ?? "homebrew/core"
                let desc = formula["desc"] as? String
                let homepage = formula["homepage"] as? String

                result.append(BrewInstalledPackage(
                    name: name,
                    displayName: name,
                    kind: .formula,
                    installedVersion: installedVer,
                    latestVersion: latest,
                    outdated: outdated,
                    pinned: pinned,
                    autoUpdates: false,
                    tap: tap,
                    desc: desc,
                    homepage: homepage
                ))
            }
        }

        return result.sorted { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind == .cask }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    static func parseBrewCaskInfoJSON(_ raw: String) -> [BrewCaskCatalogEntry] {
        guard let slice = extractJSONObjectSlice(from: raw),
              let data = slice.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let casks = root["casks"] as? [[String: Any]]
        else { return [] }

        return casks.compactMap { cask in
            guard let token = cask["token"] as? String, !token.isEmpty else { return nil }
            let names = cask["name"] as? [String] ?? [token]
            let desc = cask["desc"] as? String
            let homepage = cask["homepage"] as? String
            let version = cask["version"] as? String ?? ""
            let autoUpdates = cask["auto_updates"] as? Bool ?? false
            let tap = cask["tap"] as? String ?? "homebrew/cask"
            let extracted = extractArtifactsFromBrewInfo(cask["artifacts"])
            return BrewCaskCatalogEntry(
                token: token,
                names: names,
                desc: desc,
                homepage: homepage,
                version: version,
                autoUpdates: autoUpdates,
                tap: tap,
                appBundleNames: extracted.appNames,
                bundleIDs: extracted.bundleIDs
            )
        }
    }

    static func parseMiseTools(listJSON: String, outdatedJSON: String) throws -> [MiseToolItem] {
        guard let listSlice = extractJSONObjectSlice(from: listJSON),
              let listData = listSlice.data(using: .utf8)
        else {
            throw AppUpdateCLIError.invalidOutput("mise ls --json")
        }

        let listedByTool = try JSONDecoder().decode([String: [MiseListEntry]].self, from: listData)

        var outdatedByTool: [String: MiseOutdatedEntry] = [:]
        if let outdatedSlice = extractJSONObjectSlice(from: outdatedJSON),
           let outdatedData = outdatedSlice.data(using: .utf8),
           let decodedOutdated = try? JSONDecoder().decode([String: MiseOutdatedEntry].self, from: outdatedData) {
            outdatedByTool = decodedOutdated
        }

        var items: [MiseToolItem] = []
        for (toolName, entries) in listedByTool {
            let outdated = outdatedByTool[toolName]
            for entry in entries {
                let matchesOutdated: Bool = {
                    guard let outdated else { return false }
                    if let current = outdated.current, !current.isEmpty {
                        return current == entry.version
                    }
                    return entry.active
                }()
                items.append(MiseToolItem(
                    name: toolName,
                    version: entry.version,
                    requestedVersion: entry.requestedVersion ?? outdated?.requested,
                    installPath: entry.installPath,
                    sourceType: entry.source?.type ?? outdated?.source?.type,
                    sourcePath: entry.source?.path ?? outdated?.source?.path,
                    installed: entry.installed ?? true,
                    active: entry.active,
                    broken: entry.broken ?? false,
                    latestVersion: matchesOutdated ? outdated?.latest : nil,
                    bumpVersion: matchesOutdated ? outdated?.bump : nil,
                    isOutdated: matchesOutdated
                ))
            }
        }

        // 补充仅出现在 outdated 中（例如配置里请求了尚未安装或待更新的项）的工具
        let existingNames = Set(items.map(\.name))
        for (toolName, outdated) in outdatedByTool where !existingNames.contains(toolName) {
            items.append(MiseToolItem(
                name: toolName,
                version: outdated.current ?? "—",
                requestedVersion: outdated.requested,
                installPath: nil,
                sourceType: outdated.source?.type,
                sourcePath: outdated.source?.path,
                installed: outdated.current != nil,
                active: true,
                broken: false,
                latestVersion: outdated.latest,
                bumpVersion: outdated.bump,
                isOutdated: true
            ))
        }

        return items.sorted { lhs, rhs in
            if lhs.isOutdated != rhs.isOutdated { return lhs.isOutdated }
            if lhs.name != rhs.name {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            if lhs.active != rhs.active { return lhs.active }
            return lhs.version.localizedStandardCompare(rhs.version) == .orderedDescending
        }
    }

    // MARK: - 辅助工具

    private static func extractJSONObjectSlice(from raw: String) -> String? {
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}"),
              start <= end
        else { return nil }
        return String(raw[start...end])
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let str = value as? String { return str }
        if let num = value as? NSNumber { return num.stringValue }
        return nil
    }

    static func extractArtifactsFromBrewInfo(_ raw: Any?) -> (appNames: [String], explicitTargets: [String], bundleIDs: [String]) {
        guard let artifacts = raw as? [[String: Any]] else { return ([], [], []) }
        var apps: [String] = []
        var explicitTargets: [String] = []
        var bundleIDs: [String] = []

        for entry in artifacts {
            if let appList = entry["app"] as? [Any] {
                var renameTargetName: String?
                for item in appList {
                    if let name = item as? String, name.lowercased().hasSuffix(".app") {
                        apps.append((name as NSString).lastPathComponent)
                    } else if let pair = item as? [Any], !pair.isEmpty {
                        if let opts = pair.last as? [String: Any],
                           let target = opts["target"] as? String,
                           target.lowercased().hasSuffix(".app") {
                            let expanded = MoleModuleParsers.expandHomePath(target)
                            if expanded.hasPrefix("/") {
                                explicitTargets.append(expanded)
                            }
                            let leaf = (expanded as NSString).lastPathComponent
                            apps.append(leaf)
                            renameTargetName = leaf
                        } else if let src = pair.first as? String, src.lowercased().hasSuffix(".app") {
                            apps.append((src as NSString).lastPathComponent)
                        }
                    }
                }
                if let entryTarget = entry["target"] as? String,
                   entryTarget.lowercased().hasSuffix(".app") {
                    let expanded = MoleModuleParsers.expandHomePath(entryTarget)
                    if expanded.hasPrefix("/") {
                        explicitTargets.append(expanded)
                    }
                    if renameTargetName == nil {
                        apps.append((expanded as NSString).lastPathComponent)
                    }
                }
            }
            if let uninstall = entry["uninstall"] as? [[String: Any]] {
                for step in uninstall {
                    collectBundleIDs(from: step["quit"], into: &bundleIDs)
                    collectBundleIDs(from: step["signal"], into: &bundleIDs)
                }
            } else if let uninstall = entry["uninstall"] as? [String: Any] {
                collectBundleIDs(from: uninstall["quit"], into: &bundleIDs)
            }
            if let zap = entry["zap"] as? [[String: Any]] {
                for step in zap {
                    collectBundleIDsFromTrash(step["trash"], into: &bundleIDs)
                }
            }
        }
        return (Array(NSOrderedSet(array: apps)) as? [String] ?? apps,
                Array(NSOrderedSet(array: explicitTargets)) as? [String] ?? explicitTargets,
                Array(NSOrderedSet(array: bundleIDs)) as? [String] ?? bundleIDs)
    }

    private static func collectBundleIDs(from value: Any?, into bundleIDs: inout [String]) {
        if let str = value as? String, !str.isEmpty {
            bundleIDs.append(str)
        } else if let list = value as? [String] {
            for str in list where !str.isEmpty {
                bundleIDs.append(str)
            }
        }
    }

    private static func collectBundleIDsFromTrash(_ value: Any?, into bundleIDs: inout [String]) {
        let paths: [String]
        if let single = value as? String {
            paths = [single]
        } else if let list = value as? [String] {
            paths = list
        } else {
            return
        }
        for rawPath in paths {
            let leaf = (rawPath as NSString).lastPathComponent
            if leaf.hasSuffix(".plist") {
                let candidate = String(leaf.dropLast(".plist".count))
                if candidate.contains(".") && !candidate.contains("*") {
                    bundleIDs.append(candidate)
                }
            } else if leaf.hasSuffix(".savedState") {
                let candidate = String(leaf.dropLast(".savedState".count))
                if candidate.contains(".") && !candidate.contains("*") {
                    bundleIDs.append(candidate)
                }
            }
        }
    }

    static func resolveInstalledAppPaths(
        bundleNames: [String],
        explicitTargets: [String] = [],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String] {
        let fm = FileManager.default
        let roots = [
            "/Applications",
            homeDirectory.appendingPathComponent("Applications").path,
            "/Applications/Utilities",
        ]
        var resolved: [String] = []
        var seen: Set<String> = []
        for rawTarget in explicitTargets {
            let expanded = MoleModuleParsers.expandHomePath(rawTarget)
            if fm.fileExists(atPath: expanded) {
                let std = CleanerByteCalculator.standardizedPath(expanded)
                if seen.insert(std).inserted {
                    resolved.append(std)
                }
            }
        }
        for name in bundleNames {
            for root in roots {
                let path = "\(root)/\(name)"
                if fm.fileExists(atPath: path) {
                    let std = CleanerByteCalculator.standardizedPath(path)
                    if seen.insert(std).inserted {
                        resolved.append(std)
                    }
                }
            }
        }
        return resolved
    }
}

// MARK: - Codable DTOs

private struct BrewOutdatedV2Payload: Decodable {
    struct Entry: Decodable {
        let name: String
        let installedVersions: [String]
        let currentVersion: String
        let pinned: Bool?
        let pinnedVersion: String?

        enum CodingKeys: String, CodingKey {
            case name
            case installedVersions = "installed_versions"
            case currentVersion = "current_version"
            case pinned
            case pinnedVersion = "pinned_version"
        }
    }

    let formulae: [Entry]
    let casks: [Entry]
}

private struct MiseListEntry: Decodable {
    struct Source: Decodable {
        let type: String?
        let path: String?
    }

    let version: String
    let requestedVersion: String?
    let installPath: String?
    let source: Source?
    let installed: Bool?
    let active: Bool
    let broken: Bool?

    enum CodingKeys: String, CodingKey {
        case version
        case requestedVersion = "requested_version"
        case installPath = "install_path"
        case source
        case installed
        case active
        case broken
    }
}

private struct MiseOutdatedEntry: Decodable {
    struct Source: Decodable {
        let type: String?
        let path: String?
    }

    let name: String?
    let requested: String?
    let current: String?
    let bump: String?
    let latest: String?
    let source: Source?
}

private final class OnceResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if resumed { return false }
        resumed = true
        return true
    }
}

private final class OutputAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutBuffer = ""
    private var stderrBuffer = ""
    private var cancelled = false
    private var timedOut = false
    private var lastActivityUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)?) {
        self.onLine = onLine
    }

    func elapsedSinceLastActivity() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return ProcessInfo.processInfo.systemUptime - lastActivityUptime
    }

    func markCancelled() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func markTimedOut() {
        lock.lock()
        timedOut = true
        lock.unlock()
    }

    func appendStdout(_ chunk: String) {
        lock.lock()
        stdoutBuffer.append(chunk)
        lastActivityUptime = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        onLine?(chunk)
    }

    func appendStderr(_ chunk: String) {
        lock.lock()
        stderrBuffer.append(chunk)
        lastActivityUptime = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        onLine?(chunk)
    }

    func finish() -> (stdout: String, stderr: String, cancelled: Bool, timedOut: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (stdoutBuffer, stderrBuffer, cancelled, timedOut)
    }
}
