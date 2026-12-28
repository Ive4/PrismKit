// SPDX-License-Identifier: MIT

import Foundation

// MARK: - Alma REST Integrator

final class LocalModelAlmaIntegrator: @unchecked Sendable {
    static let defaultProviderID = "prismkit-local"
    static let providerDisplayName = "PrismKit Local"

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.connectionProxyDictionary = [:]
            cfg.timeoutIntervalForRequest = 10.0
            cfg.timeoutIntervalForResource = 20.0
            self.session = URLSession(configuration: cfg)
        }
    }

    // MARK: - Probe

    func probeStatus(config: LocalModelConfig) async -> LocalAlmaConnectionStatus {
        let base = config.resolvedAlmaAPIBaseURL
        var status = LocalAlmaConnectionStatus()

        guard let healthURL = URL(string: "\(base)/api/health") else {
            status.lastError = L("Alma API 地址无效。")
            return status
        }

        do {
            let (healthData, healthCode) = try await requestJSON(url: healthURL)
            guard (200...299).contains(healthCode),
                  let healthObj = try JSONSerialization.jsonObject(with: healthData) as? [String: Any] else {
                status.lastError = L("Alma 未响应（HTTP %ld）", healthCode)
                return status
            }
            status.reachable = true
            status.serverVersion = healthObj["version"] as? String
        } catch {
            status.lastError = L("未检测到运行中的 Alma。")
            return status
        }

        if let providersURL = URL(string: "\(base)/api/providers"),
           let (provData, provCode) = try? await requestJSON(url: providersURL),
           (200...299).contains(provCode),
           let providers = try? JSONSerialization.jsonObject(with: provData) as? [[String: Any]] {
            if let existing = Self.findPrismProvider(in: providers, gatewayBaseURL: config.resolvedGatewayBaseURL) {
                status.providerID = existing["id"] as? String
                status.providerEnabled = (existing["enabled"] as? Bool) ?? false
            }
        }

        if let settingsURL = URL(string: "\(base)/api/settings"),
           let (setData, setCode) = try? await requestJSON(url: settingsURL),
           (200...299).contains(setCode),
           let settings = try? JSONSerialization.jsonObject(with: setData) as? [String: Any] {
            if let tm = settings["toolModel"] as? [String: Any], let model = tm["model"] as? String, !model.isEmpty {
                status.currentToolModel = model
            }
            if let vm = settings["visionModel"] as? [String: Any], let model = vm["model"] as? String, !model.isEmpty {
                status.currentVisionModel = model
            }
        }

        if status.currentToolModel == nil,
           let tmURL = URL(string: "\(base)/api/tool-model"),
           let (tmData, tmCode) = try? await requestJSON(url: tmURL),
           (200...299).contains(tmCode),
           let tmObj = try? JSONSerialization.jsonObject(with: tmData) as? [String: Any],
           (tmObj["isAutoDetected"] as? Bool) == false,
           let model = tmObj["model"] as? String, !model.isEmpty {
            status.currentToolModel = model
        }

        return status
    }

    // MARK: - Sync Custom Provider

    @discardableResult
    func syncProvider(config: LocalModelConfig, installedModels: [LocalInstalledModel]) async throws -> String {
        let base = config.resolvedAlmaAPIBaseURL
        let gatewayBaseURL = config.resolvedGatewayBaseURL

        guard let providersURL = URL(string: "\(base)/api/providers") else {
            throw NSError(domain: "LocalModelAlma", code: -1, userInfo: [NSLocalizedDescriptionKey: L("Alma API 地址无效。")])
        }
        let (listData, listCode) = try await requestJSON(url: providersURL)
        guard (200...299).contains(listCode),
              let providers = try JSONSerialization.jsonObject(with: listData) as? [[String: Any]] else {
            throw NSError(domain: "LocalModelAlma", code: listCode, userInfo: [NSLocalizedDescriptionKey: L("无法读取 Alma Provider 列表（HTTP %ld）。", listCode)])
        }

        let (modelIDs, availableModels) = Self.buildProviderModelsPayload(config: config, installedModels: installedModels)

        let providerID: String
        if let existing = Self.findPrismProvider(in: providers, gatewayBaseURL: gatewayBaseURL),
           let id = existing["id"] as? String, !id.isEmpty {
            providerID = id
        } else {
            let createBody: [String: Any] = [
                "id": Self.defaultProviderID,
                "name": Self.providerDisplayName,
                "type": "custom",
                "apiKey": "prismkit-local",
                "baseURL": gatewayBaseURL,
                "apiFormat": "openai-chat",
                "enabled": true,
                "models": modelIDs,
            ]
            let (createdData, createdCode) = try await requestJSON(url: providersURL, method: "POST", bodyObject: createBody)
            guard (200...299).contains(createdCode),
                  let created = try JSONSerialization.jsonObject(with: createdData) as? [String: Any],
                  let newID = created["id"] as? String, !newID.isEmpty else {
                throw NSError(domain: "LocalModelAlma", code: createdCode, userInfo: [NSLocalizedDescriptionKey: L("创建 Alma Provider 失败（HTTP %ld）。", createdCode)])
            }
            providerID = newID
        }

        guard let updateURL = URL(string: "\(base)/api/providers/\(providerID)") else {
            throw NSError(domain: "LocalModelAlma", code: -1, userInfo: [NSLocalizedDescriptionKey: L("Alma Provider 地址无效。")])
        }
        let updateBody: [String: Any] = [
            "name": Self.providerDisplayName,
            "enabled": true,
            "apiKey": "prismkit-local",
            "baseURL": gatewayBaseURL,
            "apiFormat": "openai-chat",
            "models": modelIDs,
        ]
        let (_, updateCode) = try await requestJSON(url: updateURL, method: "PUT", bodyObject: updateBody)
        guard (200...299).contains(updateCode) else {
            throw NSError(domain: "LocalModelAlma", code: updateCode, userInfo: [NSLocalizedDescriptionKey: L("同步 Alma 模型列表失败（HTTP %ld）。", updateCode)])
        }

        guard let modelsURL = URL(string: "\(base)/api/providers/\(providerID)/models") else {
            throw NSError(domain: "LocalModelAlma", code: -1, userInfo: [NSLocalizedDescriptionKey: L("Alma Provider 地址无效。")])
        }
        let modelsBody: [String: Any] = [
            "models": modelIDs,
            "availableModels": availableModels,
        ]
        let (_, modelsCode) = try await requestJSON(url: modelsURL, method: "PUT", bodyObject: modelsBody)
        guard (200...299).contains(modelsCode) else {
            throw NSError(domain: "LocalModelAlma", code: modelsCode, userInfo: [NSLocalizedDescriptionKey: L("同步 Alma 模型列表失败（HTTP %ld）。", modelsCode)])
        }

        // Migrate legacy virtual alias bindings (local-tool / local-vision) to concrete model IDs
        let enabledModels = installedModels.filter(\.enabled)
        let activeToolID = LocalModelConfig.normalizeModelID(config.activeToolModelID)
        let activeVisionID = LocalModelConfig.normalizeModelID(config.activeVisionModelID)
        let legacyToolRef = "\(providerID):\(LocalModelConfig.toolAlias)"
        let legacyVisionRef = "\(providerID):\(LocalModelConfig.visionAlias)"
        if let settingsURL = URL(string: "\(base)/api/settings"),
           let (getData, getCode) = try? await requestJSON(url: settingsURL),
           (200...299).contains(getCode),
           var currentSettings = (try? JSONSerialization.jsonObject(with: getData)) as? [String: Any] {
            var needsPut = false
            if let tm = currentSettings["toolModel"] as? [String: Any],
               (tm["model"] as? String) == legacyToolRef,
               !activeToolID.isEmpty,
               enabledModels.contains(where: { LocalModelConfig.normalizeModelID($0.id) == activeToolID }) {
                currentSettings = Self.applyingBinding(role: "tool", providerID: providerID, modelID: activeToolID, to: currentSettings)
                needsPut = true
            }
            if let vm = currentSettings["visionModel"] as? [String: Any],
               (vm["model"] as? String) == legacyVisionRef,
               !activeVisionID.isEmpty,
               enabledModels.contains(where: { LocalModelConfig.normalizeModelID($0.id) == activeVisionID }) {
                currentSettings = Self.applyingBinding(role: "vision", providerID: providerID, modelID: activeVisionID, to: currentSettings)
                needsPut = true
            }
            if needsPut {
                _ = try? await requestJSON(url: settingsURL, method: "PUT", bodyObject: currentSettings)
            }
        }
        return providerID
    }

    // MARK: - Bind Tool / Vision Model (Full Settings Round-Trip)

    func bindRole(
        role: String,
        config: LocalModelConfig,
        installedModels: [LocalInstalledModel]
    ) async throws -> String {
        let providerID = try await syncProvider(config: config, installedModels: installedModels)
        let base = config.resolvedAlmaAPIBaseURL
        guard let settingsURL = URL(string: "\(base)/api/settings") else {
            throw NSError(domain: "LocalModelAlma", code: -1, userInfo: [NSLocalizedDescriptionKey: L("Alma API 地址无效。")])
        }

        let (getData, getCode) = try await requestJSON(url: settingsURL)
        guard (200...299).contains(getCode),
              let currentSettings = try JSONSerialization.jsonObject(with: getData) as? [String: Any] else {
            throw NSError(domain: "LocalModelAlma", code: getCode, userInfo: [NSLocalizedDescriptionKey: L("读取 Alma 设置失败（HTTP %ld）。", getCode)])
        }

        let targetID = role == "tool" ? config.activeToolModelID : config.activeVisionModelID
        let updatedSettings = Self.applyingBinding(
            role: role,
            providerID: providerID,
            modelID: targetID,
            to: currentSettings
        )
        let (_, putCode) = try await requestJSON(url: settingsURL, method: "PUT", bodyObject: updatedSettings)
        guard (200...299).contains(putCode) else {
            throw NSError(domain: "LocalModelAlma", code: putCode, userInfo: [NSLocalizedDescriptionKey: L("写入 Alma 设置失败（HTTP %ld）。", putCode)])
        }
        return providerID
    }

    // MARK: - Pure Static Payload Builders (Unit-Testable)

    static func findPrismProvider(in providers: [[String: Any]], gatewayBaseURL: String) -> [String: Any]? {
        if let exactID = providers.first(where: { ($0["id"] as? String) == defaultProviderID }) {
            return exactID
        }
        let normalizedTarget = gatewayBaseURL.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let exactURL = providers.first(where: {
            let url = ($0["baseURL"] as? String ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return url == normalizedTarget
        }) {
            return exactURL
        }
        return providers.first(where: { ($0["name"] as? String) == providerDisplayName })
    }

    static func buildProviderModelsPayload(
        config: LocalModelConfig,
        installedModels: [LocalInstalledModel]
    ) -> (modelIDs: [String], availableModels: [[String: Any]]) {
        let enabled = installedModels.filter(\.enabled)
        var modelIDs: [String] = []
        var availableModels: [[String: Any]] = []

        func makeCapabilities(vision: Bool, reasoning: Bool, contextWindow: Int) -> [String: Any] {
            var caps: [String: Any] = [
                "vision": vision,
                "imageOutput": false,
                "functionCalling": true,
                "jsonMode": true,
                "streaming": true,
                "reasoning": reasoning,
                "contextWindow": contextWindow,
                "maxOutputTokens": 8192,
                "pricing": ["input": 0, "output": 0, "cacheRead": 0],
            ]
            if reasoning {
                caps["reasoningLevels"] = ["none", "low", "medium", "high"]
            }
            return caps
        }

        func appendEntry(id: String, name: String, caps: [String: Any]) {
            if !modelIDs.contains(id) {
                modelIDs.append(id)
            }
            availableModels.append([
                "id": id,
                "name": name,
                "isManual": true,
                "apiFormat": "openai-chat",
                "capabilities": caps,
                "capabilityOverrides": caps,
            ])
        }

        let allowReasoning = !config.disableThinkingForToolAlias
        for model in enabled {
            let normalizedID = LocalModelConfig.normalizeModelID(model.id)
            let caps = makeCapabilities(
                vision: model.supportsVision,
                reasoning: allowReasoning,
                contextWindow: model.contextLength ?? config.contextLength
            )
            appendEntry(id: normalizedID, name: "\(model.shortBadgeName) · \(model.backend.shortBadge)", caps: caps)
        }
        return (modelIDs, availableModels)
    }

    static func applyingBinding(
        role: String,
        providerID: String,
        modelID: String? = nil,
        to currentSettings: [String: Any]
    ) -> [String: Any] {
        var next = currentSettings
        if role == "tool" {
            let target = (modelID?.isEmpty == false) ? LocalModelConfig.normalizeModelID(modelID!) : LocalModelConfig.toolAlias
            next["toolModel"] = [
                "model": "\(providerID):\(target)",
                "thinking": "least",
            ]
        } else if role == "vision" {
            let target = (modelID?.isEmpty == false) ? LocalModelConfig.normalizeModelID(modelID!) : LocalModelConfig.visionAlias
            next["visionModel"] = [
                "enabled": true,
                "model": "\(providerID):\(target)",
            ]
        }
        return next
    }

    // MARK: - HTTP Helper

    private func requestJSON(
        url: URL,
        method: String = "GET",
        bodyObject: [String: Any]? = nil
    ) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bodyObject {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: bodyObject)
        }
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        return (data, code)
    }
}
