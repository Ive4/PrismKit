// SPDX-License-Identifier: MIT

import CryptoKit
import Darwin
import Foundation

struct AISidecarEndpoint: Equatable, Sendable {
    let port: Int
    let token: String
    let pid: Int
    let protocolVersion: String
}

enum AISidecarError: LocalizedError, Equatable, Sendable {
    case binaryNotFound
    case handshakeTimeout
    case invalidHandshake(String)
    case processExited(Int32)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            L("未找到 prism-ai 核心组件，请确认已随包嵌入或安装至支持目录。")
        case .handshakeTimeout:
            L("AI 核心引擎启动超时。")
        case .invalidHandshake(let detail):
            L("AI 核心引擎握手失败：%@", detail)
        case .processExited(let code):
            L("AI 核心引擎意外退出（代码 %ld）。", Int(code))
        }
    }
}

final class AISidecarManager: @unchecked Sendable {
    static let maxAutoRestarts = 3
    static let restartBackoffSeconds: [TimeInterval] = [0.5, 1.0, 2.0]

    private let lock = NSLock()
    private var process: Process?
    private var stdinPipe: Pipe?
    private var endpoint: AISidecarEndpoint?
    private var binaryPath: String?
    private var binarySHA256: String?
    private var restartCount = 0
    private var stoppingIntentionally = false

    var onStderrLine: (@Sendable (String) -> Void)?
    var onUnexpectedExit: (@Sendable (Int32, Int) -> Void)?

    var currentEndpoint: AISidecarEndpoint? {
        lock.withLock { endpoint }
    }

    var resolvedBinaryPath: String? {
        lock.withLock { binaryPath }
    }

    var resolvedBinarySHA256: String? {
        lock.withLock { binarySHA256 }
    }

