// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import Testing
@testable import PrismKit

@Suite("AI 工作台核心契约与宿主联动")
struct AIWorkbenchTests {
    @Test func sidecarHandshakeParsesValidAndRejectsInvalid() {
        let valid = #"{"protocol_version":"1.0","pid":4321,"port":51234,"token":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}"#
        let parsed = AISidecarManager.parseHandshakeLine(valid)
        #expect(parsed?.protocolVersion == "1.0")
        #expect(parsed?.pid == 4321)
        #expect(parsed?.port == 51234)
        #expect(parsed?.token.count == 64)

        #expect(AISidecarManager.parseHandshakeLine("{}") == nil)
        #expect(AISidecarManager.parseHandshakeLine(#"{"protocol_version":"1.0","pid":1,"port":0,"token":"abc"}"#) == nil)
        #expect(AISidecarManager.parseHandshakeLine(#"{"protocol_version":"1.0","pid":1,"port":8080,"token":""}"#) == nil)
        #expect(AISidecarManager.parseHandshakeLine("not-json") == nil)
    }

    @Test func binaryResolutionFollowsDualTrackPriority() {
        let bundle = URL(fileURLWithPath: "/Applications/PrismKit.app")
        let home = URL(fileURLWithPath: "/Users/tester")
        let helpersPath = "/Applications/PrismKit.app/Contents/Helpers/prism-ai"
        let supportPath = "/Users/tester/Library/Application Support/prism-ai/bin/prism-ai"
        let localBinPath = "/Users/tester/.local/bin/prism-ai"
        let pathBin = "/opt/homebrew/bin/prism-ai"

        let all = Set([helpersPath, supportPath, localBinPath, pathBin])
        #expect(AISidecarManager.resolveBinaryPath(bundleURL: bundle, homeDirectory: home, environment: ["PATH": "/opt/homebrew/bin"], isExecutable: { all.contains($0) }) == helpersPath)

        let noHelper = Set([supportPath, localBinPath, pathBin])
        #expect(AISidecarManager.resolveBinaryPath(bundleURL: bundle, homeDirectory: home, environment: ["PATH": "/opt/homebrew/bin"], isExecutable: { noHelper.contains($0) }) == supportPath)

        let devOnly = Set([localBinPath, pathBin])
        #expect(AISidecarManager.resolveBinaryPath(bundleURL: bundle, homeDirectory: home, environment: ["PATH": "/opt/homebrew/bin"], isExecutable: { devOnly.contains($0) }) == localBinPath)

        let pathOnly = Set([pathBin])
        #expect(AISidecarManager.resolveBinaryPath(bundleURL: bundle, homeDirectory: home, environment: ["PATH": "/opt/homebrew/bin"], isExecutable: { pathOnly.contains($0) }) == pathBin)

        #expect(AISidecarManager.resolveBinaryPath(bundleURL: bundle, homeDirectory: home, environment: ["PATH": "/opt/homebrew/bin"], isExecutable: { _ in false }) == nil)
    }

    @Test func sseEventParserHandlesCoreEventsAndMalformedLines() {
        let rtLine = #"data: {"event":"runtime_status","data":{"cli_path":"/opt/homebrew/bin/ollama","host_url":"http://127.0.0.1:11434","ownership":"managed","pid":999,"version":"0.40.25","has_desktop_conflict":false,"systemd_managed":false,"lm_studio_detected":false,"error_message":null}}"#
        if case .runtimeStatus(let rt) = AISSEEventParser.parse(dataLine: rtLine) {
            #expect(rt.ownership == .managed)
            #expect(rt.pid == 999)
            #expect(rt.version == "0.40.25")
        } else {
            Issue.record("Expected runtime_status event")
        }

        let runLine = #"data: {"event":"running_models","data":[{"name":"qwen3.5:4b","size_bytes":3000,"size_vram_bytes":2900,"context_length":4096,"expires_at":null}]}"#
        if case .runningModels(let models) = AISSEEventParser.parse(dataLine: runLine) {
            #expect(models.count == 1)
            #expect(models[0].name == "qwen3.5:4b")
        } else {
            Issue.record("Expected running_models event")
        }

        let jobLine = #"data: {"event":"download_job","data":{"id":"j1","pull_ref":"qwen3.5:4b","source":"ollama","mode":"ollama_native","state":"pulling","status_text":"pulling","completed_bytes":50,"total_bytes":100,"bytes_per_sec":10.5,"eta_seconds":5,"error_message":null}}"#
        if case .downloadJob(let job) = AISSEEventParser.parse(dataLine: jobLine) {
            #expect(job.id == "j1")
            #expect(job.progressFraction == 0.5)
        } else {
            Issue.record("Expected download_job event")
        }

        let instLine = #"data: {"event":"installed_models_changed"}"#
        #expect(AISSEEventParser.parse(dataLine: instLine) == .installedModelsChanged)

        let logLine = #"data: {"event":"log_line","data":{"timestamp":"2026-12-22T00:00:00Z","source":"ollama","level":"info","message":"ready"}}"#
        if case .logLine(let line) = AISSEEventParser.parse(dataLine: logLine) {
            #expect(line.source == .ollama)
            #expect(line.message == "ready")
        } else {
            Issue.record("Expected log_line event")
        }

        #expect(AISSEEventParser.parse(dataLine: "data: {invalid") == nil)
        #expect(AISSEEventParser.parse(dataLine: "") == nil)
    }

    @Test func unifiedStatusPrioritizesCoreFailureAndHidesLayerNoise() {
        let managedRT = AIRuntimeStatus(
            cliPath: "/opt/homebrew/bin/ollama",
            hostURL: "http://127.0.0.1:11434",
            ownership: .managed,
            pid: 123,
            version: "0.40.25",
            hasDesktopConflict: false,
            systemdManaged: false,
            lmStudioDetected: false,
            errorMessage: nil
        )
        let attachedRT = AIRuntimeStatus(
            cliPath: "/opt/homebrew/bin/ollama",
            hostURL: "http://127.0.0.1:11434",
            ownership: .attached,
            pid: nil,
            version: "0.40.25",
            hasDesktopConflict: false,
            systemdManaged: false,
            lmStudioDetected: false,
            errorMessage: nil
        )
        let hot = [AIRunningModelState(name: "qwen3.5:4b", sizeBytes: 100, sizeVramBytes: 200, contextLength: 4096, expiresAt: nil)]

        // Core unavailable MUST override Ollama status.
        if case .coreUnavailable(_, let isMissing) = AIUnifiedServiceStatus.resolve(core: .missing, runtime: managedRT, runningModels: hot, offlineCount: 3) {
            #expect(isMissing == true)
        } else {
            Issue.record("Expected coreUnavailable for missing core")
        }

        #expect(AIUnifiedServiceStatus.resolve(core: .starting, runtime: managedRT, runningModels: hot, offlineCount: 0) == .bootingCore)

        let connected = AICoreConnectionState.connected(pid: 1, port: 50000, version: "0.1.0")
        #expect(AIUnifiedServiceStatus.resolve(core: connected, runtime: managedRT, runningModels: hot, offlineCount: 0) == .runningManaged(hotCount: 1, vramBytes: 200))
        #expect(AIUnifiedServiceStatus.resolve(core: connected, runtime: attachedRT, runningModels: hot, offlineCount: 0) == .attachedExternal(hotCount: 1, vramBytes: 200))
    }

