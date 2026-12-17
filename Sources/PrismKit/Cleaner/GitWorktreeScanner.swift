// SPDX-License-Identifier: MIT

import Darwin
import Foundation

enum GitWorktreeStatus: String, Equatable, Hashable, Sendable {
    case mergedAndClean
    case prunable
    case mergedWithChanges
    case unmerged
    case locked

    var title: String {
        switch self {
        case .mergedAndClean: L("已合并 · 无改动")
        case .prunable: L("失效登记")
        case .mergedWithChanges: L("已合并 · 有未提交改动")
        case .unmerged: L("未合并提交")
        case .locked: L("已锁定")
        }
    }
}

struct GitWorktreeItem: Identifiable, Equatable, Sendable {
    let id: String
    let repoName: String
    let repoPath: String
    let worktreeName: String
    let worktreePath: String
    let displayPath: String
    let branchName: String
    let baseBranchName: String
    let headShortSHA: String
    let status: GitWorktreeStatus
    let dirtyFileCount: Int
    let aheadCommitCount: Int
    let estimatedBytes: Int64
    let sizeText: String
    let modifiedAt: Date?

    var isSafeToRemove: Bool {
        status == .mergedAndClean || status == .prunable
    }

    func toPreviewItem() -> MolePreviewItem {
        MolePreviewItem(
            id: id,
            section: "worktree",
            title: "\(repoName) / \(worktreeName)",
            path: worktreePath,
            sizeText: sizeText,
            estimatedBytes: estimatedBytes
        )
    }
}

/// 已合并 / 失效 Git Worktree 扫描器：
/// - 正向遍历项目根目录与反向追踪 `~/.t3/worktrees`、`~/.claude/worktrees`、`~/.codex/worktrees` 及隐藏 `*worktree*` 目录内的 `.git` 文件。
/// - 基于 `git worktree list --porcelain`、`merge-base --is-ancestor`、`git cherry`（支持 Squash/Rebase 等价合并）与 `git status` 精准识别已合并且无未提交改动的冗余 Worktree。
enum GitWorktreeScanner {
    private struct PorcelainWorktree {
        let path: String
        let headSHA: String
        let branchRef: String?
        let isDetached: Bool
        let isLocked: Bool
        let isPrunable: Bool
    }

    private struct WorktreeEvaluationTarget: Sendable {
        let repoPath: String
        let repoName: String
        let baseBranch: String
        let worktreePath: String
        let headSHA: String
        let branchName: String
        let isLocked: Bool
        let isPrunable: Bool
    }

    static func defaultReverseSearchContainers(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String] {
        let home = CleanerByteCalculator.standardizedPath(homeDirectory.path)
        return [
            "\(home)/.t3/worktrees",
            "\(home)/.claude/worktrees",
            "\(home)/.codex/worktrees",
            "\(home)/.cursor/worktrees",
        ]
    }

