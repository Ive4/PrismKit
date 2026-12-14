// SPDX-License-Identifier: MIT

import AppKit
import CoreImage
import Darwin
import Foundation
import Network
import Security
import SwiftUI
import UniformTypeIdentifiers

/// 扫码传手机：短文本直接生成离线二维码；图片、文件或长文本按需启动一次性局域网 HTTP 临时页并展示二维码。
enum ClipboardPhoneShare {
    static let maxOfflineQRUTF8Bytes = 1200
    static let autoStopInterval: TimeInterval = 300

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

    static func stopAll() {
        controller.stopAll()
    }
}

// MARK: - 局域网临时 HTTP 服务

private enum PhoneSharePayload {
    case text(String)
    case data(Data, filename: String, mimeType: String)
    case file(URL, filename: String, mimeType: String, byteCount: Int64)

    var isImage: Bool {
        switch self {
        case .text: return false
        case .data(_, _, let mime), .file(_, _, let mime, _):
            return mime.hasPrefix("image/")
        }
    }

    var displayName: String {
        switch self {
        case .text: return L("文本片段")
        case .data(_, let filename, _), .file(_, let filename, _, _): return filename
        }
    }

    var byteCount: Int64 {
        switch self {
        case .text(let s): return Int64(s.utf8.count)
        case .data(let d, _, _): return Int64(d.count)
        case .file(_, _, _, let count): return count
        }
    }
}

private final class PhoneShareHTTPServer {
    let token: String
    private let payload: PhoneSharePayload
    private let queue = DispatchQueue(label: "PrismKit.PhoneShareHTTP", qos: .userInitiated)
    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    private var stopped = false

