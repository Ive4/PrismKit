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
    case localModel = "local_model"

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
    var taskKind: DownloadTaskKind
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
    var prefersRemoteFilename: Bool = false

    init(
        taskID: UUID,
        aria2GID: String?,
        originKind: DownloadOriginKind,
        taskKind: DownloadTaskKind,
        title: String,
        sourceLabel: String,
        sanitizedURL: String,
        destinationPath: String,
        engineKind: DownloadEngineKind,
        status: DownloadTaskStatus,
        statusText: String?,
        completedBytes: Int64,
        totalBytes: Int64,
        bytesPerSec: Double,
        etaSeconds: Int64?,
        connections: Int,
        bitfield: String?,
        numPieces: Int,
        expectedSHA256: String?,
        verifiedSHA256: String?,
        resumable: Bool,
        errorCode: String?,
        errorMessage: String?,
        createdAt: Date,
        updatedAt: Date,
        childFileCount: Int,
        completedFileCount: Int,
        prefersRemoteFilename: Bool = false
    ) {
        self.taskID = taskID
        self.aria2GID = aria2GID
        self.originKind = originKind
        self.taskKind = taskKind
        self.title = title
        self.sourceLabel = sourceLabel
        self.sanitizedURL = sanitizedURL
        self.destinationPath = destinationPath
        self.engineKind = engineKind
        self.status = status
        self.statusText = statusText
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.bytesPerSec = bytesPerSec
        self.etaSeconds = etaSeconds
        self.connections = connections
        self.bitfield = bitfield
        self.numPieces = numPieces
        self.expectedSHA256 = expectedSHA256
        self.verifiedSHA256 = verifiedSHA256
        self.resumable = resumable
        self.errorCode = errorCode
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.childFileCount = childFileCount
        self.completedFileCount = completedFileCount
        self.prefersRemoteFilename = prefersRemoteFilename
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        taskID = try c.decode(UUID.self, forKey: .taskID)
        aria2GID = try c.decodeIfPresent(String.self, forKey: .aria2GID)
        originKind = try c.decode(DownloadOriginKind.self, forKey: .originKind)
        taskKind = try c.decode(DownloadTaskKind.self, forKey: .taskKind)
        title = try c.decode(String.self, forKey: .title)
        sourceLabel = try c.decode(String.self, forKey: .sourceLabel)
        sanitizedURL = try c.decode(String.self, forKey: .sanitizedURL)
        destinationPath = try c.decode(String.self, forKey: .destinationPath)
        engineKind = try c.decode(DownloadEngineKind.self, forKey: .engineKind)
        status = try c.decode(DownloadTaskStatus.self, forKey: .status)
        statusText = try c.decodeIfPresent(String.self, forKey: .statusText)
        completedBytes = try c.decode(Int64.self, forKey: .completedBytes)
        totalBytes = try c.decode(Int64.self, forKey: .totalBytes)
        bytesPerSec = try c.decode(Double.self, forKey: .bytesPerSec)
        etaSeconds = try c.decodeIfPresent(Int64.self, forKey: .etaSeconds)
        connections = try c.decode(Int.self, forKey: .connections)
        bitfield = try c.decodeIfPresent(String.self, forKey: .bitfield)
        numPieces = try c.decode(Int.self, forKey: .numPieces)
        expectedSHA256 = try c.decodeIfPresent(String.self, forKey: .expectedSHA256)
        verifiedSHA256 = try c.decodeIfPresent(String.self, forKey: .verifiedSHA256)
        resumable = try c.decode(Bool.self, forKey: .resumable)
        errorCode = try c.decodeIfPresent(String.self, forKey: .errorCode)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        childFileCount = try c.decode(Int.self, forKey: .childFileCount)
        completedFileCount = try c.decode(Int.self, forKey: .completedFileCount)
        prefersRemoteFilename = try c.decodeIfPresent(Bool.self, forKey: .prefersRemoteFilename) ?? false
    }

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

// MARK: - Remote Filename Resolution

enum DownloadRemoteFilename {
    private static let genericStemSet: Set<String> = [
        "download", "latest", "uc", "get", "file", "attachment", "export", "resolve", "raw", "blob",
    ]
    private static let scriptExtensions: Set<String> = [
        "php", "aspx", "asp", "jsp", "cgi", "do", "action",
    ]
    private static let rfc2047Regex = try? NSRegularExpression(
        pattern: #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#
    )

    static func sanitize(_ raw: String, fallback: String = "download.bin") -> String {
        let cleaned = sanitizeOptional(raw)
        return cleaned ?? fallback
    }

