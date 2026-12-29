// SPDX-License-Identifier: MIT

import Foundation
import Network

protocol AISessionGatewayDelegate: AnyObject, Sendable {
    func sessionsGatewayStatus() -> [String: Any]
    func sessionsGatewaySync(quickFlush: Bool, forceFullRescan: Bool) async -> Bool
    func sessionsGatewayDigest(filter: AISessionQueryFilter, quickFlush: Bool) async -> AISessionDigestResponse
    func sessionsGatewayOutline(globalID: String) async -> AISessionOutlineResponse?
    func sessionsGatewayExcerpt(globalID: String, fromTurn: Int, toTurn: Int, maxChars: Int) async -> AISessionExcerptResponse?
    func sessionsGatewayHandoff(globalID: String, lastTurns: Int) async -> String?
}

/// Loopback-only HTTP gateway (`127.0.0.1:11436`) for PrismKit AI Sessions Hub.
final class AISessionGatewayServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.lingcore.winshun.aisessions.gateway", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<Bool>()
    private let lock = NSLock()
    private var listener: NWListener?
    private var cancelSem: DispatchSemaphore?
    private(set) var boundPort: Int = 0
    private(set) var isRunning = false
    private(set) var lastError: String?

    weak var delegate: AISessionGatewayDelegate?
    var onStateChanged: (@Sendable (_ running: Bool, _ port: Int, _ error: String?) -> Void)?

    init() {
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit {
        stop()
    }

    func start(port: Int = AISessionConfig.defaultGatewayPort) throws {
        if port > 0, lock.withLock({ isRunning && boundPort == port && listener != nil }) {
            return
        }
        stop()
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: max(0, min(65535, port)))) else {
            throw NSError(domain: "AISessionGateway", code: -1, userInfo: [NSLocalizedDescriptionKey: L("网关端口无效。")])
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        let created = try NWListener(using: params)
        created.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }

        let readySem = DispatchSemaphore(value: 0)
        let cancelledSem = DispatchSemaphore(value: 0)
        var startupErr: Error?
        let stateLock = NSLock()

        created.stateUpdateHandler = { [weak self] state in
            guard let self else {
                if case .cancelled = state { cancelledSem.signal() }
                if case .failed = state { cancelledSem.signal() }
                return
            }
            switch state {
            case .ready:
                let actual = Int(created.port?.rawValue ?? UInt16(clamping: port))
                let isCurrent = self.lock.withLock { () -> Bool in
                    guard self.listener === created else { return false }
                    self.boundPort = actual
                    self.isRunning = true
                    self.lastError = nil
                    return true
                }
                if isCurrent { self.onStateChanged?(true, actual, nil) }
                readySem.signal()
            case .failed(let err):
                let msg = err.localizedDescription
                let isCurrent = self.lock.withLock { () -> Bool in
                    guard self.listener === created else { return false }
                    self.isRunning = false
                    self.lastError = msg
                    return true
                }
                stateLock.withLock { if startupErr == nil { startupErr = err } }
                if isCurrent { self.onStateChanged?(false, 0, msg) }
                readySem.signal()
                cancelledSem.signal()
            case .cancelled:
                let isCurrent = self.lock.withLock { () -> Bool in
                    guard self.listener === created else { return false }
                    self.isRunning = false
                    self.boundPort = 0
                    return true
                }
                if isCurrent { self.onStateChanged?(false, 0, nil) }
                cancelledSem.signal()
            default:
                break
            }
        }

        lock.withLock {
            self.listener = created
            self.cancelSem = cancelledSem
        }
        created.start(queue: queue)
        _ = readySem.wait(timeout: .now() + 3.0)
        if let err = stateLock.withLock({ startupErr }) {
            stop()
            throw err
        }
    }

    func stop() {
        let (existing, sem) = lock.withLock { () -> (NWListener?, DispatchSemaphore?) in
            let l = listener
            let s = cancelSem
            listener = nil
            cancelSem = nil
            isRunning = false
            boundPort = 0
            return (l, s)
        }
        guard let existing else { return }
        existing.cancel()
        if let sem, DispatchQueue.getSpecific(key: queueKey) != true {
            _ = sem.wait(timeout: .now() + 0.5)
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn: conn, buffer: Data())
    }

    private func receive(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var acc = buffer
            if let data, !data.isEmpty { acc.append(data) }
            if acc.count > 4 * 1024 * 1024 {
                self.sendError(conn: conn, status: 413, message: "Request entity too large")
                return
            }
            if let headerEnd = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerText = String(data: acc[..<headerEnd.lowerBound], encoding: .utf8) ?? ""
                let lines = headerText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                guard let first = lines.first else {
                    self.sendError(conn: conn, status: 400, message: "Malformed HTTP request")
                    return
                }
                let parts = first.split(separator: " ")
                guard parts.count >= 2 else {
                    self.sendError(conn: conn, status: 400, message: "Malformed HTTP request")
                    return
                }
                let method = String(parts[0]).uppercased()
                let rawTarget = String(parts[1])
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    let trimmed = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let colon = trimmed.firstIndex(of: ":") else { continue }
                    headers[trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
                let rawContentLength = headers["content-length"].flatMap { Int($0) }
                if let rawContentLength, rawContentLength < 0 {
                    self.sendError(conn: conn, status: 400, message: "Invalid Content-Length")
                    return
                }
                let contentLength = rawContentLength ?? 0
                if contentLength > 4 * 1024 * 1024 {
                    self.sendError(conn: conn, status: 413, message: "Request entity too large")
                    return
                }
                let bodyStart = headerEnd.upperBound
                if acc.count - bodyStart >= contentLength {
                    Task {
                        await self.route(method: method, rawTarget: rawTarget, headers: headers, conn: conn)
                    }
                    return
                }
            }
            if isComplete || error != nil { conn.cancel(); return }
            self.receive(conn: conn, buffer: acc)
        }
    }

    private func route(method: String, rawTarget: String, headers: [String: String], conn: NWConnection) async {
        guard let delegate else {
            sendError(conn: conn, status: 503, message: "Sessions gateway delegate unavailable")
            return
        }
        // Block cross-origin browser mutation
        if method == "POST", let origin = headers["origin"]?.lowercased(),
           origin.hasPrefix("http://") || origin.hasPrefix("https://") {
            sendError(conn: conn, status: 403, message: "Cross-origin browser request rejected")
            return
        }

        let comps = URLComponents(string: "http://127.0.0.1\(rawTarget)")
        let path = comps?.path ?? rawTarget
        let query = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item -> (String, String)? in
            guard let v = item.value else { return nil }
            return (item.name, v)
        })

        switch (method, path) {
        case ("GET", "/v1/sessions/status"), ("GET", "/health"):
            var payload = delegate.sessionsGatewayStatus()
            payload["ok"] = true
            payload["gatewayPort"] = boundPort
            sendJSONObject(conn: conn, status: 200, object: payload)

        case ("POST", "/v1/sessions/sync"):
            let full = query["full"] == "1" || query["full"]?.lowercased() == "true"
            let ok = await delegate.sessionsGatewaySync(quickFlush: false, forceFullRescan: full)
            sendJSONObject(conn: conn, status: 200, object: ["ok": ok])

        case ("GET", "/v1/sessions/digest"), ("GET", "/v1/sessions/search"):
            let tools = (query["tool"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let filter = AISessionQueryFilter(
                query: query["q"] ?? "",
                nodeID: query["node"],
                tools: tools,
                project: query["project"],
                days: Int(query["days"] ?? "0") ?? 0,
                limit: Int(query["limit"] ?? "20") ?? 20,
                includeTurns: false
            )
            let noFlush = query["no_flush"] == "1" || query["no_flush"]?.lowercased() == "true"
            let digest = await delegate.sessionsGatewayDigest(filter: filter, quickFlush: !noFlush)
            sendEncodable(conn: conn, status: 200, value: digest)

        case ("GET", "/v1/sessions/outline"):
            guard let id = query["id"], !id.isEmpty else {
                sendError(conn: conn, status: 400, message: "Missing required query parameter: id")
                return
            }
            guard let outline = await delegate.sessionsGatewayOutline(globalID: id) else {
                sendError(conn: conn, status: 404, message: "Session not found: \(id)")
                return
            }
            sendEncodable(conn: conn, status: 200, value: outline)

        case ("GET", "/v1/sessions/excerpt"):
            guard let id = query["id"], !id.isEmpty else {
                sendError(conn: conn, status: 400, message: "Missing required query parameter: id")
                return
            }
            let fromTurn = Int(query["from"] ?? "1") ?? 1
            let toTurn = Int(query["to"] ?? String(fromTurn + 3)) ?? (fromTurn + 3)
            let maxChars = Int(query["max_chars"] ?? "6000") ?? 6000
            guard let excerpt = await delegate.sessionsGatewayExcerpt(globalID: id, fromTurn: fromTurn, toTurn: toTurn, maxChars: maxChars) else {
                sendError(conn: conn, status: 404, message: "Session not found: \(id)")
                return
            }
            sendEncodable(conn: conn, status: 200, value: excerpt)

        case ("GET", "/v1/sessions/handoff"):
            guard let id = query["id"], !id.isEmpty else {
                sendError(conn: conn, status: 400, message: "Missing required query parameter: id")
                return
            }
            let lastTurns = Int(query["last_turns"] ?? query["last"] ?? "4") ?? 4
            guard let markdown = await delegate.sessionsGatewayHandoff(globalID: id, lastTurns: lastTurns) else {
                sendError(conn: conn, status: 404, message: "Session not found: \(id)")
                return
            }
            sendJSONObject(conn: conn, status: 200, object: [
                "ok": true,
                "global_id": id,
                "markdown": markdown,
            ])

        default:
            sendError(conn: conn, status: 404, message: "Endpoint not found: \(path)")
        }
    }

    private func sendEncodable<T: Encodable>(conn: NWConnection, status: Int, value: T) {
        let body = (try? JSONEncoder().encode(value)) ?? Data("{}".utf8)
        sendRaw(conn: conn, status: status, contentType: "application/json; charset=utf-8", body: body)
    }

    private func sendJSONObject(conn: NWConnection, status: Int, object: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        sendRaw(conn: conn, status: status, contentType: "application/json; charset=utf-8", body: body)
    }

    private func sendError(conn: NWConnection, status: Int, message: String) {
        sendJSONObject(conn: conn, status: status, object: ["ok": false, "error": message])
    }

    private func sendRaw(conn: NWConnection, status: Int, contentType: String, body: Data) {
        let reason: String = switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 413: "Payload Too Large"
        case 503: "Service Unavailable"
        default: "Status"
        }
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var full = Data(header.utf8)
        full.append(body)
        conn.send(content: full, completion: .contentProcessed { _ in conn.cancel() })
    }
}