    init(payload: PhoneSharePayload, token: String = ClipboardPhoneShare.makeRandomToken()) {
        self.payload = payload
        self.token = token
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
        for connection in activeConnections.values {
            connection.cancel()
        }
        activeConnections.removeAll()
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
                let headerData = accumulated[..<headerEnd.upperBound]
                self.handleHTTPHeader(headerData, on: connection)
                return
            }
            if isComplete {
                self.sendSimpleError(400, reason: "Bad Request", on: connection)
                return
            }
            self.readRequest(from: connection, buffer: accumulated)
        }
    }

    private func handleHTTPHeader(_ headerData: Data, on connection: NWConnection) {
        guard let headerText = String(data: headerData, encoding: .utf8),
              let firstLine = headerText.split(whereSeparator: \.isNewline).first else {
            sendSimpleError(400, reason: "Bad Request", on: connection)
            return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendSimpleError(400, reason: "Bad Request", on: connection)
            return
        }
        let method = String(parts[0]).uppercased()
        guard method == "GET" || method == "HEAD" else {
            sendSimpleError(405, reason: "Method Not Allowed", on: connection)
            return
        }
        let isHead = method == "HEAD"
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        let basePath = "/\(token)"
        if path == basePath || path == "\(basePath)/" {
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

        if path == "\(basePath)/raw" && payload.isImage {
            servePayload(asAttachment: false, headOnly: isHead, on: connection)
            return
        }

        if path == "\(basePath)/download" {
            servePayload(asAttachment: true, headOnly: isHead, on: connection)
            return
        }

        sendSimpleError(404, reason: "Not Found", on: connection)
    }

    private func servePayload(asAttachment: Bool, headOnly: Bool, on connection: NWConnection) {
        switch payload {
        case .text(let string):
            let data = Data(string.utf8)
            let disposition = asAttachment ? makeContentDisposition(filename: "clipboard.txt") : nil
            sendBytes(
                data,
                contentType: "text/plain; charset=utf-8",
                contentDisposition: disposition,
                headOnly: headOnly,
                on: connection
            )
        case .data(let data, let filename, let mimeType):
            let disposition = asAttachment ? makeContentDisposition(filename: filename) : nil
            sendBytes(
                data,
                contentType: mimeType,
                contentDisposition: disposition,
                headOnly: headOnly,
                on: connection
            )
        case .file(let url, let filename, let mimeType, let byteCount):
            let disposition = asAttachment ? makeContentDisposition(filename: filename) : nil
            sendFile(
                at: url,
                byteCount: byteCount,
                contentType: mimeType,
                contentDisposition: disposition,
                headOnly: headOnly,
                on: connection
            )
        }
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

    private func sendFile(
        at url: URL,
        byteCount: Int64,
        contentType: String,
        contentDisposition: String?,
        headOnly: Bool,
        on connection: NWConnection
    ) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            sendSimpleError(404, reason: "Not Found", on: connection)
            return
        }
        let actualLength = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? byteCount
        var header = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(actualLength)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n"
        if let contentDisposition {
            header += "Content-Disposition: \(contentDisposition)\r\n"
        }
        header += "\r\n"

        if headOnly {
            try? handle.close()
            connection.send(content: Data(header.utf8), isComplete: true, completion: .contentProcessed { [weak self] _ in
                self?.finish(connection)
            })
            return
        }

        connection.send(content: Data(header.utf8), isComplete: false, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil, !self.stopped else {
                try? handle.close()
                self?.finish(connection)
                return
            }
            self.streamNextChunk(handle: handle, remaining: actualLength, on: connection)
        })
    }

    private func streamNextChunk(handle: FileHandle, remaining: Int64, on connection: NWConnection) {
        guard !stopped else {
            try? handle.close()
            finish(connection)
            return
        }
        let chunkSize = min(65_536, max(0, Int(remaining)))
        guard chunkSize > 0,
              let chunk = try? handle.read(upToCount: chunkSize),
              !chunk.isEmpty else {
            try? handle.close()
            connection.send(content: nil, isComplete: true, completion: .contentProcessed { [weak self] _ in
                self?.finish(connection)
            })
            return
        }
        let nextRemaining = remaining - Int64(chunk.count)
        let done = nextRemaining <= 0
        connection.send(content: chunk, isComplete: done, completion: .contentProcessed { [weak self] error in
            if done || error != nil {
                try? handle.close()
                self?.finish(connection)
            } else {
                self?.streamNextChunk(handle: handle, remaining: nextRemaining, on: connection)
            }
        })
    }

    private func finish(_ connection: NWConnection) {
        activeConnections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    private func makeContentDisposition(filename: String) -> String {
        let asciiScalars = filename.unicodeScalars.map { scalar -> String in
            if scalar.value >= 0x20 && scalar.value < 0x7F && scalar != "\"" && scalar != "\\" {
                return String(scalar)
            }
            return "_"
        }.joined()
        let fallback = asciiScalars.isEmpty ? "download" : asciiScalars
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = filename.addingPercentEncoding(withAllowedCharacters: allowed) ?? fallback
        return "attachment; filename=\"\(fallback)\"; filename*=UTF-8''\(encoded)"
    }

    private func renderHTMLPage() -> String {
        let titleText = escapeHTML(L("扫码传手机"))
        let subtitleText = escapeHTML(L("来自 PrismKit 局域网临时分享"))
        let copyText = escapeHTML(L("复制全部文字"))
        let copiedText = escapeHTML(L("已复制到手机剪贴板"))
        let copyFailedText = escapeHTML(L("请长按上方文字手动全选复制"))
        let downloadText = escapeHTML(L("下载文件"))
        let downloadTxtText = escapeHTML(L("下载 TXT"))
        let saveImageText = escapeHTML(L("保存图片"))

        let bodyContent: String
        switch payload {
        case .text(let text):
            let escaped = escapeHTML(text)
            let bytes = escapeHTML(ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file))
            bodyContent = """
            <div class="meta">\(bytes)</div>
            <pre id="text-content" class="text-box">\(escaped)</pre>
            <div class="actions">
              <button class="btn primary" onclick="copyText()">\(copyText)</button>
              <a class="btn secondary" href="/\(token)/download">\(downloadTxtText)</a>
            </div>
            <div id="copy-status" class="status"></div>
            <script>
            function copyText() {
              var el = document.getElementById('text-content');
              var text = el.innerText || el.textContent || '';
              var status = document.getElementById('copy-status');
              if (navigator.clipboard && window.isSecureContext) {
                navigator.clipboard.writeText(text).then(function() {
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
                status.textContent = ok ? '\(escapeJS(copiedText))' : '\(escapeJS(copyFailedText))';
              } catch (e) {
                status.textContent = '\(escapeJS(copyFailedText))';
              }
              document.body.removeChild(ta);
            }
            </script>
            """
        case .data(_, let filename, _), .file(_, let filename, _, _):
            let safeName = escapeHTML(filename)
            let sizeStr = escapeHTML(ByteCountFormatter.string(fromByteCount: payload.byteCount, countStyle: .file))
            let previewBlock = payload.isImage
                ? "<div class=\"image-wrap\"><img src=\"/\(token)/raw\" alt=\"\(safeName)\"/></div>"
                : ""
            let buttonLabel = payload.isImage ? saveImageText : downloadText
            bodyContent = """
            <div class="file-name">\(safeName)</div>
            <div class="meta">\(sizeStr)</div>
            \(previewBlock)
            <div class="actions">
              <a class="btn primary" href="/\(token)/download">\(buttonLabel)</a>
            </div>
            """
        }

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
            margin: 0; padding: 20px 16px 36px;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            background: #f5f6f8; color: #111827;
          }
          @media (prefers-color-scheme: dark) {
            body { background: #111317; color: #f3f4f6; }
            .card { background: #1c1f26 !important; border-color: rgba(255,255,255,0.08) !important; }
            .text-box { background: #14171d !important; border-color: rgba(255,255,255,0.1) !important; color: #e5e7eb !important; }
            .btn.secondary { background: #272b35 !important; color: #e5e7eb !important; }
          }
          .card {
            max-width: 680px; margin: 0 auto; background: #fff;
            border: 1px solid rgba(0,0,0,0.07); border-radius: 16px;
            padding: 18px; box-shadow: 0 6px 24px rgba(0,0,0,0.06);
          }
          h1 { margin: 0 0 4px; font-size: 19px; font-weight: 650; }
          .sub { font-size: 13px; color: #6b7280; margin-bottom: 14px; }
          .file-name { font-size: 16px; font-weight: 600; word-break: break-all; margin-bottom: 4px; }
          .meta { font-size: 12.5px; color: #6b7280; margin-bottom: 12px; }
          .text-box {
            margin: 0 0 14px; padding: 12px; border-radius: 10px;
            background: #f8fafc; border: 1px solid rgba(0,0,0,0.08);
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 13.5px; line-height: 1.5; white-space: pre-wrap; word-break: break-word;
            max-height: 55vh; overflow: auto; user-select: all; -webkit-user-select: all;
          }
          .image-wrap { text-align: center; margin-bottom: 14px; }
          .image-wrap img { max-width: 100%; max-height: 58vh; border-radius: 10px; object-fit: contain; }
          .actions { display: flex; flex-wrap: wrap; gap: 10px; }
          .btn {
            flex: 1 1 140px; display: inline-flex; align-items: center; justify-content: center;
            height: 44px; padding: 0 16px; border-radius: 10px; border: none;
            font-size: 15px; font-weight: 600; text-decoration: none; cursor: pointer;
          }
          .btn.primary { background: #2563eb; color: #fff; }
          .btn.secondary { background: #e5e7eb; color: #111827; }
          .status { margin-top: 10px; font-size: 13px; color: #10b981; min-height: 18px; }
        </style>
        </head>
        <body>
          <div class="card">
            <h1>\(titleText)</h1>
            <div class="sub">\(subtitleText)</div>
            \(bodyContent)
          </div>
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

@MainActor
private final class PhoneShareViewModel: ObservableObject {
    enum Mode: Equatable {
        case offlineQR
        case startingLAN
        case lanReady(port: UInt16, token: String)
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
    @Published var copiedToast = false

    var currentShareURL: String? {
        guard case .lanReady(let port, let token) = mode,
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
        case text(String)
        case imageData(Data, String)
        case fileURL(URL)
    }

    func show(text: String) {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else {
            NSSound.beep()
            return
        }
        stopServerOnly()
        lastSource = .text(text)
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
        case .text(let text): show(text: text)
        case .imageData(let data, let name): show(imageData: data, filename: name)
        case .fileURL(let url): show(fileURL: url)
        }
    }

    private func startLANServer(payload: PhoneSharePayload) {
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
        self.server = server
        server.start { [weak self, weak server] result in
            guard let self, let server, self.server === server else { return }
            switch result {
            case .success(let port):
                self.viewModel.mode = .lanReady(port: port, token: server.token)
                self.viewModel.refreshQR(offlinePayload: nil)
                self.scheduleAutoStop()
            case .failure(let error):
                self.viewModel.mode = .error(L("局域网服务启动失败：%@", error.localizedDescription))
                self.viewModel.refreshQR(offlinePayload: nil)
                self.stopServerOnly()
            }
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
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        created.title = viewModel.title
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
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text(modeSubtitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(model.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            qrBox

            if case .lanReady = model.mode {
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
                if let url = model.currentShareURL {
                    Text(url)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            HStack(spacing: 8) {
                if model.mode == .offlineQR && model.canSwitchToLAN {
                    Button(L("局域网网页模式"), action: onSwitchToLAN)
                        .controlSize(.regular)
                }
                if case .lanReady = model.mode {
                    Button(model.copiedToast ? L("已复制链接") : L("复制链接"), action: onCopyURL)
                        .controlSize(.regular)
                }
                if case .expired = model.mode {
                    Button(L("重新开启"), action: onRetry)
                        .buttonStyle(.borderedProminent)
                }
                Spacer(minLength: 0)
                Button(L("关闭"), action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 320)
    }

    private var modeSubtitle: String {
        switch model.mode {
        case .offlineQR:
            return L("手机相机扫码即可读取内容（无需联网）")
        case .startingLAN:
            return L("正在启动局域网临时传输…")
        case .lanReady:
            return L("手机与本机连同一 Wi-Fi 后扫码（5 分钟自动停止）")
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
                    .frame(width: 210, height: 210)
                    .padding(12)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                    )
            } else {
                ProgressView()
                    .frame(width: 234, height: 234)
            }
        case .startingLAN:
            VStack(spacing: 10) {
                ProgressView()
                Text(L("正在准备二维码…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 234, height: 234)
        case .expired:
            VStack(spacing: 10) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.secondary)
                Text(L("为保护隐私，临时链接 5 分钟后自动停用"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(width: 234, height: 234)
        case .error(let msg):
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.orange)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(12)
            .frame(width: 234, height: 234)
        }
    }
}
