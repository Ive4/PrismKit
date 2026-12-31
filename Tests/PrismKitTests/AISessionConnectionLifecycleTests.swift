// SPDX-License-Identifier: MIT

import CryptoKit
import Network
import XCTest
@testable import PrismKit

final class AISessionConnectionLifecycleTests: XCTestCase {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismkit-conn-lifecycle-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeNode(id: String, name: String = "Peer", port: Int = 59991, enabled: Bool = true) -> PairedSessionNode {
        PairedSessionNode(
            nodeID: id,
            nodeName: name,
            platform: "windows",
            hostPort: "127.0.0.1:\(port)",
            publicKeyBase64: Data(repeating: 1, count: 32).base64EncodedString(),
            fingerprint: String(repeating: "a", count: 32),
            enabled: enabled
        )
    }

    private func makeConfig(nodes: [PairedSessionNode], roleMode: AISessionRoleMode = .masterHub, syncMode: AISessionSyncMode = .incrementalMirror, enabled: Bool = true) -> AISessionConfig {
        var cfg = AISessionConfig()
        cfg.enabled = enabled
        cfg.roleMode = roleMode
        cfg.syncMode = syncMode
        cfg.gatewayAutoStart = false
        cfg.autoSyncIntervalMinutes = 0
        cfg.enabledTools = []
        cfg.pairedNodes = nodes
        return cfg
    }

    func testThreeStateConnectionStatusTransitions() {
        var state = AISessionNodeRuntimeState()
        XCTAssertEqual(state.connectionStatus, .checking)
        XCTAssertEqual(state.consecutiveFailures, 0)

        state.lastCheckedAt = Date()
        state.online = false
        state.consecutiveFailures = 1
        XCTAssertEqual(state.connectionStatus, .offline)

        state.online = true
        state.consecutiveFailures = 0
        XCTAssertEqual(state.connectionStatus, .online)

        // Even if lastCheckedAt is nil, online == true resolves to .online.
        var onlineOnly = AISessionNodeRuntimeState(online: true, lastCheckedAt: nil)
        XCTAssertEqual(onlineOnly.connectionStatus, .online)
        onlineOnly.online = false
        XCTAssertEqual(onlineOnly.connectionStatus, .checking)
    }

    @MainActor
    func testSingleFlightCoalescingAndCooldown() async throws {
        let dir = try makeTempDir("coalesce")
        defer { try? FileManager.default.removeItem(at: dir) }

        let home = dir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let node = makeNode(id: "peer-1", name: "WinBox")
        let clockBox = Locked(Date(timeIntervalSince1970: 1_700_000_000))
        let probeCalls = Locked(0)
        let receivedTimeouts = Locked([TimeInterval]())
        let gate = AsyncGate()

        let controller = AISessionController(
            config: makeConfig(nodes: [node]),
            dataDirectory: dir,
            homeDirectory: home,
            nodeIDOverride: "local-test",
            healthProbe: { _, timeout in
                probeCalls.update { $0 += 1 }
                receivedTimeouts.update { $0.append(timeout) }
                await gate.wait()
            },
            nowProvider: { clockBox.get() }
        )
        defer { controller.shutdownSync() }

        // Launch two concurrent health checks; only one probe should execute.
        let t1 = Task { await controller.checkNodesHealthIfStale(minAge: 10, forceBypassBackoff: true) }
        let t2 = Task { await controller.checkNodesHealthIfStale(minAge: 10, forceBypassBackoff: true) }
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(probeCalls.get(), 1)
        await gate.open()
        await t1.value
        await t2.value

        XCTAssertEqual(receivedTimeouts.get(), [AISessionController.healthCheckTimeout])
        XCTAssertEqual(controller.nodeStates["peer-1"]?.connectionStatus, AISessionNodeConnectionStatus.online)
        XCTAssertEqual(controller.nodeStates["peer-1"]?.consecutiveFailures, 0)

        // Within 10s cooldown -> skipped.
        clockBox.set(Date(timeIntervalSince1970: 1_700_000_005))
        await controller.checkNodesHealthIfStale(minAge: 10, forceBypassBackoff: true)
        XCTAssertEqual(probeCalls.get(), 1)

        // Past 10s cooldown -> probed again.
        clockBox.set(Date(timeIntervalSince1970: 1_700_000_011))
        await controller.checkNodesHealthIfStale(minAge: 10, forceBypassBackoff: true)
        XCTAssertEqual(probeCalls.get(), 2)
    }

