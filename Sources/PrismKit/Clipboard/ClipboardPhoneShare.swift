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
    static let maxInlineTextUTF8Bytes = 16 * 1024
    static let autoStopInterval: TimeInterval = 1800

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

    private struct OutgoingEntry {
        let item: PhoneShareOutgoingItem
        let payload: PhoneSharePayload
    }

    private let initialPayload: PhoneSharePayload
    private var outgoingEntries: [OutgoingEntry] = []
    private var itemsRevision: Int = 1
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
    private var qrCollapsed = false
    private var stopped = false

    var qrKeyFragment: String { PhoneShareCrypto.base64URLEncode(qrKey) }
    var requiresPIN: Bool { !pin.isEmpty }

    var onReceivedText: ((String) -> Void)?
    var onReceivedFile: ((URL, String, Int64, Bool) -> Void)?
    var onActivity: (() -> Void)?
    var onQRScanned: (() -> Void)?
    var onApprovalRequested: ((PhoneShareApprovalRequest) -> Void)?
    var onClientsChanged: (([PhoneShareApprovalRequest], [PhoneShareApprovedClient]) -> Void)?
    var onOutgoingItemsChanged: (([PhoneShareOutgoingItem]) -> Void)?
    var onPinLocked: (() -> Void)?

    init(
        payload: PhoneSharePayload,
        token: String = ClipboardPhoneShare.makeRandomToken(),
        qrKey: Data = PhoneShareCrypto.makeQRKey(),
        pin: String = PhoneShareCrypto.makePIN(),
        requireMacApproval: Bool = true,
        downloadsDirectory: URL? = nil
    ) {
        self.initialPayload = payload
        self.token = token
        self.qrKey = qrKey
        self.pin = PhoneShareCrypto.normalizePIN(pin)
        self.requireMacApproval = requireMacApproval
        self.sessionKey = PhoneShareCrypto.deriveSessionKey(qrKey: qrKey, pin: self.pin, token: token)
        self.downloadsDirectory = downloadsDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        if case .receiveOnly = payload {
            self.outgoingEntries = []
        } else {
            self.outgoingEntries = [Self.makeOutgoingEntry(payload: payload, isTemporaryArchive: false)]
        }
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

    private var currentLegacyPayload: PhoneSharePayload {
        outgoingEntries.first?.payload ?? .receiveOnly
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
                if !isHead, let scanCB = onQRScanned {
                    DispatchQueue.main.async { scanCB() }
                }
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
            if path == "\(basePath)/items" {
                guard let session = approvedSession(headers: parsed.headers, peerIP: peerIP) else {
                    sendSimpleError(403, reason: "Forbidden", on: connection)
                    return
                }
                notifyActivity()
                serveEncryptedItems(sessionID: session.id, headOnly: isHead, on: connection)
                return
            }
            let itemChunkPrefix = "\(basePath)/item/"
            if path.hasPrefix(itemChunkPrefix) {
                guard let session = approvedSession(headers: parsed.headers, peerIP: peerIP) else {
                    sendSimpleError(403, reason: "Forbidden", on: connection)
                    return
                }
                let rest = String(path.dropFirst(itemChunkPrefix.count))
                let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 3, parts[1] == "chunk",
                      let chunkIndex = Int(parts[2]), chunkIndex >= 0 else {
                    sendSimpleError(400, reason: "Bad Request", on: connection)
                    return
                }
                notifyActivity()
                serveEncryptedItemChunk(
                    itemID: String(parts[0]),
                    index: chunkIndex,
                    sessionID: session.id,
                    headOnly: isHead,
                    on: connection
                )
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
        sendJSON(["challenge": challenge, "requirePin": requiresPIN], on: connection)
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
            if !requiresPIN {
                sendJSON(["error": "invalid_key"], statusCode: 403, reason: "Forbidden", on: connection)
                return
            }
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

        let hasApprovedSessions = sessions.values.contains { $0.status == .approved }
        if ClipboardPhoneShare.shouldBlockNewPeerWhenCollapsed(
            qrCollapsed: qrCollapsed,
            hasApprovedSessions: hasApprovedSessions,
            isApprovedPeerIP: isApprovedPeerIP(peerIP)
        ) {
            sendJSON(["error": "qr_collapsed"], statusCode: 403, reason: "Forbidden", on: connection)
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

    private func readPlainChunk(of payload: PhoneSharePayload, index: Int) -> (data: Data, isFinal: Bool)? {
        let chunkSize = PhoneShareCrypto.chunkSize
        let totalBytes = payload.byteCount
        guard payload.kindString != "receiveOnly" else { return nil }
        let chunkCount = max(1, Int((totalBytes + Int64(chunkSize) - 1) / Int64(chunkSize)))
        guard index >= 0, index < chunkCount else { return nil }
        let startOffset = Int64(index) * Int64(chunkSize)
        let readCount = Int(min(Int64(chunkSize), max(0, totalBytes - startOffset)))

        let plainChunk: Data
        switch payload {
        case .receiveOnly:
            return nil
        case .text(let string):
            let full = Data(string.utf8)
            plainChunk = Data(full[Int(startOffset)..<Int(startOffset) + readCount])
        case .data(let data, _, _):
            plainChunk = Data(data[Int(startOffset)..<Int(startOffset) + readCount])
        case .file(let url, _, _, _):
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            do {
                try handle.seek(toOffset: UInt64(startOffset))
                plainChunk = (readCount > 0 ? try handle.read(upToCount: readCount) : Data()) ?? Data()
            } catch {
                return nil
            }
        }
        return (plainChunk, index == chunkCount - 1)
    }

    private func serveEncryptedItems(sessionID: String, headOnly: Bool, on connection: NWConnection) {
        let chunkSize = PhoneShareCrypto.chunkSize
        let serializedItems: [[String: Any]] = outgoingEntries.map { entry in
            let item = entry.item
            let chunkCount = max(1, Int((item.byteCount + Int64(chunkSize) - 1) / Int64(chunkSize)))
            var obj: [String: Any] = [
                "id": item.id,
                "kind": item.kind,
                "title": item.title,
                "filename": item.filename,
                "mimeType": item.mimeType,
                "byteCount": item.byteCount,
                "chunkSize": chunkSize,
                "chunkCount": chunkCount,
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
        guard let jsonData = try? JSONSerialization.data(withJSONObject: body),
              let sealed = try? PhoneShareCrypto.seal(
                jsonData,
                key: sessionKey,
                aad: PhoneShareCrypto.aadItems(token: token, sessionID: sessionID)
              ) else {
            sendSimpleError(500, reason: "Encrypt Failed", on: connection)
            return
        }
        sendBytes(sealed, contentType: "application/octet-stream", contentDisposition: nil, headOnly: headOnly, on: connection)
    }

    private func serveEncryptedItemChunk(
        itemID: String,
        index: Int,
        sessionID: String,
        headOnly: Bool,
        on connection: NWConnection
    ) {
        guard let entry = outgoingEntries.first(where: { $0.item.id == itemID }),
              let chunk = readPlainChunk(of: entry.payload, index: index) else {
            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        }
        guard let sealed = try? PhoneShareCrypto.seal(
            chunk.data,
            key: sessionKey,
            aad: PhoneShareCrypto.aadItemChunk(
                token: token,
                sessionID: sessionID,
                itemID: itemID,
                index: index,
                isFinal: chunk.isFinal
            )
        ) else {
            sendSimpleError(500, reason: "Encrypt Failed", on: connection)
            return
        }
        sendBytes(sealed, contentType: "application/octet-stream", contentDisposition: nil, headOnly: headOnly, on: connection)
    }

    private func serveEncryptedMeta(sessionID: String, headOnly: Bool, on connection: NWConnection) {
        let payload = currentLegacyPayload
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
        let payload = currentLegacyPayload
        guard let chunk = readPlainChunk(of: payload, index: index) else {
            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        }
        guard let sealed = try? PhoneShareCrypto.seal(
            chunk.data,
            key: sessionKey,
            aad: PhoneShareCrypto.aadDownloadChunk(token: token, sessionID: sessionID, index: index, isFinal: chunk.isFinal)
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
        let subtitleText = escapeHTML(L("PrismKit 局域网端到端加密双向快传"))
        let missingKeyText = escapeHTML(L("缺少端到端密钥，请重新用手机扫描 Mac 屏幕上的完整二维码。"))
        let qrCollapsedErrorText = escapeHTML(L("二维码已在 Mac 上收起锁定，如需连接新设备请在 Mac 点击「显示二维码」。"))
        let autoConnectingText = escapeHTML(L("正在建立端到端加密连接…"))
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
        let e2eeBadgeText = escapeHTML(L("已连接 Mac · 端到端加密"))
        let fromMacHeading = escapeHTML(L("来自 Mac"))
        let fromMacEmptyText = escapeHTML(L("在 Mac 窗口拖入文件、发送剪贴板或输入文字，这里会实时显示。"))
        let sendToMacHeading = escapeHTML(L("发送到 Mac"))
        let sendPhotosBtn = escapeHTML(L("发照片 / 视频"))
        let sendFilesBtn = escapeHTML(L("发任意文件"))
        let copyText = escapeHTML(L("复制文字"))
        let openLinkText = escapeHTML(L("打开链接"))
        let copiedText = escapeHTML(L("已复制到手机剪贴板"))
        let copyFailedText = escapeHTML(L("请长按上方文字手动全选复制"))
        let downloadText = escapeHTML(L("下载文件"))
        let downloadTxtText = escapeHTML(L("下载 TXT"))
        let saveImageText = escapeHTML(L("保存图片"))
        let shareSaveText = escapeHTML(L("分享 / 存相册"))
        let textPlaceholder = escapeHTML(L("输入或粘贴文字、链接或图片，直接发往 Mac…"))
        let sendTextBtn = escapeHTML(L("发送文字到 Mac"))
        let sendingText = escapeHTML(L("正在加密发送…"))
        let sentTextDone = escapeHTML(L("已发送到 Mac 剪贴板"))
        let sentFileDone = escapeHTML(L("已保存到 Mac 下载目录"))
        let sentReceiptPrefix = escapeHTML(L("已发送"))
        let sendFailedText = escapeHTML(L("发送失败，请重试"))
        let emptyInputText = escapeHTML(L("请先输入文字"))
        let sessionLostText = escapeHTML(L("连接已失效或被 Mac 断开，请重新扫码"))
        let downloadingText = escapeHTML(L("正在解密下载…"))
        let loadingPreviewText = escapeHTML(L("正在解密预览…"))
        let sentHistoryHeading = escapeHTML(L("本次已发送"))
        let pastedImageNamePrefix = escapeHTML(L("粘贴图片"))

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
            margin: 0; padding: 16px 14px 36px;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            background: #f4f6f9; color: #111827;
          }
          @media (prefers-color-scheme: dark) {
            body { background: #101216; color: #f3f4f6; }
            .card { background: #1b1e25 !important; border-color: rgba(255,255,255,0.08) !important; }
            .item-card { background: #14171d !important; border-color: rgba(255,255,255,0.09) !important; }
            .text-box, .input-box, .pin-input { background: #101319 !important; border-color: rgba(255,255,255,0.14) !important; color: #e5e7eb !important; }
            .btn.secondary { background: #272c36 !important; color: #e5e7eb !important; }
            .progress-wrap { background: #272c36 !important; }
            .pick-tile { background: #232833 !important; border-color: rgba(255,255,255,0.1) !important; color: #e5e7eb !important; }
          }
          .wrap { max-width: 680px; margin: 0 auto; display: flex; flex-direction: column; gap: 12px; }
          .header { display: flex; align-items: center; justify-content: space-between; padding: 0 4px; gap: 8px; }
          .card {
            background: #fff; border: 1px solid rgba(0,0,0,0.07); border-radius: 16px;
            padding: 15px; box-shadow: 0 4px 20px rgba(0,0,0,0.05);
          }
          .item-card {
            background: #f8fafc; border: 1px solid rgba(0,0,0,0.07); border-radius: 12px;
            padding: 12px; display: flex; flex-direction: column; gap: 8px;
          }
          h1 { margin: 0; font-size: 19px; font-weight: 700; }
          .sub { font-size: 12.5px; color: #6b7280; margin-top: 2px; }
          .badge {
            display: inline-flex; align-items: center; gap: 5px;
            padding: 5px 10px; border-radius: 99px;
            background: rgba(16, 185, 129, 0.12); color: #059669;
            font-size: 12px; font-weight: 600; white-space: nowrap;
          }
          .section-title { font-size: 14px; font-weight: 650; margin-bottom: 10px; color: #2563eb; display: flex; align-items: center; justify-content: space-between; }
          .count-pill { font-size: 11.5px; font-weight: 600; color: #6b7280; }
          .empty-tip { font-size: 13px; color: #6b7280; line-height: 1.5; padding: 8px 2px; }
          .file-name { font-size: 15px; font-weight: 600; word-break: break-all; }
          .meta { font-size: 12px; color: #6b7280; }
          .pin-input {
            width: 100%; margin: 12px 0; padding: 12px 14px; border-radius: 12px;
            border: 1px solid rgba(0,0,0,0.14); background: #f8fafc;
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 24px; font-weight: 700; letter-spacing: 8px; text-align: center;
          }
          .text-box {
            margin: 0; padding: 10px 12px; border-radius: 10px;
            background: #fff; border: 1px solid rgba(0,0,0,0.08);
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 13.5px; line-height: 1.5; white-space: pre-wrap; word-break: break-word;
            max-height: 36vh; overflow: auto; user-select: all; -webkit-user-select: all;
          }
          .input-box {
            width: 100%; margin: 0 0 10px; padding: 11px 12px; border-radius: 10px;
            background: #f8fafc; border: 1px solid rgba(0,0,0,0.1);
            font-size: 15px; line-height: 1.45; resize: vertical; font-family: inherit;
          }
          .image-wrap { text-align: center; }
          .image-wrap img { max-width: 100%; max-height: 46vh; border-radius: 10px; object-fit: contain; display: block; margin: 0 auto; }
          .pick-row { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; margin-bottom: 12px; }
          .pick-tile {
            display: flex; align-items: center; justify-content: center; gap: 6px;
            height: 50px; border-radius: 12px; border: 1px solid rgba(0,0,0,0.09);
            background: #f3f6fb; color: #1f2937; font-size: 14.5px; font-weight: 600;
            cursor: pointer; text-align: center; padding: 0 8px;
          }
          .actions { display: flex; flex-wrap: wrap; gap: 8px; }
          .btn {
            flex: 1 1 120px; display: inline-flex; align-items: center; justify-content: center;
            height: 42px; padding: 0 14px; border-radius: 10px; border: none;
            font-size: 14px; font-weight: 600; text-decoration: none; cursor: pointer;
          }
          .btn.primary { background: #2563eb; color: #fff; }
          .btn.secondary { background: #e5e7eb; color: #111827; }
          .btn:disabled { opacity: 0.5; cursor: not-allowed; }
          .progress-wrap { margin-top: 10px; width: 100%; height: 6px; border-radius: 99px; background: #e5e7eb; overflow: hidden; }
          .progress-bar { width: 0%; height: 100%; background: #2563eb; transition: width 0.12s ease; }
          .status { margin-top: 8px; font-size: 12.5px; color: #6b7280; min-height: 16px; line-height: 1.4; }
          .items-list { display: flex; flex-direction: column; gap: 10px; }
          .receipt-list { margin-top: 10px; display: flex; flex-direction: column; gap: 6px; }
          .receipt-row {
            display: flex; align-items: center; justify-content: space-between; gap: 8px;
            font-size: 12.5px; color: #059669; padding: 6px 10px; border-radius: 8px;
            background: rgba(16, 185, 129, 0.08);
          }
          .receipt-row span.label { color: inherit; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
          .hidden { display: none !important; }
        </style>
        </head>
        <body>
          <div class="wrap">
            <div class="header">
              <div>
                <h1>\(titleText)</h1>
                <div class="sub">\(subtitleText)</div>
              </div>
              <span id="conn-badge" class="badge hidden">&#128274; \(e2eeBadgeText)</span>
            </div>

            <div id="step-error" class="card hidden">
              <div class="section-title" style="color:#ef4444;">\(titleText)</div>
              <div id="fatal-error-text" class="status" style="color:#ef4444;margin-top:0;">\(missingKeyText)</div>
            </div>

            <div id="step-connecting" class="card hidden">
              <div class="badge">&#128274; E2EE</div>
              <div class="status" style="font-size:14px;color:inherit;margin-top:10px;">\(autoConnectingText)</div>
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

            <div id="step-main" class="hidden" style="display:flex;flex-direction:column;gap:12px;">
              <div class="card">
                <div class="section-title">\(sendToMacHeading)</div>
                <div class="pick-row">
                  <label class="pick-tile">
                    <span>\(sendPhotosBtn)</span>
                    <input id="media-input" type="file" accept="image/*,video/*" multiple style="display:none" onchange="sendFiles(this.files, this)"/>
                  </label>
                  <label class="pick-tile">
                    <span>\(sendFilesBtn)</span>
                    <input id="file-input" type="file" multiple style="display:none" onchange="sendFiles(this.files, this)"/>
                  </label>
                </div>
                <textarea id="send-text" class="input-box" rows="2" placeholder="\(textPlaceholder)" onpaste="handleTextPaste(event)"></textarea>
                <div class="actions">
                  <button class="btn primary" onclick="sendText()">\(sendTextBtn)</button>
                </div>
                <div id="progress-wrap" class="progress-wrap hidden">
                  <div id="progress-bar" class="progress-bar"></div>
                </div>
                <div id="upload-status" class="status"></div>
                <div id="receipt-wrap" class="hidden">
                  <div class="sub" style="margin-top:6px;">\(sentHistoryHeading)</div>
                  <div id="receipt-list" class="receipt-list"></div>
                </div>
              </div>

              <div class="card">
                <div class="section-title">
                  <span>\(fromMacHeading)</span>
                  <span id="mac-count" class="count-pill"></span>
                </div>
                <div id="mac-empty" class="empty-tip">\(fromMacEmptyText)</div>
                <div id="mac-items" class="items-list"></div>
              </div>
            </div>
          </div>

          <script>
          \(PhoneShareCrypto.inlineJS)

          var TOKEN = '\(token)';
          var REQUIRE_PIN = \(requiresPIN ? "true" : "false");
          var CHUNK_SIZE = \(PhoneShareCrypto.chunkSize);
          var QR_KEY = null;
          var SESSION_KEY = null;
          var SESSION_ID = null;
          var pollTimer = null;
          var itemsTimer = null;
          var lastRevision = -1;
          var imageURLCache = {};
          var sentReceipts = [];
          var pasteCounter = 0;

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
              return;
            }
            if (!REQUIRE_PIN) {
              showEl('step-connecting', true);
              authenticateWithPin('');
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

          function submitPin() {
            var inp = document.getElementById('pin-input');
            var status = document.getElementById('pin-status');
            var digits = String((inp && inp.value) || '').replace(/\\D+/g, '');
            if (digits.length !== 6) {
              status.style.color = '#f59e0b';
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
            if (status && REQUIRE_PIN) {
              status.style.color = '#6b7280';
              status.textContent = '\(escapeJS(verifyingText))';
            }
            try {
              SESSION_KEY = psDeriveKey(QR_KEY, digits, TOKEN);
              var chResp = await fetch('/' + TOKEN + '/challenge', { method: 'POST' });
              if (chResp.status === 429) {
                showEl('step-connecting', false);
                showEl('step-error', true);
                document.getElementById('fatal-error-text').textContent = '\(escapeJS(lockedText))';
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
                showEl('step-connecting', false);
                showEl('step-pin', false);
                showEl('step-error', true);
                document.getElementById('fatal-error-text').textContent = '\(escapeJS(lockedText))';
                return;
              }
              if (authResp.status === 403) {
                SESSION_KEY = null;
                if (authJson.error === 'qr_collapsed') {
                  showEl('step-connecting', false);
                  showEl('step-pin', false);
                  showEl('step-error', true);
                  document.getElementById('fatal-error-text').textContent = '\(escapeJS(qrCollapsedErrorText))';
                  return;
                }
                if (!REQUIRE_PIN) {
                  showEl('step-connecting', false);
                  showEl('step-error', true);
                  document.getElementById('fatal-error-text').textContent = '\(escapeJS(missingKeyText))';
                  return;
                }
                if (btn) btn.disabled = false;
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
              showEl('step-connecting', false);
              showEl('step-pin', false);
              if (authJson.status === 'approved') {
                await enterMain();
              } else {
                showEl('step-pending', true);
                pollApproval();
              }
            } catch (e) {
              if (!REQUIRE_PIN) {
                showEl('step-connecting', false);
                showEl('step-error', true);
                document.getElementById('fatal-error-text').textContent = '\(escapeJS(sessionLostText))';
                return;
              }
              if (btn) btn.disabled = false;
              if (status) {
                status.style.color = '#ef4444';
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
            showEl('conn-badge', true);
            showEl('step-main', true);
            await refreshMacItems();
            startItemsPolling();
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

          async function downloadItemBlob(item, onProgress) {
            var count = Math.max(1, item.chunkCount || 1);
            var parts = [];
            for (var i = 0; i < count; i++) {
              var resp = await fetch('/' + TOKEN + '/item/' + encodeURIComponent(item.id) + '/chunk/' + i, {
                headers: { 'X-Session': SESSION_ID }
              });
              if (resp.status === 403) throw new Error('session_lost');
              if (!resp.ok) throw new Error('chunk_' + resp.status);
              var buf = await resp.arrayBuffer();
              var isFinal = (i === count - 1) ? 1 : 0;
              var aad = psUtf8Encode('ps1|item-dl|' + TOKEN + '|' + SESSION_ID + '|' + item.id + '|' + i + '|' + isFinal);
              var plain = psAeadOpen(SESSION_KEY, new Uint8Array(buf), aad);
              parts.push(plain);
              if (onProgress) onProgress((i + 1) / count);
            }
            return new Blob(parts, { type: item.mimeType || 'application/octet-stream' });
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

          function isSingleHTTPURL(text) {
            var t = String(text || '').trim();
            return /^https?:\\/\\/\\S+$/i.test(t);
          }

          function handleSessionLost() {
            if (itemsTimer) { clearInterval(itemsTimer); itemsTimer = null; }
            showEl('conn-badge', false);
            showEl('step-main', false);
            showEl('step-error', true);
            document.getElementById('fatal-error-text').textContent = '\(escapeJS(sessionLostText))';
          }

          function canShareFile(file) {
            try {
              return !!(navigator.canShare && navigator.share && navigator.canShare({ files: [file] }));
            } catch (e) {
              return false;
            }
          }

          function triggerBlobDownload(blob, filename) {
            var url = URL.createObjectURL(blob);
            var a = document.createElement('a');
            a.href = url;
            a.download = filename || 'download.bin';
            document.body.appendChild(a);
            a.click();
            document.body.removeChild(a);
            setTimeout(function() { URL.revokeObjectURL(url); }, 1500);
          }

          async function refreshMacItems() {
            try {
              var resp = await fetch('/' + TOKEN + '/items', { headers: { 'X-Session': SESSION_ID } });
              if (resp.status === 403) {
                handleSessionLost();
                return;
              }
              if (!resp.ok) return;
              var buf = await resp.arrayBuffer();
              var plain = psAeadOpen(SESSION_KEY, new Uint8Array(buf), psUtf8Encode('ps1|items|' + TOKEN + '|' + SESSION_ID));
              var data = JSON.parse(psUtf8Decode(plain));
              if (data.revision === lastRevision) return;
              lastRevision = data.revision;
              renderMacItems(data.items || []);
            } catch (e) {}
          }

          function renderMacItems(items) {
            var empty = document.getElementById('mac-empty');
            var container = document.getElementById('mac-items');
            var countEl = document.getElementById('mac-count');
            countEl.textContent = items.length ? String(items.length) : '';
            if (!items.length) {
              empty.classList.remove('hidden');
              container.innerHTML = '';
              return;
            }
            empty.classList.add('hidden');
            container.innerHTML = '';

            items.forEach(function(item) {
              var card = document.createElement('div');
              card.className = 'item-card';

              if (item.kind === 'text') {
                var meta = document.createElement('div');
                meta.className = 'meta';
                meta.textContent = formatBytes(item.byteCount || 0);
                card.appendChild(meta);

                var pre = document.createElement('pre');
                pre.className = 'text-box';
                pre.textContent = item.inlineText != null ? item.inlineText : '\(escapeJS(loadingPreviewText))';
                card.appendChild(pre);

                var actions = document.createElement('div');
                actions.className = 'actions';
                var status = document.createElement('div');
                status.className = 'status';
                status.style.marginTop = '0';

                var copyBtn = document.createElement('button');
                copyBtn.className = 'btn primary';
                copyBtn.textContent = '\(escapeJS(copyText))';
                copyBtn.onclick = function() {
                  copyRawText(pre.textContent || '', status);
                };
                actions.appendChild(copyBtn);

                var loadAndBind = function(fullText) {
                  pre.textContent = fullText;
                  if (isSingleHTTPURL(fullText)) {
                    var openA = document.createElement('a');
                    openA.className = 'btn secondary';
                    openA.href = fullText.trim();
                    openA.target = '_blank';
                    openA.rel = 'noopener noreferrer';
                    openA.textContent = '\(escapeJS(openLinkText))';
                    actions.appendChild(openA);
                  }
                  var dlTxt = document.createElement('button');
                  dlTxt.className = 'btn secondary';
                  dlTxt.textContent = '\(escapeJS(downloadTxtText))';
                  dlTxt.onclick = function() {
                    triggerBlobDownload(new Blob([psUtf8Encode(fullText)], { type: 'text/plain;charset=utf-8' }), item.filename || 'clipboard.txt');
                  };
                  actions.appendChild(dlTxt);
                };

                card.appendChild(actions);
                card.appendChild(status);

                if (item.inlineText != null) {
                  loadAndBind(item.inlineText);
                } else {
                  downloadItemBlob(item).then(function(b) { return b.arrayBuffer(); }).then(function(ab) {
                    loadAndBind(psUtf8Decode(new Uint8Array(ab)));
                  }).catch(function(e) {
                    if (e.message === 'session_lost') handleSessionLost();
                  });
                }
              } else if (item.kind === 'image') {
                var titleDiv = document.createElement('div');
                titleDiv.className = 'file-name';
                titleDiv.textContent = item.filename || item.title;
                card.appendChild(titleDiv);

                var imgMeta = document.createElement('div');
                imgMeta.className = 'meta';
                imgMeta.textContent = formatBytes(item.byteCount || 0);
                card.appendChild(imgMeta);

                var imgWrap = document.createElement('div');
                imgWrap.className = 'image-wrap';
                var imgEl = document.createElement('img');
                imgEl.alt = '';
                imgWrap.appendChild(imgEl);
                card.appendChild(imgWrap);

                var imgStatus = document.createElement('div');
                imgStatus.className = 'status';
                imgStatus.style.marginTop = '0';
                imgStatus.textContent = '\(escapeJS(loadingPreviewText))';

                var imgActions = document.createElement('div');
                imgActions.className = 'actions';
                card.appendChild(imgActions);
                card.appendChild(imgStatus);

                var bindImageBlob = function(blob) {
                  var url = imageURLCache[item.id] || URL.createObjectURL(blob);
                  imageURLCache[item.id] = url;
                  imgEl.src = url;
                  imgStatus.textContent = '';
                  imgActions.innerHTML = '';

                  var fname = item.filename || 'image.png';
                  var fileObj = null;
                  try { fileObj = new File([blob], fname, { type: blob.type || 'image/png' }); } catch (e) {}

                  if (fileObj && canShareFile(fileObj)) {
                    var shareBtn = document.createElement('button');
                    shareBtn.className = 'btn primary';
                    shareBtn.textContent = '\(escapeJS(shareSaveText))';
                    shareBtn.onclick = function() {
                      navigator.share({ files: [fileObj], title: fname }).catch(function() {});
                    };
                    imgActions.appendChild(shareBtn);
                  }
                  var saveBtn = document.createElement('button');
                  saveBtn.className = (fileObj && canShareFile(fileObj)) ? 'btn secondary' : 'btn primary';
                  saveBtn.textContent = '\(escapeJS(saveImageText))';
                  saveBtn.onclick = function() { triggerBlobDownload(blob, fname); };
                  imgActions.appendChild(saveBtn);
                };

                downloadItemBlob(item).then(bindImageBlob).catch(function(e) {
                  if (e.message === 'session_lost') handleSessionLost();
                  else imgStatus.textContent = '\(escapeJS(sendFailedText))';
                });
              } else {
                var fTitle = document.createElement('div');
                fTitle.className = 'file-name';
                fTitle.textContent = item.filename || item.title;
                card.appendChild(fTitle);

                var fMeta = document.createElement('div');
                fMeta.className = 'meta';
                fMeta.textContent = formatBytes(item.byteCount || 0);
                card.appendChild(fMeta);

                var fActions = document.createElement('div');
                fActions.className = 'actions';
                var fStatus = document.createElement('div');
                fStatus.className = 'status';
                fStatus.style.marginTop = '0';

                var dlBtn = document.createElement('button');
                dlBtn.className = 'btn primary';
                dlBtn.textContent = '\(escapeJS(downloadText))';
                dlBtn.onclick = async function() {
                  dlBtn.disabled = true;
                  fStatus.style.color = '#6b7280';
                  fStatus.textContent = '\(escapeJS(downloadingText))';
                  try {
                    var blob = await downloadItemBlob(item, function(pct) {
                      fStatus.textContent = '\(escapeJS(downloadingText)) ' + Math.round(pct * 100) + '%';
                    });
                    var fname = item.filename || 'download.bin';
                    var fileObj = null;
                    try { fileObj = new File([blob], fname, { type: blob.type || 'application/octet-stream' }); } catch (e) {}
                    if (fileObj && canShareFile(fileObj)) {
                      var shareLink = document.createElement('button');
                      shareLink.className = 'btn secondary';
                      shareLink.textContent = '\(escapeJS(shareSaveText))';
                      shareLink.onclick = function() {
                        navigator.share({ files: [fileObj], title: fname }).catch(function() {});
                      };
                      if (fActions.children.length < 2) fActions.appendChild(shareLink);
                    }
                    triggerBlobDownload(blob, fname);
                    fStatus.textContent = '';
                  } catch (e) {
                    if (e.message === 'session_lost') { handleSessionLost(); return; }
                    fStatus.style.color = '#ef4444';
                    fStatus.textContent = '\(escapeJS(sendFailedText))';
                  }
                  dlBtn.disabled = false;
                };
                fActions.appendChild(dlBtn);
                card.appendChild(fActions);
                card.appendChild(fStatus);
              }

              container.appendChild(card);
            });
          }

          function addReceipt(label) {
            sentReceipts.unshift(label);
            if (sentReceipts.length > 8) sentReceipts = sentReceipts.slice(0, 8);
            var wrap = document.getElementById('receipt-wrap');
            var list = document.getElementById('receipt-list');
            wrap.classList.remove('hidden');
            list.innerHTML = '';
            sentReceipts.forEach(function(item) {
              var row = document.createElement('div');
              row.className = 'receipt-row';
              row.innerHTML = '<span class="label">' + escText(item) + '</span><span>&#10003; \(escapeJS(sentReceiptPrefix))</span>';
              list.appendChild(row);
            });
          }

          function copyRawText(text, status) {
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
              if (resp.status === 403) { handleSessionLost(); return; }
              if (!resp.ok) throw new Error('HTTP ' + resp.status);
              status.style.color = '#10b981';
              status.textContent = '\(escapeJS(sentTextDone))';
              addReceipt(text.slice(0, 36));
              box.value = '';
            } catch (e) {
              status.style.color = '#ef4444';
              status.textContent = '\(escapeJS(sendFailedText))';
            }
          }

          async function sendFiles(fileList, inputEl) {
            var files = Array.prototype.slice.call(fileList || []);
            if (!files.length) return;
            var status = document.getElementById('upload-status');
            var wrap = document.getElementById('progress-wrap');
            var bar = document.getElementById('progress-bar');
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
                addReceipt(f.name);
                okCount++;
              } catch (e) {
                if (e.message === 'session_lost') { handleSessionLost(); return; }
                status.style.color = '#ef4444';
                status.textContent = '\(escapeJS(sendFailedText)): ' + f.name;
                if (inputEl) inputEl.value = '';
                return;
              }
            }
            bar.style.width = '100%';
            status.style.color = '#10b981';
            status.textContent = '\(escapeJS(sentFileDone)) (' + okCount + ')';
            if (inputEl) inputEl.value = '';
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

// MARK: - 独立双向互传窗口与界面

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
    let timestamp: Date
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

    static let strictSecurityKey = "prismkit.phoneshare.strictSecurity"

    @Published var title = L("手机互传")
    @Published var detail = ""
    @Published var mode: Mode = .startingLAN
    @Published var addresses: [ClipboardPhoneShare.LocalAddress] = []
    @Published var selectedAddressID: String = ""
    @Published var qrImage: NSImage?
    @Published var isQRCollapsed = false
    @Published var canSwitchToLAN = false
    @Published var copiedToast = false
    @Published var strictSecurity: Bool = UserDefaults.standard.bool(forKey: PhoneShareViewModel.strictSecurityKey)
    @Published var composeText = ""
    @Published var isDropTargeted = false
    @Published var isZipping = false
    @Published var incomingEntries: [PhoneTransferEntry] = []
    @Published var outgoingEntries: [PhoneTransferEntry] = []
    @Published var pendingApprovals: [PhoneShareApprovalRequest] = []
    @Published var approvedClients: [PhoneShareApprovedClient] = []
    @Published var pinLocked = false

    var combinedEntries: [PhoneTransferEntry] {
        (incomingEntries + outgoingEntries).sorted { $0.timestamp > $1.timestamp }
    }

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
    private var lastOfflineText: String?
    private var pendingOutgoingPayloads: [(payload: PhoneSharePayload, isTempZip: Bool)] = []
    private var outgoingTimestamps: [String: Date] = [:]

    func showReceiveFromPhone() {
        viewModel.title = L("手机互传")
        if isLANReady {
            presentWindow()
            return
        }
        viewModel.detail = L("扫码即连，Mac 与手机双向加密互传文件与文字")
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
            viewModel.isQRCollapsed = false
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
    }

    private func sendCurrentClipboard() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            enqueueURLs(urls)
            return
        }
        if let text = pb.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            enqueuePayload(.text(text))
            return
        }
        if let png = pb.data(forType: .png), !png.isEmpty {
            enqueuePayload(.data(png, filename: "clipboard.png", mimeType: "image/png"))
            return
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            enqueuePayload(.data(png, filename: "clipboard.png", mimeType: "image/png"))
            return
        }
        EnhancementHUD.shared.show(symbol: "doc.on.clipboard", text: L("当前剪贴板没有可发送的内容"), duration: 1.4)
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
        viewModel.strictSecurity = enabled
        UserDefaults.standard.set(enabled, forKey: PhoneShareViewModel.strictSecurityKey)
        restartServerPreservingItems()
    }

    private func setQRCollapsed(_ collapsed: Bool) {
        withAnimation(.easeInOut(duration: 0.18)) {
            viewModel.isQRCollapsed = collapsed
        }
        server?.setQRCollapsed(collapsed)
    }

    private func restartServerPreservingItems() {
        let addresses = ClipboardPhoneShare.localLANIPv4Addresses()
        viewModel.addresses = addresses
        viewModel.selectedAddressID = addresses.first?.id ?? ""
        if addresses.isEmpty {
            if let offline = lastOfflineText {
                stopServerOnly()
                viewModel.mode = .offlineQR
                viewModel.isQRCollapsed = false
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
        startLANServer(initialPayload: .receiveOnly, extraPayloads: carryPayloads)
    }

    private func startLANServer(
        initialPayload: PhoneSharePayload,
        initialIsTempZip: Bool = false,
        extraPayloads: [(PhoneSharePayload, Bool)] = []
    ) {
        stopServerOnly()
        viewModel.pendingApprovals = []
        viewModel.approvedClients = []
        viewModel.pinLocked = false
        viewModel.isQRCollapsed = false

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
            requireMacApproval: useStrict
        )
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
            EnhancementHUD.shared.show(symbol: "doc.on.doc", text: L("已复制文字"), duration: 1.0)
        } else if let url = entry.fileURL {
            pb.clearContents()
            if entry.isImage, let img = NSImage(contentsOf: url) {
                pb.writeObjects([img])
            } else {
                pb.writeObjects([url as NSURL])
            }
            EnhancementHUD.shared.show(symbol: "doc.on.doc", text: L("已复制 %@", entry.title), duration: 1.0)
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
        if entry.direction == .incoming {
            viewModel.incomingEntries.removeAll { $0.id == entry.id }
        } else {
            let rawID = entry.id.hasPrefix("out-") ? String(entry.id.dropFirst(4)) : entry.id
            outgoingTimestamps.removeValue(forKey: rawID)
            server?.removeOutgoingItem(rawID)
        }
    }

    private func clearAllEntries() {
        viewModel.incomingEntries.removeAll()
        outgoingTimestamps.removeAll()
        server?.clearOutgoingItems()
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
                onApproveClient: { [weak self] id in self?.server?.approveSession(id) },
                onRejectClient: { [weak self] id in self?.server?.rejectSession(id) },
                onRevokeClient: { [weak self] id in self?.server?.revokeSession(id) },
                onChooseFiles: { [weak self] in self?.chooseFilesToSend() },
                onSendClipboard: { [weak self] in self?.sendCurrentClipboard() },
                onSendText: { [weak self] in self?.sendComposeText() },
                onDropProviders: { [weak self] providers in self?.handleDrop(providers: providers) ?? false },
                onCopyEntry: { [weak self] entry in self?.copyEntry(entry) },
                onOpenEntry: { [weak self] entry in self?.openEntry(entry) },
                onRevealEntry: { [weak self] entry in self?.revealEntry(entry) },
                onRemoveEntry: { [weak self] entry in self?.removeEntry(entry) },
                onClearAll: { [weak self] in self?.clearAllEntries() },
                onOpenDownloads: { [weak self] in self?.openDownloadsFolder() },
                onRetry: { [weak self] in self?.restartServerPreservingItems() }
            )
            let host = NSHostingController(rootView: view)
            host.sizingOptions = []
            let created = NSWindow(contentViewController: host)
            created.identifier = Self.windowID
            created.setFrameAutosaveName("PhoneShareWindow")
            created.title = L("手机互传")
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.backgroundColor = NSColor(PrismColors.surfaceBase)
            created.minSize = NSSize(width: 600, height: 440)
            center = !created.setFrameUsingName("PhoneShareWindow")
            if center {
                created.setContentSize(NSSize(width: 720, height: 520))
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
    let onApproveClient: (String) -> Void
    let onRejectClient: (String) -> Void
    let onRevokeClient: (String) -> Void
    let onChooseFiles: () -> Void
    let onSendClipboard: () -> Void
    let onSendText: () -> Void
    let onDropProviders: ([NSItemProvider]) -> Bool
    let onCopyEntry: (PhoneTransferEntry) -> Void
    let onOpenEntry: (PhoneTransferEntry) -> Void
    let onRevealEntry: (PhoneTransferEntry) -> Void
    let onRemoveEntry: (PhoneTransferEntry) -> Void
    let onClearAll: () -> Void
    let onOpenDownloads: () -> Void
    let onRetry: () -> Void

    var body: some View {
        let entries = model.combinedEntries
        HStack(spacing: 0) {
            leftSidebar
                .frame(width: 244)
                .background(PrismColors.surfaceCard)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(width: 0.5)

            VStack(spacing: 0) {
                composerArea
                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)
                timelineArea(entries: entries)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PrismColors.surfaceBase)
        }
        .overlay {
            if model.isDropTargeted {
                RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                    .strokeBorder(PrismColors.actionPrimary, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .padding(8)
                    .background(PrismColors.actionPrimary.opacity(0.06))
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .png, .plainText], isTargeted: $model.isDropTargeted) { providers in
            onDropProviders(providers)
        }
    }

    private var leftSidebar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "iphone.and.arrow.forward")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PrismColors.actionPrimary)
                Text(L("手机互传"))
                    .font(PrismTypography.sectionTitle)
                    .foregroundStyle(PrismColors.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(.top, 20)

            qrBox

            if !model.isQRCollapsed || !isQRCollapsibleMode {
                Text(modeSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(PrismColors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.mode == .offlineQR && !model.isQRCollapsed {
                Button {
                    onToggleQRCollapsed(true)
                } label: {
                    Label(L("收起二维码"), systemImage: "eye.slash")
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }

            if case .lanReady(_, _, _, let pin) = model.mode {
                HStack(spacing: 5) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.statusSafeText)
                    Text(pin.isEmpty ? L("端到端加密 · 扫码即连") : L("端到端加密 · 安全码验证"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)
                }

                if !pin.isEmpty && (!model.isQRCollapsed || model.approvedClients.isEmpty) {
                    HStack(spacing: 8) {
                        Text(L("安全码"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(PrismColors.textSecondary)
                        Spacer(minLength: 0)
                        Text(formattedPIN(pin))
                            .font(PrismTypography.monospaced(16, weight: .bold))
                            .foregroundStyle(PrismColors.textPrimary)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(PrismColors.surfaceBase, in: RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )
                }

                if model.pinLocked {
                    VStack(spacing: 6) {
                        Text(L("安全码输错过多，已锁定"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(PrismColors.statusDangerText)
                        Button(L("重新生成"), action: onRetry)
                            .buttonStyle(.prism(.secondary, size: .small))
                    }
                }

                if !model.isQRCollapsed {
                    if model.addresses.count > 1 {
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

                    HStack(spacing: 6) {
                        Button(model.copiedToast ? L("已复制链接") : L("复制链接"), action: onCopyURL)
                            .buttonStyle(.prism(.secondary, size: .small))
                            .frame(maxWidth: .infinity)
                        Button {
                            onToggleQRCollapsed(true)
                        } label: {
                            Label(L("收起二维码"), systemImage: "eye.slash")
                        }
                        .buttonStyle(.prism(.quiet, size: .small))
                    }
                }
            } else if case .expired = model.mode {
                Button(L("重新开启"), action: onRetry)
                    .buttonStyle(.prism(.primary, size: .small))
                    .frame(maxWidth: .infinity)
            }

            if !model.pendingApprovals.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("待确认设备"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PrismColors.statusCheckText)
                    ForEach(model.pendingApprovals) { req in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(req.deviceName) · \(req.peerIP)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(PrismColors.textPrimary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Button(L("拒绝")) { onRejectClient(req.id) }
                                    .buttonStyle(.prism(.secondary, size: .small))
                                Button(L("允许")) { onApproveClient(req.id) }
                                    .buttonStyle(.prism(.primary, size: .small))
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PrismColors.statusCheckFill, in: RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous))
                    }
                }
            }

            if !model.approvedClients.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("已连接设备"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PrismColors.textSecondary)
                    ForEach(model.approvedClients) { client in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(PrismColors.statusSafeText)
                                .frame(width: 6, height: 6)
                            Text(client.deviceName)
                                .font(.system(size: 11.5))
                                .foregroundStyle(PrismColors.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Button(L("断开")) { onRevokeClient(client.id) }
                                .buttonStyle(.prism(.quiet, size: .small))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(PrismColors.surfaceBase, in: RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous))
                    }
                }
            }

            Spacer(minLength: 4)

            Toggle(
                L("需要安全码确认"),
                isOn: Binding(
                    get: { model.strictSecurity },
                    set: { onToggleStrictSecurity($0) }
                )
            )
            .toggleStyle(.checkbox)
            .font(.system(size: 11.5))
            .foregroundStyle(PrismColors.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    private var composerArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(action: onChooseFiles) {
                    Label(L("发送文件/文件夹"), systemImage: "plus.circle.fill")
                }
                .buttonStyle(.prism(.primary, size: .small))

                Button(action: onSendClipboard) {
                    Label(L("发剪贴板"), systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.prism(.secondary, size: .small))

                if model.isZipping {
                    HStack(spacing: 5) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L("正在打包文件夹…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                }

                Spacer(minLength: 0)

                Button(action: onOpenDownloads) {
                    Label(L("下载目录"), systemImage: "folder")
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }

            HStack(spacing: 8) {
                TextField(L("输入文字或链接，回车发送到手机…"), text: $model.composeText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5))
                    .onSubmit { onSendText() }

                Button(L("发送"), action: onSendText)
                    .buttonStyle(.prism(.secondary, size: .small))
                    .disabled(model.composeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 26)
        .padding(.bottom, 12)
    }

    private func timelineArea(entries: [PhoneTransferEntry]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(entries.isEmpty ? L("传输记录") : L("传输记录（%ld）", entries.count))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PrismColors.textSecondary)
                Spacer(minLength: 0)
                if !entries.isEmpty {
                    Button(L("清空"), action: onClearAll)
                        .buttonStyle(.prism(.quiet, size: .small))
                }
            }

            if entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.left.arrow.right.circle")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(L("拖入文件、文件夹或发送剪贴板即可传给手机"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PrismColors.textSecondary)
                    Text(L("手机扫码后发来的文字、照片和文件也会实时出现在这里"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.textTertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(entries) { entry in
                            entryRow(entry)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func entryRow(_ entry: PhoneTransferEntry) -> some View {
        let iconName: String = {
            if entry.isText { return "text.alignleft" }
            if entry.isImage { return "photo" }
            return "doc.fill"
        }()
        let tint: Color = entry.direction == .incoming ? PrismColors.statusSafeText : PrismColors.actionPrimary

        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.12))
                    .frame(width: 30, height: 30)
                Image(systemName: iconName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(PrismTypography.callout.weight(.medium))
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(entry.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                if entry.direction == .incoming {
                    Button(L("复制")) { onCopyEntry(entry) }
                        .buttonStyle(.prism(.secondary, size: .small))
                    if entry.fileURL != nil {
                        Button(L("打开")) { onOpenEntry(entry) }
                            .buttonStyle(.prism(.secondary, size: .small))
                        Button(L("访达")) { onRevealEntry(entry) }
                            .buttonStyle(.prism(.secondary, size: .small))
                    }
                } else if entry.text != nil {
                    Button(L("复制")) { onCopyEntry(entry) }
                        .buttonStyle(.prism(.quiet, size: .small))
                }
                Button {
                    onRemoveEntry(entry)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.prism(.quiet, size: .small))
                .accessibilityLabel(L("移除"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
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

    private func formattedPIN(_ pin: String) -> String {
        guard pin.count == 6 else { return pin }
        return "\(pin.prefix(3)) \(pin.suffix(3))"
    }

    private var modeSubtitle: String {
        switch model.mode {
        case .offlineQR:
            return L("离线文字二维码（无局域网）")
        case .startingLAN:
            return L("正在启动局域网互传服务…")
        case .lanReady(_, _, _, let pin):
            return pin.isEmpty
                ? L("手机相机扫码即可直连互传")
                : L("扫码后输入安全码并在本机确认")
        case .expired:
            return L("长时间未操作已自动关闭")
        case .error:
            return L("无法启动互传服务")
        }
    }

    private var isQRCollapsibleMode: Bool {
        switch model.mode {
        case .offlineQR, .lanReady: return true
        case .startingLAN, .expired, .error: return false
        }
    }

    @ViewBuilder
    private var qrBox: some View {
        switch model.mode {
        case .offlineQR, .lanReady:
            if model.isQRCollapsed {
                VStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(PrismColors.statusSafeText.opacity(0.14))
                            .frame(width: 44, height: 44)
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(PrismColors.statusSafeText)
                    }
                    VStack(spacing: 3) {
                        Text(!model.approvedClients.isEmpty ? L("设备已连接，二维码已收起") : L("已扫码，二维码已收起"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)
                            .multilineTextAlignment(.center)
                        Text(L("避免屏幕二维码被他人误扫泄露"))
                            .font(.system(size: 11))
                            .foregroundStyle(PrismColors.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    Button {
                        onToggleQRCollapsed(false)
                    } label: {
                        Label(L("显示二维码"), systemImage: "qrcode")
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
                .padding(14)
                .frame(width: 196)
                .frame(minHeight: 164)
                .background(PrismColors.surfaceBase, in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
            } else if let qr = model.qrImage {
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 176, height: 176)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                            .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )
            } else {
                ProgressView()
                    .frame(width: 196, height: 196)
            }
        case .startingLAN:
            VStack(spacing: 10) {
                ProgressView()
                Text(L("正在准备二维码…"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
            }
            .frame(width: 196, height: 196)
            .background(PrismColors.surfaceBase, in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
        case .expired:
            VStack(spacing: 8) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(PrismColors.textTertiary)
                Text(L("连接已超时停用"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(12)
            .frame(width: 196, height: 196)
            .background(PrismColors.surfaceBase, in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
        case .error(let msg):
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(PrismColors.statusCheckText)
                Text(msg)
                    .font(.system(size: 11.5))
                    .foregroundStyle(PrismColors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(12)
            .frame(width: 196, height: 196)
            .background(PrismColors.surfaceBase, in: RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous))
        }
    }
}
