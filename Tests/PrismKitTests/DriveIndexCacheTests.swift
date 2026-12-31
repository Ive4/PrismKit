// SPDX-License-Identifier: MIT

import CoreServices
import Foundation
import Testing
@testable import PrismKit

struct DriveIndexCacheTests {
    @Test func roundTripPreservesEntriesPinyinAndMountRelocation() throws {
        let fm = FileManager.default
        let cacheDir = fm.temporaryDirectory.appendingPathComponent("DriveIndexCacheTest-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: cacheDir) }

        let cache = DriveIndexCache(directory: cacheDir)
        let identity = DriveIdentity(volumeID: "uuid:TEST-VOL-001", fseventsUUID: "FS-UUID-1", bootUUID: "BOOT-1")

        var rootEntries = FolderEntries()
        rootEntries.append(FileEntry(name: "照片备份", isDirectory: true, isPackage: false), mayDescend: true)
        rootEntries.append(FileEntry(name: "README.md", isDirectory: false, isPackage: false), mayDescend: false)
        rootEntries.compact()

        var subEntries = FolderEntries()
        subEntries.append(FileEntry(name: "旅行计划.pdf", isDirectory: false, isPackage: false), mayDescend: false)
        subEntries.compact()

        let original: [String: FolderEntries] = [
            "/Volumes/OldName": rootEntries,
            "/Volumes/OldName/照片备份": subEntries,
        ]

        let saved = cache.save(root: "/Volumes/OldName", identity: identity, eventID: 42_000, folders: original)
        #expect(saved)

        // 模拟重新挂载到不同卷名路径：相对路径存储应能无缝还原到新根路径下。
        let loaded = try #require(cache.load(root: "/Volumes/NewName", identity: identity))
        #expect(loaded.header.volumeID == identity.volumeID)
        #expect(loaded.header.eventID == 42_000)
        #expect(loaded.header.folderCount == 2)
        #expect(loaded.header.fileCount == 3)
        #expect(loaded.folders["/Volumes/NewName"] == rootEntries)
        #expect(loaded.folders["/Volumes/NewName/照片备份"] == subEntries)

        // 确认拼音检索和位图过滤在反序列化后直接可用，无需重算。
        let sub = try #require(loaded.folders["/Volumes/NewName/照片备份"])
        let terms = FileMatcher.terms(of: "lxjh")
        var matched: [String] = []
        sub.forEachMatch(terms, depth: 1) { index, _ in matched.append(sub.name(at: index)) }
        #expect(matched == ["旅行计划.pdf"])
    }

    @Test func corruptedCacheFileIsRemovedAndReturnsNil() throws {
        let fm = FileManager.default
        let cacheDir = fm.temporaryDirectory.appendingPathComponent("DriveIndexCacheCorrupt-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: cacheDir) }
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let cache = DriveIndexCache(directory: cacheDir)
        let identity = DriveIdentity(volumeID: "uuid:CORRUPT-VOL", fseventsUUID: nil, bootUUID: nil)
        let fileURL = cache.cacheURL(for: identity.volumeID)
        try Data("not-a-valid-cache".utf8).write(to: fileURL)

        #expect(cache.load(root: "/Volumes/Bad", identity: identity) == nil)
        #expect(!fm.fileExists(atPath: fileURL.path))
    }

    @Test func resumableEventIDValidatesContinuity() {
        let apfs = DriveIdentity(volumeID: "uuid:A", fseventsUUID: "FS-1", bootUUID: "BOOT-2")
        let matchingHeader = DriveIndexCache.Header(
            volumeID: "uuid:A", fseventsUUID: "FS-1", bootUUID: "BOOT-1",
            eventID: 500, savedAt: 0, folderCount: 1, fileCount: 1
        )
        #expect(apfs.resumableEventID(from: matchingHeader, currentEventID: 600) == 500)
        // eventID 超出当前系统值时视为失效。
        #expect(apfs.resumableEventID(from: matchingHeader, currentEventID: 400) == nil)

        let changedFS = DriveIdentity(volumeID: "uuid:A", fseventsUUID: "FS-2", bootUUID: "BOOT-1")
        #expect(changedFS.resumableEventID(from: matchingHeader, currentEventID: 600) == nil)

        // 无 fseventsUUID（如 exFAT/NTFS 或刚挂载尚在初始化 .fseventsd）时，同一系统会话（bootUUID 相同）内仍可续接。
        let exfat = DriveIdentity(volumeID: "uuid:B", fseventsUUID: nil, bootUUID: "BOOT-1")
        let exfatHeader = DriveIndexCache.Header(
            volumeID: "uuid:B", fseventsUUID: nil, bootUUID: "BOOT-1",
            eventID: 120, savedAt: 0, folderCount: 1, fileCount: 1
        )
        #expect(exfat.resumableEventID(from: exfatHeader, currentEventID: 200) == 120)
        let initializedFS = DriveIdentity(volumeID: "uuid:B", fseventsUUID: "FS-NEW", bootUUID: "BOOT-1")
        #expect(initializedFS.resumableEventID(from: exfatHeader, currentEventID: 200) == 120)
        let rebooted = DriveIdentity(volumeID: "uuid:B", fseventsUUID: nil, bootUUID: "BOOT-2")
        #expect(rebooted.resumableEventID(from: exfatHeader, currentEventID: 200) == nil)
        let rebootedWithFS = DriveIdentity(volumeID: "uuid:B", fseventsUUID: "FS-NEW", bootUUID: "BOOT-2")
        #expect(rebootedWithFS.resumableEventID(from: exfatHeader, currentEventID: 200) == nil)
    }

    @Test func historyDoneFlagIsIgnoredByFileIndexChanges() {
        var changes = FileIndexChanges()
        changes.record("/Volumes/BigDrive", flags: UInt32(kFSEventStreamEventFlagHistoryDone))
        #expect(changes.isEmpty)
    }

    @Test @MainActor func restartReusesDriveCacheAndExplicitRebuildForcesRescan() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("DriveCacheE2E-\(UUID().uuidString)")
        let driveRoot = base.appendingPathComponent("FakeDrive")
        let cacheDir = base.appendingPathComponent("Cache")
        try fm.createDirectory(at: driveRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let initialFile = driveRoot.appendingPathComponent("archive_2026.mkv")
        try Data().write(to: initialFile)

        let identity = DriveIdentity(volumeID: "uuid:FAKE-22TB", fseventsUUID: nil, bootUUID: nil)
        let cache = DriveIndexCache(directory: cacheDir)

        func waitForDriveReady(_ index: FileIndex) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while (index.isIndexing || index.isScanningDrives) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(!index.isIndexing && !index.isScanningDrives)
        }

        func waitForCacheFile() async throws {
            let url = cache.cacheURL(for: identity.volumeID)
            let deadline = ContinuousClock.now + .seconds(10)
            while !fm.fileExists(atPath: url.path) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(fm.fileExists(atPath: url.path))
        }

        func searchPaths(_ index: FileIndex, _ query: String) async -> Set<String> {
            await withCheckedContinuation { continuation in
                index.search(query) { continuation.resume(returning: Set($0.map(\.path))) }
            }
        }

        // 1. 首次启动：全盘扫描并自动保存磁盘缓存。
        let first = FileIndex(
            mainRoots: [],
            externalRoots: { [driveRoot.path] },
            driveCache: cache,
            driveIdentity: { $0 == driveRoot.path ? identity : nil }
        )
        first.start()
        try await waitForDriveReady(first)
        try await waitForCacheFile()
        #expect(await searchPaths(first, "archive_2026") == [initialFile.path])
        first.stop()

        // 2. 退出后在磁盘上新增一个文件，再模拟重新打开 Mac顺：
        //    应直接从缓存恢复（不重扫磁盘，因此仅包含缓存里的旧文件，不触发耗时的全盘遍历）。
        let addedOffline = driveRoot.appendingPathComponent("offline_added.mkv")
        try Data().write(to: addedOffline)

        let second = FileIndex(
            mainRoots: [],
            externalRoots: { [driveRoot.path] },
            driveCache: cache,
            driveIdentity: { $0 == driveRoot.path ? identity : nil }
        )
        second.start()
        defer { second.stop() }
        try await waitForDriveReady(second)
        #expect(await searchPaths(second, "archive_2026") == [initialFile.path])
        #expect(await searchPaths(second, "offline_added").isEmpty)

        // 3. 点击“重新建立索引”（ignoreDriveCache: true）：强制全盘重扫，拾取新文件。
        second.rebuild(ignoreDriveCache: true)
        try await waitForDriveReady(second)
        #expect(await searchPaths(second, "offline_added") == [addedOffline.path])
    }

    @Test @MainActor func realMountedVolumeReusesCacheAndCatchesUpViaFSEvents() async throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("RealVolVerify-\(UUID().uuidString)")
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        let imagePath = workDir.appendingPathComponent("test.sparseimage").path
        let volName = "MSVerify\(UUID().uuidString.prefix(8))"
        let mountPath = "/Volumes/\(volName)"
        let cacheDir = workDir.appendingPathComponent("Cache")

        func runHdiutil(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            process.arguments = args
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }

        try runHdiutil(["create", "-size", "20m", "-fs", "APFS", "-volname", volName, "-type", "SPARSE", imagePath])
        try runHdiutil(["attach", imagePath])
        defer {
            let detach = Process()
            detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            detach.arguments = ["detach", "-force", mountPath]
            detach.standardOutput = Pipe()
            detach.standardError = Pipe()
            try? detach.run()
            detach.waitUntilExit()
            try? fm.removeItem(at: workDir)
        }

        let identity = try #require(DriveIdentity.current(for: mountPath))
        #expect(identity.volumeID.hasPrefix("uuid:"))
        #expect(identity.bootUUID != nil)

        let keptFile = mountPath + "/kept_photo.jpg"
        let deletedFile = mountPath + "/to_delete.txt"
        try Data("a".utf8).write(to: URL(fileURLWithPath: keptFile))
        try Data("b".utf8).write(to: URL(fileURLWithPath: deletedFile))

        let cache = DriveIndexCache(directory: cacheDir)

        func waitForReady(_ index: FileIndex) async throws {
            let deadline = ContinuousClock.now + .seconds(15)
            while (index.isIndexing || index.isScanningDrives) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(!index.isIndexing && !index.isScanningDrives)
        }

        func searchPaths(_ index: FileIndex, _ query: String) async -> Set<String> {
            await withCheckedContinuation { continuation in
                index.search(query) { continuation.resume(returning: Set($0.map(\.path))) }
            }
        }

        // 1. 首次启动：扫描真实挂载卷并落盘缓存。
        let first = FileIndex(mainRoots: [], externalRoots: { [mountPath] }, driveCache: cache)
        first.start()
        try await waitForReady(first)
        let cacheURL = cache.cacheURL(for: identity.volumeID)
        let cacheDeadline = ContinuousClock.now + .seconds(10)
        while !fm.fileExists(atPath: cacheURL.path) && ContinuousClock.now < cacheDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(fm.fileExists(atPath: cacheURL.path))
        #expect(await searchPaths(first, "kept_photo") == [keptFile])
        #expect(await searchPaths(first, "to_delete") == [deletedFile])
        first.stop()

        // 2. 模拟退出期间在真实卷上新增和删除文件。
        let refreshedIdentity = try #require(DriveIdentity.current(for: mountPath))
        let savedSnapshot = try #require(cache.load(root: mountPath, identity: refreshedIdentity))
        #expect(savedSnapshot.header.eventID > 0)
        #expect(refreshedIdentity.resumableEventID(from: savedSnapshot.header, currentEventID: FSEventsGetCurrentEventId()) != nil)

        let createdFile = mountPath + "/created_while_quit.txt"
        try Data("new".utf8).write(to: URL(fileURLWithPath: createdFile))
        try fm.removeItem(atPath: deletedFile)
        try await Task.sleep(for: .milliseconds(300))

        // 3. 重新启动：从缓存恢复，并通过真实 FSEvents 历史重放自动同步期间的增删。
        let second = FileIndex(mainRoots: [], externalRoots: { [mountPath] }, driveCache: cache)
        second.start()
        defer { second.stop() }
        try await waitForReady(second)

        let catchupDeadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < catchupDeadline {
            let added = await searchPaths(second, "created_while_quit")
            let removed = await searchPaths(second, "to_delete")
            if added == [createdFile] && removed.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await searchPaths(second, "kept_photo") == [keptFile])
        #expect(await searchPaths(second, "created_while_quit") == [createdFile])
        #expect(await searchPaths(second, "to_delete").isEmpty)
    }

