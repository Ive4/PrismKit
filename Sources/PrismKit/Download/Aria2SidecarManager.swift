// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import Security

enum Aria2BinarySource: String, Equatable, Sendable {
    case custom
    case managed
    case localBin
    case homebrew
    case systemPath

    var title: String {
        switch self {
        case .custom: L("自定义路径")
        case .managed: L("PrismKit 托管引擎")
        case .localBin: "~/.local/bin"
        case .homebrew: "Homebrew"
        case .systemPath: "PATH"
        }
    }
}

struct Aria2DetectedBinary: Equatable, Sendable {
    let path: String
    let version: String
    let source: Aria2BinarySource
}

struct Aria2RPCEndpoint: Equatable, Sendable {
    let port: Int
    let secret: String
    let pid: Int
    let version: String
    let binaryPath: String

    var rpcURL: String { "http://127.0.0.1:\(port)/jsonrpc" }
}

struct Aria2GlobalStat: Equatable, Sendable {
    let activeCount: Int
    let waitingCount: Int
    let stoppedCount: Int
    let downloadSpeedBytes: Int64
}

struct Aria2TaskSnapshot: Equatable, Sendable {
    let gid: String
    let status: String
    let totalLength: Int64
    let completedLength: Int64
    let downloadSpeed: Int64
    let connections: Int
    let bitfield: String?
    let numPieces: Int
    let errorCode: String?
    let errorMessage: String?
    let filePaths: [String]
    var followedBy: [String] = []
    var btName: String? = nil
    var numSeeders: Int = 0
    var uploadSpeed: Int64 = 0
    var completedFileCount: Int = 0
}

struct Aria2URIOptions: Sendable {
    let directory: URL
    let filename: String?
    let split: Int
    let maxConnectionsPerServer: Int
    let minSplitSize: String
    var checksumSHA256: String?
    var httpProxy: String?
    var continueDownload: Bool = true
    var allowOverwrite: Bool = true
    var autoFileRenaming: Bool = false
    var headers: [String: String] = [:]
}

enum Aria2SidecarError: LocalizedError, Equatable, Sendable {
    case binaryNotFound
    case socks5Unsupported(String)
    case startFailed(String)
    case rpcFailed(String)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            L("未检测到可用的 aria2c（需 >= 1.35.0 且含 HTTPS 与 Message Digest）。")
        case .socks5Unsupported(let proxy):
            L("检测到仅配置了 SOCKS5 代理（%@），aria2c 暂不支持，将自动回退原生下载。", proxy)
        case .startFailed(let detail):
            L("aria2c 启动失败：%@", detail)
        case .rpcFailed(let detail):
            L("aria2c 通信失败：%@", detail)
        }
    }
}

final class Aria2SidecarManager: @unchecked Sendable {
    private let lock = NSLock()
    private let session: URLSession
    private let baseDirectory: URL
    private let probeTimeoutSeconds: TimeInterval

    private var process: Process?
    private var endpoint: Aria2RPCEndpoint?
    private var confFileURL: URL?
    private var lockFileURL: URL?
    private var idleTimer: DispatchSourceTimer?
    private var lastIdleCheckActive = true
    private var idleSince: Date?

    var onEndpointStarted: (@Sendable (Aria2RPCEndpoint) -> Void)?
    var onBeforeShutdown: (@Sendable () -> Void)?
    var onEndpointStopped: (@Sendable () -> Void)?

