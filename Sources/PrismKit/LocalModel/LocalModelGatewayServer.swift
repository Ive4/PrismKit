// SPDX-License-Identifier: MIT

import Foundation
import Network

// MARK: - Gateway Adapter Protocol

struct LocalGatewaySnapshot: Sendable {
    var config: LocalModelConfig
    var installedModels: [LocalInstalledModel]
    var runningWorkers: [LocalRunningWorker]
    var runtimes: LocalRuntimeStatus
}

protocol LocalGatewayDelegate: AnyObject, Sendable {
    func gatewaySnapshot() -> LocalGatewaySnapshot
    func gatewayAcquireWorker(for model: LocalInstalledModel) async throws -> LocalWorkerLease
    func gatewayReleaseLease(modelID: String, tokensPerSec: Double?)
    func gatewayUnloadAll() -> (count: Int, freedBytes: Int64)
    func gatewayUpdateBinding(role: String, modelID: String) async throws
    func gatewaySyncAlma() async throws
}

// MARK: - Loopback OpenAI-Compatible Gateway Server

final class LocalModelGatewayServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.lingcore.winshun.localmodel.gateway", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<Bool>()
    private let lock = NSLock()
    private let proxySession: URLSession
    private var listener: NWListener?
    private var cancelSem: DispatchSemaphore?
    private(set) var boundPort: Int = 0
    private(set) var isRunning = false
    private(set) var lastError: String?

    weak var delegate: LocalGatewayDelegate?

    var onStateChanged: (@Sendable (_ running: Bool, _ port: Int, _ error: String?) -> Void)?

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = 600
        self.proxySession = URLSession(configuration: cfg)
        self.queue.setSpecific(key: queueKey, value: true)
    }

    deinit {
        stop()
        proxySession.invalidateAndCancel()
    }

    func start(port: Int) throws {
        if port > 0, lock.withLock({ isRunning && boundPort == port && listener != nil }) {
            return
        }
        stop()
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: max(0, min(65535, port)))) else {
            throw NSError(domain: "LocalModelGateway", code: -1, userInfo: [NSLocalizedDescriptionKey: L("网关端口无效。")])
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
                if isCurrent {
                    self.onStateChanged?(true, actual, nil)
                }
                readySem.signal()
            case .failed(let err):
                let msg = err.localizedDescription
                let isCurrent = self.lock.withLock { () -> Bool in
                    guard self.listener === created else { return false }
                    self.isRunning = false
                    self.lastError = msg
                    return true
                }
                stateLock.withLock {
                    if startupErr == nil { startupErr = err }
                }
                if isCurrent {
                    self.onStateChanged?(false, 0, msg)
                }
                readySem.signal()
                cancelledSem.signal()
            case .cancelled:
                let isCurrent = self.lock.withLock { () -> Bool in
                    guard self.listener === created else { return false }
                    self.isRunning = false
                    self.boundPort = 0
                    return true
                }
                if isCurrent {
                    self.onStateChanged?(false, 0, nil)
                }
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

    // MARK: - HTTP Request Parsing & Routing

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveHTTPRequest(conn: conn, buffer: Data())
    }

    private func receiveHTTPRequest(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                conn.cancel()
                return
            }
            var acc = buffer
            if let data, !data.isEmpty {
                acc.append(data)
            }
            if acc.count > 16 * 1024 * 1024 {
                self.sendJSONError(conn: conn, status: 413, message: "Request entity too large", type: "invalid_request_error")
                return
            }

            if let headerEnd = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerBytes = acc[..<headerEnd.lowerBound]
                guard let parsed = Self.parseRequestHeader(headerBytes) else {
                    self.sendJSONError(conn: conn, status: 400, message: "Malformed HTTP request", type: "invalid_request_error")
                    return
                }
                let bodyStart = headerEnd.upperBound
                let contentLength = parsed.contentLength ?? 0
                if acc.count - bodyStart >= contentLength {
                    let body = Data(acc[bodyStart..<(bodyStart + contentLength)])
                    Task {
                        await self.route(request: parsed, body: body, conn: conn)
                    }
                    return
                }
            }

            if isComplete || error != nil {
                conn.cancel()
                return
            }
            self.receiveHTTPRequest(conn: conn, buffer: acc)
        }
    }

    private func route(request: ParsedGatewayRequest, body: Data, conn: NWConnection) async {
        guard let delegate else {
            sendJSONError(conn: conn, status: 503, message: "Gateway delegate unavailable", type: "server_error")
            return
        }

        // Security guard: block drive-by browser CSRF against localhost mutating admin endpoints
        if Self.isMutatingAdminRoute(method: request.method, path: request.path),
           Self.isBrowserOrigin(request.headers["origin"]) {
            sendJSONError(conn: conn, status: 403, message: "Cross-origin browser request rejected", type: "permission_error")
            return
        }

        switch (request.method, request.path) {
        case ("GET", "/health"):
            let snap = delegate.gatewaySnapshot()
            let payload: [String: Any] = [
                "ok": true,
                "status": "ok",
                "gatewayPort": boundPort,
                "runningCount": snap.runningWorkers.count,
            ]
            sendJSONObject(conn: conn, status: 200, object: payload)

        case ("GET", "/v1/status"):
            let snap = delegate.gatewaySnapshot()
            sendJSONObject(conn: conn, status: 200, object: Self.buildStatusPayload(snapshot: snap, boundPort: boundPort))

        case ("GET", "/v1/models"), ("GET", "/models"):
            let snap = delegate.gatewaySnapshot()
            sendJSONObject(conn: conn, status: 200, object: Self.buildModelsListPayload(snapshot: snap))

        case ("POST", "/v1/workers/unload"):
            let result = delegate.gatewayUnloadAll()
            sendJSONObject(conn: conn, status: 200, object: [
                "ok": true,
                "unloadedCount": result.count,
                "freedBytes": result.freedBytes,
            ])

        case ("POST", "/v1/alma/sync"):
            do {
                try await delegate.gatewaySyncAlma()
                sendJSONObject(conn: conn, status: 200, object: ["ok": true])
            } catch {
                sendJSONError(conn: conn, status: 502, message: error.localizedDescription, type: "server_error")
            }

        case ("POST", "/v1/bindings"):
            guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let role = json["role"] as? String,
                  (role == "tool" || role == "vision"),
                  let modelID = json["modelId"] as? String else {
                sendJSONError(conn: conn, status: 400, message: "Expected { role: 'tool' | 'vision', modelId: string }", type: "invalid_request_error")
                return
            }
            do {
                try await delegate.gatewayUpdateBinding(role: role, modelID: modelID)
                sendJSONObject(conn: conn, status: 200, object: ["ok": true, "role": role, "modelId": modelID])
            } catch {
                sendJSONError(conn: conn, status: 400, message: error.localizedDescription, type: "invalid_request_error")
            }

        case ("POST", "/v1/chat/completions"), ("POST", "/chat/completions"), ("POST", "/v1/completions"):
            await handleCompletionProxy(path: request.path, body: body, conn: conn, delegate: delegate)

        default:
            sendJSONError(conn: conn, status: 404, message: "Endpoint not found: \(request.path)", type: "invalid_request_error")
        }
    }

    // MARK: - OpenAI Completion Routing & Streaming Proxy

    private func handleCompletionProxy(
        path: String,
        body: Data,
        conn: NWConnection,
        delegate: LocalGatewayDelegate
    ) async {
        guard var payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            sendJSONError(conn: conn, status: 400, message: "Invalid JSON body", type: "invalid_request_error")
            return
        }

        let snap = delegate.gatewaySnapshot()
        let requestedModel = (payload["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isToolAlias = requestedModel == LocalModelConfig.toolAlias
        let isVisionAlias = requestedModel == LocalModelConfig.visionAlias

        guard let targetModel = Self.resolveTargetModel(requestedModel: requestedModel, snapshot: snap) else {
            if isToolAlias {
                sendJSONError(
                    conn: conn,
                    status: 404,
                    message: "No local tool model selected yet. Please choose a model in PrismKit > Local Models.",
                    type: "model_not_found"
                )
            } else if isVisionAlias {
                sendJSONError(
                    conn: conn,
                    status: 404,
                    message: "No local vision model selected yet. Please choose a vision model in PrismKit > Local Models.",
                    type: "model_not_found"
                )
            } else {
                sendJSONError(
                    conn: conn,
                    status: 404,
                    message: "Model not found: \(requestedModel)",
                    type: "model_not_found"
                )
            }
            return
        }

        let isStream = (payload["stream"] as? Bool) == true
        let isActiveToolModel = !snap.config.activeToolModelID.isEmpty
            && LocalModelConfig.normalizeModelID(targetModel.id) == LocalModelConfig.normalizeModelID(snap.config.activeToolModelID)
        let applyNoThink = Self.shouldDisableThinking(
            payload: payload,
            isToolAlias: isToolAlias,
            isActiveToolModel: isActiveToolModel,
            config: snap.config
        )
        if applyNoThink {
            payload = Self.injectDisableThinking(into: payload)
        }

        let lease: LocalWorkerLease
        do {
            lease = try await delegate.gatewayAcquireWorker(for: targetModel)
        } catch {
            sendJSONError(conn: conn, status: 503, message: error.localizedDescription, type: "server_error")
            return
        }

        var measuredTPS: Double?
        defer {
            delegate.gatewayReleaseLease(modelID: targetModel.id, tokensPerSec: measuredTPS)
        }

        payload["model"] = lease.upstreamModelID
        guard let upstreamBody = try? JSONSerialization.data(withJSONObject: payload) else {
            sendJSONError(conn: conn, status: 500, message: "Failed to encode upstream payload", type: "server_error")
            return
        }

        let normalizedPath = path.hasPrefix("/v1/") ? path : "/v1\(path)"
        guard let upstreamURL = URL(string: "http://127.0.0.1:\(lease.worker.port)\(normalizedPath)") else {
            sendJSONError(conn: conn, status: 500, message: "Invalid upstream URL", type: "server_error")
            return
        }

        var upstreamReq = URLRequest(url: upstreamURL)
        upstreamReq.httpMethod = "POST"
        upstreamReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        upstreamReq.httpBody = upstreamBody

        let requestStart = CFAbsoluteTimeGetCurrent()

        if isStream {
            do {
                let (bytes, response) = try await proxySession.bytes(for: upstreamReq)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                let contentType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "text/event-stream; charset=utf-8"

                let header = "HTTP/1.1 \(status) \(Self.reasonPhrase(status))\r\nContent-Type: \(contentType)\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
                await sendRaw(conn: conn, data: Data(header.utf8), closeAfter: false)

                var chunk = Data()
                var totalBytes = 0
                for try await byte in bytes {
                    chunk.append(byte)
                    totalBytes += 1
                    if chunk.count >= 128 || byte == 0x0A {
                        await sendRaw(conn: conn, data: chunk, closeAfter: false)
                        chunk.removeAll(keepingCapacity: true)
                    }
                }
                if !chunk.isEmpty {
                    await sendRaw(conn: conn, data: chunk, closeAfter: false)
                }
                let elapsed = max(0.01, CFAbsoluteTimeGetCurrent() - requestStart)
                if totalBytes > 0 {
                    // Rough estimate for status bar display when streaming omits usage chunk
                    measuredTPS = max(1.0, Double(totalBytes) / 16.0 / elapsed)
                }
                conn.cancel()
            } catch {
                sendJSONError(conn: conn, status: 502, message: "Upstream stream failed: \(error.localizedDescription)", type: "server_error")
            }
            return
        }

        do {
            let (respData, response) = try await proxySession.data(for: upstreamReq)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            let elapsed = max(0.001, CFAbsoluteTimeGetCurrent() - requestStart)

            var finalData = respData
            if status == 200, applyNoThink {
                finalData = Self.stripLeadingThinkBlocks(inOpenAIResponseData: respData)
            }
            if let obj = try? JSONSerialization.jsonObject(with: finalData) as? [String: Any],
               let usage = obj["usage"] as? [String: Any],
               let completionTokens = usage["completion_tokens"] as? Int,
               completionTokens > 0 {
                measuredTPS = Double(completionTokens) / elapsed
            }
            sendRawResponse(conn: conn, status: status, contentType: "application/json; charset=utf-8", body: finalData)
        } catch {
            sendJSONError(conn: conn, status: 502, message: "Upstream request failed: \(error.localizedDescription)", type: "server_error")
        }
    }

    // MARK: - Pure Static Helpers (Unit-Testable)

    static func isMutatingAdminRoute(method: String, path: String) -> Bool {
        method == "POST" && (path == "/v1/workers/unload" || path == "/v1/bindings" || path == "/v1/alma/sync")
    }

    static func isBrowserOrigin(_ origin: String?) -> Bool {
        guard let origin = origin?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !origin.isEmpty else { return false }
        return origin.hasPrefix("http://") || origin.hasPrefix("https://")
    }

    static func resolveTargetModel(requestedModel: String, snapshot: LocalGatewaySnapshot) -> LocalInstalledModel? {
        let enabledModels = snapshot.installedModels.filter(\.enabled)
        if requestedModel == LocalModelConfig.toolAlias {
            let targetID = LocalModelConfig.normalizeModelID(snapshot.config.activeToolModelID)
            guard !targetID.isEmpty else { return nil }
            return enabledModels.first { LocalModelConfig.normalizeModelID($0.id) == targetID }
        }
        if requestedModel == LocalModelConfig.visionAlias {
            let targetID = LocalModelConfig.normalizeModelID(snapshot.config.activeVisionModelID)
            guard !targetID.isEmpty else { return nil }
            return enabledModels.first { LocalModelConfig.normalizeModelID($0.id) == targetID }
        }
        let normalizedRequested = LocalModelConfig.normalizeModelID(requestedModel)
        return enabledModels.first {
            LocalModelConfig.normalizeModelID($0.id) == normalizedRequested || $0.displayName == requestedModel
        }
    }

    static func shouldDisableThinking(
        payload: [String: Any],
        isToolAlias: Bool,
        isActiveToolModel: Bool = false,
        config: LocalModelConfig
    ) -> Bool {
        guard config.disableThinkingForToolAlias else { return false }
        if isToolAlias { return true }
        if let explicit = payload["enable_thinking"] as? Bool {
            return !explicit
        }
        let disableTokens: Set<String> = ["none", "minimal", "low", "least", "off", "disabled", "false", "0"]
        let effort = (payload["reasoning_effort"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let effort, disableTokens.contains(effort) {
            return true
        }
        if let thinking = payload["thinking"] as? [String: Any],
           let type = (thinking["type"] as? String)?.lowercased(),
           type == "disabled" {
            return true
        }
        if let reasoningBool = payload["reasoning"] as? Bool, !reasoningBool {
            return true
        }
        if let reasoningDict = payload["reasoning"] as? [String: Any],
           let reasoningEffort = (reasoningDict["effort"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           disableTokens.contains(reasoningEffort) {
            return true
        }
        if isActiveToolModel {
            if let effort, effort == "high" || effort == "max" {
                return false
            }
            return true
        }
        return false
    }

    static func injectDisableThinking(into payload: [String: Any]) -> [String: Any] {
        var next = payload
        next["enable_thinking"] = false
        var kwargs = (next["chat_template_kwargs"] as? [String: Any]) ?? [:]
        if kwargs["enable_thinking"] == nil {
            kwargs["enable_thinking"] = false
        }
        next["chat_template_kwargs"] = kwargs
        next.removeValue(forKey: "reasoning_effort")
        next.removeValue(forKey: "reasoning")
        next.removeValue(forKey: "thinking")
        return next
    }

    static func stripLeadingThinkBlocks(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"^\s*<think>[\s\S]*?</think>\s*"#, options: [.caseInsensitive]) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        let stripped = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : stripped
    }

    static func stripLeadingThinkBlocks(inOpenAIResponseData data: Data) -> Data {
        guard var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var choices = obj["choices"] as? [[String: Any]] else {
            return data
        }
        var mutated = false
        for i in choices.indices {
            if var message = choices[i]["message"] as? [String: Any],
               let content = message["content"] as? String {
                let cleaned = stripLeadingThinkBlocks(in: content)
                if cleaned != content {
                    message["content"] = cleaned
                    choices[i]["message"] = message
                    mutated = true
                }
            }
        }
        guard mutated else { return data }
        obj["choices"] = choices
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? data
    }

    static func buildModelsListPayload(snapshot: LocalGatewaySnapshot) -> [String: Any] {
        let now = Int(Date().timeIntervalSince1970)
        var data: [[String: Any]] = []
        let enabled = snapshot.installedModels.filter(\.enabled)
        if !snapshot.config.activeToolModelID.isEmpty,
           enabled.contains(where: { $0.id == snapshot.config.activeToolModelID }) {
            data.append(["id": LocalModelConfig.toolAlias, "object": "model", "created": now, "owned_by": "prismkit-local"])
        }
        if !snapshot.config.activeVisionModelID.isEmpty,
           enabled.contains(where: { $0.id == snapshot.config.activeVisionModelID }) {
            data.append(["id": LocalModelConfig.visionAlias, "object": "model", "created": now, "owned_by": "prismkit-local"])
        }
        for model in enabled {
            data.append(["id": model.id, "object": "model", "created": now, "owned_by": model.backend.rawValue])
        }
        return ["object": "list", "data": data]
    }

    static func buildStatusPayload(snapshot: LocalGatewaySnapshot, boundPort: Int) -> [String: Any] {
        let toolModel = snapshot.installedModels.first { $0.id == snapshot.config.activeToolModelID }
        let visionModel = snapshot.installedModels.first { $0.id == snapshot.config.activeVisionModelID }
        let now = Date()

        let workersArray: [[String: Any]] = snapshot.runningWorkers.map { w in
            var row: [String: Any] = [
                "modelId": w.modelID,
                "displayName": w.displayName,
                "backend": w.backend.rawValue,
                "engineLabel": w.engineLabel,
                "pid": w.pid,
                "port": w.port,
                "rssBytes": w.rssBytes,
                "contextLength": w.contextLength,
                "activeRequests": w.activeRequests,
                "idleRemainingSeconds": w.remainingIdleSeconds(now: now, timeoutSeconds: snapshot.config.idleTimeoutSeconds),
            ]
            if let tps = w.lastTokensPerSec {
                row["lastTokensPerSec"] = tps
            }
            return row
        }

        let modelsArray: [[String: Any]] = snapshot.installedModels.map { m in
            [
                "id": m.id,
                "displayName": m.displayName,
                "shortName": m.shortBadgeName,
                "backend": m.backend.rawValue,
                "sizeBytes": m.sizeBytes,
                "supportsVision": m.supportsVision,
                "supportsTools": m.supportsTools,
                "capabilities": m.effectiveCapabilities.map(\.rawValue),
                "density": m.architectureDensity.rawValue,
                "enabled": m.enabled,
            ]
        }

        return [
            "ok": true,
            "gatewayPort": boundPort,
            "activeToolModelId": snapshot.config.activeToolModelID,
            "activeToolModelName": toolModel?.displayName ?? "",
            "activeToolModelShortName": toolModel?.shortBadgeName ?? "",
            "activeVisionModelId": snapshot.config.activeVisionModelID,
            "activeVisionModelName": visionModel?.displayName ?? "",
            "idleUnloadEnabled": snapshot.config.idleUnloadEnabled,
            "idleTimeoutSeconds": snapshot.config.idleTimeoutSeconds,
            "runningWorkers": workersArray,
            "installedModels": modelsArray,
            "runtimes": [
                "hasLlamaCpp": snapshot.runtimes.hasLlamaCpp,
                "hasMLX": snapshot.runtimes.hasMLX,
                "mlxEngineLabel": snapshot.runtimes.mlxEngineLabel ?? "",
            ],
        ]
    }

    // MARK: - HTTP Wire Helpers

    private struct ParsedGatewayRequest {
        let method: String
        let path: String
        let headers: [String: String]
        var contentLength: Int? {
            guard let raw = headers["content-length"] else { return nil }
            return Int(raw.trimmingCharacters(in: .whitespaces))
        }
    }

    private static func parseRequestHeader(_ data: Data.SubSequence) -> ParsedGatewayRequest? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = lines.first, !first.isEmpty else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let trimmed = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }
        return ParsedGatewayRequest(method: method, path: path, headers: headers)
    }

    private func sendJSONObject(conn: NWConnection, status: Int, object: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        sendRawResponse(conn: conn, status: status, contentType: "application/json; charset=utf-8", body: body)
    }

    private func sendJSONError(conn: NWConnection, status: Int, message: String, type: String) {
        let obj: [String: Any] = [
            "error": [
                "message": message,
                "type": type,
            ]
        ]
        sendJSONObject(conn: conn, status: status, object: obj)
    }

    private func sendRawResponse(conn: NWConnection, status: Int, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status) \(Self.reasonPhrase(status))\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var full = Data(header.utf8)
        full.append(body)
        conn.send(content: full, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private func sendRaw(conn: NWConnection, data: Data, closeAfter: Bool) async {
        await withCheckedContinuation { continuation in
            conn.send(content: data, completion: .contentProcessed { _ in
                if closeAfter { conn.cancel() }
                continuation.resume()
            })
        }
    }

    private static func reasonPhrase(_ code: Int) -> String {
        switch code {
        case 200: "OK"
        case 201: "Created"
        case 204: "No Content"
        case 400: "Bad Request"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 413: "Payload Too Large"
        case 502: "Bad Gateway"
        case 503: "Service Unavailable"
        default: "Status"
        }
    }
}