    @Test func localIndexCacheRoundTripPreservesDisplayNamesPinyinAndDeniedPaths() throws {
        let fm = FileManager.default
        let cacheDir = fm.temporaryDirectory.appendingPathComponent("LocalIndexCacheTest-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: cacheDir) }

        let cache = LocalIndexCache(directory: cacheDir)
        let identity = LocalIndexIdentity(
            fseventsUUID: "MAIN-FS-UUID",
            bootUUID: "BOOT-UUID",
            osBuild: "macOS 15.0",
            preferredLanguage: "zh-Hans"
        )

        var appsEntries = FolderEntries()
        appsEntries.append(FileEntry(name: "Notes.app", isDirectory: true, isPackage: true, displayName: "备忘录"), mayDescend: false)
        appsEntries.compact()

        var docsEntries = FolderEntries()
        docsEntries.append(FileEntry(name: "年度总结.pdf", isDirectory: false, isPackage: false), mayDescend: false)
        docsEntries.compact()

        let roots = ["/Applications", "/Users/tester"]
        let original: [String: FolderEntries] = [
            "/Users/tester": docsEntries,
            "/Applications": appsEntries,
        ]

        #expect(!cache.hasSnapshot())
        let saved = cache.save(
            roots: roots.reversed(),
            identity: identity,
            eventID: 99_887,
            folders: original,
            deniedFolders: ["桌面"],
            deniedPaths: ["/Users/tester/Desktop"]
        )
        #expect(saved)
        #expect(cache.hasSnapshot())

        // 根目录顺序不同也应命中同一个快照。
        let loaded = try #require(cache.load(expectedRoots: roots))
        #expect(loaded.header.eventID == 99_887)
        #expect(loaded.header.deniedFolders == ["桌面"])
        #expect(loaded.header.deniedPaths == ["/Users/tester/Desktop"])
        #expect(loaded.folders["/Applications"] == appsEntries)
        #expect(loaded.folders["/Users/tester"] == docsEntries)

        let apps = try #require(loaded.folders["/Applications"])
        var matchedDisplay: [String?] = []
        apps.forEachMatch(FileMatcher.terms(of: "bwl"), depth: 1) { index, _ in
            matchedDisplay.append(apps.displayName(at: index))
        }
        #expect(matchedDisplay == ["备忘录"])

        // 搜索范围变化时视为失效（不删除原快照也不报错）。
        #expect(cache.load(expectedRoots: ["/Users/tester"]) == nil)
        #expect(cache.hasSnapshot())

        // 损坏的快照会被自动清理并返回 nil。
        try Data("bad-mslx".utf8).write(to: cache.snapshotURL)
        #expect(cache.load(expectedRoots: roots) == nil)
        #expect(!cache.hasSnapshot())
    }

    @Test func localIndexIdentityResumableEventIDValidatesContinuity() {
        let identity = LocalIndexIdentity(
            fseventsUUID: "DATA-FS-1",
            bootUUID: "BOOT-2",
            osBuild: "macOS 15.0",
            preferredLanguage: "zh-Hans"
        )
        let matching = LocalIndexCache.Header(
            roots: ["/Users/tester"],
            fseventsUUID: "DATA-FS-1",
            bootUUID: "BOOT-1",
            osBuild: "macOS 15.0",
            preferredLanguage: "zh-Hans",
            eventID: 800,
            savedAt: 0,
            folderCount: 1,
            fileCount: 1,
            deniedFolders: [],
            deniedPaths: []
        )
        #expect(identity.resumableEventID(from: matching, currentEventID: 1_000) == 800)
        #expect(identity.resumableEventID(from: matching, currentEventID: 799) == nil)

        let zeroEvent = LocalIndexCache.Header(
            roots: ["/Users/tester"],
            fseventsUUID: "DATA-FS-1",
            bootUUID: "BOOT-1",
            osBuild: "macOS 15.0",
            preferredLanguage: "zh-Hans",
            eventID: 0,
            savedAt: 0,
            folderCount: 1,
            fileCount: 1,
            deniedFolders: [],
            deniedPaths: []
        )
        #expect(identity.resumableEventID(from: zeroEvent, currentEventID: 1_000) == nil)

        let mismatchedFS = LocalIndexIdentity(
            fseventsUUID: "DATA-FS-2",
            bootUUID: "BOOT-2",
            osBuild: "macOS 15.0",
            preferredLanguage: "zh-Hans"
        )
        #expect(mismatchedFS.resumableEventID(from: matching, currentEventID: 1_000) == nil)
    }

    @Test func fileIndexChangesTracksHistoryDoneAndEventIDsWrapped() {
        var doneBatch = FileIndexChanges()
        doneBatch.record("/Users/tester", flags: UInt32(kFSEventStreamEventFlagHistoryDone))
        #expect(doneBatch.isEmpty)
        #expect(doneBatch.historyDone)
        #expect(!doneBatch.eventIDsWrapped)

        var wrappedBatch = FileIndexChanges()
        wrappedBatch.record("/Users/tester", flags: UInt32(kFSEventStreamEventFlagEventIdsWrapped))
        #expect(wrappedBatch.isEmpty)
        #expect(!wrappedBatch.historyDone)
        #expect(wrappedBatch.eventIDsWrapped)

        doneBatch.merge(wrappedBatch)
        #expect(doneBatch.historyDone && doneBatch.eventIDsWrapped && doneBatch.isEmpty)
    }

    @Test @MainActor func mainIndexReusesCacheAfterIdleUnloadAndCatchesUpViaRealFSEvents() async throws {
        let fm = FileManager.default
        let resolvedBasePtr = try #require(realpath(fm.temporaryDirectory.path, nil))
        defer { free(resolvedBasePtr) }
        let base = URL(fileURLWithPath: String(cString: resolvedBasePtr)).appendingPathComponent("MainCacheE2E-\(UUID().uuidString)")
        let mainRoot = base.appendingPathComponent("HomeRoot")
        let cacheDir = base.appendingPathComponent("IndexCache")
        try fm.createDirectory(at: mainRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let keptFile = mainRoot.appendingPathComponent("kept_note.md")
        let deletedFile = mainRoot.appendingPathComponent("removed_while_unloaded.txt")
        try Data("keep".utf8).write(to: keptFile)
        try Data("bye".utf8).write(to: deletedFile)

        let cache = LocalIndexCache(directory: cacheDir)

        func waitForReady(_ index: FileIndex) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while index.isIndexing && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(!index.isIndexing)
        }

        func searchPaths(_ index: FileIndex, _ query: String) async -> Set<String> {
            await withCheckedContinuation { continuation in
                index.search(query) { continuation.resume(returning: Set($0.map(\.path))) }
            }
        }

        // 1. 首次冷扫并保存主盘快照。
        let first = FileIndex(mainRoots: [mainRoot.path], recentFolders: [], driveCache: nil, mainCache: cache)
        first.includeExternalDrives = false
        first.start()
        try await waitForReady(first)

        let cacheDeadline = ContinuousClock.now + .seconds(10)
        while !cache.hasSnapshot() && ContinuousClock.now < cacheDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(cache.hasSnapshot())
        #expect(await searchPaths(first, "kept_note") == [keptFile.path])
        #expect(await searchPaths(first, "removed_while_unloaded") == [deletedFile.path])

        // 2. 模拟闲置卸载：释放内存索引，同时保留主盘磁盘快照。
        first.releaseIdleMemory()
        #expect(!first.isStarted)
        #expect(cache.hasSnapshot())

        // 在卸载期间修改磁盘文件。
        let createdFile = mainRoot.appendingPathComponent("created_while_unloaded.txt")
        try Data("new".utf8).write(to: createdFile)
        try fm.removeItem(at: deletedFile)
        try await Task.sleep(for: .milliseconds(300))

        // 3. 再次启动（模拟再次呼出搜索）：瞬间恢复快照，并通过 FSEvents 历史重放自动追赶期间增删。
        let second = FileIndex(mainRoots: [mainRoot.path], recentFolders: [], driveCache: nil, mainCache: cache)
        second.includeExternalDrives = false
        second.start()
        defer { second.stop() }
        try await waitForReady(second)

        let catchupDeadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < catchupDeadline {
            let added = await searchPaths(second, "created_while_unloaded")
            let removed = await searchPaths(second, "removed_while_unloaded")
            if added == [createdFile.path] && removed.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await searchPaths(second, "kept_note") == [keptFile.path])
        #expect(await searchPaths(second, "created_while_unloaded") == [createdFile.path])
        #expect(await searchPaths(second, "removed_while_unloaded").isEmpty)

        // 4. 手动点击“重新建立索引”（ignoreDriveCache: true）：绕过缓存强制重扫并刷新磁盘快照。
        let forcedFile = mainRoot.appendingPathComponent("forced_rebuild_check.md")
        try Data("forced".utf8).write(to: forcedFile)
        second.rebuild(ignoreDriveCache: true)
        try await waitForReady(second)
        #expect(await searchPaths(second, "forced_rebuild_check") == [forcedFile.path])
    }

    @Test @MainActor func mainIndexSilentlyReconcilesWhenSnapshotIdentityIsNotResumable() async throws {
        let fm = FileManager.default
        let resolvedBasePtr = try #require(realpath(fm.temporaryDirectory.path, nil))
        defer { free(resolvedBasePtr) }
        let base = URL(fileURLWithPath: String(cString: resolvedBasePtr)).appendingPathComponent("MainReconcile-\(UUID().uuidString)")
        let mainRoot = base.appendingPathComponent("HomeRoot")
        let cacheDir = base.appendingPathComponent("IndexCache")
        try fm.createDirectory(at: mainRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let oldFile = mainRoot.appendingPathComponent("stale_removed.txt")
        let keptFile = mainRoot.appendingPathComponent("persistent_file.txt")
        try Data("1".utf8).write(to: oldFile)
        try Data("2".utf8).write(to: keptFile)

        let cache = LocalIndexCache(directory: cacheDir)
        let savedIdentity = LocalIndexIdentity(
            fseventsUUID: "OLD-FS-UUID",
            bootUUID: "OLD-BOOT",
            osBuild: "macOS 15.0",
            preferredLanguage: "zh-Hans"
        )
        let newIdentity = LocalIndexIdentity(
            fseventsUUID: "NEW-FS-UUID",
            bootUUID: "NEW-BOOT",
            osBuild: "macOS 15.0",
            preferredLanguage: "zh-Hans"
        )

        var entries = FolderEntries()
        entries.append(FileEntry(name: oldFile.lastPathComponent, isDirectory: false, isPackage: false), mayDescend: false)
        entries.append(FileEntry(name: keptFile.lastPathComponent, isDirectory: false, isPackage: false), mayDescend: false)
        entries.compact()
        #expect(cache.save(roots: [mainRoot.path], identity: savedIdentity, eventID: 12_345, folders: [mainRoot.path: entries]))

        // 在离线期间删除 oldFile、新增 offlineAdded。
        try fm.removeItem(at: oldFile)
        let offlineAdded = mainRoot.appendingPathComponent("offline_reconciled.txt")
        try Data("3".utf8).write(to: offlineAdded)

        let index = FileIndex(
            mainRoots: [mainRoot.path],
            recentFolders: [],
            driveCache: nil,
            mainCache: cache,
            mainIdentity: { _ in newIdentity }
        )
        index.includeExternalDrives = false
        index.start()
        defer { index.stop() }

        func searchPaths(_ query: String) async -> Set<String> {
            await withCheckedContinuation { continuation in
                index.search(query) { continuation.resume(returning: Set($0.map(\.path))) }
            }
        }

        // 先瞬间恢复使旧快照立即可搜，同时后台静默核对会很快补齐新增文件并清理已删除文件。
        let readyDeadline = ContinuousClock.now + .seconds(10)
        while index.isIndexing && ContinuousClock.now < readyDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!index.isIndexing)
        #expect(await searchPaths("persistent_file") == [keptFile.path])

        let reconcileDeadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < reconcileDeadline {
            let added = await searchPaths("offline_reconciled")
            let stale = await searchPaths("stale_removed")
            if added == [offlineAdded.path] && stale.isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(await searchPaths("offline_reconciled") == [offlineAdded.path])
        #expect(await searchPaths("stale_removed").isEmpty)
    }
}