    @Test func memoryFitEvaluatesAndDecodesRustDTOValues() {
        let gib: Int64 = 1_073_741_824
        #expect(AIMemoryFitLevel.evaluate(estimatedRunBytes: 4 * gib, totalMemoryBytes: 16 * gib) == .comfortable(ratio: 0.25))
        #expect(AIMemoryFitLevel.evaluate(estimatedRunBytes: 12 * gib, totalMemoryBytes: 16 * gib) == .tight(ratio: 0.75))
        #expect(AIMemoryFitLevel.evaluate(estimatedRunBytes: 15 * gib, totalMemoryBytes: 16 * gib) == .exceeds(ratio: 15.0 / 16.0))

        #expect(AIMemoryFitLevel.from(rawLevel: "recommended", ratio: 0.3) == .comfortable(ratio: 0.3))
        #expect(AIMemoryFitLevel.from(rawLevel: "tight", ratio: 0.7) == .tight(ratio: 0.7))
        #expect(AIMemoryFitLevel.from(rawLevel: "not_recommended", ratio: 1.1) == .exceeds(ratio: 1.1))
        #expect(AIMemoryFitLevel.from(rawLevel: "exceeds", ratio: 1.1) == .exceeds(ratio: 1.1))
    }

    @Test func shortcutRoutingAndConflictDetectionWork() {
        var config = AppConfig()
        let aiShortcut = WinShortcut(keyCode: KeyCode.i, modifiers: [.ctrl, .alt])
        let captureShortcut = WinShortcut(keyCode: KeyCode.a, modifiers: [.ctrl, .alt])
        config.aiCenter.openShortcut = aiShortcut
        config.keyboard.captureShortcut = captureShortcut

        let othersExcludingAI = config.otherGlobalShortcuts(excluding: .openAIWorkbench)
        #expect(othersExcludingAI.contains(captureShortcut))
        #expect(!othersExcludingAI.contains(aiShortcut))

        let othersExcludingCapture = config.otherGlobalShortcuts(excluding: .captureImage)
        #expect(othersExcludingCapture.contains(aiShortcut))

        var kb = KeyboardConfig()
        kb.layout = .windows
        let mapper = KeyMapper(config: kb)
        let ctx = KeyContext(
            appKind: .normal,
            clipboardEnabled: true,
            aiCenterEnabled: true,
            openAIWorkbenchShortcut: aiShortcut
        )
        #expect(mapper.action(keyCode: KeyCode.i, flags: [.maskControl, .maskAlternate], context: ctx) == .command(.openAIWorkbench))

        var disabledCtx = ctx
        disabledCtx.aiCenterEnabled = false
        #expect(mapper.action(keyCode: KeyCode.i, flags: [.maskControl, .maskAlternate], context: disabledCtx) == .pass)
    }

    @Test func hostBindingAndSafeUnbindOnDelete() {
        var config = AppConfig()
        AIHostBindingHelper.bindVoicePolish(modelName: "qwen3.5:4b", hostURL: "http://127.0.0.1:11434", config: &config)
        #expect(config.voiceInput.aiPolishSource == .ollama)
        #expect(config.voiceInput.aiPolishModelID == "qwen3.5:4b")

        let needsOCR = AIHostBindingHelper.bindTranslation(
            modelName: "qwen3.5:4b",
            hostURL: "http://127.0.0.1:11434",
            hasVision: false,
            config: &config
        )
        #expect(needsOCR == true)
        #expect(config.translation.provider == .openAI)
        #expect(config.translation.openAIBaseURL == "http://127.0.0.1:11434/v1")
        #expect(config.translation.openAIModel == "qwen3.5:4b")

        let bound = AIHostBindingHelper.boundFeatures(for: "qwen3.5:4b", in: config)
        #expect(bound.count == 2)

        config.voiceInput.aiPolishEnabled = true
        let unbound = AIHostBindingHelper.unbindIfDeleted(modelName: "qwen3.5:4b", config: &config)
        #expect(unbound.count == 2)
        #expect(config.voiceInput.aiPolishModelID.isEmpty)
        #expect(config.voiceInput.aiPolishEnabled == false)
        #expect(config.translation.openAIModel.isEmpty)
    }

    @Test func directPullNormalizationAndTokenRedactionAndConfigBackCompat() throws {
        let hf = AIHostBindingHelper.normalizeDirectPullInput("https://huggingface.co/Qwen/Qwen3-4B-GGUF")
        #expect(hf?.source == .huggingface)
        #expect(hf?.pullRef == "hf.co/Qwen/Qwen3-4B-GGUF")

        let ms = AIHostBindingHelper.normalizeDirectPullInput("https://modelscope.cn/models/Qwen/Qwen3-4B-GGUF")
        #expect(ms?.source == .modelscope)
        #expect(ms?.pullRef == "modelscope.cn/Qwen/Qwen3-4B-GGUF")

        #expect(AIHostBindingHelper.normalizeDirectPullInput("qwen; rm -rf /") == nil)

        let raw = "Bearer 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        let cleaned = AIHostBindingHelper.redactTokens(raw)
        #expect(!cleaned.contains("0123456789abcdef"))
        #expect(cleaned.contains("Bearer [REDACTED]"))

        // Older AppConfig JSON without aiCenter decodes cleanly with defaults.
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        #expect(decoded.aiCenter.enabled == true)
        #expect(decoded.aiCenter.keepAlive == .fiveMinutes)
        #expect(decoded.aiCenter.hfMirrorMode == .hfMirror)
    }

    @Test @MainActor func popoverAICenterEnabledDefaultsAndToggleCallbackWork() {
        var opened = false
        let controller = PerformancePopoverController(
            monitor: PerformanceMonitor(),
            state: AppState(),
            onOpenSettings: { _ in },
            onOpenAIWorkbench: { opened = true }
        )
        #expect(controller.model.aiCenterEnabled == true)
        controller.model.aiCenterEnabled = false
        #expect(controller.model.aiCenterEnabled == false)
        controller.model.aiCenterEnabled = true
        #expect(controller.model.aiCenterEnabled == true)
        #expect(opened == false)
    }