    static func scan(
        roots: [String],
        extraWorktreeContainers: [String]? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        whitelistPatterns: [String] = [],
        onProgress: @escaping @Sendable (String, Int64) -> Void = { _, _ in }
    ) async -> [GitWorktreeItem] {
        let containers = extraWorktreeContainers ?? defaultReverseSearchContainers(homeDirectory: homeDirectory)
        let repoPaths = discoverMainRepositories(
            roots: roots,
            extraWorktreeContainers: containers,
            homeDirectory: homeDirectory
        )
        guard !repoPaths.isEmpty, !Task.isCancelled else {
            onProgress("", 0)
            return []
        }

        var targets: [WorktreeEvaluationTarget] = []
        var seenWorktreeCanonical: Set<String> = []

        for repoPath in repoPaths {
            if Task.isCancelled { break }
            let stanzas = listPorcelainWorktrees(repoPath: repoPath)
            guard stanzas.count > 1 else { continue }

            let mainRepoPath = CleanerByteCalculator.standardizedPath(stanzas[0].path)
            let repoName = (mainRepoPath as NSString).lastPathComponent
            let baseBranch = resolveBaseBranch(repoPath: mainRepoPath)

            for wt in stanzas.dropFirst() {
                let wtStd = CleanerByteCalculator.standardizedPath(wt.path)
                guard !wtStd.isEmpty else { continue }
                guard MoleSelectedPathGuard.isSafeSelectedPath(wtStd, homeDirectory: homeDirectory) else { continue }
                if whitelistPatterns.contains(where: {
                    MoleWhitelistStore.matches(path: wtStd, pattern: $0, homeDirectory: homeDirectory)
                }) {
                    continue
                }

                let key = canonicalPathKey(wtStd)
                guard seenWorktreeCanonical.insert(key).inserted else { continue }

                let branchDisplay: String = {
                    if let ref = wt.branchRef, !ref.isEmpty {
                        return ref.hasPrefix("refs/heads/")
                            ? String(ref.dropFirst("refs/heads/".count))
                            : ref
                    }
                    return wt.isDetached ? L("分离头指针") : L("未知分支")
                }()

                targets.append(WorktreeEvaluationTarget(
                    repoPath: mainRepoPath,
                    repoName: repoName,
                    baseBranch: baseBranch,
                    worktreePath: wtStd,
                    headSHA: wt.headSHA,
                    branchName: branchDisplay,
                    isLocked: wt.isLocked,
                    isPrunable: wt.isPrunable
                ))
            }
        }

        guard !targets.isEmpty, !Task.isCancelled else {
            onProgress("", 0)
            return []
        }

        onProgress(targets.first?.repoName ?? "", 0)

        let maxConcurrency = min(6, max(2, ProcessInfo.processInfo.activeProcessorCount))
        let items = await withTaskGroup(of: GitWorktreeItem?.self, returning: [GitWorktreeItem].self) { group in
            var index = 0
            var results: [GitWorktreeItem] = []

            func enqueue(_ target: WorktreeEvaluationTarget) {
                group.addTask(priority: .userInitiated) {
                    await evaluateWorktree(target, homeDirectory: homeDirectory)
                }
            }

            while index < min(maxConcurrency, targets.count) {
                enqueue(targets[index])
                index += 1
            }

            var cumulative: Int64 = 0
            while let evaluated = await group.next() {
                if let item = evaluated {
                    results.append(item)
                    cumulative += max(0, item.estimatedBytes)
                    onProgress("\(item.repoName) / \(item.worktreeName)", cumulative)
                }
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if index < targets.count {
                    enqueue(targets[index])
                    index += 1
                }
            }
            return results
        }

        let totalBytes = items.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
        onProgress("", totalBytes)

        return items.sorted { lhs, rhs in
            if lhs.isSafeToRemove != rhs.isSafeToRemove {
                return lhs.isSafeToRemove && !rhs.isSafeToRemove
            }
            if lhs.estimatedBytes != rhs.estimatedBytes {
                return lhs.estimatedBytes > rhs.estimatedBytes
            }
            return lhs.repoName.localizedStandardCompare(rhs.repoName) == .orderedAscending
        }
    }

    static func pruneWorktrees(in repoPaths: Set<String>) async {
        for repo in repoPaths where !repo.isEmpty {
            _ = runGitSync(["-C", repo, "worktree", "prune"], timeoutSeconds: 8)
        }
    }

    // MARK: - 双向发现主仓库

    private static func discoverMainRepositories(
        roots: [String],
        extraWorktreeContainers: [String],
        homeDirectory: URL
    ) -> [String] {
        var repoCanonical: Set<String> = []
        var repos: [String] = []

        func addMainRepo(_ rawPath: String) {
            let std = CleanerByteCalculator.standardizedPath(rawPath)
            var st = stat()
            guard Darwin.lstat(std, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return }
            let canonical = canonicalPathKey(std)
            if repoCanonical.insert(canonical).inserted {
                repos.append(std)
            }
        }

        let expandedRoots = (roots + extraWorktreeContainers).map { raw in
            CleanerByteCalculator.standardizedPath(MoleModuleParsers.expandHomePath(raw, homeDirectory: homeDirectory))
        }

        var visitedDirs: Set<String> = []
        var queue: [(path: String, depth: Int)] = []
        for r in expandedRoots {
            var st = stat()
            if Darwin.lstat(r, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
                queue.append((r, 0))
            }
        }

        let skipHeavyDirs: Set<String> = [
            "target", "node_modules", ".build", "DerivedData", "Pods",
            "vendor", ".venv", "venv", ".dart_tool", ".gradle", "__pycache__",
            ".cargo", ".rustup",
        ]

        while !queue.isEmpty {
            if Task.isCancelled { break }
            let current = queue.removeFirst()
            let canonical = canonicalPathKey(current.path)
            guard visitedDirs.insert(canonical).inserted else { continue }

            let dotGitPath = "\(current.path)/.git"
            var gitStat = stat()
            if Darwin.lstat(dotGitPath, &gitStat) == 0 {
                let kind = gitStat.st_mode & S_IFMT
                if kind == S_IFDIR {
                    addMainRepo(current.path)
                } else if kind == S_IFREG {
                    if let resolvedMain = parseMainRepoFromWorktreeGitFile(dotGitPath) {
                        addMainRepo(resolvedMain)
                    }
                    // Worktree 本身不继续向其嵌套子目录搜寻（除其自身 .cindy-worktrees 也不太可能）
                }
            }

            guard current.depth < 4 else { continue }
            for subdir in readSubdirs(path: current.path) {
                if subdir == ".git" || skipHeavyDirs.contains(subdir) { continue }
                if subdir.hasSuffix(".app") || subdir.hasSuffix(".xcodeproj") || subdir.hasSuffix(".xcworkspace") {
                    continue
                }
                if subdir.hasPrefix(".") && !subdir.lowercased().contains("worktree") {
                    continue
                }
                queue.append(("\(current.path)/\(subdir)", current.depth + 1))
            }
        }

        return repos
    }

