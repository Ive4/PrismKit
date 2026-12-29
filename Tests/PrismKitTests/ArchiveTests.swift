// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import PrismKit

@Suite("压缩工作台")
struct ArchiveTests {
    @Test func archiveConfigDecodesEmptyJSONWithSensibleDefaults() throws {
        let config = try JSONDecoder().decode(ArchiveConfig.self, from: Data("{}".utf8))
        #expect(config.enabled == true)
        #expect(config.excludeSystemHiddenFiles == true)
        #expect(config.defaultCompressPresetID == ArchiveCompressPreset.standardZipID)
        #expect(!config.compressPresets.isEmpty)
        #expect(!config.extractPresets.isEmpty)
    }

    @Test func archiveFormatDetectsCompoundAndSingleExtensionsAndCapabilities() {
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tar.gz")) == .targz)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tgz")) == .targz)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.TXZ")) == .tarxz)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.7z"))?.capability == .writable)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.tar.gz"))?.capability == .compoundWritable)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.gz"))?.capability == .singleStream)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.rar"))?.capability == .readOnly)
        #expect(ArchiveFormat.detect(from: URL(fileURLWithPath: "/tmp/a.wim"))?.capability == .createAndExtractOnly)
    }

    @Test func sltParserExtractsMetadataAndRejectsZipSlipTraversal() {
        let sample = """
        ----------
        Path = docs/说明 文档.txt
        Size = 1024
        Packed Size = 512
        Modified = 2026-12-19 09:00:00
        Attributes = ....A
        Encrypted = +
        CRC = 1A2B3C4D
        Method = LZMA2:24
        Folder = -

        Path = ../outside.txt
        Size = 10
        Folder = -

        Path = /etc/passwd
        Size = 10
        Folder = -

        Path = a/../../escape.txt
        Size = 10
        Folder = -

        Path = docs
        Size = 0
        Folder = +
        """
        let entries = ArchiveEngineBridge.parseTechnicalListing(sample)
        #expect(entries.count == 2)
        #expect(entries.map(\.path) == ["docs/说明 文档.txt", "docs"])
        #expect(entries[0].isEncrypted == true)
        #expect(entries[0].uncompressedSize == 1024)
        #expect(entries[0].compressedSize == 512)
        #expect(entries[0].crc == "1A2B3C4D")
        #expect(entries[1].isDirectory == true)
    }

    @Test func bsp1ProgressAndPasswordClassifierHandleEdgeInputs() {
        let p1 = ArchiveEngineBridge.parseProgressLine(" 42% 3 - src/Main.swift")
        #expect(p1.percent == 0.42)
        #expect(p1.currentFile == "src/Main.swift")

        let p2 = ArchiveEngineBridge.parseProgressLine("100%")
        #expect(p2.percent == 1.0)
        #expect(p2.currentFile == nil)

        #expect(
            ArchiveEngineBridge.classifyError(stderr: "ERROR: Wrong password : secret.txt", exitCode: 2)
            == .wrongPassword
        )
        #expect(
            ArchiveEngineBridge.classifyError(stderr: "Can't open encrypted archive. Wrong password?", exitCode: 2)
            == .passwordRequired
        )
    }

    @Test func releaseAssetSelectorPrefersUniversalMacTarball() {
        let assets = [
            ArchiveEngineBridge.GitHubAsset(
                name: "7z2606-mac-x64.tar.xz",
                browserDownloadURL: "https://example.com/x64.tar.xz",
                digest: nil
            ),
            ArchiveEngineBridge.GitHubAsset(
                name: "7z2606-mac.tar.xz",
                browserDownloadURL: "https://example.com/mac.tar.xz",
                digest: "sha256:abcd"
            ),
        ]
        #expect(ArchiveEngineBridge.selectReleaseAsset(from: assets, arch: "arm64")?.name == "7z2606-mac.tar.xz")
        #expect(ArchiveEngineBridge.selectReleaseAsset(from: assets, arch: "x86_64")?.name == "7z2606-mac-x64.tar.xz")
    }

    @Test func draftOverlayAppliesAdditionsDeletionsRenamesWithoutTouchingDisk() {
        let base = [
            ArchiveEntry(path: "a.txt", uncompressedSize: 10, compressedSize: 5, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: "1", method: "LZMA2"),
            ArchiveEntry(path: "dir/b.txt", uncompressedSize: 20, compressedSize: 10, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: "2", method: "LZMA2"),
        ]
        var draft = ArchiveDraftChanges()
        draft.deletions.insert("a.txt")
        draft.renames["dir/b.txt"] = "dir/b-renamed.txt"
        draft.additions.append(ArchivePendingAddition(
            sourceURL: URL(fileURLWithPath: "/tmp/c.txt"),
            targetPath: "c.txt",
            isDirectory: false,
            size: 30
        ))
        draft.virtualFolders.insert("empty-folder")

        let merged = ArchiveController.applyDraftOverlay(baseEntries: base, draft: draft)
        let paths = Set(merged.map(\.path))
        #expect(!paths.contains("a.txt"))
        #expect(paths.contains("dir/b-renamed.txt"))
        #expect(paths.contains("c.txt"))
        #expect(paths.contains("empty-folder"))
    }

    @Test func uniqueDestinationURLAutoIncrementsOnCollision() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitCollision-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = dir.appendingPathComponent("archive.zip")
        try Data("1".utf8).write(to: first)
        let second = ArchiveController.uniqueDestinationURL(for: first, fileManager: .default)
        #expect(second.lastPathComponent == "archive (2).zip")

        try Data("2".utf8).write(to: second)
        let third = ArchiveController.uniqueDestinationURL(for: first, fileManager: .default)
        #expect(third.lastPathComponent == "archive (3).zip")
    }

    @Test func smartExtractDetectsSingleRootVsMultiRoot() {
        let singleRoot = [
            ArchiveEntry(path: "project/README.md", uncompressedSize: 1, compressedSize: 1, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "project/src/main.swift", uncompressedSize: 1, compressedSize: 1, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
        ]
        #expect(ArchiveController.smartExtractRootFolder(for: singleRoot, archiveURL: URL(fileURLWithPath: "/tmp/project.7z")) == nil)

        let multiRoot = [
            ArchiveEntry(path: "a.txt", uncompressedSize: 1, compressedSize: 1, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "b.txt", uncompressedSize: 1, compressedSize: 1, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
        ]
        #expect(ArchiveController.smartExtractRootFolder(for: multiRoot, archiveURL: URL(fileURLWithPath: "/tmp/bundle.tar.gz")) == "bundle")
    }

    @Test func buildTreeNodesSynthesizesIntermediateFoldersAndFiltersSearch() {
        let entries = [
            ArchiveEntry(path: "src/App/Main.swift", uncompressedSize: 100, compressedSize: 40, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "README.md", uncompressedSize: 50, compressedSize: 20, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
        ]
        let rootNodes = ArchiveController.buildTreeNodes(entries: entries, folderPath: "", searchQuery: "")
        #expect(rootNodes.map(\.name) == ["src", "README.md"])
        #expect(rootNodes[0].isDirectory == true)
        #expect(rootNodes[0].childCount == 1)

        let searchNodes = ArchiveController.buildTreeNodes(entries: entries, folderPath: "", searchQuery: "main")
        #expect(searchNodes.map(\.fullPath) == ["src/App/Main.swift"])
    }

    @Test func archiveWindowShortcutActionMapsExpectedKeys() {
        #expect(ArchiveWindowController.shortcutAction(forKeyCode: 49, characters: " ", modifiers: []) == .quickLook)
        #expect(ArchiveWindowController.shortcutAction(forKeyCode: 1, characters: "s", modifiers: [.command]) == .save)
        #expect(ArchiveWindowController.shortcutAction(forKeyCode: 1, characters: "s", modifiers: [.command, .shift]) == .saveAs)
        #expect(ArchiveWindowController.shortcutAction(forKeyCode: 14, characters: "e", modifiers: [.command]) == .extractDefault)
        #expect(ArchiveWindowController.shortcutAction(forKeyCode: 14, characters: "e", modifiers: [.command, .shift]) == .extractChooseFolder)
        #expect(ArchiveWindowController.shortcutAction(forKeyCode: 51, characters: nil, modifiers: [.command]) == .deleteSelected)
        #expect(ArchiveWindowController.shortcutAction(forKeyCode: 3, characters: "f", modifiers: [.command]) == .focusSearch)
    }

    @Test func keyMapperRoutesOpenArchiveShortcutWhenEnabled() {
        var keyboardConfig = KeyboardConfig()
        keyboardConfig.layout = .mac
        let mapper = KeyMapper(config: keyboardConfig)
        let shortcut = WinShortcut(keyCode: 0, modifiers: [.win, .shift])

        var enabledCtx = KeyContext(appKind: .normal, clipboardEnabled: false)
        enabledCtx.archiveEnabled = true
        enabledCtx.openArchiveShortcut = shortcut
        #expect(
            mapper.action(keyCode: 0, flags: [.maskAlternate, .maskShift], context: enabledCtx)
            == .command(.openArchive)
        )

        var disabledCtx = enabledCtx
        disabledCtx.archiveEnabled = false
        #expect(
            mapper.action(keyCode: 0, flags: [.maskAlternate, .maskShift], context: disabledCtx)
            == .pass
        )
    }

    @Test func defaultCombinedArchiveURLBundlesMultipleItemsAndResolvesCollisions() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitBundle-\(UUID().uuidString)", isDirectory: true)
        let sub = dir.appendingPathComponent("MyDocs", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let a = sub.appendingPathComponent("a.txt")
        let b = sub.appendingPathComponent("b.txt")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)

        let first = ArchiveController.defaultCombinedArchiveURL(for: [a, b], format: .zip)
        #expect(first.lastPathComponent == "MyDocs.zip")
        try Data("zip1".utf8).write(to: first)

        let second = ArchiveController.defaultCombinedArchiveURL(for: [a, b], format: .zip)
        #expect(second.lastPathComponent == "MyDocs (2).zip")
    }

    @Test func settingsTabAndSystemQuickActionIncludeArchiveModule() {
        #expect(SettingsGroup.efficiency.tabs.contains(.archive))
        #expect(SystemQuickAction.allCases.contains(.openArchiveWorkbench))
    }

    @Test func validateTechnicalListingThrowsOnTraversalPath() {
        let malicious = """
        ----------
        Path = ../evil.txt
        Size = 10
        Folder = -
        """
        #expect(throws: ArchiveEngineError.unsafeArchiveEntryPath("../evil.txt")) {
            _ = try ArchiveEngineBridge.validateTechnicalListing(malicious)
        }
    }

    @Test func folderRenamePreservesDescendantsInStagingAndTopLevelPairs() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitFolderRename-\(UUID().uuidString)", isDirectory: true)
        let subDir = dir.appendingPathComponent("oldDir", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = subDir.appendingPathComponent("hello.txt")
        try Data("hello".utf8).write(to: fileURL)

        let renames = [
            "oldDir": "newDir",
            "oldDir/hello.txt": "newDir/hello.txt",
        ]
        let topPairs = ArchiveController.topLevelRenamePairs(from: renames)
        #expect(topPairs.count == 1)
        #expect(topPairs[0].from == "oldDir")
        #expect(topPairs[0].to == "newDir")

        try ArchiveController.applyRenamesToStagingDirectory(renames: renames, in: dir)
        #expect(!FileManager.default.fileExists(atPath: subDir.path))
        let movedFile = dir.appendingPathComponent("newDir/hello.txt")
        #expect(FileManager.default.fileExists(atPath: movedFile.path))
        #expect((try? String(contentsOf: movedFile, encoding: .utf8)) == "hello")
    }

    @Test func resolveExtractDestinationAvoidsSingleRootOverwriteOnCollision() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitSingleRoot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let existing = base.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)

        let entries = [
            ArchiveEntry(path: "project/README.md", uncompressedSize: 10, compressedSize: 5, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
        ]
        let dest = ArchiveController.resolveExtractDestination(
            entries: entries,
            archiveURL: URL(fileURLWithPath: "/tmp/project.7z"),
            baseDirectory: base,
            smartRoot: true,
            fileManager: .default
        )
        #expect(dest.path != base.path)
        #expect(dest.lastPathComponent == "project (2)")
    }

    @Test func probeRejectsNonSevenZipExecutable() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitProbe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fake = dir.appendingPathComponent("fake7zz")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let availability = await ArchiveEngineBridge.shared.probe(customPath: fake.path)
        #expect(availability == .notFound)
    }

    @MainActor
    @Test func silentCompressRefusesPlaintextDowngradeForEncryptedPreset() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKitEncSilent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sample = dir.appendingPathComponent("secret.txt")
        try Data("top-secret".utf8).write(to: sample)

        let encryptedPreset = ArchiveCompressPreset.builtInDefaults.first { $0.id == ArchiveCompressPreset.sevenZipEncryptedID }
        let controller = ArchiveController(bridge: .shared, configStore: ConfigStore(defaults: UserDefaults(suiteName: "ArchiveTest-\(UUID().uuidString)")!))
        let res = await controller.runSilentCompress(items: [sample], preset: encryptedPreset)
        if case .failure(let err) = res {
            #expect((err as? ArchiveEngineError) == .passwordRequired)
        } else {
            Issue.record("Expected passwordRequired failure when running silent compress with encrypted preset")
        }
    }

    @MainActor
    @Test func encryptedHeaderWrongPasswordClassifiesCorrectlyWhenPasswordNonEmpty() {
        #expect(
            ArchiveEngineBridge.classifyError(
                stderr: "Can't open encrypted archive. Wrong password?",
                exitCode: 2,
                attemptedPassword: true
            ) == .wrongPassword
        )
        #expect(
            ArchiveEngineBridge.classifyError(
                stderr: "Can't open encrypted archive. Wrong password?",
                exitCode: 2,
                attemptedPassword: false
            ) == .passwordRequired
        )
    }

    @Test func archiveActionURLParserExtractsOperationAndMultiplePaths() {
        var components = URLComponents()
        components.scheme = "prismkit"
        components.host = "archive-action"
        components.queryItems = [
            URLQueryItem(name: "op", value: "compress"),
            URLQueryItem(name: "p", value: "/tmp/a.txt"),
            URLQueryItem(name: "p", value: "/tmp/folder with space")
        ]
        let parsed = components.url.flatMap(ArchiveActionURLParser.parse)
        #expect(parsed?.operation == .compress)
        #expect(parsed?.urls.count == 2)
        #expect(parsed?.urls.first?.path == "/tmp/a.txt")
        #expect(parsed?.urls.last?.path == "/tmp/folder with space")

        let invalid = URL(string: "https://example.com/archive-action?op=compress&p=/tmp/a")!
        #expect(ArchiveActionURLParser.parse(invalid) == nil)
    }

    @MainActor
    @Test func supportedArchiveAssociationsCoverMajorExtensions() {
        let stdExts = Set(ArchiveSystemIntegration.supportedAssociations(for: .standardArchives).map(\.ext))
        #expect(stdExts.contains("zip"))
        #expect(stdExts.contains("7z"))
        #expect(stdExts.contains("rar"))
        #expect(stdExts.contains("tar"))
        #expect(stdExts.contains("txz"))
        #expect(!stdExts.contains("dmg"))

        let imgExts = Set(ArchiveSystemIntegration.supportedAssociations(for: .diskImages).map(\.ext))
        #expect(imgExts.contains("dmg"))
        #expect(imgExts.contains("iso"))

        for excluded in ArchiveFormat.excludedSoftwareAndContainerExtensions {
            #expect(!stdExts.contains(excluded))
            #expect(!imgExts.contains(excluded))
        }
    }

    @Test func archiveConfigDecodesPhase1DefaultsBackwardCompatibly() throws {
        let config = try JSONDecoder().decode(ArchiveConfig.self, from: Data("{}".utf8))
        #expect(config.dmgOpenBehavior == .smartWorkbench)
        #expect(config.appArchiveBehavior == .promptInstall)
        #expect(config.associateDiskImages == false)
        #expect(config.finderContextMenuEnabled == true)

        let disabled = try JSONDecoder().decode(
            ArchiveConfig.self,
            from: Data(#"{"finderContextMenuEnabled": false}"#.utf8)
        )
        #expect(disabled.finderContextMenuEnabled == false)
    }

    @Test func excludedSoftwareAndContainersAreNeverDetectedAndFinderMenuRoutesCorrectly() {
        let excludedList = [
            "app", "pkg", "mpkg", "ipa", "xip",
            "docx", "xlsx", "pptx", "epub", "jar", "apk", "vsix",
        ]
        for ext in excludedList {
            let url = URL(fileURLWithPath: "/tmp/sample.\(ext)")
            #expect(ArchiveFormat.isExcludedSoftwareOrContainer(url) == true)
            #expect(ArchiveFormat.detect(from: url, isDirectory: false) == nil)
            #expect(ArchiveSystemIntegration.finderMenuActions(for: [url]) == [.compress])
        }

        let dmgURL = URL(fileURLWithPath: "/tmp/MyApp.dmg")
        #expect(ArchiveFormat.detect(from: dmgURL, isDirectory: false) == .dmg)
        #expect(ArchiveFormat.dmg.isDiskImage == true)
        #expect(!ArchiveFormat.creatableFormats.contains(.dmg))
        let dmgActions = ArchiveSystemIntegration.finderMenuActions(for: [dmgURL])
        #expect(dmgActions.contains(.compress))
        #expect(dmgActions.contains(.previewOrInstallDMG))
        #expect(!dmgActions.contains(.extractHere))

        let zipURL = URL(fileURLWithPath: "/tmp/files.zip")
        let zipActions = ArchiveSystemIntegration.finderMenuActions(for: [zipURL])
        #expect(zipActions.contains(.compress))
        #expect(zipActions.contains(.extractHere))
        #expect(zipActions.contains(.openWorkbench))

        var openDMG = URLComponents()
        openDMG.scheme = "prismkit"
        openDMG.host = "archive-action"
        openDMG.queryItems = [
            URLQueryItem(name: "op", value: "open"),
            URLQueryItem(name: "p", value: "/tmp/MyApp.dmg"),
        ]
        let parsed = openDMG.url.flatMap(ArchiveActionURLParser.parse)
        #expect(parsed?.operation == .open)
        #expect(parsed?.urls.first?.path == "/tmp/MyApp.dmg")
    }

    @Test func sevenZipBridgeRefusesDMGOperations() async throws {
        let dmgURL = URL(fileURLWithPath: "/tmp/fake-test.dmg")
        await #expect(throws: ArchiveEngineError.self) {
            _ = try await ArchiveEngineBridge.shared.listEntries(
                enginePath: "/usr/bin/true",
                archiveURL: dmgURL,
                format: .dmg,
                password: nil
            )
        }
        await #expect(throws: ArchiveEngineError.self) {
            try await ArchiveEngineBridge.shared.extract(
                enginePath: "/usr/bin/true",
                archiveURL: dmgURL,
                format: .dmg,
                entries: nil,
                destinationDir: FileManager.default.temporaryDirectory,
                password: nil,
                onProgress: { _, _ in }
            )
        }
    }

    @Test func validateMoveBlocksSelfSameParentCycleAppBundleAndReadOnly() {
        #expect(ArchiveController.validateMove(sourcePath: "dir", intoFolder: "dir") == .invalidSelf)
        #expect(ArchiveController.validateMove(sourcePath: "dir/file.txt", intoFolder: "dir") == .invalidSameParent)
        #expect(ArchiveController.validateMove(sourcePath: "file.txt", intoFolder: "") == .invalidSameParent)
        #expect(ArchiveController.validateMove(sourcePath: "dir", intoFolder: "dir/sub/deep") == .invalidParentIntoDescendant)
        #expect(ArchiveController.validateMove(sourcePath: "file.txt", intoFolder: "MyApp.app", targetNodeKind: .macAppBundle) == .invalidTargetIsAppBundle)
        #expect(ArchiveController.validateMove(sourcePath: "file.txt", intoFolder: "dest", isReadOnly: true) == .invalidReadOnly)
        #expect(ArchiveController.validateMove(sourcePath: "dir/file.txt", intoFolder: "other") == .valid(destinationPath: "other/file.txt"))
        #expect(ArchiveController.validateMove(sourcePath: "dir/file.txt", intoFolder: "") == .valid(destinationPath: "file.txt"))
    }

    @Test func filePromiseSanitizationAndUTTypeMapping() {
        #expect(ArchiveFilePromiseCoordinator.sanitizedPromiseFileName(for: "folder/sub/MyApp.app") == "MyApp.app")
        #expect(ArchiveFilePromiseCoordinator.sanitizedPromiseFileName(for: "a:b/c\\d.txt") == "d.txt")
        #expect(ArchiveFilePromiseCoordinator.sanitizedPromiseFileName(for: "foo:bar.txt") == "foo-bar.txt")
        #expect(ArchiveFilePromiseCoordinator.sanitizedPromiseFileName(for: "..") == "Untitled")
        #expect(ArchiveFilePromiseCoordinator.sanitizedPromiseFileName(for: "") == "Untitled")

        #expect(ArchiveFilePromiseCoordinator.promiseUTTypeIdentifier(nodeKind: .macAppBundle, isDirectory: true, fileName: "A.app") == "com.apple.application-bundle")
        #expect(ArchiveFilePromiseCoordinator.promiseUTTypeIdentifier(nodeKind: .folder, isDirectory: true, fileName: "Docs") == "public.folder")
        #expect(ArchiveFilePromiseCoordinator.promiseUTTypeIdentifier(nodeKind: .file, isDirectory: false, fileName: "notes.txt") == "public.plain-text")
    }

    @Test func syntheticDMGEndToEndMountFoldInspectInstallAndDetach() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("PrismKitDMGE2E-\(UUID().uuidString)", isDirectory: true)
        let sourceDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        let appDir = sourceDir.appendingPathComponent("SampleApp.app", isDirectory: true)
        let contentsDir = appDir.appendingPathComponent("Contents", isDirectory: true)
        let appsDestDir = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        let dmgURL = tempRoot.appendingPathComponent("SampleInstaller.dmg")
        let tabID = UUID()

        try fm.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: appsDestDir, withIntermediateDirectories: true)
        defer {
            ArchiveDMGService.shared.detachSync(tabID: tabID)
            try? fm.removeItem(at: tempRoot)
        }

        let plist: [String: Any] = [
            "CFBundleDisplayName": "Sample App",
            "CFBundleName": "SampleApp",
            "CFBundleIdentifier": "io.github.lingcore.prismkit.sample-dmg-test",
            "CFBundleShortVersionString": "2.0.0",
            "CFBundleVersion": "200",
            "LSMinimumSystemVersion": "14.0",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsDir.appendingPathComponent("Info.plist"))
        try Data("Hello from DMG".utf8).write(to: sourceDir.appendingPathComponent("README.txt"))
        try fm.createSymbolicLink(atPath: sourceDir.appendingPathComponent("Applications").path, withDestinationPath: "/Applications")

        let createProc = Process()
        createProc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        createProc.arguments = [
            "create", "-volname", "PrismKitTestVol",
            "-srcfolder", sourceDir.path,
            "-ov", "-format", "UDZO",
            dmgURL.path,
        ]
        createProc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        createProc.standardOutput = outPipe
        createProc.standardError = errPipe
        try createProc.run()
        createProc.waitUntilExit()
        #expect(createProc.terminationStatus == 0)

        let handle = try await ArchiveDMGService.shared.attach(dmgURL: dmgURL, tabID: tabID)
        let expectedBase = ArchiveDMGService.mountBaseDirectory(for: tabID).standardizedFileURL.path
        #expect(handle.primaryMountPoint.path.hasPrefix(expectedBase))
        #expect(fm.fileExists(atPath: handle.primaryMountPoint.path))

        let entries = try ArchiveDMGService.shared.listMountedEntries(at: handle.primaryMountPoint)
        #expect(entries.contains { $0.path == "SampleApp.app" })
        #expect(!entries.contains { $0.path.hasPrefix("SampleApp.app/") })
        #expect(entries.contains { $0.path == "Applications" && $0.isSymlinkToApplications })
        #expect(entries.contains { $0.path == "README.txt" })

        let treeNodes = ArchiveController.buildTreeNodes(
            entries: entries,
            folderPath: "",
            searchQuery: "",
            dmgMountPoint: handle.primaryMountPoint,
            hideApplicationsSymlinkAtRoot: true
        )
        #expect(treeNodes.contains { $0.fullPath == "SampleApp.app" && $0.nodeKind == .macAppBundle && $0.localFileURL != nil })
        #expect(!treeNodes.contains { $0.fullPath == "Applications" })

        let mountedAppURL = handle.primaryMountPoint.appendingPathComponent("SampleApp.app")
        let infoEmpty = ArchiveAppBundleInspector.inspectLocalAppBundle(
            at: mountedAppURL,
            relativePath: "SampleApp.app",
            isFromDiskImage: true,
            applicationsDirs: [appsDestDir]
        )
        #expect(infoEmpty.displayName == "Sample App")
        #expect(infoEmpty.bundleIdentifier == "io.github.lingcore.prismkit.sample-dmg-test")
        #expect(infoEmpty.shortVersion == "2.0.0")
        #expect(infoEmpty.installComparison == .notInstalled)

        // Install via ditto into temp Applications dir
        let installedURL = try await ArchiveAppBundleInspector.installLocalAppBundle(
            sourceAppURL: mountedAppURL,
            destinationDir: appsDestDir,
            resolution: .overwriteUpgrade,
            skipRunningCheck: true,
            applicationsDirsForCompare: [appsDestDir]
        )
        #expect(installedURL.lastPathComponent == "SampleApp.app")
        #expect(fm.fileExists(atPath: installedURL.appendingPathComponent("Contents/Info.plist").path))

        // Same version detection
        let infoSame = ArchiveAppBundleInspector.inspectLocalAppBundle(
            at: mountedAppURL,
            relativePath: "SampleApp.app",
            isFromDiskImage: true,
            applicationsDirs: [appsDestDir]
        )
        if case .sameVersion(let ver, _) = infoSame.installComparison {
            #expect(ver == "2.0.0")
        } else {
            Issue.record("Expected sameVersion comparison, got \(infoSame.installComparison)")
        }

        // Upgrade detection (installed 1.0.0 vs incoming 2.0.0)
        var oldPlist = plist
        oldPlist["CFBundleShortVersionString"] = "1.0.0"
        try PropertyListSerialization.data(fromPropertyList: oldPlist, format: .xml, options: 0)
            .write(to: installedURL.appendingPathComponent("Contents/Info.plist"))
        let infoUpgrade = ArchiveAppBundleInspector.inspectLocalAppBundle(
            at: mountedAppURL,
            relativePath: "SampleApp.app",
            isFromDiskImage: true,
            applicationsDirs: [appsDestDir]
        )
        if case .upgrade(let ver, _) = infoUpgrade.installComparison {
            #expect(ver == "1.0.0")
        } else {
            Issue.record("Expected upgrade comparison, got \(infoUpgrade.installComparison)")
        }

        // Downgrade detection (installed 3.0.0 vs incoming 2.0.0)
        var newPlist = plist
        newPlist["CFBundleShortVersionString"] = "3.0.0"
        try PropertyListSerialization.data(fromPropertyList: newPlist, format: .xml, options: 0)
            .write(to: installedURL.appendingPathComponent("Contents/Info.plist"))
        let infoDowngrade = ArchiveAppBundleInspector.inspectLocalAppBundle(
            at: mountedAppURL,
            relativePath: "SampleApp.app",
            isFromDiskImage: true,
            applicationsDirs: [appsDestDir]
        )
        if case .downgrade(let ver, _) = infoDowngrade.installComparison {
            #expect(ver == "3.0.0")
        } else {
            Issue.record("Expected downgrade comparison, got \(infoDowngrade.installComparison)")
        }

        // Keep-both creates SampleApp 2.app
        let keptURL = try await ArchiveAppBundleInspector.installLocalAppBundle(
            sourceAppURL: mountedAppURL,
            destinationDir: appsDestDir,
            resolution: .keepBoth,
            skipRunningCheck: true,
            applicationsDirsForCompare: [appsDestDir]
        )
        #expect(keptURL.lastPathComponent == "SampleApp 2.app")
        #expect(fm.fileExists(atPath: keptURL.path))

        // Detach clears mount point and temp mount base dir
        await ArchiveDMGService.shared.detach(tabID: tabID)
        #expect(!fm.fileExists(atPath: handle.primaryMountPoint.path))
        #expect(!fm.fileExists(atPath: expectedBase))
    }

    @MainActor
    @Test func folderTreeItemsComputesDepthSortsHierarchicallyAndFiltersCollapsedBundles() {
        let tab = ArchiveTabSession(archiveURL: URL(fileURLWithPath: "/tmp/demo.7z"), format: .sevenZip)
        tab.hasApplicationsSymlink = true
        tab.baseEntries = [
            ArchiveEntry(path: "a-extra/readme.md", uncompressedSize: 10, compressedSize: 5, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "a/sub/file.txt", uncompressedSize: 20, compressedSize: 10, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "a", uncompressedSize: 0, compressedSize: 0, modifiedAt: nil, isDirectory: true, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "MyApp.app", uncompressedSize: 0, compressedSize: 0, modifiedAt: nil, isDirectory: true, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "MyApp.app/Contents/MacOS/MyApp", uncompressedSize: 1000, compressedSize: 400, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "Setup.pkg/Payload/bin", uncompressedSize: 500, compressedSize: 250, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "Applications", uncompressedSize: 0, compressedSize: 0, modifiedAt: nil, isDirectory: true, isEncrypted: false, crc: nil, method: nil, isSymlinkToApplications: true),
            ArchiveEntry(path: "z-dir/file2.txt", uncompressedSize: 5, compressedSize: 5, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "root.txt", uncompressedSize: 12, compressedSize: 6, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
        ]

        // Collapsed bundles and Applications symlink are excluded; component-wise sort keeps a/sub directly after a (before a-extra).
        let collapsed = tab.folderTreeItems
        #expect(collapsed.map(\.path) == ["a", "a/sub", "a-extra", "z-dir"])
        #expect(collapsed.map(\.name) == ["a", "sub", "a-extra", "z-dir"])
        #expect(collapsed.map(\.depth) == [0, 1, 0, 0])

        // Expanding MyApp.app reveals its directory hierarchy while Setup.pkg remains collapsed.
        tab.expandedAppBundlePaths.insert("MyApp.app")
        let expanded = tab.folderTreeItems
        #expect(expanded.map(\.path) == [
            "a",
            "a/sub",
            "a-extra",
            "MyApp.app",
            "MyApp.app/Contents",
            "MyApp.app/Contents/MacOS",
            "z-dir",
        ])
        #expect(expanded.first { $0.path == "MyApp.app/Contents/MacOS" }?.depth == 2)
    }

    @MainActor
    @Test func summaryStatsComputesCompressionMathCountsAndEncryptionExcludingCollapsedBundles() {
        let tab = ArchiveTabSession(archiveURL: URL(fileURLWithPath: "/tmp/bundle.zip"), format: .zip)
        tab.baseEntries = [
            ArchiveEntry(path: "docs", uncompressedSize: 0, compressedSize: 0, modifiedAt: nil, isDirectory: true, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "docs", uncompressedSize: 999, compressedSize: 999, modifiedAt: nil, isDirectory: true, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "docs/a.txt", uncompressedSize: 1000, compressedSize: 400, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "docs/b.txt", uncompressedSize: 500, compressedSize: 200, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "unknown.bin", uncompressedSize: -10, compressedSize: -5, modifiedAt: nil, isDirectory: false, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "MyApp.app", uncompressedSize: 0, compressedSize: 0, modifiedAt: nil, isDirectory: true, isEncrypted: false, crc: nil, method: nil),
            ArchiveEntry(path: "MyApp.app/Contents/secret.plist", uncompressedSize: 2000, compressedSize: 800, modifiedAt: nil, isDirectory: false, isEncrypted: true, crc: nil, method: nil),
        ]

        // While MyApp.app is collapsed, its internal file size and encryption flag are excluded.
        let collapsedStats = tab.summaryStats
        #expect(collapsedStats.fileCount == 3)
        #expect(collapsedStats.folderCount == 2)
        #expect(collapsedStats.uncompressed == 1500)
        #expect(collapsedStats.compressed == 600)
        #expect(collapsedStats.hasEncrypted == false)

        // Expanding MyApp.app includes its internal file and surfaces hasEncrypted = true.
        tab.expandedAppBundlePaths.insert("MyApp.app")
        let expandedStats = tab.summaryStats
        #expect(expandedStats.fileCount == 4)
        #expect(expandedStats.folderCount == 2)
        #expect(expandedStats.uncompressed == 3500)
        #expect(expandedStats.compressed == 1400)
        #expect(expandedStats.hasEncrypted == true)
    }
}
