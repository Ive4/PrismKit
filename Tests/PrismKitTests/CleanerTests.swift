// SPDX-License-Identifier: MIT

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
}
