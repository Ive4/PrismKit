// SPDX-License-Identifier: MIT

import Compression
import CryptoKit
import Darwin
import Foundation
import Network
import Security

// MARK: - PrismSessionSync v1 Crypto & Pairing URI Helpers

struct ParsedPairingURI: Equatable, Sendable {
    var hostPort: String
    var nodeID: String?
    var nodeName: String?
    var platform: String?
    var fingerprint: String?
    var code: String?
}

struct PrismNodeIdentity: Codable, Equatable, Sendable {
    var nodeID: String
    var nodeName: String
    var platform: String
    var privateKeyBase64: String
    var publicKeyBase64: String
    var fingerprint: String

    func signingKey() throws -> Curve25519.Signing.PrivateKey {
        guard let raw = Data(base64Encoded: privateKeyBase64) else {
            throw NSError(domain: "PrismSessionSync", code: -10, userInfo: [NSLocalizedDescriptionKey: "Invalid private key encoding"])
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    }

    static func generate(nodeName: String = AISessionAdapters.defaultLocalNodeName(), platform: String = "macos") -> PrismNodeIdentity {
        let priv = Curve25519.Signing.PrivateKey()
        let pubRaw = priv.publicKey.rawRepresentation
        let fp = PrismSessionCrypto.fingerprint(for: pubRaw)
        return PrismNodeIdentity(
            nodeID: fp,
            nodeName: nodeName,
            platform: platform,
            privateKeyBase64: priv.rawRepresentation.base64EncodedString(),
            publicKeyBase64: pubRaw.base64EncodedString(),
            fingerprint: fp
        )
    }

    static func loadOrCreate(at url: URL, nodeName: String = AISessionAdapters.defaultLocalNodeName(), platform: String = "macos") throws -> PrismNodeIdentity {
        if let data = try? Data(contentsOf: url),
           let identity = try? JSONDecoder().decode(PrismNodeIdentity.self, from: data),
           !identity.privateKeyBase64.isEmpty,
           !identity.publicKeyBase64.isEmpty {
            return identity
        }
        let created = generate(nodeName: nodeName, platform: platform)
        let data = try JSONEncoder().encode(created)
        try PrismSessionCrypto.writeSecureFile(data, to: url)
        return created
    }
}

struct PrismAuthorizedMaster: Codable, Equatable, Sendable {
    var masterID: String
    var masterName: String
    var masterPubKeyBase64: String
    var authorizedAtMs: Int64
}

struct PrismPairTicket: Codable, Equatable, Sendable {
    var code: String
    var createdAtMs: Int64
    var expiresAtMs: Int64
    var failedAttempts: Int
}

enum PrismSessionCrypto {
    static let protocolVersion = 1
    static let pairTicketTTLMs: Int64 = 300_000
    static let maxPairFailures = 5
    static let pairTimestampSkewMs: Int64 = 120_000
    static let requestTimestampSkewMs: Int64 = 60_000
    static let nonceTTLMs: Int64 = 120_000

    /// `hexLower(SHA256(raw32Bytes)[0..<16])` (32 lowercase hex chars).
    static func fingerprint(for publicKey: Curve25519.Signing.PublicKey) -> String {
        fingerprint(for: publicKey.rawRepresentation)
    }

    static func fingerprint(for rawPublicKey32Bytes: Data) -> String {
        let digest = SHA256.hash(data: rawPublicKey32Bytes)
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func pairMessage(nodeID: String, code: String, timestampMs: Int64) -> Data {
        Data("prism-pair:v1:\(nodeID):\(code):\(timestampMs)".utf8)
    }

    static func pairedAckMessage(masterID: String, code: String, timestampMs: Int64) -> Data {
        Data("prism-paired:v1:\(masterID):\(code):\(timestampMs)".utf8)
    }

    static func requestCanonicalString(method: String, requestTarget: String, timestampMs: String, nonce: String) -> String {
        "prism-auth:v1\n\(method.uppercased())\n\(requestTarget)\n\(timestampMs)\n\(nonce)"
    }

    static func sign(privateKey: Curve25519.Signing.PrivateKey, message: Data) throws -> String {
        try privateKey.signature(for: message).base64EncodedString()
    }

    static func verify(publicKeyBase64: String, signatureBase64: String, message: Data) -> Bool {
        guard let pubRaw = Data(base64Encoded: publicKeyBase64),
              pubRaw.count == 32,
              let sigRaw = Data(base64Encoded: signatureBase64),
              sigRaw.count == 64,
              let pubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubRaw) else {
            return false
        }
        return pubKey.isValidSignature(sigRaw, for: message)
    }

    static func signedHeaders(
        masterIdentity: PrismNodeIdentity,
        method: String,
        requestTarget: String,
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        nonce: String = randomNonceHex()
    ) throws -> [String: String] {
        let priv = try masterIdentity.signingKey()
        let tsString = String(timestampMs)
        let canonical = requestCanonicalString(method: method, requestTarget: requestTarget, timestampMs: tsString, nonce: nonce)
        let sig = try sign(privateKey: priv, message: Data(canonical.utf8))
        return [
            "X-Prism-Master-ID": masterIdentity.nodeID,
            "X-Prism-Timestamp": tsString,
            "X-Prism-Nonce": nonce,
            "X-Prism-Signature": sig,
        ]
    }

    static func randomNonceHex() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func randomPairCode() -> String {
        var raw: UInt32 = 0
        _ = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &raw)
        return String(format: "%06u", raw % 1_000_000)
    }