    static func resolveBinaryPath(
        bundleURL: URL = Bundle.main.bundleURL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        var candidates: [String] = []
        if let override = environment["PRISMKIT_AI_SIDECAR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            candidates.append(override)
        }
        // 1. Embedded inside PrismKit.app/Contents/Helpers/prism-ai
        candidates.append(bundleURL.appendingPathComponent("Contents/Helpers/prism-ai").path)
        // 2. Managed standalone updates under Application Support
        candidates.append(homeDirectory.appendingPathComponent("Library/Application Support/prism-ai/bin/prism-ai").path)
        // 3. Developer fallback ~/.local/bin and PATH
        candidates.append(homeDirectory.appendingPathComponent(".local/bin/prism-ai").path)
        if let pathEnv = environment["PATH"] {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("prism-ai").path)
            }
        }
        return candidates.first(where: isExecutable)
    }

    static func parseHandshakeLine(_ line: String) -> AISidecarHandshake? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let handshake = try? JSONDecoder().decode(AISidecarHandshake.self, from: data),
              handshake.port > 0,
              handshake.port <= 65535,
              !handshake.token.isEmpty else {
            return nil
        }
        return handshake
    }

    static func computeSHA256(of fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return nil
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try? handle.read(upToCount: 1_048_576), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func resetRestartBudget() {
        lock.withLock { restartCount = 0 }
    }

    func start(
        expectedSHA256: String? = nil,
        binaryPathOverride: String? = nil,
        argumentsOverride: [String]? = nil
    ) async throws -> AISidecarEndpoint {
        if let existing = currentEndpoint, let proc = lock.withLock({ process }), proc.isRunning {
            return existing
        }
        guard let path = binaryPathOverride ?? Self.resolveBinaryPath() else {
            throw AISidecarError.binaryNotFound
        }
        let actualSHA = Self.computeSHA256(of: URL(fileURLWithPath: path))
        if let expectedSHA256, !expectedSHA256.isEmpty, actualSHA != expectedSHA256 {
            throw AISidecarError.invalidHandshake(L("核心组件校验和（SHA-256）不匹配。"))
        }

        let proc = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()

        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = argumentsOverride ?? ["serve", "--parent-pid", String(getpid())]
        proc.standardInput = stdin
        proc.standardOutput = stdout
        proc.standardError = stderr

        lock.withLock {
            stoppingIntentionally = false
            binaryPath = path
            binarySHA256 = actualSHA
            process = proc
            stdinPipe = stdin
            endpoint = nil
        }

        let stderrCallback = onStderrLine
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            for line in text.components(separatedBy: .newlines) {
                let cleaned = AIHostBindingHelper.redactTokens(line.trimmingCharacters(in: .whitespacesAndNewlines))
                if !cleaned.isEmpty {
                    stderrCallback?(cleaned)
                }
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            stderr.fileHandleForReading.readabilityHandler = nil
            guard let self else { return }
            let (wasIntentional, attempt): (Bool, Int) = self.lock.withLock {
                let intentional = self.stoppingIntentionally
                if self.process === terminated {
                    self.process = nil
                    self.stdinPipe = nil
                    self.endpoint = nil
                }
                if !intentional {
                    self.restartCount += 1
                }
                return (intentional, self.restartCount)
            }
            if !wasIntentional {
                self.onUnexpectedExit?(terminated.terminationStatus, attempt)
            }
        }

        try proc.run()

        let handshake: AISidecarHandshake = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let handle = stdout.fileHandleForReading
                let fd = handle.fileDescriptor
                var buffer = Data()
                var chunk = [UInt8](repeating: 0, count: 4096)
                let deadline = Date().addingTimeInterval(6.0)

                while Date() < deadline {
                    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    let rc = Darwin.poll(&pfd, 1, 50)
                    if rc > 0 {
                        if (pfd.revents & Int16(POLLIN | POLLHUP)) != 0 {
                            let n = chunk.withUnsafeMutableBytes { ptr -> Int in
                                guard let base = ptr.baseAddress else { return -1 }
                                return Darwin.read(fd, base, ptr.count)
                            }
                            if n > 0 {
                                buffer.append(chunk, count: n)
                                if let nlIndex = buffer.firstIndex(of: 0x0A) {
                                    let lineData = buffer[..<nlIndex]
                                    let line = String(data: lineData, encoding: .utf8) ?? ""
                                    if let parsed = Self.parseHandshakeLine(line) {
                                        // Drain any remaining stdout silently to avoid blocking pipe.
                                        handle.readabilityHandler = { h in _ = h.availableData }
                                        continuation.resume(returning: parsed)
                                    } else {
                                        proc.terminate()
                                        continuation.resume(throwing: AISidecarError.invalidHandshake(AIHostBindingHelper.redactTokens(line)))
                                    }
                                    return
                                }
                            } else if n == 0 {
                                let waitDeadline = Date().addingTimeInterval(0.05)
                                while proc.isRunning && Date() < waitDeadline {
                                    Thread.sleep(forTimeInterval: 0.005)
                                }
                                continuation.resume(throwing: AISidecarError.processExited(proc.terminationStatus))
                                return
                            } else {
                                if errno == EINTR {
                                    continue
                                }
                                let errCode = errno
                                proc.terminate()
                                continuation.resume(throwing: AISidecarError.invalidHandshake("read errno \(errCode)"))
                                return
                            }
                        } else if (pfd.revents & Int16(POLLERR | POLLNVAL)) != 0 {
                            proc.terminate()
                            continuation.resume(throwing: AISidecarError.invalidHandshake("stdout poll error \(pfd.revents)"))
                            return
                        }
                    } else if rc == 0 {
                        if !proc.isRunning {
                            continuation.resume(throwing: AISidecarError.processExited(proc.terminationStatus))
                            return
                        }
                    } else {
                        if errno == EINTR {
                            continue
                        }
                        let errCode = errno
                        proc.terminate()
                        continuation.resume(throwing: AISidecarError.invalidHandshake("poll errno \(errCode)"))
                        return
                    }
                }
                proc.terminate()
                continuation.resume(throwing: AISidecarError.handshakeTimeout)
            }
        }

        let resolved = AISidecarEndpoint(
            port: handshake.port,
            token: handshake.token,
            pid: handshake.pid,
            protocolVersion: handshake.protocolVersion
        )
        lock.withLock {
            endpoint = resolved
        }
        Log.ai.notice("prism-ai sidecar ready pid=\(resolved.pid) port=\(resolved.port)")
        return resolved
    }

    func shutdownSync(stopManagedOllama: Bool = true) {
        let (proc, pipe, ep) = lock.withLock { () -> (Process?, Pipe?, AISidecarEndpoint?) in
            stoppingIntentionally = true
            let p = process
            let s = stdinPipe
            let e = endpoint
            process = nil
            stdinPipe = nil
            endpoint = nil
            return (p, s, e)
        }

        if let ep {
            let sem = DispatchSemaphore(value: 0)
            let cfg = URLSessionConfiguration.ephemeral
            cfg.connectionProxyDictionary = [:]
            cfg.timeoutIntervalForRequest = 1.5
            let session = URLSession(configuration: cfg)
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(ep.port)/v1/system/shutdown")!)
            req.httpMethod = "POST"
            req.setValue("Bearer \(ep.token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["stop_managed_ollama": stopManagedOllama])
            session.dataTask(with: req) { _, _, _ in
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 1.5)
            session.invalidateAndCancel()
        }

        try? pipe?.fileHandleForWriting.close()
        if let proc, proc.isRunning {
            let deadline = Date().addingTimeInterval(2.0)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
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
    }
}