    @MainActor
    func testThreeFailureBackoffAndForceBypass() async throws {
        let dir = try makeTempDir("backoff")
        defer { try? FileManager.default.removeItem(at: dir) }

        let home = dir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let node = makeNode(id: "peer-fail", name: "OfflineBox")
        let clockBox = Locked(Date(timeIntervalSince1970: 1_700_001_000))
        let probeCalls = Locked(0)
        let shouldSucceed = Locked(false)

        let controller = AISessionController(
            config: makeConfig(nodes: [node]),
            dataDirectory: dir,
            homeDirectory: home,
            nodeIDOverride: "local-test",
            healthProbe: { _, _ in
                probeCalls.update { $0 += 1 }
                if !shouldSucceed.get() {
                    throw NSError(domain: "TestProbe", code: -1, userInfo: [NSLocalizedDescriptionKey: "unreachable"])
                }
            },
            nowProvider: { clockBox.get() }
        )
        defer { controller.shutdownSync() }

        // Accumulate 3 consecutive failures.
        for i in 0..<3 {
            clockBox.set(Date(timeIntervalSince1970: 1_700_001_000 + Double(i * 15)))
            await controller.checkNodesHealthIfStale(minAge: 10, forceBypassBackoff: false)
        }
        XCTAssertEqual(probeCalls.get(), 3)
        XCTAssertEqual(controller.nodeStates["peer-fail"]?.consecutiveFailures, 3)
        XCTAssertEqual(controller.nodeStates["peer-fail"]?.connectionStatus, AISessionNodeConnectionStatus.offline)

        // 60s later without forceBypassBackoff -> still inside 5-min backoff, skipped.
        clockBox.set(Date(timeIntervalSince1970: 1_700_001_030 + 60))
        await controller.checkNodesHealthIfStale(minAge: 60, forceBypassBackoff: false)
        XCTAssertEqual(probeCalls.get(), 3)

        // Same timestamp WITH forceBypassBackoff -> probed immediately!
        await controller.checkNodesHealthIfStale(minAge: 10, forceBypassBackoff: true)
        XCTAssertEqual(probeCalls.get(), 4)
        XCTAssertEqual(controller.nodeStates["peer-fail"]?.consecutiveFailures, 4)

        // After 301s with forceBypassBackoff == false -> backoff elapsed, probe succeeds and resets count.
        shouldSucceed.set(true)
        clockBox.set(Date(timeIntervalSince1970: 1_700_001_030 + 60 + 301))
        await controller.checkNodesHealthIfStale(minAge: 60, forceBypassBackoff: false)
        XCTAssertEqual(probeCalls.get(), 5)
        XCTAssertEqual(controller.nodeStates["peer-fail"]?.connectionStatus, AISessionNodeConnectionStatus.online)
        XCTAssertEqual(controller.nodeStates["peer-fail"]?.consecutiveFailures, 0)
    }

