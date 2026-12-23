// SPDX-License-Identifier: MIT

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
}

struct EngineDownloadResult: Equatable, Sendable {
    let fileURL: URL
    let engineKind: DownloadEngineKind
    let bytesWritten: Int64
    let httpStatus: Int
}

enum DownloadEngineError: LocalizedError, Equatable, Sendable {
    case insufficientDisk(required: Int64, available: Int64)
    case httpStatus(Int)
    case invalidURL
    case emptyResponse
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .insufficientDisk(let required, let available):
            L("磁盘空间不足：至少需要 %@，当前可用 %@。", CleanerByteFormatter.format(required), CleanerByteFormatter.format(available))
        case .httpStatus(let code):
            L("下载失败（HTTP %ld）。", code)
        case .invalidURL:
            L("下载地址无效。")
        case .emptyResponse:
            L("未收到下载响应内容。")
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
        guard let ep = sidecar.currentEndpoint else { return }
        var opts: [String: String] = [
            "max-concurrent-downloads": String(min(max(config.maxConcurrentDownloads, 1), 5)),
            "max-overall-download-limit": config.aria2SpeedLimitString ?? "0",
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
        onProgress: (@Sendable (SharedDownloadBadgeSnapshot, Int64, Int64, String?, Int) -> Void)? = nil
    ) async throws -> EngineDownloadResult {
        guard !request.uris.isEmpty else {
            throw DownloadEngineError.invalidURL
        }
        let dir = request.destinationURL.deletingLastPathComponent()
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
        let isSigned = request.uris.contains { DownloadRedactor.hasSignedQuery($0) } || !request.headers.isEmpty
        let shouldPersistSession = request.allowSessionSave && !isSigned

        if canUseAria2(config: cfg), request.headers.isEmpty {
            do {
                let ep = try await ensureAria2Ready(config: cfg)
                let conns = min(max(request.maxConnections, 1), min(16, cfg.maxConnectionsPerServer))
                let opts = Aria2URIOptions(
                    directory: dir,
                    filename: request.destinationURL.lastPathComponent,
                    split: conns,
                    maxConnectionsPerServer: conns,
                    minSplitSize: request.minSplitSize,
                    checksumSHA256: request.expectedSHA256,
                    httpProxy: httpProxy,
                    continueDownload: request.allowResume,
                    allowOverwrite: true,
                    autoFileRenaming: false
                )
                let gid = try await sidecar.addURI(
                    endpoint: ep,
                    uris: request.uris.map(\.absoluteString),
                    options: opts
                )
                onTaskRegistered?(.aria2, gid)
                ensureAdaptivePollingRunning()

                while true {
                    if Task.isCancelled {
                        if shouldPersistSession {
                            try? await sidecar.pause(endpoint: ep, gid: gid)
                            try? await sidecar.saveSession(endpoint: ep)
                        } else {
                            try? await sidecar.forceRemove(endpoint: ep, gid: gid)
                            try? await sidecar.removeDownloadResult(endpoint: ep, gid: gid)
                        }
                        throw CancellationError()
                    }
                    let snap = try await sidecar.tellStatus(endpoint: ep, gid: gid)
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
                        if !shouldPersistSession {
                            try? await sidecar.removeDownloadResult(endpoint: ep, gid: gid)
                        }
                        let size = Int64((try? request.destinationURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                        return EngineDownloadResult(
                            fileURL: request.destinationURL,
                            engineKind: .aria2,
                            bytesWritten: size > 0 ? size : snap.totalLength,
                            httpStatus: 200
                        )
                    case "error":
                        try? await sidecar.removeDownloadResult(endpoint: ep, gid: gid)
                        throw DownloadEngineError.failed(snap.errorMessage ?? "aria2 error \(snap.errorCode ?? "")")
                    case "removed":
                        throw CancellationError()
                    default:
                        try? await Task.sleep(nanoseconds: 300_000_000)
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Log.download.warning("aria2 download failed for \(request.destinationURL.lastPathComponent, privacy: .public), falling back to native URLSession: \(DownloadRedactor.redact(error.localizedDescription), privacy: .public)")
            }
        }

        // Seamless native URLSession fallback with Range resume.
        onTaskRegistered?(.nativeURLSession, nil)
        return try await downloadViaNativeURLSession(request, onProgress: onProgress)
    }

    private func downloadViaNativeURLSession(
        _ request: EngineDownloadRequest,
        onProgress: (@Sendable (SharedDownloadBadgeSnapshot, Int64, Int64, String?, Int) -> Void)?
    ) async throws -> EngineDownloadResult {
        guard let url = request.uris.first else {
            throw DownloadEngineError.invalidURL
        }
        let fm = FileManager.default
        let dest = request.destinationURL
        var existingBytes: Int64 = 0
        if request.allowResume && fm.fileExists(atPath: dest.path) {
            existingBytes = Int64((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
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
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 416 && request.expectedSize > 0 && existingBytes >= request.expectedSize {
            return EngineDownloadResult(fileURL: dest, engineKind: .nativeURLSession, bytesWritten: existingBytes, httpStatus: 206)
        }
        guard (200..<300).contains(status) else {
            throw DownloadEngineError.httpStatus(status)
        }

        let append = status == 206 && existingBytes > 0
        if !append {
            existingBytes = 0
            fm.createFile(atPath: dest.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: dest)
        defer { try? handle.close() }
        if append {
            try handle.seekToEnd()
        }

        let responseTotal = (response as? HTTPURLResponse)?.expectedContentLength ?? -1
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
        return EngineDownloadResult(fileURL: dest, engineKind: .nativeURLSession, bytesWritten: written, httpStatus: status)
    }

    // MARK: - Non-Destructive Deletion Helper

    static func deleteTaskFiles(at path: String, mode: DownloadDeletionMode) throws {
        guard mode == .moveToTrash else { return }
        let fm = FileManager.default
        let targets = [path, "\(path).aria2", "\(path).part"]
        for item in targets where fm.fileExists(atPath: item) {
            let url = URL(fileURLWithPath: item)
            var trashed: NSURL?
            try fm.trashItem(at: url, resultingItemURL: &trashed)
        }
    }
}
