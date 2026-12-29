// SPDX-License-Identifier: MIT

import XCTest
@testable import PrismKit

final class AISessionSettingsRedesignTests: XCTestCase {
    private func makeSampleSession(turnCount: Int = 4) -> CanonicalSession {
        let turns = (1...turnCount).map { idx in
            CanonicalTurn(
                turnIndex: idx,
                timestampMs: Int64(1_700_000_000_000 + idx * 1000),
                userText: "User prompt \(idx)",
                assistantText: "Assistant reply \(idx)",
                toolSummary: idx == 1 ? ["read_file(AISessionModels.swift)", "run_tests()"] : []
            )
        }
        return CanonicalSession(
            globalID: "mac-local:codex:sess-42",
            rawSessionID: "sess-42",
            nodeID: "mac-local",
            nodeName: "MacBook-Pro",
            platform: "macos",
            tool: "codex",
            viaOrchestrator: nil,
            projectPath: "/Users/dev/PrismKit",
            projectName: "PrismKit",
            gitBranch: "main",
            title: "Redesign AI Sessions Settings",
            models: ["gpt-5"],
            touchedFiles: ["Sources/PrismKit/AISessions/AISessionModels.swift"],
            startedAtMs: 1_700_000_000_000,
            updatedAtMs: 1_700_000_010_000,
            turnCount: turns.count,
            turns: turns
        )
    }