    @MainActor
    func testStartupSilentSyncSkipsRecentOfflineAndCancelsOnManualSync() async throws {
        let dir = try makeTempDir("startup-sync")
        defer { try? FileManager.default.removeItem(at: dir) }

        let home = dir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let recentOffline = makeNode(id: "peer-off", name: "RecentOff", port: 59992)
        let staleOffline = makeNode(id: "peer-stale", name: "StaleOff", port: 59993)
        let now = Date(timeIntervalSince1970: 1_700_002_000)

        let controller = AISessionController(
            config: makeConfig(nodes: [recentOffline, staleOffline]),
            dataDirectory: dir,
            homeDirectory: home,
            nodeIDOverride: "local-test",
            healthProbe: { node, _ in
                if node.nodeID == "peer-off" {
                    throw NSError(domain: "TestProbe", code: -1)
                }
            },
            nowProvider: { now }
        )
        defer { controller.shutdownSync() }

        // Pre-seed: peer-off confirmed offline 2s ago (should be skipped); peer-stale confirmed offline 15s ago (should be synced).
        controller.nodeStates["peer-off"] = AISessionNodeRuntimeState(
            online: false,
            syncing: false,
            lastError: "down",
            lastCheckedAt: now.addingTimeInterval(-2),
            consecutiveFailures: 1
        )
        controller.nodeStates["peer-stale"] = AISessionNodeRuntimeState(
            online: false,
            syncing: false,
            lastError: "down",
            lastCheckedAt: now.addingTimeInterval(-15),
            consecutiveFailures: 1
        )

        controller.startupSilentSyncDelayNs = 80_000_000
        controller.startIfNeeded()
        XCTAssertTrue(controller.isStartupSilentSyncPending)

        // Wait for T=0s health check + T=+80ms startup silent sync to run.
        // Expected flow:
        // - peer-off: T=0s probe fails (consecutiveFailures: 1 -> 2, lastCheckedAt = now).
        //             T=+80ms silent sync sees confirmed offline <10s ago -> SKIPS sync (stays 2).
        // - peer-stale: T=0s probe succeeds (online = true, consecutiveFailures: 1 -> 0).
        //               T=+80ms silent sync runs syncNode against closed port -> fails (online = false, consecutiveFailures: 0 -> 1).
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertFalse(controller.isStartupSilentSyncPending)
        XCTAssertEqual(controller.nodeStates["peer-off"]?.consecutiveFailures, 2, "Recently offline node should be skipped by startup silent sync")
        XCTAssertEqual(controller.nodeStates["peer-stale"]?.online, false, "Online node should be attempted by startup silent sync and fail on closed port")
        XCTAssertEqual(controller.nodeStates["peer-stale"]?.consecutiveFailures, 1, "Online node should have failed once during startup silent sync")
        XCTAssertNil(controller.toast, "Startup silent sync must not display a toast")

        // Verify manual sync cancels a pending startup silent sync.
        let dir2 = try makeTempDir("startup-cancel")
        defer { try? FileManager.default.removeItem(at: dir2) }
        let home2 = dir2.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home2, withIntermediateDirectories: true)

        let controller2 = AISessionController(
            config: makeConfig(nodes: [makeNode(id: "peer-c", name: "PeerC", port: 59994)]),
            dataDirectory: dir2,
            homeDirectory: home2,
            nodeIDOverride: "local-test",
            healthProbe: { _, _ in },
            nowProvider: { now }
        )
        defer { controller2.shutdownSync() }

        controller2.startupSilentSyncDelayNs = 4_000_000_000
        controller2.startIfNeeded()
        XCTAssertTrue(controller2.isStartupSilentSyncPending)

