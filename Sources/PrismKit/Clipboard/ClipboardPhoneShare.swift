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

/// 扫码传手机：短文本直接生成离线二维码；其他内容与双向传输按需启动端到端加密（ChaCha20-Poly1305 + URL `#k` 密钥 + 6 位安全码 + 本机确认）的局域网服务。
enum ClipboardPhoneShare {
    static let maxOfflineQRUTF8Bytes = 1200
    static let maxUploadTextBytes = 2 * 1024 * 1024
    static let maxUploadFileBytes: Int64 = 1024 * 1024 * 1024
    static let autoStopInterval: TimeInterval = 300

    struct ParsedHTTPHeader: Equatable {
        let method: String
        let path: String
        let headers: [String: String]

        var contentLength: Int64? {
            guard let raw = headers["content-length"] else { return nil }
            return Int64(raw.trimmingCharacters(in: .whitespaces))
        }

        var expectContinue: Bool {
            headers["expect"]?.lowercased().contains("100-continue") == true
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

        var map: [String: String] = [:]
        for rawLine in lines.dropFirst() {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            map[key] = val
        }
        return ParsedHTTPHeader(method: method, path: path, headers: map)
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

// MARK: - 局域网端到端加密 HTTP 服务

struct PhoneShareApprovalRequest: Identifiable, Equatable, Sendable {
    let id: String
    let peerIP: String
    let deviceName: String
}

struct PhoneShareApprovedClient: Identifiable, Equatable, Sendable {
    let id: String
    let peerIP: String
    let deviceName: String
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
        var status: Status
    }

    private struct PendingEncryptedUpload {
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

    private let payload: PhoneSharePayload
    let token: String
    let qrKey: Data
    let pin: String
    let requireMacApproval: Bool
    private let sessionKey: SymmetricKey
    private let downloadsDirectory: URL
    private let queue = DispatchQueue(label: "io.github.prismkit.phoneshare.http")
    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    private var pendingChallenges: [String: (peerIP: String, createdAt: Date)] = [:]
    private var failedPinAttempts = 0
    private var sessions: [String: ClientSession] = [:]
    private var sessionOrder: [String] = []
    private var activeUploads: [String: PendingEncryptedUpload] = [:]
    private var stopped = false

    var qrKeyFragment: String { PhoneShareCrypto.base64URLEncode(qrKey) }

    var onReceivedText: ((String) -> Void)?
    var onReceivedFile: ((URL, String, Int64, Bool) -> Void)?
    var onActivity: (() -> Void)?
    var onApprovalRequested: ((PhoneShareApprovalRequest) -> Void)?
    var onClientsChanged: (([PhoneShareApprovalRequest], [PhoneShareApprovedClient]) -> Void)?
    var onPinLocked: (() -> Void)?

    init(
        payload: PhoneSharePayload,
        token: String = ClipboardPhoneShare.makeRandomToken(),
        qrKey: Data = PhoneShareCrypto.makeQRKey(),
        pin: String = PhoneShareCrypto.makePIN(),
        requireMacApproval: Bool = true,
        downloadsDirectory: URL? = nil
    ) {
        self.payload = payload
        self.token = token
        self.qrKey = qrKey
        self.pin = PhoneShareCrypto.normalizePIN(pin)
        self.requireMacApproval = requireMacApproval
        self.sessionKey = PhoneShareCrypto.deriveSessionKey(qrKey: qrKey, pin: self.pin, token: token)
        self.downloadsDirectory = downloadsDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    func start(onReady: @escaping (Result<UInt16, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            do {
                let params = NWParameters.tcp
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
            self.notifyClientsChanged()
        }
    }

    func revokeSession(_ sessionID: String) {
        queue.async { [weak self] in
            guard let self, !self.stopped, var session = self.sessions[sessionID] else { return }
            session.status = .rejected
            self.sessions[sessionID] = session
            self.cleanupUploads(for: sessionID)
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
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for upload in activeUploads.values {
            try? upload.handle.close()
            try? FileManager.default.removeItem(at: upload.tempURL)
        }
        activeUploads.removeAll()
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
                self.sendSimpleError(400, reason: "Bad Request", on: connection)
                return
            }
            self.readRequest(from: connection, buffer: accumulated)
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

        if method == "GET" || method == "HEAD" {
            let isHead = method == "HEAD"
            if path == basePath || path == "\(basePath)/" {
                notifyActivity()
                let html = Data(renderHTMLPage().utf8)
                sendBytes(
                    html,
                    contentType: "text/html; charset=utf-8",
                    contentDisposition: nil,
                    headOnly: isHead,
                    on: connection
                )
                return
            }
            if path == "\(basePath)/auth-status" {
                guard let session = matchingSession(headers: parsed.headers, peerIP: peerIP) else {
                    sendSimpleError(403, reason: "Forbidden", on: connection)
                    return
                }
                notifyActivity()
                switch session.status {
                case .pending:
                    sendJSON(["status": "pending"], on: connection)
                case .approved:
                    sendJSON(["status": "approved"], on: connection)
                case .rejected:
                    sendJSON(["status": "rejected"], statusCode: 403, reason: "Forbidden", on: connection)
                }
                return
            }
            if path == "\(basePath)/meta" {
                guard let session = approvedSession(headers: parsed.headers, peerIP: peerIP) else {
                    sendSimpleError(403, reason: "Forbidden", on: connection)
                    return
                }
                notifyActivity()
                serveEncryptedMeta(sessionID: session.id, headOnly: isHead, on: connection)
                return
            }
            let chunkPrefix = "\(basePath)/chunk/"
            if path.hasPrefix(chunkPrefix) {
                guard let session = approvedSession(headers: parsed.headers, peerIP: peerIP) else {
                    sendSimpleError(403, reason: "Forbidden", on: connection)
                    return
                }
                let idxText = String(path.dropFirst(chunkPrefix.count))
                guard !idxText.isEmpty, let chunkIndex = Int(idxText), chunkIndex >= 0 else {
                    sendSimpleError(400, reason: "Bad Request", on: connection)
                    return
                }
                notifyActivity()
                serveEncryptedChunk(index: chunkIndex, sessionID: session.id, headOnly: isHead, on: connection)
                return
            }
            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        }

        if method == "POST" {
            if path == "\(basePath)/challenge" {
                handleChallenge(peerIP: peerIP, on: connection)
                return
            }
            guard let contentLength = parsed.contentLength, contentLength >= 0 else {
                sendSimpleError(411, reason: "Length Required", on: connection)
                return
            }
            if path == "\(basePath)/auth" {
                guard contentLength <= 4096 else {
                    sendSimpleError(413, reason: "Payload Too Large", on: connection)
                    return
                }
                receiveFixedBody(
                    expectedLength: Int(contentLength),
                    initialBuffer: leftover,
                    expectContinue: parsed.expectContinue,
                    on: connection
                ) { [weak self] body in
                    self?.handleAuth(body: body, headers: parsed.headers, peerIP: peerIP, on: connection)
                }
                return
            }

            guard let session = approvedSession(headers: parsed.headers, peerIP: peerIP) else {
                sendSimpleError(403, reason: "Forbidden", on: connection)
                return
            }

            if path == "\(basePath)/upload-text" {
                let maxEnvelope = Int64(ClipboardPhoneShare.maxUploadTextBytes + 28)
                guard contentLength >= 28, contentLength <= maxEnvelope else {
                    sendSimpleError(413, reason: "Payload Too Large", on: connection)
                    return
                }
                receiveFixedBody(
                    expectedLength: Int(contentLength),
                    initialBuffer: leftover,
                    expectContinue: parsed.expectContinue,
                    on: connection
                ) { [weak self] body in
                    self?.handleEncryptedTextUpload(body, sessionID: session.id, on: connection)
                }
                return
            }

            if path == "\(basePath)/upload-file/init" {
                guard contentLength >= 28, contentLength <= 16_384 else {
                    sendSimpleError(413, reason: "Payload Too Large", on: connection)
                    return
                }
                receiveFixedBody(
                    expectedLength: Int(contentLength),
                    initialBuffer: leftover,
                    expectContinue: parsed.expectContinue,
                    on: connection
                ) { [weak self] body in
                    self?.handleEncryptedFileInit(body, sessionID: session.id, on: connection)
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
                let maxEnvelope = Int64(PhoneShareCrypto.chunkSize + 28)
                guard contentLength >= 28, contentLength <= maxEnvelope else {
                    sendSimpleError(413, reason: "Payload Too Large", on: connection)
                    return
                }
                receiveFixedBody(
                    expectedLength: Int(contentLength),
                    initialBuffer: leftover,
                    expectContinue: parsed.expectContinue,
                    on: connection
                ) { [weak self] body in
                    self?.handleEncryptedFileChunk(
                        body,
                        sessionID: session.id,
                        uploadID: uploadID,
                        chunkIndex: chunkIndex,
                        isFinal: isFinal,
                        on: connection
                    )
                }
                return
            }

            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        }

        sendSimpleError(405, reason: "Method Not Allowed", on: connection)
    }

    private func matchingSession(headers: [String: String], peerIP: String) -> ClientSession? {
        guard let sessionID = headers["x-session"],
              let session = sessions[sessionID],
              session.peerIP == peerIP else {
            return nil
        }
        return session
    }

    private func approvedSession(headers: [String: String], peerIP: String) -> ClientSession? {
        guard let session = matchingSession(headers: headers, peerIP: peerIP),
              session.status == .approved else {
            return nil
        }
        return session
    }

    private func handleChallenge(peerIP: String, on connection: NWConnection) {
        if failedPinAttempts >= PhoneShareCrypto.maxFailedPinAttempts {
            sendJSON(["error": "locked", "remaining": 0], statusCode: 429, reason: "Too Many Requests", on: connection)
            return
        }
        let now = Date()
        pendingChallenges = pendingChallenges.filter { now.timeIntervalSince($0.value.createdAt) <= 60 }
        if pendingChallenges.count >= 32, let oldest = pendingChallenges.min(by: { $0.value.createdAt < $1.value.createdAt })?.key {
            pendingChallenges.removeValue(forKey: oldest)
        }
        let challenge = PhoneShareCrypto.makeChallenge()
        pendingChallenges[challenge] = (peerIP: peerIP, createdAt: now)
        notifyActivity()
        sendJSON(["challenge": challenge], on: connection)
    }

    private func handleAuth(body: Data, headers: [String: String], peerIP: String, on connection: NWConnection) {
        if failedPinAttempts >= PhoneShareCrypto.maxFailedPinAttempts {
            sendJSON(["error": "locked", "remaining": 0], statusCode: 429, reason: "Too Many Requests", on: connection)
            return
        }
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let challenge = obj["challenge"] as? String,
              let proof = obj["proof"] as? String,
              let challengeEntry = pendingChallenges.removeValue(forKey: challenge),
              challengeEntry.peerIP == peerIP,
              Date().timeIntervalSince(challengeEntry.createdAt) <= 60 else {
            sendJSON(["error": "invalid_challenge"], statusCode: 403, reason: "Forbidden", on: connection)
            return
        }

        let expected = PhoneShareCrypto.authProof(sessionKey: sessionKey, challenge: challenge, token: token)
        guard PhoneShareCrypto.constantTimeEquals(proof.lowercased(), expected) else {
            failedPinAttempts += 1
            let remaining = max(0, PhoneShareCrypto.maxFailedPinAttempts - failedPinAttempts)
            if remaining == 0 {
                let lockCB = onPinLocked
                DispatchQueue.main.async { lockCB?() }
                sendJSON(["error": "locked", "remaining": 0], statusCode: 429, reason: "Too Many Requests", on: connection)
            } else {
                sendJSON(["error": "invalid_pin", "remaining": remaining], statusCode: 403, reason: "Forbidden", on: connection)
            }
            return
        }

        failedPinAttempts = 0
        notifyActivity()
        let sessionID = PhoneShareCrypto.makeSessionID()
        let deviceName = Self.extractDeviceName(
            explicit: obj["device"] as? String,
            userAgent: headers["user-agent"]
        )
        let status: ClientSession.Status = requireMacApproval ? .pending : .approved
        sessions[sessionID] = ClientSession(
            id: sessionID,
            peerIP: peerIP,
            deviceName: deviceName,
            status: status
        )
        sessionOrder.append(sessionID)
        notifyClientsChanged()

        if requireMacApproval {
            let req = PhoneShareApprovalRequest(id: sessionID, peerIP: peerIP, deviceName: deviceName)
            let cb = onApprovalRequested
            DispatchQueue.main.async { cb?(req) }
            sendJSON(["status": "pending", "sessionId": sessionID], statusCode: 202, reason: "Accepted", on: connection)
        } else {
            sendJSON(["status": "approved", "sessionId": sessionID], on: connection)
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
        return L("移动浏览器")
    }

    private func notifyClientsChanged() {
        var pending: [PhoneShareApprovalRequest] = []
        var approved: [PhoneShareApprovedClient] = []
        for id in sessionOrder {
            guard let session = sessions[id] else { continue }
            switch session.status {
            case .pending:
                pending.append(PhoneShareApprovalRequest(id: session.id, peerIP: session.peerIP, deviceName: session.deviceName))
            case .approved:
                approved.append(PhoneShareApprovedClient(id: session.id, peerIP: session.peerIP, deviceName: session.deviceName))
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
        onComplete: @escaping (Data) -> Void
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
        onComplete: @escaping (Data) -> Void
    ) {
        var buffer = current
        if buffer.count > expectedLength {
            buffer = Data(buffer.prefix(expectedLength))
        }
        if buffer.count >= expectedLength {
            onComplete(buffer)
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: min(65_536, expectedLength - buffer.count)) { [weak self] data, _, isComplete, error in
            guard let self, !self.stopped else {
                connection.cancel()
                return
            }
            if error != nil {
                self.finish(connection)
                return
            }
            if let data, !data.isEmpty {
                let remaining = expectedLength - buffer.count
                buffer.append(contentsOf: data.prefix(remaining))
            }
            if buffer.count >= expectedLength {
                onComplete(buffer)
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

    // MARK: - 加密下行与上行处理

    private func serveEncryptedMeta(sessionID: String, headOnly: Bool, on connection: NWConnection) {
        let totalBytes = payload.byteCount
        let chunkSize = PhoneShareCrypto.chunkSize
        let chunkCount = payload.kindString == "receiveOnly"
            ? 0
            : max(1, Int((totalBytes + Int64(chunkSize) - 1) / Int64(chunkSize)))
        let meta: [String: Any] = [
            "kind": payload.kindString,
            "filename": payload.resolvedFilename,
            "mimeType": payload.resolvedMimeType,
            "byteCount": totalBytes,
            "chunkSize": chunkSize,
            "chunkCount": chunkCount,
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: meta),
              let sealed = try? PhoneShareCrypto.seal(
                jsonData,
                key: sessionKey,
                aad: PhoneShareCrypto.aadMeta(token: token, sessionID: sessionID)
              ) else {
            sendSimpleError(500, reason: "Encrypt Failed", on: connection)
            return
        }
        sendBytes(sealed, contentType: "application/octet-stream", contentDisposition: nil, headOnly: headOnly, on: connection)
    }

    private func serveEncryptedChunk(index: Int, sessionID: String, headOnly: Bool, on connection: NWConnection) {
        let chunkSize = PhoneShareCrypto.chunkSize
        let totalBytes = payload.byteCount
        guard payload.kindString != "receiveOnly" else {
            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        }
        let chunkCount = max(1, Int((totalBytes + Int64(chunkSize) - 1) / Int64(chunkSize)))
        guard index < chunkCount else {
            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        }
        let startOffset = Int64(index) * Int64(chunkSize)
        let readCount = Int(min(Int64(chunkSize), max(0, totalBytes - startOffset)))

        let plainChunk: Data
        switch payload {
        case .receiveOnly:
            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        case .text(let string):
            let full = Data(string.utf8)
            plainChunk = Data(full[Int(startOffset)..<Int(startOffset) + readCount])
        case .data(let data, _, _):
            plainChunk = Data(data[Int(startOffset)..<Int(startOffset) + readCount])
        case .file(let url, _, _, _):
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                sendSimpleError(404, reason: "Not Found", on: connection)
                return
            }
            defer { try? handle.close() }
            do {
                try handle.seek(toOffset: UInt64(startOffset))
                plainChunk = (readCount > 0 ? try handle.read(upToCount: readCount) : Data()) ?? Data()
            } catch {
                sendSimpleError(500, reason: "Read Failed", on: connection)
                return
            }
        }

        let isFinal = (index == chunkCount - 1)
        guard let sealed = try? PhoneShareCrypto.seal(
            plainChunk,
            key: sessionKey,
            aad: PhoneShareCrypto.aadDownloadChunk(token: token, sessionID: sessionID, index: index, isFinal: isFinal)
        ) else {
            sendSimpleError(500, reason: "Encrypt Failed", on: connection)
            return
        }
        sendBytes(sealed, contentType: "application/octet-stream", contentDisposition: nil, headOnly: headOnly, on: connection)
    }

    private func handleEncryptedTextUpload(_ envelope: Data, sessionID: String, on connection: NWConnection) {
        guard let plain = try? PhoneShareCrypto.open(
            envelope,
            key: sessionKey,
            aad: PhoneShareCrypto.aadUploadText(token: token, sessionID: sessionID)
        ) else {
            sendSimpleError(403, reason: "Decrypt Failed", on: connection)
            return
        }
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
        sendJSON(["ok": true], on: connection)
    }

    private func handleEncryptedFileInit(_ envelope: Data, sessionID: String, on connection: NWConnection) {
        guard let plain = try? PhoneShareCrypto.open(
            envelope,
            key: sessionKey,
            aad: PhoneShareCrypto.aadUploadInit(token: token, sessionID: sessionID)
        ) else {
            sendSimpleError(403, reason: "Decrypt Failed", on: connection)
            return
        }
        guard let obj = try? JSONSerialization.jsonObject(with: plain) as? [String: Any],
              let rawName = obj["filename"] as? String else {
            sendSimpleError(400, reason: "Invalid Metadata", on: connection)
            return
        }
        let expectedSize: Int64
        if let num = obj["size"] as? NSNumber {
            expectedSize = num.int64Value
        } else {
            sendSimpleError(400, reason: "Invalid Metadata", on: connection)
            return
        }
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
        activeUploads[uploadID] = PendingEncryptedUpload(
            uploadID: uploadID,
            sessionID: sessionID,
            filename: sanitized,
            expectedSize: expectedSize,
            copyToClipboard: copyToClipboard,
            tempURL: tempURL,
            handle: handle
        )
        notifyActivity()
        sendJSON(["uploadId": uploadID], on: connection)
    }

    private func handleEncryptedFileChunk(
        _ envelope: Data,
        sessionID: String,
        uploadID: String,
        chunkIndex: Int,
        isFinal: Bool,
        on connection: NWConnection
    ) {
        guard var upload = activeUploads[uploadID], upload.sessionID == sessionID else {
            sendSimpleError(404, reason: "Unknown Upload", on: connection)
            return
        }
        guard upload.nextChunkIndex == chunkIndex else {
            abortUpload(uploadID)
            sendSimpleError(409, reason: "Unexpected Chunk Index", on: connection)
            return
        }
        let aad = PhoneShareCrypto.aadUploadChunk(
            token: token,
            sessionID: sessionID,
            uploadID: uploadID,
            index: chunkIndex,
            isFinal: isFinal
        )
        guard let plain = try? PhoneShareCrypto.open(envelope, key: sessionKey, aad: aad) else {
            abortUpload(uploadID)
            sendSimpleError(403, reason: "Decrypt Failed", on: connection)
            return
        }
        let nextReceived = upload.receivedBytes + Int64(plain.count)
        guard nextReceived <= upload.expectedSize else {
            abortUpload(uploadID)
            sendSimpleError(413, reason: "Size Exceeded", on: connection)
            return
        }
        do {
            if !plain.isEmpty {
                try upload.handle.write(contentsOf: plain)
            }
        } catch {
            abortUpload(uploadID)
            sendSimpleError(500, reason: "Write Failed", on: connection)
            return
        }

        if isFinal {
            guard nextReceived == upload.expectedSize else {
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
                let totalBytes = nextReceived
                let copyFlag = upload.copyToClipboard
                DispatchQueue.main.async {
                    callback?(destURL, finalName, totalBytes, copyFlag)
                }
                sendJSON(["ok": true, "filename": finalName], on: connection)
            } catch {
                try? FileManager.default.removeItem(at: upload.tempURL)
                sendSimpleError(500, reason: "Save Failed", on: connection)
            }
        } else {
            upload.nextChunkIndex += 1
            upload.receivedBytes = nextReceived
            activeUploads[uploadID] = upload
            notifyActivity()
            sendJSON(["ok": true], on: connection)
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
        on connection: NWConnection
    ) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{\"ok\":true}".utf8)
        let header = "HTTP/1.1 \(statusCode) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(data)
        connection.send(content: packet, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.finish(connection)
        })
    }

    private func sendSimpleError(_ code: Int, reason: String, on connection: NWConnection) {
        let body = Data("\(code) \(reason)\n".utf8)
        let header = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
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
        headOnly: Bool,
        on connection: NWConnection
    ) {
        var header = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n"
        if let contentDisposition {
            header += "Content-Disposition: \(contentDisposition)\r\n"
        }
        header += "\r\n"
        var packet = Data(header.utf8)
        if !headOnly {
            packet.append(data)
        }
        connection.send(content: packet, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.finish(connection)
        })
    }

    private func finish(_ connection: NWConnection) {
        activeConnections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    // MARK: - 手机端零泄漏端到端加密网页

    private func renderHTMLPage() -> String {
        let titleText = escapeHTML(L("手机互传"))
        let subtitleText = escapeHTML(L("来自 PrismKit 局域网端到端加密快传"))
        let missingKeyText = escapeHTML(L("缺少端到端密钥，请重新用手机扫描 Mac 屏幕上的完整二维码。"))
        let pinHeadingText = escapeHTML(L("输入 6 位安全码解锁"))
        let pinHintText = escapeHTML(L("所有文本与文件将在浏览器本地完成 ChaCha20-Poly1305 加解密，不经明文网络传输。"))
        let pinPlaceholderText = escapeHTML(L("6 位数字安全码"))
        let verifyBtnText = escapeHTML(L("验证并连接"))
        let verifyingText = escapeHTML(L("正在校验安全码…"))
        let pendingText = escapeHTML(L("安全码已通过，请在 Mac 上点击「允许连接」…"))
        let rejectedText = escapeHTML(L("Mac 已拒绝或断开此次连接"))
        let lockedText = escapeHTML(L("安全码错误次数过多，本次链接已锁定，请在 Mac 上重新生成。"))
        let invalidPinPrefix = escapeHTML(L("安全码错误，还可尝试"))
        let remainingUnit = escapeHTML(L("次"))
        let enterPinPrompt = escapeHTML(L("请输入 6 位数字安全码"))
        let e2eeBadgeText = escapeHTML(L("端到端加密已连接 · ChaCha20-Poly1305"))
        let loadingDataText = escapeHTML(L("正在解密来自 Mac 的内容…"))
        let fromMacHeading = escapeHTML(L("来自 Mac"))
        let sendToMacHeading = escapeHTML(L("发送到 Mac"))
        let copyText = escapeHTML(L("复制全部文字"))
        let copiedText = escapeHTML(L("已复制到手机剪贴板"))
        let copyFailedText = escapeHTML(L("请长按上方文字手动全选复制"))
        let downloadText = escapeHTML(L("下载文件"))
        let downloadTxtText = escapeHTML(L("下载 TXT"))
        let saveImageText = escapeHTML(L("保存图片"))
        let textPlaceholder = escapeHTML(L("输入或粘贴要发送到 Mac 剪贴板的文字…"))
        let sendTextBtn = escapeHTML(L("加密发送到 Mac 剪贴板"))
        let pickFilesBtn = escapeHTML(L("选择照片或文件加密发送到 Mac"))
        let sendingText = escapeHTML(L("正在加密发送…"))
        let sentTextDone = escapeHTML(L("已加密发送到 Mac 剪贴板"))
        let sentFileDone = escapeHTML(L("已加密保存到 Mac 下载目录"))
        let sendFailedText = escapeHTML(L("发送失败，请重试"))
        let emptyInputText = escapeHTML(L("请先输入文字"))
        let sessionLostText = escapeHTML(L("连接已失效或被 Mac 断开，请重新验证"))
        let downloadingText = escapeHTML(L("正在解密下载…"))

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8"/>
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover"/>
        <title>\(titleText)</title>
        <style>
          :root { color-scheme: light dark; }
          * { box-sizing: border-box; }
          body {
            margin: 0; padding: 18px 14px 36px;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            background: #f5f6f8; color: #111827;
          }
          @media (prefers-color-scheme: dark) {
            body { background: #111317; color: #f3f4f6; }
            .card { background: #1c1f26 !important; border-color: rgba(255,255,255,0.08) !important; }
            .text-box, .input-box, .pin-input { background: #14171d !important; border-color: rgba(255,255,255,0.14) !important; color: #e5e7eb !important; }
            .btn.secondary { background: #272b35 !important; color: #e5e7eb !important; }
            .progress-wrap { background: #272b35 !important; }
          }
          .wrap { max-width: 680px; margin: 0 auto; display: flex; flex-direction: column; gap: 14px; }
          .header { padding: 0 4px; }
          .card {
            background: #fff; border: 1px solid rgba(0,0,0,0.07); border-radius: 16px;
            padding: 16px; box-shadow: 0 6px 24px rgba(0,0,0,0.06);
          }
          h1 { margin: 0 0 4px; font-size: 20px; font-weight: 700; }
          .sub { font-size: 13px; color: #6b7280; }
          .badge {
            display: inline-flex; align-items: center; gap: 6px;
            padding: 5px 10px; border-radius: 99px;
            background: rgba(16, 185, 129, 0.12); color: #059669;
            font-size: 12px; font-weight: 600;
          }
          .section-title { font-size: 14px; font-weight: 650; margin-bottom: 10px; color: #2563eb; }
          .file-name { font-size: 16px; font-weight: 600; word-break: break-all; margin-bottom: 4px; }
          .meta { font-size: 12.5px; color: #6b7280; margin-bottom: 10px; }
          .pin-input {
            width: 100%; margin: 12px 0; padding: 12px 14px; border-radius: 12px;
            border: 1px solid rgba(0,0,0,0.14); background: #f8fafc;
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 24px; font-weight: 700; letter-spacing: 8px; text-align: center;
          }
          .text-box {
            margin: 0 0 14px; padding: 12px; border-radius: 10px;
            background: #f8fafc; border: 1px solid rgba(0,0,0,0.08);
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 13.5px; line-height: 1.5; white-space: pre-wrap; word-break: break-word;
            max-height: 44vh; overflow: auto; user-select: all; -webkit-user-select: all;
          }
          .input-box {
            width: 100%; margin: 0 0 10px; padding: 11px 12px; border-radius: 10px;
            background: #f8fafc; border: 1px solid rgba(0,0,0,0.1);
            font-size: 15px; line-height: 1.45; resize: vertical; font-family: inherit;
          }
          .image-wrap { text-align: center; margin-bottom: 14px; }
          .image-wrap img { max-width: 100%; max-height: 50vh; border-radius: 10px; object-fit: contain; }
          .actions { display: flex; flex-wrap: wrap; gap: 10px; }
          .btn {
            flex: 1 1 140px; display: inline-flex; align-items: center; justify-content: center;
            height: 44px; padding: 0 16px; border-radius: 10px; border: none;
            font-size: 15px; font-weight: 600; text-decoration: none; cursor: pointer;
          }
          .file-label { width: 100%; }
          .btn.primary { background: #2563eb; color: #fff; }
          .btn.secondary { background: #e5e7eb; color: #111827; }
          .btn:disabled { opacity: 0.5; cursor: not-allowed; }
          .progress-wrap { margin-top: 10px; width: 100%; height: 6px; border-radius: 99px; background: #e5e7eb; overflow: hidden; }
          .progress-bar { width: 0%; height: 100%; background: #2563eb; transition: width 0.12s ease; }
          .status { margin-top: 10px; font-size: 13px; color: #6b7280; min-height: 18px; line-height: 1.4; }
          .hidden { display: none !important; }
        </style>
        </head>
        <body>
          <div class="wrap">
            <div class="header">
              <h1>\(titleText)</h1>
              <div class="sub">\(subtitleText)</div>
            </div>

            <div id="step-error" class="card hidden">
              <div class="section-title" style="color:#ef4444;">\(titleText)</div>
              <div id="fatal-error-text" class="status" style="color:#ef4444;">\(missingKeyText)</div>
            </div>

            <div id="step-pin" class="card hidden">
              <div class="badge">&#128274; E2EE</div>
              <h2 style="font-size:17px;margin:12px 0 4px;">\(pinHeadingText)</h2>
              <div class="sub">\(pinHintText)</div>
              <input id="pin-input" class="pin-input" type="tel" inputmode="numeric" maxlength="6" autocomplete="one-time-code" placeholder="\(pinPlaceholderText)" onkeydown="if(event.key==='Enter'){submitPin();}"/>
              <button id="pin-submit" class="btn primary" style="width:100%;" onclick="submitPin()">\(verifyBtnText)</button>
              <div id="pin-status" class="status"></div>
            </div>

            <div id="step-pending" class="card hidden">
              <div class="badge">&#128274; E2EE</div>
              <div id="pending-text" class="status" style="font-size:15px;color:inherit;margin-top:12px;">\(pendingText)</div>
            </div>

            <div id="step-main" class="hidden" style="display:flex;flex-direction:column;gap:14px;">
              <div><span class="badge">&#128274; \(e2eeBadgeText)</span></div>

              <div id="mac-card" class="card hidden">
                <div class="section-title">\(fromMacHeading)</div>
                <div id="mac-body">\(loadingDataText)</div>
              </div>

              <div class="card">
                <div class="section-title">\(sendToMacHeading)</div>
                <textarea id="send-text" class="input-box" rows="3" placeholder="\(textPlaceholder)"></textarea>
                <div class="actions" style="margin-bottom: 12px;">
                  <button class="btn primary" onclick="sendText()">\(sendTextBtn)</button>
                </div>
                <label class="btn secondary file-label">
                  <span>\(pickFilesBtn)</span>
                  <input id="file-input" type="file" multiple style="display:none" onchange="sendFiles(this.files)"/>
                </label>
                <div id="progress-wrap" class="progress-wrap hidden">
                  <div id="progress-bar" class="progress-bar"></div>
                </div>
                <div id="upload-status" class="status"></div>
              </div>
            </div>
          </div>

          <script>
          \(PhoneShareCrypto.inlineJS)

          var TOKEN = '\(token)';
          var CHUNK_SIZE = \(PhoneShareCrypto.chunkSize);
          var QR_KEY = null;
          var SESSION_KEY = null;
          var SESSION_ID = null;
          var pollTimer = null;

          function showEl(id, visible) {
            var el = document.getElementById(id);
            if (!el) return;
            if (visible) el.classList.remove('hidden');
            else el.classList.add('hidden');
          }

          function initKey() {
            var hash = window.location.hash || '';
            var match = hash.match(/(?:^|[#&])k=([A-Za-z0-9_-]+)/);
            if (match) {
              try {
                var decoded = psBase64UrlDecode(match[1]);
                if (decoded.length === 32) QR_KEY = decoded;
              } catch (e) { QR_KEY = null; }
            }
            if (!QR_KEY) {
              showEl('step-error', true);
            } else {
              showEl('step-pin', true);
              var inp = document.getElementById('pin-input');
              if (inp) setTimeout(function() { inp.focus(); }, 60);
            }
          }

          function guessDeviceName() {
            var ua = navigator.userAgent || '';
            if (/iPhone/i.test(ua)) return 'iPhone';
            if (/iPad/i.test(ua)) return 'iPad';
            if (/Android/i.test(ua)) return 'Android';
            return 'Mobile Browser';
          }

          async function submitPin() {
            var inp = document.getElementById('pin-input');
            var btn = document.getElementById('pin-submit');
            var status = document.getElementById('pin-status');
            var digits = String((inp && inp.value) || '').replace(/\\D+/g, '');
            if (digits.length !== 6) {
              status.style.color = '#f59e0b';
              status.textContent = '\(escapeJS(enterPinPrompt))';
              return;
            }
            btn.disabled = true;
            status.style.color = '#6b7280';
            status.textContent = '\(escapeJS(verifyingText))';
            try {
              SESSION_KEY = psDeriveKey(QR_KEY, digits, TOKEN);
              var chResp = await fetch('/' + TOKEN + '/challenge', { method: 'POST' });
              if (chResp.status === 429) {
                status.style.color = '#ef4444';
                status.textContent = '\(escapeJS(lockedText))';
                return;
              }
              if (!chResp.ok) throw new Error('challenge_' + chResp.status);
              var chJson = await chResp.json();
              var proof = psAuthProof(SESSION_KEY, chJson.challenge, TOKEN);
              var authResp = await fetch('/' + TOKEN + '/auth', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ challenge: chJson.challenge, proof: proof, device: guessDeviceName() })
              });
              var authJson = await authResp.json().catch(function() { return {}; });
              if (authResp.status === 429) {
                status.style.color = '#ef4444';
                status.textContent = '\(escapeJS(lockedText))';
                return;
              }
              if (authResp.status === 403) {
                SESSION_KEY = null;
                btn.disabled = false;
                status.style.color = '#ef4444';
                if (typeof authJson.remaining === 'number') {
                  status.textContent = '\(escapeJS(invalidPinPrefix)) ' + authJson.remaining + ' \(escapeJS(remainingUnit))';
                } else {
                  status.textContent = '\(escapeJS(sendFailedText))';
                }
                if (inp) { inp.value = ''; inp.focus(); }
                return;
              }
              if (!authResp.ok) throw new Error('auth_' + authResp.status);
              SESSION_ID = authJson.sessionId;
              showEl('step-pin', false);
              if (authJson.status === 'approved') {
                await enterMain();
              } else {
                showEl('step-pending', true);
                pollApproval();
              }
            } catch (e) {
              btn.disabled = false;
              status.style.color = '#ef4444';
              status.textContent = '\(escapeJS(sendFailedText))';
            }
          }

          async function pollApproval() {
            if (!SESSION_ID) return;
            try {
              var resp = await fetch('/' + TOKEN + '/auth-status', {
                headers: { 'X-Session': SESSION_ID }
              });
              if (resp.status === 403) {
                showEl('step-pending', false);
                showEl('step-error', true);
                document.getElementById('fatal-error-text').textContent = '\(escapeJS(rejectedText))';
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
            await loadMacPayload();
          }

          async function downloadDecryptedBlob(meta, onProgress) {
            var count = Math.max(1, meta.chunkCount || 1);
            var parts = [];
            for (var i = 0; i < count; i++) {
              var resp = await fetch('/' + TOKEN + '/chunk/' + i, {
                headers: { 'X-Session': SESSION_ID }
              });
              if (resp.status === 403) throw new Error('session_lost');
              if (!resp.ok) throw new Error('chunk_' + resp.status);
              var buf = await resp.arrayBuffer();
              var isFinal = (i === count - 1) ? 1 : 0;
              var aad = psUtf8Encode('ps1|dl|' + TOKEN + '|' + SESSION_ID + '|' + i + '|' + isFinal);
              var plain = psAeadOpen(SESSION_KEY, new Uint8Array(buf), aad);
              parts.push(plain);
              if (onProgress) onProgress((i + 1) / count);
            }
            return new Blob(parts, { type: meta.mimeType || 'application/octet-stream' });
          }

          function escText(s) {
            var div = document.createElement('div');
            div.textContent = s == null ? '' : String(s);
            return div.innerHTML;
          }

          function formatBytes(n) {
            if (n < 1024) return n + ' B';
            if (n < 1024 * 1024) return (n / 1024).toFixed(1) + ' KB';
            return (n / (1024 * 1024)).toFixed(1) + ' MB';
          }

          async function loadMacPayload() {
            var card = document.getElementById('mac-card');
            var body = document.getElementById('mac-body');
            try {
              var resp = await fetch('/' + TOKEN + '/meta', { headers: { 'X-Session': SESSION_ID } });
              if (resp.status === 403) throw new Error('session_lost');
              if (!resp.ok) throw new Error('meta_' + resp.status);
              var buf = await resp.arrayBuffer();
              var plainMeta = psAeadOpen(SESSION_KEY, new Uint8Array(buf), psUtf8Encode('ps1|meta|' + TOKEN + '|' + SESSION_ID));
              var meta = JSON.parse(psUtf8Decode(plainMeta));
              if (meta.kind === 'receiveOnly') {
                card.classList.add('hidden');
                return;
              }
              card.classList.remove('hidden');
              if (meta.kind === 'text') {
                var blob = await downloadDecryptedBlob(meta);
                var text = psUtf8Decode(new Uint8Array(await blob.arrayBuffer()));
                var txtUrl = URL.createObjectURL(new Blob([psUtf8Encode(text)], { type: 'text/plain;charset=utf-8' }));
                body.innerHTML =
                  '<div class="meta">' + escText(formatBytes(meta.byteCount)) + '</div>' +
                  '<pre id="text-content" class="text-box">' + escText(text) + '</pre>' +
                  '<div class="actions">' +
                  '<button class="btn primary" onclick="copyText()">\(escapeJS(copyText))</button>' +
                  '<a class="btn secondary" href="' + txtUrl + '" download="' + escText(meta.filename || 'clipboard.txt') + '">\(escapeJS(downloadTxtText))</a>' +
                  '</div><div id="copy-status" class="status"></div>';
              } else if (meta.kind === 'image') {
                var imgBlob = await downloadDecryptedBlob(meta);
                var imgUrl = URL.createObjectURL(imgBlob);
                body.innerHTML =
                  '<div class="file-name">' + escText(meta.filename) + '</div>' +
                  '<div class="meta">' + escText(formatBytes(meta.byteCount)) + '</div>' +
                  '<div class="image-wrap"><img src="' + imgUrl + '" alt=""/></div>' +
                  '<div class="actions"><a class="btn primary" href="' + imgUrl + '" download="' + escText(meta.filename || 'image.png') + '">\(escapeJS(saveImageText))</a></div>';
              } else {
                body.innerHTML =
                  '<div class="file-name">' + escText(meta.filename) + '</div>' +
                  '<div class="meta">' + escText(formatBytes(meta.byteCount)) + '</div>' +
                  '<div class="actions"><button id="dl-btn" class="btn primary">\(escapeJS(downloadText))</button></div>' +
                  '<div id="dl-status" class="status"></div>';
                document.getElementById('dl-btn').onclick = async function() {
                  var b = this;
                  var st = document.getElementById('dl-status');
                  b.disabled = true;
                  st.textContent = '\(escapeJS(downloadingText))';
                  try {
                    var fileBlob = await downloadDecryptedBlob(meta, function(pct) {
                      st.textContent = '\(escapeJS(downloadingText)) ' + Math.round(pct * 100) + '%';
                    });
                    var dlUrl = URL.createObjectURL(fileBlob);
                    var a = document.createElement('a');
                    a.href = dlUrl;
                    a.download = meta.filename || 'download.bin';
                    document.body.appendChild(a);
                    a.click();
                    document.body.removeChild(a);
                    st.textContent = '';
                  } catch (e) {
                    st.style.color = '#ef4444';
                    st.textContent = e.message === 'session_lost' ? '\(escapeJS(sessionLostText))' : '\(escapeJS(sendFailedText))';
                  }
                  b.disabled = false;
                };
              }
            } catch (e) {
              card.classList.remove('hidden');
              body.innerHTML = '<div class="status" style="color:#ef4444;">' +
                (e.message === 'session_lost' ? '\(escapeJS(sessionLostText))' : '\(escapeJS(sendFailedText))') + '</div>';
            }
          }

          function copyText() {
            var el = document.getElementById('text-content');
            if (!el) return;
            var text = el.innerText || el.textContent || '';
            var status = document.getElementById('copy-status');
            if (navigator.clipboard && window.isSecureContext) {
              navigator.clipboard.writeText(text).then(function() {
                status.style.color = '#10b981';
                status.textContent = '\(escapeJS(copiedText))';
              }).catch(function() { fallbackCopy(text, status); });
            } else {
              fallbackCopy(text, status);
            }
          }

          function fallbackCopy(text, status) {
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
              status.style.color = ok ? '#10b981' : '#f59e0b';
              status.textContent = ok ? '\(escapeJS(copiedText))' : '\(escapeJS(copyFailedText))';
            } catch (e) {
              status.style.color = '#f59e0b';
              status.textContent = '\(escapeJS(copyFailedText))';
            }
            document.body.removeChild(ta);
          }

          async function sendText() {
            var box = document.getElementById('send-text');
            var status = document.getElementById('upload-status');
            var text = (box.value || '').trim();
            if (!text) {
              status.style.color = '#f59e0b';
              status.textContent = '\(escapeJS(emptyInputText))';
              return;
            }
            status.style.color = '#6b7280';
            status.textContent = '\(escapeJS(sendingText))';
            try {
              var aad = psUtf8Encode('ps1|up-text|' + TOKEN + '|' + SESSION_ID);
              var sealed = psAeadSeal(SESSION_KEY, psRandomNonce12(), psUtf8Encode(text), aad);
              var resp = await fetch('/' + TOKEN + '/upload-text', {
                method: 'POST',
                headers: { 'X-Session': SESSION_ID, 'Content-Type': 'application/octet-stream' },
                body: sealed
              });
              if (resp.status === 403) throw new Error('session_lost');
              if (!resp.ok) throw new Error('HTTP ' + resp.status);
              status.style.color = '#10b981';
              status.textContent = '\(escapeJS(sentTextDone))';
              box.value = '';
            } catch (e) {
              status.style.color = '#ef4444';
              status.textContent = e.message === 'session_lost' ? '\(escapeJS(sessionLostText))' : '\(escapeJS(sendFailedText))';
            }
          }

          async function sendFiles(fileList) {
            var files = Array.prototype.slice.call(fileList || []);
            if (!files.length) return;
            var status = document.getElementById('upload-status');
            var wrap = document.getElementById('progress-wrap');
            var bar = document.getElementById('progress-bar');
            var input = document.getElementById('file-input');
            wrap.classList.remove('hidden');
            bar.style.width = '0%';
            var okCount = 0;
            for (var i = 0; i < files.length; i++) {
              var f = files[i];
              status.style.color = '#6b7280';
              status.textContent = '\(escapeJS(sendingText)) (' + (i + 1) + '/' + files.length + ') ' + f.name;
              try {
                await uploadEncryptedFile(f, function(pct) {
                  bar.style.width = Math.round(((i + pct) / files.length) * 100) + '%';
                });
                okCount++;
              } catch (e) {
                status.style.color = '#ef4444';
                status.textContent = (e.message === 'session_lost' ? '\(escapeJS(sessionLostText))' : '\(escapeJS(sendFailedText)): ' + f.name);
                input.value = '';
                return;
              }
            }
            bar.style.width = '100%';
            status.style.color = '#10b981';
            status.textContent = '\(escapeJS(sentFileDone)) (' + okCount + ')';
            input.value = '';
          }

          async function uploadEncryptedFile(file, onProgress) {
            var metaObj = { filename: file.name || 'upload.bin', size: file.size || 0, copyClipboard: true };
            var metaSealed = psAeadSeal(
              SESSION_KEY,
              psRandomNonce12(),
              psUtf8Encode(JSON.stringify(metaObj)),
              psUtf8Encode('ps1|up-init|' + TOKEN + '|' + SESSION_ID)
            );
            var initResp = await fetch('/' + TOKEN + '/upload-file/init', {
              method: 'POST',
              headers: { 'X-Session': SESSION_ID, 'Content-Type': 'application/octet-stream' },
              body: metaSealed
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
              var buf = await file.slice(start, end).arrayBuffer();
              var isFinal = (idx === chunkCount - 1);
              var aad = psUtf8Encode('ps1|up-chunk|' + TOKEN + '|' + SESSION_ID + '|' + uploadId + '|' + idx + '|' + (isFinal ? 1 : 0));
              var sealed = psAeadSeal(SESSION_KEY, psRandomNonce12(), new Uint8Array(buf), aad);
              var chunkResp = await fetch('/' + TOKEN + '/upload-file/chunk', {
                method: 'POST',
                headers: {
                  'X-Session': SESSION_ID,
                  'X-Upload-Id': uploadId,
                  'X-Chunk-Index': String(idx),
                  'X-Chunk-Final': isFinal ? '1' : '0',
                  'Content-Type': 'application/octet-stream'
                },
                body: sealed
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

// MARK: - 弹窗控制与界面

private struct PhoneReceivedItem: Identifiable, Equatable {
    let id = UUID()
    let isText: Bool
    let title: String
    let subtitle: String
    let text: String?
    let fileURL: URL?
}

@MainActor
private final class PhoneShareViewModel: ObservableObject {
    enum Mode: Equatable {
        case offlineQR
        case startingLAN
        case lanReady(port: UInt16, token: String, qrKeyFragment: String, pin: String)
        case expired
        case error(String)
    }

    @Published var title = ""
    @Published var detail = ""
    @Published var mode: Mode = .offlineQR
    @Published var addresses: [ClipboardPhoneShare.LocalAddress] = []
    @Published var selectedAddressID: String = ""
    @Published var qrImage: NSImage?
    @Published var canSwitchToLAN = false
    @Published var isReceiveOnly = false
    @Published var copiedToast = false
    @Published var receivedItems: [PhoneReceivedItem] = []
    @Published var pendingApprovals: [PhoneShareApprovalRequest] = []
    @Published var approvedClients: [PhoneShareApprovedClient] = []
    @Published var pinLocked = false

    var currentShareURL: String? {
        guard case .lanReady(let port, let token, let qrKeyFragment, _) = mode,
              let addr = addresses.first(where: { $0.id == selectedAddressID }) ?? addresses.first else {
            return nil
        }
        return "http://\(addr.ip):\(port)/\(token)#k=\(qrKeyFragment)"
    }

    var displayURL: String? {
        guard case .lanReady(let port, let token, _, _) = mode,
              let addr = addresses.first(where: { $0.id == selectedAddressID }) ?? addresses.first else {
            return nil
        }
        return "http://\(addr.ip):\(port)/\(token)"
    }

    func refreshQR(offlinePayload: String?) {
        switch mode {
        case .offlineQR:
            if let offlinePayload {
                qrImage = ClipboardPhoneShare.generateQRCode(for: offlinePayload, size: 220)
            }
        case .lanReady:
            if let url = currentShareURL {
                qrImage = ClipboardPhoneShare.generateQRCode(for: url, size: 220)
            }
        case .startingLAN, .expired, .error:
            qrImage = nil
        }
    }
}

@MainActor
private final class PhoneShareWindowController: NSObject, NSWindowDelegate {
    private let viewModel = PhoneShareViewModel()
    private var panel: PhoneSharePanel?
    private var server: PhoneShareHTTPServer?
    private var autoStopTask: Task<Void, Never>?
    private var lastSource: SourceKind?

    private enum SourceKind {
        case receiveOnly
        case text(String)
        case imageData(Data, String)
        case fileURL(URL)
    }

    func showReceiveFromPhone() {
        stopServerOnly()
        lastSource = .receiveOnly
        viewModel.isReceiveOnly = true
        viewModel.receivedItems = []
        viewModel.copiedToast = false
        viewModel.canSwitchToLAN = false
        viewModel.title = L("手机互传")
        viewModel.detail = L("扫码打开网页即可与本机端到端加密互传文件与文字")
        startLANServer(payload: .receiveOnly)
    }

    func show(text: String) {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else {
            NSSound.beep()
            return
        }
        stopServerOnly()
        lastSource = .text(text)
        viewModel.isReceiveOnly = false
        viewModel.receivedItems = []
        viewModel.copiedToast = false
        viewModel.title = L("扫码传手机")
        let sizeLabel = ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file)
        let previewLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        viewModel.detail = "\(String(previewLine.prefix(64))) · \(sizeLabel)"

        if text.utf8.count <= ClipboardPhoneShare.maxOfflineQRUTF8Bytes {
            viewModel.canSwitchToLAN = true
            viewModel.mode = .offlineQR
            viewModel.refreshQR(offlinePayload: text)
            presentPanel()
        } else {
            viewModel.canSwitchToLAN = false
            startLANServer(payload: .text(text))
        }
    }

    func show(imageData: Data, filename: String) {
        guard !imageData.isEmpty else {
            NSSound.beep()
            return
        }
        stopServerOnly()
        lastSource = .imageData(imageData, filename)
        viewModel.isReceiveOnly = false
        viewModel.receivedItems = []
        viewModel.copiedToast = false
        viewModel.canSwitchToLAN = false
        viewModel.title = L("扫码传手机")
        let sizeLabel = ByteCountFormatter.string(fromByteCount: Int64(imageData.count), countStyle: .file)
        viewModel.detail = "\(filename) · \(sizeLabel)"
        let ext = URL(fileURLWithPath: filename).pathExtension
        let mime = ClipboardPhoneShare.mimeType(forExtension: ext.isEmpty ? "png" : ext)
        startLANServer(payload: .data(imageData, filename: filename, mimeType: mime))
    }

    func show(fileURL: URL) {
        stopServerOnly()
        lastSource = .fileURL(fileURL)
        viewModel.isReceiveOnly = false
        viewModel.receivedItems = []
        viewModel.copiedToast = false
        viewModel.canSwitchToLAN = false
        viewModel.title = L("扫码传手机")

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: fileURL.path, isDirectory: &isDir) else {
            viewModel.detail = fileURL.lastPathComponent
            viewModel.mode = .error(L("文件不存在或已移动"))
            viewModel.refreshQR(offlinePayload: nil)
            presentPanel()
            return
        }
        if isDir.boolValue {
            viewModel.detail = fileURL.lastPathComponent
            viewModel.mode = .error(L("暂不支持直接扫码传文件夹，请压缩为 ZIP 后再试"))
            viewModel.refreshQR(offlinePayload: nil)
            presentPanel()
            return
        }
        let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
        let byteCount = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let sizeLabel = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
        viewModel.detail = "\(fileURL.lastPathComponent) · \(sizeLabel)"
        let mime = ClipboardPhoneShare.mimeType(forExtension: fileURL.pathExtension)
        startLANServer(payload: .file(fileURL, filename: fileURL.lastPathComponent, mimeType: mime, byteCount: byteCount))
    }

    func stopAll() {
        stopServerOnly()
        panel?.delegate = nil
        panel?.close()
        panel = nil
    }

    private func switchShortTextToLAN() {
        guard case .text(let text) = lastSource else { return }
        stopServerOnly()
        viewModel.canSwitchToLAN = false
        startLANServer(payload: .text(text))
    }

    private func retryCurrentSource() {
        guard let lastSource else { return }
        switch lastSource {
        case .receiveOnly: showReceiveFromPhone()
        case .text(let text): show(text: text)
        case .imageData(let data, let name): show(imageData: data, filename: name)
        case .fileURL(let url): show(fileURL: url)
        }
    }

    private func startLANServer(payload: PhoneSharePayload) {
        viewModel.pendingApprovals = []
        viewModel.approvedClients = []
        viewModel.pinLocked = false

        let addresses = ClipboardPhoneShare.localLANIPv4Addresses()
        viewModel.addresses = addresses
        viewModel.selectedAddressID = addresses.first?.id ?? ""
        guard !addresses.isEmpty else {
            viewModel.mode = .error(L("未检测到可用的局域网 IP，请检查 Wi-Fi 或网络连接"))
            viewModel.refreshQR(offlinePayload: nil)
            presentPanel()
            return
        }

        viewModel.mode = .startingLAN
        viewModel.refreshQR(offlinePayload: nil)
        presentPanel()

        let server = PhoneShareHTTPServer(payload: payload)
        server.onActivity = { [weak self, weak server] in
            guard let self, let server, self.server === server else { return }
            self.scheduleAutoStop()
        }
        server.onApprovalRequested = { [weak self, weak server] _ in
            guard let self, let server, self.server === server else { return }
            self.panel?.orderFrontRegardless()
            NSApp.activate()
            NSApp.requestUserAttention(.informationalRequest)
        }
        server.onClientsChanged = { [weak self, weak server] pending, approved in
            guard let self, let server, self.server === server else { return }
            self.viewModel.pendingApprovals = pending
            self.viewModel.approvedClients = approved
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
        server.start { [weak self, weak server] result in
            guard let self, let server, self.server === server else { return }
            switch result {
            case .success(let port):
                self.viewModel.mode = .lanReady(
                    port: port,
                    token: server.token,
                    qrKeyFragment: server.qrKeyFragment,
                    pin: server.pin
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

    private func handleReceivedText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let sizeLabel = ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file)
        let entry = PhoneReceivedItem(
            isText: true,
            title: String(line.prefix(48)),
            subtitle: L("文字 · %@ · 已复制", sizeLabel),
            text: text,
            fileURL: nil
        )
        viewModel.receivedItems.insert(entry, at: 0)
        EnhancementHUD.shared.show(
            symbol: "iphone.and.arrow.forward",
            text: L("已收到手机文字并复制到剪贴板"),
            duration: 1.5
        )
    }

    private func handleReceivedFile(url: URL, filename: String, byteCount: Int64, copyToClipboard: Bool) {
        let sizeLabel = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
        var copiedNote = ""
        if copyToClipboard {
            let pb = NSPasteboard.general
            let mime = ClipboardPhoneShare.mimeType(forExtension: url.pathExtension)
            if mime.hasPrefix("image/"), byteCount <= 25 * 1024 * 1024, let img = NSImage(contentsOf: url) {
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
        let entry = PhoneReceivedItem(
            isText: false,
            title: filename,
            subtitle: L("已存至下载 · %@%@", sizeLabel, copiedNote),
            text: nil,
            fileURL: url
        )
        viewModel.receivedItems.insert(entry, at: 0)
        EnhancementHUD.shared.show(
            symbol: "arrow.down.doc.fill",
            text: L("已收到手机文件：%@", filename),
            duration: 1.5
        )
    }

    private func copyReceivedItem(_ item: PhoneReceivedItem) {
        let pb = NSPasteboard.general
        if let text = item.text {
            pb.clearContents()
            pb.setString(text, forType: .string)
            EnhancementHUD.shared.show(symbol: "doc.on.doc", text: L("已复制文字"), duration: 1.0)
        } else if let url = item.fileURL {
            pb.clearContents()
            let mime = ClipboardPhoneShare.mimeType(forExtension: url.pathExtension)
            if mime.hasPrefix("image/"), let img = NSImage(contentsOf: url) {
                pb.writeObjects([img])
            } else {
                pb.writeObjects([url as NSURL])
            }
            EnhancementHUD.shared.show(symbol: "doc.on.doc", text: L("已复制 %@", item.title), duration: 1.0)
        }
    }

    private func revealReceivedItem(_ item: PhoneReceivedItem) {
        guard let url = item.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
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

    private func stopServerOnly() {
        autoStopTask?.cancel()
        autoStopTask = nil
        server?.stop()
        server = nil
        viewModel.pendingApprovals = []
        viewModel.approvedClients = []
        viewModel.pinLocked = false
    }

    private func copyURL() {
        guard let url = viewModel.currentShareURL else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(url, forType: .string)
        viewModel.copiedToast = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            self.viewModel.copiedToast = false
        }
    }

    private func presentPanel() {
        if let existing = panel {
            existing.title = viewModel.title
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }

        let created = PhoneSharePanel(
            contentRect: NSRect(x: 0, y: 0, width: 356, height: 480),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        created.title = viewModel.title
        created.backgroundColor = NSColor(PrismColors.surfaceBase)
        created.isFloatingPanel = true
        created.level = .floating
        created.isReleasedWhenClosed = false
        created.collectionBehavior = [.transient, .fullScreenAuxiliary]
        created.delegate = self

        let view = PhoneShareSheetView(
            model: viewModel,
            onAddressChanged: { [weak self] in
                self?.viewModel.refreshQR(offlinePayload: nil)
            },
            onSwitchToLAN: { [weak self] in self?.switchShortTextToLAN() },
            onCopyURL: { [weak self] in self?.copyURL() },
            onApproveClient: { [weak self] id in self?.server?.approveSession(id) },
            onRejectClient: { [weak self] id in self?.server?.rejectSession(id) },
            onRevokeClient: { [weak self] id in self?.server?.revokeSession(id) },
            onCopyReceived: { [weak self] item in self?.copyReceivedItem(item) },
            onRevealReceived: { [weak self] item in self?.revealReceivedItem(item) },
            onRetry: { [weak self] in self?.retryCurrentSource() },
            onClose: { [weak self] in self?.panel?.close() }
        )
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        created.contentView = host
        created.center()
        panel = created
        created.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        stopServerOnly()
    }
}

private final class PhoneSharePanel: NSPanel {
    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

private struct PhoneShareSheetView: View {
    @ObservedObject var model: PhoneShareViewModel
    let onAddressChanged: () -> Void
    let onSwitchToLAN: () -> Void
    let onCopyURL: () -> Void
    let onApproveClient: (String) -> Void
    let onRejectClient: (String) -> Void
    let onRevokeClient: (String) -> Void
    let onCopyReceived: (PhoneReceivedItem) -> Void
    let onRevealReceived: (PhoneReceivedItem) -> Void
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: PrismSpacing.small) {
            VStack(spacing: PrismSpacing.xxSmall) {
                Text(modeSubtitle)
                    .font(PrismTypography.callout.weight(.medium))
                    .foregroundStyle(PrismColors.textSecondary)
                Text(model.detail)
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            qrBox

            if case .lanReady(_, _, _, let pin) = model.mode {
                HStack(spacing: 5) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.statusSafeText)
                    Text(L("端到端加密 · PIN + 本机确认"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)
                }

                HStack(spacing: 10) {
                    Text(L("6 位安全码"))
                        .font(PrismTypography.callout.weight(.medium))
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer(minLength: 0)
                    Text(formattedPIN(pin))
                        .font(PrismTypography.monospaced(18, weight: .bold))
                        .foregroundStyle(PrismColors.textPrimary)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, PrismSpacing.small)
                .padding(.vertical, PrismSpacing.xSmall)
                .background(
                    PrismColors.surfaceCard,
                    in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )

                if model.pinLocked {
                    HStack(spacing: PrismSpacing.xSmall) {
                        Image(systemName: "exclamationmark.lock.fill")
                            .foregroundStyle(PrismColors.statusDangerText)
                        Text(L("安全码输错次数过多，已锁定本次连接"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(PrismColors.statusDangerText)
                        Spacer(minLength: 0)
                        Button(L("重新生成"), action: onRetry)
                            .buttonStyle(.prism(.secondary, size: .small))
                    }
                    .padding(PrismSpacing.xSmall)
                    .background(
                        PrismColors.statusDangerFill,
                        in: RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                            .strokeBorder(PrismColors.statusDangerText.opacity(0.24), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )
                }

                if model.addresses.count > 1 {
                    Picker(L("网卡地址"), selection: $model.selectedAddressID) {
                        ForEach(model.addresses) { addr in
                            Text("\(addr.interface) (\(addr.ip))").tag(addr.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .onChange(of: model.selectedAddressID) {
                        onAddressChanged()
                    }
                }
                if let url = model.displayURL {
                    Text(url)
                        .font(PrismTypography.monospaced(11))
                        .foregroundStyle(PrismColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if !model.pendingApprovals.isEmpty {
                VStack(alignment: .leading, spacing: PrismSpacing.xxSmallPlus) {
                    Text(L("新设备请求连接"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(PrismColors.statusCheckText)
                    ForEach(model.pendingApprovals) { req in
                        HStack(spacing: PrismSpacing.xSmall) {
                            Image(systemName: "iphone.radiowaves.left.and.right")
                                .font(.system(size: 13))
                                .foregroundStyle(PrismColors.statusCheckText)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(req.deviceName)
                                    .font(PrismTypography.callout.weight(.semibold))
                                    .foregroundStyle(PrismColors.textPrimary)
                                Text(req.peerIP)
                                    .font(PrismTypography.monospaced(10.5))
                                    .foregroundStyle(PrismColors.textSecondary)
                            }
                            Spacer(minLength: 0)
                            Button(L("拒绝")) { onRejectClient(req.id) }
                                .buttonStyle(.prism(.secondary, size: .small))
                            Button(L("允许连接")) { onApproveClient(req.id) }
                                .buttonStyle(.prism(.primary, size: .small))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, PrismSpacing.xSmall)
                        .background(
                            PrismColors.statusCheckFill,
                            in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                                .strokeBorder(PrismColors.statusCheckText.opacity(0.22), lineWidth: 0.5)
                                .allowsHitTesting(false)
                        )
                    }
                }
            }

            if !model.approvedClients.isEmpty {
                VStack(alignment: .leading, spacing: PrismSpacing.xxSmall) {
                    ForEach(model.approvedClients) { client in
                        HStack(spacing: 7) {
                            Circle()
                                .fill(PrismColors.statusSafeText)
                                .frame(width: 7, height: 7)
                            Text("\(client.deviceName) · \(client.peerIP)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.textSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Button(L("断开")) { onRevokeClient(client.id) }
                                .buttonStyle(.prism(.secondary, size: .small))
                        }
                        .padding(.horizontal, PrismSpacing.xSmall)
                        .padding(.vertical, 5)
                        .background(
                            PrismColors.surfaceCard,
                            in: RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                .allowsHitTesting(false)
                        )
                    }
                }
            }

            if !model.receivedItems.isEmpty {
                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)
                VStack(alignment: .leading, spacing: PrismSpacing.xxSmallPlus) {
                    Text(L("已收到来自手机的内容（%ld）", model.receivedItems.count))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textSecondary)
                    ScrollView {
                        VStack(spacing: PrismSpacing.xxSmallPlus) {
                            ForEach(model.receivedItems) { item in
                                HStack(spacing: PrismSpacing.xSmall) {
                                    Image(systemName: item.isText ? "text.alignleft" : "doc.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(PrismColors.textSecondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title)
                                            .font(PrismTypography.callout.weight(.medium))
                                            .foregroundStyle(PrismColors.textPrimary)
                                            .lineLimit(1)
                                        Text(item.subtitle)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(PrismColors.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    Button(L("复制")) {
                                        onCopyReceived(item)
                                    }
                                    .buttonStyle(.prism(.secondary, size: .small))
                                    if item.fileURL != nil {
                                        Button(L("访达")) {
                                            onRevealReceived(item)
                                        }
                                        .buttonStyle(.prism(.secondary, size: .small))
                                    }
                                }
                                .padding(.horizontal, PrismSpacing.xSmall)
                                .padding(.vertical, PrismSpacing.xxSmallPlus)
                                .background(
                                    PrismColors.surfaceCard,
                                    in: RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                        .allowsHitTesting(false)
                                )
                            }
                        }
                    }
                    .frame(maxHeight: 118)
                }
            }

            HStack(spacing: PrismSpacing.xSmall) {
                if model.mode == .offlineQR && model.canSwitchToLAN {
                    Button(L("双向网页模式"), action: onSwitchToLAN)
                        .buttonStyle(.prism(.secondary, size: .regular))
                }
                if case .lanReady = model.mode {
                    Button(model.copiedToast ? L("已复制链接") : L("复制链接"), action: onCopyURL)
                        .buttonStyle(.prism(.secondary, size: .regular))
                }
                if case .expired = model.mode {
                    Button(L("重新开启"), action: onRetry)
                        .buttonStyle(.prism(.primary, size: .regular))
                }
                Spacer(minLength: 0)
                Button(L("关闭"), action: onClose)
                    .buttonStyle(.prism(.secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 356)
        .background(PrismColors.surfaceBase)
    }

    private func formattedPIN(_ pin: String) -> String {
        guard pin.count == 6 else { return pin }
        return "\(pin.prefix(3)) \(pin.suffix(3))"
    }

    private var modeSubtitle: String {
        switch model.mode {
        case .offlineQR:
            return L("手机相机扫码即可读取内容（无需联网）")
        case .startingLAN:
            return L("正在启动局域网加密传输…")
        case .lanReady:
            return L("扫码后输入安全码并在 Mac 允许连接（5 分钟自动停止）")
        case .expired:
            return L("临时传输已超时关闭")
        case .error:
            return L("无法启动扫码传输")
        }
    }

    @ViewBuilder
    private var qrBox: some View {
        switch model.mode {
        case .offlineQR, .lanReady:
            if let qr = model.qrImage {
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 204, height: 204)
                    .padding(PrismSpacing.small)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )
            } else {
                ProgressView()
                    .frame(width: 228, height: 228)
            }
        case .startingLAN:
            VStack(spacing: 10) {
                ProgressView()
                Text(L("正在准备二维码…"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
            }
            .frame(width: 228, height: 228)
            .background(
                PrismColors.surfaceCard,
                in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                    .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        case .expired:
            VStack(spacing: 10) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(PrismColors.textTertiary)
                Text(L("为保护隐私，临时链接 5 分钟后自动停用"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(PrismSpacing.small)
            .frame(width: 228, height: 228)
            .background(
                PrismColors.surfaceCard,
                in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                    .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        case .error(let msg):
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(PrismColors.statusCheckText)
                Text(msg)
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(PrismSpacing.small)
            .frame(width: 228, height: 228)
            .background(
                PrismColors.surfaceCard,
                in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                    .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        }
    }
}