    func testAISessionConfigNewFieldsRoundTripLegacyDefaultsAndClamping() throws {
        // 1) Legacy JSON without the 6 new fields uses backward-compatible defaults.
        let legacyJSON = Data(#"{"enabled":true,"gatewayPort":11436}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(AISessionConfig.self, from: legacyJSON)
        XCTAssertTrue(decodedLegacy.showInMenuBar)
        XCTAssertTrue(decodedLegacy.defaultRenderMarkdown)
        XCTAssertFalse(decodedLegacy.defaultExpandToolSummary)
        XCTAssertEqual(decodedLegacy.handoffDefaultTurns, 5)
        XCTAssertTrue(decodedLegacy.exportIncludeMetadataHeader)
        XCTAssertTrue(decodedLegacy.exportIncludeToolSummary)

        // 2) Full round-trip with non-default values.
        var cfg = AISessionConfig()
        cfg.showInMenuBar = false
        cfg.defaultRenderMarkdown = false
        cfg.defaultExpandToolSummary = true
        cfg.handoffDefaultTurns = 10
        cfg.exportIncludeMetadataHeader = false
        cfg.exportIncludeToolSummary = false

        let encoded = try JSONEncoder().encode(cfg)
        let roundTripped = try JSONDecoder().decode(AISessionConfig.self, from: encoded)
        XCTAssertEqual(roundTripped.showInMenuBar, false)
        XCTAssertEqual(roundTripped.defaultRenderMarkdown, false)
        XCTAssertEqual(roundTripped.defaultExpandToolSummary, true)
        XCTAssertEqual(roundTripped.handoffDefaultTurns, 10)
        XCTAssertEqual(roundTripped.exportIncludeMetadataHeader, false)
        XCTAssertEqual(roundTripped.exportIncludeToolSummary, false)

        // 3) Zero handoffDefaultTurns ("all turns") preserved across encode/decode and clamping.
        cfg.handoffDefaultTurns = 0
        XCTAssertEqual(cfg.clampedPorts().handoffDefaultTurns, 0)
        let decodedZero = try JSONDecoder().decode(AISessionConfig.self, from: JSONEncoder().encode(cfg))
        XCTAssertEqual(decodedZero.handoffDefaultTurns, 0)

        // 4) Negative handoffDefaultTurns clamped to 0 in both clampedPorts() and init(from:).
        var negativeCfg = AISessionConfig()
        negativeCfg.handoffDefaultTurns = -7
        XCTAssertEqual(negativeCfg.clampedPorts().handoffDefaultTurns, 0)

        let negativeJSON = Data(#"{"handoffDefaultTurns":-12}"#.utf8)
        let decodedNegative = try JSONDecoder().decode(AISessionConfig.self, from: negativeJSON)
        XCTAssertEqual(decodedNegative.handoffDefaultTurns, 0)
    }

    func testFormatMarkdownCombinations() {
        let session = makeSampleSession(turnCount: 2)

        // (true, true) — matches default arguments
        let bothOn = AISessionStore.formatMarkdown(
            session: session,
            includeMetadataHeader: true,
            includeToolSummary: true
        )
        XCTAssertEqual(bothOn, AISessionStore.formatMarkdown(session: session))
        XCTAssertTrue(bothOn.contains("# Redesign AI Sessions Settings"))
        XCTAssertTrue(bothOn.contains("- **Global ID**: `mac-local:codex:sess-42`"))
        XCTAssertTrue(bothOn.contains("- **Project**: `/Users/dev/PrismKit`"))
        XCTAssertTrue(bothOn.contains("- **Touched Files**:"))
        XCTAssertTrue(bothOn.contains("### Tools"))
        XCTAssertTrue(bothOn.contains("`read_file(AISessionModels.swift)`"))
        XCTAssertTrue(bothOn.contains("User prompt 1"))
        XCTAssertTrue(bothOn.contains("Assistant reply 2"))

        // (false, true) — omit metadata header, keep tool summary
        let noHeaderKeepTools = AISessionStore.formatMarkdown(
            session: session,
            includeMetadataHeader: false,
            includeToolSummary: true
        )
        XCTAssertTrue(noHeaderKeepTools.contains("# Redesign AI Sessions Settings"))
        XCTAssertFalse(noHeaderKeepTools.contains("- **Global ID**:"))
        XCTAssertFalse(noHeaderKeepTools.contains("- **Node**:"))
        XCTAssertFalse(noHeaderKeepTools.contains("- **Tool**:"))
        XCTAssertFalse(noHeaderKeepTools.contains("- **Project**:"))
        XCTAssertFalse(noHeaderKeepTools.contains("- **Branch**:"))
        XCTAssertFalse(noHeaderKeepTools.contains("- **Models**:"))
        XCTAssertFalse(noHeaderKeepTools.contains("- **Touched Files**:"))
        XCTAssertTrue(noHeaderKeepTools.contains("### Tools"))
        XCTAssertTrue(noHeaderKeepTools.contains("`read_file(AISessionModels.swift)`"))

        // (true, false) — keep metadata header, omit tool summary
        let keepHeaderNoTools = AISessionStore.formatMarkdown(
            session: session,
            includeMetadataHeader: true,
            includeToolSummary: false
        )
        XCTAssertTrue(keepHeaderNoTools.contains("- **Global ID**: `mac-local:codex:sess-42`"))
        XCTAssertTrue(keepHeaderNoTools.contains("- **Touched Files**:"))
        XCTAssertFalse(keepHeaderNoTools.contains("### Tools"))
        XCTAssertFalse(keepHeaderNoTools.contains("read_file(AISessionModels.swift)"))
        XCTAssertTrue(keepHeaderNoTools.contains("User prompt 1"))
        XCTAssertTrue(keepHeaderNoTools.contains("Assistant reply 1"))

        // (false, false) — omit both metadata header and tool summary
        let bothOff = AISessionStore.formatMarkdown(
            session: session,
            includeMetadataHeader: false,
            includeToolSummary: false
        )
        XCTAssertTrue(bothOff.contains("# Redesign AI Sessions Settings"))
        XCTAssertFalse(bothOff.contains("- **Global ID**:"))
        XCTAssertFalse(bothOff.contains("- **Touched Files**:"))
        XCTAssertFalse(bothOff.contains("### Tools"))
        XCTAssertFalse(bothOff.contains("read_file(AISessionModels.swift)"))
        XCTAssertTrue(bothOff.contains("## Turn 1"))
        XCTAssertTrue(bothOff.contains("## Turn 2"))
    }

    func testFormatHandoffMarkdownLastTurnsZeroReturnsAllTurns() {
        let session = makeSampleSession(turnCount: 4)

        let allTurns = AISessionStore.formatHandoffMarkdown(session: session, lastTurns: 0)
        XCTAssertTrue(allTurns.contains("(showing all 4)"))
        XCTAssertTrue(allTurns.contains("### Turn 1"))
        XCTAssertTrue(allTurns.contains("### Turn 2"))
        XCTAssertTrue(allTurns.contains("### Turn 3"))
        XCTAssertTrue(allTurns.contains("### Turn 4"))

        let lastTwo = AISessionStore.formatHandoffMarkdown(session: session, lastTurns: 2)
        XCTAssertTrue(lastTwo.contains("(showing last 2)"))
        XCTAssertFalse(lastTwo.contains("### Turn 1"))
        XCTAssertFalse(lastTwo.contains("### Turn 2"))
        XCTAssertTrue(lastTwo.contains("### Turn 3"))
        XCTAssertTrue(lastTwo.contains("### Turn 4"))
    }

    @MainActor
    func testControllerExportRespectsReadingAndExportConfig() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = AISessionConfig()
        cfg.enabled = true
        cfg.gatewayAutoStart = false
        cfg.handoffDefaultTurns = 0
        cfg.exportIncludeMetadataHeader = false
        cfg.exportIncludeToolSummary = false

        let controller = AISessionController(config: cfg, dataDirectory: tmp, homeDirectory: tmp, nodeIDOverride: "test-local")
        defer { controller.shutdownSync() }

        let session = makeSampleSession(turnCount: 4)
        let exported = controller.exportMarkdown(for: session)
        XCTAssertFalse(exported.contains("- **Global ID**:"))
        XCTAssertFalse(exported.contains("### Tools"))
        XCTAssertTrue(exported.contains("## Turn 1"))

        let handoff = controller.exportHandoffMarkdown(for: session)
        XCTAssertTrue(handoff.contains("(showing all 4)"))
        XCTAssertTrue(handoff.contains("### Turn 1"))
        XCTAssertTrue(handoff.contains("### Turn 4"))
    }
}