        await controller2.syncAllNodes(quickFlush: true)
        XCTAssertFalse(controller2.isStartupSilentSyncPending, "Manual syncAllNodes must cancel pending startup silent sync")
    }

    @MainActor
    func testWindowVisibilityTogglesHealthPollingAndRespectsWorkerMode() async throws {
        let dir = try makeTempDir("visibility")
        defer { try? FileManager.default.removeItem(at: dir) }
        let home = dir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let probeCalls = Locked(0)
        let node = makeNode(id: "peer-vis", name: "VisPeer")
        let clockBox = Locked(Date(timeIntervalSince1970: 1_700_003_000))

        let controller = AISessionController(
            config: makeConfig(nodes: [node]),
            dataDirectory: dir,
            homeDirectory: home,
            nodeIDOverride: "local-test",
            healthProbe: { _, _ in
                probeCalls.update { $0 += 1 }
            },
            nowProvider: { clockBox.get() }
        )
        defer { controller.shutdownSync() }

        controller.healthPollIntervalNs = 60_000_000
        XCTAssertFalse(controller.isHealthPollingActive)

        controller.setWindowVisible(true)
        XCTAssertTrue(controller.isHealthPollingActive)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(probeCalls.get(), 1)

        // Advance clock past 60s and confirm periodic polling fires while visible.
        clockBox.set(Date(timeIntervalSince1970: 1_700_003_065))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertGreaterThanOrEqual(probeCalls.get(), 2)

        // Closing window cancels health polling immediately.
        controller.setWindowVisible(false)
        XCTAssertFalse(controller.isHealthPollingActive)
        let countAfterClose = probeCalls.get()
        clockBox.set(Date(timeIntervalSince1970: 1_700_003_200))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(probeCalls.get(), countAfterClose)

        // Worker mode never starts health polling or probing even when window is visible.
        let workerDir = try makeTempDir("worker-mode")
        defer { try? FileManager.default.removeItem(at: workerDir) }
        let workerHome = workerDir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: workerHome, withIntermediateDirectories: true)

        let workerProbes = Locked(0)
        let workerController = AISessionController(
            config: makeConfig(nodes: [node], roleMode: .workerNode),
            dataDirectory: workerDir,
            homeDirectory: workerHome,
            nodeIDOverride: "worker-test",
            healthProbe: { _, _ in
                workerProbes.update { $0 += 1 }
            }
        )
        defer { workerController.shutdownSync() }

        workerController.setWindowVisible(true)
        XCTAssertFalse(workerController.isHealthPollingActive)
        await workerController.checkNodesHealthIfStale(minAge: 0, forceBypassBackoff: true)
        XCTAssertEqual(workerProbes.get(), 0)
    }

    @MainActor
    func testPairNodeReturnsPromptlyAndSyncsInBackground() async throws {
        let dir = try makeTempDir("async-pair")
        defer { try? FileManager.default.removeItem(at: dir) }
        let home = dir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let peerIdentity = PrismNodeIdentity.generate(nodeName: "DelayedPeer", platform: "windows")
        let pairCode = "246810"
        let changesStarted = AsyncGate()
        let releaseChanges = AsyncGate()

        let mockSession = CanonicalSession(
            globalID: "\(peerIdentity.nodeID):s-async",
            rawSessionID: "s-async",
            nodeID: peerIdentity.nodeID,
            nodeName: peerIdentity.nodeName,
            platform: "windows",
            tool: "claude",
            title: "Async Paired Session",
            startedAtMs: 3000,
            updatedAtMs: 3000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: 3000, userText: "hello", assistantText: "world")]
        )

        let server = try MockPeerHTTPServer(identity: peerIdentity, pairCode: pairCode) { target in
            Task {
                await changesStarted.open()
            }
            let sem = DispatchSemaphore(value: 0)
            Task {
                await releaseChanges.wait()
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 5.0)
            if target.contains("since=3000") {
                return (200, try! JSONEncoder().encode(MockChangesPayload(ok: true, node_id: peerIdentity.nodeID, node_name: peerIdentity.nodeName, next_cursor_ms: 3000, has_more: false, sessions: [])))
            }
            return (200, try! JSONEncoder().encode(MockChangesPayload(ok: true, node_id: peerIdentity.nodeID, node_name: peerIdentity.nodeName, next_cursor_ms: 3000, has_more: false, sessions: [mockSession])))
        }
        defer { server.stop() }

        let controller = AISessionController(
            config: makeConfig(nodes: []),
            dataDirectory: dir,
            homeDirectory: home,
            nodeIDOverride: "local-master"
        )
        defer { controller.shutdownSync() }

        let start = Date()
        let paired = try await controller.pairNode(uriOrHostPort: "127.0.0.1:\(server.port)", code: pairCode)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 0.5, "pairNode must return immediately without blocking on initial sync")

        await changesStarted.wait()
        XCTAssertEqual(controller.nodeStates[paired.nodeID]?.syncing, true)

        await releaseChanges.open()

        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if controller.nodeStates[paired.nodeID]?.syncing == false,
               controller.sessionStore?.sessionDetail(globalID: mockSession.globalID) != nil {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(controller.nodeStates[paired.nodeID]?.syncing, false)
        XCTAssertNotNil(controller.sessionStore?.sessionDetail(globalID: mockSession.globalID))
    }

    @MainActor
    func testSyncNodePersistsPageCursorOnLaterPageErrorAndSurfacesServerError() async throws {
        let dir = try makeTempDir("cursor-persist")
        defer { try? FileManager.default.removeItem(at: dir) }
        let home = dir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let peerIdentity = PrismNodeIdentity.generate(nodeName: "PagedPeer", platform: "linux")
        let pairCode = "135790"
        let failPage2 = Locked(true)
        let seenTargets = Locked([String]())

        let s1 = CanonicalSession(
            globalID: "\(peerIdentity.nodeID):p1",
            rawSessionID: "p1",
            nodeID: peerIdentity.nodeID,
            nodeName: peerIdentity.nodeName,
            platform: "linux",
            tool: "codex",
            title: "Page One",
            startedAtMs: 2000,
            updatedAtMs: 2000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: 2000, userText: "one", assistantText: "1")]
        )
        let s2 = CanonicalSession(
            globalID: "\(peerIdentity.nodeID):p2",
            rawSessionID: "p2",
            nodeID: peerIdentity.nodeID,
            nodeName: peerIdentity.nodeName,
            platform: "linux",
            tool: "codex",
            title: "Page Two",
            startedAtMs: 4000,
            updatedAtMs: 4000,
            turnCount: 1,
            turns: [CanonicalTurn(turnIndex: 1, timestampMs: 4000, userText: "two", assistantText: "2")]
        )

        let server = try MockPeerHTTPServer(identity: peerIdentity, pairCode: pairCode) { target in
            seenTargets.update { $0.append(target) }
            if target.contains("since=0") {
                return (200, try! JSONEncoder().encode(MockChangesPayload(ok: true, node_id: peerIdentity.nodeID, node_name: peerIdentity.nodeName, next_cursor_ms: 2000, has_more: true, sessions: [s1])))
            }
            if failPage2.get() {
                return (500, Data(#"{"ok":false,"error":"disk full"}"#.utf8))
            }
            if target.contains("since=2000") {
                return (200, try! JSONEncoder().encode(MockChangesPayload(ok: true, node_id: peerIdentity.nodeID, node_name: peerIdentity.nodeName, next_cursor_ms: 4000, has_more: false, sessions: [s2])))
            }
            return (200, try! JSONEncoder().encode(MockChangesPayload(ok: true, node_id: peerIdentity.nodeID, node_name: peerIdentity.nodeName, next_cursor_ms: 4000, has_more: false, sessions: [])))
        }
        defer { server.stop() }

        let controller = AISessionController(
            config: makeConfig(nodes: [], syncMode: .liveQueryOnly),
            dataDirectory: dir,
            homeDirectory: home,
            nodeIDOverride: "local-master"
        )
        defer { controller.shutdownSync() }

        let paired = try await controller.pairNode(uriOrHostPort: "127.0.0.1:\(server.port)", code: pairCode)
        await controller.syncNode(paired, silent: false)

        let errMsg = controller.nodeStates[paired.nodeID]?.lastError ?? ""
        XCTAssertTrue(errMsg.contains("disk full"), "Expected server error surfaced in lastError, got: \(errMsg)")
        let cursor = controller.sessionStore?.loadNodeCursor(nodeID: paired.nodeID)
        XCTAssertEqual(cursor?.lastCursorMs, 2000)
        XCTAssertEqual(cursor?.cachedCount, 1)
        XCTAssertEqual(controller.currentConfig.pairedNodes.first?.lastCursorMs, 2000)
        XCTAssertEqual(controller.currentConfig.pairedNodes.first?.cachedSessionCount, 1)

        failPage2.set(false)
        seenTargets.set([])
        await controller.syncNode(paired, silent: true)

        XCTAssertTrue(seenTargets.get().first?.contains("since=2000") == true, "Retry should resume from cursor 2000, got: \(seenTargets.get())")
        XCTAssertEqual(controller.sessionStore?.loadNodeCursor(nodeID: paired.nodeID)?.lastCursorMs, 4000)
        XCTAssertEqual(controller.sessionStore?.loadNodeCursor(nodeID: paired.nodeID)?.cachedCount, 2)
        XCTAssertNotNil(controller.sessionStore?.sessionDetail(globalID: s2.globalID))
    }

    func testWorkerServerServesLargeChangesPayloadWithoutTruncation() async throws {
        let dir = try makeTempDir("large-worker")
        defer { try? FileManager.default.removeItem(at: dir) }
        let workerDir = dir.appendingPathComponent("worker", isDirectory: true)
        let masterDir = dir.appendingPathComponent("master", isDirectory: true)
        let store = try AISessionStore(databaseURL: workerDir.appendingPathComponent("hub.sqlite"))
        let worker = AISessionWorkerServer(dataDirectory: workerDir, store: store)
        defer { worker.stop() }
        let workerID = try worker.workerIdentity()

        let bigText = String(repeating: "A", count: 300_000)
        var sessions: [CanonicalSession] = []
        for i in 1...10 {
            let ts = Int64(1_000 + i)
            sessions.append(CanonicalSession(
                globalID: "\(workerID.nodeID):big-\(i)",
                rawSessionID: "big-\(i)",
                nodeID: workerID.nodeID,
                nodeName: workerID.nodeName,
                platform: "macos",
                tool: "claude",
                title: "Big Session \(i)",
                startedAtMs: ts,
                updatedAtMs: ts,
                turnCount: 1,
                turns: [CanonicalTurn(turnIndex: 1, timestampMs: ts, userText: "u\(i)", assistantText: bigText)]
            ))
        }
        try store.upsertSessions(sessions)

        try worker.start(port: 0, bindInterface: "")
        let ticket = try worker.generatePairingTicket(port: worker.boundPort)
        let client = AISessionNodeClient(dataDirectory: masterDir)
        let paired = try await client.pairNode(uriOrHostPort: "127.0.0.1:\(worker.boundPort)", code: ticket.code)

        let res = try await client.fetchChanges(from: paired, sinceCursorMs: 0, limit: 20)
        XCTAssertEqual(res.sessions.count, 10)
        XCTAssertEqual(res.sessions.first?.turns.first?.assistantText.count, 300_000)
        XCTAssertEqual(res.sessions.last?.turns.first?.assistantText.count, 300_000)
    }

    @MainActor
    func testWorkerAndControllerTwoPhaseSyncOver1000SessionsAndGzipBatchResume() async throws {
        let dir = try makeTempDir("v2-weaknet")
        defer { try? FileManager.default.removeItem(at: dir) }
        let workerDir = dir.appendingPathComponent("worker", isDirectory: true)
        let masterDir = dir.appendingPathComponent("master", isDirectory: true)
        let masterHome = dir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: masterHome, withIntermediateDirectories: true)

        let workerStore = try AISessionStore(databaseURL: workerDir.appendingPathComponent("hub.sqlite"))
        let worker = AISessionWorkerServer(dataDirectory: workerDir, store: workerStore)
        defer { worker.stop() }
        let workerID = try worker.workerIdentity()

        // 1,050 sessions including 250 with identical timestamp to prove we break past 400 cap & tie blowup.
        var sessions: [CanonicalSession] = []
        sessions.reserveCapacity(1050)
        for i in 0..<1050 {
            let ts: Int64 = i < 250 ? 1_700_000_000_000 : 1_700_000_000_000 + Int64(i)
            sessions.append(CanonicalSession(
                globalID: "\(workerID.nodeID):s-\(String(format: "%04d", i))",
                rawSessionID: "s-\(String(format: "%04d", i))",
                nodeID: workerID.nodeID,
                nodeName: workerID.nodeName,
                platform: "macos",
                tool: "claude",
                title: "Session \(i)",
                startedAtMs: ts - 10,
                updatedAtMs: ts,
                turnCount: 1,
                turns: [CanonicalTurn(turnIndex: 1, timestampMs: ts, userText: "u\(i)", assistantText: "a\(i)")]
            ))
        }
        try workerStore.upsertSessions(sessions)

        // Add one giant multi-turn session to verify gzip + turn-level slicing.
        let giantID = "\(workerID.nodeID):giant"
        let bigChunk = String(repeating: "G", count: 4000)
        let giantTurns = (1...20).map { idx in
            CanonicalTurn(turnIndex: idx, timestampMs: 1_700_000_050_000 + Int64(idx), userText: "q\(idx)", assistantText: bigChunk)
        }
        try workerStore.upsertSessions([
            CanonicalSession(
                globalID: giantID,
                rawSessionID: "giant",
                nodeID: workerID.nodeID,
                nodeName: workerID.nodeName,
                platform: "macos",
                tool: "codex",
                title: "Giant Session",
                startedAtMs: 1_700_000_050_000,
                updatedAtMs: 1_700_000_050_999,
                turnCount: giantTurns.count,
                turns: giantTurns
            )
        ])

        // Verify gzip helper produces valid RFC 1952 header.
        let sample = Data(String(repeating: "hello world ", count: 200).utf8)
        let gz = AISessionWorkerServer.gzipCompress(sample)
        XCTAssertNotNil(gz)
        XCTAssertEqual(gz?.prefix(2), Data([0x1F, 0x8B]))
        XCTAssertLessThan(gz?.count ?? Int.max, sample.count)

        try worker.start(port: 0, bindInterface: "")
        let ticket = try worker.generatePairingTicket(port: worker.boundPort)

        let controller = AISessionController(
            config: makeConfig(nodes: [], syncMode: .liveQueryOnly),
            dataDirectory: masterDir,
            homeDirectory: masterHome,
            nodeIDOverride: "local-master-v2"
        )
        defer { controller.shutdownSync() }

        let paired = try await controller.pairNode(uriOrHostPort: "127.0.0.1:\(worker.boundPort)", code: ticket.code)
        await controller.syncNode(paired, silent: true)

        XCTAssertEqual(controller.sessionStore?.totalSessionCount(nodeID: workerID.nodeID), 1051)
        XCTAssertEqual(controller.sessionStore?.countPendingTurnHydrations(nodeID: workerID.nodeID), 0)
        XCTAssertEqual(controller.sessionStore?.sessionDetail(globalID: giantID)?.turns.count, 20)

        // Direct slice test on /v1/sessions/batch with min 16KB budget.
        let client = AISessionNodeClient(dataDirectory: masterDir)
        let slice1 = try await client.fetchBatchTurns(
            from: paired,
            request: AISessionBatchTurnsRequest(items: [AISessionBatchTurnItem(id: giantID, afterTurn: nil)], maxBytes: AISessionSyncLimits.minBatchMaxBytes)
        )
        let cursor1 = slice1.partialAfterTurn?[giantID]
        XCTAssertNotNil(cursor1, "Expected partialAfterTurn for giant session under 16KB budget")
        let slice2 = try await client.fetchBatchTurns(
            from: paired,
            request: AISessionBatchTurnsRequest(items: [AISessionBatchTurnItem(id: giantID, afterTurn: cursor1)], maxBytes: AISessionSyncLimits.minBatchMaxBytes)
        )
        let firstTurnOfSlice2 = slice2.sessions?.first?.turns.first?.turnIndex ?? 0
        XCTAssertGreaterThan(firstTurnOfSlice2, cursor1 ?? 0)
    }
}

