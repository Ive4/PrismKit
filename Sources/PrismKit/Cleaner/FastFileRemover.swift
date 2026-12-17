// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// 高吞吐并发清理执行器：
/// - 移入废纸篓：大批量时通过同卷原子 `rename` 打包移入废纸篓批目录，受 TCC 或跨卷限制自动降级并发 `FileManager.trashItem`。
/// - 永久删除：基于 POSIX `open`/`fdopendir`/`unlinkat` + 双层并发 TaskGroup 极速清理深层缓存目录，遇到异常自动回退 `FileManager`。
enum FastFileRemover {
    private struct IndependentTarget: Sendable {
        let item: MolePreviewItem
        let standardizedPath: String
        let isInsideTrash: Bool
        let coveredDescendants: [MolePreviewItem]
    }

    private final class ProgressThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var completed = 0
        private var freedBytes: Int64 = 0
        private var lastEmit: CFAbsoluteTime = 0
        private let total: Int
        private let handler: @Sendable (String, Int, Int, Int64) -> Void

        init(total: Int, handler: @escaping @Sendable (String, Int, Int, Int64) -> Void) {
            self.total = total
            self.handler = handler
        }

        func advance(title: String, countDelta: Int, bytesDelta: Int64) {
            var snapshot: (Int, Int64)?
            lock.lock()
            completed += countDelta
            freedBytes += bytesDelta
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastEmit >= 0.05 || completed >= total {
                lastEmit = now
                snapshot = (completed, freedBytes)
            }
            lock.unlock()

            if let snapshot {
                handler(title, snapshot.0, total, snapshot.1)
            }
        }

