// SPDX-License-Identifier: MIT

import AppKit
import CoreImage
import CryptoKit
import Darwin
import Foundation
import Network
import Security
import SwiftUI
import UniformTypeIdentifiers

/// 扫码传手机：短文本直接生成离线二维码；其他内容与双向传输按需启动内存级自签名 TLS 1.2/1.3 局域网服务（证书指纹绑定 + 双向 HMAC 认证 + 6 位 SAS 核验码 + 本机确认），文件与预览走原生流式传输。
enum ClipboardPhoneShare {
    static let maxOfflineQRUTF8Bytes = 1200
    static let maxUploadTextBytes = 2 * 1024 * 1024
    static let maxUploadFileBytes: Int64 = 1024 * 1024 * 1024
    static let maxInlineTextUTF8Bytes = 16 * 1024
    static let autoStopInterval: TimeInterval = 1800

    struct ParsedHTTPHeader: Equatable {
        let method: String
        let path: String
        let httpVersion: String
        let headers: [String: String]

        var contentLength: Int64? {
            guard let raw = headers["content-length"] else { return nil }
            return Int64(raw.trimmingCharacters(in: .whitespaces))
        }

        var expectContinue: Bool {
            headers["expect"]?.lowercased().contains("100-continue") == true
        }

        var keepAlive: Bool {
            let tokens = (headers["connection"] ?? "")
                .lowercased()
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if tokens.contains("close") {
                return false
            }
            if httpVersion == "HTTP/1.1" {
                return true
            }
            return tokens.contains("keep-alive")
        }

        var cookies: [String: String] {
            ClipboardPhoneShare.parseCookies(headers["cookie"])
        }

        var rangeHeader: String? {
            headers["range"]
        }
    }

    static func parseHTTPHeaders(_ headerData: Data) -> ParsedHTTPHeader? {
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let firstLine = lines.first, !firstLine.isEmpty else { return nil }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget
        let httpVersion = parts.count >= 3 ? String(parts[2]).uppercased() : "HTTP/1.0"

        var map: [String: String] = [:]
        for rawLine in lines.dropFirst() {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            map[key] = val
        }
        return ParsedHTTPHeader(method: method, path: path, httpVersion: httpVersion, headers: map)
    }

    static func parseCookies(_ headerValue: String?) -> [String: String] {
        guard let headerValue, !headerValue.isEmpty else { return [:] }
        var result: [String: String] = [:]
        for part in headerValue.split(separator: ";") {
            guard let eq = part.firstIndex(of: "=") else { continue }
            let key = part[..<eq].trimmingCharacters(in: .whitespaces)
            let value = part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            result[key] = value
        }
        return result
    }

    static func parseByteRange(_ raw: String, totalLength: Int64) -> ClosedRange<Int64>? {
        guard totalLength > 0 else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        guard !spec.isEmpty, !spec.contains(",") else { return nil }
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let startStr = parts[0].trimmingCharacters(in: .whitespaces)
        let endStr = parts[1].trimmingCharacters(in: .whitespaces)

        if startStr.isEmpty {
            guard !endStr.isEmpty, let suffix = Int64(endStr), suffix > 0 else { return nil }
            let start = max(0, totalLength - suffix)
            return start...(totalLength - 1)
        }
        guard let start = Int64(startStr), start >= 0, start < totalLength else { return nil }
        if endStr.isEmpty {
            return start...(totalLength - 1)
        }
        guard let end = Int64(endStr), end >= start else { return nil }
        return start...min(end, totalLength - 1)
    }

