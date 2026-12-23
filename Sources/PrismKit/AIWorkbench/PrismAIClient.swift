// SPDX-License-Identifier: MIT

import Foundation

enum PrismAIClientError: LocalizedError, Sendable {
    case httpError(status: Int, code: String, message: String)
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .httpError(_, _, let message): message
        case .invalidURL: L("本地 AI 接口地址无效。")
        }
    }

    var isInsufficientDisk: Bool {
        if case .httpError(let status, let code, _) = self {
            return status == 507 || code == "insufficient_disk"
        }
        return false
    }

    var isLocalEditsConflict: Bool {
        if case .httpError(let status, let code, _) = self {
            return status == 409 || code == "local_edits_present"
        }
        return false
    }

    var isCrossVolumeCopy: Bool {
        if case .httpError(_, let code, _) = self {
            return code == "ERR_CROSS_VOLUME_COPY"
        }
        return false
    }

    var isFormatIncompatible: Bool {
        if case .httpError(_, let code, _) = self {
            return code == "ERR_FORMAT_INCOMPATIBLE"
        }
        return false
    }

    var isTargetReadOnly: Bool {
        if case .httpError(_, let code, _) = self {
            return code == "ERR_TARGET_READONLY"
        }
        return false
    }

    var isPrivateKeyBlocked: Bool {
        if case .httpError(let status, let code, _) = self {
            return status == 422 || code == "ERR_PRIVATE_KEY_BLOCKED"
        }
        return false
    }

    var isCoreBudgetExceeded: Bool {
        if case .httpError(_, let code, _) = self {
            return code == "ERR_CORE_BUDGET_EXCEEDED"
        }
        return false
    }

    var isOpenBotReadOnly: Bool {
        if case .httpError(_, let code, _) = self {
            return code == "ERR_OPENBOT_READONLY"
        }
        return false
    }

    var isWikiProtected: Bool {
        if case .httpError(_, let code, _) = self {
            return code == "ERR_WIKI_PROTECTED"
        }
        return false
    }

    var isPublicIpForbidden: Bool {
        if case .httpError(_, let code, _) = self {
            return code == "ERR_PUBLIC_IP_FORBIDDEN"
        }
        return false
    }

    var isPeerRevoked: Bool {
        if case .httpError(_, let code, _) = self {
            return code == "ERR_PEER_REVOKED"
        }
        return false
    }

    var isPairingCooldown: Bool {
        if case .httpError(_, let code, _) = self {
            return code == "ERR_PAIRING_COOLDOWN"
        }
        return false
    }

    var isIdentityMismatch: Bool {
        if case .httpError(_, let code, _) = self {
            return code == "ERR_IDENTITY_MISMATCH"
        }
        return false
    }

    var isNetworkTrustDisabled: Bool {
        if case .httpError(_, _, let message) = self {
            return message.contains("ERR_NETWORK_TRUST_DISABLED")
        }
        return false
    }
}

final class PrismAIClient: @unchecked Sendable {
    let endpoint: AISidecarEndpoint
    private let session: URLSession
    private let streamSession: URLSession

