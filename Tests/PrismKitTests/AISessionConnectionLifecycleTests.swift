// SPDX-License-Identifier: MIT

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
