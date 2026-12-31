// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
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

        let plainAttr = AISessionMarkdownParser.inlineAttributedString("Plain text without markdown")
        XCTAssertEqual(String(plainAttr.characters), "Plain text without markdown")

        let rendered = AISessionMarkdownParser.renderBlocks(md)
        XCTAssertEqual(rendered.count, blocks.count)
        if case .numberedList(let items) = rendered[3] {
            XCTAssertEqual(items.map(\.marker), ["1.", "2."])
            XCTAssertEqual(items.map { String($0.attributed.characters) }, ["First", "Second"])
        } else {
            XCTFail("Expected numberedList at index 3")
        }
        if case .table(let headers, let rows) = rendered[5] {
            XCTAssertEqual(headers.map { String($0.characters) }, ["Key", "Value"])
            XCTAssertEqual(rows.map { $0.map { String($0.characters) } }, [["Port", "37225"]])
        } else {
            XCTFail("Expected table at index 5")
        }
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

    func testBindInterfaceConfigBackwardCompatibilityAndRoundTrip() throws {
        let oldJSON = Data(#"{"enabled":true,"workerPort":37225}"#.utf8)
        let decodedOld = try JSONDecoder().decode(AISessionConfig.self, from: oldJSON)
        XCTAssertEqual(decodedOld.bindInterface, "")

        var cfg = AISessionConfig()
        cfg.bindInterface = "  en0  "
        let encoded = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(AISessionConfig.self, from: encoded)
        XCTAssertEqual(decoded.bindInterface, "en0")
        XCTAssertEqual(cfg.clampedPorts().bindInterface, "en0")
    }

    func testResolveAdvertiseHostAndBroadcastTargetsRespectBindInterface() {
        let en0 = AISessionNetworkInterface(
            name: "en0", displayName: "Wi-Fi", ipv4: "192.168.1.20", ipv4Addrs: ["192.168.1.20"],
            broadcast: "192.168.1.255", kind: .lan, isUp: true, isTailscale: false, isLinkLocal: false
        )
        let en5 = AISessionNetworkInterface(
            name: "en5", displayName: "Ethernet", ipv4: "10.0.0.12", ipv4Addrs: ["10.0.0.12"],
            broadcast: "10.0.0.255", kind: .lan, isUp: true, isTailscale: false, isLinkLocal: false
        )
        let utunTS = AISessionNetworkInterface(
            name: "utun6", displayName: "Tailscale", ipv4: "100.64.9.9", ipv4Addrs: ["100.64.9.9"],
            broadcast: nil, kind: .tailscale, isUp: true, isTailscale: true, isLinkLocal: false
        )
        let list = [en5, en0, utunTS]

        // Auto prefers Tailscale > en0 > other LAN
        XCTAssertEqual(AISessionWorkerServer.resolveAdvertiseHost(bindingInterface: "", in: list), "100.64.9.9")
        XCTAssertEqual(AISessionWorkerServer.resolveAdvertiseHost(bindingInterface: "", in: [en5, en0]), "192.168.1.20")
        XCTAssertEqual(AISessionWorkerServer.resolveAdvertiseHost(bindingInterface: "", in: [en5]), "10.0.0.12")
        XCTAssertEqual(AISessionWorkerServer.resolveAdvertiseHost(bindingInterface: "", in: []), "127.0.0.1")

        // Explicit binding strictly resolves that interface or nil
        XCTAssertEqual(AISessionWorkerServer.resolveAdvertiseHost(bindingInterface: "en5", in: list), "10.0.0.12")
        XCTAssertEqual(AISessionWorkerServer.resolveAdvertiseHost(bindingInterface: "  UTUN6  ", in: list), "100.64.9.9")
        XCTAssertNil(AISessionWorkerServer.resolveAdvertiseHost(bindingInterface: "nonexistent99", in: list))

        // Broadcast targets never fall back when bound interface does not exist
        XCTAssertTrue(AISessionDiscovery.ipv4BroadcastTargets(boundInterface: "nonexistent99").isEmpty)
        XCTAssertTrue(AISessionDiscovery.ipv4BroadcastTargets(from: list, boundInterface: "utun6").isEmpty)
        XCTAssertEqual(AISessionDiscovery.ipv4BroadcastTargets(from: list, boundInterface: "en5"), ["10.0.0.255"])
        XCTAssertTrue(AISessionDiscovery.ipv4BroadcastTargets(from: list, boundInterface: nil).contains("255.255.255.255"))
    }

    func testClassifyAndResolveNetworkInterfacesMatchesPrismNodeSemantics() {
        let raws = [
            RawAISessionNetworkInterface(name: "en0", displayName: "Wi-Fi", isUp: true, ipv4Addrs: ["192.168.11.72"], broadcast: "192.168.11.255"),
            RawAISessionNetworkInterface(name: "utun9", displayName: "", isUp: true, ipv4Addrs: ["198.18.0.1"]),
            RawAISessionNetworkInterface(name: "Tailscale-Corp", displayName: "", isUp: true, ipv4Addrs: ["169.254.12.34"]),
            RawAISessionNetworkInterface(name: "utun6", displayName: "", isUp: true, ipv4Addrs: ["169.254.1.2", "100.64.8.9"]),
            RawAISessionNetworkInterface(name: "en7", displayName: "USB LAN", isUp: false, ipv4Addrs: ["10.2.3.4"]),
            RawAISessionNetworkInterface(name: "lo0", displayName: "Loopback", isUp: true, isLoopback: true, ipv4Addrs: ["127.0.0.1"]),
        ]
        let classified = AISessionDiscovery.classifyNetworkInterfaces(raws)
        // Loopback excluded; sort order: Tailscale (up, routable) > VPN > LAN > others/link-local/down
        XCTAssertEqual(classified.map(\.name), ["utun6", "utun9", "en0", "en7", "Tailscale-Corp"])

        XCTAssertEqual(classified[0].kind, .tailscale)
        XCTAssertEqual(classified[0].ipv4, "100.64.8.9")
        XCTAssertFalse(classified[0].isLinkLocal)

        XCTAssertEqual(classified[1].kind, .vpn)
        XCTAssertEqual(classified[2].kind, .lan)
        XCTAssertEqual(classified[2].titleLabel, "Wi-Fi · en0")

        let disconnectedTS = classified.first(where: { $0.name == "Tailscale-Corp" })
        XCTAssertEqual(disconnectedTS?.isTailscale, true)
        XCTAssertEqual(disconnectedTS?.isLinkLocal, true)

        // Case-insensitive resolve succeeds for routable NIC
        if case .success(let resolved) = AISessionDiscovery.resolveInterface(named: "UTUN6", in: classified) {
            XCTAssertEqual(resolved?.name, "utun6")
            XCTAssertEqual(resolved?.ipv4, "100.64.8.9")
        } else {
            XCTFail("Expected UTUN6 to resolve case-insensitively")
        }

        // Missing, down, and link-local interfaces must fail cleanly
        XCTAssertEqual(
            AISessionDiscovery.resolveInterface(named: "missing0", in: classified),
            .failure(.notFound("missing0"))
        )
        XCTAssertEqual(
            AISessionDiscovery.resolveInterface(named: "en7", in: classified),
            .failure(.interfaceDown("en7"))
        )
        XCTAssertEqual(
            AISessionDiscovery.resolveInterface(named: "Tailscale-Corp", in: classified),
            .failure(.linkLocalOnly("Tailscale-Corp", "169.254.12.34"))
        )
    }

    func testParseAndMergeUserspaceTailscaleStatusJSON() {
        let runningJSON = """
        {
          "Version": "1.104.7",
          "TUN": true,
          "BackendState": "Running",
          "TailscaleIPs": ["100.125.1.62", "fd7a:115c:a1e0::d735:140"],
          "Self": {
            "HostName": "ive4demacbook-pro",
            "TailscaleIPs": ["100.125.1.62", "fd7a:115c:a1e0::d735:140"],
            "TailnetName": "yyg0504@gmail.com"
          },
          "CurrentTailnet": {
            "Name": "yyg0504@gmail.com"
          }
        }
        """.data(using: .utf8)!

        let parsed = AISessionDiscovery.parseTailscaleStatusJSON(runningJSON)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].name, "tailscale")
        XCTAssertEqual(parsed[0].ipv4, "100.125.1.62")
        XCTAssertEqual(parsed[0].kind, .tailscale)
        XCTAssertTrue(parsed[0].isTailscale)
        XCTAssertTrue(parsed[0].isUserspace)
        XCTAssertTrue(parsed[0].isUp)
        XCTAssertFalse(parsed[0].isLinkLocal)
        XCTAssertEqual(parsed[0].titleLabel, "Tailscale · yyg0504@gmail.com")

        let en0 = AISessionNetworkInterface(
            name: "en0", displayName: "Wi-Fi", ipv4: "192.168.11.72", ipv4Addrs: ["192.168.11.72"],
            broadcast: "192.168.11.255", kind: .lan, isUp: true, isTailscale: false, isLinkLocal: false
        )
        // Userspace Tailscale ranks ahead of LAN when absent from kernel interfaces
        let merged = AISessionDiscovery.mergeUserspaceTailscaleInterfaces(kernel: [en0], userspace: parsed)
        XCTAssertEqual(merged.map(\.name), ["tailscale", "en0"])

        // Deduplicated when a real kernel utun already carries the same Tailscale IPv4
        let kernelTS = AISessionNetworkInterface(
            name: "utun6", displayName: "", ipv4: "100.125.1.62", ipv4Addrs: ["100.125.1.62"],
            broadcast: nil, kind: .tailscale, isUp: true, isTailscale: true, isLinkLocal: false
        )
        let deduped = AISessionDiscovery.mergeUserspaceTailscaleInterfaces(kernel: [en0, kernelTS], userspace: parsed)
        XCTAssertEqual(deduped.map(\.name), ["utun6", "en0"])

        // Stopped with no IPs yields empty list
        let stoppedEmptyJSON = #"{"BackendState":"Stopped","TailscaleIPs":null,"Self":null}"#.data(using: .utf8)!
        XCTAssertTrue(AISessionDiscovery.parseTailscaleStatusJSON(stoppedEmptyJSON).isEmpty)

        // Stopped with an IP marks isUp=false and fails resolveInterface cleanly
        let stoppedWithIPJSON = #"{"BackendState":"Stopped","TailscaleIPs":["100.125.1.62"]}"#.data(using: .utf8)!
        let stoppedParsed = AISessionDiscovery.parseTailscaleStatusJSON(stoppedWithIPJSON)
        XCTAssertEqual(stoppedParsed.count, 1)
        XCTAssertFalse(stoppedParsed[0].isUp)
        XCTAssertEqual(
            AISessionDiscovery.resolveInterface(named: "tailscale", in: stoppedParsed),
            .failure(.interfaceDown("tailscale"))
        )
    }

    @MainActor
    func testWorkerServerAndControllerRespectBoundInterface() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = try AISessionStore(databaseURL: tmp.appendingPathComponent("hub.sqlite"))
        let server = AISessionWorkerServer(dataDirectory: tmp, store: store)
        defer { server.stop() }

        // 1) Direct worker server rejects nonexistent interface without fallback
        XCTAssertThrowsError(try server.start(port: 0, bindInterface: "nonexistent99"))
        XCTAssertFalse(server.isRunning)
        XCTAssertEqual(server.boundPort, 0)
        XCTAssertNil(server.boundIP)
        XCTAssertThrowsError(try server.generatePairingTicket(port: 37225, bindInterface: "nonexistent99"))

        // 2) Controller in worker mode exposes error for missing interface
        var cfg = AISessionConfig()
        cfg.enabled = true
        cfg.roleMode = .workerNode
        cfg.gatewayAutoStart = false
        cfg.workerPort = 47225
        cfg.bindInterface = "nonexistent99"
        let controller = AISessionController(config: cfg, dataDirectory: tmp.appendingPathComponent("ctrl"), homeDirectory: tmp, nodeIDOverride: "test-local")
        defer { controller.shutdownSync() }
        controller.startIfNeeded()
        XCTAssertFalse(controller.workerServerRunning)
        XCTAssertNil(controller.workerBoundAddress)
        XCTAssertTrue(controller.workerServerError?.contains("nonexistent99") == true)

        guard let target = AISessionDiscovery.availableNetworkInterfaces().first(where: { $0.isUp && !$0.isLinkLocal }) else { return }

        // 3) Binding to an active interface succeeds and embeds that IP in pairing URI
        try server.start(port: 0, bindInterface: target.name)
        XCTAssertTrue(server.isRunning)
        XCTAssertEqual(server.boundInterface, target.name)
        XCTAssertEqual(server.boundIP, target.ipv4)
        XCTAssertGreaterThan(server.boundPort, 0)
        let ticket = try server.generatePairingTicket(port: server.boundPort, bindInterface: target.name)
        XCTAssertTrue(ticket.uri.contains("\(target.ipv4):\(server.boundPort)"))

        // Switching back to Auto rebinds cleanly
        try server.start(port: 0, bindInterface: "")
        XCTAssertTrue(server.isRunning)
        XCTAssertEqual(server.boundInterface, "")
        XCTAssertNil(server.boundIP)
        XCTAssertGreaterThan(server.boundPort, 0)

        // Controller binding to active interface via selectBindInterface and back to Auto
        controller.selectBindInterface(target.name)
        XCTAssertTrue(controller.workerServerRunning)
        XCTAssertNil(controller.workerServerError)
        XCTAssertTrue(controller.workerBoundAddress?.hasPrefix("\(target.ipv4):") == true)
        XCTAssertEqual(controller.currentConfig.bindInterface, target.name)

        controller.selectBindInterface("")
        XCTAssertTrue(controller.workerServerRunning)
        XCTAssertNil(controller.workerServerError)
        XCTAssertNotNil(controller.workerBoundAddress)
        XCTAssertEqual(controller.currentConfig.bindInterface, "")
    }

    func testParseTailscaleHealthRequiresValidActiveService() {
        let peer = TailscaleDiscoveredPeer(
            id: "peer-key-1",
            hostName: "workstation-ts",
            dnsName: "workstation-ts.tail.ts.net",
            ipv4: "100.64.5.10",
            os: "Windows",
            online: true,
            suggestedHostPort: "100.64.5.10:37225"
        )
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        // 1) Valid 200 response with ok=true and remote node_id succeeds.
        let validJSON = Data(#"{"ok":true,"node_id":"win-99","node_name":"  Workstation  ","platform":"Windows","fp":"AABBCC11","pairing_open":true}"#.utf8)
        let parsed = AISessionDiscovery.parseTailscaleHealth(
            data: validJSON,
            statusCode: 200,
            peer: peer,
            localNodeID: "mac-local",
            now: now
        )
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.id, "win-99")
        XCTAssertEqual(parsed?.nodeID, "win-99")
        XCTAssertEqual(parsed?.nodeName, "Workstation")
        XCTAssertEqual(parsed?.platform, "windows")
        XCTAssertEqual(parsed?.hostPort, "100.64.5.10:37225")
        XCTAssertEqual(parsed?.fingerprint, "aabbcc11")
        XCTAssertEqual(parsed?.source, .tailscale)
        XCTAssertEqual(parsed?.pairingOpen, true)
        XCTAssertEqual(parsed?.lastSeen, now)

        // Blank node_name/platform falls back to Tailscale peer metadata.
        let minimalJSON = Data(#"{"ok":true,"node_id":"win-100","node_name":"   ","platform":""}"#.utf8)
        let fallbackParsed = AISessionDiscovery.parseTailscaleHealth(
            data: minimalJSON,
            statusCode: 200,
            peer: peer,
            localNodeID: "mac-local",
            now: now
        )
        XCTAssertEqual(fallbackParsed?.nodeName, "workstation-ts")
        XCTAssertEqual(fallbackParsed?.platform, "windows")
        XCTAssertEqual(fallbackParsed?.pairingOpen, false)

        // 2) Non-200 status must be rejected.
        XCTAssertNil(AISessionDiscovery.parseTailscaleHealth(data: validJSON, statusCode: 404, peer: peer, localNodeID: "mac-local", now: now))
        XCTAssertNil(AISessionDiscovery.parseTailscaleHealth(data: validJSON, statusCode: 500, peer: peer, localNodeID: "mac-local", now: now))

        // 3) ok != true or missing ok must be rejected.
        let okFalse = Data(#"{"ok":false,"node_id":"win-99"}"#.utf8)
        let okMissing = Data(#"{"node_id":"win-99"}"#.utf8)
        XCTAssertNil(AISessionDiscovery.parseTailscaleHealth(data: okFalse, statusCode: 200, peer: peer, localNodeID: "mac-local", now: now))
        XCTAssertNil(AISessionDiscovery.parseTailscaleHealth(data: okMissing, statusCode: 200, peer: peer, localNodeID: "mac-local", now: now))

        // 4) Missing, empty, or self node_id must be rejected.
        let emptyNodeID = Data(#"{"ok":true,"node_id":""}"#.utf8)
        let missingNodeID = Data(#"{"ok":true}"#.utf8)
        let selfNodeID = Data(#"{"ok":true,"node_id":"mac-local"}"#.utf8)
        XCTAssertNil(AISessionDiscovery.parseTailscaleHealth(data: emptyNodeID, statusCode: 200, peer: peer, localNodeID: "mac-local", now: now))
        XCTAssertNil(AISessionDiscovery.parseTailscaleHealth(data: missingNodeID, statusCode: 200, peer: peer, localNodeID: "mac-local", now: now))
        XCTAssertNil(AISessionDiscovery.parseTailscaleHealth(data: selfNodeID, statusCode: 200, peer: peer, localNodeID: "mac-local", now: now))

        // 5) Invalid / non-JSON body must be rejected.
        XCTAssertNil(AISessionDiscovery.parseTailscaleHealth(data: Data("not json".utf8), statusCode: 200, peer: peer, localNodeID: "mac-local", now: now))
        XCTAssertNil(AISessionDiscovery.parseTailscaleHealth(data: Data(), statusCode: 200, peer: peer, localNodeID: "mac-local", now: now))
    }

    func testCrossPlatformPathShorteningAndProjectNameInference() {
        XCTAssertEqual(
            AIHubFormatter.shortFilePath(#"d:\Projects\yudao-cloud\yudao-module-system\src\PageDefinitionDiscovery.java"#),
            "src/PageDefinitionDiscovery.java"
        )
        XCTAssertEqual(
            AIHubFormatter.shortFilePath("/Users/ive4/Projects/PrismKit/Sources/App.swift"),
            "Sources/App.swift"
        )
        XCTAssertEqual(
            AIHubFormatter.shortFilePath(#"C:\mixed/path\dir/file.txt"#),
            "dir/file.txt"
        )
        XCTAssertEqual(
            AIHubFormatter.shortFilePath(#"d:\trailing\slash\"#),
            "trailing/slash"
        )
        XCTAssertEqual(AIHubFormatter.shortFilePath("README.md"), "README.md")
        XCTAssertEqual(AIHubFormatter.shortFilePath("   "), "")

        XCTAssertEqual(CanonicalSession.inferProjectName(from: #"d:\Projects\yudao-cloud"#), "yudao-cloud")
        XCTAssertEqual(CanonicalSession.inferProjectName(from: #"C:\Users\L\repo\"#), "repo")
        XCTAssertEqual(CanonicalSession.inferProjectName(from: "/Users/ive4/Projects/PrismKit/"), "PrismKit")
        XCTAssertEqual(CanonicalSession.inferProjectName(from: ""), "")
    }

    @MainActor
    func testFlowLayoutsAndSplitPaneNeverOverflowWidth() {
        struct FrameProbeKey: PreferenceKey {
            static var defaultValue: [String: CGRect] = [:]
            static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
                value.merge(nextValue(), uniquingKeysWith: { $1 })
            }
        }
        func probe(_ name: String) -> some View {
            GeometryReader { g in
                Color.clear.preference(key: FrameProbeKey.self, value: [name: g.frame(in: .named("root"))])
            }
        }

        _ = NSApplication.shared
        let longPath = String(repeating: #"C:\Users\L\very_long_segment\"#, count: 8) + "output.txt"
        var captured: [String: CGRect] = [:]

        let root = ZStack(alignment: .bottomLeading) {
            HStack(spacing: 0) {
                Color.clear.frame(width: 210).background(probe("sidebar"))
                HStack(spacing: 0) {
                    Color.clear.frame(width: 340).background(probe("list"))
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 12) {
                            FlowChipWrap(spacing: 5) {
                                Text(verbatim: longPath)
                                    .font(PrismTypography.monospaced(11))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                            }
                            .background(probe("flowChipWrap"))

                            ArchiveFlowLayout(spacing: 6) {
                                Text(verbatim: longPath)
                                    .font(PrismTypography.monospaced(11))
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                            }
                            .background(probe("archiveFlow"))

                            LocalModelFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                                Text(verbatim: longPath)
                                    .font(PrismTypography.monospaced(11))
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .frame(height: 22)
                            }
                            .background(probe("localModelFlow"))
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 28)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .background(probe("detail"))
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .background(probe("main"))
            }
        }
        .coordinateSpace(name: "root")
        .onPreferenceChange(FrameProbeKey.self) { captured = $0 }

        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 700)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        guard let sidebar = captured["sidebar"],
              let list = captured["list"],
              let detail = captured["detail"],
              let flow = captured["flowChipWrap"],
              let archive = captured["archiveFlow"],
              let localModel = captured["localModelFlow"] else {
            XCTFail("Missing layout probe frames: \(captured.keys.sorted())")
            return
        }

        XCTAssertGreaterThanOrEqual(sidebar.minX, 0)
        XCTAssertEqual(list.minX, 210, accuracy: 1.0)
        XCTAssertLessThanOrEqual(detail.maxX, 1100.5)
        XCTAssertLessThanOrEqual(flow.width, detail.width + 0.5)
        XCTAssertLessThanOrEqual(archive.width, detail.width + 0.5)
        XCTAssertLessThanOrEqual(localModel.width, detail.width + 0.5)
    }

    @MainActor
    func testMarkdownTableAlignsAndStaysBounded() {
        struct SizeProbeKey: PreferenceKey {
            static var defaultValue: CGSize = .zero
            static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
                let next = nextValue()
                if next != .zero { value = next }
            }
        }

        _ = NSApplication.shared
        let markdown = """
        | 目录 | 数量 | 说明 |
        | --- | --- | --- |
        | `00_precheck/` | 3 份 | 发版前只读预检（支付方式 code 化、双开关、历史刷新） |
        | `03_pre_deploy_menu_and_permission/` | 8 份 | 发版前菜单、按钮与页面权限目录（含 `03_08` 目标完成率目录） |
        | `optional/` | 11 份 | 按环境现状条件执行（与 `permission-config-tapd-1001366` 重叠的 7 份目录、统计页对齐、旧营销表补丁、`RECEIPT_CODE_DEFAULT` 修复、停用 6 个旧查询按钮） |
        """

        var measured: CGSize = .zero
        let renderedBlocks = AISessionMarkdownParser.renderBlocks(markdown)
        let root = VStack(alignment: .leading, spacing: 0) {
            AISessionMarkdownView(markdown: markdown, renderedBlocks: renderedBlocks)
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: SizeProbeKey.self, value: g.size)
                    }
                )
        }
        .onPreferenceChange(SizeProbeKey.self) { measured = $0 }

        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 600)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))

        XCTAssertGreaterThan(measured.width, 0)
        XCTAssertLessThanOrEqual(measured.width, 500.5)
        XCTAssertGreaterThan(measured.height, 120.0)
    }
}