    init(endpoint: AISidecarEndpoint) {
        self.endpoint = endpoint

        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:] // Never send 127.0.0.1 through system HTTP proxy.
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: cfg)

        let streamCfg = URLSessionConfiguration.ephemeral
        streamCfg.connectionProxyDictionary = [:]
        streamCfg.timeoutIntervalForRequest = 300
        streamCfg.timeoutIntervalForResource = 3600
        self.streamSession = URLSession(configuration: streamCfg)
    }

    deinit {
        session.invalidateAndCancel()
        streamSession.invalidateAndCancel()
    }

    private func makeRequest(path: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = endpoint.port
        components.path = path
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else {
            throw PrismAIClientError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    private func sendJSON<T: Decodable>(_ type: T.Type, path: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil) async throws -> T {
        let req = try makeRequest(path: path, method: method, query: query, body: body)
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let errObj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
            let code = (errObj?["error"] as? String) ?? "http_\(status)"
            let msg = (errObj?["message"] as? String) ?? "HTTP \(status)"
            throw PrismAIClientError.httpError(status: status, code: code, message: AIHostBindingHelper.redactTokens(msg))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func hello() async throws -> AISystemHello {
        try await sendJSON(AISystemHello.self, path: "/v1/system/hello")
    }

    func hardware() async throws -> AIHardwareInfo {
        try await sendJSON(AIHardwareInfo.self, path: "/v1/system/hardware")
    }

    func logs(source: AILogSource? = nil) async throws -> [AILogLine] {
        struct Resp: Decodable { let logs: [AILogLine] }
        let query = source.map { [URLQueryItem(name: "source", value: $0.rawValue)] } ?? []
        return try await sendJSON(Resp.self, path: "/v1/system/logs", query: query).logs
    }

    func clearLogs(source: AILogSource? = nil) async throws {
        struct Ok: Decodable { let ok: Bool }
        let query = source.map { [URLQueryItem(name: "source", value: $0.rawValue)] } ?? []
        _ = try await sendJSON(Ok.self, path: "/v1/system/logs", method: "DELETE", query: query)
    }

    func runtimeStatus() async throws -> AIRuntimeStatus {
        try await sendJSON(AIRuntimeStatus.self, path: "/v1/runtime/status")
    }

    func detectRuntime() async throws -> AIRuntimeStatus {
        try await sendJSON(AIRuntimeStatus.self, path: "/v1/runtime/detect", method: "POST")
    }

    func startRuntime() async throws -> AIRuntimeStatus {
        try await sendJSON(AIRuntimeStatus.self, path: "/v1/runtime/start", method: "POST")
    }

    func stopRuntime() async throws -> AIRuntimeStatus {
        try await sendJSON(AIRuntimeStatus.self, path: "/v1/runtime/stop", method: "POST")
    }

    func patchRuntimeConfig(_ patch: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: patch)
        let req = try makeRequest(path: "/v1/runtime/config", method: "PATCH", body: data)
        let (_, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw PrismAIClientError.httpError(status: status, code: "config_patch_failed", message: "HTTP \(status)")
        }
    }

    func installedModels() async throws -> ([AIInstalledModel], Bool) {
        struct Resp: Decodable {
            let models: [AIInstalledModel]
            let offline_read_only: Bool
        }
        let resp = try await sendJSON(Resp.self, path: "/v1/models/installed")
        return (resp.models, resp.offline_read_only)
    }

    func runningModels() async throws -> [AIRunningModelState] {
        struct Resp: Decodable { let models: [AIRunningModelState] }
        return try await sendJSON(Resp.self, path: "/v1/models/running").models
    }

    func showModel(name: String) async throws -> AIModelShowInfo {
        let body = try JSONSerialization.data(withJSONObject: ["name": name])
        return try await sendJSON(AIModelShowInfo.self, path: "/v1/models/show", method: "POST", body: body)
    }

    func unloadModel(name: String) async throws {
        struct Resp: Decodable { let ok: Bool }
        let body = try JSONSerialization.data(withJSONObject: ["name": name])
        _ = try await sendJSON(Resp.self, path: "/v1/models/unload", method: "POST", body: body)
    }

    func unloadAllModels() async throws -> Int {
        struct Resp: Decodable { let ok: Bool; let unloaded_count: Int }
        let body = try JSONSerialization.data(withJSONObject: ["all": true])
        return try await sendJSON(Resp.self, path: "/v1/models/unload", method: "POST", body: body).unloaded_count
    }

    func deleteModel(name: String) async throws {
        struct Resp: Decodable { let ok: Bool }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/:?#[]@!$&'()*+,;=")
        let encoded = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
        _ = try await sendJSON(Resp.self, path: "/v1/models/\(encoded)", method: "DELETE")
    }

    func searchModels(
        source: AIModelRegistrySource,
        query: String,
        mirror: String?,
        page: Int = 1,
        pageSize: Int = 30,
        sort: AIModelSortOrder = .popular,
        category: String? = nil,
        forceRefresh: Bool = false
    ) async throws -> AIModelSearchPage {
        var items = [
            URLQueryItem(name: "source", value: source.rawValue),
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "page", value: String(max(1, page))),
            URLQueryItem(name: "page_size", value: String(min(max(1, pageSize), 500))),
            URLQueryItem(name: "sort", value: sort.rawValue),
        ]
        if let mirror, !mirror.isEmpty {
            items.append(URLQueryItem(name: "mirror", value: mirror))
        }
        if let category, !category.isEmpty {
            items.append(URLQueryItem(name: "category", value: category))
        }
        if forceRefresh {
            items.append(URLQueryItem(name: "refresh", value: "true"))
        }
        return try await sendJSON(AIModelSearchPage.self, path: "/v1/models/search", query: items)
    }

    func fetchVariants(source: AIModelRegistrySource, repoID: String, mirror: String?) async throws -> [AIQuantizationVariant] {
        struct Resp: Decodable { let variants: [AIQuantizationVariant] }
        var items = [
            URLQueryItem(name: "source", value: source.rawValue),
            URLQueryItem(name: "repo_id", value: repoID),
        ]
        if let mirror, !mirror.isEmpty {
            items.append(URLQueryItem(name: "mirror", value: mirror))
        }
        return try await sendJSON(Resp.self, path: "/v1/models/variants", query: items).variants
    }

    func listJobs() async throws -> [AIModelDownloadJob] {
        struct Resp: Decodable { let jobs: [AIModelDownloadJob] }
        return try await sendJSON(Resp.self, path: "/v1/models/jobs").jobs
    }

    func pullModel(
        pullRef: String,
        source: AIModelRegistrySource,
        mode: AIDownloadMode? = nil,
        estimatedBytes: Int64? = nil,
        downloadURLs: [String] = [],
        files: [AIDownloadFileSpec] = [],
        repoID: String? = nil,
        mirrorURL: String? = nil,
        localTag: String? = nil
    ) async throws -> AIModelDownloadJob {
        var payload: [String: Any] = [
            "pull_ref": pullRef,
            "source": source.rawValue,
            "download_urls": downloadURLs,
            "files": files.map(\.dictionary),
        ]
        if let mode { payload["mode"] = mode.rawValue }
        if let estimatedBytes, estimatedBytes > 0 { payload["estimated_bytes"] = estimatedBytes }
        if let repoID, !repoID.isEmpty { payload["repo_id"] = repoID }
        if let mirrorURL, !mirrorURL.isEmpty { payload["mirror_url"] = mirrorURL }
        if let localTag, !localTag.isEmpty { payload["local_tag"] = localTag }
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AIModelDownloadJob.self, path: "/v1/models/pull", method: "POST", body: body)
    }

    func resumeJob(id: String) async throws -> AIModelDownloadJob {
        try await sendJSON(
            AIModelDownloadJob.self,
            path: "/v1/models/jobs/\(encodePathSegment(id))/resume",
            method: "POST",
            body: Data("{}".utf8)
        )
    }

    func attachAria2(rpcURL: String, secret: String, owner: String = "prismkit", pid: Int = Int(getpid())) async throws -> AIAria2Status {
        let body = try JSONSerialization.data(withJSONObject: [
            "rpc_url": rpcURL,
            "secret": secret,
            "owner": owner,
            "pid": pid,
        ])
        return try await sendJSON(AIAria2Status.self, path: "/v1/runtime/aria2/attach", method: "POST", body: body)
    }

    func detachAria2() async throws -> AIAria2Status {
        try await sendJSON(AIAria2Status.self, path: "/v1/runtime/aria2/attach", method: "DELETE")
    }

    func aria2Status() async throws -> AIAria2Status {
        try await sendJSON(AIAria2Status.self, path: "/v1/runtime/aria2/status")
    }

    func cancelJob(id: String, deletePartial: Bool) async throws -> AIModelDownloadJob {
        try await sendJSON(
            AIModelDownloadJob.self,
            path: "/v1/models/jobs/\(id)",
            method: "DELETE",
            query: [URLQueryItem(name: "delete_partial", value: deletePartial ? "true" : "false")]
        )
    }

    func eventsStream() async throws -> URLSession.AsyncBytes {
        let req = try makeRequest(path: "/v1/events")
        let (bytes, resp) = try await streamSession.bytes(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw PrismAIClientError.httpError(status: status, code: "sse_failed", message: "SSE HTTP \(status)")
        }
        return bytes
    }

    func quickTestStream(_ request: AIBenchmarkRequest) async throws -> URLSession.AsyncBytes {
        let body = try JSONEncoder().encode(request)
        let req = try makeRequest(path: "/v1/models/quick-test/stream", method: "POST", body: body)
        let (bytes, resp) = try await streamSession.bytes(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw PrismAIClientError.httpError(status: status, code: "benchmark_failed", message: "HTTP \(status)")
        }
        return bytes
    }

    // MARK: - Phase 2: Skills API

    private func encodePathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/:?#[]@!$&'()*+,;=")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    func fetchSkillsMatrix() async throws -> AISkillsMatrixResponse {
        try await sendJSON(AISkillsMatrixResponse.self, path: "/v1/skills/matrix")
    }

    func fetchSkillDetail(id: String) async throws -> AISkillDetail {
        try await sendJSON(AISkillDetail.self, path: "/v1/skills/\(encodePathSegment(id))")
    }

    func fetchSkillConflicts() async throws -> [AISkillConflictItem] {
        struct Resp: Decodable { let conflicts: [AISkillConflictItem] }
        return try await sendJSON(Resp.self, path: "/v1/skills/conflicts").conflicts
    }

    func adoptSkill(sourcePath: String, slug: String?, agentID: String?, relink: Bool) async throws -> AISkillSummary {
        var payload: [String: Any] = ["source_path": sourcePath, "relink": relink]
        if let slug, !slug.isEmpty { payload["slug"] = slug }
        if let agentID, !agentID.isEmpty { payload["agent_id"] = agentID }
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AISkillSummary.self, path: "/v1/skills/adopt", method: "POST", body: body)
    }

    func deploySkills(skillIDs: [String], agentIDs: [String], mode: AISkillDeployMode? = nil) async throws -> AIBatchSkillOpResult {
        var payload: [String: Any] = ["skill_ids": skillIDs, "agent_ids": agentIDs]
        if let mode { payload["mode"] = mode.rawValue }
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AIBatchSkillOpResult.self, path: "/v1/skills/deploy", method: "POST", body: body)
    }

    func undeploySkills(skillIDs: [String], agentIDs: [String], force: Bool = false) async throws -> AIBatchSkillOpResult {
        let body = try JSONSerialization.data(withJSONObject: [
            "skill_ids": skillIDs,
            "agent_ids": agentIDs,
            "force": force,
        ])
        return try await sendJSON(AIBatchSkillOpResult.self, path: "/v1/skills/undeploy", method: "POST", body: body)
    }

    func deployEnabledSkills(skillIDs: [String] = [], agentIDs: [String] = []) async throws -> AIBatchSkillOpResult {
        let body = try JSONSerialization.data(withJSONObject: [
            "skill_ids": skillIDs,
            "agent_ids": agentIDs,
        ])
        return try await sendJSON(AIBatchSkillOpResult.self, path: "/v1/skills/deploy-enabled", method: "POST", body: body)
    }

    func deleteSkill(id: String) async throws -> AIDeleteSkillResponse {
        try await sendJSON(AIDeleteSkillResponse.self, path: "/v1/skills/\(encodePathSegment(id))", method: "DELETE")
    }

    func deleteUnmanagedSkill(agentID: String, slug: String, path: String) async throws -> AIDeleteUnmanagedSkillResponse {
        let body = try JSONSerialization.data(withJSONObject: [
            "agent_id": agentID,
            "slug": slug,
            "path": path,
        ])
        return try await sendJSON(AIDeleteUnmanagedSkillResponse.self, path: "/v1/skills/delete-unmanaged", method: "POST", body: body)
    }

    func syncSkills(agentID: String? = nil, mode: AISkillDeployMode? = nil) async throws -> (Int, Int) {
        struct Resp: Decodable {
            let repaired_links: Int
            let refreshed_copies: Int
        }
        var payload: [String: Any] = [:]
        if let agentID { payload["agent_id"] = agentID }
        if let mode { payload["mode"] = mode.rawValue }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let r = try await sendJSON(Resp.self, path: "/v1/skills/sync", method: "POST", body: body)
        return (r.repaired_links, r.refreshed_copies)
    }

    func pauseSkill(skillID: String, pausedHere: Bool?, localOnly: Bool?) async throws -> AISkillSummary {
        var payload: [String: Any] = ["skill_id": skillID]
        if let pausedHere { payload["paused_here"] = pausedHere }
        if let localOnly { payload["local_only"] = localOnly }
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AISkillSummary.self, path: "/v1/skills/pause", method: "POST", body: body)
    }

    func resolveSkillConflict(skillID: String, agentID: String, resolution: AISkillConflictResolution) async throws {
        struct Ok: Decodable { let ok: Bool }
        let body = try JSONSerialization.data(withJSONObject: [
            "skill_id": skillID,
            "agent_id": agentID,
            "resolution": resolution.rawValue,
        ])
        _ = try await sendJSON(Ok.self, path: "/v1/skills/resolve", method: "POST", body: body)
    }

    func createSkill(slug: String, name: String, description: String, body: String, tags: [String]) async throws -> AISkillSummary {
        let payload: [String: Any] = [
            "slug": slug,
            "name": name,
            "description": description,
            "body": body,
            "tags": tags,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AISkillSummary.self, path: "/v1/skills/create", method: "POST", body: data)
    }

    func importSkill(source: String, slug: String?, subpath: String?) async throws -> AISkillSummary {
        var payload: [String: Any] = ["source": source]
        if let slug, !slug.isEmpty { payload["slug"] = slug }
        if let subpath, !subpath.isEmpty { payload["subpath"] = subpath }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AISkillSummary.self, path: "/v1/skills/import", method: "POST", body: data)
    }

    func addSkillProject(name: String, path: String, mode: AISkillDeployMode) async throws -> AISkillProjectDir {
        let data = try JSONSerialization.data(withJSONObject: [
            "name": name,
            "path": path,
            "mode": mode.rawValue,
        ])
        return try await sendJSON(AISkillProjectDir.self, path: "/v1/skills/projects", method: "POST", body: data)
    }

    func removeSkillProject(id: String) async throws {
        struct Ok: Decodable { let ok: Bool }
        _ = try await sendJSON(Ok.self, path: "/v1/skills/projects/\(encodePathSegment(id))", method: "DELETE")
    }

    func adoptSkillsBatch(allUnmanaged: Bool, skipExisting: Bool = true, relinkWritable: Bool = true) async throws -> AISkillAdoptBatchResponse {
        let data = try JSONSerialization.data(withJSONObject: [
            "all_unmanaged": allUnmanaged,
            "skip_existing": skipExisting,
            "relink_writable": relinkWritable,
        ])
        return try await sendJSON(AISkillAdoptBatchResponse.self, path: "/v1/skills/adopt-batch", method: "POST", body: data)
    }

    func resolveSkillsBatch(resolution: AISkillConflictResolution, onlyBroken: Bool, skillIDs: [String] = []) async throws -> AISkillResolveBatchResponse {
        let data = try JSONSerialization.data(withJSONObject: [
            "resolution": resolution.rawValue,
            "only_broken": onlyBroken,
            "skill_ids": skillIDs,
        ])
        return try await sendJSON(AISkillResolveBatchResponse.self, path: "/v1/skills/resolve-batch", method: "POST", body: data)
    }

    func pauseSkillsBatch(skillIDs: [String] = [], pausedHere: Bool) async throws -> AISkillPauseBatchResponse {
        let data = try JSONSerialization.data(withJSONObject: [
            "skill_ids": skillIDs,
            "paused_here": pausedHere,
        ])
        return try await sendJSON(AISkillPauseBatchResponse.self, path: "/v1/skills/pause-batch", method: "POST", body: data)
    }

    func discoverSkills(tab: AIDiscoverTab, query: String, page: Int = 0, limit: Int = 30, refresh: Bool = false) async throws -> AIDiscoverSkillsResponse {
        let items = [
            URLQueryItem(name: "tab", value: tab.rawValue),
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "refresh", value: refresh ? "true" : "false"),
        ]
        return try await sendJSON(AIDiscoverSkillsResponse.self, path: "/v1/skills/discover", query: items)
    }

    func installRemoteSkill(source: String, skillID: String, slug: String? = nil, refSHA: String? = nil, targetAgents: [String] = []) async throws -> AISkillSummary {
        var payload: [String: Any] = [
            "source": source,
            "skill_id": skillID,
            "target_agents": targetAgents,
        ]
        if let slug, !slug.isEmpty { payload["slug"] = slug }
        if let refSHA, !refSHA.isEmpty { payload["ref_sha"] = refSHA }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AISkillSummary.self, path: "/v1/skills/install-remote", method: "POST", body: data)
    }

    func checkSkillUpdates(skillIDs: [String] = []) async throws -> AISkillCheckUpdatesResponse {
        let data = try JSONSerialization.data(withJSONObject: ["skill_ids": skillIDs])
        return try await sendJSON(AISkillCheckUpdatesResponse.self, path: "/v1/skills/check-updates", method: "POST", body: data)
    }

    func fetchSkillVersions(id: String) async throws -> AISkillVersionsResponse {
        try await sendJSON(AISkillVersionsResponse.self, path: "/v1/skills/\(encodePathSegment(id))/versions")
    }

    func switchSkillVersion(id: String, targetRef: String, forceReplaceEdits: Bool) async throws -> AISkillSummary {
        let data = try JSONSerialization.data(withJSONObject: [
            "target_ref": targetRef,
            "force_replace_edits": forceReplaceEdits,
        ])
        return try await sendJSON(AISkillSummary.self, path: "/v1/skills/\(encodePathSegment(id))/switch-version", method: "POST", body: data)
    }

    func updateAllSkills(forceReplaceEdits: Bool = false) async throws -> AISkillUpdateAllResponse {
        let data = try JSONSerialization.data(withJSONObject: ["force_replace_edits": forceReplaceEdits])
        return try await sendJSON(AISkillUpdateAllResponse.self, path: "/v1/skills/update-all", method: "POST", body: data)
    }

    // MARK: - Phase 2: MCP API

    func fetchMCPServers() async throws -> ([AIMCPServerRecord], String) {
        struct Resp: Decodable {
            let servers: [AIMCPServerRecord]
            let secret_backend: String
        }
        let r = try await sendJSON(Resp.self, path: "/v1/mcp/servers")
        return (r.servers, r.secret_backend)
    }

    func createMCPServer(_ payload: [String: Any]) async throws -> AIMCPServerRecord {
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AIMCPServerRecord.self, path: "/v1/mcp/servers", method: "POST", body: data)
    }

    func patchMCPServer(id: String, payload: [String: Any]) async throws -> AIMCPServerRecord {
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AIMCPServerRecord.self, path: "/v1/mcp/servers/\(encodePathSegment(id))", method: "PATCH", body: data)
    }

    func deleteMCPServer(id: String, removeFromAgents: Bool = true) async throws -> AIDeleteMCPServerResponse {
        try await sendJSON(
            AIDeleteMCPServerResponse.self,
            path: "/v1/mcp/servers/\(encodePathSegment(id))",
            method: "DELETE",
            query: [URLQueryItem(name: "remove_from_agents", value: removeFromAgents ? "true" : "false")]
        )
    }

    func setMCPServerAgent(id: String, agentID: String, enabled: Bool, syncNow: Bool = true) async throws -> AISetMCPServerAgentsResponse {
        let data = try JSONSerialization.data(withJSONObject: [
            "agent_id": agentID,
            "enabled": enabled,
            "sync_now": syncNow,
        ])
        return try await sendJSON(
            AISetMCPServerAgentsResponse.self,
            path: "/v1/mcp/servers/\(encodePathSegment(id))/agents",
            method: "POST",
            body: data
        )
    }

    func setMCPServerAgentsList(id: String, agentIDs: [String], syncNow: Bool = true) async throws -> AISetMCPServerAgentsResponse {
        let data = try JSONSerialization.data(withJSONObject: [
            "agent_ids": agentIDs,
            "sync_now": syncNow,
        ])
        return try await sendJSON(
            AISetMCPServerAgentsResponse.self,
            path: "/v1/mcp/servers/\(encodePathSegment(id))/agents",
            method: "POST",
            body: data
        )
    }

    func applyEnabledMCP(serverIDs: [String] = [], agentIDs: [String] = []) async throws -> AIApplyEnabledMCPResponse {
        let data = try JSONSerialization.data(withJSONObject: [
            "server_ids": serverIDs,
            "agent_ids": agentIDs,
        ])
        return try await sendJSON(AIApplyEnabledMCPResponse.self, path: "/v1/mcp/apply-enabled", method: "POST", body: data)
    }

    func deleteDiscoveredMCP(sourceAgent: String, name: String) async throws -> AIDeleteDiscoveredMCPResponse {
        let data = try JSONSerialization.data(withJSONObject: [
            "source_agent": sourceAgent,
            "name": name,
        ])
        return try await sendJSON(AIDeleteDiscoveredMCPResponse.self, path: "/v1/mcp/discovered/delete", method: "POST", body: data)
    }

    // MARK: - Unified Agents API

    func fetchAgents() async throws -> AIAgentsListResponse {
        try await sendJSON(AIAgentsListResponse.self, path: "/v1/agents")
    }

    func patchAgent(
        id: String,
        enabled: Bool? = nil,
        skillsMode: AISkillDeployMode? = nil,
        customSkillsDir: String?? = nil,
        customMCPConfigPath: String?? = nil
    ) async throws -> AIUnifiedAgentInfo {
        var payload: [String: Any] = [:]
        if let enabled { payload["enabled"] = enabled }
        if let skillsMode { payload["skills_mode"] = skillsMode.rawValue }
        if let customSkillsDir {
            payload["custom_skills_dir"] = customSkillsDir ?? NSNull()
        }
        if let customMCPConfigPath {
            payload["custom_mcp_config_path"] = customMCPConfigPath ?? NSNull()
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AIUnifiedAgentInfo.self, path: "/v1/agents/\(encodePathSegment(id))", method: "PATCH", body: data)
    }

    func batchUpdateAgents(preset: String) async throws -> AIAgentsListResponse {
        let data = try JSONSerialization.data(withJSONObject: ["preset": preset])
        return try await sendJSON(AIAgentsListResponse.self, path: "/v1/agents/batch", method: "POST", body: data)
    }

    func createCustomAgent(
        name: String,
        enabled: Bool = true,
        skillsDir: String?,
        mcpConfigPath: String?,
        mcpFormat: String = "claude_json",
        deployMode: AISkillDeployMode = .symlink
    ) async throws -> AIUnifiedAgentInfo {
        var payload: [String: Any] = [
            "name": name,
            "enabled": enabled,
            "mcp_format": mcpFormat,
            "deploy_mode": deployMode.rawValue,
        ]
        if let skillsDir, !skillsDir.isEmpty { payload["skills_dir"] = skillsDir }
        if let mcpConfigPath, !mcpConfigPath.isEmpty { payload["mcp_config_path"] = mcpConfigPath }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AIUnifiedAgentInfo.self, path: "/v1/agents/custom", method: "POST", body: data)
    }

    func deleteCustomAgent(id: String) async throws {
        struct Ok: Decodable { let ok: Bool }
        _ = try await sendJSON(Ok.self, path: "/v1/agents/custom/\(encodePathSegment(id))", method: "DELETE")
    }

    func setupAllAgents(agentIDs: [String] = [], applySkills: Bool = true, applyMCP: Bool = true) async throws -> AISetupAllAgentsResponse {
        let data = try JSONSerialization.data(withJSONObject: [
            "agent_ids": agentIDs,
            "apply_skills": applySkills,
            "apply_mcp": applyMCP,
        ])
        return try await sendJSON(AISetupAllAgentsResponse.self, path: "/v1/agents/setup-all", method: "POST", body: data)
    }

    func fetchMCPDiscovered() async throws -> AIMCPDiscoveredResponse {
        try await sendJSON(AIMCPDiscoveredResponse.self, path: "/v1/mcp/discovered")
    }

    func setMCPSecret(serverID: String, key: String, value: String, scope: String) async throws -> AIMCPServerRecord {
        let data = try JSONSerialization.data(withJSONObject: [
            "server_id": serverID,
            "key": key,
            "value": value,
            "scope": scope,
        ])
        return try await sendJSON(AIMCPServerRecord.self, path: "/v1/mcp/secrets", method: "POST", body: data)
    }

    func migrateMCPPlaintext(sourceAgent: String, name: String) async throws -> (AIMCPServerRecord, [String]) {
        struct Resp: Decodable {
            let server: AIMCPServerRecord
            let migrated_keys: [String]
        }
        let data = try JSONSerialization.data(withJSONObject: ["source_agent": sourceAgent, "name": name])
        let r = try await sendJSON(Resp.self, path: "/v1/mcp/migrate-plaintext", method: "POST", body: data)
        return (r.server, r.migrated_keys)
    }

    func probeMCPServer(id: String) async throws -> AIMCPProbeResult {
        let data = try JSONSerialization.data(withJSONObject: ["server_id": id])
        return try await sendJSON(AIMCPProbeResult.self, path: "/v1/mcp/probe", method: "POST", body: data)
    }

    func previewMCPSync(agentIDs: [String] = []) async throws -> [AIMCPTargetDiff] {
        struct Resp: Decodable { let targets: [AIMCPTargetDiff] }
        let data = try JSONSerialization.data(withJSONObject: ["agent_ids": agentIDs])
        return try await sendJSON(Resp.self, path: "/v1/mcp/sync/preview", method: "POST", body: data).targets
    }

    func applyMCPSync(agentIDs: [String] = []) async throws -> AIMCPSyncApplyResult {
        let data = try JSONSerialization.data(withJSONObject: ["agent_ids": agentIDs])
        return try await sendJSON(AIMCPSyncApplyResult.self, path: "/v1/mcp/sync/apply", method: "POST", body: data)
    }

    func fetchMCPBackups() async throws -> [AIMCPBackupEntry] {
        struct Resp: Decodable { let backups: [AIMCPBackupEntry] }
        return try await sendJSON(Resp.self, path: "/v1/mcp/backups").backups
    }

    func rollbackMCPBackup(id: String) async throws -> AIMCPBackupEntry {
        let data = try JSONSerialization.data(withJSONObject: ["backup_id": id])
        return try await sendJSON(AIMCPBackupEntry.self, path: "/v1/mcp/rollback", method: "POST", body: data)
    }

    func fetchMCPOpenBotExport(serverID: String) async throws -> AIMCPOpenBotExport {
        try await sendJSON(AIMCPOpenBotExport.self, path: "/v1/mcp/servers/\(encodePathSegment(serverID))/openbot-export")
    }

    func importMCPBatch(migratePlaintext: Bool = true) async throws -> AIMCPImportBatchResponse {
        let data = try JSONSerialization.data(withJSONObject: [
            "items": [],
            "migrate_plaintext": migratePlaintext,
        ])
        return try await sendJSON(AIMCPImportBatchResponse.self, path: "/v1/mcp/import-batch", method: "POST", body: data)
    }

    func toggleMCPBatch(serverIDs: [String] = [], enabled: Bool) async throws -> AIMCPToggleBatchResponse {
        let data = try JSONSerialization.data(withJSONObject: [
            "server_ids": serverIDs,
            "enabled": enabled,
        ])
        return try await sendJSON(AIMCPToggleBatchResponse.self, path: "/v1/mcp/toggle-batch", method: "POST", body: data)
    }

    func probeAllMCPServers() async throws -> AIMCPProbeAllResponse {
        let data = Data("{}".utf8)
        return try await sendJSON(AIMCPProbeAllResponse.self, path: "/v1/mcp/probe-all", method: "POST", body: data)
    }

    // MARK: - Unified Local Model Hub API

    func scanModelHub() async throws -> AIModelHubScanSummary {
        try await sendJSON(AIModelHubScanSummary.self, path: "/v1/models/hub/scan", method: "POST", body: Data("{}".utf8))
    }

    func fetchModelHubAssets(category: String? = nil, sourceTool: String? = nil, query: String? = nil) async throws -> [AIModelHubAsset] {
        struct Resp: Decodable { let assets: [AIModelHubAsset] }
        var items: [URLQueryItem] = []
        if let category, !category.isEmpty { items.append(URLQueryItem(name: "category", value: category)) }
        if let sourceTool, !sourceTool.isEmpty { items.append(URLQueryItem(name: "source_tool", value: sourceTool)) }
        if let query, !query.isEmpty { items.append(URLQueryItem(name: "query", value: query)) }
        return try await sendJSON(Resp.self, path: "/v1/models/hub/assets", query: items).assets
    }

    func fetchModelHubUnmanaged() async throws -> [AIModelHubAsset] {
        struct Resp: Decodable { let items: [AIModelHubAsset] }
        return try await sendJSON(Resp.self, path: "/v1/models/hub/unmanaged").items
    }

    func ignoreModelHubUnmanaged(path: String) async throws {
        struct Ok: Decodable { let ok: Bool }
        let body = try JSONSerialization.data(withJSONObject: ["path": path])
        _ = try await sendJSON(Ok.self, path: "/v1/models/hub/ignore", method: "POST", body: body)
    }

    func fetchModelHubAssetDetail(id: String) async throws -> AIModelHubAssetDetail {
        try await sendJSON(AIModelHubAssetDetail.self, path: "/v1/models/hub/assets/\(encodePathSegment(id))")
    }

    func adoptModelHubAssets(paths: [String], mode: String? = nil, allowCrossVolumeCopy: Bool = false) async throws -> AIModelHubAdoptResult {
        let items: [[String: Any]] = paths.map { p in
            var obj: [String: Any] = ["path": p]
            if let mode { obj["mode"] = mode }
            return obj
        }
        var payload: [String: Any] = [
            "items": items,
            "allow_cross_volume_copy": allowCrossVolumeCopy,
        ]
        if let mode { payload["mode"] = mode }
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AIModelHubAdoptResult.self, path: "/v1/models/hub/adopt", method: "POST", body: body)
    }

    func toggleModelHubAsset(id: String, enabled: Bool) async throws -> AIModelHubAsset {
        let body = try JSONSerialization.data(withJSONObject: ["enabled": enabled])
        return try await sendJSON(AIModelHubAsset.self, path: "/v1/models/hub/assets/\(encodePathSegment(id))/toggle", method: "POST", body: body)
    }

    func fetchModelHubMatrix(id: String) async throws -> [AIModelHubToolShareEntry] {
        struct Resp: Decodable { let entries: [AIModelHubToolShareEntry] }
        return try await sendJSON(Resp.self, path: "/v1/models/hub/assets/\(encodePathSegment(id))/matrix").entries
    }

    func shareModelHubAsset(id: String, toolID: String, allowCrossVolumeCopy: Bool = false) async throws -> AIModelHubToolShareEntry {
        let body = try JSONSerialization.data(withJSONObject: [
            "tool_id": toolID,
            "allow_cross_volume_copy": allowCrossVolumeCopy,
        ])
        return try await sendJSON(AIModelHubToolShareEntry.self, path: "/v1/models/hub/assets/\(encodePathSegment(id))/share", method: "POST", body: body)
    }

    func unshareModelHubAsset(id: String, toolID: String) async throws {
        struct Ok: Decodable { let ok: Bool }
        let body = try JSONSerialization.data(withJSONObject: ["tool_id": toolID])
        _ = try await sendJSON(Ok.self, path: "/v1/models/hub/assets/\(encodePathSegment(id))/unshare", method: "POST", body: body)
    }

    func fetchModelHubHealth() async throws -> AIModelHubHealthResponse {
        try await sendJSON(AIModelHubHealthResponse.self, path: "/v1/models/hub/health")
    }

    func previewModelHubDedupe() async throws -> AIModelHubDedupePreview {
        try await sendJSON(AIModelHubDedupePreview.self, path: "/v1/models/hub/dedupe/preview", method: "POST", body: Data("{}".utf8))
    }

    func applyModelHubDedupe(planID: String) async throws -> AIModelHubDedupeApplyResult {
        let body = try JSONSerialization.data(withJSONObject: ["plan_id": planID])
        return try await sendJSON(AIModelHubDedupeApplyResult.self, path: "/v1/models/hub/dedupe/apply", method: "POST", body: body)
    }

    func cleanupModelHubPartials(paths: [String] = [], ignoreQuietWindow: Bool = false) async throws -> AIModelHubCleanupResult {
        let body = try JSONSerialization.data(withJSONObject: [
            "paths": paths,
            "ignore_quiet_window": ignoreQuietWindow,
        ])
        return try await sendJSON(AIModelHubCleanupResult.self, path: "/v1/models/hub/cleanup-partials", method: "POST", body: body)
    }

    func deleteModelHubAsset(id: String, confirmToken: String, unlinkOnly: Bool = false) async throws -> AIModelHubDeleteResult {
        let body = try JSONSerialization.data(withJSONObject: [
            "confirm_token": confirmToken,
            "unlink_only": unlinkOnly,
        ])
        return try await sendJSON(AIModelHubDeleteResult.self, path: "/v1/models/hub/assets/\(encodePathSegment(id))", method: "DELETE", body: body)
    }

    func fetchModelHubSettings() async throws -> AIModelHubSettings {
        try await sendJSON(AIModelHubSettings.self, path: "/v1/models/hub/settings")
    }

    func patchModelHubSettings(_ patch: [String: Any]) async throws -> AIModelHubSettings {
        let body = try JSONSerialization.data(withJSONObject: patch)
        return try await sendJSON(AIModelHubSettings.self, path: "/v1/models/hub/settings", method: "PATCH", body: body)
    }

    func previewModelHubMigration(targetRoot: String) async throws -> AIModelHubMigrationPlan {
        let body = try JSONSerialization.data(withJSONObject: ["target_root": targetRoot])
        return try await sendJSON(AIModelHubMigrationPlan.self, path: "/v1/models/hub/migrate/preview", method: "POST", body: body)
    }

    func applyModelHubMigration(targetRoot: String) async throws -> AIModelHubMigrationResult {
        let body = try JSONSerialization.data(withJSONObject: ["target_root": targetRoot])
        return try await sendJSON(AIModelHubMigrationResult.self, path: "/v1/models/hub/migrate/apply", method: "POST", body: body)
    }

    // MARK: - Memory & Sessions v2.0

    func fetchCoreBlocks() async throws -> AICoreBlocksResponse {
        try await sendJSON(AICoreBlocksResponse.self, path: "/v1/memory/core-blocks")
    }

    func createCoreBlock(label: String, scopeKind: String, scopeKey: String, content: String, byteLimit: Int, userLocked: Bool, privacyTag: String) async throws -> AICoreBlock {
        let body = try JSONSerialization.data(withJSONObject: [
            "label": label,
            "scope_kind": scopeKind,
            "scope_key": scopeKey,
            "content": content,
            "byte_limit": byteLimit,
            "user_locked": userLocked,
            "privacy_tag": privacyTag,
        ])
        return try await sendJSON(AICoreBlock.self, path: "/v1/memory/core-blocks", method: "POST", body: body)
    }

    func patchCoreBlock(id: String, patch: [String: Any]) async throws -> AICoreBlock {
        let body = try JSONSerialization.data(withJSONObject: patch)
        return try await sendJSON(AICoreBlock.self, path: "/v1/memory/core-blocks/\(encodePathSegment(id))", method: "PATCH", body: body)
    }

    func deleteCoreBlock(id: String, promoteToTier1: Bool) async throws {
        struct Ok: Decodable { let ok: Bool }
        _ = try await sendJSON(
            Ok.self,
            path: "/v1/memory/core-blocks/\(encodePathSegment(id))",
            method: "DELETE",
            query: [URLQueryItem(name: "promote_to_tier1", value: promoteToTier1 ? "true" : "false")]
        )
    }

    func fetchMemoryEntries(
        query: String = "",
        scopeKind: String? = nil,
        kind: String? = nil,
        asOf: String? = nil,
        includeSuperseded: Bool = false
    ) async throws -> [AIMemoryEntry] {
        struct Resp: Decodable { let entries: [AIMemoryEntry] }
        var q: [URLQueryItem] = []
        if !query.isEmpty { q.append(URLQueryItem(name: "q", value: query)) }
        if let scopeKind, !scopeKind.isEmpty { q.append(URLQueryItem(name: "scope_kind", value: scopeKind)) }
        if let kind, !kind.isEmpty { q.append(URLQueryItem(name: "kind", value: kind)) }
        if let asOf, !asOf.isEmpty { q.append(URLQueryItem(name: "as_of", value: asOf)) }
        if includeSuperseded { q.append(URLQueryItem(name: "include_superseded", value: "true")) }
        return try await sendJSON(Resp.self, path: "/v1/memory/entries", query: q).entries
    }

    func fetchMemoryDetail(id: String) async throws -> AIMemoryDetail {
        try await sendJSON(AIMemoryDetail.self, path: "/v1/memory/entries/\(encodePathSegment(id))")
    }

    func createMemoryEntry(payload: [String: Any]) async throws -> AICreateMemoryResponse {
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AICreateMemoryResponse.self, path: "/v1/memory/entries", method: "POST", body: body)
    }

    func supersedeMemoryEntry(id: String, payload: [String: Any]) async throws -> AIMemoryEntry {
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AIMemoryEntry.self, path: "/v1/memory/entries/\(encodePathSegment(id))/supersede", method: "POST", body: body)
    }

    func patchMemoryEntry(id: String, patch: [String: Any]) async throws -> AIMemoryEntry {
        let body = try JSONSerialization.data(withJSONObject: patch)
        return try await sendJSON(AIMemoryEntry.self, path: "/v1/memory/entries/\(encodePathSegment(id))", method: "PATCH", body: body)
    }

    func deleteMemoryEntry(id: String) async throws {
        struct Ok: Decodable { let ok: Bool }
        _ = try await sendJSON(Ok.self, path: "/v1/memory/entries/\(encodePathSegment(id))", method: "DELETE")
    }

    func fetchMemoryConflicts() async throws -> [AIMemoryConflictPair] {
        struct Resp: Decodable { let conflicts: [AIMemoryConflictPair] }
        return try await sendJSON(Resp.self, path: "/v1/memory/conflicts").conflicts
    }

    func resolveMemoryConflict(conflictID: String, action: String, mergedTitle: String? = nil, mergedContent: String? = nil, mergedWhy: String? = nil) async throws -> AIMemoryEntry {
        var obj: [String: Any] = ["action": action]
        if let mergedTitle { obj["merged_title"] = mergedTitle }
        if let mergedContent { obj["merged_content"] = mergedContent }
        if let mergedWhy { obj["merged_why"] = mergedWhy }
        let body = try JSONSerialization.data(withJSONObject: obj)
        return try await sendJSON(AIMemoryEntry.self, path: "/v1/memory/conflicts/\(encodePathSegment(conflictID))/resolve", method: "POST", body: body)
    }

    func fetchMemoryStaging(sourceKind: String? = nil) async throws -> [AIMemoryStagingItem] {
        struct Resp: Decodable { let items: [AIMemoryStagingItem] }
        let q = sourceKind.map { [URLQueryItem(name: "source_kind", value: $0)] } ?? []
        return try await sendJSON(Resp.self, path: "/v1/memory/staging", query: q).items
    }

    func decideMemoryStaging(stagingID: String, payload: [String: Any]) async throws -> AIMemoryStagingItem {
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await sendJSON(AIMemoryStagingItem.self, path: "/v1/memory/staging/\(encodePathSegment(stagingID))/decide", method: "POST", body: body)
    }

    func approveSafeMemoryStagingBatch() async throws -> AIApproveSafeBatchResponse {
        try await sendJSON(AIApproveSafeBatchResponse.self, path: "/v1/memory/staging/approve-safe-batch", method: "POST", body: Data("{}".utf8))
    }

    func fetchMemorySyncBatches() async throws -> [AIMemorySyncBatch] {
        struct Resp: Decodable { let batches: [AIMemorySyncBatch] }
        return try await sendJSON(Resp.self, path: "/v1/memory/sync-batches").batches
    }

    func rollbackMemorySyncBatch(batchID: String) async throws -> AIMemorySyncBatch {
        try await sendJSON(AIMemorySyncBatch.self, path: "/v1/memory/sync-batches/\(encodePathSegment(batchID))/rollback", method: "POST", body: Data("{}".utf8))
    }

    func fetchPhase4Hint() async throws -> AIPhase4HintStatus {
        try await sendJSON(AIPhase4HintStatus.self, path: "/v1/memory/phase4-hint")
    }

    func fetchSessionSources() async throws -> [AISessionSource] {
        struct Resp: Decodable { let sources: [AISessionSource] }
        return try await sendJSON(Resp.self, path: "/v1/sessions/sources").sources
    }

    func patchSessionSource(toolID: String, patch: [String: Any]) async throws -> AISessionSource {
        let body = try JSONSerialization.data(withJSONObject: patch)
        return try await sendJSON(AISessionSource.self, path: "/v1/sessions/sources/\(encodePathSegment(toolID))", method: "PATCH", body: body)
    }

    func scanSessions() async throws -> AIScanSessionsReport {
        try await sendJSON(AIScanSessionsReport.self, path: "/v1/sessions/scan", method: "POST", body: Data("{}".utf8))
    }

    func rebuildSessionsCache() async throws {
        struct Ok: Decodable { let ok: Bool }
        _ = try await sendJSON(Ok.self, path: "/v1/sessions/rebuild-cache", method: "POST", body: Data("{}".utf8))
    }

    func searchSessions(query: String = "", tool: String? = nil, days: Int? = nil) async throws -> [AISessionSearchHit] {
        struct Resp: Decodable { let hits: [AISessionSearchHit] }
        var q: [URLQueryItem] = []
        if !query.isEmpty { q.append(URLQueryItem(name: "q", value: query)) }
        if let tool, !tool.isEmpty { q.append(URLQueryItem(name: "tool", value: tool)) }
        if let days, days > 0 { q.append(URLQueryItem(name: "days", value: String(days))) }
        return try await sendJSON(Resp.self, path: "/v1/sessions/search", query: q).hits
    }

    func fetchSessionDetail(id: String, from: Int = 0, maxChars: Int = 8000) async throws -> AISessionDetail {
        try await sendJSON(
            AISessionDetail.self,
            path: "/v1/sessions/\(encodePathSegment(id))",
            query: [URLQueryItem(name: "from", value: String(from)), URLQueryItem(name: "max_chars", value: String(maxChars))]
        )
    }

    func generateSessionHandoff(id: String, mode: String = "deterministic", redactPaths: Bool = true) async throws -> AISessionHandoff {
        let body = try JSONSerialization.data(withJSONObject: ["mode": mode, "redact_paths": redactPaths])
        return try await sendJSON(AISessionHandoff.self, path: "/v1/sessions/\(encodePathSegment(id))/handoff", method: "POST", body: body)
    }

    func promoteSessionToStaging(id: String) async throws -> AIMemoryStagingItem {
        try await sendJSON(AIMemoryStagingItem.self, path: "/v1/sessions/\(encodePathSegment(id))/promote-to-staging", method: "POST", body: Data("{}".utf8))
    }

    func fetchRuleBridgeTargets(includeWhy: Bool = false) async throws -> [AIRuleBridgeTarget] {
        struct Resp: Decodable { let targets: [AIRuleBridgeTarget] }
        return try await sendJSON(Resp.self, path: "/v1/memory/bridge/rule-targets", query: [URLQueryItem(name: "include_why", value: includeWhy ? "true" : "false")]).targets
    }

    func previewRuleBridge(targetPaths: [String], includeWhy: Bool) async throws -> AIRuleBridgePreviewResponse {
        let body = try JSONSerialization.data(withJSONObject: ["target_paths": targetPaths, "include_why": includeWhy, "max_pinned_tier1": 5])
        return try await sendJSON(AIRuleBridgePreviewResponse.self, path: "/v1/memory/bridge/rule-targets/preview", method: "POST", body: body)
    }

    func applyRuleBridge(targetPaths: [String], confirmToken: String, includeWhy: Bool) async throws {
        struct Resp: Decodable { let written_paths: [String] }
        let body = try JSONSerialization.data(withJSONObject: ["target_paths": targetPaths, "confirm_token": confirmToken, "include_why": includeWhy, "max_pinned_tier1": 5])
        _ = try await sendJSON(Resp.self, path: "/v1/memory/bridge/rule-targets/apply", method: "POST", body: body)
    }

    func fetchMemoryMCPTargets() async throws -> [AIMemoryMCPTargetStatus] {
        struct Resp: Decodable { let targets: [AIMemoryMCPTargetStatus] }
        return try await sendJSON(Resp.self, path: "/v1/memory/bridge/mcp-config").targets
    }

    func installMemoryMCP(agentID: String, remove: Bool = false) async throws {
        struct Ok: Decodable { let ok: Bool }
        let body = try JSONSerialization.data(withJSONObject: ["agent_id": agentID, "remove": remove])
        _ = try await sendJSON(Ok.self, path: "/v1/memory/bridge/mcp-config/install", method: "POST", body: body)
    }

    func fetchMemoryMCPSnippets() async throws -> AIMemoryMCPSnippets {
        try await sendJSON(AIMemoryMCPSnippets.self, path: "/v1/memory/bridge/mcp-config/snippet")
    }

    func fetchWikiBridgeStatus() async throws -> AIWikiBridgeStatus {
        try await sendJSON(AIWikiBridgeStatus.self, path: "/v1/memory/bridge/wiki/status")
    }

    // MARK: - Wave 2B LAN Secure Sync API

    func fetchSyncStatus() async throws -> AISyncStatus {
        try await sendJSON(AISyncStatus.self, path: "/v1/sync/status")
    }

    func patchSyncSettings(_ patch: [String: Any]) async throws -> AISyncStatus {
        let body = try JSONSerialization.data(withJSONObject: patch)
        return try await sendJSON(AISyncStatus.self, path: "/v1/sync/settings", method: "PATCH", body: body)
    }

    func panicLockSync() async throws -> AISyncStatus {
        try await sendJSON(AISyncStatus.self, path: "/v1/sync/panic-lock", method: "POST", body: Data("{}".utf8))
    }

    func hostSyncPairing() async throws -> AISyncPairingHostResponse {
        try await sendJSON(AISyncPairingHostResponse.self, path: "/v1/sync/pairing/host", method: "POST", body: Data("{}".utf8))
    }

    func joinSyncPairing(
        endpoint: String,
        pin: String,
        qrSecret: String
    ) async throws -> AISyncPairingJoinResponse {
        let obj: [String: Any] = [
            "endpoint": endpoint,
            "pin": pin,
            "qr_secret": qrSecret,
        ]
        let body = try JSONSerialization.data(withJSONObject: obj)
        return try await sendJSON(AISyncPairingJoinResponse.self, path: "/v1/sync/pairing/join", method: "POST", body: body)
    }

    func confirmSyncPairing(
        sessionID: String,
        sasConfirmed: Bool,
        preset: String
    ) async throws -> AISyncPairingConfirmResponse {
        let obj: [String: Any] = [
            "session_id": sessionID,
            "sas_confirmed": sasConfirmed,
            "preset": preset,
        ]
        let body = try JSONSerialization.data(withJSONObject: obj)
        return try await sendJSON(AISyncPairingConfirmResponse.self, path: "/v1/sync/pairing/confirm", method: "POST", body: body)
    }

    func cancelSyncPairing() async throws {
        struct Ok: Decodable { let ok: Bool }
        _ = try await sendJSON(Ok.self, path: "/v1/sync/pairing/cancel", method: "POST", body: Data("{}".utf8))
    }

    func fetchSyncPeers() async throws -> [AISyncPeer] {
        struct Resp: Decodable { let peers: [AISyncPeer] }
        return try await sendJSON(Resp.self, path: "/v1/sync/peers").peers
    }

    func patchSyncPeer(id: String, patch: [String: Any]) async throws {
        struct Ignore: Decodable {}
        let body = try JSONSerialization.data(withJSONObject: patch)
        _ = try await sendJSON(Ignore.self, path: "/v1/sync/peers/\(encodePathSegment(id))", method: "PATCH", body: body)
    }

    func syncPeerNow(id: String) async throws {
        struct Ignore: Decodable {}
        _ = try await sendJSON(Ignore.self, path: "/v1/sync/peers/\(encodePathSegment(id))/sync-now", method: "POST", body: Data("{}".utf8))
    }

    func syncAllPeersNow() async throws -> Int {
        struct Resp: Decodable { let synced_peers: Int }
        return try await sendJSON(Resp.self, path: "/v1/sync/sync-now", method: "POST", body: Data("{}".utf8)).synced_peers
    }

    func pauseSyncPeer(id: String) async throws {
        struct Ignore: Decodable {}
        _ = try await sendJSON(Ignore.self, path: "/v1/sync/peers/\(encodePathSegment(id))/pause", method: "POST", body: Data("{}".utf8))
    }

    func resumeSyncPeer(id: String) async throws {
        struct Ignore: Decodable {}
        _ = try await sendJSON(Ignore.self, path: "/v1/sync/peers/\(encodePathSegment(id))/resume", method: "POST", body: Data("{}".utf8))
    }

    func revokeSyncPeer(id: String, reason: String = "user_revoked") async throws {
        struct Ok: Decodable { let ok: Bool }
        let body = try JSONSerialization.data(withJSONObject: ["reason": reason])
        _ = try await sendJSON(Ok.self, path: "/v1/sync/peers/\(encodePathSegment(id))", method: "DELETE", body: body)
    }

    func fetchSyncAudit(limit: Int = 100) async throws -> [AISyncAuditEntry] {
        struct Resp: Decodable { let entries: [AISyncAuditEntry] }
        return try await sendJSON(Resp.self, path: "/v1/sync/audit", query: [URLQueryItem(name: "limit", value: String(limit))]).entries
    }

    func rollbackLanSyncBatch(id: String) async throws {
        struct Ok: Decodable { let ok: Bool }
        _ = try await sendJSON(Ok.self, path: "/v1/sync/batches/\(encodePathSegment(id))/rollback", method: "POST", body: Data("{}".utf8))
    }

    func fetchSyncHeldItems() async throws -> [AISyncHeldItem] {
        struct Resp: Decodable { let items: [AISyncHeldItem] }
        return try await sendJSON(Resp.self, path: "/v1/sync/sanitized-items").items
    }

    func resolveSyncHeldItem(id: String, action: String) async throws -> AISyncHeldItem {
        let body = try JSONSerialization.data(withJSONObject: ["action": action])
        return try await sendJSON(AISyncHeldItem.self, path: "/v1/sync/sanitized-items/\(encodePathSegment(id))/resolve", method: "POST", body: body)
    }
}
