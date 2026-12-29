// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import PrismKit

struct AISessionShellTests {
    private func makeTempDir(_ name: String = UUID().uuidString) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prism-aisessions-shell-test-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - AISessionConfig Backward-Compatible Decoding & Migration

    @Test func legacyMasterHubAndExtraKeysMigrateCleanly() throws {
        let legacyJSON = """
        {
            "enabled": true,
            "roleMode": "master_hub",
            "syncMode": "live_query_only",
            "gatewayAutoStart": true,
            "gatewayPort": 12436,
            "workerPort": 38225,
            "autoSyncIntervalMinutes": 30,
            "redactSecrets": true,
            "deduplicateOrchestrators": false,
            "enabledTools": ["claude", "codex"],
            "excludedPathPrefixes": ["/tmp/secret"],
            "customSources": [{"id": "c1", "name": "Aider", "directoryPath": "/tmp/aider", "enabled": true}],
            "pairedNodes": [{"nodeID": "n1", "nodeName": "win-pc", "platform": "windows", "hostPort": "100.64.0.2:37225", "publicKeyBase64": "abc", "fingerprint": "fp"}]
        }
        """
        let decoded = try JSONDecoder().decode(AISessionConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.enabled == true)
        #expect(decoded.roleMode == .multiMaster)
        #expect(decoded.syncMode == .liveQueryOnly)
        #expect(decoded.gatewayPort == 12436)
        #expect(decoded.workerPort == 38225)
    }

    @Test func legacyWorkerNodeMigratesToNode() throws {
        let json = #"{"enabled": false, "roleMode": "worker_node", "gatewayPort": 80, "workerPort": 99999}"#
        let decoded = try JSONDecoder().decode(AISessionConfig.self, from: Data(json.utf8))
        #expect(decoded.enabled == false)
        #expect(decoded.roleMode == .node)
        #expect(decoded.gatewayPort == 1024)
        #expect(decoded.workerPort == 65535)
    }