        func finish() -> (completed: Int, freedBytes: Int64) {
            lock.lock()
            let c = completed
            let b = freedBytes
            lock.unlock()
            handler("", total, total, b)
            return (c, b)
        }
    }

    private final class SharedCounters: @unchecked Sendable {
        private let lock = NSLock()
        private var removedCount = 0
        private var freedBytes: Int64 = 0
        private var succeededIDs: Set<String> = []
        private var failedItems: [String] = []
        private var directTrashBlocked = false

        init(succeededIDs: Set<String>, failedItems: [String]) {
            self.succeededIDs = succeededIDs
            self.failedItems = failedItems
        }

        func isDirectTrashBlocked() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return directTrashBlocked
        }

        func markDirectTrashBlocked() {
            lock.lock()
            directTrashBlocked = true
            lock.unlock()
        }

        func recordSuccess(target: IndependentTarget) {
            lock.lock()
            removedCount += 1
            freedBytes += max(0, target.item.estimatedBytes)
            succeededIDs.insert(target.item.id)
            for child in target.coveredDescendants {
                succeededIDs.insert(child.id)
            }
            lock.unlock()
        }

        func recordFailure(_ message: String) {
            lock.lock()
            failedItems.append(message)
            lock.unlock()
        }

        func snapshot() -> (removed: Int, freed: Int64, succeeded: Set<String>, failed: [String]) {
            lock.lock()
            defer { lock.unlock() }
            return (removedCount, freedBytes, succeededIDs, failedItems)
        }
    }

    static func removeSelectedItems(
        _ items: [MolePreviewItem],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        trashDirectory: URL? = nil,
        mode: CleanerDeletionMode = .permanent,
        allowAppBundle: Bool = false,
        policy: CleanerRemovalPolicy? = nil,
        onProgress: @escaping @Sendable (String, Int, Int, Int64) -> Void = { _, _, _, _ in }
    ) async -> CleanerRunReport {
        let resolvedPolicy = policy ?? (allowAppBundle ? .uninstallOrLeftover : .standardCache)
        let fm = FileManager()
        let trashRoot = CleanerByteCalculator.standardizedPath(
            homeDirectory.appendingPathComponent(".Trash", isDirectory: true).path
        )
        let realUserTrash = CleanerByteCalculator.standardizedPath(
            (trashDirectory ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".Trash", isDirectory: true)).path
        )

        let sortedCandidates = items
            .compactMap { item -> (item: MolePreviewItem, path: String, components: [Substring])? in
                guard let rawPath = item.path else { return nil }
                let std = CleanerByteCalculator.standardizedPath(rawPath)
                return (item, std, std.split(separator: "/"))
            }
            .sorted { lhs, rhs in
                if lhs.path.count != rhs.path.count {
                    return lhs.path.count < rhs.path.count
                }
                return lhs.path < rhs.path
            }

        var initialSucceeded: Set<String> = []
        var initialFailed: [String] = []
        var roots: [IndependentTarget] = []
        var rootCoveredDescendants: [[MolePreviewItem]] = []
        var rootEntries: [(item: MolePreviewItem, path: String, components: [Substring], isInsideTrash: Bool)] = []

        for entry in sortedCandidates {
            let isSafe: Bool
            switch resolvedPolicy {
            case .standardCache:
                isSafe = MoleSelectedPathGuard.isSafeSelectedPath(entry.path, homeDirectory: homeDirectory)
            case .uninstallOrLeftover:
                isSafe = MoleSelectedPathGuard.isSafeUninstallPath(entry.path, homeDirectory: homeDirectory)
            case .explicitUserFile:
                isSafe = MoleSelectedPathGuard.isSafeExplicitUserFilePath(entry.path, homeDirectory: homeDirectory)
            }
            guard isSafe else {
                initialFailed.append(L("%@（受保护路径已跳过）", entry.item.title))
                continue
            }

            if let parentIdx = rootEntries.firstIndex(where: { entry.components.starts(with: $0.components) }) {
                rootCoveredDescendants[parentIdx].append(entry.item)
                continue
            }

            var st = stat()
            if lstat(entry.path, &st) != 0 && !fm.fileExists(atPath: entry.path) {
                initialSucceeded.insert(entry.item.id)
                continue
            }

            let insideTrash = entry.path == trashRoot || entry.path.hasPrefix(trashRoot + "/")
            rootEntries.append((entry.item, entry.path, entry.components, insideTrash))
            rootCoveredDescendants.append([])
        }

        roots.reserveCapacity(rootEntries.count)
        for idx in rootEntries.indices {
            let e = rootEntries[idx]
            roots.append(IndependentTarget(
                item: e.item,
                standardizedPath: e.path,
                isInsideTrash: e.isInsideTrash,
                coveredDescendants: rootCoveredDescendants[idx]
            ))
        }

        let totalCount = sortedCandidates.count
        if roots.isEmpty {
            onProgress("", totalCount, totalCount, 0)
            return CleanerRunReport(
                finishedAt: Date(),
                freedBytes: 0,
                removedItems: 0,
                skippedSystemCount: 0,
                failedItems: initialFailed,
                wasCancelled: Task.isCancelled,
                succeededIDs: initialSucceeded,
                deletionMode: mode
            )
        }

        onProgress(roots.first?.item.title ?? "", 0, totalCount, 0)

        let counters = SharedCounters(succeededIDs: initialSucceeded, failedItems: initialFailed)
        let progress = ProgressThrottle(total: totalCount, handler: onProgress)

        let nonTrashTargets = roots.filter { !$0.isInsideTrash }
        let trashTargets = roots.filter { $0.isInsideTrash }

        // 大批量移入废纸篓时尝试在 ~/.Trash 下建立批次目录并用同卷原子 rename 瞬移；若受 TCC 限制或跨卷自动回退
        var batchTrashDir: String?
        if mode == .trash && nonTrashTargets.count > 15 {
            batchTrashDir = createBatchTrashDirectory(in: realUserTrash)
            if batchTrashDir == nil {
                counters.markDirectTrashBlocked()
            }
        }

        let cpuCount = ProcessInfo.processInfo.activeProcessorCount
        let maxConcurrency = mode == .trash ? 8 : min(12, max(6, cpuCount))
        let orderedTargets = trashTargets + nonTrashTargets
        var wasCancelled = false

        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0

            func enqueueNext() {
                while nextIndex < orderedTargets.count {
                    if Task.isCancelled {
                        wasCancelled = true
                        return
                    }
                    let target = orderedTargets[nextIndex]
                    nextIndex += 1
                    group.addTask(priority: .userInitiated) {
                        if Task.isCancelled { return }
                        let errorMessage = await performRemoval(
                            of: target,
                            mode: mode,
                            realUserTrash: realUserTrash,
                            batchTrashDir: batchTrashDir,
                            counters: counters
                        )
                        if let errorMessage {
                            counters.recordFailure(errorMessage)
                            progress.advance(
                                title: target.item.title,
                                countDelta: 1 + target.coveredDescendants.count,
                                bytesDelta: 0
                            )
                        } else {
                            counters.recordSuccess(target: target)
                            progress.advance(
                                title: target.item.title,
                                countDelta: 1 + target.coveredDescendants.count,
                                bytesDelta: max(0, target.item.estimatedBytes)
                            )
                        }
                    }
                    if nextIndex >= maxConcurrency {
                        return
                    }
                }
            }

            enqueueNext()
            while await group.next() != nil {
                if Task.isCancelled {
                    wasCancelled = true
                    group.cancelAll()
                    break
                }
                if nextIndex < orderedTargets.count {
                    let target = orderedTargets[nextIndex]
                    nextIndex += 1
                    group.addTask(priority: .userInitiated) {
                        if Task.isCancelled { return }
                        let errorMessage = await performRemoval(
                            of: target,
                            mode: mode,
                            realUserTrash: realUserTrash,
                            batchTrashDir: batchTrashDir,
                            counters: counters
                        )
                        if let errorMessage {
                            counters.recordFailure(errorMessage)
                            progress.advance(
                                title: target.item.title,
                                countDelta: 1 + target.coveredDescendants.count,
                                bytesDelta: 0
                            )
                        } else {
                            counters.recordSuccess(target: target)
                            progress.advance(
                                title: target.item.title,
                                countDelta: 1 + target.coveredDescendants.count,
                                bytesDelta: max(0, target.item.estimatedBytes)
                            )
                        }
                    }
                }
            }
        }

        if Task.isCancelled {
            wasCancelled = true
        }

        // 若批次目录因回退未被使用而为空，随手清理
        if let batchTrashDir {
            _ = Darwin.rmdir(batchTrashDir)
        }

        _ = progress.finish()
        let snap = counters.snapshot()
        return CleanerRunReport(
            finishedAt: Date(),
            freedBytes: snap.freed,
            removedItems: snap.removed,
            skippedSystemCount: 0,
            failedItems: snap.failed,
            wasCancelled: wasCancelled,
            succeededIDs: snap.succeeded,
            deletionMode: mode
        )
    }

    private static func createBatchTrashDirectory(in trashDir: String) -> String? {
        var st = stat()
        guard lstat(trashDir, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let candidate = "\(trashDir)/PrismKit-Clean-\(stamp)-\(UUID().uuidString.prefix(4))"
        if Darwin.mkdir(candidate, 0o700) == 0 {
            return candidate
        }
        return nil
    }

    private static func performRemoval(
        of target: IndependentTarget,
        mode: CleanerDeletionMode,
        realUserTrash: String,
        batchTrashDir: String?,
        counters: SharedCounters
    ) async -> String? {
        let path = target.standardizedPath

        if mode == .trash && !target.isInsideTrash {
            // 优先使用同卷原子 rename 瞬移；如未获废纸篓写权限或跨卷则无缝降级到 FileManager.trashItem
            if !counters.isDirectTrashBlocked() {
                let destParent = batchTrashDir ?? realUserTrash
                if let renameOutcome = tryFastRenameToTrash(sourcePath: path, destinationDir: destParent) {
                    switch renameOutcome {
                    case .moved:
                        return nil
                    case .blockedByPermissions:
                        counters.markDirectTrashBlocked()
                    case .crossDevice:
                        break
                    }
                }
            }

            let fm = FileManager()
            do {
                try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                return nil
            } catch {
                var st = stat()
                if lstat(path, &st) != 0 && errno == ENOENT {
                    return nil
                }
                return "\(target.item.title): \(error.localizedDescription)"
            }
        }

        // 永久删除：先走零分配 POSIX 并发删，失败再由 FileManager 兜底并给出详细错误
        if await removePathFast(path) {
            return nil
        }
        let fm = FileManager()
        do {
            try fm.removeItem(atPath: path)
            return nil
        } catch {
            var st = stat()
            if lstat(path, &st) != 0 && errno == ENOENT {
                return nil
            }
            return "\(target.item.title): \(error.localizedDescription)"
        }
    }

    private enum TrashRenameOutcome {
        case moved
        case blockedByPermissions
        case crossDevice
    }

    private static func tryFastRenameToTrash(sourcePath: String, destinationDir: String) -> TrashRenameOutcome? {
        let baseName = (sourcePath as NSString).lastPathComponent
        guard !baseName.isEmpty else { return nil }

        var destPath = "\(destinationDir)/\(baseName)"
        var st = stat()
        if lstat(destPath, &st) == 0 {
            destPath = "\(destinationDir)/\(baseName)-\(UUID().uuidString.prefix(8))"
        }

        if Darwin.rename(sourcePath, destPath) == 0 {
            return .moved
        }

        let err = errno
        if err == ENOENT {
            var srcStat = stat()
            if lstat(sourcePath, &srcStat) != 0 && errno == ENOENT {
                return .moved
            }
            return .crossDevice
        }
        if err == EEXIST || err == ENOTEMPTY || err == EISDIR {
            let retryDest = "\(destinationDir)/\(baseName)-\(UUID().uuidString.prefix(8))"
            if Darwin.rename(sourcePath, retryDest) == 0 {
                return .moved
            }
            return .crossDevice
        }
        if err == EPERM || err == EACCES {
            return .blockedByPermissions
        }
        if err == EXDEV {
            return .crossDevice
        }
        return .crossDevice
    }

    private static func removePathFast(_ path: String) async -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            return errno == ENOENT
        }
        if (st.st_mode & S_IFMT) != S_IFDIR {
            if Darwin.unlink(path) == 0 { return true }
            return errno == ENOENT
        }
        return await removeDirectoryConcurrent(path: path, depth: 0)
    }

    /// 打开目录用于递归清理；若目录缺少当前用户读/写权限（如 Go `~/.go/pkg/mod` 的 `0555`），自动补齐 `0700` 以允许 `unlinkat`/`rmdir`。
    private static func openDirectoryWritableIfNeeded(path: String) -> Int32 {
        var fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if fd < 0 && (errno == EACCES || errno == EPERM) {
            _ = Darwin.chmod(path, 0o700)
            fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        }
        if fd >= 0 {
            var dirStat = stat()
            if Darwin.fstat(fd, &dirStat) == 0 && (dirStat.st_mode & S_IWUSR) == 0 {
                _ = Darwin.fchmod(fd, mode_t((dirStat.st_mode & 0o7777) | 0o700))
            }
        }
        return fd
    }

    private static func removeDirectoryConcurrent(path: String, depth: Int) async -> Bool {
        let fd = openDirectoryWritableIfNeeded(path: path)
        if fd < 0 {
            if errno == ENOENT { return true }
            if errno == ENOTDIR {
                return Darwin.unlink(path) == 0 || errno == ENOENT
            }
            return false
        }

        guard let dir = Darwin.fdopendir(fd) else {
            Darwin.close(fd)
            return false
        }

        var subdirs: [String] = []
        var cleanPass = true

        while let entry = Darwin.readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || name.isEmpty { continue }

            let dType = Int32(entry.pointee.d_type)
            if dType == DT_DIR {
                subdirs.append(name)
            } else if dType == DT_UNKNOWN {
                var childStat = stat()
                if Darwin.fstatat(fd, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0 {
                    if (childStat.st_mode & S_IFMT) == S_IFDIR {
                        subdirs.append(name)
                    } else if Darwin.unlinkat(fd, name, 0) != 0 && errno != ENOENT {
                        cleanPass = false
                    }
                }
            } else {
                if Darwin.unlinkat(fd, name, 0) != 0 && errno != ENOENT {
                    cleanPass = false
                }
            }
        }

        // 先关闭目录句柄再进入子目录，避免深层目录树耗尽文件描述符
        Darwin.closedir(dir)

        if depth <= 1 && subdirs.count >= 4 {
            let workerLimit = min(8, max(4, ProcessInfo.processInfo.activeProcessorCount))
            let childResults = await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
                var index = 0
                var allOK = true

                while index < min(workerLimit, subdirs.count) {
                    if Task.isCancelled { break }
                    let childPath = "\(path)/\(subdirs[index])"
                    index += 1
                    group.addTask(priority: .userInitiated) {
                        removeDirectorySync(path: childPath)
                    }
                }

                while let result = await group.next() {
                    if !result { allOK = false }
                    if Task.isCancelled {
                        group.cancelAll()
                        return false
                    }
                    if index < subdirs.count {
                        let childPath = "\(path)/\(subdirs[index])"
                        index += 1
                        group.addTask(priority: .userInitiated) {
                            removeDirectorySync(path: childPath)
                        }
                    }
                }
                return allOK
            }
            if !childResults { cleanPass = false }
        } else {
            for name in subdirs {
                if Task.isCancelled { return false }
                let childPath = "\(path)/\(name)"
                let ok: Bool
                if depth == 0 {
                    ok = await removeDirectoryConcurrent(path: childPath, depth: depth + 1)
                } else {
                    ok = removeDirectorySync(path: childPath)
                }
                if !ok { cleanPass = false }
            }
        }

        if Task.isCancelled { return false }
        if Darwin.rmdir(path) == 0 || errno == ENOENT {
            return cleanPass
        }
        return false
    }

    private static func removeDirectorySync(path: String) -> Bool {
        let fd = openDirectoryWritableIfNeeded(path: path)
        if fd < 0 {
            if errno == ENOENT { return true }
            if errno == ENOTDIR {
                return Darwin.unlink(path) == 0 || errno == ENOENT
            }
            return false
        }

        guard let dir = Darwin.fdopendir(fd) else {
            Darwin.close(fd)
            return false
        }

        var subdirs: [String] = []
        var cleanPass = true

        while let entry = Darwin.readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || name.isEmpty { continue }

            let dType = Int32(entry.pointee.d_type)
            if dType == DT_DIR {
                subdirs.append(name)
            } else if dType == DT_UNKNOWN {
                var childStat = stat()
                if Darwin.fstatat(fd, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0 {
                    if (childStat.st_mode & S_IFMT) == S_IFDIR {
                        subdirs.append(name)
                    } else if Darwin.unlinkat(fd, name, 0) != 0 && errno != ENOENT {
                        cleanPass = false
                    }
                }
            } else {
                if Darwin.unlinkat(fd, name, 0) != 0 && errno != ENOENT {
                    cleanPass = false
                }
            }
        }

        Darwin.closedir(dir)

        for name in subdirs {
            if !removeDirectorySync(path: "\(path)/\(name)") {
                cleanPass = false
            }
        }

        if Darwin.rmdir(path) == 0 || errno == ENOENT {
            return cleanPass
        }
        return false
    }
}

