// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import PrismKit

@Suite("应用升级与 Brew 迁移")
struct AppUpdateTests {
    @Test func parseBrewOutdatedV2JSONHandlesCasksAndFormulae() throws {
        let json = """
        {
          "formulae": [
            {
              "name": "gh",
              "installed_versions": ["2.104.0"],
              "current_version": "2.108.0",
              "pinned": false,
              "pinned_version": null
            },
            {
              "name": "node",
              "installed_versions": ["20.0.0"],
              "current_version": "22.1.0",
              "pinned": true,
              "pinned_version": "20.0.0"
            }
          ],
          "casks": [
            {
              "name": "iterm2",
              "installed_versions": ["3.7.9"],
              "current_version": "3.7.10",
              "pinned": false,
              "pinned_version": null
            }
          ]
        }
        """

        let parsed = try AppUpdateCLIBridge.parseBrewOutdatedJSON(json)
        #expect(parsed.count == 3)
        #expect(parsed[0].kind == .cask)
        #expect(parsed[0].name == "iterm2")
        #expect(parsed[0].installedVersionSummary == "3.7.9")
        #expect(parsed[0].currentVersion == "3.7.10")

        let pinnedNode = try #require(parsed.first { $0.name == "node" })
        #expect(pinnedNode.kind == .formula)
        #expect(pinnedNode.pinned == true)
        #expect(pinnedNode.pinnedVersion == "20.0.0")
    }

    @Test func parseBrewInstalledJSONExtractsArtifactsAndAppNames() throws {
        let json = """
        {
          "formulae": [
            {
              "name": "mise",
              "tap": "homebrew/core",
              "desc": "Polyglot runtime manager",
              "homepage": "https://mise.jdx.dev",
              "versions": { "stable": "2026.12.12" },
              "installed": [{ "version": "2026.11.9" }],
              "pinned": false,
              "outdated": true
            }
          ],
          "casks": [
            {
              "token": "wechat",
              "tap": "homebrew/cask",
              "name": ["WeChat for Mac", "微信 Mac 版"],
              "desc": "Free messaging application",
              "homepage": "https://mac.weixin.qq.com/",
              "version": "4.2.1.100",
              "installed": "4.2.1.100",
              "auto_updates": true,
              "outdated": false,
              "artifacts": [
                { "uninstall": [{ "quit": "com.tencent.xinWeChat" }] },
                { "app": ["WeChat.app"] }
              ]
            }
          ]
        }
        """

        let packages = try AppUpdateCLIBridge.parseBrewInstalledJSON(json)
        #expect(packages.count == 2)

        let wechat = try #require(packages.first { $0.name == "wechat" })
        #expect(wechat.kind == .cask)
        #expect(wechat.displayName == "WeChat for Mac")
        #expect(wechat.autoUpdates == true)
        #expect(wechat.appBundleNames == ["WeChat.app"])
        #expect(wechat.uninstallBundleIDs == ["com.tencent.xinWeChat"])

        let mise = try #require(packages.first { $0.name == "mise" })
        #expect(mise.kind == .formula)
        #expect(mise.installedVersion == "2026.11.9")
        #expect(mise.latestVersion == "2026.12.12")
        #expect(mise.outdated == true)
    }

    @Test func parseMiseToolsMergesListAndOutdated() throws {
        let listJSON = """
        {
          "go": [
            {
              "version": "1.27.4",
              "requested_version": "latest",
              "install_path": "/Users/test/.local/share/mise/installs/go/1.27.4",
              "source": { "type": "mise.toml", "path": "/Users/test/.config/mise/config.toml" },
              "installed": true,
              "active": true
            }
          ],
          "node": [
            {
              "version": "24.22.3",
              "install_path": "/Users/test/.local/share/mise/installs/node/24.22.3",
              "broken": true,
              "installed": false,
              "active": false
            },
            {
              "version": "26.13.1",
              "requested_version": "lts",
              "install_path": "/Users/test/.local/share/mise/installs/node/26.13.1",
              "source": { "type": "mise.toml", "path": "/Users/test/.config/mise/config.toml" },
              "installed": true,
              "active": true
            }
          ]
        }
        """

        let outdatedJSON = """
        {
          "go": {
            "name": "go",
            "requested": "latest",
            "current": "1.27.4",
            "bump": "1.28.0",
            "latest": "1.27.5",
            "source": { "type": "mise.toml", "path": "/Users/test/.config/mise/config.toml" }
          },
          "node": {
            "name": "node",
            "requested": "lts",
            "current": "26.13.1",
            "bump": null,
            "latest": "26.15.1",
            "source": { "type": "mise.toml", "path": "/Users/test/.config/mise/config.toml" }
          }
        }
        """

        let items = try AppUpdateCLIBridge.parseMiseTools(listJSON: listJSON, outdatedJSON: outdatedJSON)
        #expect(items.count == 3)

        let go = try #require(items.first { $0.name == "go" })
        #expect(go.isOutdated == true)
        #expect(go.latestVersion == "1.27.5")
        #expect(go.bumpVersion == "1.28.0")

        let activeNode = try #require(items.first { $0.name == "node" && $0.active })
        #expect(activeNode.isOutdated == true)
        #expect(activeNode.latestVersion == "26.15.1")

        let brokenNode = try #require(items.first { $0.name == "node" && !$0.active })
        #expect(brokenNode.isOutdated == false)
        #expect(brokenNode.broken == true)
    }

