// SPDX-License-Identifier: MIT

import CFNetwork
import Foundation

// MARK: - Persistent Download Configuration

enum DownloadProxyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case systemHTTP
    case direct
    case custom

    var id: Self { self }

    var title: String {
        switch self {
        case .systemHTTP: L("跟随系统 HTTP(S)")
        case .direct: L("直连")
        case .custom: L("自定义 HTTP(S) 代理")
        }
    }
}

enum DownloadClipboardMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case onNewDownloadSheet
    case onAppActivate

    var id: Self { self }

    var title: String {
        switch self {
        case .off: L("关闭")
        case .onNewDownloadSheet: L("仅打开「新建下载」时")
        case .onAppActivate: L("切回 PrismKit 时轻提示")
        }
    }
}

enum DownloadRestartPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case keepPaused
    case autoResume

    var id: Self { self }

    var title: String {
        switch self {
        case .keepPaused: L("保持暂停待手动恢复")
        case .autoResume: L("自动恢复未完成任务")
        }
    }
}

struct DownloadConfig: Codable, Equatable, Sendable {
    var enabled = true
    var openShortcut: WinShortcut?
    var customAria2Path = ""
    var defaultDirectory = ""
    var maxConcurrentDownloads = 2
    var maxConnectionsPerServer = 8
    var speedLimitEnabled = false
    var speedLimitMBps = 10
    var idleAutoShutdownEnabled = true
    var idleTimeoutSeconds = 300
    var proxyMode: DownloadProxyMode = .systemHTTP
    var customProxyURL = ""
    var clipboardDetectionMode: DownloadClipboardMode = .onNewDownloadSheet
    var restartResumePolicy: DownloadRestartPolicy = .keepPaused
    var notifyOnComplete = true
    var muteNotificationsInPresentationMode = true
    var confirmOnQuitWithActiveDownloads = true
    var enableMagnetBT = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DownloadConfig()
        enabled = c.value(.enabled, default: d.enabled)
        openShortcut = try? c.decodeIfPresent(WinShortcut.self, forKey: .openShortcut)
        customAria2Path = c.value(.customAria2Path, default: d.customAria2Path)
        defaultDirectory = c.value(.defaultDirectory, default: d.defaultDirectory)
        maxConcurrentDownloads = min(max(c.value(.maxConcurrentDownloads, default: d.maxConcurrentDownloads), 1), 5)
        maxConnectionsPerServer = min(max(c.value(.maxConnectionsPerServer, default: d.maxConnectionsPerServer), 1), 16)
        speedLimitEnabled = c.value(.speedLimitEnabled, default: d.speedLimitEnabled)
        speedLimitMBps = min(max(c.value(.speedLimitMBps, default: d.speedLimitMBps), 1), 1000)
        idleAutoShutdownEnabled = c.value(.idleAutoShutdownEnabled, default: d.idleAutoShutdownEnabled)
        idleTimeoutSeconds = min(max(c.value(.idleTimeoutSeconds, default: d.idleTimeoutSeconds), 60), 3600)
        proxyMode = c.value(.proxyMode, default: d.proxyMode)
        customProxyURL = c.value(.customProxyURL, default: d.customProxyURL)
        clipboardDetectionMode = c.value(.clipboardDetectionMode, default: d.clipboardDetectionMode)
        restartResumePolicy = c.value(.restartResumePolicy, default: d.restartResumePolicy)
        notifyOnComplete = c.value(.notifyOnComplete, default: d.notifyOnComplete)
        muteNotificationsInPresentationMode = c.value(.muteNotificationsInPresentationMode, default: d.muteNotificationsInPresentationMode)
        confirmOnQuitWithActiveDownloads = c.value(.confirmOnQuitWithActiveDownloads, default: d.confirmOnQuitWithActiveDownloads)
        enableMagnetBT = c.value(.enableMagnetBT, default: d.enableMagnetBT)
    }

    var resolvedDirectoryURL: URL {
        let trimmed = defaultDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    var aria2SpeedLimitString: String? {
        guard speedLimitEnabled else { return nil }
        return "\(min(max(speedLimitMBps, 1), 1000))M"
    }
}

// MARK: - Unified Task & Engine Models

enum DownloadOriginKind: String, Codable, Equatable, Sendable {
    case userManual = "user_manual"
    case appUpdate = "app_update"
    case archive7zz = "archive_7zz"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = DownloadOriginKind(rawValue: raw) ?? .userManual
    }
}

enum DownloadTaskKind: String, Codable, Equatable, Sendable {
    case systemComponent
    case genericFile

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = DownloadTaskKind(rawValue: raw) ?? .genericFile
    }
}

enum DownloadEngineKind: String, Codable, Equatable, Sendable {
    case aria2
    case nativeURLSession = "native_url_session"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = DownloadEngineKind(rawValue: raw) ?? .nativeURLSession
    }
}