    @Test func initialSegmentAutoRoutesToExploreOnlyWhenEmptyOnFirstSync() {
        // Empty installed & unmanaged lists on first sync -> .explore
        #expect(AIHostBindingHelper.resolveInitialSegment(
            current: .hub,
            userManuallySelected: false,
            hasCompletedInitialSync: false,
            installedCount: 0,
            unmanagedCount: 0
        ) == .explore)

        // Empty installed but unmanaged discoveries exist -> .unmanaged
        #expect(AIHostBindingHelper.resolveInitialSegment(
            current: .hub,
            userManuallySelected: false,
            hasCompletedInitialSync: false,
            installedCount: 0,
            unmanagedCount: 3
        ) == .unmanaged)

        // Has installed models -> stay .hub
        #expect(AIHostBindingHelper.resolveInitialSegment(
            current: .hub,
            userManuallySelected: false,
            hasCompletedInitialSync: false,
            installedCount: 2
        ) == .hub)

        // User already manually chose .hub -> respect choice
        #expect(AIHostBindingHelper.resolveInitialSegment(
            current: .hub,
            userManuallySelected: true,
            hasCompletedInitialSync: false,
            installedCount: 0
        ) == .hub)

        // Subsequent refreshes must not yank user away
        #expect(AIHostBindingHelper.resolveInitialSegment(
            current: .benchmark,
            userManuallySelected: false,
            hasCompletedInitialSync: true,
            installedCount: 0
        ) == .benchmark)
    }

    @Test func modelHubDTOsAndSSEEventsDecodeSafely() throws {
        let assetJSON = """
        {
          "id": "mh_1234",
          "display_name": "sense-voice-small-int8-2024-07-17",
          "category": "audio",
          "format": "onnx_asr",
          "sub_role": "ASR",
          "logical_size_bytes": 239200000,
          "deduped_disk_bytes": 239200000,
          "canonical_path": "/tmp/sense-voice",
          "storage_mode": "readonly_ref",
          "is_readonly_source": true,
          "enabled": true,
          "origin_tool": "openbot",
          "discovered_at": "2026-12-22T06:00:00Z",
          "volume_online": true,
          "shared_tools": ["openbot", "prismkit_voice"]
        }
        """.data(using: .utf8)!
        let asset = try JSONDecoder().decode(AIModelHubAsset.self, from: assetJSON)
        #expect(asset.category == .audio)
        #expect(asset.isReadonlySource == true)
        #expect(asset.shortFormatBadge == "ONNX·ASR")

        let sse = AISSEEventParser.parse(dataLine: #"data: {"event":"hub.volume_offline","data":{"root_path":"/Volumes/SSD","affected_assets":2}}"#)
        if case .hubVolumeOffline(let root, let count) = sse {
            #expect(root == "/Volumes/SSD")
            #expect(count == 2)
        } else {
            Issue.record("Expected hub.volume_offline SSE event")
        }

        let scanEvt = AISSEEventParser.parse(dataLine: #"data: {"event":"hub.scan_completed","data":{"managed_count":3,"unmanaged_count":4,"duplicate_groups":1,"partial_count":2,"elapsed_ms":120}}"#)
        if case .hubScanCompleted(let m, let u, let d, let p, _) = scanEvt {
            #expect(m == 3 && u == 4 && d == 1 && p == 2)
        } else {
            Issue.record("Expected hub.scan_completed SSE event")
        }
        #expect(AILocalModelsSegment.allCases.count == 5)
    }

    @Test func searchPageDecodesFullPaginationAndLegacyFallback() throws {
        let fullJSON = #"""
        {
          "items": [
            {
              "source": "ollama",
              "repo_id": "qwen3",
              "title": "qwen3",
              "author": "Ollama Library",
              "summary": "Qwen3 models",
              "downloads": 101500000,
              "updated_at": "1 month ago",
              "tags": ["tools", "thinking", "lightweight"],
              "variants": [
                {
                  "quant_label": "4b",
                  "pull_ref": "qwen3:4b",
                  "download_urls": [],
                  "size_bytes": 2684354560,
                  "is_sharded": false,
                  "shard_count": 1,
                  "context_window": "256K",
                  "memory_fit": {
                    "level": "recommended",
                    "estimated_peak_bytes": 4000000000,
                    "budget_bytes": 30000000000,
                    "ratio": 0.1
                  }
                }
              ]
            }
          ],
          "total_count": 286,
          "page": 1,
          "page_size": 30,
          "has_more": true,
          "is_fallback": false
        }
        """#
        let page = try JSONDecoder().decode(AIModelSearchPage.self, from: Data(fullJSON.utf8))
        #expect(page.totalCount == 286)
        #expect(page.page == 1)
        #expect(page.pageSize == 30)
        #expect(page.hasMore == true)
        #expect(page.isFallback == false)
        #expect(page.items.count == 1)
        #expect(page.items[0].variants[0].contextWindow == "256K")

        // Legacy payload without pagination metadata still decodes cleanly.
        let legacyJSON = #"{"items": []}"#
        let legacy = try JSONDecoder().decode(AIModelSearchPage.self, from: Data(legacyJSON.utf8))
        #expect(legacy.items.isEmpty)
        #expect(legacy.totalCount == 0)
        #expect(legacy.hasMore == false)
        #expect(legacy.isFallback == false)
    }

    @Test func preferredVariantCompactCountAndScenarioFiltersWork() {
        let fitOK = AIMemoryFitDTO(level: "recommended", estimatedPeakBytes: 4_000_000_000, budgetBytes: 30_000_000_000, ratio: 0.2)
        let fitBig = AIMemoryFitDTO(level: "not_recommended", estimatedPeakBytes: 40_000_000_000, budgetBytes: 30_000_000_000, ratio: 1.2)
        let vBig = AIQuantizationVariant(quantLabel: "BF16", pullRef: "m:bf16", downloadURLs: [], sizeBytes: 30_000_000_000, isSharded: false, shardCount: 1, memoryFit: fitBig)
        let vQ8 = AIQuantizationVariant(quantLabel: "Q8_0", pullRef: "m:q8", downloadURLs: [], sizeBytes: 8_000_000_000, isSharded: false, shardCount: 1, memoryFit: fitOK)
        let vQ4 = AIQuantizationVariant(quantLabel: "Q4_K_M", pullRef: "m:q4", downloadURLs: [], sizeBytes: 2_800_000_000, isSharded: false, shardCount: 1, memoryFit: fitOK)

        #expect(AIHostBindingHelper.preferredDefaultVariant(in: [vBig, vQ8, vQ4])?.quantLabel == "Q4_K_M")
        #expect(AIHostBindingHelper.formatCompactCount(122_000_000) == "122M")
        #expect(AIHostBindingHelper.formatCompactCount(3_883_896) == "3.9M")
        #expect(AIHostBindingHelper.formatCompactCount(12_300) == "12.3K")
        #expect(AIHostBindingHelper.formatCompactCount(950) == "950")

        #expect(AIModelScenarioFilter.vision.matches(tags: ["vision", "tools"]) == true)
        #expect(AIModelScenarioFilter.tools.matches(tags: ["embedding"]) == false)
        #expect(AIModelScenarioFilter.all.apiValue == nil)
        #expect(AIModelScenarioFilter.lightweight.apiValue == "lightweight")
    }

    @Test func popoverHeaderActionsConvergeIntoQuickLaunchMenu() {
        #expect(PerformancePopoverView.headerActions(aiCenterEnabled: true, downloadsEnabled: true, cleanerEnabled: true, archiveEnabled: true) == [
            .quickLaunch, .activityMonitor, .settings,
        ])
        #expect(PerformancePopoverView.headerActions(aiCenterEnabled: false, downloadsEnabled: false, cleanerEnabled: true, archiveEnabled: false) == [
            .quickLaunch, .activityMonitor, .settings,
        ])
        #expect(PerformancePopoverView.headerActions(aiCenterEnabled: true, downloadsEnabled: false, cleanerEnabled: false, archiveEnabled: false) == [
            .quickLaunch, .activityMonitor, .settings,
        ])
        #expect(PerformancePopoverView.headerActions(aiCenterEnabled: false, downloadsEnabled: false, cleanerEnabled: false, archiveEnabled: false) == [
            .activityMonitor, .settings,
        ])
    }

    @Test func sidecarHandshakeCompletesQuicklyWithLongLivedProcess() async throws {
        let manager = AISidecarManager()
        defer { manager.shutdownSync(stopManagedOllama: false) }

        let handshake = #"{"protocol_version":"1.0","pid":12345,"port":49152,"token":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}"#
        let start = Date()
        let ep = try await manager.start(
            binaryPathOverride: "/bin/sh",
            argumentsOverride: ["-c", "printf '%s\\n' '\(handshake)'; sleep 30"]
        )
        let elapsed = Date().timeIntervalSince(start)
        #expect(elapsed < 1.0, "Handshake deadlocked or exceeded 1.0s: \(elapsed)s")
        #expect(ep.port == 49152)
        #expect(ep.pid == 12345)
        #expect(ep.protocolVersion == "1.0")
    }

    @Test func domainPlaceholdersRecommendedCatalogAndPhase2DTOsDecode() throws {
        #expect(AIWorkbenchDomain.localModels.isPlannedPlaceholder == false)
        #expect(AIWorkbenchDomain.skills.isPlannedPlaceholder == false)
        #expect(AIWorkbenchDomain.mcp.isPlannedPlaceholder == false)
        #expect(AIWorkbenchDomain.memoryAndSessions.isPlannedPlaceholder == false)

        let recs = AIHostBindingHelper.recommendedCatalog(totalMemoryGB: 48)
        #expect(recs.count == 6)
        #expect(recs.allSatisfy { !$0.variants.isEmpty })

        let matrixJSON = #"""
        {
          "central_dir": "/tmp/.agents/skills",
          "agents": [
            {
              "id": "openbot:agent-1",
              "name": "Coder",
              "title": "Code",
              "kind": "openbot_agent",
              "skills_dir": "/tmp/a/.agents/skills",
              "extra_skills_dirs": ["/tmp/a/.claude/skills"],
              "detected": true,
              "is_ssot": false,
              "readonly": false,
              "mode": "symlink",
              "readonly_skill_count": 4
            }
          ],
          "skills": [],
          "cells": [],
          "unmanaged": [],
          "presets": [],
          "projects": [],
          "conflict_count": 1,
          "broken_count": 0,
          "risk_count": 0
        }
        """#
        let matrix = try JSONDecoder().decode(AISkillsMatrixResponse.self, from: Data(matrixJSON.utf8))
        #expect(matrix.conflictCount == 1)
        #expect(matrix.agents[0].readonlySkillCount == 4)

        let discJSON = #"""
        {
          "servers": [
            {
              "source_agent": "openbot",
              "source_label": "OpenBot",
              "name": "videostudio",
              "transport": "stdio",
              "enabled": true,
              "command": "/usr/local/bin/vs",
              "args": [],
              "working_directory": null,
              "url": null,
              "non_secret_env": {},
              "non_secret_headers": {},
              "env_keys": ["API_KEY"],
              "header_keys": [],
              "plaintext_secret_keys": ["API_KEY"],
              "already_managed": false,
              "readonly_source": true
            }
          ],
          "config_warnings": [],
          "secret_backend": "keychain"
        }
        """#
        let disc = try JSONDecoder().decode(AIMCPDiscoveredResponse.self, from: Data(discJSON.utf8))
        #expect(disc.servers.count == 1)
        #expect(disc.servers[0].readonlySource == true)
        #expect(disc.servers[0].plaintextSecretKeys == ["API_KEY"])
    }

    @Test func phase21DiscoverVersionAndBatchDTOsDecodeSafely() throws {
        // Backward compatibility: older AISkillSummary JSON without version/has_local_edits decodes cleanly.
        let legacySkillJSON = #"""
        {
          "id": "demo",
          "name": "Demo",
          "description": "Legacy skill",
          "path": "/tmp/demo",
          "sha256": "abc123",
          "file_count": 2,
          "size_bytes": 12288,
          "paused_here": false,
          "local_only": false,
          "tags": [],
          "source": "local",
          "risk_findings": [],
          "has_risk": false,
          "deployed_agents": []
        }
        """#
        let legacy = try JSONDecoder().decode(AISkillSummary.self, from: Data(legacySkillJSON.utf8))
        #expect(legacy.version == nil)
        #expect(legacy.hasLocalEdits == false)
        #expect(legacy.updateAvailable == false)
        #expect(legacy.compactSizeLabel == "12 KB")

        // New AISkillSummary with version metadata & local edits.
        let versionedJSON = #"""
        {
          "id": "tracked",
          "name": "Tracked",
          "description": "",
          "path": "/tmp/tracked",
          "sha256": "def456",
          "file_count": 3,
          "size_bytes": 2048,
          "paused_here": false,
          "local_only": false,
          "tags": [],
          "source": "skills_sh:vercel-labs/skills",
          "risk_findings": [],
          "has_risk": false,
          "deployed_agents": ["claude"],
          "version": {
            "source_kind": "skills_sh",
            "repo": "vercel-labs/skills",
            "skill_path": "skills/tracked",
            "branch": "main",
            "installed_commit": "18e8440abc123",
            "installed_version_label": "18e8440",
            "installed_at": "2026-12-22T03:00:00Z",
            "installed_hash": "oldhash",
            "latest_commit": "9999999abc",
            "latest_checked_at": "2026-12-22T04:00:00Z",
            "update_available": true
          },
          "has_local_edits": true
        }
        """#
        let versioned = try JSONDecoder().decode(AISkillSummary.self, from: Data(versionedJSON.utf8))
        #expect(versioned.shortVersionBadge == "v@18e8440")
        #expect(versioned.updateAvailable == true)
        #expect(versioned.hasLocalEdits == true)

        // Discover tab enum & response decoding.
        #expect(AISkillFilterTab.allCases.contains(.discover))
        let discoverJSON = #"""
        {
          "tab": "all-time",
          "query": "react",
          "expanded_query": null,
          "page": 0,
          "limit": 30,
          "total": 9922,
          "has_more": true,
          "items": [
            {
              "source": "vercel-labs/skills",
              "skill_id": "find-skills",
              "name": "find-skills",
              "installs": 4897312,
              "weekly_installs": 87889,
              "is_official": true,
              "reputation_tier": "official",
              "skills_sh_url": "https://skills.sh/vercel-labs/skills/find-skills",
              "already_installed": true,
              "installed_slug": "find-skills"
            }
          ]
        }
        """#
        let discover = try JSONDecoder().decode(AIDiscoverSkillsResponse.self, from: Data(discoverJSON.utf8))
        #expect(discover.hasMore == true)
        #expect(discover.items[0].isOfficial == true)
        #expect(discover.items[0].alreadyInstalled == true)

        // Batch responses decoding.
        let mcpBatchJSON = #"{"imported_count":2,"merged_count":3,"migrated_secrets_count":1,"skipped_count":0,"errors":[]}"#
        let mcpBatch = try JSONDecoder().decode(AIMCPImportBatchResponse.self, from: Data(mcpBatchJSON.utf8))
        #expect(mcpBatch.importedCount == 2)
        #expect(mcpBatch.mergedCount == 3)
        #expect(mcpBatch.migratedSecretsCount == 1)

        // 409 local edits conflict detection.
        #expect(PrismAIClientError.httpError(status: 409, code: "local_edits_present", message: "dirty").isLocalEditsConflict == true)
        #expect(PrismAIClientError.httpError(status: 404, code: "not_found", message: "missing").isLocalEditsConflict == false)
    }

    @Test func agentsDomainNewDTOsAndBackCompatDecodeSafely() throws {
        // .agents domain sits between .mcp and .memoryAndSessions and is not a placeholder.
        let cases = AIWorkbenchDomain.allCases
        #expect(cases == [.localModels, .skills, .mcp, .agents, .memoryAndSessions])
        #expect(AIWorkbenchDomain.agents.isPlannedPlaceholder == false)
        #expect(AIWorkbenchDomain.agents.symbol == "slider.horizontal.3")

        // AISkillAgentInfo without "enabled" field defaults to true for backward compatibility.
        let legacyAgentJSON = #"""
        {
          "id": "claude",
          "name": "Claude Code",
          "kind": "tool",
          "skills_dir": "/tmp/.claude/skills",
          "extra_skills_dirs": [],
          "detected": true,
          "is_ssot": false,
          "readonly": false,
          "mode": "symlink",
          "readonly_skill_count": 0
        }
        """#
        let legacyAgent = try JSONDecoder().decode(AISkillAgentInfo.self, from: Data(legacyAgentJSON.utf8))
        #expect(legacyAgent.enabled == true)

        // Unified agents list & setup-all DTO decoding.
        let agentsJSON = #"""
        {
          "central_skills_dir": "/tmp/.agents/skills",
          "agents": [
            {
              "id": "custom:windsurf",
              "name": "Windsurf",
              "short_label": "Windsurf",
              "title": "自定义 Agent",
              "kind": "custom",
              "enabled": true,
              "detected": true,
              "supports_skills": true,
              "supports_mcp": true,
              "skills_dir": "/tmp/ws/skills",
              "default_skills_dir": "/tmp/ws/skills",
              "skills_is_ssot": false,
              "skills_readonly": false,
              "skills_mode": "copy",
              "mcp_config_path": "/tmp/ws/mcp.json",
              "default_mcp_config_path": "/tmp/ws/mcp.json",
              "mcp_format": "claude_json",
              "mcp_readonly": false,
              "deployed_skill_count": 2,
              "configured_mcp_count": 1
            }
          ]
        }
        """#
        let list = try JSONDecoder().decode(AIAgentsListResponse.self, from: Data(agentsJSON.utf8))
        #expect(list.agents.count == 1)
        #expect(list.agents[0].isCustom == true)
        #expect(list.agents[0].supportsMCP == true)
        #expect(list.agents[0].skillsMode == .copy)

        // Delete skill / MCP / batch op responses decode cleanly.
        let delSkill = try JSONDecoder().decode(
            AIDeleteSkillResponse.self,
            from: Data(#"{"ok":true,"id":"foo","removed_from_agents":["claude"],"skipped_agents":["codex"],"backup_path":"/tmp/b","readonly_sources":["magpie_library"]}"#.utf8)
        )
        #expect(delSkill.removedFromAgents == ["claude"])
        #expect(delSkill.readonlySources == ["magpie_library"])

        let delMCP = try JSONDecoder().decode(
            AIDeleteMCPServerResponse.self,
            from: Data(#"{"ok":true,"id":"bar","removed_from_agents":["claude","codex"],"backups":[],"errors":[],"readonly_sources":["openbot"]}"#.utf8)
        )
        #expect(delMCP.removedFromAgents.count == 2)
        #expect(delMCP.readonlySources == ["openbot"])

        let setup = try JSONDecoder().decode(
            AISetupAllAgentsResponse.self,
            from: Data(#"{"target_agent_ids":["claude"],"skills_deployed_count":3,"skills_skipped_count":0,"mcp_assigned_count":2,"mcp_written_agents":["claude"],"mcp_backup_count":1,"errors":[]}"#.utf8)
        )
        #expect(setup.skillsDeployedCount == 3)
        #expect(setup.mcpWrittenAgents == ["claude"])

        let batchSkill = try JSONDecoder().decode(
            AIBatchSkillOpResult.self,
            from: Data(#"{"ok_count":0,"skipped":["foo->claude (not_managed)"],"errors":[]}"#.utf8)
        )
        #expect(batchSkill.okCount == 0)
        #expect(batchSkill.skipped.count == 1)
    }

    @Test func wave2AMemorySessionsDomainDTOsAndSSEDecode() throws {
        // 1) Navigation skeleton & 5 segments
        #expect(AIWorkbenchDomain.allCases == [.localModels, .skills, .mcp, .agents, .memoryAndSessions])
        #expect(AIWorkbenchDomain.memoryAndSessions.isPlannedPlaceholder == false)
        #expect(AIMemorySegment.allCases == [.core, .vault, .inbox, .sessions, .bridge])

        // 2) Core blocks & Vault DTOs
        let cbJSON = #"""
        {
          "blocks": [{
            "id": "core:global:user_profile",
            "label": "user_profile",
            "scope_kind": "global",
            "scope_key": "",
            "content": "Reply in Chinese",
            "byte_len": 16,
            "byte_limit": 1536,
            "user_locked": true,
            "priority": 10,
            "privacy_tag": "syncable",
            "hlc_ts": "0:0:0",
            "origin_peer": "0",
            "updated_at": "2026-12-22T00:00:00Z"
          }],
          "used_bytes": 16,
          "budget_bytes": 8192,
          "estimated_tokens": 4,
          "status": "ok"
        }
        """#
        let cb = try JSONDecoder().decode(AICoreBlocksResponse.self, from: Data(cbJSON.utf8))
        #expect(cb.budgetBytes == 8192)
        #expect(cb.blocks[0].userLocked == true)

        let stagingJSON = #"""
        {
          "staging_id": "s1",
          "source_kind": "mcp_propose",
          "source_ref": "mcp-memory",
          "proposed_op": "add",
          "target_memory_id": null,
          "payload": {"title": "Test", "content": "Body", "why": "Reason", "kind": "decision", "scope_kind": "global", "scope_key": ""},
          "risk_flags": ["instruction_override"],
          "locked_block_conflict": false,
          "clock_drift": false,
          "status": "pending",
          "created_at": "2026-12-22T00:00:00Z",
          "decided_at": null
        }
        """#
        let staged = try JSONDecoder().decode(AIMemoryStagingItem.self, from: Data(stagingJSON.utf8))
        #expect(staged.payloadTitle == "Test")
        #expect(staged.riskFlags == ["instruction_override"])

        // 3) All 9 Wave 2A SSE events
        let sseCases: [String] = [
            #"data: {"event":"memory.staging_updated","data":{"pending_count":3}}"#,
            #"data: {"event":"memory.conflict_detected","data":{"conflict_count":1,"base_id":"m1"}}"#,
            #"data: {"event":"memory.core_budget_changed","data":{"used_bytes":500,"budget_bytes":8192}}"#,
            #"data: {"event":"memory.sync_batch_applied","data":{"batch_id":"b1","from_peer":"abc","item_count":2}}"#,
            #"data: {"event":"memory.sync_batch_rolled_back","data":{"batch_id":"b1"}}"#,
            #"data: {"event":"memory.dlp_blocked","data":{"category":"PRIVATE_KEY","source":"mcp"}}"#,
            #"data: {"event":"sessions.scan_progress","data":{"tool_id":"claude","scanned_files":2,"total_files":5,"indexed_sessions":1}}"#,
            #"data: {"event":"sessions.scan_completed","data":{"scanned_tools":1,"total_sessions":4,"elapsed_ms":120}}"#,
            #"data: {"event":"sessions.scan_warning","data":{"tool_id":"opencode","message":"snapshot used"}}"#,
        ]
        for line in sseCases {
            #expect(AISSEEventParser.parse(dataLine: line) != nil, "Failed SSE parse: \(line)")
        }

        // 4) Error helpers
        #expect(PrismAIClientError.httpError(status: 422, code: "ERR_PRIVATE_KEY_BLOCKED", message: "blocked").isPrivateKeyBlocked == true)
        #expect(PrismAIClientError.httpError(status: 400, code: "ERR_CORE_BUDGET_EXCEEDED", message: "full").isCoreBudgetExceeded == true)
        #expect(PrismAIClientError.httpError(status: 403, code: "ERR_OPENBOT_READONLY", message: "ro").isOpenBotReadOnly == true)
        #expect(PrismAIClientError.httpError(status: 403, code: "ERR_WIKI_PROTECTED", message: "wiki").isWikiProtected == true)
    }

    @Test func wave2BLanSyncDTOsSSEAndGuardrailsDecode() throws {
        // 1) Navigation skeleton strictly keeps 5 existing domains (no new LAN sync domain).
        #expect(AIWorkbenchDomain.allCases == [.localModels, .skills, .mcp, .agents, .memoryAndSessions])

        // 2) Core LAN sync DTO decoding (Zero-Trust Always-On)
        let statusJSON = #"""
        {
          "enabled": true,
          "device_name": "MacBook",
          "peer_id": "abcd1234abcd1234abcd1234abcd1234abcd1234abcd1234abcd1234abcd1234",
          "peer_id_short": "abcd1234",
          "state": "zero_trust_stealth",
          "trusted_networks_only": false,
          "allow_vpn_interfaces": false,
          "outbound_secret_mode": "hold",
          "inbound_memory_mode": "staging",
          "network_security_mode": "zero_trust_always",
          "strict_pairing": true,
          "stealth_mode_active": true,
          "listen_port": 9443,
          "current_network": {
            "gateway_mac": "aa:bb:cc:dd:ee:01",
            "gateway_ip": "192.168.1.1",
            "subnet_cidr": "192.168.1.0/24",
            "interface_kind": "Wireless80211",
            "fingerprint_hash": "deadbeef"
          },
          "current_network_trusted": false,
          "current_network_label": null,
          "online_peers_count": 1,
          "total_peers_count": 2,
          "recent_sanitized_count": 3,
          "pending_held_count": 0,
          "key_store_backend": "memory"
        }
        """#
        let st = try JSONDecoder().decode(AISyncStatus.self, from: Data(statusJSON.utf8))
        #expect(st.enabled == true)
        #expect(st.state == "zero_trust_stealth")
        #expect(st.networkSecurityMode == "zero_trust_always")
        #expect(st.trustedNetworksOnly == false)
        #expect(st.currentNetworkTrusted == false)
        #expect(st.stealthModeActive == true)
        #expect(st.listenPort == 9443)
        #expect(st.onlinePeersCount == 1)

        let peerJSON = #"""
        {
          "peer_id": "p1",
          "device_name": "WinDesktop",
          "os": "windows",
          "last_endpoint": "192.168.1.42:9443",
          "status": "online",
          "memory_direction": "bidirectional",
          "sessions_direction": "paused",
          "memory_effective": {
            "local": "bidirectional",
            "remote": "send_only",
            "effective": "receive_only",
            "can_push": false,
            "can_pull": true,
            "restriction_code": "remote_send_only"
          },
          "sessions_effective": {
            "local": "paused",
            "remote": "bidirectional",
            "effective": "paused",
            "can_push": false,
            "can_pull": false,
            "restriction_code": "local_paused"
          },
          "inbound_memory_mode": "staging",
          "paused_manual": false,
          "revoked_by_remote": false,
          "bytes_sent": 1024,
          "bytes_received": 2048,
          "items_sent": 5,
          "items_received": 9,
          "last_sync_at": "2026-12-22T08:00:00Z",
          "paired_at": "2026-12-22T07:00:00Z"
        }
        """#
        let peer = try JSONDecoder().decode(AISyncPeer.self, from: Data(peerJSON.utf8))
        #expect(peer.memoryEffective.effective == "receive_only")
        #expect(peer.memoryEffective.restrictionHint != nil)

        // 3) Audit, held, pairing host & join DTOs
        let hostJSON = #"{"session_id":"s1","pin":"123456","qr_payload":"prism-ai-pair://v1","qr_secret":"deadbeef","expires_at":"2026-12-22T09:00:00Z","listen_port":9443}"#
        let host = try JSONDecoder().decode(AISyncPairingHostResponse.self, from: Data(hostJSON.utf8))
        #expect(host.pin == "123456")

        let joinJSON = #"{"session_id":"s2","peer_id":"p2","peer_name":"LinuxBox","peer_os":"linux","sas_code":"K7M-4Q9","sas_words":["amber","cedar","oak","river"],"expires_at":"2026-12-22T09:00:00Z"}"#
        let join = try JSONDecoder().decode(AISyncPairingJoinResponse.self, from: Data(joinJSON.utf8))
        #expect(join.sasCode == "K7M-4Q9")

        let auditJSON = #"{"id":"a1","created_at":"2026-12-22T08:00:00Z","peer_id":"p1","peer_name":"WinDesktop","domain_id":"memory","event_kind":"outbound_redacted","rule_categories":["API_KEY"],"item_count":1,"bytes_count":0,"batch_id":null,"rollbackable":false,"rolled_back_at":null,"summary_safe":"redacted"}"#
        let audit = try JSONDecoder().decode(AISyncAuditEntry.self, from: Data(auditJSON.utf8))
        #expect(audit.ruleCategories == ["API_KEY"])

        let heldJSON = #"{"id":"h1","created_at":"2026-12-22T08:00:00Z","peer_id":"p1","domain_id":"memory","record_id":"r1","rule_categories":["HIGH_ENTROPY_SECRET"],"preview_redacted":"api_key=[REDACTED]","status":"pending"}"#
        let held = try JSONDecoder().decode(AISyncHeldItem.self, from: Data(heldJSON.utf8))
        #expect(held.status == "pending")

        // 4) All 8 sync.* SSE events parse cleanly
        let syncSSE: [String] = [
            #"data: {"event":"sync.network_changed","data":{"fingerprint_id":"f1","label":"Home","trusted":true,"status":"idle"}}"#,
            #"data: {"event":"sync.peer_presence","data":{"peer_id":"p1","name":"Win","online":true,"effective_memory":"bidirectional","effective_sessions":"paused"}}"#,
            #"data: {"event":"sync.pairing_state","data":{"session_id":"s1","phase":"awaiting_confirmation","peer_name":"Win","sas_code":"K7M-4Q9","sas_words":["a","b","c","d"],"expires_at":null,"cooldown_until":null,"error":null}}"#,
            #"data: {"event":"sync.progress","data":{"peer_id":"p1","peer_name":"Win","domain":"memory","completed":5,"total":10,"bytes_transferred":1024}}"#,
            #"data: {"event":"sync.batch_completed","data":{"peer_id":"p1","peer_name":"Win","domain":"memory","batch_id":"b1","applied":2,"staged":0,"conflicts":0,"sanitized_count":1,"blocked_count":0,"skipped_local_only":0,"rollbackable":true}}"#,
            #"data: {"event":"sync.outbound_sanitized","data":{"peer_id":"p1","domain":"memory","action":"redacted","rule_categories":["API_KEY"],"count":1}}"#,
            #"data: {"event":"sync.inbound_staged","data":{"peer_id":"p1","peer_name":"Win","domain":"memory","count":3}}"#,
            #"data: {"event":"sync.peer_revoked","data":{"peer_id":"p1","peer_name":"Win","initiated_by":"remote","reason":"user_revoked"}}"#,
        ]
        for line in syncSSE {
            #expect(AISSEEventParser.parse(dataLine: line) != nil, "Failed sync SSE parse: \(line)")
        }

        // 5) Error helpers & client-side private/tunnel IP validator
        #expect(PrismAIClientError.httpError(status: 400, code: "ERR_PUBLIC_IP_FORBIDDEN", message: "pub").isPublicIpForbidden == true)
        #expect(PrismAIClientError.httpError(status: 400, code: "invalid_input", message: "ERR_NETWORK_TRUST_DISABLED").isNetworkTrustDisabled == true)
        #expect(PrismAIClientError.httpError(status: 403, code: "ERR_PEER_REVOKED", message: "rev").isPeerRevoked == true)
        #expect(PrismAIClientError.httpError(status: 429, code: "ERR_PAIRING_COOLDOWN", message: "cd").isPairingCooldown == true)

        #expect(AILanSyncValidator.isPrivateOrTunnelEndpoint("8.8.8.8:9443") == false)
        #expect(AILanSyncValidator.isPrivateOrTunnelEndpoint("1.1.1.1:443") == false)
        #expect(AILanSyncValidator.isPrivateOrTunnelEndpoint("127.0.0.1:9443") == false)
        #expect(AILanSyncValidator.isPrivateOrTunnelEndpoint("192.168.1.42:9443") == true)
        #expect(AILanSyncValidator.isPrivateOrTunnelEndpoint("10.0.0.5:9443") == true)
        #expect(AILanSyncValidator.isPrivateOrTunnelEndpoint("100.64.1.2:9443") == true)
        #expect(AILanSyncValidator.isPrivateOrTunnelEndpoint("[fd00::1]:9443") == true)
    }

    @Test @MainActor func wave2BHardeningDTOsInviteParserAndErrors() throws {
        // Zero-Trust Always-On status fields decode cleanly and fallback defaults to zero_trust_always
        let hardenedJSON = #"""
        {
          "enabled": true,
          "device_name": "Mac",
          "peer_id": "abcd",
          "peer_id_short": "abcd",
          "state": "zero_trust_stealth",
          "trusted_networks_only": false,
          "allow_vpn_interfaces": false,
          "outbound_secret_mode": "hold",
          "inbound_memory_mode": "staging",
          "strict_pairing": true,
          "stealth_mode_active": true,
          "crypto_suite": "knock-v2+tls1.3-mtls+chacha20poly1305-padded",
          "listen_port": 9443,
          "current_network": null,
          "current_network_trusted": false,
          "current_network_label": null,
          "online_peers_count": 0,
          "total_peers_count": 1,
          "recent_sanitized_count": 0,
          "pending_held_count": 2,
          "key_store_backend": "memory"
        }
        """#
        let st = try JSONDecoder().decode(AISyncStatus.self, from: Data(hardenedJSON.utf8))
        #expect(st.networkSecurityMode == "zero_trust_always")
        #expect(st.strictPairing == true)
        #expect(st.stealthModeActive == true)
        #expect(st.currentNetworkTrusted == false)
        #expect(st.cryptoSuite.contains("knock-v2"))

        // Invite parser supports prism-ai-pair://v2 with optional ep= endpoint
        let invite = "prism-ai-pair://v2?id=abcd1234&ep=192.168.11.31:9443&port=9443&pin=482910&qr=00112233445566778899aabbccddeeff"
        let parsed = AILanSyncValidator.parsePairingInvite(invite)
        #expect(parsed?.pin == "482910")
        #expect(parsed?.port == 9443)
        #expect(parsed?.endpoint == "192.168.11.31:9443")
        #expect(parsed?.qrSecret == "00112233445566778899aabbccddeeff")
        #expect(parsed?.peerIDShort == "abcd1234")
        #expect(AILanSyncValidator.parsePairingInvite("https://evil.example/?pin=123456&qr=abc") == nil)

        // Pairing host DTO decodes suggested_endpoint optionally
        let hostWithEpJSON = #"{"session_id":"s3","pin":"654321","qr_payload":"prism-ai-pair://v2?id=abcd&ep=192.168.11.31:9443&port=9443&pin=654321&qr=aabb","qr_secret":"aabb","expires_at":"2026-12-23T09:00:00Z","listen_port":9443,"strict_pairing":true,"suggested_endpoint":"192.168.11.31:9443"}"#
        let hostWithEp = try JSONDecoder().decode(AISyncPairingHostResponse.self, from: Data(hostWithEpJSON.utf8))
        #expect(hostWithEp.suggestedEndpoint == "192.168.11.31:9443")
        let hostNoEpJSON = #"{"session_id":"s4","pin":"111222","qr_payload":"prism-ai-pair://v2?id=abcd&port=9443&pin=111222&qr=ccdd","qr_secret":"ccdd","expires_at":"2026-12-23T09:00:00Z","listen_port":9443}"#
        let hostNoEp = try JSONDecoder().decode(AISyncPairingHostResponse.self, from: Data(hostNoEpJSON.utf8))
        #expect(hostNoEp.suggestedEndpoint == nil)

        // Friendly Chinese pairing error translations (Zero-Trust Always-On)
        let trustErr = AILanSyncValidator.friendlyPairingError("ERR_NETWORK_TRUST_DISABLED: never trusts")
        #expect(trustErr.contains("零信任"))
        #expect(!trustErr.contains("信任此私有局域网"))
        #expect(AILanSyncValidator.friendlyPairingError("ERR_PAIRING_COOLDOWN: 120s").contains("冷却"))
        #expect(AILanSyncValidator.friendlyPairingError("ERR_STRICT_PAIRING_REQUIRED").contains("128 位"))
        #expect(AILanSyncValidator.friendlyPairingError("ERR_INVALID_PIN").contains("6 位配对码"))
        #expect(AILanSyncValidator.friendlyPairingError("ERR_PUBLIC_IP_FORBIDDEN").contains("公网地址"))

        // Initial host pairing loading flag defaults to false
        let ctrl = AIWorkbenchController.makeForTesting()
        #expect(ctrl.isStartingSyncPairingHost == false)

        // Security alert highlighter & new error helpers
        #expect(AILanSyncValidator.isSecurityAlertEvent("unauthenticated_probe_dropped") == true)
        #expect(AILanSyncValidator.isSecurityAlertEvent("identity_mismatch") == true)
        #expect(AILanSyncValidator.isSecurityAlertEvent("panic_locked") == true)
        #expect(AILanSyncValidator.isSecurityAlertEvent("inbound_applied") == false)
        #expect(PrismAIClientError.httpError(status: 403, code: "ERR_IDENTITY_MISMATCH", message: "m").isIdentityMismatch == true)
    }

    @Test @MainActor func sessionAutoScanHelperRespectsOptInAndOpenBotPaths() {
        func makeSource(toolID: String, enabled: Bool, exportPaths: [String] = [], lastScanAt: String? = nil, isExportOnly: Bool = false) -> AISessionSource {
            AISessionSource(
                toolID: toolID,
                displayName: toolID,
                enabled: enabled,
                detected: true,
                resolvedPath: "/tmp/\(toolID)",
                exportPaths: exportPaths,
                indexedCount: 0,
                lastScanAt: lastScanAt,
                lastError: nil,
                isExportOnly: isExportOnly
            )
        }

        // All disabled -> false
        #expect(AIWorkbenchController.hasPendingInitialSessionScan(in: [
            makeSource(toolID: "claude", enabled: false),
            makeSource(toolID: "codex", enabled: false),
            makeSource(toolID: "openbot", enabled: false, isExportOnly: true),
        ]) == false)

        // Enabled non-export source with lastScanAt == nil -> true
        #expect(AIWorkbenchController.hasPendingInitialSessionScan(in: [
            makeSource(toolID: "antigravity", enabled: true, lastScanAt: nil),
        ]) == true)

        // Enabled non-export source already scanned -> false
        #expect(AIWorkbenchController.hasPendingInitialSessionScan(in: [
            makeSource(toolID: "antigravity", enabled: true, lastScanAt: "2026-12-22T09:00:00Z"),
        ]) == false)

        // Enabled openbot with empty exportPaths -> false
        #expect(AIWorkbenchController.hasPendingInitialSessionScan(in: [
            makeSource(toolID: "openbot", enabled: true, exportPaths: [], lastScanAt: nil, isExportOnly: true),
        ]) == false)

        // Enabled openbot with explicit exportPaths and nil lastScanAt -> true
        #expect(AIWorkbenchController.hasPendingInitialSessionScan(in: [
            makeSource(toolID: "openbot", enabled: true, exportPaths: ["/tmp/export.md"], lastScanAt: nil, isExportOnly: true),
        ]) == true)
    }

    @Test @MainActor func directPullEstimatedBytesSumsVariantFilesWithFallback() {
        let fit = AIMemoryFitDTO(level: "recommended", estimatedPeakBytes: 1000, budgetBytes: 2000, ratio: 0.5)
        let mainFile = AIDownloadFileSpec(
            path: "Muse-Glimmer-UD-Q4_K_XL.gguf",
            downloadURL: "https://example.com/main.gguf",
            fallbackURL: nil,
            sizeBytes: 15_686_273_120,
            sha256: nil,
            isCompanion: false
        )
        let mmprojFile = AIDownloadFileSpec(
            path: "mmproj-Muse-Glimmer-BF16.gguf",
            downloadURL: "https://example.com/mmproj.gguf",
            fallbackURL: nil,
            sizeBytes: 3_852_786_720,
            sha256: nil,
            isCompanion: true
        )
        let multiFile = AIQuantizationVariant(
            quantLabel: "UD-Q4_K_XL",
            pullRef: "modelscope.cn/unsloth/Muse-Glimmer-1.5-30B-GGUF:UD-Q4_K_XL",
            downloadURLs: [mainFile.downloadURL],
            sizeBytes: 15_686_273_120, // Stale main-only estimate
            isSharded: false,
            shardCount: 1,
            files: [mainFile, mmprojFile],
            companionFiles: [mmprojFile],
            memoryFit: fit
        )
        #expect(AIWorkbenchController.resolvedEstimatedBytes(for: multiFile, useDirect: true) == 19_539_059_840)
        #expect(AIWorkbenchController.resolvedEstimatedBytes(for: multiFile, useDirect: false) == 15_686_273_120)

        let noFiles = AIQuantizationVariant(
            quantLabel: "Q4_K_M",
            pullRef: "hf.co/Test/Model:Q4_K_M",
            downloadURLs: [],
            sizeBytes: 4_200_000_000,
            isSharded: false,
            shardCount: 1,
            files: [],
            memoryFit: fit
        )
        #expect(AIWorkbenchController.resolvedEstimatedBytes(for: noFiles, useDirect: true) == 4_200_000_000)
        #expect(AIWorkbenchController.resolvedEstimatedBytes(for: nil, useDirect: true) == nil)
    }

    @Test @MainActor func benchmarkSelectedModelAutoReconcilesAndOpenInBenchmarkResolvesNames() {
        func makeInstalled(_ name: String, source: AIModelRegistrySource = .ollama) -> AIInstalledModel {
            AIInstalledModel(
                id: name,
                name: name,
                source: source,
                sizeBytes: 1024,
                parameterSize: nil,
                quantization: nil,
                family: nil,
                contextLength: nil,
                capabilities: [],
                modifiedAt: nil,
                offlineReadOnly: false
            )
        }

        let msFull = "modelscope.cn/unsloth/Muse-Glimmer-1.5-30B-GGUF:UD-Q4_K_XL"
        let msShort = "Muse-Glimmer-1.5-30B-GGUF:UD-Q4_K_XL"
        let hfMirror = "hf-mirror/Qwen/Qwen3-8B-GGUF:Q4_K_M"
        let hfCo = "hf.co/Qwen/Qwen3-8B-GGUF:Q4_K_M"
        let official = "qwen3.5:4b"

        let ctrl = AIWorkbenchController.makeForTesting()
        ctrl.installedModels = [
            makeInstalled(official, source: .ollama),
            makeInstalled(msFull, source: .modelscope),
            makeInstalled(hfMirror, source: .huggingface),
        ]

        // Exact, hf.co <-> hf-mirror, suffix, and miss
        #expect(ctrl.resolveInstalledModelName(official) == official)
        #expect(ctrl.resolveInstalledModelName(hfCo) == hfMirror)
        #expect(ctrl.resolveInstalledModelName(msShort) == msFull)
        #expect(ctrl.resolveInstalledModelName("nonexistent:7b") == nil)

        // Reverse swap: hf-mirror -> hf.co when only hf.co is installed
        #expect(AIWorkbenchController.resolveInstalledModelName(hfMirror, in: [makeInstalled(hfCo, source: .huggingface)]) == hfCo)

        // Offline short name auto-corrects to full name when online models arrive
        ctrl.benchmarkSelectedModel = msShort
        ctrl.syncBenchmarkSelectedModel()
        #expect(ctrl.benchmarkSelectedModel == msFull)

        // openInBenchmark resolves short names and hf.co aliases
        ctrl.selectedSegment = .hub
        ctrl.openInBenchmark(msShort)
        #expect(ctrl.benchmarkSelectedModel == msFull)
        #expect(ctrl.selectedSegment == .benchmark)
        ctrl.openInBenchmark(hfCo)
        #expect(ctrl.benchmarkSelectedModel == hfMirror)

        // Stale deleted model falls back to first installed; empty list clears selection
        ctrl.benchmarkSelectedModel = "deleted:1b"
        ctrl.syncBenchmarkSelectedModel()
        #expect(ctrl.benchmarkSelectedModel == official)
        ctrl.installedModels = []
        ctrl.syncBenchmarkSelectedModel()
        #expect(ctrl.benchmarkSelectedModel == "")
    }
}