    private static func parseMainRepoFromWorktreeGitFile(_ gitFilePath: String) -> String? {
        guard let text = try? String(contentsOfFile: gitFilePath, encoding: .utf8) else { return nil }
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("gitdir:") else { continue }
            var target = String(trimmed.dropFirst("gitdir:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !target.hasPrefix("/") {
                let parent = (gitFilePath as NSString).deletingLastPathComponent
                target = "\(parent)/\(target)"
            }
            let std = CleanerByteCalculator.standardizedPath(target)
            if let range = std.range(of: "/.git/worktrees/") {
                return String(std[..<range.lowerBound])
            }
        }
        return nil
    }

    // MARK: - 单个 Worktree 状态与体积评估

    private static func evaluateWorktree(
        _ target: WorktreeEvaluationTarget,
        homeDirectory: URL
    ) async -> GitWorktreeItem? {
        if Task.isCancelled { return nil }
        let wtName = (target.worktreePath as NSString).lastPathComponent
        let display = MoleModuleParsers.abbreviateHomePath(target.worktreePath, homeDirectory: homeDirectory)
        let shortSHA = String(target.headSHA.prefix(8))

        var st = stat()
        let exists = Darwin.lstat(target.worktreePath, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR

        if target.isPrunable || !exists {
            let bytes = exists ? await FastDirectorySizer.directorySize(path: target.worktreePath) : 0
            return GitWorktreeItem(
                id: target.worktreePath,
                repoName: target.repoName,
                repoPath: target.repoPath,
                worktreeName: wtName,
                worktreePath: target.worktreePath,
                displayPath: display,
                branchName: target.branchName,
                baseBranchName: target.baseBranch,
                headShortSHA: shortSHA,
                status: .prunable,
                dirtyFileCount: 0,
                aheadCommitCount: 0,
                estimatedBytes: bytes,
                sizeText: CleanerByteFormatter.format(bytes),
                modifiedAt: exists ? FastDirectorySizer.latestModificationDate(at: target.worktreePath, maxDepth: 1) : nil
            )
        }

        let bytes = await FastDirectorySizer.directorySize(path: target.worktreePath)
        guard !Task.isCancelled else { return nil }
        let modifiedAt = FastDirectorySizer.latestModificationDate(at: target.worktreePath, maxDepth: 2)

        if target.isLocked {
            return GitWorktreeItem(
                id: target.worktreePath,
                repoName: target.repoName,
                repoPath: target.repoPath,
                worktreeName: wtName,
                worktreePath: target.worktreePath,
                displayPath: display,
                branchName: target.branchName,
                baseBranchName: target.baseBranch,
                headShortSHA: shortSHA,
                status: .locked,
                dirtyFileCount: 0,
                aheadCommitCount: 0,
                estimatedBytes: bytes,
                sizeText: CleanerByteFormatter.format(bytes),
                modifiedAt: modifiedAt
            )
        }

        let dirtyCount = countDirtyFiles(worktreePath: target.worktreePath)
        let mergeCheck = checkMerged(
            repoPath: target.repoPath,
            wtHeadSHA: target.headSHA,
            baseBranch: target.baseBranch
        )

        let status: GitWorktreeStatus = {
            if mergeCheck.isMerged {
                return dirtyCount == 0 ? .mergedAndClean : .mergedWithChanges
            }
            return .unmerged
        }()

        return GitWorktreeItem(
            id: target.worktreePath,
            repoName: target.repoName,
            repoPath: target.repoPath,
            worktreeName: wtName,
            worktreePath: target.worktreePath,
            displayPath: display,
            branchName: target.branchName,
            baseBranchName: target.baseBranch,
            headShortSHA: shortSHA,
            status: status,
            dirtyFileCount: dirtyCount,
            aheadCommitCount: mergeCheck.aheadCommits,
            estimatedBytes: bytes,
            sizeText: CleanerByteFormatter.format(bytes),
            modifiedAt: modifiedAt
        )
    }

    private static func listPorcelainWorktrees(repoPath: String) -> [PorcelainWorktree] {
        let res = runGitSync(["-C", repoPath, "worktree", "list", "--porcelain"], timeoutSeconds: 8)
        guard res.exitCode == 0 else { return [] }

        var result: [PorcelainWorktree] = []
        var curPath: String?
        var curHead = ""
        var curBranch: String?
        var curDetached = false
        var curLocked = false
        var curPrunable = false

        func flush() {
            guard let path = curPath else { return }
            result.append(PorcelainWorktree(
                path: path,
                headSHA: curHead,
                branchRef: curBranch,
                isDetached: curDetached,
                isLocked: curLocked,
                isPrunable: curPrunable
            ))
            curPath = nil
            curHead = ""
            curBranch = nil
            curDetached = false
            curLocked = false
            curPrunable = false
        }

        for rawLine in res.output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                flush()
                continue
            }
            if line.hasPrefix("worktree ") {
                curPath = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("HEAD ") {
                curHead = String(line.dropFirst("HEAD ".count))
            } else if line.hasPrefix("branch ") {
                curBranch = String(line.dropFirst("branch ".count))
            } else if line == "detached" {
                curDetached = true
            } else if line == "locked" || line.hasPrefix("locked ") {
                curLocked = true
            } else if line == "prunable" || line.hasPrefix("prunable ") {
                curPrunable = true
            }
        }
        flush()
        return result
    }

