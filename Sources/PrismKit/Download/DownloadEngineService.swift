// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import UserNotifications

struct EngineDownloadRequest: Sendable {
    let taskID: UUID
    let uris: [URL]
    let destinationURL: URL
    let originKind: DownloadOriginKind
    let expectedSize: Int64
    let expectedSHA256: String?
    var maxConnections: Int = 8
    var minSplitSize: String = "8M"
    var allowResume: Bool = true
    var allowSessionSave: Bool = true
    var headers: [String: String] = [:]
    var torrentData: Data? = nil
    var existingAria2GID: String? = nil
    var prefersRemoteFilename: Bool = false

    var isMagnet: Bool {
        uris.contains { DownloadRedactor.isMagnetURI($0.absoluteString) }
    }

    var isBitTorrent: Bool {
        torrentData != nil || isMagnet
    }
}

struct EngineDownloadResult: Equatable, Sendable {
    let fileURL: URL
    let engineKind: DownloadEngineKind
    let bytesWritten: Int64
    let httpStatus: Int
    var verifiedSHA256: String? = nil
    var resolvedTitle: String? = nil
    var resolvedDestinationURL: URL? = nil
    var totalFileCount: Int = 1
    var completedFileCount: Int = 1
}

enum DownloadEngineError: LocalizedError, Equatable, Sendable {
    case insufficientDisk(required: Int64, available: Int64)
    case httpStatus(Int)
    case invalidURL
    case emptyResponse
    case checksumMismatch(expected: String, actual: String)
    case magnetRequiresAria2
    case rateLimited(Int)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .insufficientDisk(let required, let available):
            L("磁盘空间不足：至少需要 %@，当前可用 %@。", PrismByteFormatter.format(required), PrismByteFormatter.format(available))
        case .httpStatus(let code):
            L("下载失败（HTTP %ld）。", code)
        case .invalidURL:
            L("下载地址无效。")
        case .emptyResponse:
            L("未收到下载响应内容。")
        case .checksumMismatch:
            L("SHA-256 校验失败，文件可能已损坏。")
        case .magnetRequiresAria2:
            L("Magnet / BitTorrent 下载需要可用的 aria2c 引擎，请先安装 aria2c。")
        case .rateLimited:
            L("服务器触发限流（HTTP 429），多次退避重试后仍失败。")
        case .failed(let msg):
            DownloadRedactor.redact(msg)
        }
    }
}

enum DownloadCompletionNotifier {
    static func shouldDeliver(
        notifyEnabled: Bool,
        muteInPresentationMode: Bool,
        isPresentationModeActive: Bool
    ) -> Bool {
        guard notifyEnabled else { return false }
        if muteInPresentationMode && isPresentationModeActive {
            return false
        }
        return true
    }

    static func requestAuthorizationIfNeeded() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    static func notifyCompletion(title: String, body: String, taskID: UUID, config: DownloadConfig) {
        let presentationActive = MainActor.assumeIsolated {
            PresentationModeManager.isInstantiated && PresentationModeManager.shared.isActive
        }
        guard shouldDeliver(
            notifyEnabled: config.notifyOnComplete,
            muteInPresentationMode: config.muteNotificationsInPresentationMode,
            isPresentationModeActive: presentationActive
        ) else { return }
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = DownloadRedactor.redact(body)
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "prismkit.download.\(taskID.uuidString)",
                content: content,
                trigger: nil
            )
            center.add(request, withCompletionHandler: nil)
        }
    }
}

final class DownloadEngineService: @unchecked Sendable {
    private(set) static var isInstantiated = false
    static let shared: DownloadEngineService = {
        isInstantiated = true
        return DownloadEngineService()
    }()

    let sidecar: Aria2SidecarManager
    private let configProvider: @Sendable () -> DownloadConfig
    private let nativeSession: URLSession
    private let lock = NSLock()
    private var lastDetectedBinary: Aria2DetectedBinary?
    private var pollTask: Task<Void, Never>?
    private var isWindowVisible = false