enum DownloadTaskStatus: String, Codable, Equatable, Sendable {
    case queued
    case active
    case paused
    case verifying
    case completed
    case failed
    case cancelled

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = DownloadTaskStatus(rawValue: raw) ?? .cancelled
    }

    var isActive: Bool {
        switch self {
        case .queued, .active, .verifying: true
        default: false
        }
    }

    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled: true
        default: false
        }
    }
}

enum DownloadEngineState: Equatable, Sendable {
    case aria2Running(version: String)
    case aria2Starting
    case nativeFallback(reason: String?)
    case idleStandby(version: String?)
    case engineError(reason: String)
}

enum DownloadDeletionMode: String, Codable, Equatable, Sendable {
    case recordOnly
    case moveToTrash
}

enum DownloadSegmentState: Equatable, Sendable {
    case empty
    case active
    case completed
}

struct DownloadTaskRecord: Codable, Equatable, Identifiable, Sendable {
    var id: UUID { taskID }
    let taskID: UUID
    var aria2GID: String?
    let originKind: DownloadOriginKind
    let taskKind: DownloadTaskKind
    var title: String
    var sourceLabel: String
    var sanitizedURL: String
    var destinationPath: String
    var engineKind: DownloadEngineKind
    var status: DownloadTaskStatus
    var statusText: String?
    var completedBytes: Int64
    var totalBytes: Int64
    var bytesPerSec: Double
    var etaSeconds: Int64?
    var connections: Int
    var bitfield: String?
    var numPieces: Int
    var expectedSHA256: String?
    var verifiedSHA256: String?
    var resumable: Bool
    var errorCode: String?
    var errorMessage: String?
    let createdAt: Date
    var updatedAt: Date
    var childFileCount: Int
    var completedFileCount: Int

    var progressFraction: Double {
        guard totalBytes > 0 else { return status == .completed ? 1.0 : 0.0 }
        return min(1.0, max(0.0, Double(completedBytes) / Double(totalBytes)))
    }

    var isBitTorrentLike: Bool {
        sanitizedURL.lowercased().hasPrefix("magnet:?")
            || sourceLabel == "Torrent"
            || sourceLabel == "Magnet"
    }

    func sampledSegments(bucketCount: Int = 32) -> [DownloadSegmentState] {
        guard let bitfield, !bitfield.isEmpty, numPieces > 0, bucketCount > 0 else {
            return []
        }
        var bits: [Bool] = []
        bits.reserveCapacity(bitfield.count * 4)
        for ch in bitfield {
            guard let nib = Int(String(ch), radix: 16) else { return [] }
            bits.append((nib & 0b1000) != 0)
            bits.append((nib & 0b0100) != 0)
            bits.append((nib & 0b0010) != 0)
            bits.append((nib & 0b0001) != 0)
        }
        let usable = min(numPieces, bits.count)
        guard usable > 0 else { return [] }
        let buckets = min(bucketCount, usable)
        var out: [DownloadSegmentState] = []
        out.reserveCapacity(buckets)
        for b in 0..<buckets {
            let start = (b * usable) / buckets
            let end = max(start + 1, ((b + 1) * usable) / buckets)
            let slice = bits[start..<min(end, usable)]
            let doneCount = slice.reduce(0) { $0 + ($1 ? 1 : 0) }
            if doneCount == slice.count {
                out.append(.completed)
            } else if doneCount > 0 {
                out.append(.active)
            } else {
                out.append(.empty)
            }
        }
        return out
    }
}

struct SharedDownloadBadgeSnapshot: Equatable, Sendable {
    let taskID: UUID
    let engineKind: DownloadEngineKind
    let connections: Int
    let bytesPerSec: Double
    let progress: Double
    let resumable: Bool
}

// MARK: - Redaction