    private static func sanitizeOptional(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count >= 2,
              (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
                || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let normalizedSlashes = trimmed.replacingOccurrences(of: "\\", with: "/")
        let lastSegment = normalizedSlashes
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? ""
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(lastSegment.unicodeScalars.count)
        for scalar in lastSegment.unicodeScalars {
            guard scalar.value >= 0x20 && scalar.value != 0x7F else { continue }
            if scalar == "/" || scalar == "\\" || scalar == ":" {
                scalars.append("_")
            } else {
                scalars.append(scalar)
            }
        }
        var name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        if name.count > 180 {
            let url = URL(fileURLWithPath: name)
            let ext = url.pathExtension
            if !ext.isEmpty && ext.count < 20 {
                let stemMax = max(1, 180 - ext.count - 1)
                let stem = String(url.deletingPathExtension().lastPathComponent.prefix(stemMax))
                return "\(stem).\(ext)"
            }
            return String(name.prefix(180))
        }
        return name
    }

    static func parseContentDisposition(_ header: String?) -> String? {
        guard let header, !header.isEmpty else { return nil }
        let repairedHeader = repairMojibakeUTF8(header)
        let parts = splitSemicolonParameters(repairedHeader)
        guard !parts.isEmpty else { return nil }

        var extendedName: String?
        var plainName: String?

        for part in parts.dropFirst() {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eq].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rawValue = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawValue.isEmpty else { continue }

            if key == "filename*" {
                let unquoted = unquoteParameterValue(rawValue)
                if let decoded = decodeRFC5987(unquoted), let clean = sanitizeOptional(decoded) {
                    extendedName = clean
                }
            } else if key == "filename", plainName == nil {
                let unquoted = unquoteParameterValue(rawValue)
                let decoded = decodePlainFilenameParameter(unquoted)
                if let clean = sanitizeOptional(decoded) {
                    plainName = clean
                }
            }
        }

        return extendedName ?? plainName
    }

    static func parseQueryEmbeddedFilename(_ url: URL?) -> String? {
        guard let url,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              !items.isEmpty else {
            return nil
        }

        var map: [String: String] = [:]
        for item in items {
            let key = item.name.lowercased()
            if let value = item.value, !value.isEmpty, map[key] == nil {
                map[key] = value
            }
        }

        for dispKey in ["response-content-disposition", "rscd"] {
            if let raw = map[dispKey] {
                if let parsed = parseContentDisposition(raw) {
                    return parsed
                }
                if let decoded = raw.removingPercentEncoding, let parsed = parseContentDisposition(decoded) {
                    return parsed
                }
                if let fallbackClean = sanitizeOptional(raw.removingPercentEncoding ?? raw),
                   !isGenericEndpointName(fallbackClean) {
                    return fallbackClean
                }
            }
        }

        for nameKey in ["attname", "filename", "file_name"] {
            if let raw = map[nameKey], let clean = sanitizeOptional(raw.removingPercentEncoding ?? raw) {
                return clean
            }
        }

        if let raw = map["download"] {
            let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower != "1" && lower != "true" && lower != "yes" {
                let candidate = raw.removingPercentEncoding ?? raw
                if !URL(fileURLWithPath: candidate).pathExtension.isEmpty,
                   let clean = sanitizeOptional(candidate) {
                    return clean
                }
            }
        }
        return nil
    }

    static func extractURLPathFilename(_ url: URL?) -> String? {
        guard let url else { return nil }
        let leaf = url.lastPathComponent
        guard !leaf.isEmpty, leaf != "/" else { return nil }
        let decoded = leaf.removingPercentEncoding ?? leaf
        return sanitizeOptional(decoded)
    }