    init(
        baseDirectory: URL? = nil,
        probeTimeoutSeconds: TimeInterval = 5.0
    ) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseDirectory = appSupport.appendingPathComponent("PrismKit", isDirectory: true)
        }
        self.probeTimeoutSeconds = probeTimeoutSeconds

        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:] // Never proxy 127.0.0.1 RPC traffic.
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        idleTimer?.cancel()
        session.invalidateAndCancel()
    }

    var currentEndpoint: Aria2RPCEndpoint? {
        lock.withLock {
            guard let ep = endpoint, let proc = process, proc.isRunning else {
                return nil
            }
            return ep
        }
    }

    var sessionFileURL: URL {
        baseDirectory.appendingPathComponent("data/aria2.session", isDirectory: false)
    }

    var runDirectoryURL: URL {
        baseDirectory.appendingPathComponent("run", isDirectory: true)
    }

    // MARK: - 5-Layer Binary Detection & Version Parsing

    static func candidatePaths(
        customPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appSupportBase: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [(path: String, source: Aria2BinarySource)] {
        var list: [(String, Aria2BinarySource)] = []
        let trimmed = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded: String
            if trimmed == "~" {
                expanded = homeDirectory.path
            } else if trimmed.hasPrefix("~/") {
                expanded = homeDirectory.appendingPathComponent(String(trimmed.dropFirst(2))).path
            } else {
                expanded = trimmed
            }
            list.append((expanded, .custom))
        }
        let base = appSupportBase ?? homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
        list.append((base.appendingPathComponent("PrismKit/bin/aria2c").path, .managed))
        list.append((homeDirectory.appendingPathComponent(".local/bin/aria2c").path, .localBin))
        list.append(("/opt/homebrew/bin/aria2c", .homebrew))
        list.append(("/usr/local/bin/aria2c", .homebrew))
        if let pathEnv = environment["PATH"] {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                list.append((URL(fileURLWithPath: String(dir)).appendingPathComponent("aria2c").path, .systemPath))
            }
        }
        return list
    }

    static func parseVersionOutput(_ output: String) -> (version: String, hasHTTPS: Bool, hasMessageDigest: Bool)? {
        guard let regex = try? NSRegularExpression(pattern: "(?i)aria2\\s+(?:version|\u{7248}\u{672C})\\s+([0-9]+\\.[0-9]+\\.[0-9]+)"),
              let match = regex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
              let range = Range(match.range(at: 1), in: output) else {
            return nil
        }
        let version = String(output[range])
        let lower = output.lowercased()
        let hasHTTPS = lower.contains("https")
        let hasDigest = lower.contains("message digest")
        return (version, hasHTTPS, hasDigest)
    }

    static func isSupportedVersion(_ version: String, hasHTTPS: Bool, hasMessageDigest: Bool) -> Bool {
        guard hasHTTPS, hasMessageDigest else { return false }
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return false }
        return parts[0] > 1 || (parts[0] == 1 && parts[1] >= 35)
    }

    static func probeBinary(at path: String, timeoutSeconds: TimeInterval = 5.0) -> String? {
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = ["--version"]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        env["LANG"] = "C"
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()

        let exited = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exited.signal() }
        do {
            try proc.run()
        } catch {
            return nil
        }
        if exited.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            proc.terminate()
            return nil
        }
        guard proc.terminationStatus == 0 else { return nil }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8),
              let parsed = parseVersionOutput(text),
              isSupportedVersion(parsed.version, hasHTTPS: parsed.hasHTTPS, hasMessageDigest: parsed.hasMessageDigest) else {
            return nil
        }
        return parsed.version
    }

    static func detectBinary(
        customPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appSupportBase: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: ((String) -> Bool)? = nil,
        versionProbe: ((String) -> String?)? = nil
    ) -> Aria2DetectedBinary? {
        for (path, source) in candidatePaths(
            customPath: customPath,
            homeDirectory: homeDirectory,
            appSupportBase: appSupportBase,
            environment: environment
        ) {
            let exists = isExecutable?(path) ?? FileManager.default.isExecutableFile(atPath: path)
            guard exists else { continue }
            let version = versionProbe?(path) ?? probeBinary(at: path)
            if let version {
                return Aria2DetectedBinary(path: path, version: version, source: source)
            }
        }
        return nil
    }

    // MARK: - Ephemeral Secure Lifecycle

    static func generateSecretHex() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func pickEphemeralLoopbackPort() throws -> Int {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw Aria2SidecarError.startFailed("socket errno \(errno)")
        }
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            throw Aria2SidecarError.startFailed("bind errno \(errno)")
        }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        guard nameRes == 0 else {
            throw Aria2SidecarError.startFailed("getsockname errno \(errno)")
        }
        return max(1024, Int(UInt16(bigEndian: addr.sin_port)))
    }

    static func writeOwnerOnlyFile(at url: URL, contents: Data) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_TRUNC, mode_t(0o600))
        guard fd >= 0 else {
            throw Aria2SidecarError.startFailed("open 0600 errno \(errno)")
        }
        defer { Darwin.close(fd) }
        try contents.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n <= 0 {
                    throw Aria2SidecarError.startFailed("write errno \(errno)")
                }
                written += n
            }
        }
        _ = Darwin.fchmod(fd, mode_t(0o600))
    }

    static func buildConfigContents(
        port: Int,
        secret: String,
        sessionFile: URL,
        config: DownloadConfig,
        httpProxy: String?
    ) -> String {
        var lines = [
            "enable-rpc=true",
            "rpc-listen-all=false",
            "rpc-allow-origin-all=false",
            "rpc-listen-port=\(port)",
            "rpc-secret=\(secret)",
            "rpc-max-request-size=2M",
            "file-allocation=none",
            "disk-cache=32M",
            "continue=true",
            "content-disposition-default-utf8=true",
            "auto-file-renaming=false",
            "allow-overwrite=true",
            "max-concurrent-downloads=\(min(max(config.maxConcurrentDownloads, 1), 5))",
            "max-connection-per-server=\(min(max(config.maxConnectionsPerServer, 1), 16))",
            "split=\(min(max(config.maxConnectionsPerServer, 1), 16))",
            "min-split-size=8M",
            "no-proxy=127.0.0.1,localhost,::1",
            "input-file=\(sessionFile.path)",
            "save-session=\(sessionFile.path)",
            "save-session-interval=30",
            "force-save=false",
            "console-log-level=warn",
        ]
        if let limit = config.aria2SpeedLimitString {
            lines.append("max-overall-download-limit=\(limit)")
        }
        if let httpProxy, !httpProxy.isEmpty {
            lines.append("all-proxy=\(httpProxy)")
        }
        if config.enableMagnetBT {
            lines.append("seed-time=0")
            lines.append("enable-dht=true")
            lines.append("bt-enable-lpd=true")
            lines.append("enable-peer-exchange=true")
            lines.append("bt-save-metadata=true")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func ensureStarted(
        config: DownloadConfig,
        httpProxy: String? = nil,
        detectedOverride: Aria2DetectedBinary? = nil
    ) async throws -> Aria2RPCEndpoint {
        if let existing = currentEndpoint {
            lock.withLock { idleSince = nil }
            return existing
        }
        guard let detected = detectedOverride ?? Self.detectBinary(customPath: config.customAria2Path) else {
            throw Aria2SidecarError.binaryNotFound
        }

        let fm = FileManager.default
        try fm.createDirectory(at: runDirectoryURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: sessionFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: sessionFileURL.path) {
            try Self.writeOwnerOnlyFile(at: sessionFileURL, contents: Data())
        }

        let confURL = runDirectoryURL.appendingPathComponent("aria2.conf", isDirectory: false)
        let lockURL = runDirectoryURL.appendingPathComponent("aria2.json", isDirectory: false)
        let secret = Self.generateSecretHex()

        for attempt in 0..<3 {
            let port = try Self.pickEphemeralLoopbackPort()
            let confText = Self.buildConfigContents(
                port: port,
                secret: secret,
                sessionFile: sessionFileURL,
                config: config,
                httpProxy: httpProxy
            )
            try Self.writeOwnerOnlyFile(at: confURL, contents: Data(confText.utf8))

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: detected.path)
            // NEVER pass rpc-secret on command line arguments (ps aux safety).
            proc.arguments = [
                "--conf-path=\(confURL.path)",
                "--stop-with-process=\(getpid())",
            ]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            proc.terminationHandler = { [weak self] terminated in
                guard let self else { return }
                let wasCurrent = self.lock.withLock { () -> Bool in
                    guard self.process === terminated else { return false }
                    self.process = nil
                    self.endpoint = nil
                    return true
                }
                if wasCurrent {
                    try? FileManager.default.removeItem(at: confURL)
                    try? FileManager.default.removeItem(at: lockURL)
                    self.onEndpointStopped?()
                }
            }

            try proc.run()
            let pid = Int(proc.processIdentifier)
            let lockObj: [String: Any] = [
                "pid": pid,
                "port": port,
                "startedAt": ISO8601DateFormatter().string(from: Date()),
            ]
            if let lockData = try? JSONSerialization.data(withJSONObject: lockObj) {
                try? Self.writeOwnerOnlyFile(at: lockURL, contents: lockData)
            }

            let candidate = Aria2RPCEndpoint(
                port: port,
                secret: secret,
                pid: pid,
                version: detected.version,
                binaryPath: detected.path
            )

            let deadline = Date().addingTimeInterval(4.0)
            while Date() < deadline {
                if let ver = try? await getVersion(endpoint: candidate) {
                    let resolved = Aria2RPCEndpoint(
                        port: port,
                        secret: secret,
                        pid: pid,
                        version: ver,
                        binaryPath: detected.path
                    )
                    lock.withLock {
                        process = proc
                        endpoint = resolved
                        confFileURL = confURL
                        lockFileURL = lockURL
                        idleSince = nil
                    }
                    startIdleMonitorIfNeeded(config: config)
                    Log.download.notice("aria2c ready pid=\(pid) port=\(port) version=\(ver, privacy: .public)")
                    onEndpointStarted?(resolved)
                    return resolved
                }
                if !proc.isRunning {
                    break
                }
                try? await Task.sleep(nanoseconds: 80_000_000)
            }

            if proc.isRunning {
                proc.terminate()
            }
            try? FileManager.default.removeItem(at: confURL)
            try? FileManager.default.removeItem(at: lockURL)
            if attempt == 2 {
                throw Aria2SidecarError.startFailed("Timed out probing aria2.getVersion")
            }
        }
        throw Aria2SidecarError.startFailed("Failed to start aria2c")
    }

    func updateIdleMonitor(config: DownloadConfig) {
        guard currentEndpoint != nil else { return }
        startIdleMonitorIfNeeded(config: config)
    }

    private func startIdleMonitorIfNeeded(config: DownloadConfig) {
        lock.withLock {
            idleTimer?.cancel()
            idleTimer = nil
            guard config.idleAutoShutdownEnabled else { return }
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + 30, repeating: 30)
            let timeout = TimeInterval(min(max(config.idleTimeoutSeconds, 60), 3600))
            timer.setEventHandler { [weak self] in
                guard let self, let ep = self.currentEndpoint else { return }
                Task {
                    guard let stat = try? await self.getGlobalStat(endpoint: ep) else { return }
                    let busy = stat.activeCount > 0 || stat.waitingCount > 0
                    let shouldShutdown = self.lock.withLock { () -> Bool in
                        if busy {
                            self.idleSince = nil
                            return false
                        }
                        if let start = self.idleSince {
                            return Date().timeIntervalSince(start) >= timeout
                        }
                        self.idleSince = Date()
                        return false
                    }
                    if shouldShutdown {
                        Log.download.notice("aria2c idle timeout reached; shutting down cleanly")
                        self.shutdownSync()
                    }
                }
            }
            timer.resume()
            idleTimer = timer
        }
    }

    func shutdownSync() {
        let (proc, ep, confURL, lockURL, timer) = lock.withLock { () -> (Process?, Aria2RPCEndpoint?, URL?, URL?, DispatchSourceTimer?) in
            let p = process
            let e = endpoint
            let c = confFileURL
            let l = lockFileURL
            let t = idleTimer
            process = nil
            endpoint = nil
            confFileURL = nil
            lockFileURL = nil
            idleTimer = nil
            idleSince = nil
            return (p, e, c, l, t)
        }
        timer?.cancel()
        guard proc != nil || ep != nil else { return }

        onBeforeShutdown?()

        if let ep {
            _ = rpcCallSync(endpoint: ep, method: "aria2.saveSession", params: [], timeout: 1.5)
            _ = rpcCallSync(endpoint: ep, method: "aria2.shutdown", params: [], timeout: 1.5)
        }
        if let proc, proc.isRunning {
            let deadline = Date().addingTimeInterval(2.0)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if proc.isRunning, let ep {
                _ = rpcCallSync(endpoint: ep, method: "aria2.forceShutdown", params: [], timeout: 1.0)
            }
            if proc.isRunning {
                proc.terminate()
                let killDeadline = Date().addingTimeInterval(1.0)
                while proc.isRunning && Date() < killDeadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
        }
        if let confURL { try? FileManager.default.removeItem(at: confURL) }
        if let lockURL { try? FileManager.default.removeItem(at: lockURL) }
        onEndpointStopped?()
    }

    // MARK: - JSON-RPC 2.0 Client

    private func rpcCall(endpoint ep: Aria2RPCEndpoint, method: String, params: [Any]) async throws -> Any? {
        var fullParams: [Any] = ["token:\(ep.secret)"]
        fullParams.append(contentsOf: params)
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": "prismkit",
            "method": method,
            "params": fullParams,
        ]
        var req = URLRequest(url: URL(string: ep.rpcURL)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Aria2SidecarError.rpcFailed("HTTP \(status)")
        }
        if let err = obj["error"] as? [String: Any] {
            let msg = (err["message"] as? String) ?? "unknown error"
            throw Aria2SidecarError.rpcFailed(DownloadRedactor.redact(msg, extraSecrets: [ep.secret]))
        }
        return obj["result"]
    }

    private func rpcCallSync(endpoint ep: Aria2RPCEndpoint, method: String, params: [Any], timeout: TimeInterval) -> Bool {
        var fullParams: [Any] = ["token:\(ep.secret)"]
        fullParams.append(contentsOf: params)
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": "prismkit",
            "method": method,
            "params": fullParams,
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: ep.rpcURL) else { return false }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        session.dataTask(with: req) { _, resp, err in
            ok = err == nil && (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 0)
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout)
        return ok
    }

    func getVersion(endpoint ep: Aria2RPCEndpoint) async throws -> String {
        let res = try await rpcCall(endpoint: ep, method: "aria2.getVersion", params: []) as? [String: Any]
        guard let ver = res?["version"] as? String else {
            throw Aria2SidecarError.rpcFailed("Missing version")
        }
        return ver
    }

    func getGlobalStat(endpoint ep: Aria2RPCEndpoint) async throws -> Aria2GlobalStat {
        let res = try await rpcCall(endpoint: ep, method: "aria2.getGlobalStat", params: []) as? [String: Any] ?? [:]
        func intVal(_ key: String) -> Int {
            Int((res[key] as? String) ?? "0") ?? 0
        }
        func int64Val(_ key: String) -> Int64 {
            Int64((res[key] as? String) ?? "0") ?? 0
        }
        return Aria2GlobalStat(
            activeCount: intVal("numActive"),
            waitingCount: intVal("numWaiting"),
            stoppedCount: intVal("numStopped"),
            downloadSpeedBytes: int64Val("downloadSpeed")
        )
    }

    func addURI(endpoint ep: Aria2RPCEndpoint, uris: [String], options: Aria2URIOptions) async throws -> String {
        var opts: [String: Any] = [
            "dir": options.directory.path,
            "split": String(min(max(options.split, 1), 16)),
            "max-connection-per-server": String(min(max(options.maxConnectionsPerServer, 1), 16)),
            "min-split-size": options.minSplitSize.isEmpty ? "8M" : options.minSplitSize,
            "continue": options.continueDownload ? "true" : "false",
            "content-disposition-default-utf8": "true",
            "allow-overwrite": options.allowOverwrite ? "true" : "false",
            "auto-file-renaming": options.autoFileRenaming ? "true" : "false",
            "uri-selector": "inorder",
            "reuse-uri": "true",
            "file-allocation": "none",
        ]
        if let filename = options.filename, !filename.isEmpty {
            opts["out"] = filename
        }
        if let sha = options.checksumSHA256, sha.count == 64 {
            opts["checksum"] = "sha-256=\(sha.lowercased())"
        }
        if let proxy = options.httpProxy, !proxy.isEmpty {
            opts["all-proxy"] = proxy
            opts["no-proxy"] = "127.0.0.1,localhost,::1"
        }
        if !options.headers.isEmpty {
            opts["header"] = options.headers
                .sorted { $0.key < $1.key }
                .map { "\($0.key): \($0.value)" }
        }
        guard let gid = try await rpcCall(endpoint: ep, method: "aria2.addUri", params: [uris, opts]) as? String else {
            throw Aria2SidecarError.rpcFailed("Missing GID")
        }
        return gid
    }

    func addTorrent(endpoint ep: Aria2RPCEndpoint, torrentData: Data, options: Aria2URIOptions) async throws -> String {
        var opts: [String: Any] = [
            "dir": options.directory.path,
            "continue": options.continueDownload ? "true" : "false",
            "allow-overwrite": options.allowOverwrite ? "true" : "false",
            "file-allocation": "none",
            "seed-time": "0",
        ]
        if let proxy = options.httpProxy, !proxy.isEmpty {
            opts["all-proxy"] = proxy
            opts["no-proxy"] = "127.0.0.1,localhost,::1"
        }
        let params: [Any] = [torrentData.base64EncodedString(), [String](), opts]
        guard let gid = try await rpcCall(endpoint: ep, method: "aria2.addTorrent", params: params) as? String else {
            throw Aria2SidecarError.rpcFailed("Missing GID")
        }
        return gid
    }

    private static let statusKeys = [
        "gid", "status", "totalLength", "completedLength", "downloadSpeed",
        "connections", "bitfield", "numPieces", "errorCode", "errorMessage", "files",
        "followedBy", "bittorrent", "numSeeders", "uploadSpeed",
    ]

    static func parseTaskSnapshot(_ dict: [String: Any], secret: String) -> Aria2TaskSnapshot? {
        guard let gid = dict["gid"] as? String else { return nil }
        let fileDicts = dict["files"] as? [[String: Any]] ?? []
        let files = fileDicts.compactMap { $0["path"] as? String }
        let completedFiles = fileDicts.reduce(0) { count, item in
            let len = Int64((item["length"] as? String) ?? "0") ?? 0
            let done = Int64((item["completedLength"] as? String) ?? "0") ?? 0
            return (len > 0 && done >= len) ? count + 1 : count
        }
        let errCode = (dict["errorCode"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let errMsg = (dict["errorMessage"] as? String).flatMap { $0.isEmpty ? nil : DownloadRedactor.redact($0, extraSecrets: [secret]) }
        let followedBy = (dict["followedBy"] as? [String]) ?? []
        let btInfo = (dict["bittorrent"] as? [String: Any])?["info"] as? [String: Any]
        let btName = (btInfo?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let numSeeders = Int((dict["numSeeders"] as? String) ?? "0") ?? 0
        let uploadSpeed = Int64((dict["uploadSpeed"] as? String) ?? "0") ?? 0
        return Aria2TaskSnapshot(
            gid: gid,
            status: (dict["status"] as? String) ?? "unknown",
            totalLength: Int64((dict["totalLength"] as? String) ?? "0") ?? 0,
            completedLength: Int64((dict["completedLength"] as? String) ?? "0") ?? 0,
            downloadSpeed: Int64((dict["downloadSpeed"] as? String) ?? "0") ?? 0,
            connections: Int((dict["connections"] as? String) ?? "0") ?? 0,
            bitfield: dict["bitfield"] as? String,
            numPieces: Int((dict["numPieces"] as? String) ?? "0") ?? 0,
            errorCode: errCode,
            errorMessage: errMsg,
            filePaths: files,
            followedBy: followedBy,
            btName: btName,
            numSeeders: numSeeders,
            uploadSpeed: uploadSpeed,
            completedFileCount: completedFiles
        )
    }

    func tellStatus(endpoint ep: Aria2RPCEndpoint, gid: String) async throws -> Aria2TaskSnapshot {
        guard let dict = try await rpcCall(endpoint: ep, method: "aria2.tellStatus", params: [gid, Self.statusKeys]) as? [String: Any],
              let snap = Self.parseTaskSnapshot(dict, secret: ep.secret) else {
            throw Aria2SidecarError.rpcFailed("Invalid tellStatus payload")
        }
        return snap
    }

    func multicallStatsAndActive(endpoint ep: Aria2RPCEndpoint) async throws -> (stat: Aria2GlobalStat, active: [Aria2TaskSnapshot]) {
        let calls: [[String: Any]] = [
            ["methodName": "aria2.getGlobalStat", "params": ["token:\(ep.secret)"]],
            ["methodName": "aria2.tellActive", "params": ["token:\(ep.secret)", Self.statusKeys]],
        ]
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": "prismkit-mc",
            "method": "system.multicall",
            "params": [calls],
        ]
        var req = URLRequest(url: URL(string: ep.rpcURL)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, _) = try await session.data(for: req)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["result"] as? [Any],
              results.count >= 2 else {
            throw Aria2SidecarError.rpcFailed("Invalid multicall response")
        }
        let statDict = ((results[0] as? [Any])?.first as? [String: Any]) ?? [:]
        let stat = Aria2GlobalStat(
            activeCount: Int((statDict["numActive"] as? String) ?? "0") ?? 0,
            waitingCount: Int((statDict["numWaiting"] as? String) ?? "0") ?? 0,
            stoppedCount: Int((statDict["numStopped"] as? String) ?? "0") ?? 0,
            downloadSpeedBytes: Int64((statDict["downloadSpeed"] as? String) ?? "0") ?? 0
        )
        let activeArr = ((results[1] as? [Any])?.first as? [[String: Any]]) ?? []
        let active = activeArr.compactMap { Self.parseTaskSnapshot($0, secret: ep.secret) }
        return (stat, active)
    }

    func pause(endpoint ep: Aria2RPCEndpoint, gid: String) async throws {
        _ = try await rpcCall(endpoint: ep, method: "aria2.pause", params: [gid])
    }

    func unpause(endpoint ep: Aria2RPCEndpoint, gid: String) async throws {
        _ = try await rpcCall(endpoint: ep, method: "aria2.unpause", params: [gid])
    }

    func pauseAll(endpoint ep: Aria2RPCEndpoint) async throws {
        _ = try await rpcCall(endpoint: ep, method: "aria2.pauseAll", params: [])
    }

    func unpauseAll(endpoint ep: Aria2RPCEndpoint) async throws {
        _ = try await rpcCall(endpoint: ep, method: "aria2.unpauseAll", params: [])
    }

    func forceRemove(endpoint ep: Aria2RPCEndpoint, gid: String) async throws {
        _ = try await rpcCall(endpoint: ep, method: "aria2.forceRemove", params: [gid])
    }

    func removeDownloadResult(endpoint ep: Aria2RPCEndpoint, gid: String) async throws {
        _ = try await rpcCall(endpoint: ep, method: "aria2.removeDownloadResult", params: [gid])
    }

    func saveSession(endpoint ep: Aria2RPCEndpoint) async throws {
        _ = try await rpcCall(endpoint: ep, method: "aria2.saveSession", params: [])
    }

    func changeGlobalOption(endpoint ep: Aria2RPCEndpoint, options: [String: String]) async throws {
        _ = try await rpcCall(endpoint: ep, method: "aria2.changeGlobalOption", params: [options])
    }
}
