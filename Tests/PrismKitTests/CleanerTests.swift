// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import Testing
@testable import PrismKit

@Suite("一键清理")
struct CleanerTests {
    private func makeTempHome() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitCleanerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeCanonicalTempHome() throws -> URL {
        let raw = try makeTempHome()
        if let realPtr = Darwin.realpath(raw.path, nil) {
            let resolved = String(cString: realPtr)
            Darwin.free(realPtr)
            return URL(fileURLWithPath: resolved, isDirectory: true)
        }
        return raw
    }

    private func writeSizedFile(at url: URL, bytes: Int = 64) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
    }

    private func writeExecutable(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @Test func moleCleanListParserIgnoresFreeSpaceAndClassifiesRecommendations() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let cleanList = """
        # Mole Cleanup Preview - 2026-12-14 21:42:36
        # Edit or add paths to ~/.config/mole/whitelist

        === User essentials ===
        /Users/demo/Library/Caches/EmptyApp  # 0B
        /Users/demo/Library/Caches/com.apple.Safari  # 120.5 MB
        /Users/demo/Library/Caches/com.apple.Safari/Sub  # 4 KB, counted under /Users/demo/Library/Caches/com.apple.Safari
        /Users/demo/.Trash/contract.docx  # 53 KB

        === Browsers ===
        /Users/demo/Library/Application Support/Google/GoogleUpdater/crx_cache  # 788 MB

        === Developer tools ===
        /Users/demo/Library/Developer/Xcode/DerivedData  # 3.20 GB
        /Users/demo/Library/Caches/Homebrew  # size unknown

        # ============================================
        # Summary
        # ============================================
        # Potential cleanup: 4.67GB
        # Items: 778
        # Categories: 6
        """

        let cleanListURL = home.appendingPathComponent("clean-list.txt")
        try cleanList.write(to: cleanListURL, atomically: true, encoding: .utf8)

        let stdout = """
        \u{001B}[32mDry Run Mode\u{001B}[0m, Preview only, no deletions
        ● Apple M4 Pro | Free space: 338.0 GB
        System-level cleanup skipped, requires sudo
        Potential space: 4.67GB · 778 items
        Free space: 338.0 GB
        """

        let preview = MoleOutputParser.parseDryRunWithExportFile(stdout: stdout, cleanListURL: cleanListURL)
        #expect(preview.estimatedTotalBytes == 4_670_000_000)
        #expect(preview.items.count == 6)
        #expect(preview.skippedSystemCount == 1)

        let trashSectionTitle = L("废纸篓（~/.Trash）")
        let trashItem = preview.items.first { $0.path == "/Users/demo/.Trash/contract.docx" }
        #expect(trashItem?.section == trashSectionTitle)

        let sections = preview.sections
        #expect(sections.count == 4)
        // 分组按净体积降序排列，且推荐分级正确
        #expect(sections[0].title == "Developer tools")
        #expect(sections[0].displayTitle == L("开发与构建缓存"))
        #expect(sections[0].recommendation == .optional)
        #expect(sections[0].totalBytes == 3_200_000_000)

        #expect(sections[1].title == "Browsers")
        #expect(sections[1].displayTitle == L("浏览器缓存"))
        #expect(sections[1].recommendation == .recommended)

        #expect(sections[2].title == "User essentials")
        #expect(sections[2].displayTitle == L("系统与用户缓存"))
        #expect(sections[2].recommendation == .recommended)
        #expect(sections[2].totalBytes == 120_500_000)

        #expect(sections[3].title == trashSectionTitle)
        #expect(sections[3].displayTitle == L("废纸篓"))
        #expect(sections[3].recommendation == .caution)
        #expect(sections[3].totalBytes == 53_000)
    }

    @Test func selectivePathGuardAndRemoveSelectedItems() async throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        // 安全守卫拒绝系统核心目录、个人目录、废纸篓根目录自身、PrismKit 数据及路径穿越
        for dangerous in [
            "/", "/System", "/Applications", "/usr", "/Library", "/Users",
            home.path,
            home.appendingPathComponent("Desktop").path,
            home.appendingPathComponent("Desktop/secret.txt").path,
            home.appendingPathComponent("Documents/notes.md").path,
            home.appendingPathComponent(".ssh/id_ed25519").path,
            home.appendingPathComponent("Library").path,
            home.appendingPathComponent("Library/Keychains/login.keychain-db").path,
            home.appendingPathComponent("Library/Application Support/PrismKit/clipboard.db").path,
            home.appendingPathComponent("Library/Caches").path,
            home.appendingPathComponent(".Trash").path,
            home.appendingPathComponent("Library/Caches/../../Desktop/secret.txt").path,
        ] {
            #expect(!MoleSelectedPathGuard.isSafeSelectedPath(dangerous, homeDirectory: home))
        }

        // 允许具体缓存目录、废纸篓里的具体文件和系统临时模块缓存
        let selectedParent = home.appendingPathComponent("Library/Caches/AppToClean")
        let selectedChild = selectedParent.appendingPathComponent("sub/cache.bin")
        let selectedOther = home.appendingPathComponent("Library/Logs/AppToClean.log")
        let unselectedSibling = home.appendingPathComponent("Library/Caches/KeepThisCache/data.bin")
        let trashFile = home.appendingPathComponent(".Trash/old.docx")
        let desktopFile = home.appendingPathComponent("Desktop/important.txt")
        let prismFile = home.appendingPathComponent("Library/Application Support/PrismKit/db.sqlite")

        try writeSizedFile(at: selectedChild, bytes: 1024)
        try writeSizedFile(at: selectedOther, bytes: 512)
        try writeSizedFile(at: unselectedSibling, bytes: 2048)
        try writeSizedFile(at: trashFile, bytes: 256)
        try writeSizedFile(at: desktopFile, bytes: 256)
        try writeSizedFile(at: prismFile, bytes: 256)

        #expect(MoleSelectedPathGuard.isSafeSelectedPath(selectedParent.path, homeDirectory: home))
        #expect(MoleSelectedPathGuard.isSafeSelectedPath(trashFile.path, homeDirectory: home))
        #expect(MoleSelectedPathGuard.isSafeSelectedPath("/var/folders/1x/demo/C/clang/ModuleCache", homeDirectory: home))

        // 传入 2 个可清理项（含嵌套父子项验证去重）+ 1 个受保护 Desktop 项，仅删选中项且不影响未选目录
        let targets = [
            MolePreviewItem(id: "1", section: "User essentials", title: "AppToClean", path: selectedParent.path, sizeText: "100 MB", estimatedBytes: 100_000_000),
            MolePreviewItem(id: "2", section: "User essentials", title: "cache.bin", path: selectedChild.path, sizeText: "1 KB", estimatedBytes: 1_000),
            MolePreviewItem(id: "3", section: "User essentials", title: "AppToClean.log", path: selectedOther.path, sizeText: "5 MB", estimatedBytes: 5_000_000),
            MolePreviewItem(id: "4", section: "User essentials", title: "important.txt", path: desktopFile.path, sizeText: "1 KB", estimatedBytes: 1_000),
        ]

        let report = await MoleCLIBridge.removeSelectedItems(targets, homeDirectory: home)
        #expect(!report.wasCancelled)
        #expect(report.removedItems == 2) // selectedParent + selectedOther；selectedChild 因祖先已删自动跳过
        #expect(report.freedBytes == 105_000_000)
        #expect(report.failedItems.count == 1) // Desktop/important.txt 被安全守卫拒绝

        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: selectedParent.path))
        #expect(!fm.fileExists(atPath: selectedOther.path))
        #expect(fm.fileExists(atPath: unselectedSibling.path))
        #expect(fm.fileExists(atPath: trashFile.path))
        #expect(fm.fileExists(atPath: desktopFile.path))
        #expect(fm.fileExists(atPath: prismFile.path))
    }

    @Test func moleStdoutParserIgnoresFreeSpaceAndReadsRemovedSummary() {
        let ansiRaw = "\u{001B}[32m==> User Caches\u{001B}[0m\n"
            + "● Apple M4 Pro | Free space: 338.0 GB\n"
            + "  • Safari Cache                420.5 MB\n"
            + "  • Xcode DerivedData           1.50 GB\n"
            + "\u{001B}[33mSkipped system cache (requires sudo)\u{001B}[0m\n"
            + "Potential space: 1.92 GB · 2 items\n"
            + "Free space: 338.0 GB\n"

        #expect(MoleOutputParser.stripANSI("\u{001B}[31mHello\u{001B}[0m") == "Hello")
        #expect(MoleOutputParser.parseByteSize("512 B") == 512)
        #expect(MoleOutputParser.parseByteSize("1.50 GB") == 1_500_000_000)
        #expect(MoleOutputParser.parseFirstByteSize("4.67GB · 778 items") == 4_670_000_000)

        let missingFile = URL(fileURLWithPath: "/nonexistent/clean-list-\(UUID().uuidString).txt")
        let preview = MoleOutputParser.parseDryRunWithExportFile(stdout: ansiRaw, cleanListURL: missingFile)
        #expect(preview.items.count == 2)
        #expect(preview.items[0].section == "User Caches")
        #expect(preview.items[0].title == "Safari Cache")
        #expect(preview.items[0].path == nil)
        #expect(preview.skippedSystemCount == 1)
        #expect(preview.estimatedTotalBytes == 1_920_000_000)

        let realCleanStdout = """
        ● Apple M4 | Free space: 338.0 GB
        Removed: 4.67GB · 778 items
        Free space: 342.7 GB (+4.67 GB)
        """
        #expect(MoleOutputParser.parseCleanSummary(realCleanStdout) == 4_670_000_000)
    }

    @Test func moleWhitelistStoreSeedsDefaultsAndRemovesWhenEmpty() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let whitelistURL = home.appendingPathComponent(".config/mole/whitelist")
        let store = MoleWhitelistStore(fileURL: whitelistURL)
        #expect(!store.exists)

        let afterSeedAdd = try store.add("~/Library/Caches/Custom")
        #expect(store.exists)
        #expect(afterSeedAdd.contains("~/Library/Caches/Custom"))
        for defaultPattern in MoleWhitelistStore.moleDefaultPatterns {
            #expect(afterSeedAdd.contains(defaultPattern))
        }
        let rawContent = try String(contentsOf: whitelistURL, encoding: .utf8)
        #expect(rawContent.contains("# mole_whitelist_format=2"))

        #expect(!MoleWhitelistStore.isTrashProtected(in: afterSeedAdd, homeDirectory: home))
        let withTrash = try store.add("~/.Trash")
        #expect(MoleWhitelistStore.isTrashProtected(in: withTrash, homeDirectory: home))

        try store.save([])
        #expect(!store.exists)

        let localMo = home.appendingPathComponent(".local/bin/mo")
        let customMo = home.appendingPathComponent("custom/mo")
        try writeExecutable(at: localMo)
        try writeExecutable(at: customMo)
        #expect(MoleCLIBridge.detectExecutable(customPath: "", homeDirectory: home) == localMo.path)
        #expect(MoleCLIBridge.detectExecutable(customPath: "~/custom/mo", homeDirectory: home) == customMo.path)

        let validScript = Data("#!/bin/bash\n# Mole - Installer for manual installs.\necho ok\n".utf8)
        let htmlError = Data("<!DOCTYPE html><html><body>502 Bad Gateway</body></html>".utf8)
        #expect(MoleCLIBridge.validateInstallScript(validScript))
        #expect(!MoleCLIBridge.validateInstallScript(htmlError))
        #expect(!MoleCLIBridge.validateInstallScript(Data()))
    }

    @Test func cleanerConfigBackwardCompatibleWithLegacyFields() throws {
        let emptyData = Data("{}".utf8)
        let defaultApp = try JSONDecoder().decode(AppConfig.self, from: emptyData)
        #expect(defaultApp.cleaner.customMolePath.isEmpty)
        #expect(defaultApp.cleaner.totalFreedBytes == 0)
        #expect(defaultApp.cleaner.lastCleanedAt == nil)

        let legacyJSON = Data("""
        {
          "engine": "native",
          "deletionMode": "trash",
          "staleInstallerDays": 30,
          "whitelist": ["/tmp/old"],
          "customMolePath": "/Users/demo/.local/bin/mo",
          "totalFreedBytes": -42
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(CleanerConfig.self, from: legacyJSON)
        #expect(decoded.customMolePath == "/Users/demo/.local/bin/mo")
        #expect(decoded.totalFreedBytes == 0)
        #expect(decoded.deletionMode == .trash)
        #expect(decoded.recentRuns.isEmpty)
    }

    @Test func dynamicDeduplicationAndAppGroupAggregation() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let parent = MolePreviewItem(
            id: "1",
            section: "User essentials",
            title: "com.apple.Safari",
            path: home.appendingPathComponent("Library/Caches/com.apple.Safari").path,
            sizeText: "120.5 MB",
            estimatedBytes: 120_500_000
        )
        let child = MolePreviewItem(
            id: "2",
            section: "User essentials",
            title: "Sub",
            path: home.appendingPathComponent("Library/Caches/com.apple.Safari/Sub").path,
            sizeText: "4 KB",
            estimatedBytes: 4_000,
            isDuplicateUnderAncestor: true
        )
        let genA = MolePreviewItem(
            id: "3",
            section: "Application Support",
            title: "data_0",
            path: home.appendingPathComponent("Library/Application Support/GenOffice/GPUCache/data_0").path,
            sizeText: "200 KB",
            estimatedBytes: 200_000
        )
        let genB = MolePreviewItem(
            id: "4",
            section: "Application Support",
            title: "data_1",
            path: home.appendingPathComponent("Library/Application Support/GenOffice/WebGPU/data_1").path,
            sizeText: "300 KB",
            estimatedBytes: 300_000
        )
        let solo = MolePreviewItem(
            id: "5",
            section: "User essentials",
            title: "GeoServices",
            path: home.appendingPathComponent("Library/Caches/GeoServices").path,
            sizeText: "52 MB",
            estimatedBytes: 52_000_000
        )

        // 父子同时选中时不重复计入子项；取消父目录只选子项时恢复计入子项自身大小
        #expect(CleanerByteCalculator.netBytes(for: [parent, child]) == 120_500_000)
        #expect(CleanerByteCalculator.coveredItemIDs(in: [parent, child]) == ["2"])
        #expect(CleanerByteCalculator.netBytes(for: [child]) == 4_000)
        #expect(CleanerByteCalculator.coveredItemIDs(in: [child]).isEmpty)

        let groups = CleanerItemGroup.build(from: [parent, child, genA, genB, solo], sortOrder: .sizeDesc, homeDirectory: home)
        #expect(groups.count == 3)
        #expect(groups[0].title == "com.apple.Safari")
        #expect(groups[0].isExpandable)
        #expect(groups[0].totalBytes == 120_500_000)
        #expect(groups[1].title == "GeoServices")
        #expect(!groups[1].isExpandable)
        #expect(groups[2].title == "GenOffice")
        #expect(groups[2].items.count == 2)
        #expect(groups[2].totalBytes == 500_000)
    }

    @Test func trashDeletionModeAndFailureRetention() async throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let trashFilename = "prismkit-cleaner-test-\(UUID().uuidString).bin"
        let cacheItemURL = home.appendingPathComponent("Library/Caches/\(trashFilename)")
        let trashItemURL = home.appendingPathComponent(".Trash/already-in-trash.txt")
        let protectedDesktopURL = home.appendingPathComponent("Desktop/keep.txt")

        try writeSizedFile(at: cacheItemURL, bytes: 128)
        try writeSizedFile(at: trashItemURL, bytes: 64)
        try writeSizedFile(at: protectedDesktopURL, bytes: 64)

        let realUserTrashCandidate = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash/\(trashFilename)")
        defer { try? FileManager.default.removeItem(at: realUserTrashCandidate) }

        let targets = [
            MolePreviewItem(id: "cache", section: "User essentials", title: trashFilename, path: cacheItemURL.path, sizeText: "128 B", estimatedBytes: 128),
            MolePreviewItem(id: "trash", section: "Trash", title: "already-in-trash.txt", path: trashItemURL.path, sizeText: "64 B", estimatedBytes: 64),
            MolePreviewItem(id: "desktop", section: "User essentials", title: "keep.txt", path: protectedDesktopURL.path, sizeText: "64 B", estimatedBytes: 64),
        ]

        let report = await MoleCLIBridge.removeSelectedItems(targets, homeDirectory: home, mode: .trash)
        #expect(report.deletionMode == .trash)
        #expect(report.removedItems == 2)
        #expect(report.freedBytes == 192)
        #expect(report.succeededIDs == ["cache", "trash"])
        #expect(!report.succeededIDs.contains("desktop"))
        #expect(report.failedItems.count == 1)

        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: cacheItemURL.path))
        #expect(!fm.fileExists(atPath: trashItemURL.path))
        #expect(fm.fileExists(atPath: protectedDesktopURL.path))
    }

    @Test func whitelistWildcardPurgePathsAndUninstallGuard() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let absJetBrains = home.appendingPathComponent("Library/Caches/JetBrains/Rider2025").path
        #expect(MoleWhitelistStore.normalizeForStorage(absJetBrains + "/", homeDirectory: home) == "~/Library/Caches/JetBrains/Rider2025")
        #expect(MoleWhitelistStore.matches(path: absJetBrains, pattern: "~/Library/Caches/JetBrains*", homeDirectory: home))
        #expect(!MoleWhitelistStore.matches(path: home.appendingPathComponent("Library/Caches/Other").path, pattern: "~/Library/Caches/JetBrains*", homeDirectory: home))

        let purgeStore = MolePurgePathsStore(fileURL: home.appendingPathComponent(".config/mole/purge_paths"))
        #expect(!purgeStore.exists)
        let afterAdd = try purgeStore.add(home.appendingPathComponent("Code").path, homeDirectory: home)
        #expect(afterAdd == ["~/Code"])
        #expect(purgeStore.exists)
        let afterRemove = try purgeStore.remove("~/Code")
        #expect(afterRemove.isEmpty)
        #expect(!purgeStore.exists)

        // 卸载安全守卫允许非系统/非自身的直接 .app 包，但拒绝根目录、自身及符号链接
        #expect(MoleSelectedPathGuard.isSafeUninstallPath("/Applications/ThirdPartyDemo.app", homeDirectory: home))
        #expect(MoleSelectedPathGuard.isSafeUninstallPath(home.appendingPathComponent("Applications/UserApp.app").path, homeDirectory: home))
        #expect(!MoleSelectedPathGuard.isSafeUninstallPath("/Applications", homeDirectory: home))
        #expect(!MoleSelectedPathGuard.isSafeUninstallPath("/Applications/PrismKit.app", homeDirectory: home))
        #expect(!MoleSelectedPathGuard.isSafeUninstallPath("/System/Applications/Safari.app", homeDirectory: home))

        let symlinkApp = home.appendingPathComponent("Applications/LinkApp.app")
        try FileManager.default.createDirectory(at: symlinkApp.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: symlinkApp.path, withDestinationPath: "/Applications/ThirdPartyDemo.app")
        #expect(!MoleSelectedPathGuard.isSafeUninstallPath(symlinkApp.path, homeDirectory: home))
    }

    @Test func moduleParsersDecodeAllMoleSubcommands() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let uninstallListJSON = """
        [
          {"name": "PrismKit", "bundle_id": "io.github.lingcore.winshun", "source": "App", "uninstall_name": "PrismKit", "path": "/Applications/PrismKit.app", "size": "--"},
          {"name": "FreeTV", "bundle_id": "com.freelove.player", "source": "App", "uninstall_name": "FreeTV", "path": "/Applications/FreeTV.app", "size": "--"}
        ]
        """
        let apps = MoleModuleParsers.parseUninstallAppList(uninstallListJSON)
        #expect(apps.count == 1)
        #expect(apps[0].name == "FreeTV")

        let uninstallDryRun = """
        Files to be removed:
        ◎ FreeTV · 61.0MB
          ✓ /Applications/FreeTV.app · 34.4MB
          ✓ ~/Library/Caches/com.freelove.player · 1.3MB

        Personal data to remove:
          ✓ ~/Library/Application Support/com.freelove.player · 24.5MB
          ✓ /var/folders/1x/demo/C/com.freelove.player
        """
        let plan = MoleModuleParsers.parseUninstallDryRun(uninstallDryRun, app: apps[0], homeDirectory: home)
        #expect(plan.totalBytes == 61_000_000)
        #expect(plan.coreItems.count == 2)
        #expect(plan.coreItems[0].isAppBundle)
        #expect(plan.personalDataItems.count == 2)
        #expect(plan.personalDataItems[0].isPersonalData)
        #expect(plan.personalDataItems[0].path == home.appendingPathComponent("Library/Application Support/com.freelove.player").path)

        let installerOutput = """
        [DEBUG] Found installer:   * \(home.appendingPathComponent("Downloads/demo.dmg").path)
          demo.dmg                        43.2MB | Downloads
        """
        let installers = MoleModuleParsers.parseInstallerDryRun(installerOutput, homeDirectory: home)
        #expect(installers.count == 1)
        #expect(installers[0].name == "demo.dmg")
        #expect(installers[0].sourceLabel == "Downloads")
        #expect(installers[0].estimatedBytes == 43_200_000)

        let purgeOutput = """
        ✓ [DRY RUN] ~/Projects/Browsync/macos/.build, 648.8MB
        ✓ [DRY RUN] ~/Projects/WebApp/node_modules, 194.4MB
        """
        let purgeItems = MoleModuleParsers.parsePurgeDryRun(purgeOutput, homeDirectory: home)
        #expect(purgeItems.count == 2)
        #expect(purgeItems[0].projectName == "Browsync/macos")
        #expect(purgeItems[0].artifactKind == ".build")
        #expect(purgeItems[0].estimatedBytes == 648_800_000)

        let analyzeJSON = """
        {"scan_status":"complete","path":"/Users/demo/Library","overview":false,"entries":[{"scan_status":"complete","name":"Caches","path":"/Users/demo/Library/Caches","size":1531174912,"is_dir":true,"insight":true}],"total_size":1531174912,"total_files":10,"duration_ms":25}
        """
        let analyzed = MoleModuleParsers.parseAnalyzeJSON(analyzeJSON)
        #expect(analyzed?.entries.count == 1)
        #expect(analyzed?.entries.first?.insight == true)
        #expect(analyzed?.durationMs == 25)

        let optimizeOutput = """
        ⚙ System  20/48 GB RAM | 100/460 GB Disk | Uptime 0d
        Performance diagnosis
          ✓ No sustained high-CPU bottleneck detected
        ➤ Finder Cache Refresh
          ○ QuickLook thumbnails refreshed
        """
        let optimized = MoleModuleParsers.parseOptimizeDryRun(optimizeOutput)
        #expect(optimized.systemSummary.contains("20/48 GB RAM"))
        #expect(optimized.diagnosisLines.count == 1)
        #expect(optimized.sections.count == 1)
        #expect(optimized.sections[0].title == "Finder Cache Refresh")

        let slimOutput = """
        [DEBUG] slim: skipping /Applications/WeChat.app (App Store app)
          Google Chrome        589.7MB
          iTerm                 12.2MB

        2 apps, 601.9MB of Intel code
        """
        let slimmed = MoleModuleParsers.parseSlimDryRun(slimOutput, appDirectories: [home])
        #expect(slimmed.apps.count == 2)
        #expect(slimmed.apps[0].name == "Google Chrome")
        #expect(slimmed.skippedApps.count == 1)
        #expect(slimmed.skippedApps[0].reason == "App Store app")
        #expect(slimmed.totalBytes == 601_900_000)

        let historyJSON = """
        {"sessions":[{"command":"clean","run_id":"1","started_at":"2026-12-14 22:00:00","items":12,"size":"1.2GB","operation_count":5,"failed_tasks":0,"actions":{"removed":10,"trashed":2,"skipped":0,"failed":0,"rebuilt":0,"other":0}}]}
        """
        let sessions = MoleModuleParsers.parseHistoryJSON(historyJSON)
        #expect(sessions.count == 1)
        #expect(sessions[0].actions?.trashed == 2)
        #expect(!sessions[0].isDryRun)
        #expect(MoleModuleParsers.parseCleanProgressHint("==> Browsers\n") == "Browsers")

        var config = CleanerConfig()
        config.recordRun(CleanerHistoryEntry(
            id: "r1",
            date: Date(),
            module: CleanerModule.clean.rawValue,
            summary: "Test",
            removedItems: 3,
            freedBytes: 512,
            failedCount: 0,
            deletionMode: .trash
        ))
        #expect(config.totalFreedBytes == 512)
        #expect(config.recentRuns.count == 1)
    }

    @Test("MachOFatThinner 可提取 arm64 切片、保留权限并拒绝 Java .class 文件")
    func machOFatThinnerExtractsArm64SliceAndSkipsNonFat() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        func be32(_ value: UInt32) -> Data {
            var big = value.bigEndian
            return withUnsafeBytes(of: &big) { Data($0) }
        }

        var fatData = Data(count: 12_288)
        fatData.replaceSubrange(0..<4, with: be32(0xCAFE_BABE))
        fatData.replaceSubrange(4..<8, with: be32(2))

        // arch[0]: x86_64 @ offset 4096, size 4096
        fatData.replaceSubrange(8..<12, with: be32(0x0100_0007))
        fatData.replaceSubrange(12..<16, with: be32(3))
        fatData.replaceSubrange(16..<20, with: be32(4096))
        fatData.replaceSubrange(20..<24, with: be32(4096))
        fatData.replaceSubrange(24..<28, with: be32(12))

        // arch[1]: arm64 @ offset 8192, size 4096
        fatData.replaceSubrange(28..<32, with: be32(0x0100_000C))
        fatData.replaceSubrange(32..<36, with: be32(0))
        fatData.replaceSubrange(36..<40, with: be32(8192))
        fatData.replaceSubrange(40..<44, with: be32(4096))
        fatData.replaceSubrange(44..<48, with: be32(12))

        var armPayload = Data(repeating: 0xAB, count: 4096)
        armPayload.replaceSubrange(0..<4, with: Data([0xCF, 0xFA, 0xED, 0xFE]))
        armPayload.replaceSubrange(100..<104, with: Data([0x11, 0x22, 0x33, 0x44]))
        fatData.replaceSubrange(8192..<12_288, with: armPayload)

        let fatURL = home.appendingPathComponent("universal-tool")
        try fatData.write(to: fatURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fatURL.path)

        let slice = MachOFatThinner.inspectArm64Slice(at: fatURL)
        #expect(slice == MachOArm64Slice(offset: 8192, size: 4096, originalFileSize: 12_288))

        let saved = try MachOFatThinner.thinToArm64InPlace(at: fatURL)
        #expect(saved == 8192)
        #expect(try Data(contentsOf: fatURL) == armPayload)
        let attrs = try FileManager.default.attributesOfItem(atPath: fatURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o755)
        #expect(MachOFatThinner.inspectArm64Slice(at: fatURL) == nil)

        // Java .class 与 FAT 32 位同魔数（0xCAFEBABE），主版本号 61 (>16) 应被拒绝
        var classData = Data(count: 4096)
        classData.replaceSubrange(0..<4, with: be32(0xCAFE_BABE))
        classData.replaceSubrange(4..<8, with: be32(61))
        let classURL = home.appendingPathComponent("Hello.class")
        try classData.write(to: classURL)
        #expect(MachOFatThinner.inspectArm64Slice(at: classURL) == nil)
    }

    @Test("CodeResourcesInspector 仅识别普通整包哈希密封文件并放行嵌套签名包")
    func codeResourcesInspectorDetectsSealedPlainFiles() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let appURL = home.appendingPathComponent("Demo.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let codeSigURL = contentsURL.appendingPathComponent("_CodeSignature", isDirectory: true)
        try FileManager.default.createDirectory(at: codeSigURL, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "files": [
                "Resources/legacy-helper": Data([0x01, 0x02, 0x03]),
            ],
            "files2": [
                "Resources/modern-helper": ["hash2": Data([0x04, 0x05])],
                "Frameworks/Inner.framework": ["nested": true, "cdhash": Data([0x06, 0x07])],
            ],
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: codeSigURL.appendingPathComponent("CodeResources"))

        let sealed = CodeResourcesInspector.sealedPlainFilePaths(inAppBundle: appURL)
        let resolvedContents = contentsURL.resolvingSymlinksInPath()
        let expectedLegacy = resolvedContents.appendingPathComponent("Resources/legacy-helper").standardizedFileURL.path
        let expectedModern = resolvedContents.appendingPathComponent("Resources/modern-helper").standardizedFileURL.path
        let skippedFramework = resolvedContents.appendingPathComponent("Frameworks/Inner.framework").standardizedFileURL.path

        #expect(sealed.contains(expectedLegacy))
        #expect(sealed.contains(expectedModern))
        #expect(!sealed.contains(skippedFramework))
    }

    @Test("MoleCLIBridge 提权脚本以普通用户获取 sudo 凭据并拒绝 root 直接启动")
    func privilegedMoleCommandUsesNonRootWrapper() {
        let script = MoleCLIBridge.sudoWrapperScript
        #expect(!script.contains("with administrator privileges"))
        #expect(script.contains("/usr/bin/sudo -S -p '' -v"))
        #expect(script.contains("exec \"$MO_BIN\" \"$@\""))
    }

    @Test("CleanerByteCalculator O(N log N) 路径分量去重正确处理同前缀兄弟路径")
    func cleanerByteCalculatorHandlesPrefixTrapAndLargeBatches() {
        let base = MolePreviewItem(id: "base", section: "Caches", title: "foo", path: "/Users/demo/Library/Caches/foo", sizeText: "10 MB", estimatedBytes: 10_000_000)
        let sibling = MolePreviewItem(id: "sib", section: "Caches", title: "foo-bar", path: "/Users/demo/Library/Caches/foo-bar", sizeText: "5 MB", estimatedBytes: 5_000_000)
        let child = MolePreviewItem(id: "child", section: "Caches", title: "baz", path: "/Users/demo/Library/Caches/foo/baz", sizeText: "2 MB", estimatedBytes: 2_000_000)
        let dup = MolePreviewItem(id: "dup", section: "Caches", title: "foo2", path: "/Users/demo/Library/Caches/foo/", sizeText: "10 MB", estimatedBytes: 10_000_000)

        let covered = CleanerByteCalculator.coveredItemIDs(in: [child, sibling, dup, base])
        #expect(covered.contains("child"))
        #expect(!covered.contains("sib"))
        #expect(covered.count == 2)
        #expect(CleanerByteCalculator.netBytes(for: [child, sibling, dup, base]) == 15_000_000)

        var many: [MolePreviewItem] = [base]
        many.reserveCapacity(2501)
        for i in 0..<2500 {
            many.append(MolePreviewItem(
                id: "item-\(i)",
                section: "Caches",
                title: "f\(i)",
                path: "/Users/demo/Library/Caches/foo/nested/\(i % 20)/file-\(i)",
                sizeText: "1 KB",
                estimatedBytes: 1_000
            ))
        }
        #expect(CleanerByteCalculator.coveredItemIDs(in: many).count == 2500)
        #expect(CleanerByteCalculator.netBytes(for: many) == 10_000_000)
    }

    @Test("FastFileRemover 支持深层目录并发永久删除与大批量原子移废纸篓")
    func fastFileRemoverParallelPermanentAndBatchTrashRemoval() async throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default

        // 1. 深层嵌套目录树 + 符号链接并发永久删除
        let deepRoot = home.appendingPathComponent("Library/Caches/DeepModule")
        for sub in 0..<6 {
            for idx in 0..<15 {
                let file = deepRoot.appendingPathComponent("sub-\(sub)/file-\(idx).bin")
                try writeSizedFile(at: file, bytes: 64)
            }
        }
        let innerLink = deepRoot.appendingPathComponent("link-to-desktop")
        let desktopKeep = home.appendingPathComponent("Desktop/keep.txt")
        try writeSizedFile(at: desktopKeep, bytes: 32)
        try fm.createSymbolicLink(atPath: innerLink.path, withDestinationPath: desktopKeep.path)

        let lastProgress = Locked<(Int, Int, Int64)>((0, 0, 0))
        let permTargets = [
            MolePreviewItem(id: "deep", section: "Caches", title: "DeepModule", path: deepRoot.path, sizeText: "1 MB", estimatedBytes: 1_000_000),
            MolePreviewItem(id: "protected", section: "Caches", title: "keep.txt", path: desktopKeep.path, sizeText: "32 B", estimatedBytes: 32),
        ]
        let permReport = await FastFileRemover.removeSelectedItems(
            permTargets,
            homeDirectory: home,
            mode: .permanent
        ) { _, completed, total, freed in
            lastProgress.set((completed, total, freed))
        }

        #expect(permReport.removedItems == 1)
        #expect(permReport.freedBytes == 1_000_000)
        #expect(permReport.failedItems.count == 1)
        #expect(!fm.fileExists(atPath: deepRoot.path))
        #expect(fm.fileExists(atPath: desktopKeep.path))
        let prog = lastProgress.get()
        #expect(prog.0 == 2 && prog.1 == 2 && prog.2 == 1_000_000)

        // 2. 大批量（>15 项）移入废纸篓（隔离到临时废纸篓目录）
        let isolatedTrash = home.appendingPathComponent(".Trash")
        try fm.createDirectory(at: isolatedTrash, withIntermediateDirectories: true)
        var batchTargets: [MolePreviewItem] = []
        for i in 0..<20 {
            let cacheFile = home.appendingPathComponent("Library/Caches/batch-\(i).tmp")
            try writeSizedFile(at: cacheFile, bytes: 100)
            batchTargets.append(MolePreviewItem(
                id: "b-\(i)",
                section: "Caches",
                title: "batch-\(i).tmp",
                path: cacheFile.path,
                sizeText: "100 B",
                estimatedBytes: 100
            ))
        }
        let trashReport = await FastFileRemover.removeSelectedItems(
            batchTargets,
            homeDirectory: home,
            trashDirectory: isolatedTrash,
            mode: .trash
        )
        #expect(trashReport.removedItems == 20)
        #expect(trashReport.freedBytes == 2_000)
        #expect(trashReport.failedItems.isEmpty)
        for item in batchTargets {
            #expect(!fm.fileExists(atPath: item.path!))
        }
        let trashContents = try fm.contentsOfDirectory(atPath: isolatedTrash.path)
        #expect(trashContents.contains { $0.hasPrefix("PrismKit-Clean-") })
    }

    @Test("MoleCLIBridge 支持按 taskKey 隔离取消并发子进程")
    func moleCLIBridgeCancelsProcessPerTaskKey() async throws {
        let bridge = MoleCLIBridge()
        async let taskA: (exitCode: Int32, output: String) = bridge.runProcess(
            executablePath: "/bin/sleep",
            arguments: ["10"],
            taskKey: "slot-A",
            timeoutSeconds: 15,
            onLogLine: { _ in }
        )
        async let taskB: (exitCode: Int32, output: String) = bridge.runProcess(
            executablePath: "/bin/sh",
            arguments: ["-c", "sleep 0.35; echo done-B"],
            taskKey: "slot-B",
            timeoutSeconds: 15,
            onLogLine: { _ in }
        )

        try await Task.sleep(nanoseconds: 80_000_000)
        bridge.cancel(taskKey: "slot-A")

        let resA = try await taskA
        let resB = try await taskB
        #expect(resA.exitCode != 0)
        #expect(resB.exitCode == 0)
        #expect(resB.output.contains("done-B"))
    }

    @Test("FastAppEnumerator 与 FastInstallerScanner 快速扫描并遵守过滤规则")
    func fastAppEnumeratorAndFastInstallerScanner() async throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default

        // 构造临时 Applications 目录
        let appsDir = home.appendingPathComponent("Applications", isDirectory: true)
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)

        func makeAppBundle(name: String, bundleID: String) throws -> URL {
            let appURL = appsDir.appendingPathComponent("\(name).app", isDirectory: true)
            let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleDisplayName": name,
                "CFBundleIdentifier": bundleID,
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            return appURL
        }

        _ = try makeAppBundle(name: "DemoTool", bundleID: "com.example.demotool")
        _ = try makeAppBundle(name: "PrismKit", bundleID: "io.github.lingcore.winshun")
        _ = try makeAppBundle(name: "AppleHelper", bundleID: "com.apple.helper")
        try fm.createSymbolicLink(
            atPath: appsDir.appendingPathComponent("Linked.app").path,
            withDestinationPath: "/Applications/Safari.app"
        )

        let scannedApps = FastAppEnumerator.scan(appDirectories: [appsDir], homeDirectory: home)
        #expect(scannedApps.count == 1)
        #expect(scannedApps[0].name == "DemoTool")
        #expect(scannedApps[0].bundleID == "com.example.demotool")

        // 构造临时 Downloads 目录测试 FastInstallerScanner
        let downloadsDir = home.appendingPathComponent("Downloads", isDirectory: true)
        let dmg = downloadsDir.appendingPathComponent("AppInstaller.dmg")
        let nestedXip = downloadsDir.appendingPathComponent("Sub/Xcode.xip")
        let ignoredPkg = downloadsDir.appendingPathComponent("KeepMe.pkg")
        let txt = downloadsDir.appendingPathComponent("readme.txt")
        try writeSizedFile(at: dmg, bytes: 4096)
        try writeSizedFile(at: nestedXip, bytes: 8192)
        try writeSizedFile(at: ignoredPkg, bytes: 2048)
        try writeSizedFile(at: txt, bytes: 512)

        let roots = [FastInstallerScanner.ScanRoot(url: downloadsDir, label: "Downloads")]
        let foundInstallers = await FastInstallerScanner.scan(
            roots: roots,
            whitelistPatterns: ["~/Downloads/KeepMe.pkg"],
            homeDirectory: home
        )
        #expect(foundInstallers.count == 2)
        #expect(foundInstallers[0].name == "Xcode.xip")
        #expect(foundInstallers[0].estimatedBytes == 8192)
        #expect(foundInstallers[1].name == "AppInstaller.dmg")
    }

    @Test("CleanerController 分槽状态隔离与安全确认策略")
    @MainActor
    func cleanerControllerSlotIsolationAndConfirmPolicy() {
        let controller = CleanerController.shared
        #expect(controller.sidebarSelection == .smartScan || controller.sidebarSelection != .smartScan)
        #expect(!controller.needsExplicitConfirm(mode: .trash, includesTrashItems: false))
        #expect(controller.needsExplicitConfirm(mode: .trash, includesTrashItems: true))
        #expect(controller.needsExplicitConfirm(mode: .permanent, includesTrashItems: false))

        controller.phase = .scanning
        #expect(controller.isCleanBusy)
        #expect(!controller.isDevCacheBusy)
        #expect(!controller.isInstallerBusy)
        #expect(!controller.isAnalyzeBusy)
        #expect(!controller.isPurgeBusy)
        #expect(!controller.isSlimBusy)
        controller.phase = .idle

        controller.devCachePhase = .scanning
        #expect(controller.isDevCacheBusy)
        #expect(!controller.isCleanBusy)
        #expect(!controller.isInstallerBusy)
        controller.devCachePhase = .idle
    }

    @Test("DevCacheScanner 识别多语言缓存、尊重环境变量与白名单并跳过工具链")
    func devCacheScannerDetectsLanguagesRespectsWhitelistAndSkipsToolchains() async throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        // 1. Rust（通过自定义 CARGO_HOME 验证环境变量解析，同时构造默认 ~/.cargo/bin 与 ~/.rustup/toolchains 验证绝不误扫）
        let customCargo = home.appendingPathComponent("custom-cargo", isDirectory: true)
        let rustRegistryCache = customCargo.appendingPathComponent("registry/cache", isDirectory: true)
        let rustRegistrySrc = customCargo.appendingPathComponent("registry/src", isDirectory: true)
        let rustProtectedBin = home.appendingPathComponent(".cargo/bin/rustc", isDirectory: false)
        let rustProtectedToolchain = home.appendingPathComponent(".rustup/toolchains/stable/bin/cargo", isDirectory: false)
        try writeSizedFile(at: rustRegistryCache.appendingPathComponent("serde-1.0.crate"), bytes: 4096)
        try writeSizedFile(at: rustRegistrySrc.appendingPathComponent("serde/lib.rs"), bytes: 2048)
        try writeSizedFile(at: rustProtectedBin, bytes: 8192)
        try writeSizedFile(at: rustProtectedToolchain, bytes: 8192)

        // 2. Go（编译缓存 + 模块缓存 + 受保护的 ~/go/bin）
        let goBuild = home.appendingPathComponent("Library/Caches/go-build", isDirectory: true)
        let goMod = home.appendingPathComponent("go/pkg/mod", isDirectory: true)
        let goProtectedBin = home.appendingPathComponent("go/bin/gopls", isDirectory: false)
        try writeSizedFile(at: goBuild.appendingPathComponent("00/obj.a"), bytes: 4096)
        try writeSizedFile(at: goMod.appendingPathComponent("github.com/demo/pkg@v1.0.0/go.mod"), bytes: 4096)
        try writeSizedFile(at: goProtectedBin, bytes: 4096)

        // 3. Node.js + Python（仅 cache/artifacts，绝不触碰 virtualenvs）+ SwiftPM
        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        let pnpmStore = home.appendingPathComponent("Library/pnpm/store", isDirectory: true)
        let uvCache = home.appendingPathComponent(".cache/uv", isDirectory: true)
        let poetryCache = home.appendingPathComponent("Library/Caches/pypoetry/cache", isDirectory: true)
        let poetryVenv = home.appendingPathComponent("Library/Caches/pypoetry/virtualenvs/demo/bin/python", isDirectory: false)
        let swiftPMCache = home.appendingPathComponent("Library/Caches/org.swift.swiftpm", isDirectory: true)
        try writeSizedFile(at: npmCache.appendingPathComponent("_cacache/index.json"), bytes: 4096)
        try writeSizedFile(at: pnpmStore.appendingPathComponent("v3/files/pkg.tgz"), bytes: 4096)
        try writeSizedFile(at: uvCache.appendingPathComponent("wheels/pkg.whl"), bytes: 4096)
        try writeSizedFile(at: poetryCache.appendingPathComponent("cache.db"), bytes: 2048)
        try writeSizedFile(at: poetryVenv, bytes: 8192)
        try writeSizedFile(at: swiftPMCache.appendingPathComponent("repositories/demo"), bytes: 4096)

        // 4. 白名单保护 Gradle 缓存，应自动跳过
        let gradleCache = home.appendingPathComponent(".gradle/caches", isDirectory: true)
        try writeSizedFile(at: gradleCache.appendingPathComponent("modules-2/demo.jar"), bytes: 4096)

        let discovered = await DevCacheScanner.scan(
            homeDirectory: home,
            environment: ["CARGO_HOME": customCargo.path],
            whitelistPatterns: ["~/.gradle/caches/*"]
        )

        let byPath = Dictionary(uniqueKeysWithValues: discovered.map { ($0.path, $0) })
        let stdCargoCache = CleanerByteCalculator.standardizedPath(rustRegistryCache.path)
        let stdCargoSrc = CleanerByteCalculator.standardizedPath(rustRegistrySrc.path)
        let stdGoBuild = CleanerByteCalculator.standardizedPath(goBuild.path)
        let stdGoMod = CleanerByteCalculator.standardizedPath(goMod.path)
        let stdNpm = CleanerByteCalculator.standardizedPath(npmCache.path)
        let stdPnpm = CleanerByteCalculator.standardizedPath(pnpmStore.path)
        let stdUv = CleanerByteCalculator.standardizedPath(uvCache.path)
        let stdPoetry = CleanerByteCalculator.standardizedPath(poetryCache.path)
        let stdSwiftPM = CleanerByteCalculator.standardizedPath(swiftPMCache.path)

        #expect(byPath[stdCargoCache]?.ecosystem == .rust)
        #expect(byPath[stdCargoCache]?.recommendation == .recommended)
        #expect(byPath[stdCargoSrc]?.ecosystem == .rust)
        #expect(byPath[stdCargoSrc]?.recommendation == .optional)

        #expect(byPath[stdGoBuild]?.ecosystem == .go)
        #expect(byPath[stdGoBuild]?.recommendation == .recommended)
        #expect(byPath[stdGoMod]?.ecosystem == .go)
        #expect(byPath[stdGoMod]?.recommendation == .optional)

        #expect(byPath[stdNpm]?.ecosystem == .nodejs)
        #expect(byPath[stdPnpm]?.recommendation == .optional)
        #expect(byPath[stdUv]?.ecosystem == .python)
        #expect(byPath[stdPoetry]?.ecosystem == .python)
        #expect(byPath[stdSwiftPM]?.ecosystem == .swift)

        // 白名单命中项与工具链/二进制/虚拟环境绝对不能出现
        let gradleStd = CleanerByteCalculator.standardizedPath(gradleCache.path)
        #expect(byPath[gradleStd] == nil)
        #expect(!discovered.contains { item in
            item.path.contains(".cargo/bin")
                || item.path.contains(".rustup/toolchains")
                || item.path.contains("go/bin")
                || item.path.contains("pypoetry/virtualenvs")
        })

        let summaries = DevCacheScanner.summarizeByEcosystem(discovered)
        #expect(summaries.contains { $0.ecosystem == .rust && $0.items.count == 2 })
        #expect(summaries.contains { $0.ecosystem == .go && $0.items.count == 2 })
    }

    @Test("FastFileRemover 永久删除 Go 只读 0555/0444 模块缓存目录")
    func fastFileRemoverDeletesReadOnlyGoModCache() async throws {
        let home = try makeTempHome()
        let fm = FileManager.default
        let modRoot = home.appendingPathComponent("go/pkg/mod", isDirectory: true)
        let vendorLayer = modRoot.appendingPathComponent("github.com", isDirectory: true)
        let orgLayer = vendorLayer.appendingPathComponent("demo", isDirectory: true)
        let pkgLayer = orgLayer.appendingPathComponent("pkg@v1.0.0", isDirectory: true)
        let fileURL = pkgLayer.appendingPathComponent("go.mod", isDirectory: false)
        defer {
            for url in [modRoot, vendorLayer, orgLayer, pkgLayer, fileURL] {
                _ = Darwin.chmod(url.path, 0o700)
            }
            _ = Darwin.chmod(home.path, 0o700)
            try? fm.removeItem(at: home)
        }

        // 构造含多层只读目录（其中 github.com 为仅含子目录的 0555 层）与 0444 文件的 Go 模块缓存结构
        try writeSizedFile(at: fileURL, bytes: 1024)

        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: fileURL.path)
        for dirURL in [pkgLayer, orgLayer, vendorLayer, modRoot] {
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dirURL.path)
        }

        let item = MolePreviewItem(
            id: modRoot.path,
            section: "Go",
            title: "Go 模块缓存",
            path: modRoot.path,
            sizeText: "4 KB",
            estimatedBytes: 4096
        )

        let report = await FastFileRemover.removeSelectedItems(
            [item],
            homeDirectory: home,
            mode: .permanent
        )

        #expect(report.failedItems.isEmpty)
        #expect(report.removedItems == 1)
        #expect(report.succeededIDs == Set([modRoot.path]))
        #expect(!fm.fileExists(atPath: modRoot.path))
    }

    @Test("ProjectArtifactScanner 识别 Rust target、隐藏 Worktree、CACHEDIR.TAG 及安全护栏")
    func projectArtifactScannerFindsRustTargetsWorktreesAndHonorsSafetyGuards() async throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let projects = home.appendingPathComponent("Projects", isDirectory: true)

        // 1. 主仓库 Rust target（含 multi-target desktop/CACHEDIR.TAG）
        let peko = projects.appendingPathComponent("Peko", isDirectory: true)
        try writeSizedFile(at: peko.appendingPathComponent("Cargo.toml"), bytes: 64)
        let pekoTarget = peko.appendingPathComponent("target", isDirectory: true)
        try writeSizedFile(at: pekoTarget.appendingPathComponent("desktop/debug/peko"), bytes: 8192)
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8)
            .write(to: pekoTarget.appendingPathComponent("desktop/CACHEDIR.TAG"))

        // 2. 隐藏 .cindy-worktrees 内的 Rust target，应标记 isWorktree 且命名为 "Peko / merry-mendel"
        let cindyWT = peko.appendingPathComponent(".cindy-worktrees/merry-mendel", isDirectory: true)
        try writeSizedFile(at: cindyWT.appendingPathComponent("Cargo.toml"), bytes: 64)
        try writeSizedFile(at: cindyWT.appendingPathComponent(".git"), bytes: 48)
        let cindyTarget = cindyWT.appendingPathComponent("target", isDirectory: true)
        try writeSizedFile(at: cindyTarget.appendingPathComponent("mobile/release/lib.rlib"), bytes: 4096)

        // 3. 通过主仓库 .git/worktrees/*/gitdir 引用的外部 Worktree（仅通过 projects 扫描也应自动追踪到 ~/ext-wt/peko-fix）
        let extWT = home.appendingPathComponent("ext-wt/peko-fix", isDirectory: true)
        try writeSizedFile(at: extWT.appendingPathComponent("Cargo.toml"), bytes: 64)
        let extTarget = extWT.appendingPathComponent("target", isDirectory: true)
        try writeSizedFile(at: extTarget.appendingPathComponent("debug/app"), bytes: 4096)
        let extGitFile = extWT.appendingPathComponent(".git")
        try Data("gitdir: \(peko.path)/.git/worktrees/peko-fix\n".utf8).write(to: extGitFile)
        let adminDir = peko.appendingPathComponent(".git/worktrees/peko-fix", isDirectory: true)
        try FileManager.default.createDirectory(at: adminDir, withIntermediateDirectories: true)
        try Data("\(extGitFile.path)\n".utf8).write(to: adminDir.appendingPathComponent("gitdir"))

        // 4. 无同级 Cargo.toml 的独立共享 target（凭借 CACHEDIR.TAG + .rustc_info.json 识别）
        let sharedTarget = projects.appendingPathComponent("shared-cargo-target", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedTarget, withIntermediateDirectories: true)
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8)
            .write(to: sharedTarget.appendingPathComponent("CACHEDIR.TAG"))
        try writeSizedFile(at: sharedTarget.appendingPathComponent(".rustc_info.json"), bytes: 256)
        try writeSizedFile(at: sharedTarget.appendingPathComponent("debug/deps/lib.rlib"), bytes: 4096)

        // 5. SwiftPM .build 与 Node node_modules（且 node_modules 内含子包 dist，应剪枝不重复报告）
        let swiftApp = projects.appendingPathComponent("SwiftApp", isDirectory: true)
        try writeSizedFile(at: swiftApp.appendingPathComponent("Package.swift"), bytes: 64)
        let swiftBuild = swiftApp.appendingPathComponent(".build", isDirectory: true)
        try writeSizedFile(at: swiftBuild.appendingPathComponent("arm64/debug/App.o"), bytes: 4096)

        let webApp = projects.appendingPathComponent("WebApp", isDirectory: true)
        try writeSizedFile(at: webApp.appendingPathComponent("package.json"), bytes: 64)
        let nodeModules = webApp.appendingPathComponent("node_modules", isDirectory: true)
        try writeSizedFile(at: nodeModules.appendingPathComponent("pkg/package.json"), bytes: 64)
        try writeSizedFile(at: nodeModules.appendingPathComponent("pkg/dist/index.js"), bytes: 4096)

        // 6. 安全护栏负例：
        // (a) Rust deploy/*-keypair.json（Anchor/Solana 密钥保护）
        let solana = projects.appendingPathComponent("SolanaApp", isDirectory: true)
        try writeSizedFile(at: solana.appendingPathComponent("Cargo.toml"), bytes: 64)
        try writeSizedFile(at: solana.appendingPathComponent("target/deploy/program-keypair.json"), bytes: 512)
        try writeSizedFile(at: solana.appendingPathComponent("target/debug/sol"), bytes: 4096)

        // (b) 无任何项目标记文件的普通 target 文件夹，不应被误判
        let miscTarget = projects.appendingPathComponent("MiscDocs/target", isDirectory: true)
        try writeSizedFile(at: miscTarget.appendingPathComponent("notes.bin"), bytes: 4096)

        // (c) 产物顶层直接含 authored manifest（如 build/Cargo.toml），应跳过
        let authoredBuild = projects.appendingPathComponent("BrokenGrad/build", isDirectory: true)
        try writeSizedFile(at: projects.appendingPathComponent("BrokenGrad/build.gradle"), bytes: 64)
        try writeSizedFile(at: authoredBuild.appendingPathComponent("Cargo.toml"), bytes: 64)
        try writeSizedFile(at: authoredBuild.appendingPathComponent("output.jar"), bytes: 4096)

        // (d) 白名单排除项目
        let whitelisted = projects.appendingPathComponent("WhitelistedCrate", isDirectory: true)
        try writeSizedFile(at: whitelisted.appendingPathComponent("Cargo.toml"), bytes: 64)
        let whitelistedTarget = whitelisted.appendingPathComponent("target", isDirectory: true)
        try writeSizedFile(at: whitelistedTarget.appendingPathComponent("debug/bin"), bytes: 4096)

        let items = await ProjectArtifactScanner.scan(
            roots: [projects.path],
            homeDirectory: home,
            whitelistPatterns: ["~/Projects/WhitelistedCrate/target"],
            minBytes: 1
        )

        let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0) })

        let stdPekoTarget = CleanerByteCalculator.standardizedPath(pekoTarget.path)
        let stdCindyTarget = CleanerByteCalculator.standardizedPath(cindyTarget.path)
        let stdExtTarget = CleanerByteCalculator.standardizedPath(extTarget.path)
        let stdSharedTarget = CleanerByteCalculator.standardizedPath(sharedTarget.path)
        let stdSwiftBuild = CleanerByteCalculator.standardizedPath(swiftBuild.path)
        let stdNodeModules = CleanerByteCalculator.standardizedPath(nodeModules.path)

        #expect(byPath[stdPekoTarget]?.ecosystem == .rust)
        #expect(byPath[stdPekoTarget]?.projectName == "Peko")
        #expect(byPath[stdPekoTarget]?.isWorktree == false)

        #expect(byPath[stdCindyTarget]?.ecosystem == .rust)
        #expect(byPath[stdCindyTarget]?.projectName == "Peko / merry-mendel")
        #expect(byPath[stdCindyTarget]?.isWorktree == true)

        #expect(byPath[stdExtTarget]?.ecosystem == .rust)
        #expect(byPath[stdExtTarget]?.isWorktree == true)

        #expect(byPath[stdSharedTarget]?.ecosystem == .rust)
        #expect(byPath[stdSwiftBuild]?.ecosystem == .swift)
        #expect(byPath[stdNodeModules]?.ecosystem == .nodejs)

        // node_modules 内部嵌套 dist 不可重复出现
        #expect(!items.contains { $0.path.contains("/node_modules/pkg/dist") })
        // 4 个负例均必须被过滤
        #expect(byPath[CleanerByteCalculator.standardizedPath(solana.appendingPathComponent("target").path)] == nil)
        #expect(byPath[CleanerByteCalculator.standardizedPath(miscTarget.path)] == nil)
        #expect(byPath[CleanerByteCalculator.standardizedPath(authoredBuild.path)] == nil)
        #expect(byPath[CleanerByteCalculator.standardizedPath(whitelistedTarget.path)] == nil)
    }

    // MARK: - 卸载残留 / Worktree / 聊天清理 / 大文件 / 路径用途查询

    private func writeMockAppBundle(
        in appDir: URL,
        appName: String,
        bundleID: String
    ) throws {
        let contents = appDir
            .appendingPathComponent("\(appName).app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": appName,
            "CFBundleDisplayName": appName,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    private func runGitCommand(_ args: [String], in repoPath: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "commit.gpgsign=false"] + args
        process.currentDirectoryURL = URL(fileURLWithPath: repoPath)
        var env = ProcessInfo.processInfo.environment
        env["GIT_AUTHOR_NAME"] = "PrismKit Test"
        env["GIT_AUTHOR_EMAIL"] = "test@prismkit.local"
        env["GIT_COMMITTER_NAME"] = "PrismKit Test"
        env["GIT_COMMITTER_EMAIL"] = "test@prismkit.local"
        env["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: out, as: UTF8.self)
        #expect(process.terminationStatus == 0, "git \(args.joined(separator: " ")) failed: \(output)")
        return output
    }

    @Test("已卸载软件残留扫描：检出孤立残留、保护跨 ID 现存软件且支持卸载级 .plist 清理")
    func appLeftoverScannerDetectsOrphanedAppsAndProtectsInstalledAndSystem() async throws {
        let home = try makeCanonicalTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let appsDir = home.appendingPathComponent("Applications", isDirectory: true)
        try writeMockAppBundle(in: appsDir, appName: "iMe", bundleID: "com.iMe.iMe")
        try writeMockAppBundle(in: appsDir, appName: "Peko", bundleID: "org.peko.desktop")

        let lib = home.appendingPathComponent("Library", isDirectory: true)
        let imeGroup = lib.appendingPathComponent("Group Containers/99LS6VV75W.ru.keepcoder.degen/cache.bin")
        let pekoSupport = lib.appendingPathComponent("Application Support/org.peko.Peko/state.db")
        let applePlist = lib.appendingPathComponent("Preferences/com.apple.finder.plist")
        let prismkitSupport = lib.appendingPathComponent("Application Support/PrismKit/db")
        try writeSizedFile(at: imeGroup, bytes: 1024)
        try writeSizedFile(at: pekoSupport, bytes: 1024)
        try writeSizedFile(at: applePlist, bytes: 256)
        try writeSizedFile(at: prismkitSupport, bytes: 256)

        let cindySupport = lib.appendingPathComponent("Application Support/Cindy Eval Lab/eval.bin")
        let cindyPlist = lib.appendingPathComponent("Preferences/com.xd.cindycn.plist")
        let cindyDot = home.appendingPathComponent(".cindy/config.json")
        let cindyCfg = home.appendingPathComponent(".config/cindy-acp/state.json")
        try writeSizedFile(at: cindySupport, bytes: 2048)
        try writeSizedFile(at: cindyPlist, bytes: 512)
        try writeSizedFile(at: cindyDot, bytes: 256)
        try writeSizedFile(at: cindyCfg, bytes: 256)

        let groups = await AppLeftoverScanner.scan(
            homeDirectory: home,
            appDirectories: [appsDir],
            includeRunningWorkspaceApps: false
        )

        let allPaths = Set(groups.flatMap { $0.items.map(\.path) })
        let stdCindySupport = CleanerByteCalculator.standardizedPath(lib.appendingPathComponent("Application Support/Cindy Eval Lab").path)
        let stdCindyPlist = CleanerByteCalculator.standardizedPath(cindyPlist.path)
        let stdCindyDot = CleanerByteCalculator.standardizedPath(home.appendingPathComponent(".cindy").path)
        let stdCindyCfg = CleanerByteCalculator.standardizedPath(home.appendingPathComponent(".config/cindy-acp").path)

        #expect(allPaths.contains(stdCindySupport))
        #expect(allPaths.contains(stdCindyPlist))
        #expect(allPaths.contains(stdCindyDot))
        #expect(allPaths.contains(stdCindyCfg))

        #expect(!allPaths.contains(CleanerByteCalculator.standardizedPath(lib.appendingPathComponent("Group Containers/99LS6VV75W.ru.keepcoder.degen").path)))
        #expect(!allPaths.contains(CleanerByteCalculator.standardizedPath(lib.appendingPathComponent("Application Support/org.peko.Peko").path)))
        #expect(!allPaths.contains(CleanerByteCalculator.standardizedPath(applePlist.path)))
        #expect(!allPaths.contains(CleanerByteCalculator.standardizedPath(lib.appendingPathComponent("Application Support/PrismKit").path)))

        // 标准缓存策略必须拒删 .plist，卸载残留策略可安全移除非 Apple .plist
        #expect(!MoleSelectedPathGuard.isSafeSelectedPath(stdCindyPlist, homeDirectory: home))
        #expect(MoleSelectedPathGuard.isSafeUninstallPath(stdCindyPlist, homeDirectory: home))
        #expect(!MoleSelectedPathGuard.isSafeUninstallPath(CleanerByteCalculator.standardizedPath(applePlist.path), homeDirectory: home))

        let report = await FastFileRemover.removeSelectedItems(
            [
                MolePreviewItem(
                    id: stdCindyPlist,
                    section: "leftover",
                    title: "com.xd.cindycn.plist",
                    path: stdCindyPlist,
                    sizeText: "512 B",
                    estimatedBytes: 512
                ),
            ],
            homeDirectory: home,
            mode: .permanent,
            policy: .uninstallOrLeftover
        )
        #expect(report.succeededIDs.contains(stdCindyPlist))
        #expect(!FileManager.default.fileExists(atPath: stdCindyPlist))
    }

    @Test("Git Worktree 扫描：准确分级已合并干净、已合并有改动、未合并提交与失效登记并支持 prune")
    func gitWorktreeScannerClassifiesMergedDirtyUnmergedAndPrunable() async throws {
        let home = try makeCanonicalTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let projects = home.appendingPathComponent("Projects", isDirectory: true)
        let repoDir = projects.appendingPathComponent("DemoRepo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)

        _ = try runGitCommand(["init", "-b", "main"], in: repoDir.path)
        try writeSizedFile(at: repoDir.appendingPathComponent("README.md"), bytes: 64)
        _ = try runGitCommand(["add", "."], in: repoDir.path)
        _ = try runGitCommand(["commit", "-m", "init"], in: repoDir.path)

        let wtRoot = home.appendingPathComponent(".t3/worktrees/DemoRepo", isDirectory: true)
        let cleanWt = wtRoot.appendingPathComponent("wt-clean", isDirectory: true)
        let dirtyWt = wtRoot.appendingPathComponent("wt-dirty", isDirectory: true)
        let unmergedWt = wtRoot.appendingPathComponent("wt-unmerged", isDirectory: true)
        let prunableWt = wtRoot.appendingPathComponent("wt-prunable", isDirectory: true)

        _ = try runGitCommand(["worktree", "add", "-b", "feat/clean", cleanWt.path, "main"], in: repoDir.path)
        _ = try runGitCommand(["worktree", "add", "-b", "feat/dirty", dirtyWt.path, "main"], in: repoDir.path)
        try writeSizedFile(at: dirtyWt.appendingPathComponent("scratch.txt"), bytes: 128)

        _ = try runGitCommand(["worktree", "add", "-b", "feat/unmerged", unmergedWt.path, "main"], in: repoDir.path)
        try writeSizedFile(at: unmergedWt.appendingPathComponent("feature.swift"), bytes: 128)
        _ = try runGitCommand(["add", "."], in: unmergedWt.path)
        _ = try runGitCommand(["commit", "-m", "unmerged feature"], in: unmergedWt.path)

        _ = try runGitCommand(["worktree", "add", "-b", "feat/prunable", prunableWt.path, "main"], in: repoDir.path)
        try FileManager.default.removeItem(at: prunableWt)

        let items = await GitWorktreeScanner.scan(
            roots: [projects.path],
            extraWorktreeContainers: [home.appendingPathComponent(".t3/worktrees").path],
            homeDirectory: home
        )

        let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.worktreePath, $0) })
        let stdClean = CleanerByteCalculator.standardizedPath(cleanWt.path)
        let stdDirty = CleanerByteCalculator.standardizedPath(dirtyWt.path)
        let stdUnmerged = CleanerByteCalculator.standardizedPath(unmergedWt.path)
        let stdPrunable = CleanerByteCalculator.standardizedPath(prunableWt.path)

        #expect(byPath[stdClean]?.status == .mergedAndClean)
        #expect(byPath[stdClean]?.isSafeToRemove == true)
        #expect(byPath[stdDirty]?.status == .mergedWithChanges)
        #expect(byPath[stdDirty]?.dirtyFileCount == 1)
        #expect(byPath[stdDirty]?.isSafeToRemove == false)
        #expect(byPath[stdUnmerged]?.status == .unmerged)
        #expect((byPath[stdUnmerged]?.aheadCommitCount ?? 0) >= 1)
        #expect(byPath[stdPrunable]?.status == .prunable)
        #expect(byPath[stdPrunable]?.isSafeToRemove == true)

        await GitWorktreeScanner.pruneWorktrees(in: [CleanerByteCalculator.standardizedPath(repoDir.path)])
        let listAfterPrune = try runGitCommand(["worktree", "list", "--porcelain"], in: repoDir.path)
        #expect(!listAfterPrune.contains("wt-prunable"))
    }

    @Test("聊天清理扫描：检出微信/QQ/iMe 缓存与媒体且绝不触碰消息库与账号密钥")
    func chatAppCleanerScannerFindsCachesAndProtectsDatabases() async throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let wechatAcc = home.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_test1", isDirectory: true)
        try writeSizedFile(at: wechatAcc.appendingPathComponent("cache/c1.dat"), bytes: 4096)
        try writeSizedFile(at: wechatAcc.appendingPathComponent("temp/t1.tmp"), bytes: 4096)
        try writeSizedFile(at: wechatAcc.appendingPathComponent("msg/attach/a1.pdf"), bytes: 8192)
        try writeSizedFile(at: wechatAcc.appendingPathComponent("db_storage/message.db"), bytes: 16384)

        let qqData = home.appendingPathComponent("Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ/nt_acc/nt_qq", isDirectory: true)
        try writeSizedFile(at: qqData.appendingPathComponent("nt_data/Pic/Thumb/img.jpg"), bytes: 4096)
        try writeSizedFile(at: qqData.appendingPathComponent("nt_db/nt_msg.db"), bytes: 16384)

        let imeTdata = home.appendingPathComponent("Library/Application Support/iMe Desktop/tdata", isDirectory: true)
        try writeSizedFile(at: imeTdata.appendingPathComponent("user_data/cache/sticker.tgs"), bytes: 4096)
        try writeSizedFile(at: imeTdata.appendingPathComponent("key_datas"), bytes: 4096)

        let result = await ChatAppCleanerScanner.scan(homeDirectory: home)
        let paths = Set(result.items.map(\.path))

        #expect(paths.contains(CleanerByteCalculator.standardizedPath(wechatAcc.appendingPathComponent("cache").path)))
        #expect(paths.contains(CleanerByteCalculator.standardizedPath(wechatAcc.appendingPathComponent("temp").path)))
        #expect(paths.contains(CleanerByteCalculator.standardizedPath(wechatAcc.appendingPathComponent("msg/attach").path)))
        #expect(paths.contains(CleanerByteCalculator.standardizedPath(qqData.appendingPathComponent("nt_data/Pic").path)))
        #expect(paths.contains(CleanerByteCalculator.standardizedPath(imeTdata.appendingPathComponent("user_data/cache").path)))

        for scannedPath in paths {
            #expect(!scannedPath.contains("db_storage"))
            #expect(!scannedPath.contains("nt_db"))
            #expect(!scannedPath.hasSuffix("/key_datas"))
        }
    }

    @Test("大文件扫描与安全守卫：仅返回超阈值用户文件并跳过构建/系统目录")
    func largeFileScannerFiltersThresholdAndExplicitFileGuard() async throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let bigMovie = home.appendingPathComponent("Movies/capture.mp4")
        let bigDmg = home.appendingPathComponent("Downloads/installer.dmg")
        let smallTxt = home.appendingPathComponent("Downloads/notes.txt")
        let rustTargetBin = home.appendingPathComponent("Projects/App/target/release/app_bin")
        let libCache = home.appendingPathComponent("Library/Caches/huge.cache")

        try writeSizedFile(at: bigMovie, bytes: 4096)
        try writeSizedFile(at: bigDmg, bytes: 8192)
        try writeSizedFile(at: smallTxt, bytes: 512)
        try writeSizedFile(at: rustTargetBin, bytes: 16384)
        try writeSizedFile(at: libCache, bytes: 16384)

        let items = await LargeFileScanner.scan(
            homeDirectory: home,
            thresholdBytes: 2048
        )

        let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0) })
        let stdMovie = CleanerByteCalculator.standardizedPath(bigMovie.path)
        let stdDmg = CleanerByteCalculator.standardizedPath(bigDmg.path)

        #expect(byPath.count == 2)
        #expect(byPath[stdMovie]?.category == .video)
        #expect(byPath[stdDmg]?.category == .archive)
        #expect(byPath[CleanerByteCalculator.standardizedPath(smallTxt.path)] == nil)
        #expect(byPath[CleanerByteCalculator.standardizedPath(rustTargetBin.path)] == nil)
        #expect(byPath[CleanerByteCalculator.standardizedPath(libCache.path)] == nil)

        #expect(MoleSelectedPathGuard.isSafeExplicitUserFilePath(stdMovie, homeDirectory: home))
        #expect(!MoleSelectedPathGuard.isSafeExplicitUserFilePath(CleanerByteCalculator.standardizedPath(home.appendingPathComponent("Downloads").path), homeDirectory: home))
        #expect(!MoleSelectedPathGuard.isSafeExplicitUserFilePath(CleanerByteCalculator.standardizedPath(home.appendingPathComponent(".ssh/id_rsa").path), homeDirectory: home))
        #expect(!MoleSelectedPathGuard.isSafeExplicitUserFilePath(CleanerByteCalculator.standardizedPath(libCache.path), homeDirectory: home))
    }

    @Test("路径用途解释器：准确解释 Rust/微信/卸载残留并自动脱敏用户名")
    func cleanerPathKnowledgeBaseExplainsAndRedactsHome() throws {
        let home = try makeCanonicalTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let targetPath = home.appendingPathComponent("Projects/MyCrate/target", isDirectory: true).path
        let rustExp = CleanerPathKnowledgeBase.explain(
            CleanerPathInspectTarget(
                title: "MyCrate / target",
                path: targetPath,
                sizeText: "1.2 GB",
                categoryHint: "Rust · target",
                contextSummary: nil
            ),
            homeDirectory: home
        )
        #expect(rustExp.verdict == .optional)
        #expect(rustExp.displayPath == "~/Projects/MyCrate/target")
        #expect(!rustExp.displayPath.contains(home.lastPathComponent))
        #expect(!rustExp.searchQuery.contains(home.lastPathComponent))
        #expect(!rustExp.aiPrompt.contains(home.lastPathComponent))

        let cargoCacheExp = CleanerPathKnowledgeBase.explain(
            CleanerPathInspectTarget(
                title: "Cargo Cache",
                path: home.appendingPathComponent(".cargo/registry/cache").path,
                sizeText: "200 MB",
                categoryHint: "Rust",
                contextSummary: nil
            ),
            homeDirectory: home
        )
        #expect(cargoCacheExp.verdict == .safe)

        let wechatExp = CleanerPathKnowledgeBase.explain(
            CleanerPathInspectTarget(
                title: "WeChat Cache",
                path: home.appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/acc/cache").path,
                sizeText: "500 MB",
                categoryHint: "微信 · 缓存与临时",
                contextSummary: nil
            ),
            homeDirectory: home
        )
        #expect(wechatExp.verdict == .safe)

        let leftoverExp = CleanerPathKnowledgeBase.explain(
            CleanerPathInspectTarget(
                title: "com.xd.cindycn.plist",
                path: home.appendingPathComponent("Library/Preferences/com.xd.cindycn.plist").path,
                sizeText: "4 KB",
                categoryHint: "Cindy · 偏好配置 (.plist)",
                contextSummary: "卸载残留检测命中，未匹配到本机现存应用的独立文件或目录"
            ),
            homeDirectory: home
        )
        #expect(leftoverExp.verdict == .optional)
        #expect(leftoverExp.searchQuery.contains("com.xd.cindycn.plist"))
    }

    @Test("应用升级跳转卸载：Mole 门槛、Cask 匹配优先级、延迟选中与回退路由")
    @MainActor
    func uninstallRoutingFromAppUpdateHandlesCaskFormulaMissingAndDeferredLoad() async throws {
        // 1. Uninstall 模块任何页签都不再被 Mole 引导页拦截
        #expect(!CleanerWindowView.selectionRequiresMole(.module(.uninstall), uninstallTab: .installed))
        #expect(!CleanerWindowView.selectionRequiresMole(.module(.uninstall), uninstallTab: .homebrew))
        #expect(!CleanerWindowView.selectionRequiresMole(.module(.uninstall), uninstallTab: .leftovers))
        #expect(CleanerWindowView.selectionRequiresMole(.module(.clean), uninstallTab: .installed))

        // 2. matchInstalledApp 优先级：路径 > Bundle ID > .app 名 > 名称；Formula/缺失 Cask 返回 nil
        let apps = [
            MoleInstalledApp(name: "PathApp", bundleID: "com.other.path", source: "Homebrew", uninstallName: "PathApp", path: "/Applications/Exact.app", sizeText: "10 MB"),
            MoleInstalledApp(name: "BundleApp", bundleID: "com.example.exact", source: "Homebrew", uninstallName: "BundleApp", path: "/Applications/Renamed.app", sizeText: "10 MB"),
            MoleInstalledApp(name: "LeafApp", bundleID: "unknown", source: "App", uninstallName: "LeafApp", path: "/Applications/TargetLeaf.app", sizeText: "10 MB"),
            MoleInstalledApp(name: "My Tool", bundleID: "unknown", source: "App", uninstallName: "My Tool", path: "/Applications/Other.app", sizeText: "10 MB"),
        ]
        let byPath = BrewUninstallTarget(
            name: "path-cask",
            displayName: "BundleApp",
            kind: .cask,
            isAppMissing: false,
            appPaths: ["/Applications/Exact.app"],
            appBundleNames: ["TargetLeaf.app"],
            bundleIDs: ["com.example.exact"]
        )
        #expect(CleanerController.matchInstalledApp(for: byPath, in: apps)?.path == "/Applications/Exact.app")

        let byBundle = BrewUninstallTarget(
            name: "bundle-cask",
            displayName: "Other",
            kind: .cask,
            isAppMissing: false,
            appPaths: [],
            appBundleNames: ["TargetLeaf.app"],
            bundleIDs: ["com.example.exact"]
        )
        #expect(CleanerController.matchInstalledApp(for: byBundle, in: apps)?.path == "/Applications/Renamed.app")

        let byLeaf = BrewUninstallTarget(
            name: "leaf-cask",
            displayName: "Other",
            kind: .cask,
            isAppMissing: false,
            appPaths: [],
            appBundleNames: ["targetleaf.app"],
            bundleIDs: []
        )
        #expect(CleanerController.matchInstalledApp(for: byLeaf, in: apps)?.path == "/Applications/TargetLeaf.app")

        let byCompactName = BrewUninstallTarget(
            name: "my-tool",
            displayName: "mytool",
            kind: .cask,
            isAppMissing: false,
            appPaths: [],
            appBundleNames: ["Nonexistent.app"],
            bundleIDs: []
        )
        #expect(CleanerController.matchInstalledApp(for: byCompactName, in: apps)?.path == "/Applications/Other.app")

        let formulaTarget = BrewUninstallTarget(name: "wireshark", displayName: "wireshark", kind: .formula, isAppMissing: false)
        let missingCaskTarget = BrewUninstallTarget(name: "mac-sai", displayName: "Mac Sai", kind: .cask, isAppMissing: true, appBundleNames: ["Mac Sai.app"])
        #expect(CleanerController.matchInstalledApp(for: formulaTarget, in: apps) == nil)
        #expect(CleanerController.matchInstalledApp(for: missingCaskTarget, in: apps) == nil)

        // 3. 路由测试：隔离实例 + Mock 执行器，不触发真实 brew/mo 写操作
        let mockRunner = BrewUninstallCommandRunner(
            inspectReverseDependents: { _, _, _ in [] },
            executeUninstall: { _, _, _, _ in AppUpdateCommandOutput(exitCode: 0, stdout: "", stderr: "") },
            cancel: { _ in },
            measureBytes: { _ in 1024 }
        )
        let cleaner = CleanerController(forTesting: true, brewUninstallRunner: mockRunner)
        let appUpdate = AppUpdateController(forTesting: true)
        let suiteName = "PrismKitRoutingTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let configStore = ConfigStore(defaults: defaults)

        let wiresharkPkg = BrewInstalledPackage(
            name: "wireshark",
            displayName: "wireshark",
            kind: .formula,
            installedVersion: "5.0.0",
            latestVersion: "5.0.1",
            outdated: true
        )
        let missingPkg = BrewInstalledPackage(
            name: "mac-sai",
            displayName: "Mac Sai",
            kind: .cask,
            installedVersion: "1.32.0",
            latestVersion: "1.33.1",
            outdated: true,
            appBundleNames: ["Mac Sai.app"],
            appPaths: []
        )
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
        appUpdate.brewAvailability = .available(path: "/opt/homebrew/bin/brew", version: "4.0.0")
        appUpdate.hasLoadedOnce = true
        appUpdate.brewInstalled = [wiresharkPkg, missingPkg, itermPkg]

        // 3a. Formula 直接进 Homebrew 页签并选中
        cleaner.openUninstall(forBrewTarget: formulaTarget, appUpdateController: appUpdate, configStore: configStore)
        #expect(cleaner.sidebarSelection == .module(.uninstall))
        #expect(cleaner.uninstallTab == .homebrew)
        #expect(cleaner.selectedBrewPackageForUninstall?.id == "formula:wireshark")
        cleaner.cancel(slot: .brewUninstallInspect)

        // 3b. 缺失 Cask 残留直接进 Homebrew 页签并选中
        cleaner.openUninstall(forBrewTarget: missingCaskTarget, appUpdateController: appUpdate, configStore: configStore)
        #expect(cleaner.uninstallTab == .homebrew)
        #expect(cleaner.selectedBrewPackageForUninstall?.id == "cask:mac-sai")
        cleaner.cancel(slot: .brewUninstallInspect)

        // 3c. 桌面 Cask + Mole 未安装 → 回退到 Homebrew 页签并选中
        cleaner.moleAvailability = .notFound
        cleaner.openUninstall(forBrewTarget: BrewUninstallTarget(package: itermPkg), appUpdateController: appUpdate, configStore: configStore)
        #expect(cleaner.uninstallTab == .homebrew)
        #expect(cleaner.selectedBrewPackageForUninstall?.id == "cask:iterm2")
        cleaner.cancel(slot: .brewUninstallInspect)

        // 3d. 桌面 Cask + Mole 已安装 + installedApps 已加载 → 进已安装应用并选中
        let itermApp = MoleInstalledApp(name: "iTerm2", bundleID: "com.googlecode.iterm2", source: "Homebrew", uninstallName: "iTerm", path: "/Applications/iTerm.app", sizeText: "50 MB")
        cleaner.moleAvailability = .available(path: "/usr/bin/true", version: "test")
        cleaner.installedApps = [itermApp]
        cleaner.openUninstall(forBrewTarget: BrewUninstallTarget(package: itermPkg), appUpdateController: appUpdate, configStore: configStore)
        #expect(cleaner.uninstallTab == .installed)
        #expect(cleaner.selectedAppForUninstall?.path == "/Applications/iTerm.app")
        cleaner.cancel(slot: .uninstallPlan)

        // 3e. 延迟加载：installedApps 尚未加载 → 先记录 pending，命中后选中；若最终未命中则回退 Homebrew
        cleaner.installedApps = []
        cleaner.selectedAppForUninstall = nil
        cleaner.openUninstall(forBrewTarget: BrewUninstallTarget(package: itermPkg), appUpdateController: appUpdate, configStore: configStore)
        cleaner.cancel(slot: .uninstallList)
        #expect(cleaner.uninstallTab == .installed)
        #expect(cleaner.pendingAppUninstallTarget?.packageID == "cask:iterm2")
        cleaner.installedApps = [itermApp]
        cleaner.resolvePendingAppUninstallTarget(isFinalPass: true, appUpdateController: appUpdate, configStore: configStore)
        #expect(cleaner.pendingAppUninstallTarget == nil)
        #expect(cleaner.selectedAppForUninstall?.path == "/Applications/iTerm.app")
        cleaner.cancel(slot: .uninstallPlan)

        cleaner.pendingAppUninstallTarget = BrewUninstallTarget(package: itermPkg)
        cleaner.installedApps = []
        cleaner.resolvePendingAppUninstallTarget(isFinalPass: true, appUpdateController: appUpdate, configStore: configStore)
        #expect(cleaner.pendingAppUninstallTarget == nil)
        #expect(cleaner.uninstallTab == .homebrew)
        #expect(cleaner.selectedBrewPackageForUninstall?.id == "cask:iterm2")
        cleaner.cancel(slot: .brewUninstallInspect)

        // 3f. Homebrew 列表尚未加载时记录 pendingBrewUninstallPackageID，刷新完成后自动选中
        let coldUpdate = AppUpdateController(forTesting: true)
        coldUpdate.hasLoadedOnce = false
        coldUpdate.isRefreshing = true
        cleaner.openUninstall(forBrewTarget: formulaTarget, appUpdateController: coldUpdate, configStore: configStore)
        #expect(cleaner.pendingBrewUninstallPackageID == "formula:wireshark")
        coldUpdate.brewInstalled = [wiresharkPkg]
        coldUpdate.hasLoadedOnce = true
        coldUpdate.isRefreshing = false
        cleaner.handleBrewPackagesRefreshed([wiresharkPkg], appUpdateController: coldUpdate, configStore: configStore)
        #expect(cleaner.pendingBrewUninstallPackageID == nil)
        #expect(cleaner.selectedBrewPackageForUninstall?.id == "formula:wireshark")
        cleaner.cancel(slot: .brewUninstallInspect)
    }

    @Test("原生 Homebrew 卸载闭环：检查反向依赖、两步确认、成功入库与失败保留")
    @MainActor
    func nativeHomebrewUninstallStateFlowAndHistoryRecording() async throws {
        let recordedArgs = Locked<[[String]]>([])
        let shouldFail = Locked<Bool>(false)
        let mockRunner = BrewUninstallCommandRunner(
            inspectReverseDependents: { _, formula, _ in
                formula == "wireshark" ? ["termshark"] : []
            },
            executeUninstall: { _, args, _, onLog in
                recordedArgs.update { $0.append(args) }
                onLog("Uninstalling \(args.last ?? "")...\n")
                if shouldFail.get() {
                    return AppUpdateCommandOutput(exitCode: 1, stdout: "", stderr: "Error: Refusing to uninstall wireshark\n")
                }
                return AppUpdateCommandOutput(exitCode: 0, stdout: "Removed\n", stderr: "")
            },
            cancel: { _ in },
            measureBytes: { _ in 42_000_000 }
        )

        let cleaner = CleanerController(forTesting: true, brewUninstallRunner: mockRunner)
        let appUpdate = AppUpdateController(forTesting: true)
        let suiteName = "PrismKitBrewUninstallTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let configStore = ConfigStore(defaults: defaults)

        let wiresharkPkg = BrewInstalledPackage(
            name: "wireshark",
            displayName: "wireshark",
            kind: .formula,
            installedVersion: "5.0.0",
            latestVersion: "5.0.1",
            outdated: true
        )
        appUpdate.brewAvailability = .available(path: "/opt/homebrew/bin/brew", version: "4.0.0")
        appUpdate.hasLoadedOnce = true
        appUpdate.brewInstalled = [wiresharkPkg]
        appUpdate.brewOutdated = [
            BrewOutdatedItem(name: "wireshark", kind: .formula, installedVersions: ["5.0.0"], currentVersion: "5.0.1")
        ]

        // 1. 选中并等待异步检查完成
        cleaner.selectBrewPackageForUninstall(wiresharkPkg, appUpdateController: appUpdate, configStore: configStore)
        for _ in 0..<50 where cleaner.brewUninstallInspecting {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let inspection = try #require(cleaner.brewUninstallInspection)
        #expect(inspection.reverseDependents == ["termshark"])
        #expect(inspection.estimatedBytes == 42_000_000)
        #expect(inspection.commandPreview == "brew uninstall --formula wireshark")

        // 2. 两步确认与 Esc 取消
        cleaner.requestUninstallBrewPackage(appUpdateController: appUpdate, configStore: configStore)
        #expect(cleaner.pendingBrewUninstallConfirm == true)
        #expect(recordedArgs.get().isEmpty)
        cleaner.clearAllConfirmations()
        #expect(cleaner.pendingBrewUninstallConfirm == false)

        // 3. 失败场景：保留选中，记录失败报告，不写入清理历史，不移除包
        shouldFail.set(true)
        cleaner.confirmUninstallBrewPackage(appUpdateController: appUpdate, configStore: configStore)
        for _ in 0..<50 where cleaner.brewUninstallCleaning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(recordedArgs.get() == [["uninstall", "--formula", "wireshark"]])
        #expect(cleaner.selectedBrewPackageForUninstall?.id == "formula:wireshark")
        #expect(cleaner.lastBrewUninstallReport?.failedItems == ["Error: Refusing to uninstall wireshark"])
        #expect(configStore.config.cleaner.recentRuns.isEmpty)
        #expect(appUpdate.brewInstalled.contains { $0.id == "formula:wireshark" })

        // 4. 成功场景：产生完成报告、写入历史、清空选中、从 AppUpdate 移除包
        shouldFail.set(false)
        cleaner.confirmUninstallBrewPackage(appUpdateController: appUpdate, configStore: configStore)
        for _ in 0..<50 where cleaner.brewUninstallCleaning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let successReport = try #require(cleaner.lastBrewUninstallReport)
        #expect(successReport.removedItems == 1)
        #expect(successReport.freedBytes == 42_000_000)
        #expect(successReport.failedItems.isEmpty)
        #expect(cleaner.selectedBrewPackageForUninstall == nil)
        #expect(configStore.config.cleaner.recentRuns.count == 1)
        #expect(configStore.config.cleaner.recentRuns[0].module == CleanerModule.uninstall.rawValue)
        #expect(!appUpdate.brewInstalled.contains { $0.id == "formula:wireshark" })
        #expect(!appUpdate.brewOutdated.contains { $0.id == "formula:wireshark" })
    }
}