    static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    static func buildPairingURI(
        hostPort: String,
        nodeID: String,
        nodeName: String,
        platform: String,
        fingerprint: String,
        code: String
    ) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+")
        let encodedName = nodeName.addingPercentEncoding(withAllowedCharacters: allowed) ?? nodeName
        let encodedHost = hostPort.addingPercentEncoding(withAllowedCharacters: allowed) ?? hostPort
        return "prism-node://pair?host=\(encodedHost)&id=\(nodeID)&name=\(encodedName)&os=\(platform)&fp=\(fingerprint)&code=\(code)"
    }

    static func parsePairingURI(_ raw: String) -> ParsedPairingURI? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("prism-node://"),
           let comps = URLComponents(string: trimmed) {
            let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let val = item.value else { return nil }
                return (item.name.lowercased(), val)
            })
            guard let host = items["host"], !host.isEmpty else { return nil }
            return ParsedPairingURI(
                hostPort: host,
                nodeID: items["id"],
                nodeName: items["name"],
                platform: items["os"],
                fingerprint: items["fp"]?.lowercased(),
                code: items["code"]
            )
        }
        // Strip optional http(s):// scheme and trailing slash/path
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") {
            trimmed = String(trimmed.dropFirst(7))
        } else if lower.hasPrefix("https://") {
            trimmed = String(trimmed.dropFirst(8))
        }
        if let slash = trimmed.firstIndex(of: "/") {
            trimmed = String(trimmed[..<slash])
        }
        guard !trimmed.isEmpty else { return nil }
        let hostPort: String
        if trimmed.hasPrefix("[") {
            if let close = trimmed.firstIndex(of: "]"), trimmed[trimmed.index(after: close)...].hasPrefix(":") {
                hostPort = trimmed
            } else {
                hostPort = "\(trimmed):\(AISessionConfig.defaultWorkerPort)"
            }
        } else {
            let colonCount = trimmed.filter { $0 == ":" }.count
            if colonCount == 0 {
                hostPort = "\(trimmed):\(AISessionConfig.defaultWorkerPort)"
            } else if colonCount == 1 {
                hostPort = trimmed
            } else {
                // Bare IPv6 address without brackets
                hostPort = "[\(trimmed)]:\(AISessionConfig.defaultWorkerPort)"
            }
        }
        return ParsedPairingURI(hostPort: hostPort, nodeID: nil, nodeName: nil, platform: nil, fingerprint: nil, code: nil)
    }

    static func writeSecureFile(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// MARK: - Master Node Client & Tailscale Discovery

final class AISessionNodeClient: @unchecked Sendable {
    let dataDirectory: URL
    private let session: URLSession
    private let identityURL: URL
    private let identityLock = NSLock()
    private var cachedIdentity: PrismNodeIdentity?

    init(dataDirectory: URL = AISessionConfigStore.defaultDataDirectory) {
        self.dataDirectory = dataDirectory
        self.identityURL = dataDirectory.appendingPathComponent("master_identity.json")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 90
        self.session = URLSession(configuration: cfg)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func masterIdentity() throws -> PrismNodeIdentity {
        identityLock.lock()
        defer { identityLock.unlock() }
        if let cachedIdentity { return cachedIdentity }
        let loaded = try PrismNodeIdentity.loadOrCreate(at: identityURL)
        cachedIdentity = loaded
        return loaded
    }

    func checkHealth(hostPort: String, timeout: TimeInterval = 3.0) async throws -> [String: Any] {
        guard let url = URL(string: "http://\(hostPort)/v1/health") else {
            throw NSError(domain: "AISessionNodeClient", code: -1, userInfo: [NSLocalizedDescriptionKey: L("节点地址无效。")])
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw NSError(domain: "AISessionNodeClient", code: -2, userInfo: [NSLocalizedDescriptionKey: L("无法连接到节点。")])
        }
        return obj
    }

    func pairNode(uriOrHostPort: String, code: String? = nil) async throws -> PairedSessionNode {
        guard let parsed = PrismSessionCrypto.parsePairingURI(uriOrHostPort) else {
            throw NSError(domain: "AISessionNodeClient", code: -1, userInfo: [NSLocalizedDescriptionKey: L("配对链接或地址格式无效。")])
        }
        let effectiveCode = (code?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? code : parsed.code) ?? ""
        guard effectiveCode.count == 6, effectiveCode.allSatisfy(\.isNumber) else {
            throw NSError(domain: "AISessionNodeClient", code: -2, userInfo: [NSLocalizedDescriptionKey: L("请输入 6 位数字配对码。")])
        }

        let health = try await checkHealth(hostPort: parsed.hostPort)
        guard let remoteNodeID = (health["node_id"] as? String) ?? parsed.nodeID, !remoteNodeID.isEmpty,
              let remotePubB64 = health["pub_key"] as? String,
              let remotePubRaw = Data(base64Encoded: remotePubB64), remotePubRaw.count == 32 else {
            throw NSError(domain: "AISessionNodeClient", code: -3, userInfo: [NSLocalizedDescriptionKey: L("节点健康检查缺少有效公钥信息。")])
        }

        let computedFP = PrismSessionCrypto.fingerprint(for: remotePubRaw)
        if remoteNodeID.count == 32, remoteNodeID.allSatisfy({ $0.isHexDigit }), remoteNodeID.lowercased() != computedFP {
            throw NSError(domain: "AISessionNodeClient", code: -4, userInfo: [NSLocalizedDescriptionKey: L("节点公钥指纹校验失败。")])
        }
        if let expectedFP = parsed.fingerprint, !expectedFP.isEmpty, expectedFP != computedFP {
            throw NSError(domain: "AISessionNodeClient", code: -4, userInfo: [NSLocalizedDescriptionKey: L("节点公钥指纹校验失败。")])
        }

        let master = try masterIdentity()
        let masterPriv = try master.signingKey()
        let tsMs = Int64(Date().timeIntervalSince1970 * 1000)
        let masterSig = try PrismSessionCrypto.sign(
            privateKey: masterPriv,
            message: PrismSessionCrypto.pairMessage(nodeID: remoteNodeID, code: effectiveCode, timestampMs: tsMs)
        )

        let bodyDict: [String: Any] = [
            "code": effectiveCode,
            "master_id": master.nodeID,
            "master_name": master.nodeName,
            "master_pub_key": master.publicKeyBase64,
            "timestamp_ms": tsMs,
            "master_sig": masterSig,
        ]
        guard let url = URL(string: "http://\(parsed.hostPort)/v1/pair/exchange") else {
            throw NSError(domain: "AISessionNodeClient", code: -1, userInfo: [NSLocalizedDescriptionKey: L("节点地址无效。")])
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: bodyDict)

        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (obj["ok"] as? Bool) == true,
              let respNodeID = obj["node_id"] as? String,
              let respPubB64 = obj["node_pub_key"] as? String,
              let respFP = (obj["fp"] as? String)?.lowercased(),
              let nodeSig = obj["node_sig"] as? String else {
            let errMsg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String ?? "HTTP \(status)"
            throw NSError(domain: "AISessionNodeClient", code: status, userInfo: [NSLocalizedDescriptionKey: L("配对失败：%@", errMsg)])
        }

        guard let respPubRaw = Data(base64Encoded: respPubB64), respPubRaw.count == 32 else {
            throw NSError(domain: "AISessionNodeClient", code: -5, userInfo: [NSLocalizedDescriptionKey: L("节点返回公钥无效。")])
        }
        let verifiedFP = PrismSessionCrypto.fingerprint(for: respPubRaw)
        guard verifiedFP == respFP, respNodeID == remoteNodeID else {
            throw NSError(domain: "AISessionNodeClient", code: -6, userInfo: [NSLocalizedDescriptionKey: L("节点指纹不匹配。")])
        }
        if let expectedFP = parsed.fingerprint, !expectedFP.isEmpty, expectedFP != verifiedFP {
            throw NSError(domain: "AISessionNodeClient", code: -7, userInfo: [NSLocalizedDescriptionKey: L("节点公钥指纹校验失败。")])
        }

        let ackMsg = PrismSessionCrypto.pairedAckMessage(masterID: master.nodeID, code: effectiveCode, timestampMs: tsMs)
        guard PrismSessionCrypto.verify(publicKeyBase64: respPubB64, signatureBase64: nodeSig, message: ackMsg) else {
            throw NSError(domain: "AISessionNodeClient", code: -8, userInfo: [NSLocalizedDescriptionKey: L("节点签名验证失败。")])
        }

        let nodeName = (obj["node_name"] as? String) ?? parsed.nodeName ?? respNodeID
        let platform = (obj["platform"] as? String) ?? parsed.platform ?? "macos"
        let roleMode = health["role_mode"] as? String
        let relayEnabled = (health["relay_enabled"] as? Bool) ?? false

        return PairedSessionNode(
            nodeID: respNodeID,
            nodeName: nodeName,
            platform: platform,
            hostPort: parsed.hostPort,
            publicKeyBase64: respPubB64,
            fingerprint: verifiedFP,
            enabled: true,
            roleMode: roleMode,
            relayEnabled: relayEnabled,
            lastCursorMs: 0,
            lastCursorID: "",
            lastSyncedAtMs: nil,
            cachedSessionCount: 0
        )
    }

    private struct ChangesEnvelope: Decodable {
        let ok: Bool
        let nextCursorMs: Int64?
        let nextCursorID: String?
        let summaryOnly: Bool?
        let hasMore: Bool?
        let sessions: [CanonicalSession]?

        enum CodingKeys: String, CodingKey {
            case ok
            case nextCursorMs = "next_cursor_ms"
            case nextCursorID = "next_cursor_id"
            case summaryOnly = "summary_only"
            case hasMore = "has_more"
            case sessions
        }
    }

    struct ChangesPage: Sendable {
        let sessions: [CanonicalSession]
        let nextCursorMs: Int64
        let nextCursorID: String
        let summaryOnly: Bool
        let hasMore: Bool
    }

    func fetchChanges(from node: PairedSessionNode, sinceCursorMs: Int64, limit: Int = 20) async throws -> (sessions: [CanonicalSession], nextCursorMs: Int64, hasMore: Bool) {
        let page = try await fetchChangesV2(
            from: node,
            sinceCursorMs: sinceCursorMs,
            afterID: "",
            limit: limit,
            maxBytes: 0,
            summaryOnly: false,
            cursorV2: false,
            includeRemote: false,
            excludeNode: ""
        )
        return (page.sessions, page.nextCursorMs, page.hasMore)
    }

    func fetchChangesV2(
        from node: PairedSessionNode,
        sinceCursorMs: Int64,
        afterID: String = "",
        limit: Int = AISessionSyncLimits.defaultSummaryPageLimit,
        maxBytes: Int = AISessionSyncLimits.summaryMaxBytes,
        summaryOnly: Bool = true,
        cursorV2: Bool = true,
        includeRemote: Bool = false,
        excludeNode: String = "",
        timeout: TimeInterval = 25.0
    ) async throws -> ChangesPage {
        var comps = URLComponents()
        comps.path = "/v1/sessions/changes"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "since", value: String(max(0, sinceCursorMs))),
            URLQueryItem(name: "limit", value: String(max(1, min(limit, 200)))),
        ]
        if cursorV2 {
            items.append(URLQueryItem(name: "cursor_v2", value: "1"))
        }
        let cleanAfter = afterID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanAfter.isEmpty {
            items.append(URLQueryItem(name: "after_id", value: cleanAfter))
        }
        if summaryOnly {
            items.append(URLQueryItem(name: "mode", value: "summary"))
        }
        if maxBytes > 0 {
            items.append(URLQueryItem(name: "max_bytes", value: String(maxBytes)))
        }
        if includeRemote {
            items.append(URLQueryItem(name: "include_remote", value: "1"))
        }
        let cleanExclude = excludeNode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanExclude.isEmpty {
            items.append(URLQueryItem(name: "exclude_node", value: cleanExclude))
        }
        comps.queryItems = items
        let target = comps.string ?? "/v1/sessions/changes"
        let data = try await signedRequest(method: "GET", hostPort: node.hostPort, requestTarget: target, body: nil, timeout: timeout)
        guard let envelope = try? JSONDecoder().decode(ChangesEnvelope.self, from: data),
              envelope.ok else {
            throw NSError(domain: "AISessionNodeClient", code: -10, userInfo: [NSLocalizedDescriptionKey: L("同步响应格式无效。")])
        }
        return ChangesPage(
            sessions: envelope.sessions ?? [],
            nextCursorMs: envelope.nextCursorMs ?? sinceCursorMs,
            nextCursorID: envelope.nextCursorID ?? cleanAfter,
            summaryOnly: envelope.summaryOnly ?? false,
            hasMore: envelope.hasMore ?? false
        )
    }

    func fetchBatchTurns(
        from node: PairedSessionNode,
        request: AISessionBatchTurnsRequest,
        timeout: TimeInterval = 25.0
    ) async throws -> AISessionBatchTurnsResponse {
        if request.items.isEmpty {
            return AISessionBatchTurnsResponse(ok: true, nodeID: node.nodeID, nodeName: node.nodeName, sessions: [], partialAfterTurn: nil, missingIDs: nil)
        }
        let payload = try JSONEncoder().encode(request)
        let hashHex = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let target = "/v1/sessions/batch?body_sha256=\(hashHex)"
        let data = try await signedRequest(method: "POST", hostPort: node.hostPort, requestTarget: target, body: payload, timeout: timeout)
        guard let resp = try? JSONDecoder().decode(AISessionBatchTurnsResponse.self, from: data),
              resp.ok else {
            throw NSError(domain: "AISessionNodeClient", code: -11, userInfo: [NSLocalizedDescriptionKey: L("批量拉取响应格式无效。")])
        }
        return resp
    }

    func searchRemote(node: PairedSessionNode, query: String, tools: [String] = [], days: Int = 0, limit: Int = 30) async throws -> [CanonicalSession] {
        var comps = URLComponents()
        comps.path = "/v1/sessions/search"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "days", value: String(days)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if !tools.isEmpty {
            items.append(URLQueryItem(name: "tool", value: tools.joined(separator: ",")))
        }
        comps.queryItems = items
        let target = comps.string ?? "/v1/sessions/search"
        let data = try await signedGET(hostPort: node.hostPort, requestTarget: target)
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawSessions = obj["sessions"] else {
            return []
        }
        let sessionsData = try JSONSerialization.data(withJSONObject: rawSessions)
        return try JSONDecoder().decode([CanonicalSession].self, from: sessionsData)
    }

    func fetchDetail(node: PairedSessionNode, globalID: String) async throws -> CanonicalSession? {
        var comps = URLComponents()
        comps.path = "/v1/sessions/detail"
        comps.queryItems = [URLQueryItem(name: "id", value: globalID)]
        let target = comps.string ?? "/v1/sessions/detail"
        let data = try await signedGET(hostPort: node.hostPort, requestTarget: target)
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawSession = obj["session"] else {
            return nil
        }
        let sessionData = try JSONSerialization.data(withJSONObject: rawSession)
        return try JSONDecoder().decode(CanonicalSession.self, from: sessionData)
    }

    private func signedGET(hostPort: String, requestTarget: String) async throws -> Data {
        try await signedRequest(method: "GET", hostPort: hostPort, requestTarget: requestTarget, body: nil, timeout: 30.0)
    }

    private func signedRequest(method: String, hostPort: String, requestTarget: String, body: Data?, timeout: TimeInterval) async throws -> Data {
        guard let url = URL(string: "http://\(hostPort)\(requestTarget)") else {
            throw NSError(domain: "AISessionNodeClient", code: -1, userInfo: [NSLocalizedDescriptionKey: L("节点地址无效。")])
        }
        let master = try masterIdentity()
        let headers = try PrismSessionCrypto.signedHeaders(masterIdentity: master, method: method, requestTarget: requestTarget)
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let serverError = (((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let message = (serverError?.isEmpty == false) ? "HTTP \(status): \(serverError!)" : "HTTP \(status)"
            throw NSError(domain: "AISessionNodeClient", code: status, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return data
    }

    // MARK: - Tailscale Peer Discovery

    static func discoverTailscalePeers(workerPort: Int = AISessionConfig.defaultWorkerPort) async -> (available: Bool, peers: [TailscaleDiscoveredPeer]) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let candidates = AISessionDiscovery.tailscaleCLICandidates()
                guard !candidates.isEmpty else {
                    continuation.resume(returning: (false, []))
                    return
                }
                var chosenJSON: [String: Any]?
                for executable in candidates {
                    guard let data = AISessionDiscovery.runTailscaleStatusJSON(executable: executable, timeoutSeconds: 2.5),
                          let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                        continue
                    }
                    let backendState = ((json["BackendState"] as? String) ?? "").lowercased()
                    let peersDict = json["Peer"] as? [String: [String: Any]]
                    if chosenJSON == nil {
                        chosenJSON = json
                    }
                    if backendState == "running" || (peersDict?.isEmpty == false) {
                        chosenJSON = json
                        break
                    }
                }
                guard let json = chosenJSON,
                      let peersDict = json["Peer"] as? [String: [String: Any]] else {
                    continuation.resume(returning: (true, []))
                    return
                }

                var peers: [TailscaleDiscoveredPeer] = []
                for (key, peer) in peersDict {
                    let hostName = (peer["HostName"] as? String) ?? key
                    let dnsName = ((peer["DNSName"] as? String) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    let ips = (peer["TailscaleIPs"] as? [String]) ?? []
                    let ipv4 = ips.first(where: { !$0.contains(":") }) ?? ips.first ?? ""
                    let os = ((peer["OS"] as? String) ?? "unknown").lowercased()
                    let online = (peer["Online"] as? Bool) ?? false
                    let host = ipv4.isEmpty ? dnsName : ipv4
                    guard !host.isEmpty else { continue }
                    peers.append(TailscaleDiscoveredPeer(
                        id: key,
                        hostName: hostName,
                        dnsName: dnsName,
                        ipv4: ipv4,
                        os: os,
                        online: online,
                        suggestedHostPort: "\(host):\(workerPort)"
                    ))
                }
                peers.sort { a, b in
                    if a.online != b.online { return a.online && !b.online }
                    return a.hostName.localizedCaseInsensitiveCompare(b.hostName) == .orderedAscending
                }
                continuation.resume(returning: (true, peers))
            }
        }
    }
}

// MARK: - Worker Node Server (PrismSessionSync v1)

final class AISessionWorkerServer: @unchecked Sendable {
    let dataDirectory: URL
    let store: AISessionStore
    var allowLAN: Bool
    var roleMode: String = "worker_node"
    var relayEnabled: Bool = false
    var onBeforeServeSessions: (() -> Void)?
    var onPairingClosed: ((String?) -> Void)?
    private let queue = DispatchQueue(label: "io.github.lingcore.winshun.aisessions.worker", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: (conn: NWConnection, gen: Int)] = [:]
    private let beaconResponder = AISessionUDPBeaconResponder()
    private(set) var boundPort: Int = 0
    private(set) var boundInterface: String = ""
    private(set) var boundIP: String? = nil
    private var boundRestrictToTailscaleOnly = false
    private(set) var isRunning = false
    private var nonceCache: [String: Int64] = [:]
    private var lastRefreshMs: Int64 = 0

    private var identityURL: URL { dataDirectory.appendingPathComponent("worker_identity.json") }
    private var ticketURL: URL { dataDirectory.appendingPathComponent("pair_ticket.json") }
    private var mastersURL: URL { dataDirectory.appendingPathComponent("authorized_masters.json") }

    init(
        dataDirectory: URL = AISessionConfigStore.defaultDataDirectory,
        store: AISessionStore,
        allowLAN: Bool = true
    ) {
        self.dataDirectory = dataDirectory
        self.store = store
        self.allowLAN = allowLAN
    }

    deinit {
        stop()
    }

    func workerIdentity() throws -> PrismNodeIdentity {
        try PrismNodeIdentity.loadOrCreate(at: identityURL)
    }

    static func detectPreferredAdvertiseHost() -> String {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return "127.0.0.1" }
        defer { freeifaddrs(ifaddr) }

        var tailscaleIP: String?
        var lanIP: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }
            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 else {
                continue
            }
            let ip = String(cString: hostBuf)
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4 else { continue }
            // Tailscale CGNAT: 100.64.0.0/10
            if parts[0] == 100 && (parts[1] >= 64 && parts[1] <= 127) {
                if tailscaleIP == nil { tailscaleIP = ip }
            } else if parts[0] == 10 || (parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31) || (parts[0] == 192 && parts[1] == 168) {
                let name = String(cString: current.pointee.ifa_name)
                if lanIP == nil || name == "en0" { lanIP = ip }
            }
        }
        if let tailscaleIP {
            return tailscaleIP
        }
        if let userspaceTS = AISessionDiscovery.detectUserspaceTailscaleInterfaces()
            .first(where: { $0.isUp && !$0.isLinkLocal })?.ipv4 {
            return userspaceTS
        }
        return lanIP ?? "127.0.0.1"
    }

    static func resolveAdvertiseHost(
        bindingInterface: String = "",
        in interfaces: [AISessionNetworkInterface]? = nil
    ) -> String? {
        let trimmed = bindingInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            if case .success(let iface) = AISessionDiscovery.resolveInterface(named: trimmed, in: interfaces) {
                return iface?.ipv4
            }
            return nil
        }
        guard let interfaces else {
            return detectPreferredAdvertiseHost()
        }
        let routable = interfaces.filter { $0.isUp && !$0.isLinkLocal }
        if let ts = routable.first(where: { $0.isTailscale }) {
            return ts.ipv4
        }
        if let en0 = routable.first(where: { $0.name == "en0" }) {
            return en0.ipv4
        }
        if let lan = routable.first(where: { $0.kind == .lan }) {
            return lan.ipv4
        }
        if let nonVirtual = routable.first(where: { !$0.isVirtual }) {
            return nonVirtual.ipv4
        }
        return routable.first?.ipv4 ?? "127.0.0.1"
    }

    static func isAllowedSourceEndpoint(_ endpoint: NWEndpoint, allowLAN: Bool) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return true }
        var raw = "\(host)"
        if let pct = raw.firstIndex(of: "%") {
            raw = String(raw[..<pct])
        }
        let lower = raw.lowercased()
        if lower == "localhost" || lower == "::1" || lower == "127.0.0.1" {
            return true
        }
        let ipv4 = lower.hasPrefix("::ffff:") ? String(lower.dropFirst(7)) : lower
        let parts = ipv4.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            if parts[0] == 127 { return true }
            if parts[0] == 100 && parts[1] >= 64 && parts[1] <= 127 { return true } // Tailscale CGNAT
            if allowLAN {
                if parts[0] == 10 { return true }
                if parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31 { return true }
                if parts[0] == 192 && parts[1] == 168 { return true }
            }
            return false
        }
        if lower.hasPrefix("fd7a:115c:a1e0:") { return true } // Tailscale IPv6
        if allowLAN && (lower.hasPrefix("fe80:") || lower.hasPrefix("fc") || lower.hasPrefix("fd")) { return true }
        return false
    }

    func generatePairingTicket(port: Int, bindInterface: String? = nil) throws -> (uri: String, code: String) {
        let identity = try workerIdentity()
        let effectiveBind = (bindInterface ?? lock.withLock { self.boundInterface })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let advertiseHost: String
        if !effectiveBind.isEmpty {
            let cachedIP = lock.withLock {
                self.boundInterface.caseInsensitiveCompare(effectiveBind) == .orderedSame ? self.boundIP : nil
            }
            if let cachedIP {
                advertiseHost = cachedIP
            } else {
                switch AISessionDiscovery.resolveInterface(named: effectiveBind) {
                case .success(let iface):
                    guard let iface else {
                        throw AISessionInterfaceBindError.notFound(effectiveBind)
                    }
                    advertiseHost = iface.ipv4
                case .failure(let error):
                    throw error
                }
            }
        } else {
            advertiseHost = Self.detectPreferredAdvertiseHost()
        }
        let code = PrismSessionCrypto.randomPairCode()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let ticket = PrismPairTicket(
            code: code,
            createdAtMs: nowMs,
            expiresAtMs: nowMs + PrismSessionCrypto.pairTicketTTLMs,
            failedAttempts: 0
        )
        let data = try JSONEncoder().encode(ticket)
        try PrismSessionCrypto.writeSecureFile(data, to: ticketURL)
        updateDiscoveryAdvertising()
        let effectivePort = boundPort > 0 ? boundPort : port
        let host = "\(advertiseHost):\(effectivePort)"
        let uri = PrismSessionCrypto.buildPairingURI(
            hostPort: host,
            nodeID: identity.nodeID,
            nodeName: identity.nodeName,
            platform: identity.platform,
            fingerprint: identity.fingerprint,
            code: code
        )
        return (uri, code)
    }

    func start(port: Int = AISessionConfig.defaultWorkerPort, bindInterface: String = "") throws {
        var resolvedName = bindInterface.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedIface: AISessionNetworkInterface?
        var resolvedIP: String?
        if !resolvedName.isEmpty {
            switch AISessionDiscovery.resolveInterface(named: resolvedName) {
            case .success(let iface):
                guard let iface, IPv4Address(iface.ipv4) != nil else {
                    stop()
                    throw AISessionInterfaceBindError.notFound(resolvedName)
                }
                resolvedName = iface.name
                resolvedIface = iface
                resolvedIP = iface.ipv4
            case .failure(let error):
                stop()
                throw error
            }
        }

        if port > 0, lock.withLock({
            isRunning && boundPort == port && boundInterface == resolvedName && boundIP == resolvedIP && listener != nil
        }) {
            return
        }
        stop()
        _ = try workerIdentity()
        guard port == 0 || (1...65535).contains(port) else {
            throw NSError(domain: "AISessionWorkerServer", code: -1, userInfo: [NSLocalizedDescriptionKey: L("节点监听端口无效。")])
        }
        let restrictTailscaleOnly = resolvedIface?.isUserspace == true
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let created: NWListener
        if !resolvedName.isEmpty, !restrictTailscaleOnly, let ip = resolvedIP, let ipv4 = IPv4Address(ip) {
            let targetPort: NWEndpoint.Port = (port > 0 ? NWEndpoint.Port(rawValue: UInt16(port)) : nil) ?? .any
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(ipv4), port: targetPort)
            created = try NWListener(using: params)
        } else if port > 0, let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) {
            created = try NWListener(using: params, on: nwPort)
        } else {
            created = try NWListener(using: params)
        }
        if port > 0, (resolvedName.isEmpty || resolvedIface?.isVirtual == false), let id = try? workerIdentity() {
            var txt = NWTXTRecord()
            txt["v"] = "\(PrismSessionCrypto.protocolVersion)"
            txt["id"] = id.nodeID
            txt["name"] = String(id.nodeName.prefix(64))
            txt["os"] = id.platform
            txt["port"] = "\(port)"
            txt["fp"] = id.fingerprint
            txt["pair"] = isPairingOpen() ? "1" : "0"
            created.service = NWListener.Service(
                name: id.nodeName,
                type: AISessionDiscovery.bonjourServiceType,
                txtRecord: txt
            )
        }
        created.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
        let readySem = DispatchSemaphore(value: 0)
        var startupError: Error?
        let errLock = NSLock()
        created.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let actual = Int(created.port?.rawValue ?? UInt16(clamping: port))
                self.lock.withLock {
                    self.boundPort = actual
                    self.boundInterface = resolvedName
                    self.boundIP = resolvedIP
                    self.boundRestrictToTailscaleOnly = restrictTailscaleOnly
                    self.isRunning = true
                }
                readySem.signal()
            case .failed(let err):
                errLock.withLock { if startupError == nil { startupError = err } }
                self.lock.withLock {
                    self.isRunning = false
                    self.boundPort = 0
                    self.boundInterface = ""
                    self.boundIP = nil
                    self.boundRestrictToTailscaleOnly = false
                }
                readySem.signal()
            case .cancelled:
                self.lock.withLock {
                    self.isRunning = false
                    self.boundPort = 0
                    self.boundInterface = ""
                    self.boundIP = nil
                    self.boundRestrictToTailscaleOnly = false
                }
            default:
                break
            }
        }
        lock.withLock { self.listener = created }
        created.start(queue: queue)
        _ = readySem.wait(timeout: .now() + 3.0)
        if let startupError = errLock.withLock({ startupError }) {
            stop()
            if !resolvedName.isEmpty {
                throw NSError(
                    domain: "AISessionWorkerServer",
                    code: -3,
                    userInfo: [
                        NSLocalizedDescriptionKey: L("无法在网卡“%@”上启动监听，请检查该网卡状态或切换为自动", resolvedName),
                        NSUnderlyingErrorKey: startupError,
                    ]
                )
            }
            throw startupError
        }
        beaconResponder.start(bindInterface: resolvedName.isEmpty ? nil : resolvedName) { [weak self] in
            guard let self, let id = try? self.workerIdentity() else { return nil }
            let snapshot = self.lock.withLock { (self.boundPort, self.boundInterface, self.boundIP) }
            let actualPort = snapshot.0
            let activeBoundIface = snapshot.1
            let activeBoundIP = snapshot.2
            guard actualPort > 0 else { return nil }
            let tsIP: String?
            if !activeBoundIface.isEmpty {
                tsIP = activeBoundIP.flatMap { AISessionDiscovery.isTailscaleIP($0) ? $0 : nil }
            } else {
                let preferred = Self.detectPreferredAdvertiseHost()
                tsIP = AISessionDiscovery.isTailscaleIP(preferred) ? preferred : nil
            }
            return AISessionDiscoveryBeaconPacket(
                proto: PrismSessionCrypto.protocolVersion,
                type: AISessionDiscovery.beaconType,
                nodeID: id.nodeID,
                nodeName: id.nodeName,
                platform: id.platform,
                port: actualPort,
                fp: id.fingerprint,
                tailscaleIP: tsIP,
                allowLAN: self.allowLAN,
                pairingOpen: self.isPairingOpen()
            )
        }
    }

    func isPairingOpen() -> Bool {
        guard let t = loadTicket(),
              Int64(Date().timeIntervalSince1970 * 1000) <= t.expiresAtMs,
              t.failedAttempts < PrismSessionCrypto.maxPairFailures else {
            return false
        }
        return true
    }

    func revokePairingTicket() {
        deleteTicket()
        updateDiscoveryAdvertising()
    }

    private func updateDiscoveryAdvertising() {
        let pairingOpen = isPairingOpen()
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot = self.lock.withLock { (self.listener, self.boundPort) }
            if let listener = snapshot.0,
               listener.service != nil,
               snapshot.1 > 0,
               let id = try? self.workerIdentity() {
                var txt = NWTXTRecord()
                txt["v"] = "\(PrismSessionCrypto.protocolVersion)"
                txt["id"] = id.nodeID
                txt["name"] = String(id.nodeName.prefix(64))
                txt["os"] = id.platform
                txt["port"] = "\(snapshot.1)"
                txt["fp"] = id.fingerprint
                txt["pair"] = pairingOpen ? "1" : "0"
                listener.service = NWListener.Service(
                    name: id.nodeName,
                    type: AISessionDiscovery.bonjourServiceType,
                    txtRecord: txt
                )
            }
        }
        beaconResponder.triggerBroadcast()
    }

    func stop() {
        beaconResponder.stop()
        let (existing, conns) = lock.withLock { () -> (NWListener?, [NWConnection]) in
            let l = listener
            let cs = activeConnections.values.map(\.conn)
            listener = nil
            activeConnections.removeAll()
            isRunning = false
            boundPort = 0
            boundInterface = ""
            boundIP = nil
            boundRestrictToTailscaleOnly = false
            return (l, cs)
        }
        existing?.cancel()
        for c in conns {
            c.cancel()
        }
    }

    // MARK: - Testable Request Handlers

    func handlePairExchange(body: Data, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> (status: Int, json: [String: Any]) {
        guard var ticket = loadTicket() else {
            return (403, ["ok": false, "error": "pairing_closed"])
        }
        if nowMs > ticket.expiresAtMs || ticket.failedAttempts >= PrismSessionCrypto.maxPairFailures {
            deleteTicket()
            updateDiscoveryAdvertising()
            onPairingClosed?(nil)
            return (403, ["ok": false, "error": "ticket_expired"])
        }
        guard let req = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let code = req["code"] as? String,
              let masterID = req["master_id"] as? String, !masterID.isEmpty,
              let masterName = req["master_name"] as? String,
              let masterPubB64 = req["master_pub_key"] as? String,
              let tsVal = (req["timestamp_ms"] as? Int64) ?? (req["timestamp_ms"] as? Int).map(Int64.init),
              let masterSig = req["master_sig"] as? String else {
            return (400, ["ok": false, "error": "invalid_request"])
        }
        guard abs(nowMs - tsVal) <= PrismSessionCrypto.pairTimestampSkewMs else {
            return (401, ["ok": false, "error": "timestamp_skew"])
        }
        if !PrismSessionCrypto.constantTimeEqual(code, ticket.code) {
            ticket.failedAttempts += 1
            if ticket.failedAttempts >= PrismSessionCrypto.maxPairFailures {
                deleteTicket()
                updateDiscoveryAdvertising()
                onPairingClosed?(nil)
            } else if let encoded = try? JSONEncoder().encode(ticket) {
                try? PrismSessionCrypto.writeSecureFile(encoded, to: ticketURL)
            }
            return (403, ["ok": false, "error": "invalid_code"])
        }
        guard let identity = try? workerIdentity(),
              let nodePriv = try? identity.signingKey() else {
            return (500, ["ok": false, "error": "identity_error"])
        }
        guard let masterPubRaw = Data(base64Encoded: masterPubB64), masterPubRaw.count == 32 else {
            ticket.failedAttempts += 1
            if ticket.failedAttempts >= PrismSessionCrypto.maxPairFailures {
                deleteTicket()
                updateDiscoveryAdvertising()
                onPairingClosed?(nil)
            } else if let encoded = try? JSONEncoder().encode(ticket) {
                try? PrismSessionCrypto.writeSecureFile(encoded, to: ticketURL)
            }
            return (400, ["ok": false, "error": "invalid_master_pub_key"])
        }
        let expectedMasterFP = PrismSessionCrypto.fingerprint(for: masterPubRaw)
        guard masterID.lowercased() == expectedMasterFP else {
            ticket.failedAttempts += 1
            if ticket.failedAttempts >= PrismSessionCrypto.maxPairFailures {
                deleteTicket()
                updateDiscoveryAdvertising()
                onPairingClosed?(nil)
            } else if let encoded = try? JSONEncoder().encode(ticket) {
                try? PrismSessionCrypto.writeSecureFile(encoded, to: ticketURL)
            }
            return (400, ["ok": false, "error": "master_id_mismatch"])
        }
        let msg = PrismSessionCrypto.pairMessage(nodeID: identity.nodeID, code: code, timestampMs: tsVal)
        guard PrismSessionCrypto.verify(publicKeyBase64: masterPubB64, signatureBase64: masterSig, message: msg) else {
            ticket.failedAttempts += 1
            if ticket.failedAttempts >= PrismSessionCrypto.maxPairFailures {
                deleteTicket()
                updateDiscoveryAdvertising()
                onPairingClosed?(nil)
            } else if let encoded = try? JSONEncoder().encode(ticket) {
                try? PrismSessionCrypto.writeSecureFile(encoded, to: ticketURL)
            }
            return (401, ["ok": false, "error": "invalid_signature"])
        }

        // Persist authorized master (0600) and delete single-use ticket
        var masters = loadAuthorizedMasters()
        masters.removeAll { $0.masterID == masterID }
        masters.append(PrismAuthorizedMaster(
            masterID: masterID,
            masterName: masterName,
            masterPubKeyBase64: masterPubB64,
            authorizedAtMs: nowMs
        ))
        if let encoded = try? JSONEncoder().encode(masters) {
            try? PrismSessionCrypto.writeSecureFile(encoded, to: mastersURL)
        }
        deleteTicket()
        updateDiscoveryAdvertising()
        onPairingClosed?(masterName)

        let ackMsg = PrismSessionCrypto.pairedAckMessage(masterID: masterID, code: code, timestampMs: tsVal)
        guard let nodeSig = try? PrismSessionCrypto.sign(privateKey: nodePriv, message: ackMsg) else {
            return (500, ["ok": false, "error": "sign_error"])
        }
        return (200, [
            "ok": true,
            "node_id": identity.nodeID,
            "node_name": identity.nodeName,
            "platform": identity.platform,
            "node_pub_key": identity.publicKeyBase64,
            "fp": identity.fingerprint,
            "node_sig": nodeSig,
        ])
    }

    func verifySignedRequest(
        method: String,
        requestTarget: String,
        headers: [String: String],
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> Bool {
        let lowerHeaders = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) })
        guard let masterID = lowerHeaders["x-prism-master-id"], !masterID.isEmpty,
              let tsStr = lowerHeaders["x-prism-timestamp"], let tsMs = Int64(tsStr),
              let nonce = lowerHeaders["x-prism-nonce"], nonce.count >= 16, nonce.count <= 128,
              let sig = lowerHeaders["x-prism-signature"], !sig.isEmpty else {
            return false
        }
        guard abs(nowMs - tsMs) <= PrismSessionCrypto.requestTimestampSkewMs else {
            return false
        }
        guard let master = loadAuthorizedMasters().first(where: { $0.masterID == masterID }) else {
            return false
        }
        let canonical = PrismSessionCrypto.requestCanonicalString(
            method: method,
            requestTarget: requestTarget,
            timestampMs: tsStr,
            nonce: nonce
        )
        guard PrismSessionCrypto.verify(publicKeyBase64: master.masterPubKeyBase64, signatureBase64: sig, message: Data(canonical.utf8)) else {
            return false
        }
        return lock.withLock {
            // Prune expired nonces
            let cutoff = nowMs - PrismSessionCrypto.nonceTTLMs
            nonceCache = nonceCache.filter { $0.value >= cutoff }
            let key = "\(masterID):\(nonce)"
            if nonceCache[key] != nil {
                return false
            }
            nonceCache[key] = nowMs
            return true
        }
    }

    // MARK: - HTTP Connection Handling

    private func trackConnection(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        lock.withLock {
            activeConnections[key] = (conn, 0)
        }
    }

    private func untrackAndCancel(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        _ = lock.withLock {
            activeConnections.removeValue(forKey: key)
        }
        conn.cancel()
    }

    private func handleConnection(_ conn: NWConnection) {
        trackConnection(conn)
        conn.start(queue: queue)
        let effectiveAllowLAN = lock.withLock { self.boundRestrictToTailscaleOnly ? false : self.allowLAN }
        if !Self.isAllowedSourceEndpoint(conn.endpoint, allowLAN: effectiveAllowLAN) {
            sendJSON(conn, status: 403, obj: ["ok": false, "error": "source_ip_not_allowed"], keepAlive: false, acceptGzip: false)
            return
        }
        receive(conn: conn, buffer: Data(), requestGen: 0)
    }

    private func receive(conn: NWConnection, buffer: Data, requestGen: Int) {
        if buffer.isEmpty {
            let key = ObjectIdentifier(conn)
            lock.withLock {
                if activeConnections[key] != nil {
                    activeConnections[key] = (conn, requestGen)
                }
            }
            queue.asyncAfter(deadline: .now() + 60.0) { [weak self] in
                guard let self else { return }
                let toCancel: NWConnection? = self.lock.withLock {
                    guard let entry = self.activeConnections[key], entry.gen == requestGen else {
                        return nil
                    }
                    self.activeConnections.removeValue(forKey: key)
                    return entry.conn
                }
                toCancel?.cancel()
            }
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var acc = buffer
            if let data, !data.isEmpty {
                acc.append(data)
                let key = ObjectIdentifier(conn)
                self.lock.withLock {
                    if self.activeConnections[key]?.gen == requestGen {
                        self.activeConnections[key] = (conn, requestGen + 1)
                    }
                }
            }
            if acc.count > 4 * 1024 * 1024 {
                self.sendJSON(conn, status: 413, obj: ["ok": false, "error": "payload_too_large"], keepAlive: false, acceptGzip: false)
                return
            }
            if let headerEnd = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerText = String(data: acc[..<headerEnd.lowerBound], encoding: .utf8) ?? ""
                let lines = headerText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                guard let reqLine = lines.first else { self.untrackAndCancel(conn); return }
                let parts = reqLine.split(separator: " ")
                guard parts.count >= 2 else { self.untrackAndCancel(conn); return }
                let method = String(parts[0]).uppercased()
                let requestTarget = String(parts[1])
                let httpVersion = parts.count >= 3 ? String(parts[2]).uppercased() : "HTTP/1.1"
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    let s = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let colon = s.firstIndex(of: ":") else { continue }
                    headers[s[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = s[s.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
                let rawContentLength = headers["content-length"].flatMap { Int($0) }
                if let rawContentLength, rawContentLength < 0 {
                    self.sendJSON(conn, status: 400, obj: ["ok": false, "error": "invalid_content_length"], keepAlive: false, acceptGzip: false)
                    return
                }
                let contentLength = rawContentLength ?? 0
                if contentLength > 4 * 1024 * 1024 {
                    self.sendJSON(conn, status: 413, obj: ["ok": false, "error": "payload_too_large"], keepAlive: false, acceptGzip: false)
                    return
                }
                let bodyStart = headerEnd.upperBound
                if acc.count - bodyStart >= contentLength {
                    let body = Data(acc[bodyStart..<(bodyStart + contentLength)])
                    let leftover = Data(acc[(bodyStart + contentLength)...])
                    let connHeader = (headers["connection"] ?? "").lowercased()
                    let wantsKeepAlive: Bool
                    if connHeader.contains("close") {
                        wantsKeepAlive = false
                    } else if connHeader.contains("keep-alive") {
                        wantsKeepAlive = true
                    } else {
                        wantsKeepAlive = (httpVersion == "HTTP/1.1")
                    }
                    let acceptGzip = (headers["accept-encoding"] ?? "").lowercased().contains("gzip")
                    let nextGen = requestGen + 2
                    self.route(
                        method: method,
                        requestTarget: requestTarget,
                        headers: headers,
                        body: body,
                        conn: conn,
                        keepAlive: wantsKeepAlive && !isComplete,
                        acceptGzip: acceptGzip,
                        leftover: leftover,
                        requestGen: nextGen
                    )
                    return
                }
            }
            if isComplete || error != nil { self.untrackAndCancel(conn); return }
            self.receive(conn: conn, buffer: acc, requestGen: requestGen + 1)
        }
    }

    private func route(
        method: String,
        requestTarget: String,
        headers: [String: String],
        body: Data,
        conn: NWConnection,
        keepAlive: Bool,
        acceptGzip: Bool,
        leftover: Data,
        requestGen: Int
    ) {
        let comps = URLComponents(string: "http://localhost\(requestTarget)")
        let path = comps?.path ?? requestTarget
        let queryItems = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item -> (String, String)? in
            guard let v = item.value else { return nil }
            return (item.name, v)
        })
        let nextLeftover = leftover
        let nextGen = requestGen

        let finishSend: (Int, Data) -> Void = { [weak self] status, responseBody in
            self?.sendJSONData(
                conn,
                status: status,
                body: responseBody,
                keepAlive: keepAlive,
                acceptGzip: acceptGzip,
                onKeepAliveReady: {
                    self?.receive(conn: conn, buffer: nextLeftover, requestGen: nextGen)
                }
            )
        }
        let finishObj: (Int, [String: Any]) -> Void = { status, obj in
            let responseBody = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
            finishSend(status, responseBody)
        }

        if method == "GET" && path == "/v1/health" {
            guard let identity = try? workerIdentity() else {
                finishObj(500, ["ok": false, "error": "identity_error"])
                return
            }
            let ticketOpen: Bool
            if let t = loadTicket(), Int64(Date().timeIntervalSince1970 * 1000) <= t.expiresAtMs, t.failedAttempts < PrismSessionCrypto.maxPairFailures {
                ticketOpen = true
            } else {
                ticketOpen = false
            }
            finishObj(200, [
                "ok": true,
                "proto": PrismSessionCrypto.protocolVersion,
                "node_id": identity.nodeID,
                "node_name": identity.nodeName,
                "platform": identity.platform,
                "pub_key": identity.publicKeyBase64,
                "fp": identity.fingerprint,
                "pairing_open": ticketOpen,
                "role_mode": roleMode,
                "relay_enabled": relayEnabled,
            ])
            return
        }

        if method == "POST" && path == "/v1/pair/exchange" {
            let result = handlePairExchange(body: body)
            finishObj(result.status, result.json)
            return
        }

        if path.hasPrefix("/v1/sessions/") {
            guard verifySignedRequest(method: method, requestTarget: requestTarget, headers: headers) else {
                finishObj(401, ["ok": false, "error": "unauthorized"])
                return
            }
            guard let identity = try? workerIdentity() else {
                finishObj(500, ["ok": false, "error": "identity_error"])
                return
            }
            if method == "GET" && path == "/v1/sessions/changes" {
                maybeRefreshBeforeServing()
                let since = Int64(queryItems["since"] ?? "0") ?? 0
                let limit = Int(queryItems["limit"] ?? "20") ?? 20
                let afterID = queryItems["after_id"] ?? ""
                let maxBytes = Int(queryItems["max_bytes"] ?? "0") ?? 0
                let summaryOnly = (queryItems["mode"] ?? "").lowercased() == "summary"
                let rawCursorV2 = (queryItems["cursor_v2"] ?? "").lowercased()
                let cursorV2 = rawCursorV2 == "1" || rawCursorV2 == "true" || !afterID.isEmpty
                let rawIncludeRemote = (queryItems["include_remote"] ?? "").lowercased()
                let includeRemote = (rawIncludeRemote == "1" || rawIncludeRemote == "true") && relayEnabled
                let excludeNode = queryItems["exclude_node"] ?? ""

                if cursorV2 || summaryOnly || maxBytes > 0 || includeRemote || !excludeNode.isEmpty {
                    let res = store.changedSessionsV2(
                        sinceCursorMs: since,
                        afterID: afterID,
                        limit: limit,
                        maxBytes: maxBytes,
                        summaryOnly: summaryOnly,
                        cursorV2: cursorV2,
                        includeRemote: includeRemote,
                        excludeNodeID: excludeNode,
                        localNodeID: identity.nodeID
                    )
                    let payload = WorkerChangesResponse(
                        ok: true,
                        nodeID: identity.nodeID,
                        nodeName: identity.nodeName,
                        nextCursorMs: res.nextCursorMs,
                        nextCursorID: res.nextCursorID.isEmpty ? nil : res.nextCursorID,
                        summaryOnly: summaryOnly ? true : nil,
                        hasMore: res.hasMore,
                        sessions: res.sessions
                    )
                    let bodyData = (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
                    finishSend(200, bodyData)
                } else {
                    let res = store.changedSessions(sinceCursorMs: since, limit: limit, nodeID: identity.nodeID)
                    let payload = WorkerChangesResponse(
                        ok: true,
                        nodeID: identity.nodeID,
                        nodeName: identity.nodeName,
                        nextCursorMs: res.nextCursorMs,
                        nextCursorID: nil,
                        summaryOnly: nil,
                        hasMore: res.hasMore,
                        sessions: res.sessions
                    )
                    let bodyData = (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
                    finishSend(200, bodyData)
                }
                return
            }
            if method == "POST" && path == "/v1/sessions/batch" {
                guard let expectedHash = queryItems["body_sha256"]?.lowercased(),
                      expectedHash.count == 64 else {
                    finishObj(400, ["ok": false, "error": "missing_body_sha256"])
                    return
                }
                guard body.count <= AISessionSyncLimits.maxBatchRequestBody else {
                    finishObj(413, ["ok": false, "error": "payload_too_large"])
                    return
                }
                let actualHash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
                guard actualHash == expectedHash else {
                    finishObj(401, ["ok": false, "error": "body_sha256_mismatch"])
                    return
                }
                guard let batchReq = try? JSONDecoder().decode(AISessionBatchTurnsRequest.self, from: body) else {
                    finishObj(400, ["ok": false, "error": "invalid_json"])
                    return
                }
                maybeRefreshBeforeServing()
                var resp = store.loadBatchTurns(request: batchReq, allowRemote: relayEnabled, localNodeID: identity.nodeID)
                resp.nodeName = identity.nodeName
                let bodyData = (try? JSONEncoder().encode(resp)) ?? Data("{}".utf8)
                finishSend(200, bodyData)
                return
            }
            if method == "GET" && path == "/v1/sessions/search" {
                maybeRefreshBeforeServing()
                let q = queryItems["q"] ?? ""
                let tools = (queryItems["tool"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                let days = Int(queryItems["days"] ?? "0") ?? 0
                let limit = Int(queryItems["limit"] ?? "30") ?? 30
                let scopeNode = relayEnabled ? nil : identity.nodeID
                let rows = store.querySessions(AISessionQueryFilter(query: q, nodeID: scopeNode, tools: tools, days: days, limit: limit, includeTurns: false))
                let payload = WorkerSearchResponse(ok: true, sessions: rows.map(\.summaryOnly))
                let bodyData = (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
                finishSend(200, bodyData)
                return
            }
            if method == "GET" && path == "/v1/sessions/detail" {
                guard let id = queryItems["id"], !id.isEmpty,
                      let detail = store.sessionDetail(globalID: id),
                      relayEnabled || detail.nodeID == identity.nodeID else {
                    finishObj(404, ["ok": false, "error": "not_found"])
                    return
                }
                let payload = WorkerDetailResponse(ok: true, session: detail)
                let bodyData = (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
                finishSend(200, bodyData)
                return
            }
        }

        finishObj(404, ["ok": false, "error": "not_found"])
    }

    private func maybeRefreshBeforeServing() {
        guard let onBeforeServeSessions else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let shouldRun = lock.withLock { () -> Bool in
            guard nowMs - lastRefreshMs >= 2000 else { return false }
            lastRefreshMs = nowMs
            return true
        }
        if shouldRun {
            onBeforeServeSessions()
        }
    }

    private func loadTicket() -> PrismPairTicket? {
        guard let data = try? Data(contentsOf: ticketURL) else { return nil }
        return try? JSONDecoder().decode(PrismPairTicket.self, from: data)
    }

    private func deleteTicket() {
        try? FileManager.default.removeItem(at: ticketURL)
    }

    private func loadAuthorizedMasters() -> [PrismAuthorizedMaster] {
        guard let data = try? Data(contentsOf: mastersURL),
              let list = try? JSONDecoder().decode([PrismAuthorizedMaster].self, from: data) else {
            return []
        }
        return list
    }

    private struct WorkerChangesResponse: Encodable {
        let ok: Bool
        let nodeID: String
        let nodeName: String
        let nextCursorMs: Int64
        let nextCursorID: String?
        let summaryOnly: Bool?
        let hasMore: Bool
        let sessions: [CanonicalSession]

        enum CodingKeys: String, CodingKey {
            case ok
            case nodeID = "node_id"
            case nodeName = "node_name"
            case nextCursorMs = "next_cursor_ms"
            case nextCursorID = "next_cursor_id"
            case summaryOnly = "summary_only"
            case hasMore = "has_more"
            case sessions
        }
    }

    private struct WorkerSearchResponse: Encodable {
        let ok: Bool
        let sessions: [CanonicalSession]
    }

    private struct WorkerDetailResponse: Encodable {
        let ok: Bool
        let session: CanonicalSession
    }

    private func sendJSON(_ conn: NWConnection, status: Int, obj: [String: Any], keepAlive: Bool = false, acceptGzip: Bool = false) {
        let body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        sendJSONData(conn, status: status, body: body, keepAlive: keepAlive, acceptGzip: acceptGzip, onKeepAliveReady: nil)
    }

    private func sendJSONData(
        _ conn: NWConnection,
        status: Int,
        body: Data,
        keepAlive: Bool,
        acceptGzip: Bool,
        onKeepAliveReady: (() -> Void)?
    ) {
        let reason: String = switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 413: "Payload Too Large"
        default: "Status"
        }
        var payload = body
        var encodingHeader = ""
        if acceptGzip && body.count >= 512, let compressed = Self.gzipCompress(body), compressed.count < body.count {
            payload = compressed
            encodingHeader = "Content-Encoding: gzip\r\nVary: Accept-Encoding\r\n"
        }
        let canKeepAlive = keepAlive && onKeepAliveReady != nil
        let connHeader = canKeepAlive ? "keep-alive" : "close"
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\n\(encodingHeader)Content-Length: \(payload.count)\r\nConnection: \(connHeader)\r\n\r\n"
        var full = Data(header.utf8)
        full.append(payload)
        if canKeepAlive {
            conn.send(content: full, isComplete: false, completion: .contentProcessed { [weak self] error in
                guard let self else { conn.cancel(); return }
                if error != nil {
                    self.untrackAndCancel(conn)
                    return
                }
                onKeepAliveReady?()
            })
            return
        }
        // Send with .finalMessage and wait for peer EOF before cancelling so large
        // responses flush cleanly with TCP FIN instead of RST truncation.
        conn.send(content: full, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
            guard let self else {
                conn.cancel()
                return
            }
            var closed = false
            let closeOnce = {
                guard !closed else { return }
                closed = true
                self.untrackAndCancel(conn)
            }
            if error != nil {
                closeOnce()
                return
            }
            conn.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, isComplete, recvErr in
                if isComplete || recvErr != nil {
                    closeOnce()
                } else {
                    self.queue.asyncAfter(deadline: .now() + 0.25) {
                        closeOnce()
                    }
                }
            }
            self.queue.asyncAfter(deadline: .now() + 5.0) {
                closeOnce()
            }
        })
    }

    // RFC 1952 Gzip compression using Apple Compression framework (raw DEFLATE + CRC32 + ISIZE).
    static func gzipCompress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let dstCapacity = max(64, data.count + (data.count / 16) + 64)
        var deflated = Data(count: dstCapacity)
        let encodedCount = deflated.withUnsafeMutableBytes { dst -> Int in
            data.withUnsafeBytes { src -> Int in
                guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress,
                      let srcBase = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(
                    dstBase, dstCapacity,
                    srcBase, data.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        guard encodedCount > 0 else { return nil }
        let crc = ieeeCRC32(data)
        var out = Data(capacity: 10 + encodedCount + 8)
        out.append(contentsOf: [0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF])
        out.append(deflated.prefix(encodedCount))
        var crcLE = crc.littleEndian
        withUnsafeBytes(of: &crcLE) { out.append(contentsOf: $0) }
        var sizeLE = UInt32(truncatingIfNeeded: data.count).littleEndian
        withUnsafeBytes(of: &sizeLE) { out.append(contentsOf: $0) }
        return out
    }

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func ieeeCRC32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crc32Table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}