    private static func resolveBaseBranch(repoPath: String) -> String {
        let originHead = runGitSync(
            ["-C", repoPath, "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"],
            timeoutSeconds: 4
        )
        if originHead.exitCode == 0 {
            let sym = originHead.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sym.isEmpty, refExists(repoPath: repoPath, ref: sym) {
                return sym
            }
        }

        for candidate in ["origin/main", "origin/master", "main", "master", "HEAD"] {
            if refExists(repoPath: repoPath, ref: candidate) {
                return candidate
            }
        }
        return "HEAD"
    }

    private static func refExists(repoPath: String, ref: String) -> Bool {
        runGitSync(["-C", repoPath, "rev-parse", "--verify", "--quiet", ref], timeoutSeconds: 4).exitCode == 0
    }

    private static func countDirtyFiles(worktreePath: String) -> Int {
        let res = runGitSync(["-C", worktreePath, "status", "--porcelain", "--untracked-files=normal"], timeoutSeconds: 8)
        guard res.exitCode == 0 else { return 0 }
        return res.output
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count
    }

    private static func checkMerged(
        repoPath: String,
        wtHeadSHA: String,
        baseBranch: String
    ) -> (isMerged: Bool, aheadCommits: Int) {
        guard !wtHeadSHA.isEmpty else { return (false, 0) }

        if runGitSync(["-C", repoPath, "merge-base", "--is-ancestor", wtHeadSHA, baseBranch], timeoutSeconds: 5).exitCode == 0 {
            return (true, 0)
        }

        if baseBranch != "HEAD",
           runGitSync(["-C", repoPath, "merge-base", "--is-ancestor", wtHeadSHA, "HEAD"], timeoutSeconds: 5).exitCode == 0
        {
            return (true, 0)
        }

        // 支持 Squash Merge / Rebase 后提交 SHA 不同但补丁已等价合入的情况
        let cherry = runGitSync(["-C", repoPath, "cherry", baseBranch, wtHeadSHA], timeoutSeconds: 6)
        if cherry.exitCode == 0 {
            let lines = cherry.output
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let unmergedCommits = lines.filter { $0.hasPrefix("+") }.count
            if !lines.isEmpty && unmergedCommits == 0 {
                return (true, 0)
            }
            if unmergedCommits > 0 {
                return (false, unmergedCommits)
            }
        }

        let revCount = runGitSync(["-C", repoPath, "rev-list", "--count", "\(baseBranch)..\(wtHeadSHA)"], timeoutSeconds: 5)
        let ahead = Int(revCount.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return (false, ahead)
    }

    // MARK: - POSIX 与 Git 进程辅助

    private static func runGitSync(_ arguments: [String], timeoutSeconds: TimeInterval) -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return (-1, "")
        }

        let timeoutItem = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeoutItem.cancel()
        let text = String(data: data, encoding: .utf8) ?? ""
        return (process.terminationStatus, text)
    }

    private static func readSubdirs(path: String) -> [String] {
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return [] }
        guard let dir = Darwin.fdopendir(fd) else {
            Darwin.close(fd)
            return []
        }

        var subdirs: [String] = []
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
                if Darwin.fstatat(fd, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0,
                   (childStat.st_mode & S_IFMT) == S_IFDIR
                {
                    subdirs.append(name)
                }
            }
        }
        Darwin.closedir(dir)
        return subdirs
    }

    private static func canonicalPathKey(_ standardizedPath: String) -> String {
        if let realPtr = Darwin.realpath(standardizedPath, nil) {
            let resolved = String(cString: realPtr)
            Darwin.free(realPtr)
            return CleanerByteCalculator.standardizedPath(resolved)
        }
        return standardizedPath
    }
}