private struct MockChangesPayload: Encodable {
    let ok: Bool
    let node_id: String
    let node_name: String
    let next_cursor_ms: Int64
    let has_more: Bool
    let sessions: [CanonicalSession]
}

private final class MockPeerHTTPServer: @unchecked Sendable {
    let identity: PrismNodeIdentity
    let pairCode: String
    let changesHandler: @Sendable (String) -> (Int, Data)
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.mock.peer.http")
    private(set) var port: Int = 0

    init(identity: PrismNodeIdentity, pairCode: String, changesHandler: @escaping @Sendable (String) -> (Int, Data)) throws {
        self.identity = identity
        self.pairCode = pairCode
        self.changesHandler = changesHandler
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        self.listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        self.listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.port = Int(self?.listener.port?.rawValue ?? 0)
                ready.signal()
            }
        }
        self.listener.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        self.listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3.0)
    }

    func stop() {
        listener.cancel()
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, acc: Data())
    }

    private func receive(_ conn: NWConnection, acc: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, err in
            guard let self else { conn.cancel(); return }
            var buf = acc
            if let data { buf.append(data) }
            if let headerEnd = buf.range(of: Data("\r\n\r\n".utf8)) {
                let headerText = String(data: buf[..<headerEnd.lowerBound], encoding: .utf8) ?? ""
                let lines = headerText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                guard let reqLine = lines.first else { conn.cancel(); return }
                let parts = reqLine.split(separator: " ")
                guard parts.count >= 2 else { conn.cancel(); return }
                let method = String(parts[0])
                let target = String(parts[1])
                var contentLen = 0
                for line in lines.dropFirst() {
                    let s = String(line).lowercased()
                    if s.hasPrefix("content-length:") {
                        contentLen = Int(s.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
                    }
                }
                let bodyStart = headerEnd.upperBound
                if buf.count - bodyStart >= contentLen {
                    let body = Data(buf[bodyStart..<(bodyStart + contentLen)])
                    self.route(conn, method: method, target: target, body: body)
                    return
                }
            }
            if isComplete || err != nil { conn.cancel(); return }
            self.receive(conn, acc: buf)
        }
    }

    private func route(_ conn: NWConnection, method: String, target: String, body: Data) {
        if method == "GET" && target == "/v1/health" {
            let obj: [String: Any] = [
                "ok": true,
                "proto": 1,
                "node_id": identity.nodeID,
                "node_name": identity.nodeName,
                "platform": identity.platform,
                "pub_key": identity.publicKeyBase64,
                "fp": identity.fingerprint,
                "pairing_open": true,
            ]
            send(conn, status: 200, data: try! JSONSerialization.data(withJSONObject: obj))
            return
        }
        if method == "POST" && target == "/v1/pair/exchange" {
            let req = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            let masterID = req["master_id"] as? String ?? ""
            let tsMs = (req["timestamp_ms"] as? Int64) ?? Int64(req["timestamp_ms"] as? Int ?? 0)
            let code = req["code"] as? String ?? pairCode
            let priv = try! identity.signingKey()
            let sig = try! PrismSessionCrypto.sign(
                privateKey: priv,
                message: PrismSessionCrypto.pairedAckMessage(masterID: masterID, code: code, timestampMs: tsMs)
            )
            let obj: [String: Any] = [
                "ok": true,
                "node_id": identity.nodeID,
                "node_name": identity.nodeName,
                "platform": identity.platform,
                "node_pub_key": identity.publicKeyBase64,
                "fp": identity.fingerprint,
                "node_sig": sig,
            ]
            send(conn, status: 200, data: try! JSONSerialization.data(withJSONObject: obj))
            return
        }
        if method == "GET" && target.hasPrefix("/v1/sessions/changes") {
            let (status, payload) = changesHandler(target)
            send(conn, status: status, data: payload)
            return
        }
        send(conn, status: 404, data: Data(#"{"ok":false,"error":"not_found"}"#.utf8))
    }

    private func send(_ conn: NWConnection, status: Int, data: Data) {
        let header = "HTTP/1.1 \(status) Status\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        var full = Data(header.utf8)
        full.append(data)
        conn.send(content: full, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}