    static func isGenericEndpointName(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return true }
        let url = URL(fileURLWithPath: lower)
        let ext = url.pathExtension
        if scriptExtensions.contains(ext) { return true }
        if ext.isEmpty && genericStemSet.contains(lower) { return true }
        return false
    }

    static func resolve(
        originalURL: URL,
        finalURL: URL?,
        contentDisposition: String?,
        suggestedFilename: String?,
        fallback: String
    ) -> String {
        if let cdName = parseContentDisposition(contentDisposition) {
            return sanitize(cdName, fallback: fallback)
        }
        if let queryName = parseQueryEmbeddedFilename(finalURL) ?? parseQueryEmbeddedFilename(originalURL) {
            return sanitize(queryName, fallback: fallback)
        }
        if let finalPath = extractURLPathFilename(finalURL), !isGenericEndpointName(finalPath) {
            return sanitize(finalPath, fallback: fallback)
        }
        if let suggested = suggestedFilename {
            let repaired = repairMojibakeUTF8(suggested)
            let decoded = decodeRFC2047IfNeeded(repaired)
            if let clean = sanitizeOptional(decoded),
               clean.lowercased() != "unknown",
               (!isGenericEndpointName(clean) || !URL(fileURLWithPath: clean).pathExtension.isEmpty) {
                return sanitize(clean, fallback: fallback)
            }
        }
        if let anyPath = extractURLPathFilename(finalURL) ?? extractURLPathFilename(originalURL) {
            return sanitize(anyPath, fallback: fallback)
        }
        return sanitize(fallback, fallback: "download.bin")
    }

    static func placeholderTitle(for url: URL, taskID: UUID) -> String {
        if let queryName = parseQueryEmbeddedFilename(url) {
            return queryName
        }
        if let pathName = extractURLPathFilename(url) {
            return pathName
        }
        return "download-\(taskID.uuidString.prefix(8))"
    }

    static func repairMojibakeUTF8(_ raw: String) -> String {
        var hasHighLatin1 = false
        var bytes: [UInt8] = []
        bytes.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            guard scalar.value <= 0xFF else {
                return raw
            }
            if scalar.value >= 0x80 {
                hasHighLatin1 = true
            }
            bytes.append(UInt8(scalar.value))
        }
        guard hasHighLatin1,
              let utf8 = String(data: Data(bytes), encoding: .utf8),
              utf8.unicodeScalars.contains(where: { $0.value > 0x7F }) else {
            return raw
        }
        return utf8
    }

    private static func splitSemicolonParameters(_ header: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in header {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inQuotes {
                current.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
                continue
            }
            if ch == ";" && !inQuotes {
                result.append(current)
                current = ""
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func unquoteParameterValue(_ value: String) -> String {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") else {
            return trimmed
        }
        trimmed = String(trimmed.dropFirst().dropLast())
        var out = ""
        var escaped = false
        for ch in trimmed {
            if escaped {
                out.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private static func decodeRFC5987(_ value: String) -> String? {
        let parts = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
        if parts.count == 3 {
            let charset = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let encoded = String(parts[2])
            guard let bytes = percentDecodeBytes(encoded) else {
                return encoded.removingPercentEncoding ?? encoded
            }
            if charset == "iso-8859-1" || charset == "latin1" {
                return String(data: bytes, encoding: .isoLatin1)
            }
            return String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1)
        }
        return value.removingPercentEncoding ?? value
    }

    private static func decodePlainFilenameParameter(_ value: String) -> String {
        let repaired = repairMojibakeUTF8(value)
        let rfcDecoded = decodeRFC2047IfNeeded(repaired)
        if rfcDecoded != repaired {
            return rfcDecoded
        }
        if rfcDecoded.contains("%"),
           let bytes = percentDecodeBytes(rfcDecoded),
           let decoded = String(data: bytes, encoding: .utf8),
           !decoded.isEmpty {
            return decoded
        }
        return rfcDecoded
    }

    private static func decodeRFC2047IfNeeded(_ value: String) -> String {
        guard let regex = rfc2047Regex, value.contains("=?") else { return value }
        let ns = value as NSString
        let matches = regex.matches(in: value, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return value }

        var result = ""
        var cursor = 0
        for match in matches {
            let fullRange = match.range
            if fullRange.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
            }
            let charset = ns.substring(with: match.range(at: 1)).lowercased()
            let encodingFlag = ns.substring(with: match.range(at: 2)).uppercased()
            let payload = ns.substring(with: match.range(at: 3))
            let decodedData: Data?
            if encodingFlag == "B" {
                decodedData = Data(base64Encoded: payload)
            } else if encodingFlag == "Q" {
                decodedData = decodeQuotedPrintableBytes(payload)
            } else {
                decodedData = nil
            }
            if let data = decodedData {
                if charset == "iso-8859-1" || charset == "latin1" {
                    result += String(data: data, encoding: .isoLatin1) ?? ns.substring(with: fullRange)
                } else {
                    result += String(data: data, encoding: .utf8) ?? ns.substring(with: fullRange)
                }
            } else {
                result += ns.substring(with: fullRange)
            }
            cursor = fullRange.location + fullRange.length
        }
        if cursor < ns.length {
            result += ns.substring(from: cursor)
        }
        return result
    }

    private static func decodeQuotedPrintableBytes(_ text: String) -> Data {
        let bytes = Array(text.utf8)
        var out = Data()
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x5F { // '_' -> space
                out.append(0x20)
                i += 1
            } else if b == 0x3D, i + 2 < bytes.count,
                      let hi = hexValue(bytes[i + 1]),
                      let lo = hexValue(bytes[i + 2]) {
                out.append((hi << 4) | lo)
                i += 3
            } else {
                out.append(b)
                i += 1
            }
        }
        return out
    }

    private static func percentDecodeBytes(_ text: String) -> Data? {
        let bytes = Array(text.utf8)
        var out = Data()
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x25, i + 2 < bytes.count,
               let hi = hexValue(bytes[i + 1]),
               let lo = hexValue(bytes[i + 2]) {
                out.append((hi << 4) | lo)
                i += 3
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return out
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }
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