    @Test func parseHomebrewPayloadNDJSONAndMatchConfidencePriority() throws {
        let payload = """
        {"protected":"abc","signature":"xyz"}
        {"metadata":{"homebrew_version":"7.0.21"},"casks":{"obsidian":{"names":["Obsidian"],"desc":"Markdown knowledge base","homepage":"https://obsidian.md/","version":"1.15.1","auto_updates":true,"tap_string":"homebrew/cask","raw_artifacts":[[":app",["Obsidian.app"]],[":zap",{":trash":["~/Library/Preferences/md.obsidian.plist"]}]]},"firefox":{"names":["Firefox"],"desc":"Web browser","version":"130.0","tap_string":"homebrew/cask","raw_artifacts":[[":app",["Firefox.app"]],[":uninstall",{":quit":"org.mozilla.firefox"}]]},"firefox@nightly":{"names":["Firefox Nightly"],"desc":"Web browser nightly","version":"132.0a1","tap_string":"homebrew/cask","raw_artifacts":[[":app",["Firefox Nightly.app"]]]},"firefox@developer-edition":{"names":["Firefox Developer Edition"],"desc":"Developer browser","version":"131.0b1","tap_string":"homebrew/cask","raw_artifacts":[[":app",["Firefox.app"]]]}}}
        """

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("packages.test.\(UUID().uuidString).jws.json.payload")
        try payload.write(to: tempURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let entries = try BrewCaskCatalogLoader.parseHomebrewPayloadFile(at: tempURL)
        #expect(entries.count == 4)

        let index = BrewCaskIndex(entries: entries)

        // Exact bundle ID from zap plist
        let obsMatch = try #require(index.match(appName: "Obsidian", bundleFilename: "Obsidian.app", bundleID: "md.obsidian"))
        #expect(obsMatch.entry.token == "obsidian")
        #expect(obsMatch.confidence == .exactBundleID)

        // Exact .app filename collision prefers stable non-variant token over @developer-edition
        let ffMatch = try #require(index.match(appName: "Firefox", bundleFilename: "Firefox.app", bundleID: "com.unknown.ff"))
        #expect(ffMatch.entry.token == "firefox")
        #expect(ffMatch.confidence == .exactAppName)

        // Nightly app prefers @nightly variant
        let ffNightly = try #require(index.match(appName: "Firefox Nightly", bundleFilename: "Firefox Nightly.app", bundleID: "unknown"))
        #expect(ffNightly.entry.token == "firefox@nightly")

        // Search returns relevant entries
        let searched = index.search(query: "obsidian")
        #expect(searched.first?.token == "obsidian")
    }

    @Test func localAppDiscoveryClassifiesBrewMASConvertibleAndUnmatched() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitAppDiscovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try makeFakeApp(at: root, appFilename: "Obsidian.app", name: "Obsidian", bundleID: "md.obsidian", version: "1.14.0")
        try makeFakeApp(at: root, appFilename: "WeChat.app", name: "WeChat", bundleID: "com.tencent.xinWeChat", version: "4.2.1")
        try makeFakeApp(at: root, appFilename: "StoreTool.app", name: "StoreTool", bundleID: "com.example.store", version: "2.0", hasMASReceipt: true)
        try makeFakeApp(at: root, appFilename: "CustomApp.app", name: "CustomApp", bundleID: "com.example.custom", version: "0.9")

        let installedBrewCasks = [
            BrewInstalledPackage(
                name: "wechat",
                displayName: "WeChat",
                kind: .cask,
                installedVersion: "4.2.1",
                latestVersion: "4.2.1",
                outdated: false,
                autoUpdates: true,
                appBundleNames: ["WeChat.app"],
                uninstallBundleIDs: ["com.tencent.xinWeChat"]
            ),
        ]

        let catalog = [
            BrewCaskCatalogEntry(
                token: "obsidian",
                names: ["Obsidian"],
                desc: "Notes",
                homepage: "https://obsidian.md/",
                version: "1.15.1",
                autoUpdates: true,
                tap: "homebrew/cask",
                appBundleNames: ["Obsidian.app"],
                bundleIDs: ["md.obsidian"]
            ),
        ]

        let discovered = await LocalAppDiscovery.discover(
            installedBrewCasks: installedBrewCasks,
            catalogIndex: BrewCaskIndex(entries: catalog),
            appDirectories: [root],
            measureSize: false
        )

        #expect(discovered.count == 4)

        let obsidian = try #require(discovered.first { $0.bundleFilename == "Obsidian.app" })
        if case .convertible(let match) = obsidian.origin {
            #expect(match.entry.token == "obsidian")
            #expect(match.confidence == .exactBundleID)
        } else {
            Issue.record("Expected Obsidian to be convertible")
        }

        let wechat = try #require(discovered.first { $0.bundleFilename == "WeChat.app" })
        if case .brewCask(let token, let autoUpdates, _) = wechat.origin {
            #expect(token == "wechat")
            #expect(autoUpdates == true)
        } else {
            Issue.record("Expected WeChat to be brewCask")
        }

        let storeTool = try #require(discovered.first { $0.bundleFilename == "StoreTool.app" })
        #expect(storeTool.origin == .appStore)

        let custom = try #require(discovered.first { $0.bundleFilename == "CustomApp.app" })
        #expect(custom.origin == .unmatched)
    }