    @Test func newRoleModesAndDefaultsDecodeAccurately() throws {
        let empty = try JSONDecoder().decode(AISessionConfig.self, from: Data("{}".utf8))
        #expect(empty.enabled == true)
        #expect(empty.roleMode == .multiMaster)
        #expect(empty.syncMode == .incrementalMirror)
        #expect(empty.gatewayPort == AISessionConfig.defaultGatewayPort)
        #expect(empty.workerPort == AISessionConfig.defaultWorkerPort)
        #expect(empty.openShortcut == nil)

        let master = try JSONDecoder().decode(AISessionConfig.self, from: Data(#"{"roleMode":"master"}"#.utf8))
        #expect(master.roleMode == .master)

        let multi = try JSONDecoder().decode(AISessionConfig.self, from: Data(#"{"roleMode":"multi_master"}"#.utf8))
        #expect(multi.roleMode == .multiMaster)

        let node = try JSONDecoder().decode(AISessionConfig.self, from: Data(#"{"roleMode":"node"}"#.utf8))
        #expect(node.roleMode == .node)

        let unknown = try JSONDecoder().decode(AISessionConfig.self, from: Data(#"{"roleMode":"future_mode"}"#.utf8))
        #expect(unknown.roleMode == .multiMaster)
    }

    // MARK: - CLI Invocation Detection

    @Test func cliInvocationDetectionAndArgumentNormalization() {
        #expect(AISessionShellController.isCLIInvocation(["/Applications/PrismKit.app/Contents/MacOS/PrismKit", "--sessions-cli", "digest", "--days", "7"]) == true)
        #expect(AISessionShellController.isCLIInvocation(["/Users/alice/.local/bin/prism-sessions", "status", "--json"]) == true)
        #expect(AISessionShellController.isCLIInvocation(["prism-sessions"]) == true)
        #expect(AISessionShellController.isCLIInvocation(["/Applications/PrismKit.app/Contents/MacOS/PrismKit"]) == false)

        let normalized1 = AISessionShellController.normalizedCLIArguments(["/path/PrismKit", "--sessions-cli", "search", "SwiftUI", "--json"])
        #expect(normalized1 == ["search", "SwiftUI", "--json"])

        let normalized2 = AISessionShellController.normalizedCLIArguments(["prism-sessions", "handoff", "g1", "--last-turns", "5"])
        #expect(normalized2 == ["handoff", "g1", "--last-turns", "5"])
    }

    // MARK: - Helper Path Resolution

    @Test func helperResolutionPrefersBundleHelpersThenLocalBin() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let bundleURL = root.appendingPathComponent("PrismKit.app", isDirectory: true)
        let homeURL = root.appendingPathComponent("home", isDirectory: true)
        let helpersDir = bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
        let localBinDir = homeURL.appendingPathComponent(".local/bin", isDirectory: true)
        try fm.createDirectory(at: helpersDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: localBinDir, withIntermediateDirectories: true)

        let localBinHelper = localBinDir.appendingPathComponent("prism-node")
        try "#!/bin/sh\nexit 0\n".write(to: localBinHelper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: localBinHelper.path)

        let resolvedFallback = AISessionShellPaths.resolveHelper(
            named: "prism-node",
            bundleURL: bundleURL,
            homeDirectory: homeURL,
            fileManager: fm
        )
        #expect(resolvedFallback == localBinHelper)

        let bundledHelper = helpersDir.appendingPathComponent("prism-node")
        try "#!/bin/sh\nexit 0\n".write(to: bundledHelper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundledHelper.path)

        let resolvedBundled = AISessionShellPaths.resolveHelper(
            named: "prism-node",
            bundleURL: bundleURL,
            homeDirectory: homeURL,
            fileManager: fm
        )
        #expect(resolvedBundled == bundledHelper)

        let missing = AISessionShellPaths.resolveHelper(
            named: "nonexistent-prism-helper-xyz",
            bundleURL: bundleURL,
            homeDirectory: homeURL,
            fileManager: fm
        )
        #expect(missing == nil)
    }

    // MARK: - Gateway & Control Health DTO Decoding

    @Test func gatewayStatusDecodesBothSnakeCaseAndCamelCase() throws {
        let snakeJSON = """
        {
            "ok": true,
            "role_mode": "multi_master",
            "gateway_port": 11436,
            "local_node_id": "mac-studio-1",
            "total_session_count": 42,
            "paired_node_count": 3,
            "online_node_count": 2,
            "ui_capable": true,
            "counts_by_tool": {"claude": 15, "codex": 20, "antigravity": 7}
        }
        """
        let snake = try JSONDecoder().decode(AISessionGatewayStatusDTO.self, from: Data(snakeJSON.utf8))
        #expect(snake.ok == true)
        #expect(snake.roleMode == .multiMaster)
        #expect(snake.gatewayPort == 11436)
        #expect(snake.localNodeID == "mac-studio-1")
        #expect(snake.sessionCount == 42)
        #expect(snake.pairedNodeCount == 3)
        #expect(snake.onlineNodeCount == 2)
        #expect(snake.uiCapable == true)
        #expect(snake.toolStats.map(\.tool) == ["codex", "claude", "antigravity"])
        #expect(snake.toolStats.first?.displayName == "Codex")

        let camelJSON = """
        {
            "enabled": true,
            "roleMode": "master_hub",
            "gatewayPort": 11500,
            "localNodeID": "mbp-legacy",
            "totalSessionCount": 12,
            "pairedNodeCount": 1,
            "countsByTool": {"cursor": 12}
        }
        """
        let camel = try JSONDecoder().decode(AISessionGatewayStatusDTO.self, from: Data(camelJSON.utf8))
        #expect(camel.ok == true)
        #expect(camel.roleMode == .multiMaster)
        #expect(camel.gatewayPort == 11500)
        #expect(camel.sessionCount == 12)
        #expect(camel.pairedNodeCount == 1)
        #expect(camel.toolStats.count == 1)
        #expect(camel.toolStats[0].displayName == "Cursor")
    }

    @Test func controlHealthDTODecodesCleanly() throws {
        let json = #"{"ok":true,"pid":4242,"role_mode":"multi_master","ui_capable":true}"#
        let health = try JSONDecoder().decode(AISessionControlHealthDTO.self, from: Data(json.utf8))
        #expect(health.ok == true)
        #expect(health.pid == 4242)
        #expect(health.roleMode == .multiMaster)
        #expect(health.uiCapable == true)
    }
}
