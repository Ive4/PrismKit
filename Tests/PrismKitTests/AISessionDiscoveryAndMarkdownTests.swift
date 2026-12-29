// SPDX-License-Identifier: MIT

import XCTest
@testable import PrismKit

final class AISessionDiscoveryAndMarkdownTests: XCTestCase {
    func testMarkdownParserCoversCoreBlocksAndUnclosedFence() {
        let md = """
        # Heading One

        Intro with **bold** and `inline`.

        - Alpha
        - Beta

        1. First
        2. Second

        > Quoted note

        | Key | Value |
        | --- | --- |
        | Port | 37225 |

        ---

        ```swift
        let x = 1
        ```

        ~~~go
        fmt.Println("unclosed")
        """

        let blocks = AISessionMarkdownParser.parse(md)
        XCTAssertEqual(blocks.count, 9)
        XCTAssertEqual(blocks[0], .heading(level: 1, text: "Heading One"))
        XCTAssertEqual(blocks[1], .paragraph(text: "Intro with **bold** and `inline`."))
        XCTAssertEqual(blocks[2], .bulletList(items: ["Alpha", "Beta"]))
        XCTAssertEqual(blocks[3], .numberedList(items: [
            .init(marker: "1.", text: "First"),
            .init(marker: "2.", text: "Second"),
        ]))
        XCTAssertEqual(blocks[4], .blockquote(text: "Quoted note"))
        XCTAssertEqual(blocks[5], .table(headers: ["Key", "Value"], rows: [["Port", "37225"]]))
        XCTAssertEqual(blocks[6], .divider)
        XCTAssertEqual(blocks[7], .codeBlock(language: "swift", code: "let x = 1"))
        XCTAssertEqual(blocks[8], .codeBlock(language: "go", code: "fmt.Println(\"unclosed\")"))

        let attr = AISessionMarkdownParser.inlineAttributedString("Hello **world** `code`")
        XCTAssertEqual(String(attr.characters), "Hello world code")
    }

    func testBeaconParsingAndDeduplication() throws {
        let json = """
        {
          "proto": 1,
          "type": "prism-node-beacon",
          "node_id": "win-123",
          "node_name": "WORKSTATION-PC",
          "platform": "windows",
          "port": 37225,
          "fp": "AABBCCDD",
          "tailscale_ip": "100.64.5.6",
          "allow_lan": false,
          "pairing_open": true
        }
        """.data(using: .utf8)!

        // When allow_lan is false and tailscale_ip exists, prefer tailscale_ip over LAN sender.
        let parsed = AISessionDiscovery.parseBeacon(data: json, senderIP: "192.168.1.50", localNodeID: "mac-local")
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.nodeID, "win-123")
        XCTAssertEqual(parsed?.hostPort, "100.64.5.6:37225")
        XCTAssertEqual(parsed?.source, .tailscale)
        XCTAssertEqual(parsed?.pairingOpen, true)
        XCTAssertEqual(parsed?.fingerprint, "aabbccdd")

        // Self-beacon must be ignored.
        XCTAssertNil(AISessionDiscovery.parseBeacon(data: json, senderIP: "192.168.1.50", localNodeID: "win-123"))

        // Merging a beacon with known nodeID replaces fallback hostPort-only Tailscale entry.
        var table: [String: DiscoveredSessionNode] = [
            "100.64.5.6:37225": DiscoveredSessionNode(
                id: "100.64.5.6:37225",
                nodeID: nil,
                nodeName: "workstation",
                platform: "windows",
                hostPort: "100.64.5.6:37225",
                fingerprint: nil,
                source: .tailscale,
                pairingOpen: false,
                allowLAN: false,
                online: true,
                lastSeen: Date()
            ),
        ]
        AISessionDiscovery.mergeNode(parsed!, into: &table)
        XCTAssertEqual(table.count, 1)
        XCTAssertEqual(table["win-123"]?.pairingOpen, true)
    }

    @MainActor
    func testControllerDiscoveryDefaultsOff() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = AISessionConfig()
        cfg.enabled = true
        cfg.gatewayAutoStart = false
        let controller = AISessionController(config: cfg, dataDirectory: tmp, homeDirectory: tmp, nodeIDOverride: "test-local")
        XCTAssertFalse(controller.isDiscoveryScanning)
        XCTAssertTrue(controller.discoveredNodes.isEmpty)
        XCTAssertTrue(controller.nearbyUnpairedNodes.isEmpty)
        controller.setDiscoveryScanning(false)
        XCTAssertFalse(controller.isDiscoveryScanning)
        controller.shutdownSync()
    }

    @MainActor
    func testControllerSetNodeEnabledPersistsAndToggles() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = AISessionConfig()
        cfg.enabled = true
        cfg.gatewayAutoStart = false
        cfg.pairedNodes = [
            PairedSessionNode(
                nodeID: "win-node-1",
                nodeName: "WORKSTATION-PC",
                platform: "windows",
                hostPort: "100.64.1.8:37225",
                publicKeyBase64: "AAAA",
                fingerprint: "abcd1234",
                enabled: true
            ),
        ]

        let controller = AISessionController(config: cfg, dataDirectory: tmp, homeDirectory: tmp, nodeIDOverride: "test-local")
        var mutated: [AISessionConfig] = []
        controller.onConfigMutated = { mutated.append($0) }

        controller.setNodeEnabled("win-node-1", enabled: false)
        XCTAssertEqual(controller.currentConfig.pairedNodes.first?.enabled, false)
        XCTAssertEqual(mutated.count, 1)
        XCTAssertEqual(mutated.last?.pairedNodes.first?.enabled, false)
        XCTAssertNotNil(controller.toast)

        controller.setNodeEnabled("win-node-1", enabled: true)
        XCTAssertEqual(controller.currentConfig.pairedNodes.first?.enabled, true)
        XCTAssertEqual(mutated.count, 2)
        XCTAssertEqual(mutated.last?.pairedNodes.first?.enabled, true)

        // Unknown node ID is a no-op.
        controller.setNodeEnabled("missing-node", enabled: false)
        XCTAssertEqual(mutated.count, 2)

        // Removing a different node preserves selectedNodeFilter; removing the filtered node resets it to "all".
        controller.selectedNodeFilter = "win-node-1"
        controller.removePairedNode("other-node")
        XCTAssertEqual(controller.selectedNodeFilter, "win-node-1")
        controller.removePairedNode("win-node-1")
        XCTAssertEqual(controller.selectedNodeFilter, "all")
        controller.shutdownSync()
    }

    @MainActor
    func testControllerLastSyncAtUpdatedOnSuccessfulSyncAllNodes() async {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = AISessionConfig()
        cfg.enabled = true
        cfg.gatewayAutoStart = false
        cfg.enabledTools = []
        let controller = AISessionController(config: cfg, dataDirectory: tmp, homeDirectory: tmp, nodeIDOverride: "test-local")
        XCTAssertNil(controller.lastSyncAt)

        await controller.syncAllNodes(quickFlush: false, forceFullRescan: false)
        XCTAssertNotNil(controller.lastSyncAt)
        controller.shutdownSync()
    }
}