enum DownloadRedactor {
    private static let patterns: [(regex: NSRegularExpression, template: String)] = {
        let specs: [(String, String)] = [
            (#"(?i)(Bearer\s+)[A-Za-z0-9._\-]{8,}"#, "$1[REDACTED]"),
            (#"\b(sk-|ghp_|gho_|hf_|ms-|xox[baprs]-)[A-Za-z0-9_\-]{8,}"#, "$1[REDACTED]"),
            (#"(?i)(rpc-secret\s*[:=]\s*)\S+"#, "$1[REDACTED]"),
            (#"(?i)(token:)[A-Za-z0-9_\-]{8,}"#, "$1[REDACTED]"),
            (#"(?i)([?&](?:token|sig|signature|access_token|api_key|key|x-amz-signature|x-amz-credential|x-amz-security-token)=)[^&\s"'<>]+"#, "$1[REDACTED]"),
            (#"(https?://)[^/\s:@]+:[^/\s@]+@"#, "$1[REDACTED]@"),
            (#"\b[0-9a-fA-F]{64}\b"#, "[REDACTED]"),
        ]
        return specs.compactMap { pattern, template in
            (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
        }
    }()

    private static let signedQueryKeys: Set<String> = [
        "token",
        "sig",
        "signature",
        "access_token",
        "x-amz-signature",
        "x-amz-credential",
        "x-amz-security-token",
        "expires",
        "policy",
        "key-pair-id",
        "authorization",
    ]

    static func redact(_ raw: String, extraSecrets: [String] = []) -> String {
        var result = raw
        for secret in extraSecrets where secret.count >= 4 {
            result = result.replacingOccurrences(of: secret, with: "[REDACTED]")
        }
        for (regex, template) in patterns {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return result
    }

    private static let sensitiveHeaderKeys: Set<String> = [
        "authorization",
        "cookie",
        "proxy-authorization",
        "x-api-key",
        "x-auth-token",
        "token",
    ]

    static func isMagnetURI(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("magnet:?") else { return false }
        let query = String(trimmed.dropFirst("magnet:?".count))
        return !query.isEmpty
    }

    static func hasSensitiveHeaders(_ headers: [String: String]) -> Bool {
        guard !headers.isEmpty else { return false }
        for (key, value) in headers where !value.isEmpty {
            let lower = key.lowercased()
            if sensitiveHeaderKeys.contains(lower) || lower.contains("token") || lower.contains("secret") {
                return true
            }
        }
        return false
    }

    static func hasSignedQuery(_ url: URL) -> Bool {
        if url.user != nil || url.password != nil {
            return true
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else {
            return false
        }
        return items.contains { signedQueryKeys.contains($0.name.lowercased()) }
    }

    static func sanitizeURLString(_ raw: String) -> String {
        guard let url = URL(string: raw) else {
            return redact(raw)
        }
        guard hasSignedQuery(url),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return redact(raw)
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.string ?? redact(raw)
    }
}

// MARK: - Proxy Compatibility Detector

enum DownloadDetectedProxy: Equatable, Sendable {
    case direct
    case http(String)
    case socks5Only(String)
}

enum DownloadProxyDetector {
    static func systemProxyDictionary() -> [String: Any] {
        guard let unmanaged = CFNetworkCopySystemProxySettings() else {
            return [:]
        }
        return (unmanaged.takeRetainedValue() as? [String: Any]) ?? [:]
    }

    static func detect(
        config: DownloadConfig,
        systemSettings: [String: Any]? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DownloadDetectedProxy {
        switch config.proxyMode {
        case .direct:
            return .direct
        case .custom:
            let trimmed = config.customProxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .direct }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("socks") {
                return .socks5Only(DownloadRedactor.sanitizeURLString(trimmed))
            }
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                return .http(trimmed)
            }
            return .direct
        case .systemHTTP:
            break
        }

        let settings = systemSettings ?? systemProxyDictionary()
        if let httpEnable = settings["HTTPEnable"] as? NSNumber, httpEnable.intValue == 1,
           let host = settings["HTTPProxy"] as? String, !host.isEmpty,
           let port = settings["HTTPPort"] as? NSNumber, port.intValue > 0 {
            return .http("http://\(host):\(port.intValue)")
        }
        if let httpsEnable = settings["HTTPSEnable"] as? NSNumber, httpsEnable.intValue == 1,
           let host = settings["HTTPSProxy"] as? String, !host.isEmpty,
           let port = settings["HTTPSPort"] as? NSNumber, port.intValue > 0 {
            return .http("http://\(host):\(port.intValue)")
        }

        var socksCandidate: String?
        if let socksEnable = settings["SOCKSEnable"] as? NSNumber, socksEnable.intValue == 1,
           let host = settings["SOCKSProxy"] as? String, !host.isEmpty,
           let port = settings["SOCKSPort"] as? NSNumber, port.intValue > 0 {
            socksCandidate = "socks5://\(host):\(port.intValue)"
        }

        for key in ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"] {
            guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { continue }
            let lower = raw.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                return .http(raw)
            }
            if lower.hasPrefix("socks"), socksCandidate == nil {
                socksCandidate = DownloadRedactor.sanitizeURLString(raw)
            }
        }

        if let socksCandidate {
            return .socks5Only(socksCandidate)
        }
        return .direct
    }
}

// MARK: - Disk Space Preflight (1.25x)

enum DownloadDiskPreflight {
    static let requiredMultiplier: Double = 1.25

    struct CheckResult: Equatable, Sendable {
        let ok: Bool
        let requiredBytes: Int64
        let availableBytes: Int64

        var shortfallBytes: Int64 {
            max(0, requiredBytes - availableBytes)
        }
    }

    static func requiredBytes(for expectedBytes: Int64) -> Int64 {
        guard expectedBytes > 0 else { return 0 }
        return Int64((Double(expectedBytes) * requiredMultiplier).rounded(.up))
    }

    static func availableDiskBytes(at directory: URL) -> Int64 {
        let fm = FileManager.default
        var probe = directory
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let basic = values?.volumeAvailableCapacity {
            return Int64(basic)
        }
        return 0
    }

    static func check(
        expectedBytes: Int64,
        destinationDirectory: URL,
        availableBytesOverride: Int64? = nil
    ) -> CheckResult {
        let req = requiredBytes(for: expectedBytes)
        let avail = availableBytesOverride ?? availableDiskBytes(at: destinationDirectory)
        return CheckResult(ok: avail >= req, requiredBytes: req, availableBytes: avail)
    }
}