/// 极速原生安装包预扫描：并行扫描下载/桌面等目录中的 `.dmg` / `.pkg` / `.mpkg` / `.iso` / `.xip`，瞬时呈现候选列表。
enum FastInstallerScanner {
    private static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]

    struct ScanRoot: Sendable {
        let url: URL
        let label: String
    }

    static func defaultRoots(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [ScanRoot] {
        [
            ScanRoot(url: homeDirectory.appendingPathComponent("Downloads", isDirectory: true), label: "Downloads"),
            ScanRoot(url: homeDirectory.appendingPathComponent("Desktop", isDirectory: true), label: "Desktop"),
            ScanRoot(url: homeDirectory.appendingPathComponent("Documents", isDirectory: true), label: "Documents"),
            ScanRoot(url: homeDirectory.appendingPathComponent("Public", isDirectory: true), label: "Public"),
            ScanRoot(url: URL(fileURLWithPath: "/Users/Shared", isDirectory: true), label: "Shared"),
            ScanRoot(url: homeDirectory.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true), label: "Homebrew"),
            ScanRoot(
                url: homeDirectory.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Downloads", isDirectory: true),
                label: "iCloud"
            ),
        ]
    }

    static func scan(
        roots: [ScanRoot]? = nil,
        whitelistPatterns: [String] = [],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async -> [MoleInstallerItem] {
        let scanRoots = roots ?? defaultRoots(homeDirectory: homeDirectory)
        let results = await withTaskGroup(of: [MoleInstallerItem].self, returning: [MoleInstallerItem].self) { group in
            for root in scanRoots {
                group.addTask(priority: .userInitiated) {
                    scanRoot(root, whitelistPatterns: whitelistPatterns, homeDirectory: homeDirectory)
                }
            }
            var merged: [MoleInstallerItem] = []
            for await batch in group {
                merged.append(contentsOf: batch)
            }
            return merged
        }

        var seenPaths: Set<String> = []
        let deduped = results.filter { seenPaths.insert($0.path).inserted }
        return deduped.sorted { lhs, rhs in
            if lhs.estimatedBytes != rhs.estimatedBytes {
                return lhs.estimatedBytes > rhs.estimatedBytes
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func scanRoot(
        _ root: ScanRoot,
        whitelistPatterns: [String],
        homeDirectory: URL
    ) -> [MoleInstallerItem] {
        let fm = FileManager()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.url.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey,
        ]
        var found: [MoleInstallerItem] = []

        func inspectDir(_ dirURL: URL, depth: Int) {
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) else { return }

            for url in children {
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isSymbolicLink != true
                else { continue }

                if values.isDirectory == true {
                    if depth < 2 && url.pathExtension.lowercased() != "app" {
                        inspectDir(url, depth: depth + 1)
                    }
                    continue
                }

                guard values.isRegularFile == true else { continue }
                let ext = url.pathExtension.lowercased()
                guard installerExtensions.contains(ext) else { continue }

                let stdPath = CleanerByteCalculator.standardizedPath(url.path)
                if whitelistPatterns.contains(where: { MoleWhitelistStore.matches(path: stdPath, pattern: $0, homeDirectory: homeDirectory) }) {
                    continue
                }

                let size = Int64(values.fileSize ?? 0)
                found.append(MoleInstallerItem(
                    id: stdPath,
                    name: url.lastPathComponent,
                    path: stdPath,
                    sourceLabel: root.label,
                    sizeText: size > 0 ? CleanerByteFormatter.format(size) : L("未知大小"),
                    estimatedBytes: max(0, size),
                    modifiedAt: values.contentModificationDate
                ))
            }
        }

        inspectDir(root.url, depth: 1)
        return found
    }
}