    @Test func appConfigDecodesLegacyJSONWithoutAppUpdateField() throws {
        let legacyData = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: legacyData)
        #expect(decoded.appUpdate.enabled == true)
        #expect(decoded.appUpdate.includeGreedyCasks == true)
        #expect(decoded.appUpdate.miseIncludeBump == false)
    }

    @Test func appUpdateIsMergedIntoCleanerAppsGroup() {
        #expect(CleanerModuleGroup.apps.modules.contains(.appUpdate))
        #expect(CleanerModule.appUpdate.title == L("应用升级"))
    }

    @Test func extractArtifactsSupportsTargetAndRenameSyntax() {
        let artifacts: [[String: Any]] = [
            ["app": ["Mac Sai.app"], "target": "/Applications/Mac Sai.app"],
            ["app": [["Original.app", ["target": "/Applications/Renamed.app"]]]],
            ["uninstall": [["quit": "com.macclean.app"]]],
        ]
        let parsed = AppUpdateCLIBridge.extractArtifactsFromBrewInfo(artifacts)
        #expect(parsed.appNames.contains("Mac Sai.app"))
        #expect(parsed.appNames.contains("Renamed.app"))
        #expect(parsed.explicitTargets.contains("/Applications/Mac Sai.app"))
        #expect(parsed.explicitTargets.contains("/Applications/Renamed.app"))
        #expect(parsed.bundleIDs == ["com.macclean.app"])
    }

    @Test @MainActor func isAppMissingAndUnifiedUpdatesSkipOrphanedCasks() {
        let missingCask = BrewInstalledPackage(
            name: "mac-sai",
            displayName: "Mac Sai",
            kind: .cask,
            installedVersion: "1.32.0",
            latestVersion: "1.33.1",
            outdated: true,
            appBundleNames: ["Mac Sai.app"],
            appPaths: []
        )
        let presentCask = BrewInstalledPackage(
            name: "iterm2",
            displayName: "iTerm2",
            kind: .cask,
            installedVersion: "3.7.9",
            latestVersion: "3.7.10",
            outdated: true,
            appBundleNames: ["iTerm.app"],
            appPaths: ["/Applications/iTerm.app"]
        )
        let pkgOnlyCask = BrewInstalledPackage(
            name: "some-driver",
            displayName: "Some Driver",
            kind: .cask,
            installedVersion: "1.0",
            latestVersion: "1.1",
            outdated: true,
            appBundleNames: [],
            appPaths: []
        )
        let wiresharkFormula = BrewInstalledPackage(
            name: "wireshark",
            displayName: "wireshark",
            kind: .formula,
            installedVersion: "5.0.0",
            latestVersion: "5.0.1",
            outdated: true
        )

        #expect(missingCask.isAppMissing == true)
        #expect(presentCask.isAppMissing == false)
        #expect(pkgOnlyCask.isAppMissing == false)
        #expect(wiresharkFormula.isAppMissing == false)

        let outdated = [
            BrewOutdatedItem(name: "mac-sai", kind: .cask, installedVersions: ["1.32.0"], currentVersion: "1.33.1"),
            BrewOutdatedItem(name: "iterm2", kind: .cask, installedVersions: ["3.7.9"], currentVersion: "3.7.10"),
            BrewOutdatedItem(name: "some-driver", kind: .cask, installedVersions: ["1.0"], currentVersion: "1.1"),
            BrewOutdatedItem(name: "wireshark", kind: .formula, installedVersions: ["5.0.0"], currentVersion: "5.0.1"),
        ]
        let unified = AppUpdateController.buildUnifiedUpdates(
            brewOutdated: outdated,
            brewInstalled: [missingCask, presentCask, pkgOnlyCask, wiresharkFormula],
            miseTools: [],
            catalogIndex: BrewCaskIndex(entries: []),
            includeBump: false
        )
        #expect(!unified.contains { $0.identifier == "mac-sai" })
        #expect(unified.contains { $0.identifier == "iterm2" })
        #expect(unified.contains { $0.identifier == "some-driver" })
        #expect(unified.contains { $0.identifier == "wireshark" })
    }

    @Test func defaultEnvironmentIncludesHomebrewAndMisePaths() {
        let env = AppUpdateCLIBridge.defaultEnvironment(noAutoUpdate: true)
        let path = env["PATH"] ?? ""
        #expect(path.contains("/opt/homebrew/bin"))
        #expect(path.contains("/.local/bin"))
        #expect(env["HOMEBREW_NO_AUTO_UPDATE"] == "1")
        #expect(env["NONINTERACTIVE"] == "1")
    }

    @Test func brewUninstallHelpersResolvePrefixPathsUsesAndArguments() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitBrewHelpers-\(UUID().uuidString)", isDirectory: true)
        let cellarWireshark = root.appendingPathComponent("Cellar/wireshark/5.0.0", isDirectory: true)
        let caskroomITerm = root.appendingPathComponent("Caskroom/iterm2/3.7.9", isDirectory: true)
        let appPath = root.appendingPathComponent("Applications/iTerm.app", isDirectory: true)
        try FileManager.default.createDirectory(at: cellarWireshark, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: caskroomITerm, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appPath, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(AppUpdateCLIBridge.resolveBrewPrefix(brewPath: "/opt/homebrew/bin/brew") == "/opt/homebrew")
        #expect(AppUpdateCLIBridge.resolveBrewPrefix(brewPath: "/usr/local/bin/brew") == "/usr/local")
        #expect(AppUpdateCLIBridge.resolveBrewPrefix(brewPath: "\(root.path)/bin/brew") == CleanerByteCalculator.standardizedPath(root.path))
        #expect(AppUpdateCLIBridge.resolveBrewPrefix(brewPath: "/tmp/custom-brew") == "/opt/homebrew")

        let formula = BrewInstalledPackage(
            name: "wireshark",
            displayName: "wireshark",
            kind: .formula,
            installedVersion: "5.0.0",
            latestVersion: "5.0.1",
            outdated: true
        )
        let cask = BrewInstalledPackage(
            name: "iterm2",
            displayName: "iTerm2",
            kind: .cask,
            installedVersion: "3.7.9",
            latestVersion: "3.7.10",
            outdated: true,
            appBundleNames: ["iTerm.app"],
            appPaths: [appPath.path],
            uninstallBundleIDs: ["com.googlecode.iterm2"]
        )
        let missingCask = BrewInstalledPackage(
            name: "mac-sai",
            displayName: "Mac Sai",
            kind: .cask,
            installedVersion: "1.32.0",
            latestVersion: "1.33.1",
            outdated: true,
            appBundleNames: ["Mac Sai.app"],
            appPaths: []
        )

        #expect(formula.brewUninstallArguments == ["uninstall", "--formula", "wireshark"])
        #expect(cask.brewUninstallArguments == ["uninstall", "--cask", "iterm2"])
        #expect(missingCask.brewUninstallArguments == ["uninstall", "--cask", "--force", "mac-sai"])

        let formulaPaths = AppUpdateCLIBridge.resolveBrewInstallPaths(for: formula, brewPrefix: root.path)
        #expect(formulaPaths == [CleanerByteCalculator.standardizedPath(root.appendingPathComponent("Cellar/wireshark").path)])

        let caskPaths = AppUpdateCLIBridge.resolveBrewInstallPaths(for: cask, brewPrefix: root.path)
        #expect(caskPaths.count == 2)
        #expect(caskPaths.contains(CleanerByteCalculator.standardizedPath(root.appendingPathComponent("Caskroom/iterm2").path)))
        #expect(caskPaths.contains(CleanerByteCalculator.standardizedPath(appPath.path)))

        let parsedUses = AppUpdateCLIBridge.parseBrewUsesOutput("""
        Warning: Skipping outdated tap
        Error: ignored line
        tshark
        wireshark-cli
        tshark

        """)
        #expect(parsedUses == ["tshark", "wireshark-cli"])
    }

    @Test @MainActor func appUpdateBuildsBrewUninstallTargetAndRemovesPackageLocally() {
        let controller = AppUpdateController(forTesting: true)
        let itermPkg = BrewInstalledPackage(
            name: "iterm2",
            displayName: "iTerm2",
            kind: .cask,
            installedVersion: "3.7.9",
            latestVersion: "3.7.10",
            outdated: true,
            appBundleNames: ["iTerm.app"],
            appPaths: ["/Applications/iTerm.app"],
            uninstallBundleIDs: ["com.googlecode.iterm2"]
        )
        let wiresharkPkg = BrewInstalledPackage(
            name: "wireshark",
            displayName: "wireshark",
            kind: .formula,
            installedVersion: "5.0.0",
            latestVersion: "5.0.1",
            outdated: true
        )
        controller.brewInstalled = [itermPkg, wiresharkPkg]
        controller.brewOutdated = [
            BrewOutdatedItem(name: "iterm2", kind: .cask, installedVersions: ["3.7.9"], currentVersion: "3.7.10"),
            BrewOutdatedItem(name: "wireshark", kind: .formula, installedVersions: ["5.0.0"], currentVersion: "5.0.1"),
        ]
        controller.selectedUpdateIDs = ["cask:iterm2", "formula:wireshark"]

        let caskItem = UnifiedUpdateItem(
            id: "cask:iterm2",
            source: .brewCask(name: "iterm2"),
            title: "iTerm2",
            identifier: "iterm2",
            currentVersion: "3.7.9",
            latestVersion: "3.7.10",
            detail: nil,
            badgeText: "Cask",
            tint: .blue,
            pinned: false,
            autoUpdates: false,
            appPath: "/Applications/iTerm.app",
            homepage: nil
        )
        let miseItem = UnifiedUpdateItem(
            id: "mise:node",
            source: .mise(name: "node", useBump: false),
            title: "node",
            identifier: "mise",
            currentVersion: "20.0.0",
            latestVersion: "22.0.0",
            detail: nil,
            badgeText: "mise",
            tint: .purple,
            pinned: false,
            autoUpdates: false,
            appPath: nil,
            homepage: nil
        )

        let caskTarget = controller.brewUninstallTarget(for: caskItem)
        #expect(caskTarget?.prefersInstalledAppUninstaller == true)
        #expect(caskTarget?.bundleIDs == ["com.googlecode.iterm2"])
        #expect(caskTarget?.appBundleNames == ["iTerm.app"])
        #expect(controller.brewUninstallTarget(for: miseItem) == nil)

        controller.removeInstalledBrewPackageLocally(id: "formula:wireshark")
        #expect(!controller.brewInstalled.contains { $0.id == "formula:wireshark" })
        #expect(!controller.brewOutdated.contains { $0.id == "formula:wireshark" })
        #expect(!controller.selectedUpdateIDs.contains("formula:wireshark"))
        #expect(controller.brewInstalled.contains { $0.id == "cask:iterm2" })
    }

    @Test func versionComparatorAndDowngradeDetection() {
        #expect(AppVersionComparator.normalizedCoreVersion(" v4.2.1,100 ") == "4.2.1")
        #expect(AppVersionComparator.compare("1.9.5", "1.10.0") == .orderedAscending)
        #expect(AppVersionComparator.compare("2.0.0", "1.9.9") == .orderedDescending)
        #expect(AppVersionComparator.compare("1.2", "1.2.0") == .orderedSame)
        #expect(AppVersionComparator.isDowngrade(localVersion: "2.0.0", targetVersion: "1.9.5") == true)
        #expect(AppVersionComparator.isDowngrade(localVersion: "1.9.5", targetVersion: "2.0.0") == false)
        #expect(AppVersionComparator.isDowngrade(localVersion: "2.0.0", targetVersion: "latest") == false)
        #expect(AppVersionComparator.isDowngrade(localVersion: "3.2.1,500", targetVersion: "3.2.0,490") == true)
    }

    @Test func cliBridgePasswordStageMasAndTimeoutHelpers() async throws {
        #expect(AppUpdateCLIBridge.detectsPasswordRequirement(stdout: "", stderr: "sudo: a password is required") == true)
        #expect(AppUpdateCLIBridge.detectsPasswordRequirement(stdout: "This installer requires sudo", stderr: "") == true)
        #expect(AppUpdateCLIBridge.detectsPasswordRequirement(stdout: "All good", stderr: "") == false)

        #expect(AppUpdateCLIBridge.parseUpgradeStage(from: "==> Downloading https://example.com/app.dmg") == L("下载中…"))
        #expect(AppUpdateCLIBridge.parseUpgradeStage(from: "Verifying checksum for app") == L("校验中…"))
        #expect(AppUpdateCLIBridge.parseUpgradeStage(from: "==> Pouring gh--2.108.0.arm64.bottle.tar.gz") == L("安装中…"))
        #expect(AppUpdateCLIBridge.parseUpgradeStage(from: "random log line") == nil)

        let masOutdated = AppUpdateCLIBridge.parseMasOutdatedOutput("""
        497799835 Xcode (16.1 -> 16.2)
        409183694 Keynote (14.2 -> 14.3)
        not a valid line
        497799835 Xcode (16.1 -> 16.2)
        """)
        #expect(masOutdated.count == 2)
        #expect(masOutdated[0].appID == "497799835")
        #expect(masOutdated[0].name == "Xcode")
        #expect(masOutdated[0].installedVersion == "16.1")
        #expect(masOutdated[0].latestVersion == "16.2")

        let bridge = AppUpdateCLIBridge()
        do {
            _ = try await bridge.runStreamingCommand(
                executablePath: "/bin/sleep",
                arguments: ["5"],
                taskKey: "unit-test-timeout",
                noAutoUpdate: true,
                inactivityTimeout: 0.3,
                onLogLine: { _ in }
            )
            Issue.record("Expected AppUpdateCLIError.timedOut")
        } catch AppUpdateCLIError.timedOut {
            // Expected prompt timeout termination
        }
    }

    @Test func appUpdateConfigPersistsOverridesIgnoredVersionsAndMasPath() throws {
        var cfg = AppConfig()
        cfg.appUpdate.customMasPath = "/opt/homebrew/bin/mas"
        cfg.appUpdate.manualCaskOverrides = ["/Applications/Foo.app": "foo-cask"]
        cfg.appUpdate.ignoredCaskVersions = ["bar-cask": "2.1.0"]

        let encoded = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: encoded)
        #expect(decoded.appUpdate.customMasPath == "/opt/homebrew/bin/mas")
        #expect(decoded.appUpdate.manualCaskOverrides == ["/Applications/Foo.app": "foo-cask"])
        #expect(decoded.appUpdate.ignoredCaskVersions == ["bar-cask": "2.1.0"])

        let legacy = try JSONDecoder().decode(AppUpdateConfig.self, from: Data("{}".utf8))
        #expect(legacy.customMasPath == "")
        #expect(legacy.manualCaskOverrides.isEmpty)
        #expect(legacy.ignoredCaskVersions.isEmpty)
    }

    @Test @MainActor func unifiedUpdatesRespectsIgnoredVersionsMasAndInPlaceSuccess() {
        let iterm = BrewInstalledPackage(
            name: "iterm2",
            displayName: "iTerm2",
            kind: .cask,
            installedVersion: "3.7.9",
            latestVersion: "3.7.10",
            outdated: true,
            appBundleNames: ["iTerm.app"],
            appPaths: ["/Applications/iTerm.app"]
        )
        let gh = BrewInstalledPackage(
            name: "gh",
            displayName: "gh",
            kind: .formula,
            installedVersion: "2.104.0",
            latestVersion: "2.108.0",
            outdated: true
        )
        let outdated = [
            BrewOutdatedItem(name: "iterm2", kind: .cask, installedVersions: ["3.7.9"], currentVersion: "3.7.10"),
            BrewOutdatedItem(name: "gh", kind: .formula, installedVersions: ["2.104.0"], currentVersion: "2.108.0"),
        ]
        let mas = [
            MasOutdatedItem(appID: "409183694", name: "Keynote", installedVersion: "14.2", latestVersion: "14.3"),
        ]
        let ignoredSame = AppUpdateController.buildUnifiedUpdates(
            brewOutdated: outdated,
            brewInstalled: [iterm, gh],
            miseTools: [],
            catalogIndex: BrewCaskIndex(entries: []),
            includeBump: false,
            masOutdated: mas,
            ignoredCaskVersions: ["iterm2": "3.7.10"]
        )
        #expect(!ignoredSame.contains { $0.id == "cask:iterm2" })
        #expect(ignoredSame.contains { $0.id == "formula:gh" })
        #expect(ignoredSame.contains { $0.id == "mas:409183694" })

        let newerAppears = AppUpdateController.buildUnifiedUpdates(
            brewOutdated: outdated,
            brewInstalled: [iterm, gh],
            miseTools: [],
            catalogIndex: BrewCaskIndex(entries: []),
            includeBump: false,
            masOutdated: mas,
            ignoredCaskVersions: ["iterm2": "3.7.9"]
        )
        #expect(newerAppears.contains { $0.id == "cask:iterm2" })

        let controller = AppUpdateController(forTesting: true)
        controller.brewInstalled = [iterm, gh]
        controller.brewOutdated = outdated
        controller.masOutdated = mas
        controller.miseTools = [
            MiseToolItem(name: "node", version: "22.0.0", latestVersion: "22.1.0", isOutdated: true),
        ]
        controller.selectedUpdateIDs = ["formula:gh", "mas:409183694", "mise:node"]

        controller.applyLocalUpgradeSuccess(for: UnifiedUpdateItem(
            id: "formula:gh",
            source: .brewFormula(name: "gh"),
            title: "gh",
            identifier: "gh",
            currentVersion: "2.104.0",
            latestVersion: "2.108.0",
            detail: nil,
            badgeText: "Formula",
            tint: .orange,
            pinned: false,
            autoUpdates: false,
            appPath: nil,
            homepage: nil
        ))
        #expect(!controller.brewOutdated.contains { $0.id == "formula:gh" })
        #expect(controller.brewInstalled.first { $0.id == "formula:gh" }?.installedVersion == "2.108.0")
        #expect(controller.brewInstalled.first { $0.id == "formula:gh" }?.outdated == false)
        #expect(controller.brewOutdated.contains { $0.id == "cask:iterm2" })

        controller.applyLocalUpgradeSuccess(for: UnifiedUpdateItem(
            id: "mise:node",
            source: .mise(name: "node", useBump: false),
            title: "node",
            identifier: "mise",
            currentVersion: "22.0.0",
            latestVersion: "22.1.0",
            detail: nil,
            badgeText: "mise",
            tint: .purple,
            pinned: false,
            autoUpdates: false,
            appPath: nil,
            homepage: nil
        ))
        #expect(controller.miseTools.first?.version == "22.1.0")
        #expect(controller.miseTools.first?.isOutdated == false)

        controller.applyLocalUpgradeSuccess(for: UnifiedUpdateItem(
            id: "mas:409183694",
            source: .mas(appID: "409183694", name: "Keynote"),
            title: "Keynote",
            identifier: "App Store · 409183694",
            currentVersion: "14.2",
            latestVersion: "14.3",
            detail: nil,
            badgeText: "App Store",
            tint: .indigo,
            pinned: false,
            autoUpdates: false,
            appPath: nil,
            homepage: nil
        ))
        #expect(controller.masOutdated.isEmpty)
    }

    @Test func appBundleSizeCacheCachesAndInvalidates() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitBundleCache-\(UUID().uuidString).app", isDirectory: true)
        let contents = root.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 4096).write(to: contents.appendingPathComponent("Info.plist"))
        defer {
            AppBundleSizeCache.invalidate(path: root.path)
            try? FileManager.default.removeItem(at: root)
        }

        let first = await AppBundleSizeCache.directorySize(path: root.path)
        #expect(first >= 4096)
        #expect(AppBundleSizeCache.cachedBytes(forPath: root.path) == first)

        let second = await AppBundleSizeCache.directorySize(path: root.path)
        #expect(second == first)

        AppBundleSizeCache.invalidate(path: root.path)
        #expect(AppBundleSizeCache.cachedBytes(forPath: root.path) == nil)
    }

    @Test func toolchainInstallScriptValidationAndHomebrewLauncherPermissions() throws {
        // Valid mise script
        let validMise = Data("#!/bin/sh\n# Install mise binary\necho mise\n".utf8)
        #expect(AppUpdateCLIBridge.validateMiseInstallScript(validMise) == true)

        // Invalid HTML / empty / missing shebang / unrelated script
        #expect(AppUpdateCLIBridge.validateMiseInstallScript(Data()) == false)
        #expect(AppUpdateCLIBridge.validateMiseInstallScript(Data("<!doctype html><html>mise</html>".utf8)) == false)
        #expect(AppUpdateCLIBridge.validateMiseInstallScript(Data("echo mise".utf8)) == false)
        #expect(AppUpdateCLIBridge.validateMiseInstallScript(Data("#!/bin/sh\necho hello\n".utf8)) == false)

        // Homebrew launcher script contains official command and writes with 0700 in temp dir (never opens Terminal).
        let script = AppUpdateCLIBridge.buildHomebrewLauncherScript()
        #expect(script.hasPrefix("#!/bin/bash"))
        #expect(script.contains(AppUpdateCLIBridge.homebrewOfficialInstallCommand))

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitBrewLauncher-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let scriptURL = try AppUpdateCLIBridge.writeHomebrewLauncherScript(in: tmpDir)
        #expect(scriptURL.pathExtension == "command")
        let attrs = try FileManager.default.attributesOfItem(atPath: scriptURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o700)
    }

    @Test @MainActor func masInstallWithoutBrewFailsClearlyAndBrewWaitingStateTracksBusy() {
        let controller = AppUpdateController(forTesting: true)
        controller.brewAvailability = .notFound
        controller.masAvailability = .notFound

        let suiteName = "PrismKit.AppUpdateTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cfg = ConfigStore(defaults: defaults)
        cfg.config.appUpdate.customBrewPath = ""

        // Only run the no-brew assertion when host does not resolve brew to avoid triggering a real brew install.
        if AppUpdateCLIBridge.resolveBrewExecutable(customPath: "") == nil {
            controller.installToolchain(.mas, configStore: cfg)
            if case .failed(let message, let cmd) = controller.toolchainInstallStates[.mas] {
                #expect(message == AppUpdateCLIBridge.masMissingBrewErrorMessage())
                #expect(cmd == AppUpdateCLIBridge.masBrewInstallCommand)
            } else {
                Issue.record("Expected .failed state when installing mas without brew")
            }
            #expect(controller.isInstallingToolchain(.mas) == false)
        }

        // State transitions & isBusy tracking (no external processes or Terminal launch).
        controller.toolchainInstallStates[.mise] = .installing(status: "testing")
        #expect(controller.isAnyToolchainInstalling == true)
        #expect(controller.isBusy == true)
        controller.cancelToolchainInstall(.mise)
        #expect(controller.toolchainInstallStates[.mise] == nil)
        #expect(controller.isAnyToolchainInstalling == false)

        // Brew launcher via injected stub handler never opens Terminal.app.
        var openedURL: URL?
        controller.installToolchain(.brew, configStore: cfg, openTerminalHandler: { url in
            openedURL = url
            return true
        })
        #expect(openedURL != nil)
        if let openedURL {
            try? FileManager.default.removeItem(at: openedURL)
        }
        if case .waitingInTerminal(let cmd) = controller.toolchainInstallStates[.brew] {
            #expect(cmd == AppUpdateCLIBridge.homebrewOfficialInstallCommand)
        } else {
            Issue.record("Expected .waitingInTerminal state for brew install")
        }
        controller.dismissToolchainInstallState(.brew)
        #expect(controller.toolchainInstallStates[.brew] == nil)
    }

    private func makeFakeApp(
        at root: URL,
        appFilename: String,
        name: String,
        bundleID: String,
        version: String,
        hasMASReceipt: Bool = false
    ) throws {
        let appURL = root.appendingPathComponent(appFilename, isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleName": name,
            "CFBundleDisplayName": name,
            "CFBundleIdentifier": bundleID,
            "CFBundleShortVersionString": version,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contentsURL.appendingPathComponent("Info.plist"))

        if hasMASReceipt {
            let receiptDir = contentsURL.appendingPathComponent("_MASReceipt", isDirectory: true)
            try FileManager.default.createDirectory(at: receiptDir, withIntermediateDirectories: true)
            try Data("receipt".utf8).write(to: receiptDir.appendingPathComponent("receipt"))
        }
    }
}