    static func contentDisposition(inline: Bool, filename: String) -> String {
        let safe = sanitizeUploadFilename(filename)
        let type = inline ? "inline" : "attachment"
        let asciiFallbackScalars: [UnicodeScalar] = safe.unicodeScalars.map { scalar in
            if scalar.value >= 0x20 && scalar.value <= 0x7E && scalar != "\"" && scalar != "\\" {
                return scalar
            }
            return "_"
        }
        var asciiFallback = String(String.UnicodeScalarView(asciiFallbackScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if asciiFallback.isEmpty {
            asciiFallback = "download.bin"
        }

        let attrSafe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$&+-.^_`|~".utf8)
        let hexDigits = Array("0123456789ABCDEF".utf8)
        var encoded = ""
        for byte in safe.utf8 {
            if attrSafe.contains(byte) {
                encoded.append(Character(UnicodeScalar(byte)))
            } else {
                encoded.append("%")
                encoded.append(Character(UnicodeScalar(hexDigits[Int(byte >> 4)])))
                encoded.append(Character(UnicodeScalar(hexDigits[Int(byte & 0x0F)])))
            }
        }
        return "\(type); filename=\"\(asciiFallback)\"; filename*=UTF-8''\(encoded)"
    }

    static func normalizePeerIP(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let zone = trimmed.firstIndex(of: "%") {
            trimmed = String(trimmed[..<zone])
        }
        if trimmed.lowercased().hasPrefix("::ffff:") {
            return String(trimmed.dropFirst(7))
        }
        return trimmed
    }

    static func shouldBlockNewPeerWhenCollapsed(
        qrCollapsed: Bool,
        hasApprovedSessions: Bool,
        isApprovedPeerIP: Bool
    ) -> Bool {
        qrCollapsed && hasApprovedSessions && !isApprovedPeerIP
    }

    static func sanitizeUploadFilename(_ raw: String) -> String {
        let decoded = raw.removingPercentEncoding ?? raw
        let normalizedSlashes = decoded.replacingOccurrences(of: "\\", with: "/")
        let lastComponent = normalizedSlashes.split(separator: "/").last.map(String.init) ?? ""
        var cleanedScalars: [UnicodeScalar] = []
        for scalar in lastComponent.unicodeScalars {
            guard scalar.value >= 0x20 && scalar.value != 0x7F else { continue }
            if scalar == "/" || scalar == "\\" || scalar == ":" {
                cleanedScalars.append("_")
            } else {
                cleanedScalars.append(scalar)
            }
        }
        var name = String(String.UnicodeScalarView(cleanedScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." {
            return "upload.bin"
        }
        if name.count > 120 {
            let url = URL(fileURLWithPath: name)
            let ext = url.pathExtension
            if !ext.isEmpty && ext.count < 16 {
                let stemMax = max(1, 120 - ext.count - 1)
                let stem = String(url.deletingPathExtension().lastPathComponent.prefix(stemMax))
                return "\(stem).\(ext)"
            }
            return String(name.prefix(120))
        }
        return name
    }

    static func uniqueDownloadURL(in directory: URL, filename: String) -> URL {
        let fm = FileManager.default
        let safe = sanitizeUploadFilename(filename)
        let direct = directory.appendingPathComponent(safe)
        if !fm.fileExists(atPath: direct.path) {
            return direct
        }
        let ext = direct.pathExtension
        let stem = direct.deletingPathExtension().lastPathComponent
        for index in 2...999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let fallbackName = ext.isEmpty
            ? "\(stem)-\(UUID().uuidString.prefix(6))"
            : "\(stem)-\(UUID().uuidString.prefix(6)).\(ext)"
        return directory.appendingPathComponent(fallbackName)
    }

    struct LocalAddress: Identifiable, Equatable {
        let interface: String
        let ip: String
        var id: String { "\(interface):\(ip)" }
    }

    /// 生成锐利无抗锯齿模糊的二维码位图（`kCGInterpolationNone`）。
    static func generateQRCode(for payload: String, size: CGFloat = 220) -> NSImage? {
        guard !payload.isEmpty, size > 0,
              let data = payload.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }

        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let ciContext = CIContext(options: nil)
        guard let smallCG = ciContext.createCGImage(output, from: extent) else { return nil }

        let moduleScale = max(1, Int(floor((size * 2.0) / extent.width)))
        let targetPixels = max(Int(extent.width) * moduleScale, Int(extent.width))
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let cgContext = CGContext(
            data: nil,
            width: targetPixels,
            height: targetPixels,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }

        cgContext.interpolationQuality = .none
        cgContext.setFillColor(gray: 1, alpha: 1)
        cgContext.fill(CGRect(x: 0, y: 0, width: targetPixels, height: targetPixels))
        cgContext.draw(smallCG, in: CGRect(x: 0, y: 0, width: targetPixels, height: targetPixels))
        guard let scaledCG = cgContext.makeImage() else { return nil }
        return NSImage(cgImage: scaledCG, size: NSSize(width: size, height: size))
    }

    static func makeRandomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// 枚举当前可用局域网 IPv4 地址，优先排列 Wi-Fi / 以太网及私有网段。
    static func localLANIPv4Addresses() -> [LocalAddress] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var found: [LocalAddress] = []
        var seenIPs = Set<String>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            var sinAddr = sin.sin_addr
            guard inet_ntop(AF_INET, &sinAddr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let ip = String(cString: buffer)
            guard !ip.hasPrefix("169.254."), !ip.hasPrefix("127."), seenIPs.insert(ip).inserted else { continue }

            let name = String(cString: current.pointee.ifa_name)
            found.append(LocalAddress(interface: name, ip: ip))
        }

        return found.sorted { lhs, rhs in
            priorityScore(lhs) < priorityScore(rhs)
        }
    }

    private static func priorityScore(_ entry: LocalAddress) -> (Int, Int, String) {
        let ifaceRank: Int
        if entry.interface == "en0" {
            ifaceRank = 0
        } else if entry.interface.hasPrefix("en") {
            ifaceRank = 1
        } else if entry.interface.hasPrefix("bridge") {
            ifaceRank = 2
        } else {
            ifaceRank = 3
        }
        let privateRank = isPrivateIPv4(entry.ip) ? 0 : 1
        return (ifaceRank, privateRank, entry.interface)
    }

    private static func isPrivateIPv4(_ ip: String) -> Bool {
        if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") { return true }
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts[0] == 172 else { return false }
        return (16...31).contains(parts[1])
    }

    static func mimeType(forExtension ext: String) -> String {
        let lower = ext.lowercased()
        if let type = UTType(filenameExtension: lower)?.preferredMIMEType {
            return type
        }
        switch lower {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "txt", "log", "md": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}

@MainActor
enum PhoneSharePresenter {
    private static let controller = PhoneShareWindowController()

    static func show(text: String) {
        controller.show(text: text)
    }

    static func show(imageData: Data, filename: String) {
        controller.show(imageData: imageData, filename: filename)
    }

    static func show(fileURL: URL) {
        controller.show(fileURL: fileURL)
    }

    static func showReceiveFromPhone() {
        controller.showReceiveFromPhone()
    }

    static func stopAll() {
        controller.stopAll()
    }
}

// MARK: - 局域网 TLS 1.2/1.3 双向认证与原生流式互传服务

struct PhoneShareApprovalRequest: Identifiable, Equatable, Sendable {
    let id: String
    let peerIP: String
    let deviceName: String
    let pairingCode: String
}

struct PhoneShareApprovedClient: Identifiable, Equatable, Sendable {
    let id: String
    let peerIP: String
    let deviceName: String
}

struct PhoneShareOutgoingItem: Identifiable, Equatable, Sendable {
    let id: String
    let kind: String
    let title: String
    let filename: String
    let mimeType: String
    let byteCount: Int64
    let inlineText: String?
    let createdAt: Date
    let isTemporaryArchive: Bool
}

enum PhoneSharePayload {
    case receiveOnly
    case text(String)
    case data(Data, filename: String, mimeType: String)
    case file(URL, filename: String, mimeType: String, byteCount: Int64)

    var isImage: Bool {
        switch self {
        case .receiveOnly, .text: return false
        case .data(_, _, let mime), .file(_, _, let mime, _):
            return mime.hasPrefix("image/")
        }
    }

    var displayName: String {
        switch self {
        case .receiveOnly: return L("手机互传")
        case .text: return L("文本片段")
        case .data(_, let filename, _), .file(_, let filename, _, _): return filename
        }
    }

    var byteCount: Int64 {
        switch self {
        case .receiveOnly: return 0
        case .text(let s): return Int64(s.utf8.count)
        case .data(let d, _, _): return Int64(d.count)
        case .file(let url, _, _, let fallback):
            if let actual = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value {
                return actual
            }
            return fallback
        }
    }

    var kindString: String {
        switch self {
        case .receiveOnly: return "receiveOnly"
        case .text: return "text"
        case .data, .file: return isImage ? "image" : "file"
        }
    }

    var resolvedFilename: String {
        switch self {
        case .receiveOnly: return ""
        case .text: return "clipboard.txt"
        case .data(_, let name, _), .file(_, let name, _, _): return name
        }
    }

    var resolvedMimeType: String {
        switch self {
        case .receiveOnly: return "application/octet-stream"
        case .text: return "text/plain; charset=utf-8"
        case .data(_, _, let mime), .file(_, _, let mime, _): return mime
        }
    }
}

final class PhoneShareHTTPServer {
    private struct ClientSession {
        enum Status {
            case pending
            case approved
            case rejected
        }

        let id: String
        let peerIP: String
        let deviceName: String
        let uaFingerprint: String
        let pairingCode: String
        var status: Status
    }

    private struct DownloadTicket {
        let id: String
        let sessionID: String
        let peerIP: String
        let itemID: String
        var expiresAt: Date
    }

    private struct PendingUpload {
        let uploadID: String
        let sessionID: String
        let filename: String
        let expectedSize: Int64
        let copyToClipboard: Bool
        let tempURL: URL
        let handle: FileHandle
        var nextChunkIndex: Int = 0
        var receivedBytes: Int64 = 0
    }

    private struct OutgoingEntry {
        let item: PhoneShareOutgoingItem
        let payload: PhoneSharePayload
    }

    static let pinRotationInterval: TimeInterval = 30
    static let pinGraceWindow: TimeInterval = 6

    private let initialPayload: PhoneSharePayload
    private var outgoingEntries: [OutgoingEntry] = []
    private var itemsRevision: Int = 1
    let token: String
    let qrKey: Data
    let pin: String
    let requireMacApproval: Bool
    let autoRotatePIN: Bool
    private let tlsIdentity: PhoneShareTLSIdentity?
    private let tlsInitError: Error?
    private let sessionKey: SymmetricKey
    private let downloadsDirectory: URL
    private let queue = DispatchQueue(label: "io.github.prismkit.phoneshare.http")
    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    private var pendingChallenges: [String: (peerIP: String, clientNonce: String, createdAt: Date)] = [:]
    private var failedAuthAttempts = 0
    private var sessions: [String: ClientSession] = [:]
    private var sessionOrder: [String] = []
    private var downloadTickets: [String: DownloadTicket] = [:]
    private var activeUploads: [String: PendingUpload] = [:]
    private var qrCollapsed = false
    private var stopped = false
    private var currentAccessPIN: String
    private var previousAccessPIN: String?
    private var previousPINExpiresAt: Date?
    private var nextPINRotationDate: Date
    private var pinRotationTimer: DispatchSourceTimer?

    var qrKeyFragment: String { PhoneShareCrypto.base64URLEncode(qrKey) }
    var requiresPIN: Bool { !pin.isEmpty }
    var activeAccessPIN: String { queue.sync { currentAccessPIN } }
    var tlsCertificateDER: Data { tlsIdentity?.certificateDER ?? Data() }
    var certFingerprintSHA256: String { tlsIdentity?.fingerprintSHA256 ?? "" }
    var certShortFingerprint: String { tlsIdentity?.shortFingerprint ?? "" }
    var certFormattedFingerprint: String { tlsIdentity?.formattedShortFingerprint ?? "" }

    var onReceivedText: ((String) -> Void)?
    var onReceivedFile: ((URL, String, Int64, Bool) -> Void)?
    var onActivity: (() -> Void)?
    var onQRScanned: (() -> Void)?
    var onApprovalRequested: ((PhoneShareApprovalRequest) -> Void)?
    var onClientsChanged: (([PhoneShareApprovalRequest], [PhoneShareApprovedClient]) -> Void)?
    var onOutgoingItemsChanged: (([PhoneShareOutgoingItem]) -> Void)?
    var onPinLocked: (() -> Void)?
    var onPINRotated: ((String, Date) -> Void)?

    init(
        payload: PhoneSharePayload,
        token: String = ClipboardPhoneShare.makeRandomToken(),
        qrKey: Data = PhoneShareCrypto.makeQRKey(),
        pin: String = PhoneShareCrypto.makePIN(),
        requireMacApproval: Bool = true,
        autoRotatePIN: Bool = false,
        lanIPs: [String] = [],
        tlsIdentity: PhoneShareTLSIdentity? = nil,
        downloadsDirectory: URL? = nil
    ) {
        self.initialPayload = payload
        self.token = token
        self.qrKey = qrKey
        let normalizedPIN = PhoneShareCrypto.normalizePIN(pin)
        self.pin = normalizedPIN
        self.requireMacApproval = requireMacApproval
        self.autoRotatePIN = autoRotatePIN
        self.currentAccessPIN = !normalizedPIN.isEmpty
            ? normalizedPIN
            : (autoRotatePIN ? PhoneShareCrypto.makePIN() : "")
        self.nextPINRotationDate = Date().addingTimeInterval(Self.pinRotationInterval)
        if let tlsIdentity {
            self.tlsIdentity = tlsIdentity
            self.tlsInitError = nil
        } else {
            do {
                self.tlsIdentity = try PhoneShareCrypto.makeTLSIdentity(lanIPs: lanIPs)
                self.tlsInitError = nil
            } catch {
                self.tlsIdentity = nil
                self.tlsInitError = error
            }
        }
        self.sessionKey = PhoneShareCrypto.deriveSessionKey(
            qrKey: qrKey,
            pin: self.pin,
            token: token,
            certFingerprint: self.tlsIdentity?.fingerprintSHA256 ?? ""
        )
        self.downloadsDirectory = downloadsDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        if case .receiveOnly = payload {
            self.outgoingEntries = []
        } else {
            self.outgoingEntries = [Self.makeOutgoingEntry(payload: payload, isTemporaryArchive: false)]
        }
        if autoRotatePIN {
            startPINRotationTimer()
        }
    }

    private func startPINRotationTimer() {
        pinRotationTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.pinRotationInterval, repeating: Self.pinRotationInterval)
        timer.setEventHandler { [weak self] in
            self?.rotatePINInternal(graceWindow: Self.pinGraceWindow)
        }
        pinRotationTimer = timer
        timer.resume()
    }

    func rotatePINNow(graceWindow: TimeInterval = PhoneShareHTTPServer.pinGraceWindow) {
        queue.sync {
            rotatePINInternal(graceWindow: graceWindow)
        }
    }

    private func rotatePINInternal(graceWindow: TimeInterval) {
        guard !stopped, !currentAccessPIN.isEmpty else { return }
        previousAccessPIN = currentAccessPIN
        previousPINExpiresAt = Date().addingTimeInterval(graceWindow)
        var next = PhoneShareCrypto.makePIN()
        if next == currentAccessPIN {
            next = PhoneShareCrypto.makePIN()
        }
        currentAccessPIN = next
        let nextDate = Date().addingTimeInterval(Self.pinRotationInterval)
        nextPINRotationDate = nextDate
        let cb = onPINRotated
        DispatchQueue.main.async { cb?(next, nextDate) }
    }

    private func candidateAccessPINs(now: Date = Date()) -> [String] {
        var candidates: [String] = []
        if !currentAccessPIN.isEmpty {
            candidates.append(currentAccessPIN)
        }
        if let prev = previousAccessPIN,
           !prev.isEmpty,
           let expires = previousPINExpiresAt,
           now <= expires,
           !candidates.contains(prev) {
            candidates.append(prev)
        }
        return candidates
    }

    private static func makeOutgoingEntry(payload: PhoneSharePayload, isTemporaryArchive: Bool) -> OutgoingEntry {
        let id = PhoneShareCrypto.makeUploadID()
        let title: String
        let inlineText: String?
        switch payload {
        case .receiveOnly:
            title = L("手机互传")
            inlineText = nil
        case .text(let s):
            let firstLine = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s
            title = String(firstLine.prefix(64))
            inlineText = s.utf8.count <= ClipboardPhoneShare.maxInlineTextUTF8Bytes ? s : nil
        case .data(_, let filename, _), .file(_, let filename, _, _):
            title = filename
            inlineText = nil
        }
        let item = PhoneShareOutgoingItem(
            id: id,
            kind: payload.kindString,
            title: title,
            filename: payload.resolvedFilename,
            mimeType: payload.resolvedMimeType,
            byteCount: payload.byteCount,
            inlineText: inlineText,
            createdAt: Date(),
            isTemporaryArchive: isTemporaryArchive
        )
        return OutgoingEntry(item: item, payload: payload)
    }

    func addPayload(_ payload: PhoneSharePayload, isTemporaryArchive: Bool = false) {
        if case .receiveOnly = payload { return }
        queue.async { [weak self] in
            guard let self, !self.stopped else {
                if isTemporaryArchive, case .file(let url, _, _, _) = payload {
                    try? FileManager.default.removeItem(at: url)
                }
                return
            }
            let entry = Self.makeOutgoingEntry(payload: payload, isTemporaryArchive: isTemporaryArchive)
            self.outgoingEntries.insert(entry, at: 0)
            self.itemsRevision += 1
            self.notifyOutgoingItemsChanged()
            self.notifyActivity()
        }
    }

    func removeOutgoingItem(_ id: String) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            guard let idx = self.outgoingEntries.firstIndex(where: { $0.item.id == id }) else { return }
            let removed = self.outgoingEntries.remove(at: idx)
            self.downloadTickets = self.downloadTickets.filter { $0.value.itemID != id }
            if removed.item.isTemporaryArchive, case .file(let url, _, _, _) = removed.payload {
                try? FileManager.default.removeItem(at: url)
            }
            self.itemsRevision += 1
            self.notifyOutgoingItemsChanged()
            self.notifyActivity()
        }
    }

    func clearOutgoingItems() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.downloadTickets.removeAll()
            for entry in self.outgoingEntries where entry.item.isTemporaryArchive {
                if case .file(let url, _, _, _) = entry.payload {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            self.outgoingEntries.removeAll()
            self.itemsRevision += 1
            self.notifyOutgoingItemsChanged()
            self.notifyActivity()
        }
    }

    private func notifyOutgoingItemsChanged() {
        let items = outgoingEntries.map(\.item)
        let cb = onOutgoingItemsChanged
        DispatchQueue.main.async { cb?(items) }
    }

    func start(onReady: @escaping (Result<UInt16, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            guard let tlsIdentity = self.tlsIdentity,
                  let secIdentity = sec_identity_create(tlsIdentity.identity) else {
                let err = self.tlsInitError ?? PhoneShareTLSError.identityCreationFailed
                DispatchQueue.main.async { onReady(.failure(err)) }
                return
            }
            do {
                let tlsOptions = NWProtocolTLS.Options()
                let secOpts = tlsOptions.securityProtocolOptions
                sec_protocol_options_set_local_identity(secOpts, secIdentity)
                sec_protocol_options_set_min_tls_protocol_version(secOpts, .TLSv12)
                sec_protocol_options_add_tls_application_protocol(secOpts, "http/1.1")

                let params = NWParameters(tls: tlsOptions)
                params.allowLocalEndpointReuse = true
                let listener = try NWListener(using: params, on: .any)
                self.listener = listener
                var delivered = false

                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        guard !delivered, !self.stopped, let port = listener.port?.rawValue, port != 0 else { return }
                        delivered = true
                        DispatchQueue.main.async { onReady(.success(port)) }
                    case .failed(let error):
                        guard !delivered else { return }
                        delivered = true
                        self.stopInternal()
                        DispatchQueue.main.async { onReady(.failure(error)) }
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }
                listener.start(queue: self.queue)
            } catch {
                DispatchQueue.main.async { onReady(.failure(error)) }
            }
        }
    }

    func approveSession(_ sessionID: String) {
        queue.async { [weak self] in
            guard let self, !self.stopped, var session = self.sessions[sessionID], session.status == .pending else { return }
            session.status = .approved
            self.sessions[sessionID] = session
            self.notifyClientsChanged()
            self.notifyActivity()
        }
    }

    func rejectSession(_ sessionID: String) {
        queue.async { [weak self] in
            guard let self, !self.stopped, var session = self.sessions[sessionID] else { return }
            session.status = .rejected
            self.sessions[sessionID] = session
            self.cleanupUploads(for: sessionID)
            self.downloadTickets = self.downloadTickets.filter { $0.value.sessionID != sessionID }
            self.notifyClientsChanged()
        }
    }

    func setQRCollapsed(_ collapsed: Bool) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.qrCollapsed = collapsed
        }
    }

    private func isApprovedPeerIP(_ peerIP: String) -> Bool {
        sessions.values.contains { $0.peerIP == peerIP && $0.status == .approved }
    }

    func revokeSession(_ sessionID: String) {
        queue.async { [weak self] in
            guard let self, !self.stopped, var session = self.sessions[sessionID] else { return }
            session.status = .rejected
            self.sessions[sessionID] = session
            self.cleanupUploads(for: sessionID)
            self.downloadTickets = self.downloadTickets.filter { $0.value.sessionID != sessionID }
            self.notifyClientsChanged()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopInternal()
        }
    }

    private func stopInternal() {
        guard !stopped else { return }
        stopped = true
        pinRotationTimer?.cancel()
        pinRotationTimer = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for upload in activeUploads.values {
            try? upload.handle.close()
            try? FileManager.default.removeItem(at: upload.tempURL)
        }
        activeUploads.removeAll()
        downloadTickets.removeAll()
        for entry in outgoingEntries where entry.item.isTemporaryArchive {
            if case .file(let url, _, _, _) = entry.payload {
                try? FileManager.default.removeItem(at: url)
            }
        }
        outgoingEntries.removeAll()
        pendingChallenges.removeAll()
        sessions.removeAll()
        sessionOrder.removeAll()
        for connection in activeConnections.values {
            connection.cancel()
        }
        activeConnections.removeAll()
    }

    private func cleanupUploads(for sessionID: String) {
        let matching = activeUploads.filter { $0.value.sessionID == sessionID }.map(\.key)
        for id in matching {
            if let upload = activeUploads.removeValue(forKey: id) {
                try? upload.handle.close()
                try? FileManager.default.removeItem(at: upload.tempURL)
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        activeConnections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.activeConnections.removeValue(forKey: id)
            default:
                break
            }
        }
        connection.start(queue: queue)
        readRequest(from: connection, buffer: Data())
    }

    private static func peerIP(of connection: NWConnection) -> String {
        let endpoint = connection.currentPath?.remoteEndpoint ?? connection.endpoint
        switch endpoint {
        case .hostPort(let host, _):
            switch host {
            case .ipv4(let addr):
                return ClipboardPhoneShare.normalizePeerIP("\(addr)")
            case .ipv6(let addr):
                return ClipboardPhoneShare.normalizePeerIP("\(addr)")
            case .name(let name, _):
                return ClipboardPhoneShare.normalizePeerIP(name)
            @unknown default:
                return "unknown"
            }
        default:
            return "unknown"
        }
    }

    private func readRequest(from connection: NWConnection, buffer: Data) {
        if let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) {
            let headerData = Data(buffer[..<headerEnd.upperBound])
            let leftover = Data(buffer[headerEnd.upperBound...])
            handleHTTPRequest(headerData: headerData, leftover: leftover, on: connection)
            return
        }
        if buffer.count > 16_384 {
            sendSimpleError(400, reason: "Bad Request", on: connection)
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self, !self.stopped else {
                connection.cancel()
                return
            }
            if error != nil {
                self.finish(connection)
                return
            }
            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }
            if accumulated.count > 16_384 {
                self.sendSimpleError(400, reason: "Bad Request", on: connection)
                return
            }
            if let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = Data(accumulated[..<headerEnd.upperBound])
                let leftover = Data(accumulated[headerEnd.upperBound...])
                self.handleHTTPRequest(headerData: headerData, leftover: leftover, on: connection)
                return
            }
            if isComplete {
                if accumulated.isEmpty {
                    self.finish(connection)
                } else {
                    self.sendSimpleError(400, reason: "Bad Request", on: connection)
                }
                return
            }
            self.readRequest(from: connection, buffer: accumulated)
        }
    }

    private func afterResponse(keepAlive: Bool, leftover: Data, on connection: NWConnection) {
        if keepAlive && !stopped {
            readRequest(from: connection, buffer: leftover)
        } else {
            finish(connection)
        }
    }

    private func handleHTTPRequest(headerData: Data, leftover: Data, on connection: NWConnection) {
        guard let parsed = ClipboardPhoneShare.parseHTTPHeaders(headerData) else {
            sendSimpleError(400, reason: "Bad Request", on: connection)
            return
        }
        let method = parsed.method
        let path = parsed.path
        let basePath = "/\(token)"
        let peerIP = Self.peerIP(of: connection)
        let keepAlive = parsed.keepAlive

        if method == "GET" || method == "HEAD" {
            let isHead = method == "HEAD"
            if path == "/" {
                notifyActivity()
                let html = Data(renderHTMLPage().utf8)
                sendBytes(
                    html,
                    contentType: "text/html; charset=utf-8",
                    contentDisposition: nil,
                    headOnly: isHead,
                    keepAlive: keepAlive,
                    leftover: leftover,
                    on: connection
                )
                return
            }
            if path == basePath || path == "\(basePath)/" {
                notifyActivity()
                if !isHead, let scanCB = onQRScanned {
                    DispatchQueue.main.async { scanCB() }
                }
                let html = Data(renderHTMLPage().utf8)
                sendBytes(
                    html,
                    contentType: "text/html; charset=utf-8",
                    contentDisposition: nil,
                    headOnly: isHead,
                    keepAlive: keepAlive,
                    leftover: leftover,
                    on: connection
                )
                return
            }
            if path == "\(basePath)/auth-status" {
                guard let session = matchingSession(headers: parsed.headers, cookies: parsed.cookies, peerIP: peerIP) else {
                    sendSimpleError(403, reason: "Forbidden", on: connection)
                    return
                }
                notifyActivity()
                switch session.status {
                case .pending:
                    sendJSON(["status": "pending"], keepAlive: keepAlive, leftover: leftover, on: connection)
                case .approved:
                    sendJSON(["status": "approved"], keepAlive: keepAlive, leftover: leftover, on: connection)
                case .rejected:
                    sendJSON(["status": "rejected"], statusCode: 403, reason: "Forbidden", on: connection)
                }
                return
            }
            if path == "\(basePath)/items" {
                guard approvedSession(headers: parsed.headers, cookies: parsed.cookies, peerIP: peerIP) != nil else {
                    sendSimpleError(403, reason: "Forbidden", on: connection)
                    return
                }
                notifyActivity()
                serveItemsJSON(headOnly: isHead, keepAlive: keepAlive, leftover: leftover, on: connection)
                return
            }
            let downloadPrefix = "\(basePath)/download/"
            if path.hasPrefix(downloadPrefix) {
                let ticketID = String(path.dropFirst(downloadPrefix.count))
                guard !ticketID.isEmpty, !ticketID.contains("/") else {
                    sendSimpleError(404, reason: "Not Found", on: connection)
                    return
                }
                serveTicketedItem(
                    ticketID: ticketID,
                    inline: false,
                    parsed: parsed,
                    peerIP: peerIP,
                    headOnly: isHead,
                    leftover: leftover,
                    on: connection
                )
                return
            }
            let previewPrefix = "\(basePath)/preview/"
            if path.hasPrefix(previewPrefix) {
                let ticketID = String(path.dropFirst(previewPrefix.count))
                guard !ticketID.isEmpty, !ticketID.contains("/") else {
                    sendSimpleError(404, reason: "Not Found", on: connection)
                    return
                }
                serveTicketedItem(
                    ticketID: ticketID,
                    inline: true,
                    parsed: parsed,
                    peerIP: peerIP,
                    headOnly: isHead,
                    leftover: leftover,
                    on: connection
                )
                return
            }
            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        }

        if method == "POST" {
            if path == "\(basePath)/challenge" {
                guard let contentLength = parsed.contentLength, contentLength >= 2 else {
                    sendSimpleError(411, reason: "Length Required", on: connection)
                    return
                }
                guard contentLength <= 1024 else {
                    sendSimpleError(413, reason: "Payload Too Large", on: connection)
                    return
                }
                receiveFixedBody(
                    expectedLength: Int(contentLength),
                    initialBuffer: leftover,
                    expectContinue: parsed.expectContinue,
                    on: connection
                ) { [weak self] body, remaining in
                    self?.handleChallenge(body: body, peerIP: peerIP, keepAlive: keepAlive, leftover: remaining, on: connection)
                }
                return
            }
            if path == "\(basePath)/auth" {
                guard let contentLength = parsed.contentLength, contentLength >= 0 else {
                    sendSimpleError(411, reason: "Length Required", on: connection)
                    return
                }
                guard contentLength <= 4096 else {
                    sendSimpleError(413, reason: "Payload Too Large", on: connection)
                    return
                }
                receiveFixedBody(
                    expectedLength: Int(contentLength),
                    initialBuffer: leftover,
                    expectContinue: parsed.expectContinue,
                    on: connection
                ) { [weak self] body, remaining in
                    self?.handleAuth(body: body, headers: parsed.headers, peerIP: peerIP, keepAlive: keepAlive, leftover: remaining, on: connection)
                }
                return
            }

            guard let session = approvedSession(headers: parsed.headers, cookies: parsed.cookies, peerIP: peerIP) else {
                sendSimpleError(403, reason: "Forbidden", on: connection)
                return
            }

            let itemPrefix = "\(basePath)/item/"
            if path.hasPrefix(itemPrefix) {
                let rest = String(path.dropFirst(itemPrefix.count))
                let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 2, parts[1] == "ticket", !parts[0].isEmpty else {
                    sendSimpleError(404, reason: "Not Found", on: connection)
                    return
                }
                let itemID = String(parts[0])
                let contentLength = parsed.contentLength ?? 0
                guard contentLength >= 0, contentLength <= 1024 else {
                    sendSimpleError(413, reason: "Payload Too Large", on: connection)
                    return
                }
                if contentLength == 0 {
                    handleIssueTicket(itemID: itemID, session: session, keepAlive: keepAlive, leftover: leftover, on: connection)
                } else {
                    receiveFixedBody(
                        expectedLength: Int(contentLength),
                        initialBuffer: leftover,
                        expectContinue: parsed.expectContinue,
                        on: connection
                    ) { [weak self] _, remaining in
                        self?.handleIssueTicket(itemID: itemID, session: session, keepAlive: keepAlive, leftover: remaining, on: connection)
                    }
                }
                return
            }

            guard let contentLength = parsed.contentLength, contentLength >= 0 else {
                sendSimpleError(411, reason: "Length Required", on: connection)
                return
            }

            if path == "\(basePath)/upload-text" {
                guard contentLength <= Int64(ClipboardPhoneShare.maxUploadTextBytes) else {
                    sendSimpleError(413, reason: "Payload Too Large", on: connection)
                    return
                }
                receiveFixedBody(
                    expectedLength: Int(contentLength),
                    initialBuffer: leftover,
                    expectContinue: parsed.expectContinue,
                    on: connection
                ) { [weak self] body, remaining in
                    self?.handleTextUpload(body, keepAlive: keepAlive, leftover: remaining, on: connection)
                }
                return
            }

            if path == "\(basePath)/upload-file/init" {
                guard contentLength >= 2, contentLength <= 16_384 else {
                    sendSimpleError(413, reason: "Payload Too Large", on: connection)
                    return
                }
                receiveFixedBody(
                    expectedLength: Int(contentLength),
                    initialBuffer: leftover,
                    expectContinue: parsed.expectContinue,
                    on: connection
                ) { [weak self] body, remaining in
                    self?.handleFileInit(body, sessionID: session.id, keepAlive: keepAlive, leftover: remaining, on: connection)
                }
                return
            }

            if path == "\(basePath)/upload-file/chunk" {
                guard let uploadID = parsed.headers["x-upload-id"],
                      let chunkIdxText = parsed.headers["x-chunk-index"],
                      let chunkIndex = Int(chunkIdxText),
                      chunkIndex >= 0 else {
                    sendSimpleError(400, reason: "Bad Request", on: connection)
                    return
                }
                let finalFlagRaw = (parsed.headers["x-chunk-final"] ?? "0").lowercased()
                let isFinal = finalFlagRaw == "1" || finalFlagRaw == "true"
                guard contentLength <= Int64(PhoneShareCrypto.uploadChunkSize) else {
                    sendSimpleError(413, reason: "Payload Too Large", on: connection)
                    return
                }
                handleFileChunkStream(
                    expectedLength: contentLength,
                    initialBuffer: leftover,
                    expectContinue: parsed.expectContinue,
                    sessionID: session.id,
                    uploadID: uploadID,
                    chunkIndex: chunkIndex,
                    isFinal: isFinal,
                    keepAlive: keepAlive,
                    on: connection
                )
                return
            }

            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        }

        sendSimpleError(405, reason: "Method Not Allowed", on: connection)
    }

    private func matchingSession(
        headers: [String: String],
        cookies: [String: String],
        peerIP: String
    ) -> ClientSession? {
        guard let sessionID = headers["x-session"],
              let session = sessions[sessionID],
              session.peerIP == peerIP else {
            return nil
        }
        if let cookieSID = cookies["ps_sid"],
           !PhoneShareCrypto.constantTimeEquals(cookieSID, session.id) {
            return nil
        }
        let reqUAFP = PhoneShareCrypto.userAgentFingerprint(headers["user-agent"])
        if !session.uaFingerprint.isEmpty && !reqUAFP.isEmpty && session.uaFingerprint != reqUAFP {
            return nil
        }
        return session
    }

    private func approvedSession(
        headers: [String: String],
        cookies: [String: String],
        peerIP: String
    ) -> ClientSession? {
        guard let session = matchingSession(headers: headers, cookies: cookies, peerIP: peerIP),
              session.status == .approved else {
            return nil
        }
        return session
    }

    private func handleChallenge(
        body: Data,
        peerIP: String,
        keepAlive: Bool,
        leftover: Data,
        on connection: NWConnection
    ) {
        if failedAuthAttempts >= PhoneShareCrypto.maxFailedAuthAttempts {
            sendJSON(["error": "locked", "remaining": 0], statusCode: 429, reason: "Too Many Requests", on: connection)
            return
        }
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let rawNonce = obj["clientNonce"] as? String else {
            sendJSON(["error": "invalid_nonce"], statusCode: 400, reason: "Bad Request", on: connection)
            return
        }
        let clientNonce = rawNonce.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (16...64).contains(clientNonce.count), clientNonce.allSatisfy(\.isHexDigit) else {
            sendJSON(["error": "invalid_nonce"], statusCode: 400, reason: "Bad Request", on: connection)
            return
        }

        let now = Date()
        pendingChallenges = pendingChallenges.filter { now.timeIntervalSince($0.value.createdAt) <= PhoneShareCrypto.challengeTTL }
        if pendingChallenges.count >= 32,
           let oldest = pendingChallenges.min(by: { $0.value.createdAt < $1.value.createdAt })?.key {
            pendingChallenges.removeValue(forKey: oldest)
        }
        let challenge = PhoneShareCrypto.makeChallenge()
        pendingChallenges[challenge] = (peerIP: peerIP, clientNonce: clientNonce, createdAt: now)
        notifyActivity()
        sendJSON(
            [
                "challenge": challenge,
                "certFingerprint": certFingerprintSHA256,
                "requirePin": requiresPIN,
                "requireApproval": requireMacApproval,
            ],
            keepAlive: keepAlive,
            leftover: leftover,
            on: connection
        )
    }

    private func handleAuth(
        body: Data,
        headers: [String: String],
        peerIP: String,
        keepAlive: Bool,
        leftover: Data,
        on connection: NWConnection
    ) {
        if failedAuthAttempts >= PhoneShareCrypto.maxFailedAuthAttempts {
            sendJSON(["error": "locked", "remaining": 0], statusCode: 429, reason: "Too Many Requests", on: connection)
            return
        }
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let challenge = obj["challenge"] as? String,
              let rawNonce = obj["clientNonce"] as? String,
              let proof = obj["proof"] as? String,
              let challengeEntry = pendingChallenges.removeValue(forKey: challenge),
              challengeEntry.peerIP == peerIP,
              Date().timeIntervalSince(challengeEntry.createdAt) <= PhoneShareCrypto.challengeTTL else {
            sendJSON(["error": "invalid_challenge"], statusCode: 403, reason: "Forbidden", on: connection)
            return
        }
        let clientNonce = rawNonce.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard PhoneShareCrypto.constantTimeEquals(challengeEntry.clientNonce, clientNonce) else {
            sendJSON(["error": "invalid_challenge"], statusCode: 403, reason: "Forbidden", on: connection)
            return
        }

        let mode = (obj["mode"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let matchedKey: SymmetricKey?
        let errorCodeOnFail: String
        if mode == "pin" {
            errorCodeOnFail = "invalid_pin"
            let zeroKey = Data(repeating: 0, count: 32)
            matchedKey = candidateAccessPINs().lazy.compactMap { [self] candidate -> SymmetricKey? in
                let key = PhoneShareCrypto.deriveSessionKey(
                    qrKey: zeroKey,
                    pin: candidate,
                    token: self.token,
                    certFingerprint: self.certFingerprintSHA256
                )
                let expected = PhoneShareCrypto.clientAuthProof(
                    sessionKey: key,
                    challenge: challenge,
                    clientNonce: clientNonce,
                    token: self.token,
                    certFingerprint: self.certFingerprintSHA256
                )
                return PhoneShareCrypto.constantTimeEquals(proof.lowercased(), expected) ? key : nil
            }.first
        } else if !requiresPIN {
            errorCodeOnFail = "invalid_key"
            let expected = PhoneShareCrypto.clientAuthProof(
                sessionKey: sessionKey,
                challenge: challenge,
                clientNonce: clientNonce,
                token: token,
                certFingerprint: certFingerprintSHA256
            )
            matchedKey = PhoneShareCrypto.constantTimeEquals(proof.lowercased(), expected) ? sessionKey : nil
        } else {
            errorCodeOnFail = "invalid_pin"
            matchedKey = candidateAccessPINs().lazy.compactMap { [self] candidate -> SymmetricKey? in
                let key = PhoneShareCrypto.deriveSessionKey(
                    qrKey: self.qrKey,
                    pin: candidate,
                    token: self.token,
                    certFingerprint: self.certFingerprintSHA256
                )
                let expected = PhoneShareCrypto.clientAuthProof(
                    sessionKey: key,
                    challenge: challenge,
                    clientNonce: clientNonce,
                    token: self.token,
                    certFingerprint: self.certFingerprintSHA256
                )
                return PhoneShareCrypto.constantTimeEquals(proof.lowercased(), expected) ? key : nil
            }.first
        }

        guard let verifiedKey = matchedKey else {
            failedAuthAttempts += 1
            let remaining = max(0, PhoneShareCrypto.maxFailedAuthAttempts - failedAuthAttempts)
            if remaining == 0 {
                let lockCB = onPinLocked
                DispatchQueue.main.async { lockCB?() }
                sendJSON(["error": "locked", "remaining": 0], statusCode: 429, reason: "Too Many Requests", on: connection)
            } else {
                sendJSON(["error": errorCodeOnFail, "remaining": remaining], statusCode: 403, reason: "Forbidden", on: connection)
            }
            return
        }

        let hasApprovedSessions = sessions.values.contains { $0.status == .approved }
        if ClipboardPhoneShare.shouldBlockNewPeerWhenCollapsed(
            qrCollapsed: qrCollapsed,
            hasApprovedSessions: hasApprovedSessions,
            isApprovedPeerIP: isApprovedPeerIP(peerIP)
        ) {
            sendJSON(["error": "qr_collapsed"], statusCode: 403, reason: "Forbidden", on: connection)
            return
        }

        failedAuthAttempts = 0
        notifyActivity()
        let serverProof = PhoneShareCrypto.serverAuthProof(
            sessionKey: verifiedKey,
            challenge: challenge,
            clientNonce: clientNonce,
            token: token,
            certFingerprint: certFingerprintSHA256
        )
        let pairingCode = PhoneShareCrypto.pairingCode(
            sessionKey: verifiedKey,
            challenge: challenge,
            clientNonce: clientNonce,
            certFingerprint: certFingerprintSHA256
        )
        let sessionID = PhoneShareCrypto.makeSessionID()
        let deviceName = Self.extractDeviceName(
            explicit: obj["device"] as? String,
            userAgent: headers["user-agent"]
        )
        let uaFingerprint = PhoneShareCrypto.userAgentFingerprint(headers["user-agent"])
        let status: ClientSession.Status = requireMacApproval ? .pending : .approved
        sessions[sessionID] = ClientSession(
            id: sessionID,
            peerIP: peerIP,
            deviceName: deviceName,
            uaFingerprint: uaFingerprint,
            pairingCode: pairingCode,
            status: status
        )
        sessionOrder.append(sessionID)
        notifyClientsChanged()

        let cookieHeader = ["Set-Cookie": "ps_sid=\(sessionID); Path=/\(token); Secure; HttpOnly; SameSite=Strict"]
        if requireMacApproval {
            let req = PhoneShareApprovalRequest(
                id: sessionID,
                peerIP: peerIP,
                deviceName: deviceName,
                pairingCode: pairingCode
            )
            let cb = onApprovalRequested
            DispatchQueue.main.async { cb?(req) }
            sendJSON(
                ["status": "pending", "sessionId": sessionID, "serverProof": serverProof],
                statusCode: 202,
                reason: "Accepted",
                extraHeaders: cookieHeader,
                keepAlive: keepAlive,
                leftover: leftover,
                on: connection
            )
        } else {
            sendJSON(
                ["status": "approved", "sessionId": sessionID, "serverProof": serverProof],
                extraHeaders: cookieHeader,
                keepAlive: keepAlive,
                leftover: leftover,
                on: connection
            )
        }
    }

    private static func extractDeviceName(explicit: String?, userAgent: String?) -> String {
        if let raw = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let cleanScalars = raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
            let clean = String(String.UnicodeScalarView(cleanScalars)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                return String(clean.prefix(40))
            }
        }
        let ua = (userAgent ?? "").lowercased()
        if ua.contains("iphone") { return "iPhone" }
        if ua.contains("ipad") { return "iPad" }
        if ua.contains("android") { return "Android" }
        if ua.contains("windows") { return "Windows PC" }
        if ua.contains("macintosh") || ua.contains("mac os") { return "Mac" }
        if ua.contains("linux") { return "Linux PC" }
        return L("浏览器设备")
    }

    private func notifyClientsChanged() {
        var pending: [PhoneShareApprovalRequest] = []
        var approved: [PhoneShareApprovedClient] = []
        for id in sessionOrder {
            guard let session = sessions[id] else { continue }
            switch session.status {
            case .pending:
                pending.append(PhoneShareApprovalRequest(
                    id: session.id,
                    peerIP: session.peerIP,
                    deviceName: session.deviceName,
                    pairingCode: session.pairingCode
                ))
            case .approved:
                approved.append(PhoneShareApprovedClient(
                    id: session.id,
                    peerIP: session.peerIP,
                    deviceName: session.deviceName
                ))
            case .rejected:
                break
            }
        }
        let cb = onClientsChanged
        DispatchQueue.main.async { cb?(pending, approved) }
    }

    private func notifyActivity() {
        let cb = onActivity
        DispatchQueue.main.async { cb?() }
    }

    private func receiveFixedBody(
        expectedLength: Int,
        initialBuffer: Data,
        expectContinue: Bool,
        on connection: NWConnection,
        onComplete: @escaping (Data, Data) -> Void
    ) {
        let startReading: () -> Void = { [weak self] in
            self?.accumulateBody(expectedLength: expectedLength, current: initialBuffer, on: connection, onComplete: onComplete)
        }
        if expectContinue && initialBuffer.isEmpty {
            sendContinue(on: connection, then: startReading)
        } else {
            startReading()
        }
    }

    private func accumulateBody(
        expectedLength: Int,
        current: Data,
        on connection: NWConnection,
        onComplete: @escaping (Data, Data) -> Void
    ) {
        if current.count >= expectedLength {
            let body = Data(current.prefix(expectedLength))
            let remaining = Data(current.dropFirst(expectedLength))
            onComplete(body, remaining)
            return
        }
        var buffer = current
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: min(65_536, expectedLength - buffer.count)
        ) { [weak self] data, _, isComplete, error in
            guard let self, !self.stopped else {
                connection.cancel()
                return
            }
            if error != nil {
                self.finish(connection)
                return
            }
            if let data, !data.isEmpty {
                buffer.append(data)
            }
            if buffer.count >= expectedLength {
                let body = Data(buffer.prefix(expectedLength))
                let remaining = Data(buffer.dropFirst(expectedLength))
                onComplete(body, remaining)
                return
            }
            if isComplete {
                self.sendSimpleError(400, reason: "Incomplete Upload", on: connection)
                return
            }
            self.accumulateBody(expectedLength: expectedLength, current: buffer, on: connection, onComplete: onComplete)
        }
    }

    private func sendContinue(on connection: NWConnection, then next: @escaping () -> Void) {
        let packet = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
        connection.send(content: packet, isComplete: false, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil, !self.stopped else {
                self?.finish(connection)
                return
            }
            next()
        })
    }

    // MARK: - TLS 原生流式下行与上行处理

    private func serveItemsJSON(headOnly: Bool, keepAlive: Bool, leftover: Data, on connection: NWConnection) {
        let serializedItems: [[String: Any]] = outgoingEntries.map { entry in
            let item = entry.item
            var obj: [String: Any] = [
                "id": item.id,
                "kind": item.kind,
                "title": item.title,
                "filename": item.filename,
                "mimeType": item.mimeType,
                "byteCount": item.byteCount,
            ]
            if let inlineText = item.inlineText {
                obj["inlineText"] = inlineText
            }
            return obj
        }
        let body: [String: Any] = [
            "revision": itemsRevision,
            "items": serializedItems,
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else {
            sendSimpleError(500, reason: "Encode Failed", on: connection)
            return
        }
        sendBytes(
            jsonData,
            contentType: "application/json; charset=utf-8",
            contentDisposition: nil,
            headOnly: headOnly,
            keepAlive: keepAlive,
            leftover: leftover,
            on: connection
        )
    }

    private func handleIssueTicket(
        itemID: String,
        session: ClientSession,
        keepAlive: Bool,
        leftover: Data,
        on connection: NWConnection
    ) {
        guard outgoingEntries.contains(where: { $0.item.id == itemID }) else {
            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        }
        let now = Date()
        downloadTickets = downloadTickets.filter { $0.value.expiresAt >= now }
        if downloadTickets.count >= 64,
           let oldest = downloadTickets.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
            downloadTickets.removeValue(forKey: oldest)
        }
        let ticketID = PhoneShareCrypto.makeDownloadTicket()
        downloadTickets[ticketID] = DownloadTicket(
            id: ticketID,
            sessionID: session.id,
            peerIP: session.peerIP,
            itemID: itemID,
            expiresAt: now.addingTimeInterval(PhoneShareCrypto.ticketTTL)
        )
        notifyActivity()
        sendJSON(
            [
                "ticket": ticketID,
                "downloadUrl": "/\(token)/download/\(ticketID)",
                "previewUrl": "/\(token)/preview/\(ticketID)",
            ],
            keepAlive: keepAlive,
            leftover: leftover,
            on: connection
        )
    }

    private func serveTicketedItem(
        ticketID: String,
        inline: Bool,
        parsed: ClipboardPhoneShare.ParsedHTTPHeader,
        peerIP: String,
        headOnly: Bool,
        leftover: Data,
        on connection: NWConnection
    ) {
        let now = Date()
        downloadTickets = downloadTickets.filter { $0.value.expiresAt >= now }
        guard var ticket = downloadTickets[ticketID],
              ticket.peerIP == peerIP,
              let session = sessions[ticket.sessionID],
              session.status == .approved,
              session.peerIP == peerIP else {
            sendSimpleError(403, reason: "Forbidden", on: connection)
            return
        }
        if let cookieSID = parsed.cookies["ps_sid"],
           !PhoneShareCrypto.constantTimeEquals(cookieSID, ticket.sessionID) {
            sendSimpleError(403, reason: "Forbidden", on: connection)
            return
        }
        ticket.expiresAt = now.addingTimeInterval(PhoneShareCrypto.ticketTTL)
        downloadTickets[ticketID] = ticket

        guard let entry = outgoingEntries.first(where: { $0.item.id == ticket.itemID }) else {
            downloadTickets.removeValue(forKey: ticketID)
            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        }
        notifyActivity()
        streamPayload(
            entry.payload,
            inline: inline,
            rangeHeader: parsed.rangeHeader,
            headOnly: headOnly,
            keepAlive: parsed.keepAlive,
            leftover: leftover,
            on: connection
        )
    }

    private func streamPayload(
        _ payload: PhoneSharePayload,
        inline: Bool,
        rangeHeader: String?,
        headOnly: Bool,
        keepAlive: Bool,
        leftover: Data,
        on connection: NWConnection
    ) {
        let totalBytes = payload.byteCount
        let statusCode: Int
        let reason: String
        let byteRange: ClosedRange<Int64>?
        var extraHeaders: [String: String] = ["Accept-Ranges": "bytes"]

        if let rangeHeader {
            guard let parsedRange = ClipboardPhoneShare.parseByteRange(rangeHeader, totalLength: totalBytes) else {
                sendSimpleError(
                    416,
                    reason: "Range Not Satisfiable",
                    extraHeaders: ["Content-Range": "bytes */\(totalBytes)"],
                    on: connection
                )
                return
            }
            statusCode = 206
            reason = "Partial Content"
            byteRange = parsedRange
            extraHeaders["Content-Range"] = "bytes \(parsedRange.lowerBound)-\(parsedRange.upperBound)/\(totalBytes)"
        } else {
            statusCode = 200
            reason = "OK"
            byteRange = totalBytes > 0 ? 0...(totalBytes - 1) : nil
        }

        let responseLength: Int64 = byteRange.map { $0.upperBound - $0.lowerBound + 1 } ?? 0
        let contentDisposition = ClipboardPhoneShare.contentDisposition(
            inline: inline,
            filename: payload.resolvedFilename
        )
        let contentType = payload.resolvedMimeType

        // 准备读取句柄（在发送响应头之前完成，确保打开失败时可返回 500）
        let memoryData: Data?
        let fileHandle: FileHandle?
        if headOnly || responseLength == 0 {
            memoryData = nil
            fileHandle = nil
        } else {
            switch payload {
            case .receiveOnly:
                sendSimpleError(404, reason: "Not Found", on: connection)
                return
            case .text(let s):
                memoryData = Data(s.utf8)
                fileHandle = nil
            case .data(let d, _, _):
                memoryData = d
                fileHandle = nil
            case .file(let url, _, _, _):
                guard let handle = try? FileHandle(forReadingFrom: url) else {
                    sendSimpleError(500, reason: "Read Failed", on: connection)
                    return
                }
                do {
                    try handle.seek(toOffset: UInt64(byteRange?.lowerBound ?? 0))
                } catch {
                    try? handle.close()
                    sendSimpleError(500, reason: "Read Failed", on: connection)
                    return
                }
                memoryData = nil
                fileHandle = handle
            }
        }

        var header = "HTTP/1.1 \(statusCode) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(responseLength)\r\nContent-Disposition: \(contentDisposition)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
        for (key, value) in extraHeaders {
            header += "\(key): \(value)\r\n"
        }
        if keepAlive {
            header += "Connection: keep-alive\r\nKeep-Alive: timeout=30\r\n\r\n"
        } else {
            header += "Connection: close\r\n\r\n"
        }
        let headerData = Data(header.utf8)

        if headOnly || responseLength == 0 {
            connection.send(content: headerData, isComplete: !keepAlive, completion: .contentProcessed { [weak self] error in
                guard let self, error == nil else {
                    self?.finish(connection)
                    return
                }
                self.afterResponse(keepAlive: keepAlive, leftover: leftover, on: connection)
            })
            return
        }

        let startOffset = byteRange?.lowerBound ?? 0
        connection.send(content: headerData, isComplete: false, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil, !self.stopped else {
                try? fileHandle?.close()
                self?.finish(connection)
                return
            }
            self.pumpPayloadChunks(
                memoryData: memoryData,
                fileHandle: fileHandle,
                offset: startOffset,
                remaining: responseLength,
                keepAlive: keepAlive,
                leftover: leftover,
                on: connection
            )
        })
    }

    private func pumpPayloadChunks(
        memoryData: Data?,
        fileHandle: FileHandle?,
        offset: Int64,
        remaining: Int64,
        keepAlive: Bool,
        leftover: Data,
        on connection: NWConnection
    ) {
        guard !stopped else {
            try? fileHandle?.close()
            finish(connection)
            return
        }
        guard remaining > 0 else {
            try? fileHandle?.close()
            afterResponse(keepAlive: keepAlive, leftover: leftover, on: connection)
            return
        }
        let toRead = Int(min(Int64(PhoneShareCrypto.streamReadBufferSize), remaining))
        let chunk: Data
        if let fileHandle {
            guard let readData = try? fileHandle.read(upToCount: toRead), !readData.isEmpty else {
                try? fileHandle.close()
                finish(connection)
                return
            }
            chunk = readData
        } else if let memoryData {
            let startIdx = Int(offset)
            let endIdx = min(memoryData.count, startIdx + toRead)
            guard startIdx < endIdx else {
                finish(connection)
                return
            }
            chunk = Data(memoryData[startIdx..<endIdx])
        } else {
            finish(connection)
            return
        }

        let nextOffset = offset + Int64(chunk.count)
        let nextRemaining = remaining - Int64(chunk.count)
        let isLast = nextRemaining <= 0

        connection.send(
            content: chunk,
            isComplete: isLast && !keepAlive,
            completion: .contentProcessed { [weak self] error in
                guard let self, error == nil, !self.stopped else {
                    try? fileHandle?.close()
                    self?.finish(connection)
                    return
                }
                if isLast {
                    try? fileHandle?.close()
                    self.afterResponse(keepAlive: keepAlive, leftover: leftover, on: connection)
                } else {
                    self.pumpPayloadChunks(
                        memoryData: memoryData,
                        fileHandle: fileHandle,
                        offset: nextOffset,
                        remaining: nextRemaining,
                        keepAlive: keepAlive,
                        leftover: leftover,
                        on: connection
                    )
                }
            }
        )
    }

    private func handleTextUpload(
        _ plain: Data,
        keepAlive: Bool,
        leftover: Data,
        on connection: NWConnection
    ) {
        guard let raw = String(data: plain, encoding: .utf8) else {
            sendSimpleError(400, reason: "Invalid UTF-8", on: connection)
            return
        }
        let trimmed = raw.trimmingCharacters(in: .newlines)
        guard !trimmed.trimmingCharacters(in: .whitespaces).isEmpty else {
            sendSimpleError(400, reason: "Empty Text", on: connection)
            return
        }
        notifyActivity()
        let callback = onReceivedText
        DispatchQueue.main.async { callback?(trimmed) }
        sendJSON(["ok": true], keepAlive: keepAlive, leftover: leftover, on: connection)
    }

    private func handleFileInit(
        _ plain: Data,
        sessionID: String,
        keepAlive: Bool,
        leftover: Data,
        on connection: NWConnection
    ) {
        guard let obj = try? JSONSerialization.jsonObject(with: plain) as? [String: Any],
              let rawName = obj["filename"] as? String,
              let num = obj["size"] as? NSNumber else {
            sendSimpleError(400, reason: "Invalid Metadata", on: connection)
            return
        }
        let expectedSize = num.int64Value
        guard expectedSize >= 0, expectedSize <= ClipboardPhoneShare.maxUploadFileBytes else {
            sendSimpleError(413, reason: "Payload Too Large", on: connection)
            return
        }
        guard activeUploads.count < 8 else {
            sendSimpleError(429, reason: "Too Many Uploads", on: connection)
            return
        }
        let sanitized = ClipboardPhoneShare.sanitizeUploadFilename(rawName)
        let copyToClipboard = (obj["copyClipboard"] as? Bool) ?? true

        do {
            try FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        } catch {
            sendSimpleError(500, reason: "Storage Unavailable", on: connection)
            return
        }
        let tempURL = downloadsDirectory.appendingPathComponent(".prismkit-upload-\(UUID().uuidString).part")
        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil, attributes: [.posixPermissions: 0o644]),
              let handle = try? FileHandle(forWritingTo: tempURL) else {
            try? FileManager.default.removeItem(at: tempURL)
            sendSimpleError(500, reason: "Write Failed", on: connection)
            return
        }

        let uploadID = PhoneShareCrypto.makeUploadID()
        activeUploads[uploadID] = PendingUpload(
            uploadID: uploadID,
            sessionID: sessionID,
            filename: sanitized,
            expectedSize: expectedSize,
            copyToClipboard: copyToClipboard,
            tempURL: tempURL,
            handle: handle
        )
        notifyActivity()
        sendJSON(["uploadId": uploadID], keepAlive: keepAlive, leftover: leftover, on: connection)
    }

    private func handleFileChunkStream(
        expectedLength: Int64,
        initialBuffer: Data,
        expectContinue: Bool,
        sessionID: String,
        uploadID: String,
        chunkIndex: Int,
        isFinal: Bool,
        keepAlive: Bool,
        on connection: NWConnection
    ) {
        guard let upload = activeUploads[uploadID], upload.sessionID == sessionID else {
            sendSimpleError(404, reason: "Unknown Upload", on: connection)
            return
        }
        guard upload.nextChunkIndex == chunkIndex else {
            abortUpload(uploadID)
            sendSimpleError(409, reason: "Unexpected Chunk Index", on: connection)
            return
        }
        guard upload.receivedBytes + expectedLength <= upload.expectedSize else {
            abortUpload(uploadID)
            sendSimpleError(413, reason: "Size Exceeded", on: connection)
            return
        }

        let startStreaming: () -> Void = { [weak self] in
            self?.streamUploadBodySlice(
                remaining: expectedLength,
                pendingBuffer: initialBuffer,
                sessionID: sessionID,
                uploadID: uploadID,
                isFinal: isFinal,
                keepAlive: keepAlive,
                on: connection
            )
        }
        if expectContinue && initialBuffer.isEmpty {
            sendContinue(on: connection, then: startStreaming)
        } else {
            startStreaming()
        }
    }

    private func streamUploadBodySlice(
        remaining: Int64,
        pendingBuffer: Data,
        sessionID: String,
        uploadID: String,
        isFinal: Bool,
        keepAlive: Bool,
        on connection: NWConnection
    ) {
        guard var upload = activeUploads[uploadID], upload.sessionID == sessionID else {
            sendSimpleError(404, reason: "Unknown Upload", on: connection)
            return
        }

        if remaining == 0 {
            finalizeFileChunk(uploadID: uploadID, isFinal: isFinal, keepAlive: keepAlive, leftover: pendingBuffer, on: connection)
            return
        }

        if !pendingBuffer.isEmpty {
            let take = Int(min(Int64(pendingBuffer.count), remaining))
            let piece = pendingBuffer.prefix(take)
            let rest = Data(pendingBuffer.dropFirst(take))
            do {
                try upload.handle.write(contentsOf: piece)
            } catch {
                abortUpload(uploadID)
                sendSimpleError(500, reason: "Write Failed", on: connection)
                return
            }
            upload.receivedBytes += Int64(take)
            activeUploads[uploadID] = upload
            let nextRemaining = remaining - Int64(take)
            if nextRemaining == 0 {
                finalizeFileChunk(uploadID: uploadID, isFinal: isFinal, keepAlive: keepAlive, leftover: rest, on: connection)
            } else {
                streamUploadBodySlice(
                    remaining: nextRemaining,
                    pendingBuffer: Data(),
                    sessionID: sessionID,
                    uploadID: uploadID,
                    isFinal: isFinal,
                    keepAlive: keepAlive,
                    on: connection
                )
            }
            return
        }

        let maxRead = Int(min(65_536, remaining))
        connection.receive(minimumIncompleteLength: 1, maximumLength: maxRead) { [weak self] data, _, isComplete, error in
            guard let self, !self.stopped else {
                connection.cancel()
                return
            }
            if error != nil {
                self.abortUpload(uploadID)
                self.finish(connection)
                return
            }
            guard var currentUpload = self.activeUploads[uploadID], currentUpload.sessionID == sessionID else {
                self.sendSimpleError(404, reason: "Unknown Upload", on: connection)
                return
            }
            if let data, !data.isEmpty {
                do {
                    try currentUpload.handle.write(contentsOf: data)
                } catch {
                    self.abortUpload(uploadID)
                    self.sendSimpleError(500, reason: "Write Failed", on: connection)
                    return
                }
                currentUpload.receivedBytes += Int64(data.count)
                self.activeUploads[uploadID] = currentUpload
                let nextRemaining = remaining - Int64(data.count)
                if nextRemaining == 0 {
                    self.finalizeFileChunk(uploadID: uploadID, isFinal: isFinal, keepAlive: keepAlive, leftover: Data(), on: connection)
                    return
                }
                self.streamUploadBodySlice(
                    remaining: nextRemaining,
                    pendingBuffer: Data(),
                    sessionID: sessionID,
                    uploadID: uploadID,
                    isFinal: isFinal,
                    keepAlive: keepAlive,
                    on: connection
                )
                return
            }
            if isComplete {
                self.abortUpload(uploadID)
                self.sendSimpleError(400, reason: "Incomplete Upload", on: connection)
                return
            }
            self.streamUploadBodySlice(
                remaining: remaining,
                pendingBuffer: Data(),
                sessionID: sessionID,
                uploadID: uploadID,
                isFinal: isFinal,
                keepAlive: keepAlive,
                on: connection
            )
        }
    }

    private func finalizeFileChunk(
        uploadID: String,
        isFinal: Bool,
        keepAlive: Bool,
        leftover: Data,
        on connection: NWConnection
    ) {
        guard var upload = activeUploads[uploadID] else {
            sendSimpleError(404, reason: "Unknown Upload", on: connection)
            return
        }
        if isFinal {
            guard upload.receivedBytes == upload.expectedSize else {
                abortUpload(uploadID)
                sendSimpleError(400, reason: "Size Mismatch", on: connection)
                return
            }
            activeUploads.removeValue(forKey: uploadID)
            do {
                try upload.handle.close()
                let destURL = ClipboardPhoneShare.uniqueDownloadURL(in: downloadsDirectory, filename: upload.filename)
                try FileManager.default.moveItem(at: upload.tempURL, to: destURL)
                notifyActivity()
                let callback = onReceivedFile
                let finalName = destURL.lastPathComponent
                let totalBytes = upload.receivedBytes
                let copyFlag = upload.copyToClipboard
                DispatchQueue.main.async {
                    callback?(destURL, finalName, totalBytes, copyFlag)
                }
                sendJSON(["ok": true, "filename": finalName], keepAlive: keepAlive, leftover: leftover, on: connection)
            } catch {
                try? FileManager.default.removeItem(at: upload.tempURL)
                sendSimpleError(500, reason: "Save Failed", on: connection)
            }
        } else {
            upload.nextChunkIndex += 1
            activeUploads[uploadID] = upload
            notifyActivity()
            sendJSON(["ok": true], keepAlive: keepAlive, leftover: leftover, on: connection)
        }
    }

    private func abortUpload(_ uploadID: String) {
        if let removed = activeUploads.removeValue(forKey: uploadID) {
            try? removed.handle.close()
            try? FileManager.default.removeItem(at: removed.tempURL)
        }
    }

    private func sendJSON(
        _ object: [String: Any],
        statusCode: Int = 200,
        reason: String = "OK",
        extraHeaders: [String: String] = [:],
        keepAlive: Bool = false,
        leftover: Data = Data(),
        on connection: NWConnection
    ) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{\"ok\":true}".utf8)
        let effectiveKeepAlive = keepAlive && statusCode < 400
        var header = "HTTP/1.1 \(statusCode) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
        for (key, value) in extraHeaders {
            header += "\(key): \(value)\r\n"
        }
        header += effectiveKeepAlive ? "Connection: keep-alive\r\nKeep-Alive: timeout=30\r\n\r\n" : "Connection: close\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(data)
        connection.send(content: packet, isComplete: !effectiveKeepAlive, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else {
                self?.finish(connection)
                return
            }
            self.afterResponse(keepAlive: effectiveKeepAlive, leftover: leftover, on: connection)
        })
    }

    private func sendSimpleError(
        _ code: Int,
        reason: String,
        extraHeaders: [String: String] = [:],
        on connection: NWConnection
    ) {
        let body = Data("\(code) \(reason)\n".utf8)
        var header = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n"
        for (key, value) in extraHeaders {
            header += "\(key): \(value)\r\n"
        }
        header += "Connection: close\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(body)
        connection.send(content: packet, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.finish(connection)
        })
    }

    private func sendBytes(
        _ data: Data,
        contentType: String,
        contentDisposition: String?,
        extraHeaders: [String: String] = [:],
        headOnly: Bool,
        keepAlive: Bool,
        leftover: Data,
        on connection: NWConnection
    ) {
        var header = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
        if let contentDisposition {
            header += "Content-Disposition: \(contentDisposition)\r\n"
        }
        for (key, value) in extraHeaders {
            header += "\(key): \(value)\r\n"
        }
        header += keepAlive ? "Connection: keep-alive\r\nKeep-Alive: timeout=30\r\n\r\n" : "Connection: close\r\n\r\n"
        var packet = Data(header.utf8)
        if !headOnly {
            packet.append(data)
        }
        connection.send(content: packet, isComplete: !keepAlive, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else {
                self?.finish(connection)
                return
            }
            self.afterResponse(keepAlive: keepAlive, leftover: leftover, on: connection)
        })
    }

    private func finish(_ connection: NWConnection) {
        activeConnections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    // MARK: - 手机 / PC 响应式聊天网页（TLS 双向认证与原生流式传输）

    private func renderHTMLPage() -> String {
        let titleText = escapeHTML(L("跨端互传"))
        let subtitleText = escapeHTML(L("TLS 加密 · 局域网双向直连"))
        let missingKeyText = escapeHTML(L("缺少连接密钥，请重新扫码或输入 6 位动态安全码连接。"))
        let fingerprintMismatchText = escapeHTML(L("证书指纹不匹配，可能存在中间人拦截，已中止连接。"))
        let serverAuthFailedText = escapeHTML(L("Mac 身份校验失败，已中止连接。"))
        let qrCollapsedErrorText = escapeHTML(L("连接通道已在 Mac 上收起锁定，如需连接新设备请在 Mac 点击「连接设备」。"))
        let autoConnectingText = escapeHTML(L("正在建立 TLS 双向认证连接…"))
        let pinHeadingText = escapeHTML(L("连接 Mac"))
        let pinHintQRText = escapeHTML(L("请输入 Mac「连接设备」弹窗中当前的 6 位动态安全码。"))
        let pinHintDirectText = escapeHTML(L("请输入 Mac 当前显示的 6 位动态安全码（每 30 秒自动轮换）。"))
        let pinPlaceholderText = escapeHTML("000000")
        let verifyBtnText = escapeHTML(L("验证并连接"))
        let verifyingText = escapeHTML(L("正在校验安全码…"))
        let pinRotateNoteText = escapeHTML(L("每 30 秒自动轮换"))
        let pendingText = escapeHTML(L("请核对下方 6 位核验码与 Mac 窗口一致后，在 Mac 上点击「允许连接」…"))
        let pairingCodeLabel = escapeHTML(L("核验码"))
        let rejectedText = escapeHTML(L("Mac 已拒绝或断开此次连接"))
        let lockedText = escapeHTML(L("安全码错误次数过多，本次链接已锁定，请在 Mac 上重新生成。"))
        let invalidPinPrefix = escapeHTML(L("安全码不匹配或已过期，还可尝试"))
        let remainingUnit = escapeHTML(L("次"))
        let enterPinPrompt = escapeHTML(L("请输入完整的 6 位数字安全码"))
        let connectedShortText = escapeHTML(L("TLS 已加密"))
        let filterAllText = escapeHTML(L("全部"))
        let filterMacText = escapeHTML(L("来自 Mac"))
        let filterSelfText = escapeHTML(L("本机"))
        let emptyHeadingText = escapeHTML(L("像聊天一样互传文字与文件"))
        let emptyTipText = escapeHTML(L("在 Mac 窗口拖入文件或发送文字会实时出现在这里；也可以在下方直接输入、粘贴或拖入文件发给 Mac。"))
        let sendPhotosTitle = escapeHTML(L("发照片 / 视频"))
        let sendFilesBtn = escapeHTML(L("添加文件"))
        let copyText = escapeHTML(L("复制文字"))
        let openLinkText = escapeHTML(L("打开链接"))
        let copiedText = escapeHTML(L("已复制到剪贴板"))
        let copyFailedText = escapeHTML(L("请手动全选复制上方文字"))
        let downloadText = escapeHTML(L("下载文件"))
        let downloadTxtText = escapeHTML(L("下载 TXT"))
        let saveImageText = escapeHTML(L("保存原图"))
        let shareSaveText = escapeHTML(L("分享 / 存相册"))
        let textPlaceholderMobile = escapeHTML(L("输入或粘贴文字发给 Mac…"))
        let textPlaceholderPC = escapeHTML(L("输入或粘贴文字、截图…（Enter 发送，Shift+Enter 换行）"))
        let composerHintPC = escapeHTML(L("支持拖入文件或 Ctrl+V 粘贴截图 · Enter 发送"))
        let sendBtnText = escapeHTML(L("发送"))
        let sendingText = escapeHTML(L("正在发送…"))
        let sentTextDone = escapeHTML(L("已发送至 Mac 剪贴板"))
        let sentFileDone = escapeHTML(L("已保存到 Mac 下载目录"))
        let sentLabel = escapeHTML(L("已发送"))
        let sendFailedText = escapeHTML(L("发送失败，请重试"))
        let sessionLostText = escapeHTML(L("连接已失效或被 Mac 断开，请重新连接"))
        let loadingPreviewText = escapeHTML(L("正在加载预览…"))
        let pastedImageNamePrefix = escapeHTML(L("粘贴图片"))
        let dropTitleText = escapeHTML(L("松开即可发送到 Mac"))
        let dropSubText = escapeHTML(L("支持多个文件并行上传，自动保存至 Mac「下载」目录"))
        let retryBtnText = escapeHTML(L("重新连接"))

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8"/>
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover"/>
        <title>\(titleText)</title>
        <style>
          :root {
            color-scheme: light dark;
            --bg: #F6F5F3;
            --card: #FFFFFF;
            --raised: #FFFFFF;
            --hover: #F4F2EF;
            --fill: #EFEDEA;
            --fill-hover: #E8E6E2;
            --border: #E6E3DF;
            --border-strong: #D5D2CD;
            --ink: #2E2D2B;
            --ink-2: #64625E;
            --ink-3: #85827C;
            --primary: #353431;
            --on-primary: #FFFFFF;
            --safe-bg: #E6F4EA;
            --safe-fg: #1F7A35;
            --warn-bg: #FAEEDA;
            --warn-fg: #8A5300;
            --danger-bg: #FBE8E5;
            --danger-fg: #B4302A;
            --scrim: rgba(23, 22, 21, 0.34);
          }
          @media (prefers-color-scheme: dark) {
            :root {
              --bg: #171615;
              --card: #1E1D1C;
              --raised: #2B2A28;
              --hover: #2A2927;
              --fill: #282725;
              --fill-hover: #2F2E2C;
              --border: #302F2D;
              --border-strong: #3D3B38;
              --ink: #ECEAE6;
              --ink-2: #A6A39D;
              --ink-3: #807D78;
              --primary: #ECEAE6;
              --on-primary: #171615;
              --safe-bg: #1B2E22;
              --safe-fg: #5FD36B;
              --warn-bg: #332910;
              --warn-fg: #F2B84B;
              --danger-bg: #321B19;
              --danger-fg: #F47468;
              --scrim: rgba(0, 0, 0, 0.56);
            }
          }
          * { box-sizing: border-box; }
          html, body { height: 100%; margin: 0; padding: 0; }
          body {
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Helvetica Neue", sans-serif;
            background: var(--bg); color: var(--ink);
            display: flex; flex-direction: column;
            -webkit-font-smoothing: antialiased;
          }
          .hidden { display: none !important; }
          .mono { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }
          .tabular { font-variant-numeric: tabular-nums; }

          .auth-shell {
            flex: 1; display: flex; align-items: center; justify-content: center;
            padding: 20px 16px;
          }
          .auth-card {
            width: 100%; max-width: 372px;
            background: var(--card); border: 0.5px solid var(--border);
            border-radius: 18px; padding: 26px 22px; text-align: center;
            display: flex; flex-direction: column; gap: 14px;
          }
          .icon-tile {
            width: 44px; height: 44px; border-radius: 14px; margin: 0 auto;
            background: var(--fill); color: var(--primary);
            display: flex; align-items: center; justify-content: center;
          }
          .icon-tile.warn { background: var(--warn-bg); color: var(--warn-fg); }
          .icon-tile.danger { background: var(--danger-bg); color: var(--danger-fg); }
          h1, h2 { margin: 0; }
          .auth-title { font-size: 16.5px; font-weight: 650; }
          .auth-sub { font-size: 12.5px; color: var(--ink-2); line-height: 1.5; }
          .device-pill {
            display: inline-flex; align-items: center; gap: 6px; margin: 0 auto;
            padding: 4px 10px; border-radius: 999px; font-size: 11.5px;
            background: var(--fill); color: var(--ink-2);
          }
          .pin-input {
            width: 100%; padding: 11px 12px; border-radius: 12px;
            border: 1px solid var(--border-strong); background: var(--bg); color: var(--ink);
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 26px; font-weight: 700; letter-spacing: 0.28em; text-align: center;
            outline: none;
          }
          .pin-input:focus { border-color: var(--primary); }
          .pin-note { font-size: 11.5px; color: var(--ink-3); }
          .sas-box {
            background: var(--bg); border: 0.5px solid var(--border);
            border-radius: 14px; padding: 14px 16px;
          }
          .sas-label { font-size: 11.5px; color: var(--ink-3); margin-bottom: 4px; }
          .sas-code {
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 30px; font-weight: 750; letter-spacing: 0.14em; color: var(--ink);
          }

          .btn {
            display: inline-flex; align-items: center; justify-content: center; gap: 6px;
            height: 36px; padding: 0 14px; border-radius: 999px; border: 0.5px solid transparent;
            font-size: 13px; font-weight: 550; cursor: pointer; text-decoration: none;
            white-space: nowrap; transition: opacity 0.12s ease, background 0.12s ease;
          }
          .btn:disabled { opacity: 0.42; cursor: not-allowed; }
          .btn.primary { background: var(--primary); color: var(--on-primary); }
          .btn.secondary { background: var(--fill); border-color: var(--border-strong); color: var(--ink); }
          .btn.sm { height: 26px; padding: 0 10px; font-size: 11.5px; }
          .btn.icon { width: 32px; height: 32px; padding: 0; }
          .status-msg { font-size: 12px; color: var(--ink-2); min-height: 16px; line-height: 1.45; }

          /* Main Chat Shell */
          .chat-shell { flex: 1; display: flex; flex-direction: column; min-height: 0; position: relative; }
          .topbar {
            height: 52px; padding: 0 16px; flex-shrink: 0;
            background: var(--card); border-bottom: 0.5px solid var(--border);
            display: flex; align-items: center; justify-content: space-between; gap: 10px;
          }
          .topbar-left { display: flex; align-items: center; gap: 10px; min-width: 0; }
          .mac-avatar {
            width: 30px; height: 30px; border-radius: 9px; flex-shrink: 0;
            background: var(--fill); color: var(--ink);
            display: flex; align-items: center; justify-content: center;
          }
          .topbar-title { font-size: 13.5px; font-weight: 650; line-height: 1.2; }
          .topbar-sub { font-size: 11px; color: var(--safe-fg); line-height: 1.2; margin-top: 1px; }
          .topbar-right { display: flex; align-items: center; gap: 8px; flex-shrink: 0; }
          .badge-safe {
            display: inline-flex; align-items: center; gap: 4px;
            height: 22px; padding: 0 8px; border-radius: 999px;
            background: var(--safe-bg); color: var(--safe-fg);
            font-size: 11px; font-weight: 600; white-space: nowrap;
          }
          .seg {
            display: none; padding: 2px; border-radius: 999px;
            background: var(--fill); border: 0.5px solid var(--border); gap: 1px;
          }
          .seg button {
            height: 22px; padding: 0 9px; border-radius: 999px; border: 0.5px solid transparent;
            background: transparent; color: var(--ink-2); font-size: 11.5px; font-weight: 500;
            cursor: pointer; white-space: nowrap;
          }
          .seg button.active {
            background: var(--raised); color: var(--ink); font-weight: 600; border-color: var(--border);
          }

          .messages-scroll {
            flex: 1; overflow-y: auto; padding: 16px; min-height: 0;
          }
          .messages-inner {
            max-width: 820px; margin: 0 auto;
            display: flex; flex-direction: column; gap: 12px;
          }
          .empty-state {
            flex: 1; display: flex; flex-direction: column; align-items: center; justify-content: center;
            text-align: center; padding: 48px 20px; gap: 10px;
          }
          .empty-title { font-size: 14px; font-weight: 600; }
          .empty-sub { font-size: 12.5px; color: var(--ink-2); max-width: 340px; line-height: 1.55; }

          .msg-row { display: flex; align-items: flex-end; gap: 8px; }
          .msg-row.out { flex-direction: row-reverse; }
          .msg-col { display: flex; flex-direction: column; max-width: 80%; min-width: 0; }
          .msg-row.in .msg-col { align-items: flex-start; }
          .msg-row.out .msg-col { align-items: flex-end; }
          .msg-meta { font-size: 10.5px; color: var(--ink-3); margin-bottom: 4px; }
          .bubble-text {
            padding: 10px 13px; font-size: 13.5px; line-height: 1.5;
            white-space: pre-wrap; word-break: break-word;
            user-select: text; -webkit-user-select: text;
          }
          .msg-row.in .bubble-text {
            background: var(--card); border: 0.5px solid var(--border);
            border-radius: 14px 14px 14px 4px;
          }
          .msg-row.out .bubble-text {
            background: var(--primary); color: var(--on-primary);
            border-radius: 14px 14px 4px 14px;
          }
          .bubble-card {
            background: var(--card); border: 0.5px solid var(--border);
            border-radius: 14px 14px 14px 4px; padding: 11px 12px;
            display: flex; flex-direction: column; gap: 8px;
            width: 280px; max-width: 100%;
          }
          .msg-row.out .bubble-card {
            border-color: var(--border-strong); border-radius: 14px 14px 4px 14px;
          }
          .card-head { display: flex; align-items: flex-start; gap: 10px; }
          .file-badge {
            width: 34px; height: 34px; border-radius: 9px; flex-shrink: 0;
            background: var(--safe-bg); color: var(--safe-fg);
            display: flex; align-items: center; justify-content: center;
          }
          .msg-row.out .file-badge { background: var(--fill); color: var(--ink); }
          .card-title { font-size: 12.5px; font-weight: 550; word-break: break-all; line-height: 1.35; }
          .card-meta { font-size: 11px; color: var(--ink-2); margin-top: 2px; }
          .card-actions {
            display: flex; flex-wrap: wrap; gap: 6px; padding-top: 8px;
            border-top: 0.5px solid var(--border);
          }
          .img-preview {
            width: 100%; max-height: 220px; border-radius: 9px;
            object-fit: cover; display: block; background: var(--fill);
          }
          .progress-track {
            width: 100%; height: 5px; border-radius: 99px; background: var(--fill); overflow: hidden;
          }
          .progress-fill {
            height: 100%; width: 0%; background: var(--primary); transition: width 0.14s ease;
          }
          .inline-copy-btn {
            margin-top: 4px; background: transparent; border: none; padding: 0;
            font-size: 11px; color: var(--ink-3); cursor: pointer;
          }
          .inline-copy-btn:hover { color: var(--ink); text-decoration: underline; }

          /* Composer: Mobile single-line vs PC structured 2-row */
          .composer-wrap {
            flex-shrink: 0; background: var(--bg);
            border-top: 0.5px solid var(--border);
            padding: 10px 14px calc(12px + env(safe-area-inset-bottom));
          }
          .composer-card {
            max-width: 820px; margin: 0 auto;
            background: var(--card); border: 1px solid var(--border);
            border-radius: 16px; padding: 8px;
            display: flex; align-items: center; gap: 8px;
          }
          .composer-card:focus-within { border-color: var(--primary); }
          .composer-mobile-tools { display: flex; align-items: center; gap: 6px; flex-shrink: 0; }
          .composer-input {
            flex: 1; min-width: 0; width: 100%; border: none; outline: none; resize: none;
            background: transparent; color: var(--ink); font-family: inherit;
            font-size: 14px; line-height: 1.45; max-height: 96px; padding: 4px 2px;
          }
          .composer-pc-bar { display: none; }
          .composer-hint { font-size: 11.5px; color: var(--ink-3); }

          /* Desktop >= 640px */
          @media (min-width: 640px) {
            .seg { display: inline-flex; }
            .msg-col { max-width: 68%; }
            .bubble-card { width: 312px; }
            .composer-wrap { padding: 12px 20px 16px; }
            .composer-card {
              flex-direction: column; align-items: stretch; gap: 8px;
              padding: 12px 14px 10px;
            }
            .composer-mobile-tools, .composer-send-mobile { display: none !important; }
            .composer-pc-bar {
              display: flex; align-items: center; justify-content: space-between; gap: 10px;
              padding-top: 6px; border-top: 0.5px solid var(--border);
            }
            .composer-pc-left { display: flex; align-items: center; gap: 10px; min-width: 0; }
          }

          /* Drag overlay for PC */
          .drop-overlay {
            position: fixed; inset: 0; z-index: 50; padding: 20px;
            background: var(--scrim); display: flex; align-items: center; justify-content: center;
          }
          .drop-inner {
            width: 100%; height: 100%; max-width: 860px; max-height: 560px;
            border-radius: 20px; border: 2px dashed var(--primary);
            background: var(--card); display: flex; flex-direction: column;
            align-items: center; justify-content: center; gap: 10px; text-align: center;
          }

          /* Toast */
          .toast {
            position: fixed; left: 50%; bottom: 86px; transform: translateX(-50%);
            background: var(--raised); border: 1px solid var(--border-strong); color: var(--ink);
            border-radius: 999px; padding: 7px 14px; font-size: 12px; font-weight: 500;
            box-shadow: 0 8px 24px rgba(0,0,0,0.16); z-index: 60; pointer-events: none;
            white-space: nowrap; max-width: calc(100% - 28px); overflow: hidden; text-overflow: ellipsis;
          }
        </style>
        </head>
        <body>
          <!-- Error Step -->
          <div id="step-error" class="auth-shell hidden">
            <div class="auth-card">
              <div class="icon-tile danger">
                <svg width="20" height="20" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><circle cx="9" cy="9" r="6.5"/><path d="M9 6v3.5M9 12.2h.01"/></svg>
              </div>
              <div class="auth-title">\(titleText)</div>
              <div id="fatal-error-text" class="auth-sub" style="color:var(--danger-fg);">\(missingKeyText)</div>
              <button class="btn primary" onclick="window.location.reload()">\(retryBtnText)</button>
            </div>
          </div>

          <!-- Connecting Step -->
          <div id="step-connecting" class="auth-shell hidden">
            <div class="auth-card">
              <div class="icon-tile">
                <svg width="20" height="20" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M9 2.2 3.5 4.4v4.3c0 3.4 2.3 6.2 5.5 7.1 3.2-.9 5.5-3.7 5.5-7.1V4.4L9 2.2z"/><path d="m6.6 9 1.6 1.6 3.2-3.2"/></svg>
              </div>
              <div class="auth-title">\(titleText) · TLS</div>
              <div class="auth-sub">\(autoConnectingText)</div>
            </div>
          </div>

          <!-- PIN Step (QR strict mode OR PC short URL direct mode) -->
          <div id="step-pin" class="auth-shell hidden">
            <div class="auth-card">
              <div class="icon-tile">
                <svg width="20" height="20" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M9 2.2 3.5 4.4v4.3c0 3.4 2.3 6.2 5.5 7.1 3.2-.9 5.5-3.7 5.5-7.1V4.4L9 2.2z"/><path d="m6.6 9 1.6 1.6 3.2-3.2"/></svg>
              </div>
              <div>
                <h2 class="auth-title">\(pinHeadingText)</h2>
                <div id="pin-hint" class="auth-sub" style="margin-top:4px;">\(pinHintDirectText)</div>
              </div>
              <div id="device-pill" class="device-pill"></div>
              <input id="pin-input" class="pin-input" type="tel" inputmode="numeric" maxlength="6" autocomplete="one-time-code" placeholder="\(pinPlaceholderText)" onkeydown="if(event.key==='Enter'){submitPin();}"/>
              <div class="pin-note">\(pinRotateNoteText)</div>
              <button id="pin-submit" class="btn primary" style="width:100%;" onclick="submitPin()">\(verifyBtnText)</button>
              <div id="pin-status" class="status-msg"></div>
            </div>
          </div>

          <!-- Pending Approval Step -->
          <div id="step-pending" class="auth-shell hidden">
            <div class="auth-card">
              <div class="icon-tile warn">
                <svg width="20" height="20" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M9 2.2 3.5 4.4v4.3c0 3.4 2.3 6.2 5.5 7.1 3.2-.9 5.5-3.7 5.5-7.1V4.4L9 2.2z"/><path d="m6.6 9 1.6 1.6 3.2-3.2"/></svg>
              </div>
              <div class="auth-title">\(pairingCodeLabel)</div>
              <div class="auth-sub">\(pendingText)</div>
              <div class="sas-box">
                <div class="sas-label">\(pairingCodeLabel)</div>
                <div id="sas-code" class="sas-code">--- ---</div>
              </div>
            </div>
          </div>

          <!-- Main Chat Step -->
          <div id="step-main" class="chat-shell hidden">
            <header class="topbar">
              <div class="topbar-left">
                <div class="mac-avatar">
                  <svg width="16" height="16" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round"><rect x="2.2" y="3" width="13.6" height="9.5" rx="1.6"/><path d="M6.2 15h5.6M9 12.5V15"/></svg>
                </div>
                <div>
                  <div class="topbar-title">\(titleText)</div>
                  <div class="topbar-sub">&#9679; \(subtitleText)</div>
                </div>
              </div>
              <div class="topbar-right">
                <div class="seg">
                  <button type="button" id="flt-all" class="active" onclick="setFilter('all')">\(filterAllText)</button>
                  <button type="button" id="flt-mac" onclick="setFilter('mac')">\(filterMacText)</button>
                  <button type="button" id="flt-self" onclick="setFilter('self')">\(filterSelfText)</button>
                </div>
                <span class="badge-safe">&#128274; \(connectedShortText)</span>
              </div>
            </header>

            <main id="messages-scroll" class="messages-scroll">
              <div id="empty-state" class="empty-state">
                <div class="icon-tile">
                  <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M21 14.5a3.5 3.5 0 0 1-3.5 3.5H8l-4.5 3V6.5A3.5 3.5 0 0 1 7 3h10.5A3.5 3.5 0 0 1 21 6.5z"/></svg>
                </div>
                <div class="empty-title">\(emptyHeadingText)</div>
                <div class="empty-sub">\(emptyTipText)</div>
              </div>
              <div id="messages-list" class="messages-inner"></div>
            </main>

            <footer class="composer-wrap">
              <input id="media-input" type="file" accept="image/*,video/*" multiple style="display:none" onchange="sendFiles(this.files, this)"/>
              <input id="file-input" type="file" multiple style="display:none" onchange="sendFiles(this.files, this)"/>
              <div class="composer-card">
                <div class="composer-mobile-tools">
                  <button type="button" class="btn secondary icon" title="\(sendPhotosTitle)" onclick="document.getElementById('media-input').click()">
                    <svg width="15" height="15" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="2.5" y="3.5" width="13" height="11" rx="1.8"/><circle cx="6.6" cy="7.3" r="1.2"/><path d="m3 12.6 3.6-3.2 2.7 2.3 2.3-2 3.4 2.9"/></svg>
                  </button>
                  <button type="button" class="btn secondary icon" title="\(sendFilesBtn)" onclick="document.getElementById('file-input').click()">
                    <svg width="15" height="15" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><path d="M8 3v10M3 8h10"/></svg>
                  </button>
                </div>

                <textarea id="send-text" class="composer-input" rows="2" placeholder="\(textPlaceholderPC)" onpaste="handleTextPaste(event)" onkeydown="handleComposerKey(event)" oninput="syncSendButton()"></textarea>

                <button id="send-btn-mobile" type="button" class="btn primary icon composer-send-mobile" disabled onclick="sendText()" title="\(sendBtnText)">
                  <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M8 12.8V3.4M4.3 7 8 3.2 11.7 7"/></svg>
                </button>

                <div class="composer-pc-bar">
                  <div class="composer-pc-left">
                    <button type="button" class="btn secondary sm" onclick="document.getElementById('file-input').click()">
                      <svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><path d="M8 3v10M3 8h10"/></svg>
                      <span>\(sendFilesBtn)</span>
                    </button>
                    <span class="composer-hint">\(composerHintPC)</span>
                  </div>
                  <button id="send-btn-pc" type="button" class="btn primary sm" disabled onclick="sendText()">
                    <span>\(sendBtnText)</span>
                    <svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M8 12.8V3.4M4.3 7 8 3.2 11.7 7"/></svg>
                  </button>
                </div>
              </div>
            </footer>
          </div>

          <div id="drop-overlay" class="drop-overlay hidden">
            <div class="drop-inner">
              <div class="icon-tile">
                <svg width="20" height="20" viewBox="0 0 28 28" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M14 19V6M8.5 11.5 14 6l5.5 5.5M5 22h18"/></svg>
              </div>
              <div class="auth-title">\(dropTitleText)</div>
              <div class="auth-sub">\(dropSubText)</div>
            </div>
          </div>

          <div id="toast" class="toast hidden"></div>

          <script>
          \(PhoneShareCrypto.inlineJS)

          var TOKEN = '\(token)';
          var REQUIRE_PIN = \(requiresPIN ? "true" : "false");
          var CHUNK_SIZE = \(PhoneShareCrypto.uploadChunkSize);
          var AUTH_MODE = 'qr';
          var QR_KEY = null;
          var QR_FP = '';
          var SESSION_ID = null;
          var pollTimer = null;
          var itemsTimer = null;
          var lastRevision = -1;
          var itemURLCache = {};
          var macItems = [];
          var localMessages = [];
          var activeFilter = 'all';
          var pasteCounter = 0;
          var toastTimer = null;
          var dragDepth = 0;

          function showEl(id, visible) {
            var el = document.getElementById(id);
            if (!el) return;
            if (visible) el.classList.remove('hidden');
            else el.classList.add('hidden');
          }

          function showToast(msg) {
            var el = document.getElementById('toast');
            if (!el) return;
            el.textContent = msg;
            el.classList.remove('hidden');
            if (toastTimer) clearTimeout(toastTimer);
            toastTimer = setTimeout(function() { el.classList.add('hidden'); }, 2200);
          }

          function showFatal(msg) {
            showEl('step-connecting', false);
            showEl('step-pin', false);
            showEl('step-pending', false);
            showEl('step-main', false);
            showEl('step-error', true);
            document.getElementById('fatal-error-text').textContent = msg;
          }

          function guessDeviceName() {
            var ua = navigator.userAgent || '';
            if (/iPhone/i.test(ua)) return 'iPhone';
            if (/iPad/i.test(ua)) return 'iPad';
            if (/Android/i.test(ua)) return 'Android';
            if (/Windows/i.test(ua)) return 'Windows PC';
            if (/Macintosh|Mac OS/i.test(ua)) return 'Mac';
            if (/Linux/i.test(ua)) return 'Linux PC';
            return 'Browser';
          }

          function formatNow() {
            var d = new Date();
            return String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0');
          }

          function syncPlaceholder() {
            var ta = document.getElementById('send-text');
            if (!ta) return;
            if (window.innerWidth < 640) {
              ta.rows = 1;
              ta.placeholder = '\(escapeJS(textPlaceholderMobile))';
            } else {
              ta.rows = 2;
              ta.placeholder = '\(escapeJS(textPlaceholderPC))';
            }
          }

          function syncSendButton() {
            var ta = document.getElementById('send-text');
            var hasText = !!((ta && ta.value || '').trim());
            var b1 = document.getElementById('send-btn-mobile');
            var b2 = document.getElementById('send-btn-pc');
            if (b1) b1.disabled = !hasText;
            if (b2) b2.disabled = !hasText;
          }

          function handleComposerKey(evt) {
            if (evt.key === 'Enter' && !evt.shiftKey && window.innerWidth >= 640) {
              evt.preventDefault();
              sendText();
            }
          }

          function initKey() {
            syncPlaceholder();
            window.addEventListener('resize', syncPlaceholder);
            var dp = document.getElementById('device-pill');
            if (dp) dp.textContent = guessDeviceName();

            var hash = window.location.hash || '';
            var match = hash.match(/(?:^|[#&])k=([A-Za-z0-9_-]+)/);
            var fpMatch = hash.match(/(?:^|[#&])fp=([A-Fa-f0-9]+)/);
            if (match) {
              try {
                var decoded = psBase64UrlDecode(match[1]);
                if (decoded.length === 32) QR_KEY = decoded;
              } catch (e) { QR_KEY = null; }
            }
            if (fpMatch) {
              QR_FP = fpMatch[1].toLowerCase();
            }
            if (window.history && window.history.replaceState) {
              try {
                window.history.replaceState(null, '', window.location.pathname + window.location.search);
              } catch (e) {}
            }

            if (QR_KEY) {
              AUTH_MODE = 'qr';
              if (!REQUIRE_PIN) {
                showEl('step-connecting', true);
                authenticateWithPin('');
              } else {
                document.getElementById('pin-hint').textContent = '\(escapeJS(pinHintQRText))';
                showEl('step-pin', true);
                setTimeout(function() { var inp = document.getElementById('pin-input'); if (inp) inp.focus(); }, 60);
              }
            } else {
              AUTH_MODE = 'pin';
              QR_KEY = new Uint8Array(32);
              document.getElementById('pin-hint').textContent = '\(escapeJS(pinHintDirectText))';
              showEl('step-pin', true);
              setTimeout(function() { var inp = document.getElementById('pin-input'); if (inp) inp.focus(); }, 60);
            }
          }

          function submitPin() {
            var inp = document.getElementById('pin-input');
            var status = document.getElementById('pin-status');
            var digits = String((inp && inp.value) || '').replace(/\\D+/g, '');
            if (digits.length !== 6) {
              status.style.color = 'var(--warn-fg)';
              status.textContent = '\(escapeJS(enterPinPrompt))';
              return;
            }
            authenticateWithPin(digits);
          }

          async function authenticateWithPin(digits) {
            var inp = document.getElementById('pin-input');
            var btn = document.getElementById('pin-submit');
            var status = document.getElementById('pin-status');
            if (btn) btn.disabled = true;
            if (status && (REQUIRE_PIN || AUTH_MODE === 'pin')) {
              status.style.color = 'var(--ink-2)';
              status.textContent = '\(escapeJS(verifyingText))';
            }
            try {
              var clientNonce = psRandomHex16();
              var chResp = await fetch('/' + TOKEN + '/challenge', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ clientNonce: clientNonce })
              });
              if (chResp.status === 429) {
                showFatal('\(escapeJS(lockedText))');
                return;
              }
              if (!chResp.ok) throw new Error('challenge_' + chResp.status);
              var chJson = await chResp.json();
              var certFp = String(chJson.certFingerprint || '').toLowerCase();
              if (!certFp || (QR_FP && certFp.indexOf(QR_FP) !== 0)) {
                showFatal('\(escapeJS(fingerprintMismatchText))');
                return;
              }

              var sessionKey = psDeriveKey(QR_KEY, digits, TOKEN, certFp);
              var clientProof = psClientAuthProof(sessionKey, chJson.challenge, clientNonce, TOKEN, certFp);
              var expectedServerProof = psServerAuthProof(sessionKey, chJson.challenge, clientNonce, TOKEN, certFp);
              var pairingCode = psPairingCode(sessionKey, chJson.challenge, clientNonce, certFp);

              var authResp = await fetch('/' + TOKEN + '/auth', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                  mode: AUTH_MODE,
                  challenge: chJson.challenge,
                  clientNonce: clientNonce,
                  proof: clientProof,
                  device: guessDeviceName()
                })
              });
              var authJson = await authResp.json().catch(function() { return {}; });
              if (authResp.status === 429) {
                showFatal('\(escapeJS(lockedText))');
                return;
              }
              if (authResp.status === 403) {
                if (authJson.error === 'qr_collapsed') {
                  showFatal('\(escapeJS(qrCollapsedErrorText))');
                  return;
                }
                if (AUTH_MODE === 'qr' && !REQUIRE_PIN) {
                  showFatal('\(escapeJS(missingKeyText))');
                  return;
                }
                if (btn) btn.disabled = false;
                status.style.color = 'var(--danger-fg)';
                if (typeof authJson.remaining === 'number') {
                  status.textContent = '\(escapeJS(invalidPinPrefix)) ' + authJson.remaining + ' \(escapeJS(remainingUnit))';
                } else {
                  status.textContent = '\(escapeJS(sendFailedText))';
                }
                if (inp) { inp.value = ''; inp.focus(); }
                return;
              }
              if (!authResp.ok) throw new Error('auth_' + authResp.status);
              if (!psConstantTimeEqual(String(authJson.serverProof || '').toLowerCase(), expectedServerProof)) {
                showFatal('\(escapeJS(serverAuthFailedText))');
                return;
              }
              SESSION_ID = authJson.sessionId;
              showEl('step-connecting', false);
              showEl('step-pin', false);
              if (authJson.status === 'approved') {
                await enterMain();
              } else {
                var codeEl = document.getElementById('sas-code');
                if (codeEl) codeEl.textContent = psFormatPairingCode(pairingCode);
                showEl('step-pending', true);
                pollApproval();
              }
            } catch (e) {
              if (AUTH_MODE === 'qr' && !REQUIRE_PIN) {
                showFatal('\(escapeJS(sessionLostText))');
                return;
              }
              if (btn) btn.disabled = false;
              if (status) {
                status.style.color = 'var(--danger-fg)';
                status.textContent = '\(escapeJS(sendFailedText))';
              }
            }
          }

          async function pollApproval() {
            if (!SESSION_ID) return;
            try {
              var resp = await fetch('/' + TOKEN + '/auth-status', {
                headers: { 'X-Session': SESSION_ID }
              });
              if (resp.status === 403) {
                showFatal('\(escapeJS(rejectedText))');
                return;
              }
              var data = await resp.json();
              if (data.status === 'approved') {
                showEl('step-pending', false);
                await enterMain();
                return;
              }
              pollTimer = setTimeout(pollApproval, 700);
            } catch (e) {
              pollTimer = setTimeout(pollApproval, 1000);
            }
          }

          async function enterMain() {
            showEl('step-main', true);
            bindDragAndDrop();
            await refreshMacItems();
            startItemsPolling();
          }

          function bindDragAndDrop() {
            window.addEventListener('dragenter', function(e) {
              if (!SESSION_ID) return;
              e.preventDefault();
              dragDepth++;
              showEl('drop-overlay', true);
            });
            window.addEventListener('dragover', function(e) {
              if (!SESSION_ID) return;
              e.preventDefault();
            });
            window.addEventListener('dragleave', function(e) {
              e.preventDefault();
              dragDepth = Math.max(0, dragDepth - 1);
              if (dragDepth === 0) showEl('drop-overlay', false);
            });
            window.addEventListener('drop', function(e) {
              e.preventDefault();
              dragDepth = 0;
              showEl('drop-overlay', false);
              if (!SESSION_ID) return;
              var files = e.dataTransfer && e.dataTransfer.files;
              if (files && files.length) sendFiles(files, null);
            });
          }

          function startItemsPolling() {
            if (itemsTimer) clearInterval(itemsTimer);
            itemsTimer = setInterval(function() {
              if (document.hidden || !SESSION_ID) return;
              refreshMacItems();
            }, 1500);
          }

          document.addEventListener('visibilitychange', function() {
            if (!document.hidden && SESSION_ID && !document.getElementById('step-main').classList.contains('hidden')) {
              refreshMacItems();
            }
          });

          function setFilter(f) {
            activeFilter = f;
            document.getElementById('flt-all').classList.toggle('active', f === 'all');
            document.getElementById('flt-mac').classList.toggle('active', f === 'mac');
            document.getElementById('flt-self').classList.toggle('active', f === 'self');
            renderConversation(true);
          }

          async function requestItemTicket(itemId) {
            var resp = await fetch('/' + TOKEN + '/item/' + encodeURIComponent(itemId) + '/ticket', {
              method: 'POST',
              headers: { 'X-Session': SESSION_ID }
            });
            if (resp.status === 403) throw new Error('session_lost');
            if (!resp.ok) throw new Error('ticket_' + resp.status);
            return await resp.json();
          }

          function triggerNativeDownload(url, filename) {
            var a = document.createElement('a');
            a.href = url;
            a.download = filename || '';
            document.body.appendChild(a);
            a.click();
            document.body.removeChild(a);
          }

          function formatBytes(n) {
            if (n < 1024) return n + ' B';
            if (n < 1024 * 1024) return (n / 1024).toFixed(1) + ' KB';
            return (n / (1024 * 1024)).toFixed(1) + ' MB';
          }

          function isSingleHTTPURL(text) {
            return /^https?:\\/\\/\\S+$/i.test(String(text || '').trim());
          }

          function handleSessionLost() {
            if (itemsTimer) { clearInterval(itemsTimer); itemsTimer = null; }
            showFatal('\(escapeJS(sessionLostText))');
          }

          function canShareFiles() {
            try { return !!(navigator.canShare && navigator.share); } catch (e) { return false; }
          }

          async function refreshMacItems() {
            try {
              var resp = await fetch('/' + TOKEN + '/items', { headers: { 'X-Session': SESSION_ID } });
              if (resp.status === 403) { handleSessionLost(); return; }
              if (!resp.ok) return;
              var data = await resp.json();
              if (data.revision === lastRevision) return;
              lastRevision = data.revision;
              macItems = (data.items || []).map(function(item) {
                return { dir: 'in', ts: new Date(item.createdAt || Date.now()).getTime() || Date.now(), item: item };
              });
              renderConversation(true);
            } catch (e) {}
          }

          function renderConversation(scrollBottom) {
            var list = document.getElementById('messages-list');
            var empty = document.getElementById('empty-state');
            var merged = [];
            macItems.forEach(function(x) {
              if (activeFilter === 'all' || activeFilter === 'mac') merged.push(x);
            });
            localMessages.forEach(function(x) {
              if (activeFilter === 'all' || activeFilter === 'self') merged.push(x);
            });
            merged.sort(function(a, b) { return a.ts - b.ts; });

            if (!merged.length) {
              empty.classList.remove('hidden');
              list.innerHTML = '';
              return;
            }
            empty.classList.add('hidden');
            list.innerHTML = '';

            merged.forEach(function(entry) {
              if (entry.dir === 'in') list.appendChild(buildMacBubble(entry.item));
              else list.appendChild(buildSelfBubble(entry));
            });

            if (scrollBottom) {
              var scroller = document.getElementById('messages-scroll');
              if (scroller) scroller.scrollTop = scroller.scrollHeight;
            }
          }

          function buildMacBubble(item) {
            var row = document.createElement('div');
            row.className = 'msg-row in';
            var col = document.createElement('div');
            col.className = 'msg-col';

            var meta = document.createElement('div');
            meta.className = 'msg-meta';
            meta.textContent = 'Mac · ' + formatBytes(item.byteCount || 0);
            col.appendChild(meta);

            if (item.kind === 'text') {
              var bubble = document.createElement('div');
              bubble.className = 'bubble-text';
              bubble.textContent = item.inlineText != null ? item.inlineText : '\(escapeJS(loadingPreviewText))';
              col.appendChild(bubble);

              var copyBtn = document.createElement('button');
              copyBtn.className = 'inline-copy-btn';
              copyBtn.textContent = '\(escapeJS(copyText))';
              copyBtn.onclick = function() { copyRawText(bubble.textContent || ''); };
              col.appendChild(copyBtn);

              var bindText = function(fullText) {
                bubble.textContent = fullText;
                if (isSingleHTTPURL(fullText)) {
                  var openA = document.createElement('a');
                  openA.className = 'btn secondary sm';
                  openA.style.marginTop = '6px';
                  openA.href = fullText.trim();
                  openA.target = '_blank';
                  openA.rel = 'noopener noreferrer';
                  openA.textContent = '\(escapeJS(openLinkText))';
                  col.appendChild(openA);
                }
              };
              if (item.inlineText != null) bindText(item.inlineText);
              else {
                requestItemTicket(item.id).then(function(t) {
                  return fetch(t.previewUrl).then(function(r) {
                    if (r.status === 403) throw new Error('session_lost');
                    return r.text();
                  });
                }).then(bindText).catch(function(e) {
                  if (e.message === 'session_lost') handleSessionLost();
                });
              }
            } else if (item.kind === 'image') {
              var card = document.createElement('div');
              card.className = 'bubble-card';
              var img = document.createElement('img');
              img.className = 'img-preview';
              img.alt = '';
              card.appendChild(img);
              var title = document.createElement('div');
              title.className = 'card-title';
              title.textContent = item.filename || item.title;
              card.appendChild(title);
              var act = document.createElement('div');
              act.className = 'card-actions';
              card.appendChild(act);
              col.appendChild(card);

              var bindImg = function(ticket) {
                itemURLCache[item.id] = ticket;
                img.src = ticket.previewUrl;
                act.innerHTML = '';
                var fname = item.filename || 'image.png';
                if (canShareFiles()) {
                  var shBtn = document.createElement('button');
                  shBtn.className = 'btn secondary sm';
                  shBtn.textContent = '\(escapeJS(shareSaveText))';
                  shBtn.onclick = async function() {
                    try {
                      var t = await requestItemTicket(item.id);
                      var r = await fetch(t.previewUrl);
                      var blob = await r.blob();
                      var fileObj = new File([blob], fname, { type: blob.type || item.mimeType || 'image/png' });
                      if (navigator.canShare({ files: [fileObj] })) {
                        await navigator.share({ files: [fileObj], title: fname });
                        return;
                      }
                      triggerNativeDownload(t.downloadUrl, fname);
                    } catch (e) {
                      if (e && e.name === 'AbortError') return;
                      if (e && e.message === 'session_lost') handleSessionLost();
                      else triggerNativeDownload(ticket.downloadUrl, fname);
                    }
                  };
                  act.appendChild(shBtn);
                }
                var svBtn = document.createElement('button');
                svBtn.className = 'btn primary sm';
                svBtn.textContent = '\(escapeJS(saveImageText))';
                svBtn.onclick = async function() {
                  try {
                    var t = await requestItemTicket(item.id);
                    triggerNativeDownload(t.downloadUrl, fname);
                  } catch (e) {
                    if (e.message === 'session_lost') handleSessionLost();
                    else showToast('\(escapeJS(sendFailedText))');
                  }
                };
                act.appendChild(svBtn);
              };
              if (itemURLCache[item.id]) bindImg(itemURLCache[item.id]);
              else {
                requestItemTicket(item.id).then(bindImg).catch(function(e) {
                  if (e.message === 'session_lost') handleSessionLost();
                });
              }
            } else {
              var fcard = document.createElement('div');
              fcard.className = 'bubble-card';
              var fhead = document.createElement('div');
              fhead.className = 'card-head';
              fhead.innerHTML = '<div class="file-badge"><svg width="16" height="16" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.6"><path d="M4.5 2.5h5.8L14 6.2v9.3a1 1 0 0 1-1 1H4.5a1 1 0 0 1-1-1v-12a1 1 0 0 1 1-1z"/><path d="M10 2.5V6.5h4"/></svg></div>';
              var finfo = document.createElement('div');
              finfo.style.minWidth = '0';
              var ftitle = document.createElement('div');
              ftitle.className = 'card-title';
              ftitle.textContent = item.filename || item.title;
              var fmeta = document.createElement('div');
              fmeta.className = 'card-meta tabular';
              fmeta.textContent = formatBytes(item.byteCount || 0);
              finfo.appendChild(ftitle);
              finfo.appendChild(fmeta);
              fhead.appendChild(finfo);
              fcard.appendChild(fhead);

              var fact = document.createElement('div');
              fact.className = 'card-actions';
              var dlBtn = document.createElement('button');
              dlBtn.className = 'btn primary sm';
              dlBtn.textContent = '\(escapeJS(downloadText))';
              dlBtn.onclick = async function() {
                dlBtn.disabled = true;
                try {
                  var ticket = await requestItemTicket(item.id);
                  triggerNativeDownload(ticket.downloadUrl, item.filename || 'download.bin');
                } catch (e) {
                  if (e.message === 'session_lost') { handleSessionLost(); return; }
                  showToast('\(escapeJS(sendFailedText))');
                }
                dlBtn.disabled = false;
              };
              fact.appendChild(dlBtn);
              if (item.kind === 'text') {
                var txtBtn = document.createElement('button');
                txtBtn.className = 'btn secondary sm';
                txtBtn.textContent = '\(escapeJS(downloadTxtText))';
                fact.appendChild(txtBtn);
              }
              fcard.appendChild(fact);
              col.appendChild(fcard);
            }

            row.appendChild(col);
            return row;
          }

          function buildSelfBubble(entry) {
            var row = document.createElement('div');
            row.className = 'msg-row out';
            var col = document.createElement('div');
            col.className = 'msg-col';

            var meta = document.createElement('div');
            meta.className = 'msg-meta tabular';
            meta.textContent = (entry.statusText || '\(escapeJS(sentLabel))') + ' · ' + entry.timeStr;
            col.appendChild(meta);

            if (entry.kind === 'text') {
              var bubble = document.createElement('div');
              bubble.className = 'bubble-text';
              bubble.textContent = entry.text;
              col.appendChild(bubble);
            } else {
              var card = document.createElement('div');
              card.className = 'bubble-card';
              var head = document.createElement('div');
              head.className = 'card-head';
              head.innerHTML = '<div class="file-badge"><svg width="16" height="16" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.6"><path d="M4.5 2.5h5.8L14 6.2v9.3a1 1 0 0 1-1 1H4.5a1 1 0 0 1-1-1v-12a1 1 0 0 1 1-1z"/><path d="M10 2.5V6.5h4"/></svg></div>';
              var info = document.createElement('div');
              info.style.minWidth = '0';
              var t = document.createElement('div');
              t.className = 'card-title';
              t.textContent = entry.filename;
              var m = document.createElement('div');
              m.className = 'card-meta tabular';
              m.textContent = formatBytes(entry.size || 0) + (entry.uploading ? (' · ' + entry.progress + '%') : '');
              info.appendChild(t);
              info.appendChild(m);
              head.appendChild(info);
              card.appendChild(head);
              if (entry.uploading) {
                var track = document.createElement('div');
                track.className = 'progress-track';
                var fill = document.createElement('div');
                fill.className = 'progress-fill';
                fill.style.width = entry.progress + '%';
                track.appendChild(fill);
                card.appendChild(track);
              }
              col.appendChild(card);
            }

            row.appendChild(col);
            return row;
          }

          function copyRawText(text) {
            if (navigator.clipboard && window.isSecureContext) {
              navigator.clipboard.writeText(text).then(function() {
                showToast('\(escapeJS(copiedText))');
              }).catch(function() { fallbackCopy(text); });
            } else {
              fallbackCopy(text);
            }
          }

          function fallbackCopy(text) {
            var ta = document.createElement('textarea');
            ta.value = text;
            ta.setAttribute('readonly', '');
            ta.style.position = 'fixed';
            ta.style.top = '-9999px';
            document.body.appendChild(ta);
            ta.focus();
            ta.select();
            try {
              var ok = document.execCommand('copy');
              showToast(ok ? '\(escapeJS(copiedText))' : '\(escapeJS(copyFailedText))');
            } catch (e) {
              showToast('\(escapeJS(copyFailedText))');
            }
            document.body.removeChild(ta);
          }

          function handleTextPaste(evt) {
            var items = (evt.clipboardData && evt.clipboardData.items) || [];
            var files = [];
            for (var i = 0; i < items.length; i++) {
              if (items[i].kind === 'file') {
                var blob = items[i].getAsFile();
                if (blob) {
                  pasteCounter++;
                  var ext = (blob.type && blob.type.split('/')[1]) || 'png';
                  ext = ext.replace(/[^a-z0-9]/gi, '') || 'png';
                  var named = blob.name ? blob : new File([blob], '\(escapeJS(pastedImageNamePrefix))-' + pasteCounter + '.' + ext, { type: blob.type || 'image/png' });
                  files.push(named);
                }
              }
            }
            if (files.length) {
              evt.preventDefault();
              sendFiles(files, null);
            }
          }

          async function sendText() {
            var box = document.getElementById('send-text');
            var text = (box.value || '').trim();
            if (!text) return;
            box.value = '';
            syncSendButton();
            var msg = { dir: 'out', kind: 'text', text: text, ts: Date.now(), timeStr: formatNow(), statusText: '\(escapeJS(sendingText))' };
            localMessages.push(msg);
            renderConversation(true);
            try {
              var resp = await fetch('/' + TOKEN + '/upload-text', {
                method: 'POST',
                headers: { 'X-Session': SESSION_ID, 'Content-Type': 'text/plain; charset=utf-8' },
                body: text
              });
              if (resp.status === 403) { handleSessionLost(); return; }
              if (!resp.ok) throw new Error('HTTP ' + resp.status);
              msg.statusText = '\(escapeJS(sentLabel))';
              showToast('\(escapeJS(sentTextDone))');
              renderConversation(false);
            } catch (e) {
              msg.statusText = '\(escapeJS(sendFailedText))';
              showToast('\(escapeJS(sendFailedText))');
              renderConversation(false);
            }
          }

          async function sendFiles(fileList, inputEl) {
            var files = Array.prototype.slice.call(fileList || []);
            if (!files.length) return;
            for (var i = 0; i < files.length; i++) {
              var f = files[i];
              var entry = {
                dir: 'out', kind: 'file', filename: f.name || 'upload.bin', size: f.size || 0,
                ts: Date.now() + i, timeStr: formatNow(), uploading: true, progress: 0,
                statusText: '\(escapeJS(sendingText))'
              };
              localMessages.push(entry);
              renderConversation(true);
              try {
                await uploadFile(f, function(pct) {
                  entry.progress = Math.round(pct * 100);
                  renderConversation(false);
                });
                entry.uploading = false;
                entry.progress = 100;
                entry.statusText = '\(escapeJS(sentLabel))';
                renderConversation(false);
              } catch (e) {
                entry.uploading = false;
                entry.statusText = '\(escapeJS(sendFailedText))';
                if (e.message === 'session_lost') { handleSessionLost(); return; }
                showToast('\(escapeJS(sendFailedText)): ' + f.name);
                renderConversation(false);
                if (inputEl) inputEl.value = '';
                return;
              }
            }
            showToast('\(escapeJS(sentFileDone))');
            if (inputEl) inputEl.value = '';
          }

          async function uploadFile(file, onProgress) {
            var metaObj = { filename: file.name || 'upload.bin', size: file.size || 0, copyClipboard: true };
            var initResp = await fetch('/' + TOKEN + '/upload-file/init', {
              method: 'POST',
              headers: { 'X-Session': SESSION_ID, 'Content-Type': 'application/json' },
              body: JSON.stringify(metaObj)
            });
            if (initResp.status === 403) throw new Error('session_lost');
            if (!initResp.ok) throw new Error('init_' + initResp.status);
            var initJson = await initResp.json();
            var uploadId = initJson.uploadId;
            var total = file.size || 0;
            var chunkCount = total === 0 ? 1 : Math.ceil(total / CHUNK_SIZE);
            for (var idx = 0; idx < chunkCount; idx++) {
              var start = idx * CHUNK_SIZE;
              var end = Math.min(total, start + CHUNK_SIZE);
              var isFinal = (idx === chunkCount - 1);
              var chunkResp = await fetch('/' + TOKEN + '/upload-file/chunk', {
                method: 'POST',
                headers: {
                  'X-Session': SESSION_ID,
                  'X-Upload-Id': uploadId,
                  'X-Chunk-Index': String(idx),
                  'X-Chunk-Final': isFinal ? '1' : '0',
                  'Content-Type': 'application/octet-stream'
                },
                body: file.slice(start, end)
              });
              if (chunkResp.status === 403) throw new Error('session_lost');
              if (!chunkResp.ok) throw new Error('chunk_' + chunkResp.status);
              onProgress((idx + 1) / chunkCount);
            }
          }

          initKey();
          </script>
        </body>
        </html>
        """
    }

    private func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private func escapeJS(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "")
    }
}

// MARK: - 独立双向互传窗口与界面

enum PhoneShareLayoutMetrics {
    static let defaultSize = NSSize(width: 760, height: 580)
    static let minSize = NSSize(width: 640, height: 480)
    static let defaultQRCollapsed = true
    static let frameAutosaveName = "PhoneShareWindow.v2"
}

enum PhoneTransferFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case incoming
    case outgoing

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .incoming: L("手机")
        case .outgoing: L("本机")
        }
    }

    func matches(isIncoming: Bool) -> Bool {
        switch self {
        case .all: true
        case .incoming: isIncoming
        case .outgoing: !isIncoming
        }
    }
}

private final class PhoneShareWindow: NSWindow {
    var onEscape: (() -> Bool)?

    override func cancelOperation(_ sender: Any?) {
        if onEscape?() == true {
            return
        }
        super.cancelOperation(sender)
    }
}

private struct PhoneTransferEntry: Identifiable, Equatable {
    enum Direction: Equatable {
        case incoming
        case outgoing
    }

    let id: String
    let direction: Direction
    let isText: Bool
    let isImage: Bool
    let title: String
    let subtitle: String
    let text: String?
    let fileURL: URL?
    let sizeLabel: String
    let timestamp: Date
}

@MainActor
private final class PhoneShareViewModel: ObservableObject {
    enum Mode: Equatable {
        case offlineQR
        case startingLAN
        case lanReady(
            port: UInt16,
            token: String,
            qrKeyFragment: String,
            pin: String,
            certShortFingerprint: String,
            certFormattedFingerprint: String
        )
        case expired
        case error(String)
    }

    static let strictSecurityKey = "prismkit.phoneshare.strictSecurity"

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    @Published var title = L("跨端互传")
    @Published var detail = ""
    @Published var mode: Mode = .startingLAN
    @Published var addresses: [ClipboardPhoneShare.LocalAddress] = []
    @Published var selectedAddressID: String = ""
    @Published var qrImage: NSImage?
    @Published var isQRCollapsed = PhoneShareLayoutMetrics.defaultQRCollapsed
    @Published var canSwitchToLAN = false
    @Published var copiedToast = false
    @Published var strictSecurity: Bool = UserDefaults.standard.bool(forKey: PhoneShareViewModel.strictSecurityKey)
    @Published var accessPIN: String = ""
    @Published var pinSecondsRemaining: Int = Int(PhoneShareHTTPServer.pinRotationInterval)
    @Published var composeText = ""
    @Published var isDropTargeted = false
    @Published var isZipping = false
    @Published var incomingEntries: [PhoneTransferEntry] = []
    @Published var outgoingEntries: [PhoneTransferEntry] = []
    @Published var pendingApprovals: [PhoneShareApprovalRequest] = []
    @Published var approvedClients: [PhoneShareApprovedClient] = []
    @Published var pinLocked = false
    @Published var filter: PhoneTransferFilter = .all
    @Published var showSecurityPopover = false
    @Published var showDevicesPopover = false
    @Published var showPairingDetails = false
    @Published var actionNotice: String?

    private var thumbnailCache: [String: NSImage] = [:]
    private var noticeTask: Task<Void, Never>?

    var combinedEntries: [PhoneTransferEntry] {
        (incomingEntries + outgoingEntries).sorted { $0.timestamp > $1.timestamp }
    }

    var chronologicalEntries: [PhoneTransferEntry] {
        (incomingEntries + outgoingEntries)
            .filter { filter.matches(isIncoming: $0.direction == .incoming) }
            .sorted {
                if $0.timestamp != $1.timestamp {
                    return $0.timestamp < $1.timestamp
                }
                return $0.id < $1.id
            }
    }

    var isQRCollapsibleMode: Bool {
        switch mode {
        case .offlineQR, .lanReady: true
        case .startingLAN, .expired, .error: false
        }
    }

    var currentShareURL: String? {
        guard case .lanReady(let port, let token, let qrKeyFragment, _, let certShortFingerprint, _) = mode,
              let addr = addresses.first(where: { $0.id == selectedAddressID }) ?? addresses.first else {
            return nil
        }
        return "https://\(addr.ip):\(port)/\(token)#k=\(qrKeyFragment)&fp=\(certShortFingerprint)"
    }

    var displayURL: String? {
        guard case .lanReady(let port, let token, _, _, _, _) = mode,
              let addr = addresses.first(where: { $0.id == selectedAddressID }) ?? addresses.first else {
            return nil
        }
        return "https://\(addr.ip):\(port)/\(token)"
    }

    var shortShareURL: String? {
        guard case .lanReady(let port, _, _, _, _, _) = mode,
              let addr = addresses.first(where: { $0.id == selectedAddressID }) ?? addresses.first else {
            return nil
        }
        return "https://\(addr.ip):\(port)"
    }

    func showNotice(_ text: String) {
        actionNotice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard let self, !Task.isCancelled else { return }
            self.actionNotice = nil
        }
    }

    func formattedTime(_ date: Date) -> String {
        Self.timeFormatter.string(from: date)
    }

    func thumbnail(for entry: PhoneTransferEntry) -> NSImage? {
        guard entry.isImage, let url = entry.fileURL else { return nil }
        if let cached = thumbnailCache[entry.id] { return cached }
        guard let source = NSImage(contentsOf: url) else { return nil }
        let maxWidth: CGFloat = 260
        let size = source.size
        guard size.width > 0, size.height > 0 else { return nil }
        let targetSize: NSSize
        if size.width > maxWidth {
            let scale = maxWidth / size.width
            targetSize = NSSize(width: maxWidth, height: max(1, (size.height * scale).rounded()))
        } else {
            targetSize = size
        }
        let thumb = NSImage(size: targetSize)
        thumb.lockFocus()
        source.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1.0)
        thumb.unlockFocus()
        thumbnailCache[entry.id] = thumb
        return thumb
    }

    func clearThumbnailCache(for entryID: String? = nil) {
        if let entryID {
            thumbnailCache.removeValue(forKey: entryID)
        } else {
            thumbnailCache.removeAll()
        }
    }

    func refreshQR(offlinePayload: String?) {
        switch mode {
        case .offlineQR:
            if let offlinePayload {
                qrImage = ClipboardPhoneShare.generateQRCode(for: offlinePayload, size: 196)
            }
        case .lanReady:
            if let url = currentShareURL {
                qrImage = ClipboardPhoneShare.generateQRCode(for: url, size: 196)
            }
        case .startingLAN, .expired, .error:
            qrImage = nil
        }
    }
}

@MainActor
private final class PhoneShareWindowController: NSObject, NSWindowDelegate {
    static let windowID = NSUserInterfaceItemIdentifier("PrismKitPhoneShare")

    private let viewModel = PhoneShareViewModel()
    private var window: NSWindow?
    private var server: PhoneShareHTTPServer?
    private var autoStopTask: Task<Void, Never>?
    private var pinCountdownTask: Task<Void, Never>?
    private var lastOfflineText: String?
    private var pendingOutgoingPayloads: [(payload: PhoneSharePayload, isTempZip: Bool)] = []
    private var outgoingTimestamps: [String: Date] = [:]

    func showReceiveFromPhone() {
        viewModel.title = L("跨端互传")
        if isLANReady {
            presentWindow()
            return
        }
        viewModel.detail = L("手机扫码或电脑浏览器输入地址，TLS 双向认证极速互传")
        startLANServer(initialPayload: .receiveOnly)
    }

    func show(text: String) {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else {
            NSSound.beep()
            return
        }
        viewModel.title = L("手机互传")
        let sizeLabel = ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file)
        let previewLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        viewModel.detail = "\(String(previewLine.prefix(64))) · \(sizeLabel)"
        lastOfflineText = text.utf8.count <= ClipboardPhoneShare.maxOfflineQRUTF8Bytes ? text : nil

        if let server, isLANReady {
            server.addPayload(.text(text))
            presentWindow()
            return
        }
        let addresses = ClipboardPhoneShare.localLANIPv4Addresses()
        if addresses.isEmpty && text.utf8.count <= ClipboardPhoneShare.maxOfflineQRUTF8Bytes {
            stopServerOnly()
            viewModel.addresses = []
            viewModel.selectedAddressID = ""
            viewModel.canSwitchToLAN = false
            viewModel.mode = .offlineQR
            viewModel.isQRCollapsed = PhoneShareLayoutMetrics.defaultQRCollapsed
            viewModel.refreshQR(offlinePayload: text)
            presentWindow()
            return
        }
        startLANServer(initialPayload: .text(text))
    }

    func show(imageData: Data, filename: String) {
        guard !imageData.isEmpty else {
            NSSound.beep()
            return
        }
        viewModel.title = L("手机互传")
        let sizeLabel = ByteCountFormatter.string(fromByteCount: Int64(imageData.count), countStyle: .file)
        viewModel.detail = "\(filename) · \(sizeLabel)"
        let ext = URL(fileURLWithPath: filename).pathExtension
        let mime = ClipboardPhoneShare.mimeType(forExtension: ext.isEmpty ? "png" : ext)
        let payload = PhoneSharePayload.data(imageData, filename: filename, mimeType: mime)
        enqueuePayload(payload)
        presentWindow()
    }

    func show(fileURL: URL) {
        viewModel.title = L("手机互传")
        viewModel.detail = fileURL.lastPathComponent
        enqueueURLs([fileURL])
        presentWindow()
    }

    func stopAll() {
        stopServerOnly()
        if let closing = window {
            window?.delegate = nil
            window?.contentViewController = nil
            window?.close()
            window = nil
            StandaloneWindowCoordinator.shared.unregister(closing)
        }
    }

    private var isLANReady: Bool {
        if case .lanReady = viewModel.mode, server != nil {
            return true
        }
        return false
    }

    private func enqueuePayload(_ payload: PhoneSharePayload, isTemporaryArchive: Bool = false) {
        if let server, isLANReady {
            server.addPayload(payload, isTemporaryArchive: isTemporaryArchive)
            return
        }
        if server != nil {
            pendingOutgoingPayloads.append((payload, isTemporaryArchive))
            return
        }
        startLANServer(initialPayload: payload, initialIsTempZip: isTemporaryArchive)
    }

    private func enqueueURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                EnhancementHUD.shared.show(symbol: "exclamationmark.triangle", text: L("文件不存在或已移动"), duration: 1.8)
                continue
            }
            if isDir.boolValue {
                zipAndEnqueueDirectory(url)
            } else {
                let attrs = try? fm.attributesOfItem(atPath: url.path)
                let byteCount = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                let mime = ClipboardPhoneShare.mimeType(forExtension: url.pathExtension)
                enqueuePayload(.file(url, filename: url.lastPathComponent, mimeType: mime, byteCount: byteCount))
            }
        }
        if server == nil && !viewModel.isZipping {
            startLANServer(initialPayload: .receiveOnly)
        }
    }

    private func zipAndEnqueueDirectory(_ directoryURL: URL) {
        viewModel.isZipping = true
        let folderName = directoryURL.lastPathComponent.isEmpty ? "archive" : directoryURL.lastPathComponent
        let zipName = "\(folderName).zip"
        let tempDir = FileManager.default.temporaryDirectory
        let zipURL = tempDir.appendingPathComponent("PrismKit-PhoneShare-\(UUID().uuidString)-\(zipName)")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", directoryURL.path, zipURL.path]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            let ok: Bool
            do {
                try proc.run()
                proc.waitUntilExit()
                ok = proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: zipURL.path)
            } catch {
                ok = false
            }
            let byteCount = (try? FileManager.default.attributesOfItem(atPath: zipURL.path)[.size] as? NSNumber)?.int64Value ?? 0

            DispatchQueue.main.async {
                guard let self else {
                    try? FileManager.default.removeItem(at: zipURL)
                    return
                }
                self.viewModel.isZipping = false
                if ok {
                    let payload = PhoneSharePayload.file(zipURL, filename: zipName, mimeType: "application/zip", byteCount: byteCount)
                    self.enqueuePayload(payload, isTemporaryArchive: true)
                    EnhancementHUD.shared.show(symbol: "doc.zipper", text: L("已打包并加入发送队列：%@", zipName), duration: 1.5)
                } else {
                    try? FileManager.default.removeItem(at: zipURL)
                    EnhancementHUD.shared.show(symbol: "exclamationmark.triangle", text: L("打包文件夹失败：%@", folderName), duration: 1.8)
                }
            }
        }
    }

    private func sendComposeText() {
        let trimmed = viewModel.composeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.composeText = ""
        enqueuePayload(.text(trimmed))
        viewModel.showNotice(L("已发送至手机"))
    }

    private func chooseFilesToSend() {
        let panel = NSOpenPanel()
        panel.title = L("选择要发送到手机的文件或文件夹")
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            Task { @MainActor in
                self?.enqueueURLs(panel.urls)
            }
        }
        if let window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var matched = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                matched = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] item, _ in
                    let url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let direct = item as? URL {
                        url = direct
                    } else {
                        url = nil
                    }
                    guard let url else { return }
                    Task { @MainActor in
                        self?.enqueueURLs([url])
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.png.identifier) {
                matched = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { [weak self] data, _ in
                    guard let data, !data.isEmpty else { return }
                    Task { @MainActor in
                        self?.enqueuePayload(.data(data, filename: "image-\(Int(Date().timeIntervalSince1970)).png", mimeType: "image/png"))
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                matched = true
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { [weak self] item, _ in
                    let text: String?
                    if let s = item as? String {
                        text = s
                    } else if let data = item as? Data {
                        text = String(data: data, encoding: .utf8)
                    } else {
                        text = nil
                    }
                    guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    Task { @MainActor in
                        self?.enqueuePayload(.text(text))
                    }
                }
            }
        }
        return matched
    }

    private func toggleStrictSecurity(_ enabled: Bool) {
        let keepExpanded = !viewModel.isQRCollapsed
        viewModel.strictSecurity = enabled
        UserDefaults.standard.set(enabled, forKey: PhoneShareViewModel.strictSecurityKey)
        restartServerPreservingItems(expandQR: keepExpanded)
        viewModel.showNotice(enabled ? L("已开启 6 位安全码校验") : L("已切换为仅核验码确认"))
    }

    private func setQRCollapsed(_ collapsed: Bool) {
        withAnimation(.easeInOut(duration: 0.18)) {
            viewModel.isQRCollapsed = collapsed
            if collapsed {
                viewModel.showPairingDetails = false
            }
        }
        server?.setQRCollapsed(collapsed)
    }

    private func restartServerPreservingItems(expandQR: Bool = false) {
        let addresses = ClipboardPhoneShare.localLANIPv4Addresses()
        viewModel.addresses = addresses
        viewModel.selectedAddressID = addresses.first?.id ?? ""
        if addresses.isEmpty {
            if let offline = lastOfflineText {
                stopServerOnly()
                viewModel.mode = .offlineQR
                viewModel.isQRCollapsed = !expandQR
                viewModel.refreshQR(offlinePayload: offline)
            } else {
                stopServerOnly()
                viewModel.mode = .error(L("未检测到可用的局域网 IP，请检查 Wi-Fi 或网络连接"))
                viewModel.refreshQR(offlinePayload: nil)
            }
            return
        }
        let carryPayloads: [(PhoneSharePayload, Bool)] = viewModel.outgoingEntries.reversed().compactMap { entry in
            if entry.isText, let text = entry.text {
                return (.text(text), false)
            }
            if let url = entry.fileURL, FileManager.default.fileExists(atPath: url.path) {
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                let mime = ClipboardPhoneShare.mimeType(forExtension: url.pathExtension)
                return (.file(url, filename: url.lastPathComponent, mimeType: mime, byteCount: size), false)
            }
            return nil
        }
        startLANServer(initialPayload: .receiveOnly, extraPayloads: carryPayloads, expandQR: expandQR)
    }

    private func startLANServer(
        initialPayload: PhoneSharePayload,
        initialIsTempZip: Bool = false,
        extraPayloads: [(PhoneSharePayload, Bool)] = [],
        expandQR: Bool = false
    ) {
        stopServerOnly()
        viewModel.pendingApprovals = []
        viewModel.approvedClients = []
        viewModel.pinLocked = false
        viewModel.isQRCollapsed = !expandQR
        if !expandQR {
            viewModel.showPairingDetails = false
        }

        let addresses = ClipboardPhoneShare.localLANIPv4Addresses()
        viewModel.addresses = addresses
        viewModel.selectedAddressID = addresses.first?.id ?? ""
        guard !addresses.isEmpty else {
            if let offline = lastOfflineText {
                viewModel.mode = .offlineQR
                viewModel.refreshQR(offlinePayload: offline)
            } else {
                viewModel.mode = .error(L("未检测到可用的局域网 IP，请检查 Wi-Fi 或网络连接"))
                viewModel.refreshQR(offlinePayload: nil)
            }
            presentWindow()
            return
        }

        viewModel.mode = .startingLAN
        viewModel.refreshQR(offlinePayload: nil)
        presentWindow()

        let useStrict = viewModel.strictSecurity
        let server = PhoneShareHTTPServer(
            payload: .receiveOnly,
            pin: useStrict ? PhoneShareCrypto.makePIN() : "",
            requireMacApproval: true,
            autoRotatePIN: true,
            lanIPs: addresses.map(\.ip)
        )
        server.setQRCollapsed(!expandQR)
        viewModel.accessPIN = server.activeAccessPIN
        startPINCountdown(nextRotation: Date().addingTimeInterval(PhoneShareHTTPServer.pinRotationInterval))
        server.onPINRotated = { [weak self, weak server] newPIN, nextDate in
            guard let self, let server, self.server === server else { return }
            self.viewModel.accessPIN = newPIN
            self.startPINCountdown(nextRotation: nextDate)
        }
        server.onActivity = { [weak self, weak server] in
            guard let self, let server, self.server === server else { return }
            self.scheduleAutoStop()
        }
        server.onQRScanned = { [weak self, weak server] in
            guard let self, let server, self.server === server else { return }
            if !self.viewModel.isQRCollapsed {
                self.setQRCollapsed(true)
            }
        }
        server.onApprovalRequested = { [weak self, weak server] _ in
            guard let self, let server, self.server === server else { return }
            if let window = self.window {
                Foreground.bring(window)
            }
            NSApp.requestUserAttention(.informationalRequest)
        }
        server.onClientsChanged = { [weak self, weak server] pending, approved in
            guard let self, let server, self.server === server else { return }
            let previousTotal = self.viewModel.pendingApprovals.count + self.viewModel.approvedClients.count
            self.viewModel.pendingApprovals = pending
            self.viewModel.approvedClients = approved
            if (pending.count + approved.count) > previousTotal && !self.viewModel.isQRCollapsed {
                self.setQRCollapsed(true)
            }
        }
        server.onOutgoingItemsChanged = { [weak self, weak server] items in
            guard let self, let server, self.server === server else { return }
            self.syncOutgoingItems(items)
        }
        server.onPinLocked = { [weak self, weak server] in
            guard let self, let server, self.server === server else { return }
            self.viewModel.pinLocked = true
        }
        server.onReceivedText = { [weak self] text in
            self?.handleReceivedText(text)
        }
        server.onReceivedFile = { [weak self] url, filename, byteCount, copyToClipboard in
            self?.handleReceivedFile(url: url, filename: filename, byteCount: byteCount, copyToClipboard: copyToClipboard)
        }
        self.server = server

        if case .receiveOnly = initialPayload {
            // no-op
        } else {
            server.addPayload(initialPayload, isTemporaryArchive: initialIsTempZip)
        }
        for (p, isTemp) in extraPayloads {
            server.addPayload(p, isTemporaryArchive: isTemp)
        }
        if !pendingOutgoingPayloads.isEmpty {
            for (p, isTemp) in pendingOutgoingPayloads {
                server.addPayload(p, isTemporaryArchive: isTemp)
            }
            pendingOutgoingPayloads.removeAll()
        }

        server.start { [weak self, weak server] result in
            guard let self, let server, self.server === server else { return }
            switch result {
            case .success(let port):
                self.viewModel.mode = .lanReady(
                    port: port,
                    token: server.token,
                    qrKeyFragment: server.qrKeyFragment,
                    pin: server.pin,
                    certShortFingerprint: server.certShortFingerprint,
                    certFormattedFingerprint: server.certFormattedFingerprint
                )
                self.viewModel.refreshQR(offlinePayload: nil)
                self.scheduleAutoStop()
            case .failure(let error):
                self.viewModel.mode = .error(L("局域网服务启动失败：%@", error.localizedDescription))
                self.viewModel.refreshQR(offlinePayload: nil)
                self.stopServerOnly()
            }
        }
    }

    private func syncOutgoingItems(_ items: [PhoneShareOutgoingItem]) {
        viewModel.outgoingEntries = items.map { item in
            let timestamp = outgoingTimestamps[item.id] ?? item.createdAt
            outgoingTimestamps[item.id] = timestamp
            let sizeLabel = ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file)
            let subtitle = item.kind == "text"
                ? L("发往手机 · 文字 · %@", sizeLabel)
                : L("发往手机 · %@", sizeLabel)
            return PhoneTransferEntry(
                id: "out-\(item.id)",
                direction: .outgoing,
                isText: item.kind == "text",
                isImage: item.kind == "image",
                title: item.title,
                subtitle: subtitle,
                text: item.inlineText,
                fileURL: nil,
                sizeLabel: sizeLabel,
                timestamp: timestamp
            )
        }
    }

    private func handleReceivedText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let sizeLabel = ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file)
        let entry = PhoneTransferEntry(
            id: "in-\(UUID().uuidString)",
            direction: .incoming,
            isText: true,
            isImage: false,
            title: String(line.prefix(56)),
            subtitle: L("来自手机 · 文字 · %@ · 已复制", sizeLabel),
            text: text,
            fileURL: nil,
            sizeLabel: sizeLabel,
            timestamp: Date()
        )
        viewModel.incomingEntries.insert(entry, at: 0)
        EnhancementHUD.shared.show(
            symbol: "iphone.and.arrow.forward",
            text: L("已收到手机文字并复制到剪贴板"),
            duration: 1.5
        )
    }

    private func handleReceivedFile(url: URL, filename: String, byteCount: Int64, copyToClipboard: Bool) {
        let sizeLabel = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
        let mime = ClipboardPhoneShare.mimeType(forExtension: url.pathExtension)
        let isImg = mime.hasPrefix("image/")
        var copiedNote = ""
        if copyToClipboard {
            let pb = NSPasteboard.general
            if isImg, byteCount <= 25 * 1024 * 1024, let img = NSImage(contentsOf: url) {
                pb.clearContents()
                if pb.writeObjects([img]) {
                    copiedNote = L(" · 已复制")
                }
            } else {
                pb.clearContents()
                if pb.writeObjects([url as NSURL]) {
                    copiedNote = L(" · 已复制")
                }
            }
        }
        let entry = PhoneTransferEntry(
            id: "in-\(UUID().uuidString)",
            direction: .incoming,
            isText: false,
            isImage: isImg,
            title: filename,
            subtitle: L("来自手机 · 已存至下载 · %@%@", sizeLabel, copiedNote),
            text: nil,
            fileURL: url,
            sizeLabel: sizeLabel,
            timestamp: Date()
        )
        viewModel.incomingEntries.insert(entry, at: 0)
        EnhancementHUD.shared.show(
            symbol: "arrow.down.doc.fill",
            text: L("已收到手机文件：%@", filename),
            duration: 1.5
        )
    }

    private func copyEntry(_ entry: PhoneTransferEntry) {
        let pb = NSPasteboard.general
        if let text = entry.text {
            pb.clearContents()
            pb.setString(text, forType: .string)
            viewModel.showNotice(L("已复制到剪贴板"))
        } else if let url = entry.fileURL {
            pb.clearContents()
            if entry.isImage, let img = NSImage(contentsOf: url) {
                pb.writeObjects([img])
            } else {
                pb.writeObjects([url as NSURL])
            }
            viewModel.showNotice(L("已复制 %@", entry.title))
        }
    }

    private func openEntry(_ entry: PhoneTransferEntry) {
        if let url = entry.fileURL {
            NSWorkspace.shared.open(url)
        } else if let text = entry.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: text),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" {
            NSWorkspace.shared.open(url)
        }
    }

    private func revealEntry(_ entry: PhoneTransferEntry) {
        guard let url = entry.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func removeEntry(_ entry: PhoneTransferEntry) {
        viewModel.clearThumbnailCache(for: entry.id)
        if entry.direction == .incoming {
            viewModel.incomingEntries.removeAll { $0.id == entry.id }
        } else {
            let rawID = entry.id.hasPrefix("out-") ? String(entry.id.dropFirst(4)) : entry.id
            outgoingTimestamps.removeValue(forKey: rawID)
            server?.removeOutgoingItem(rawID)
        }
        viewModel.showNotice(L("已移除该消息"))
    }

    private func clearAllEntries() {
        viewModel.incomingEntries.removeAll()
        viewModel.clearThumbnailCache()
        outgoingTimestamps.removeAll()
        server?.clearOutgoingItems()
        viewModel.showSecurityPopover = false
        viewModel.showNotice(L("已清空对话记录"))
    }

    private func openDownloadsFolder() {
        if let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            NSWorkspace.shared.open(dir)
        }
    }

    private func scheduleAutoStop() {
        autoStopTask?.cancel()
        autoStopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ClipboardPhoneShare.autoStopInterval))
            guard let self, !Task.isCancelled else { return }
            self.stopServerOnly()
            self.viewModel.mode = .expired
            self.viewModel.refreshQR(offlinePayload: nil)
        }
    }

    private func startPINCountdown(nextRotation: Date) {
        pinCountdownTask?.cancel()
        viewModel.pinSecondsRemaining = max(1, Int(ceil(nextRotation.timeIntervalSinceNow)))
        pinCountdownTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                let remaining = max(0, Int(ceil(nextRotation.timeIntervalSinceNow)))
                self.viewModel.pinSecondsRemaining = remaining
                if remaining <= 0 { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func stopServerOnly() {
        autoStopTask?.cancel()
        autoStopTask = nil
        pinCountdownTask?.cancel()
        pinCountdownTask = nil
        server?.stop()
        server = nil
        viewModel.pendingApprovals = []
        viewModel.approvedClients = []
        viewModel.pinLocked = false
        viewModel.accessPIN = ""
        viewModel.pinSecondsRemaining = Int(PhoneShareHTTPServer.pinRotationInterval)
    }

    private func copyShortURL() {
        guard let url = viewModel.shortShareURL else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(url, forType: .string)
        viewModel.showNotice(L("已复制短地址：%@", url))
    }

    private func copyURL() {
        guard let url = viewModel.currentShareURL else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(url, forType: .string)
        viewModel.copiedToast = true
        viewModel.showNotice(L("已复制局域网互传链接"))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            self.viewModel.copiedToast = false
        }
    }

    private func handleEscape() -> Bool {
        if viewModel.showSecurityPopover {
            viewModel.showSecurityPopover = false
            return true
        }
        if viewModel.showDevicesPopover {
            viewModel.showDevicesPopover = false
            return true
        }
        if !viewModel.isQRCollapsed && viewModel.isQRCollapsibleMode {
            setQRCollapsed(true)
            return true
        }
        return false
    }

    private func presentWindow() {
        var center = false
        if window == nil {
            let view = PhoneShareWindowView(
                model: viewModel,
                onAddressChanged: { [weak self] in
                    self?.viewModel.refreshQR(offlinePayload: nil)
                },
                onToggleStrictSecurity: { [weak self] enabled in self?.toggleStrictSecurity(enabled) },
                onToggleQRCollapsed: { [weak self] collapsed in self?.setQRCollapsed(collapsed) },
                onCopyURL: { [weak self] in self?.copyURL() },
                onCopyShortURL: { [weak self] in self?.copyShortURL() },
                onApproveClient: { [weak self] id in self?.server?.approveSession(id) },
                onRejectClient: { [weak self] id in self?.server?.rejectSession(id) },
                onRevokeClient: { [weak self] id in
                    self?.server?.revokeSession(id)
                    self?.viewModel.showDevicesPopover = false
                },
                onChooseFiles: { [weak self] in self?.chooseFilesToSend() },
                onSendText: { [weak self] in self?.sendComposeText() },
                onDropProviders: { [weak self] providers in self?.handleDrop(providers: providers) ?? false },
                onCopyEntry: { [weak self] entry in self?.copyEntry(entry) },
                onOpenEntry: { [weak self] entry in self?.openEntry(entry) },
                onRevealEntry: { [weak self] entry in self?.revealEntry(entry) },
                onRemoveEntry: { [weak self] entry in self?.removeEntry(entry) },
                onClearAll: { [weak self] in self?.clearAllEntries() },
                onOpenDownloads: { [weak self] in self?.openDownloadsFolder() },
                onRetry: { [weak self] in self?.restartServerPreservingItems(expandQR: false) }
            )
            let host = NSHostingController(rootView: view)
            host.sizingOptions = []
            let created = PhoneShareWindow(contentViewController: host)
            created.onEscape = { [weak self] in
                MainActor.assumeIsolated {
                    self?.handleEscape() ?? false
                }
            }
            created.identifier = Self.windowID
            created.setFrameAutosaveName(PhoneShareLayoutMetrics.frameAutosaveName)
            created.title = L("手机互传")
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.backgroundColor = NSColor(PrismColors.surfaceBase)
            created.minSize = PhoneShareLayoutMetrics.minSize
            center = !created.setFrameUsingName(PhoneShareLayoutMetrics.frameAutosaveName)
            if center {
                created.setContentSize(PhoneShareLayoutMetrics.defaultSize)
            }
            created.delegate = self
            window = created
        }

        guard let window else { return }
        window.title = viewModel.title
        StandaloneWindowCoordinator.shared.register(window)
        WindowPlacement.place(window, on: WindowPlacement.pointerScreen(at: NSEvent.mouseLocation), centered: center)
        Foreground.bring(window)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        stopServerOnly()
        pendingOutgoingPayloads.removeAll()
        viewModel.outgoingEntries.removeAll()
        viewModel.clearThumbnailCache()
        viewModel.showSecurityPopover = false
        viewModel.showDevicesPopover = false
        viewModel.showPairingDetails = false
        outgoingTimestamps.removeAll()
        window?.delegate = nil
        window?.contentViewController = nil
        window = nil
        StandaloneWindowCoordinator.shared.unregister(closing)
        MemoryReclaimer.scheduleRelief()
    }
}

private struct PhoneShareWindowView: View {
    @ObservedObject var model: PhoneShareViewModel
    let onAddressChanged: () -> Void
    let onToggleStrictSecurity: (Bool) -> Void
    let onToggleQRCollapsed: (Bool) -> Void
    let onCopyURL: () -> Void
    let onCopyShortURL: () -> Void
    let onApproveClient: (String) -> Void
    let onRejectClient: (String) -> Void
    let onRevokeClient: (String) -> Void
    let onChooseFiles: () -> Void
    let onSendText: () -> Void
    let onDropProviders: ([NSItemProvider]) -> Bool
    let onCopyEntry: (PhoneTransferEntry) -> Void
    let onOpenEntry: (PhoneTransferEntry) -> Void
    let onRevealEntry: (PhoneTransferEntry) -> Void
    let onRemoveEntry: (PhoneTransferEntry) -> Void
    let onClearAll: () -> Void
    let onOpenDownloads: () -> Void
    let onRetry: () -> Void

    @Namespace private var filterNamespace

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topBar

                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)

                bannersArea

                chatArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PrismColors.surfaceBase)

                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)

                composerBar
            }
            .background(PrismColors.surfaceBase)

            if !model.isQRCollapsed && model.isQRCollapsibleMode {
                pairingModalOverlay
                    .transition(.opacity)
            }

            if let notice = model.actionNotice {
                VStack {
                    Spacer()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(PrismColors.statusSafeText)
                            .frame(width: 6, height: 6)
                        Text(notice)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule(style: .continuous).fill(PrismColors.surfaceRaised))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                            .allowsHitTesting(false)
                    )
                    .shadow(color: Color.black.opacity(0.10), radius: 10, y: 4)
                    .padding(.bottom, 96)
                }
                .allowsHitTesting(false)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.isQRCollapsed)
        .animation(.easeOut(duration: 0.16), value: model.actionNotice)
        .overlay {
            if model.isDropTargeted {
                RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                    .strokeBorder(PrismColors.actionPrimary, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .padding(10)
                    .background(PrismColors.actionPrimary.opacity(0.06))
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .png, .plainText], isTargeted: $model.isDropTargeted) { providers in
            onDropProviders(providers)
        }
    }

    // MARK: - Top Session Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            // 避让透明标题栏红绿灯区域
            Color.clear.frame(width: 66, height: 1)

            HStack(spacing: 8) {
                Text(L("跨端互传"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(1)

                statusPill
                    .popover(isPresented: $model.showDevicesPopover, arrowEdge: .bottom) {
                        connectedDevicesPopover
                    }
            }

            Spacer(minLength: 8)

            filterSegmented

            Button {
                model.showSecurityPopover = false
                model.showDevicesPopover = false
                if model.isQRCollapsibleMode {
                    onToggleQRCollapsed(!model.isQRCollapsed)
                } else {
                    onRetry()
                }
            } label: {
                Label(
                    model.isQRCollapsed ? L("连接设备") : L("收起连接"),
                    systemImage: "qrcode"
                )
            }
            .buttonStyle(.prism(model.isQRCollapsed ? .primary : .secondary, size: .small))

            Button(action: onOpenDownloads) {
                Image(systemName: "folder")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("打开下载目录"))
            .accessibilityLabel(L("打开下载目录"))

            Button {
                model.showDevicesPopover = false
                model.showSecurityPopover.toggle()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("连接与安全设置"))
            .accessibilityLabel(L("连接与安全设置"))
            .popover(isPresented: $model.showSecurityPopover, arrowEdge: .bottom) {
                securityPopover
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .background(PrismColors.surfaceCard)
    }

    @ViewBuilder
    private var statusPill: some View {
        if !model.approvedClients.isEmpty {
            let label = model.approvedClients.count == 1
                ? model.approvedClients[0].deviceName
                : L("%ld 台设备已连", model.approvedClients.count)
            Button {
                model.showSecurityPopover = false
                model.showDevicesPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(PrismColors.statusSafeText)
                        .frame(width: 6, height: 6)
                    Text(label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PrismColors.statusSafeText)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule(style: .continuous).fill(PrismColors.statusSafeFill))
            }
            .buttonStyle(.plain)
            .help(L("查看已连接设备"))
        } else if !model.pendingApprovals.isEmpty {
            HStack(spacing: 5) {
                Circle()
                    .fill(PrismColors.statusCheckText)
                    .frame(width: 6, height: 6)
                Text(L("待确认"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(PrismColors.statusCheckText)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule(style: .continuous).fill(PrismColors.statusCheckFill))
        } else if case .expired = model.mode {
            Text(L("已超时"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PrismColors.statusDangerText)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule(style: .continuous).fill(PrismColors.statusDangerFill))
        } else if case .error = model.mode {
            Text(L("服务异常"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PrismColors.statusDangerText)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule(style: .continuous).fill(PrismColors.statusDangerFill))
        } else {
            HStack(spacing: 5) {
                Circle()
                    .fill(PrismColors.textTertiary)
                    .frame(width: 6, height: 6)
                Text(L("二维码已收起"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(PrismColors.textSecondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule(style: .continuous).fill(PrismColors.fillSecondary))
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        }
    }

    private var filterSegmented: some View {
        HStack(spacing: 2) {
            ForEach(PhoneTransferFilter.allCases) { option in
                let selected = model.filter == option
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        model.filter = option
                    }
                } label: {
                    Text(option.title)
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? PrismColors.textPrimary : PrismColors.textSecondary)
                        .padding(.horizontal, 8)
                        .frame(height: 21)
                        .background(
                            Group {
                                if selected {
                                    Capsule(style: .continuous)
                                        .fill(PrismColors.surfaceRaised)
                                        .overlay(
                                            Capsule(style: .continuous)
                                                .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                        )
                                        .matchedGeometryEffect(id: "phoneFilterPill", in: filterNamespace)
                                }
                            }
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule(style: .continuous).fill(PrismColors.fillSecondary))
        .overlay(Capsule(style: .continuous).strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
    }

    private var connectedDevicesPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("已连接设备"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(PrismColors.textPrimary)

            if model.approvedClients.isEmpty {
                Text(L("暂无已连接设备"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(PrismColors.textSecondary)
            } else {
                ForEach(model.approvedClients) { client in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(PrismColors.statusSafeText)
                            .frame(width: 6, height: 6)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(client.deviceName)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(PrismColors.textPrimary)
                                .lineLimit(1)
                            Text(client.peerIP)
                                .font(PrismTypography.monospaced(10.5, weight: .regular))
                                .foregroundStyle(PrismColors.textTertiary)
                        }
                        Spacer(minLength: 8)
                        Button(L("断开")) { onRevokeClient(client.id) }
                            .buttonStyle(.prism(.secondary, size: .small))
                    }
                    .padding(8)
                    .background(PrismColors.fillSecondary, in: RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous))
                }
            }
        }
        .padding(14)
        .frame(width: 248)
    }

    private var securityPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("连接与安全"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(PrismColors.textPrimary)

            Toggle(
                L("扫码时也需输入 6 位安全码"),
                isOn: Binding(
                    get: { model.strictSecurity },
                    set: { onToggleStrictSecurity($0) }
                )
            )
            .toggleStyle(.checkbox)
            .font(.system(size: 11.5))
            .foregroundStyle(PrismColors.textPrimary)

            if model.addresses.count > 1 {
                HStack {
                    Text(L("网卡接口"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer()
                    Picker("", selection: $model.selectedAddressID) {
                        ForEach(model.addresses) { addr in
                            Text("\(addr.interface) (\(addr.ip))").tag(addr.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .onChange(of: model.selectedAddressID) {
                        onAddressChanged()
                    }
                }
            }

            if case .lanReady(_, _, _, _, _, let certFormattedFingerprint) = model.mode {
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                VStack(alignment: .leading, spacing: 4) {
                    if let shortURL = model.shortShareURL {
                        HStack {
                            Text(L("浏览器地址"))
                                .font(.system(size: 11))
                                .foregroundStyle(PrismColors.textSecondary)
                            Spacer()
                            Text(shortURL)
                                .font(PrismTypography.monospaced(10.5, weight: .regular))
                                .foregroundStyle(PrismColors.textPrimary)
                                .lineLimit(1)
                                .textSelection(.enabled)
                        }
                    }
                    if !certFormattedFingerprint.isEmpty {
                        HStack {
                            Text(L("TLS 证书指纹"))
                                .font(.system(size: 11))
                                .foregroundStyle(PrismColors.textSecondary)
                            Spacer()
                            Text(certFormattedFingerprint)
                                .font(PrismTypography.monospaced(10.5, weight: .regular))
                                .foregroundStyle(PrismColors.textPrimary)
                                .textSelection(.enabled)
                        }
                    }
                }

                HStack(spacing: 6) {
                    Button(model.copiedToast ? L("已复制链接") : L("复制链接"), action: onCopyURL)
                        .buttonStyle(.prism(.secondary, size: .small, width: .fill))
                    if !model.combinedEntries.isEmpty {
                        Button(L("清空"), action: onClearAll)
                            .buttonStyle(.prism(.quiet, size: .small))
                    }
                }
            } else if !model.combinedEntries.isEmpty {
                Button(L("清空"), action: onClearAll)
                    .buttonStyle(.prism(.quiet, size: .small))
            }
        }
        .padding(14)
        .frame(width: 280)
    }

    // MARK: - Conditional Banners

    @ViewBuilder
    private var bannersArea: some View {
        VStack(spacing: 8) {
            ForEach(model.pendingApprovals) { req in
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(PrismColors.statusCheckText)
                        .frame(width: 28, height: 28)
                        .background(PrismColors.surfaceCard, in: RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("%@ 请求连接 · %@", req.deviceName, req.peerIP))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(L("请核对核验码："))
                                .font(.system(size: 11))
                                .foregroundStyle(PrismColors.textSecondary)
                            Text(PhoneShareCrypto.formatPairingCode(req.pairingCode))
                                .font(PrismTypography.monospaced(12.5, weight: .bold))
                                .foregroundStyle(PrismColors.textPrimary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(PrismColors.surfaceCard, in: RoundedRectangle(cornerRadius: PrismRadius.xs, style: .continuous))
                                .textSelection(.enabled)
                        }
                    }

                    Spacer(minLength: 8)

                    Button(L("拒绝")) { onRejectClient(req.id) }
                        .buttonStyle(.prism(.secondary, size: .small))
                    Button(L("允许连接")) { onApproveClient(req.id) }
                        .buttonStyle(.prism(.primary, size: .small))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(PrismColors.statusCheckFill, in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                        .strokeBorder(PrismColors.statusCheckText.opacity(0.28), lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
            }

            if model.pinLocked {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.statusDangerText)
                    Text(L("安全码输错过多，已锁定"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PrismColors.statusDangerText)
                    Spacer()
                    Button(L("重新生成"), action: onRetry)
                        .buttonStyle(.prism(.primary, size: .small))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(PrismColors.statusDangerFill, in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
            }

            if case .expired = model.mode {
                HStack(spacing: 8) {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.system(size: 13))
                        .foregroundStyle(PrismColors.statusDangerText)
                    Text(L("长时间未操作，局域网配对通道已停用"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PrismColors.statusDangerText)
                    Spacer()
                    Button(L("重新开启"), action: onRetry)
                        .buttonStyle(.prism(.primary, size: .small))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(PrismColors.statusDangerFill, in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
            } else if case .error(let msg) = model.mode {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 13))
                        .foregroundStyle(PrismColors.statusDangerText)
                    Text(msg)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PrismColors.statusDangerText)
                        .lineLimit(2)
                    Spacer()
                    Button(L("重试"), action: onRetry)
                        .buttonStyle(.prism(.primary, size: .small))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(PrismColors.statusDangerFill, in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, hasAnyBanner ? 10 : 0)
    }

    private var hasAnyBanner: Bool {
        if !model.pendingApprovals.isEmpty || model.pinLocked { return true }
        switch model.mode {
        case .expired, .error: return true
        default: return false
        }
    }

    // MARK: - Chat Conversation Flow

    @ViewBuilder
    private var chatArea: some View {
        let entries = model.chronologicalEntries
        if entries.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(PrismColors.textTertiary)
                    .frame(width: 52, height: 52)
                    .background(PrismColors.fillSecondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                Text(L("支持手机扫码，或电脑浏览器输入地址互传"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)

                Text(L("直接拖入文件/文件夹，或在下方输入、粘贴文字发送。连接面板默认收起以防屏幕信息泄露。"))
                    .font(.system(size: 12))
                    .foregroundStyle(PrismColors.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)

                if model.isQRCollapsibleMode && model.approvedClients.isEmpty {
                    Button {
                        onToggleQRCollapsed(false)
                    } label: {
                        Label(L("连接设备（手机 / 电脑）"), systemImage: "qrcode")
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            let prev = index > 0 ? entries[index - 1] : nil
                            if prev == nil || entry.timestamp.timeIntervalSince(prev!.timestamp) >= 300 {
                                Text(model.formattedTime(entry.timestamp))
                                    .font(.system(size: 10.5))
                                    .monospacedDigit()
                                    .foregroundStyle(PrismColors.textTertiary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 2)
                                    .background(Capsule(style: .continuous).fill(PrismColors.fillSecondary))
                                    .padding(.top, index == 0 ? 2 : 6)
                            }
                            chatBubbleRow(entry)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("chatBottomAnchor")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                .onAppear {
                    proxy.scrollTo("chatBottomAnchor", anchor: .bottom)
                }
                .onChange(of: entries.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo("chatBottomAnchor", anchor: .bottom)
                    }
                }
            }
        }
    }

    private func chatBubbleRow(_ entry: PhoneTransferEntry) -> some View {
        let isIncoming = entry.direction == .incoming
        return HoverReader { hovering in
            HStack(alignment: .bottom, spacing: 8) {
                if !isIncoming {
                    Spacer(minLength: 40)
                    bubbleHoverActions(entry, visible: hovering)
                } else {
                    Image(systemName: "iphone")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(PrismColors.surfaceCard))
                        .overlay(Circle().strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
                        .padding(.bottom, 2)
                }

                VStack(alignment: isIncoming ? .leading : .trailing, spacing: 4) {
                    Text(isIncoming
                        ? L("对端 · %@", model.formattedTime(entry.timestamp))
                        : L("已发送 · %@", model.formattedTime(entry.timestamp)))
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(PrismColors.textTertiary)

                    bubbleContent(entry, isIncoming: isIncoming)
                }
                .frame(maxWidth: 420, alignment: isIncoming ? .leading : .trailing)

                if isIncoming {
                    bubbleHoverActions(entry, visible: hovering)
                    Spacer(minLength: 40)
                }
            }
        }
    }

    private func bubbleHoverActions(_ entry: PhoneTransferEntry, visible: Bool) -> some View {
        HStack(spacing: 2) {
            if entry.text != nil {
                Button { onCopyEntry(entry) } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.prism(.quiet, size: .small, width: .square))
                .help(L("复制"))
            }
            Button { onRemoveEntry(entry) } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("移除"))
        }
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private func bubbleContent(_ entry: PhoneTransferEntry, isIncoming: Bool) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 14,
            bottomLeadingRadius: isIncoming ? 4 : 14,
            bottomTrailingRadius: isIncoming ? 14 : 4,
            topTrailingRadius: 14,
            style: .continuous
        )

        if entry.isText {
            Text(entry.text ?? entry.title)
                .font(.system(size: 13))
                .lineSpacing(3)
                .foregroundStyle(isIncoming ? PrismColors.textPrimary : PrismColors.onActionPrimary)
                .textSelection(.enabled)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(shape.fill(isIncoming ? PrismColors.surfaceCard : PrismColors.actionPrimary))
                .overlay(
                    shape.strokeBorder(
                        isIncoming ? PrismColors.borderSubtle : Color.clear,
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
                )
        } else if entry.isImage, let thumb = model.thumbnail(for: entry) {
            VStack(alignment: .leading, spacing: 8) {
                Image(nsImage: thumb)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 240, maxHeight: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(entry.sizeLabel)
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    Spacer(minLength: 4)
                    if isIncoming && entry.fileURL != nil {
                        Button(L("打开")) { onOpenEntry(entry) }
                            .buttonStyle(.prism(.soft, size: .small))
                        Button { onRevealEntry(entry) } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.prism(.quiet, size: .small, width: .square))
                        .help(L("在访达中显示"))
                    }
                }
            }
            .padding(8)
            .background(shape.fill(PrismColors.surfaceCard))
            .overlay(
                shape.strokeBorder(isIncoming ? PrismColors.borderSubtle : PrismColors.borderStrong, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: entry.isImage ? "photo" : "doc.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(isIncoming ? PrismColors.statusSafeText : PrismColors.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isIncoming ? PrismColors.statusSafeFill : PrismColors.fillSecondary)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(entry.sizeLabel)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                }

                if isIncoming && entry.fileURL != nil {
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    HStack(spacing: 6) {
                        Button(L("打开")) { onOpenEntry(entry) }
                            .buttonStyle(.prism(.soft, size: .small))
                        Button(L("访达")) { onRevealEntry(entry) }
                            .buttonStyle(.prism(.soft, size: .small))
                        Button(L("复制")) { onCopyEntry(entry) }
                            .buttonStyle(.prism(.quiet, size: .small))
                    }
                }
            }
            .padding(11)
            .frame(minWidth: 230, maxWidth: 300, alignment: .leading)
            .background(shape.fill(PrismColors.surfaceCard))
            .overlay(
                shape.strokeBorder(isIncoming ? PrismColors.borderSubtle : PrismColors.borderStrong, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        }
    }

    // MARK: - Structured Two-Row Chat Composer (No Clipboard Button)

    private var composerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(
                L("输入或粘贴文字、链接，回车发送…"),
                text: $model.composeText,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .lineLimit(1...4)
            .onSubmit { onSendText() }

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)

            HStack(spacing: 8) {
                Button(action: onChooseFiles) {
                    Label(L("添加文件"), systemImage: "plus")
                }
                .buttonStyle(.prism(.secondary, size: .small))

                if model.isZipping {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small)
                        Text(L("正在打包文件夹…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                } else {
                    Text(L("支持拖入文件 · 回车发送"))
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button(action: onSendText) {
                    Label(L("发送"), systemImage: "arrow.up")
                }
                .buttonStyle(.prism(.primary, size: .small))
                .disabled(model.composeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 9)
        .background(
            RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                .fill(PrismColors.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                .strokeBorder(PrismColors.borderSubtle, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(PrismColors.surfaceBase)
    }

    // MARK: - Dual-Channel Pairing Modal (QR + Short URL + 30s Rotating PIN)

    private var pairingModalOverlay: some View {
        ZStack {
            PrismColors.scrim
                .ignoresSafeArea()
                .onTapGesture {
                    onToggleQRCollapsed(true)
                }

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label(L("连接手机或电脑"), systemImage: "laptopcomputer.and.iphone")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    Spacer()
                    Button {
                        onToggleQRCollapsed(true)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.prism(.quiet, size: .small, width: .square))
                    .accessibilityLabel(L("收起连接"))
                }

                if case .offlineQR = model.mode {
                    VStack(spacing: 10) {
                        if let qr = model.qrImage {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 176, height: 176)
                                .padding(10)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                )
                        }
                        Text(L("离线文字二维码（无局域网）"))
                            .font(.system(size: 12))
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                } else {
                    // Section 1: Mobile / Tablet QR
                    HStack(spacing: 14) {
                        if let qr = model.qrImage {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 96, height: 96)
                                .padding(6)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                )
                        } else {
                            ProgressView()
                                .frame(width: 108, height: 108)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("手机 / 平板扫码"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(PrismColors.textPrimary)
                            Text(L("使用相机扫码即可直连，无需手动输入网址。扫码成功后自动收起。"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(PrismColors.surfaceBase, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )

                    // Divider
                    HStack(spacing: 8) {
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                        Text(L("或 电脑浏览器访问（无摄像头适用）"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(PrismColors.textTertiary)
                            .fixedSize()
                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    }

                    // Section 2: Short URL + 30s Rotating 6-Digit PIN
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("浏览器输入局域网地址"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(PrismColors.textTertiary)
                                Text(model.shortShareURL ?? "—")
                                    .font(PrismTypography.monospaced(13.5, weight: .semibold))
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .lineLimit(1)
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 4)
                            Button(action: onCopyShortURL) {
                                Label(L("复制地址"), systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }

                        Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L("6 位动态安全码（30 秒自动轮换）"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(PrismColors.textTertiary)
                                Text(formattedPIN(model.accessPIN))
                                    .font(PrismTypography.monospaced(21, weight: .bold))
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .textSelection(.enabled)
                            }

                            Spacer()

                            let urgent = model.pinSecondsRemaining <= 5
                            let progress = max(0, min(1, CGFloat(model.pinSecondsRemaining) / CGFloat(PhoneShareHTTPServer.pinRotationInterval)))
                            HStack(spacing: 6) {
                                ZStack {
                                    Circle()
                                        .stroke(PrismColors.borderStrong.opacity(0.6), lineWidth: 2.2)
                                    Circle()
                                        .trim(from: 0, to: progress)
                                        .stroke(
                                            urgent ? PrismColors.statusCheckText : PrismColors.actionPrimary,
                                            style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                                        )
                                        .rotationEffect(.degrees(-90))
                                        .animation(.linear(duration: 0.45), value: model.pinSecondsRemaining)
                                }
                                .frame(width: 22, height: 22)

                                Text("\(model.pinSecondsRemaining)s")
                                    .font(PrismTypography.monospaced(11.5, weight: .semibold))
                                    .foregroundStyle(urgent ? PrismColors.statusCheckText : PrismColors.textSecondary)
                                    .frame(width: 28, alignment: .trailing)
                            }
                        }

                        Text(L("已连接的设备不受安全码轮换影响；仅新设备接入时需要当前安全码。"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(PrismColors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .background(PrismColors.surfaceBase, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )

                    HStack(spacing: 8) {
                        Button(model.copiedToast ? L("已复制链接") : L("复制免输完整链接"), action: onCopyURL)
                            .buttonStyle(.prism(.secondary, size: .small, width: .fill))
                        Button(L("收起")) {
                            onToggleQRCollapsed(true)
                        }
                        .buttonStyle(.prism(.primary, size: .small))
                    }

                    // Collapsible Details
                    if case .lanReady(_, _, _, _, _, let certFormattedFingerprint) = model.mode {
                        VStack(alignment: .leading, spacing: 8) {
                            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    model.showPairingDetails.toggle()
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 10))
                                    Text(L("TLS 加密 · 指纹 %@", certFormattedFingerprint))
                                        .font(PrismTypography.monospaced(10.5, weight: .regular))
                                    Spacer()
                                    Text(model.showPairingDetails ? L("收起") : L("网卡与说明"))
                                        .font(.system(size: 11))
                                }
                                .foregroundStyle(PrismColors.textTertiary)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if model.showPairingDetails {
                                VStack(alignment: .leading, spacing: 6) {
                                    if model.addresses.count > 1 {
                                        HStack {
                                            Text(L("网卡接口"))
                                                .font(.system(size: 11))
                                                .foregroundStyle(PrismColors.textSecondary)
                                            Spacer()
                                            Picker("", selection: $model.selectedAddressID) {
                                                ForEach(model.addresses) { addr in
                                                    Text("\(addr.interface) (\(addr.ip))").tag(addr.id)
                                                }
                                            }
                                            .labelsHidden()
                                            .pickerStyle(.menu)
                                            .controlSize(.small)
                                            .onChange(of: model.selectedAddressID) {
                                                onAddressChanged()
                                            }
                                        }
                                    }
                                    Text(L("首次在手机或电脑浏览器打开如提示证书风险，点击「高级 → 继续访问」即可建立 TLS 双向认证通道。"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(PrismColors.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(10)
                                .background(PrismColors.fillSecondary, in: RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous))
                            }
                        }
                    }
                }
            }
            .padding(18)
            .frame(width: 392)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(PrismColors.surfaceRaised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .shadow(color: Color.black.opacity(0.24), radius: 28, y: 12)
        }
    }

    private func formattedPIN(_ pin: String) -> String {
        guard pin.count == 6 else { return pin.isEmpty ? "--- ---" : pin }
        return "\(pin.prefix(3)) \(pin.suffix(3))"
    }
}