    var onGlobalStatsUpdated: (@Sendable (Aria2GlobalStat, [Aria2TaskSnapshot]) -> Void)?
    var onEngineStateChanged: (@Sendable (DownloadEngineState) -> Void)?

    static func monotonicTotalBytes(total: Int64, completed: Int64) -> Int64 {
        total > 0 ? max(total, completed) : 0
    }

    static func normalizedSHA256(_ raw: String?) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("sha256:") {
            trimmed = String(trimmed.dropFirst("sha256:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard trimmed.count == 64,
              trimmed.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            return nil
        }
        return trimmed
    }

    static func computeSHA256(of fileURL: URL) async throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 1_048_576
        while true {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func isRateLimitError(
        httpStatus: Int?,
        aria2ErrorCode: String?,
        aria2ErrorMessage: String?
    ) -> Bool {
        if httpStatus == 429 { return true }
        if let msg = aria2ErrorMessage?.lowercased() {
            if msg.contains("status=429") || msg.contains("http 429") || msg.contains("too many requests") || msg.contains(" 429") {
                return true
            }
        }
        if let code = aria2ErrorCode, code == "29" {
            return true
        }
        return false
    }

    static func rateLimitBackoffSeconds(attempt: Int, retryAfterHeader: String?) -> TimeInterval {
        if let header = retryAfterHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
           !header.isEmpty,
           let parsed = TimeInterval(header),
           parsed >= 0 {
            return min(60, parsed)
        }
        return min(60, pow(2.0, Double(max(0, attempt) + 1)))
    }

    init(
        sidecar: Aria2SidecarManager = Aria2SidecarManager(),
        configProvider: (@Sendable () -> DownloadConfig)? = nil,
        nativeSession: URLSession? = nil
    ) {
        self.sidecar = sidecar
        self.configProvider = configProvider ?? {
            ConfigStore.shared.snapshot.get().downloads
        }
        if let nativeSession {
            self.nativeSession = nativeSession
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 60
            cfg.timeoutIntervalForResource = 3600
            self.nativeSession = URLSession(configuration: cfg)
        }
    }

    deinit {
        pollTask?.cancel()
        nativeSession.invalidateAndCancel()
    }

    func currentConfig() -> DownloadConfig {
        configProvider()
    }

    func detectBinary(config: DownloadConfig? = nil, forceRefresh: Bool = false) -> Aria2DetectedBinary? {
        let cfg = config ?? currentConfig()
        if !forceRefresh, let cached = lock.withLock({ lastDetectedBinary }),
           cfg.customAria2Path.isEmpty || cached.path == cfg.customAria2Path {
            return cached
        }
        let detected = Aria2SidecarManager.detectBinary(customPath: cfg.customAria2Path)
        lock.withLock { lastDetectedBinary = detected }
        return detected
    }

    func currentEngineState(config: DownloadConfig? = nil) -> DownloadEngineState {
        let cfg = config ?? currentConfig()
        if let ep = sidecar.currentEndpoint {
            return .aria2Running(version: ep.version)
        }
        let proxy = DownloadProxyDetector.detect(config: cfg)
        if case .socks5Only(let p) = proxy {
            return .nativeFallback(reason: L("检测到仅配置了 SOCKS5 代理（%@），aria2c 暂不支持。", p))
        }
        if !cfg.enabled {
            return .nativeFallback(reason: L("下载加速已在设置中关闭。"))
        }
        if let bin = detectBinary(config: cfg) {
            return .idleStandby(version: bin.version)
        }
        return .nativeFallback(reason: L("未安装 aria2c，使用原生单连接下载。"))
    }

    func canUseAria2(config: DownloadConfig? = nil) -> Bool {
        let cfg = config ?? currentConfig()
        guard cfg.enabled else { return false }
        if case .socks5Only = DownloadProxyDetector.detect(config: cfg) {
            return false
        }
        return detectBinary(config: cfg) != nil
    }

    func ensureAria2Ready(config: DownloadConfig? = nil) async throws -> Aria2RPCEndpoint {
        let cfg = config ?? currentConfig()
        let proxy = DownloadProxyDetector.detect(config: cfg)
        let httpProxy: String?
        switch proxy {
        case .direct:
            httpProxy = nil
        case .http(let url):
            httpProxy = url
        case .socks5Only(let socks):
            throw Aria2SidecarError.socks5Unsupported(socks)
        }
        onEngineStateChanged?(.aria2Starting)
        do {
            let ep = try await sidecar.ensureStarted(config: cfg, httpProxy: httpProxy)
            onEngineStateChanged?(.aria2Running(version: ep.version))
            return ep
        } catch {
            onEngineStateChanged?(.engineError(reason: DownloadRedactor.redact(error.localizedDescription)))
            throw error
        }
    }

    func applyGlobalOptions(config: DownloadConfig) async {
        onEngineStateChanged?(currentEngineState(config: config))
        sidecar.updateIdleMonitor(config: config)
        guard let ep = sidecar.currentEndpoint else { return }
        let proxy = DownloadProxyDetector.detect(config: config)
        let proxyValue: String
        switch proxy {
        case .http(let url):
            proxyValue = url
        case .direct, .socks5Only:
            proxyValue = ""
        }
        var opts: [String: String] = [
            "max-concurrent-downloads": String(min(max(config.maxConcurrentDownloads, 1), 5)),
            "max-overall-download-limit": config.aria2SpeedLimitString ?? "0",
            "all-proxy": proxyValue,
        ]
        if config.enableMagnetBT {
            opts["seed-time"] = "0"
        }
        try? await sidecar.changeGlobalOption(endpoint: ep, options: opts)
    }

    func setWindowVisible(_ visible: Bool) {
        lock.withLock { isWindowVisible = visible }
        ensureAdaptivePollingRunning()
    }

    func ensureAdaptivePollingRunning() {
        let alreadyRunning = lock.withLock { pollTask != nil }
        guard !alreadyRunning else { return }
        let task = Task { [weak self] in
            defer {
                self?.lock.withLock { self?.pollTask = nil }
            }
            while !Task.isCancelled {
                guard let self, let ep = self.sidecar.currentEndpoint else {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    continue
                }
                if let (stat, active) = try? await self.sidecar.multicallStatsAndActive(endpoint: ep) {
                    self.onGlobalStatsUpdated?(stat, active)
                    let busy = stat.activeCount > 0 || stat.waitingCount > 0
                    let visible = self.lock.withLock { self.isWindowVisible }
                    let delayNs: UInt64
                    if !busy {
                        delayNs = 2_000_000_000
                    } else if visible {
                        delayNs = 500_000_000 // 2 Hz visible
                    } else {
                        delayNs = 2_000_000_000 // 0.5 Hz background
                    }
                    try? await Task.sleep(nanoseconds: delayNs)
                } else {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
        lock.withLock { pollTask = task }
    }

    func refreshStatsOnce() async {
        guard let ep = sidecar.currentEndpoint else { return }
        if let (stat, active) = try? await sidecar.multicallStatsAndActive(endpoint: ep) {
            onGlobalStatsUpdated?(stat, active)
        }
    }

    func shutdownSync() {
        let task = lock.withLock { () -> Task<Void, Never>? in
            let t = pollTask
            pollTask = nil
            return t
        }
        task?.cancel()
        sidecar.shutdownSync()
    }

    // MARK: - Unified Download Entry Point (aria2 preferred + native URLSession fallback)

    func downloadFile(
        _ request: EngineDownloadRequest,
        onTaskRegistered: (@Sendable (DownloadEngineKind, String?) -> Void)? = nil,
        onStatusText: (@Sendable (String) -> Void)? = nil,
        onPhase: (@Sendable (DownloadTaskStatus) -> Void)? = nil,
        onMetadata: (@Sendable (String?, String?, Int, Int) -> Void)? = nil,
        onVerifying: (@Sendable () -> Void)? = nil,
        onProgress: (@Sendable (SharedDownloadBadgeSnapshot, Int64, Int64, String?, Int) -> Void)? = nil
    ) async throws -> EngineDownloadResult {
        guard request.torrentData != nil || !request.uris.isEmpty else {
            throw DownloadEngineError.invalidURL
        }
        let dir = request.isBitTorrent
            ? request.destinationURL
            : request.destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if request.expectedSize > 0 {
            let check = DownloadDiskPreflight.check(expectedBytes: request.expectedSize, destinationDirectory: dir)
            if !check.ok {
                throw DownloadEngineError.insufficientDisk(required: check.requiredBytes, available: check.availableBytes)
            }
        }

        let cfg = currentConfig()
        let proxy = DownloadProxyDetector.detect(config: cfg)
        let httpProxy: String? = {
            if case .http(let p) = proxy { return p }
            return nil
        }()
        let isSigned = request.uris.contains { DownloadRedactor.hasSignedQuery($0) }
            || !request.headers.isEmpty
            || DownloadRedactor.hasSensitiveHeaders(request.headers)
        let shouldPersistSession = request.allowSessionSave && !isSigned
        let normalizedExpectedSHA = Self.normalizedSHA256(request.expectedSHA256)

        if request.isBitTorrent && !canUseAria2(config: cfg) {
            throw DownloadEngineError.magnetRequiresAria2
        }

        if canUseAria2(config: cfg) {
            do {
                let ep = try await ensureAria2Ready(config: cfg)
                var currentConns = min(max(request.maxConnections, 1), min(16, cfg.maxConnectionsPerServer))
                let maxRateLimitRetries = 3
                var rateLimitAttempt = 0
                var canTryExistingGID = request.existingAria2GID

                while true {
                    let gid: String
                    if let existingGID = canTryExistingGID, !existingGID.isEmpty {
                        canTryExistingGID = nil
                        if let existingSnap = try? await sidecar.tellStatus(endpoint: ep, gid: existingGID) {
                            switch existingSnap.status {
                            case "paused":
                                try await sidecar.unpause(endpoint: ep, gid: existingGID)
                                gid = existingGID
                            case "active", "waiting":
                                gid = existingGID
                            default:
                                try? await sidecar.removeDownloadResult(endpoint: ep, gid: existingGID)
                                gid = try await submitAria2Request(
                                    request,
                                    endpoint: ep,
                                    directory: dir,
                                    connections: currentConns,
                                    expectedSHA256: normalizedExpectedSHA,
                                    httpProxy: httpProxy
                                )
                            }
                        } else {
                            gid = try await submitAria2Request(
                                request,
                                endpoint: ep,
                                directory: dir,
                                connections: currentConns,
                                expectedSHA256: normalizedExpectedSHA,
                                httpProxy: httpProxy
                            )
                        }
                    } else {
                        gid = try await submitAria2Request(
                            request,
                            endpoint: ep,
                            directory: dir,
                            connections: currentConns,
                            expectedSHA256: normalizedExpectedSHA,
                            httpProxy: httpProxy
                        )
                    }

                    var currentGID = gid
                    onTaskRegistered?(.aria2, currentGID)
                    ensureAdaptivePollingRunning()

                    var resolvedTitle: String?
                    var resolvedPath: String?
                    var totalFiles = 1
                    var completedFiles = 0
                    var shouldRetryAfterRateLimit = false

                    while true {
                        if Task.isCancelled {
                            if shouldPersistSession {
                                try? await sidecar.pause(endpoint: ep, gid: currentGID)
                                try? await sidecar.saveSession(endpoint: ep)
                            } else {
                                try? await sidecar.forceRemove(endpoint: ep, gid: currentGID)
                                try? await sidecar.removeDownloadResult(endpoint: ep, gid: currentGID)
                            }
                            throw CancellationError()
                        }
                        let snap = try await sidecar.tellStatus(endpoint: ep, gid: currentGID)
                        if let btName = snap.btName, !btName.isEmpty {
                            resolvedTitle = btName
                        }
                        if !snap.filePaths.isEmpty {
                            totalFiles = max(1, snap.filePaths.count)
                            completedFiles = snap.completedFileCount
                            if let firstPath = snap.filePaths.first, !firstPath.isEmpty {
                                resolvedPath = firstPath
                                if !request.isBitTorrent {
                                    let leaf = URL(fileURLWithPath: firstPath).lastPathComponent
                                    if !leaf.isEmpty {
                                        resolvedTitle = leaf
                                    }
                                }
                            } else if let btName = resolvedTitle {
                                resolvedPath = dir.appendingPathComponent(btName).path
                            }
                            onMetadata?(resolvedTitle, resolvedPath, totalFiles, completedFiles)
                        } else if let btName = resolvedTitle {
                            resolvedPath = dir.appendingPathComponent(btName).path
                            onMetadata?(resolvedTitle, resolvedPath, totalFiles, completedFiles)
                        }

                        if snap.status == "waiting" {
                            onPhase?(.queued)
                        } else if snap.status == "active" {
                            onPhase?(.active)
                        }

                        let rawTotal = snap.totalLength > 0 ? snap.totalLength : request.expectedSize
                        let total = Self.monotonicTotalBytes(total: rawTotal, completed: snap.completedLength)
                        let frac = total > 0 ? min(1.0, Double(snap.completedLength) / Double(total)) : 0.0
                        let badge = SharedDownloadBadgeSnapshot(
                            taskID: request.taskID,
                            engineKind: .aria2,
                            connections: max(snap.connections, 1),
                            bytesPerSec: Double(snap.downloadSpeed),
                            progress: frac,
                            resumable: request.allowResume
                        )
                        onProgress?(badge, snap.completedLength, total, snap.bitfield, snap.numPieces)

                        switch snap.status {
                        case "complete":
                            if let nextGID = snap.followedBy.first, !nextGID.isEmpty {
                                try? await sidecar.removeDownloadResult(endpoint: ep, gid: currentGID)
                                currentGID = nextGID
                                onTaskRegistered?(.aria2, nextGID)
                                onStatusText?(L("已获取种子元数据，开始下载文件…"))
                                continue
                            }
                            if !shouldPersistSession {
                                try? await sidecar.removeDownloadResult(endpoint: ep, gid: currentGID)
                            }
                            let finalURL: URL = {
                                if let resolvedPath, !resolvedPath.isEmpty {
                                    if request.isBitTorrent || FileManager.default.fileExists(atPath: resolvedPath) {
                                        return URL(fileURLWithPath: resolvedPath)
                                    }
                                }
                                if request.isBitTorrent, let resolvedTitle, !resolvedTitle.isEmpty {
                                    return dir.appendingPathComponent(resolvedTitle)
                                }
                                return request.destinationURL
                            }()
                            if !request.isBitTorrent && resolvedTitle == nil {
                                resolvedTitle = finalURL.lastPathComponent
                            }
                            let size = Int64((try? finalURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                            let finalBytes = size > 0 ? size : max(snap.totalLength, snap.completedLength)
                            var verifiedHash: String?
                            if !request.isBitTorrent, let expected = normalizedExpectedSHA {
                                onVerifying?()
                                let actual = try await Self.computeSHA256(of: finalURL)
                                if actual != expected {
                                    throw DownloadEngineError.checksumMismatch(expected: expected, actual: actual)
                                }
                                verifiedHash = actual
                            }
                            return EngineDownloadResult(
                                fileURL: finalURL,
                                engineKind: .aria2,
                                bytesWritten: finalBytes,
                                httpStatus: 200,
                                verifiedSHA256: verifiedHash,
                                resolvedTitle: resolvedTitle,
                                resolvedDestinationURL: finalURL,
                                totalFileCount: totalFiles,
                                completedFileCount: max(completedFiles, totalFiles)
                            )
                        case "error":
                            try? await sidecar.removeDownloadResult(endpoint: ep, gid: currentGID)
                            if !request.isBitTorrent && Self.isRateLimitError(
                                httpStatus: nil,
                                aria2ErrorCode: snap.errorCode,
                                aria2ErrorMessage: snap.errorMessage
                            ) {
                                if rateLimitAttempt < maxRateLimitRetries {
                                    let delay = Self.rateLimitBackoffSeconds(attempt: rateLimitAttempt, retryAfterHeader: nil)
                                    rateLimitAttempt += 1
                                    currentConns = min(currentConns, 4)
                                    onStatusText?(L("遇到 429 限流，%lds 后降至 %ld 连接重试…", Int(delay.rounded(.up)), currentConns))
                                    try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                                    shouldRetryAfterRateLimit = true
                                    break
                                }
                                throw DownloadEngineError.rateLimited(429)
                            }
                            throw DownloadEngineError.failed(snap.errorMessage ?? "aria2 error \(snap.errorCode ?? "")")
                        case "removed":
                            throw CancellationError()
                        default:
                            try? await Task.sleep(nanoseconds: 300_000_000)
                        }
                    }

                    if !shouldRetryAfterRateLimit {
                        break
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let err as DownloadEngineError {
                if request.isBitTorrent {
                    throw err
                }
                if case .checksumMismatch = err {
                    throw err
                }
                if case .rateLimited = err {
                    throw err
                }
                Log.download.warning("aria2 download failed for \(request.destinationURL.lastPathComponent, privacy: .public), falling back to native URLSession: \(DownloadRedactor.redact(err.localizedDescription), privacy: .public)")
            } catch {
                if request.isBitTorrent {
                    throw error
                }
                Log.download.warning("aria2 download failed for \(request.destinationURL.lastPathComponent, privacy: .public), falling back to native URLSession: \(DownloadRedactor.redact(error.localizedDescription), privacy: .public)")
            }
        }

        // Seamless native URLSession fallback with Range resume & HTTP 429 backoff.
        onTaskRegistered?(.nativeURLSession, nil)
        return try await downloadViaNativeURLSession(
            request,
            expectedSHA256: normalizedExpectedSHA,
            onStatusText: onStatusText,
            onMetadata: onMetadata,
            onVerifying: onVerifying,
            onProgress: onProgress
        )
    }

    private func submitAria2Request(
        _ request: EngineDownloadRequest,
        endpoint ep: Aria2RPCEndpoint,
        directory: URL,
        connections: Int,
        expectedSHA256: String?,
        httpProxy: String?
    ) async throws -> String {
        let useRemoteName = !request.isBitTorrent && request.prefersRemoteFilename
        let opts = Aria2URIOptions(
            directory: directory,
            filename: (request.isBitTorrent || useRemoteName) ? nil : request.destinationURL.lastPathComponent,
            split: connections,
            maxConnectionsPerServer: connections,
            minSplitSize: request.minSplitSize,
            checksumSHA256: request.isBitTorrent ? nil : expectedSHA256,
            httpProxy: httpProxy,
            continueDownload: request.allowResume,
            allowOverwrite: !useRemoteName,
            autoFileRenaming: useRemoteName,
            headers: request.isBitTorrent ? [:] : request.headers
        )
        if let torrentData = request.torrentData {
            return try await sidecar.addTorrent(endpoint: ep, torrentData: torrentData, options: opts)
        }
        return try await sidecar.addURI(
            endpoint: ep,
            uris: request.uris.map(\.absoluteString),
            options: opts
        )
    }

    private func downloadViaNativeURLSession(
        _ request: EngineDownloadRequest,
        expectedSHA256: String?,
        onStatusText: (@Sendable (String) -> Void)?,
        onMetadata: (@Sendable (String?, String?, Int, Int) -> Void)?,
        onVerifying: (@Sendable () -> Void)?,
        onProgress: (@Sendable (SharedDownloadBadgeSnapshot, Int64, Int64, String?, Int) -> Void)?
    ) async throws -> EngineDownloadResult {
        guard let url = request.uris.first else {
            throw DownloadEngineError.invalidURL
        }
        let fm = FileManager.default
        let dir = request.destinationURL.deletingLastPathComponent()
        let baseDest = request.destinationURL
        let maxRateLimitRetries = 3

        var attempt = 0
        while true {
            var existingBytes: Int64 = 0
            if request.allowResume && !request.prefersRemoteFilename && fm.fileExists(atPath: baseDest.path) {
                existingBytes = Int64((try? baseDest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }

            var urlReq = URLRequest(url: url)
            urlReq.timeoutInterval = 300
            urlReq.setValue("PrismKit", forHTTPHeaderField: "User-Agent")
            for (k, v) in request.headers {
                urlReq.setValue(v, forHTTPHeaderField: k)
            }
            if existingBytes > 0 {
                urlReq.setValue("bytes=\(existingBytes)-", forHTTPHeaderField: "Range")
            }

            let (bytes, response) = try await nativeSession.bytes(for: urlReq)
            let httpResp = response as? HTTPURLResponse
            let status = httpResp?.statusCode ?? 0
            if status == 429 {
                if attempt < maxRateLimitRetries {
                    let retryAfter = httpResp?.value(forHTTPHeaderField: "Retry-After")
                    let delay = Self.rateLimitBackoffSeconds(attempt: attempt, retryAfterHeader: retryAfter)
                    attempt += 1
                    onStatusText?(L("遇到 429 限流，%lds 后重试…", Int(delay.rounded(.up))))
                    try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                    continue
                }
                throw DownloadEngineError.rateLimited(429)
            }
            if status == 416 && !request.prefersRemoteFilename && request.expectedSize > 0 && existingBytes >= request.expectedSize {
                var verifiedHash: String?
                if let expectedSHA256 {
                    onVerifying?()
                    let actual = try await Self.computeSHA256(of: baseDest)
                    if actual != expectedSHA256 {
                        throw DownloadEngineError.checksumMismatch(expected: expectedSHA256, actual: actual)
                    }
                    verifiedHash = actual
                }
                return EngineDownloadResult(
                    fileURL: baseDest,
                    engineKind: .nativeURLSession,
                    bytesWritten: existingBytes,
                    httpStatus: 206,
                    verifiedSHA256: verifiedHash,
                    resolvedTitle: baseDest.lastPathComponent,
                    resolvedDestinationURL: baseDest
                )
            }
            guard (200..<300).contains(status) else {
                throw DownloadEngineError.httpStatus(status)
            }

            let resolvedDest: URL
            if request.prefersRemoteFilename {
                let remoteName = DownloadRemoteFilename.resolve(
                    originalURL: url,
                    finalURL: httpResp?.url,
                    contentDisposition: httpResp?.value(forHTTPHeaderField: "Content-Disposition"),
                    suggestedFilename: httpResp?.suggestedFilename,
                    fallback: baseDest.lastPathComponent
                )
                resolvedDest = Self.uniqueDestinationURL(in: dir, preferredName: remoteName)
                onMetadata?(resolvedDest.lastPathComponent, resolvedDest.path, 1, 0)
            } else {
                resolvedDest = baseDest
            }

            let append = !request.prefersRemoteFilename && status == 206 && existingBytes > 0
            if !append {
                existingBytes = 0
                fm.createFile(atPath: resolvedDest.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: resolvedDest)
            defer { try? handle.close() }
            if append {
                try handle.seekToEnd()
            }

            let responseTotal = httpResp?.expectedContentLength ?? -1
            let headerTotal = responseTotal > 0 ? existingBytes + responseTotal : 0
            let baseTotal = request.expectedSize > 0
                ? max(request.expectedSize, headerTotal)
                : headerTotal

            var written = existingBytes
            var buf = Data()
            buf.reserveCapacity(65_536)
            let started = ProcessInfo.processInfo.systemUptime
            var lastEmit: TimeInterval = 0

            for try await byte in bytes {
                if Task.isCancelled {
                    if !buf.isEmpty { try handle.write(contentsOf: buf) }
                    throw CancellationError()
                }
                buf.append(byte)
                if buf.count >= 65_536 {
                    try handle.write(contentsOf: buf)
                    written += Int64(buf.count)
                    buf.removeAll(keepingCapacity: true)
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastEmit >= 0.2 {
                        lastEmit = now
                        let elapsed = max(0.05, now - started)
                        let bps = Double(written - existingBytes) / elapsed
                        let reportedTotal = Self.monotonicTotalBytes(total: baseTotal, completed: written)
                        let frac = reportedTotal > 0 ? min(1.0, Double(written) / Double(reportedTotal)) : 0.0
                        onProgress?(
                            SharedDownloadBadgeSnapshot(
                                taskID: request.taskID,
                                engineKind: .nativeURLSession,
                                connections: 1,
                                bytesPerSec: bps,
                                progress: frac,
                                resumable: request.allowResume
                            ),
                            written,
                            reportedTotal,
                            nil,
                            0
                        )
                    }
                }
            }
            if !buf.isEmpty {
                try handle.write(contentsOf: buf)
                written += Int64(buf.count)
            }
            try handle.close()
            var verifiedHash: String?
            if let expectedSHA256 {
                onVerifying?()
                let actual = try await Self.computeSHA256(of: resolvedDest)
                if actual != expectedSHA256 {
                    throw DownloadEngineError.checksumMismatch(expected: expectedSHA256, actual: actual)
                }
                verifiedHash = actual
            }
            let finalTotal = Self.monotonicTotalBytes(total: baseTotal, completed: written)
            let finalFrac = finalTotal > 0 ? min(1.0, Double(written) / Double(finalTotal)) : 1.0
            onProgress?(
                SharedDownloadBadgeSnapshot(
                    taskID: request.taskID,
                    engineKind: .nativeURLSession,
                    connections: 1,
                    bytesPerSec: 0,
                    progress: finalFrac,
                    resumable: request.allowResume
                ),
                written,
                finalTotal,
                nil,
                0
            )
            return EngineDownloadResult(
                fileURL: resolvedDest,
                engineKind: .nativeURLSession,
                bytesWritten: written,
                httpStatus: status,
                verifiedSHA256: verifiedHash,
                resolvedTitle: resolvedDest.lastPathComponent,
                resolvedDestinationURL: resolvedDest
            )
        }
    }

    static func uniqueDestinationURL(in dir: URL, preferredName: String) -> URL {
        let safe = DownloadRemoteFilename.sanitize(preferredName)
        let fm = FileManager.default
        let candidate = dir.appendingPathComponent(safe, isDirectory: false)
        if !fm.fileExists(atPath: candidate.path) && !fm.fileExists(atPath: "\(candidate.path).aria2") {
            return candidate
        }
        let ns = safe as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? safe : ns.deletingPathExtension
        for idx in 1...999 {
            let nextName = ext.isEmpty ? "\(stem) (\(idx))" : "\(stem) (\(idx)).\(ext)"
            let url = dir.appendingPathComponent(nextName, isDirectory: false)
            if !fm.fileExists(atPath: url.path) && !fm.fileExists(atPath: "\(url.path).aria2") {
                return url
            }
        }
        let fallback = ext.isEmpty
            ? "\(stem)-\(UUID().uuidString.prefix(6))"
            : "\(stem)-\(UUID().uuidString.prefix(6)).\(ext)"
        return dir.appendingPathComponent(fallback, isDirectory: false)
    }

    // MARK: - Non-Destructive Deletion Helper

    static func deleteTaskFiles(at path: String, mode: DownloadDeletionMode) throws {
        guard mode == .moveToTrash else { return }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        let downloadsDir = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first?.standardizedFileURL.path
        let configuredDir = ConfigStore.shared.snapshot.get().downloads.resolvedDirectoryURL.standardizedFileURL.path
        let tempDir = fm.temporaryDirectory.standardizedFileURL.path
        let protectedDirs = Set([home, downloadsDir, configuredDir, tempDir, "/"].compactMap { $0 })

        let targets = [path, "\(path).aria2", "\(path).part"]
        for item in targets where fm.fileExists(atPath: item) {
            let url = URL(fileURLWithPath: item).standardizedFileURL
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
               protectedDirs.contains(url.path) {
                continue
            }
            var trashed: NSURL?
            try fm.trashItem(at: url, resultingItemURL: &trashed)
        }
    }
}
