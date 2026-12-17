// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// 原生并发项目构建产物扫描引擎：
/// - 基于 Kondo 多语言项目标记策略（如 `Cargo.toml`、`Package.swift`、`package.json`、`pom.xml`、`build.gradle*` 等），绝不凭文件夹名称盲扫误删。
/// - 专门强化 Rust `target/`（含多平台 `desktop`/`mobile` 子目录、`xwin-cache`、标准 `CACHEDIR.TAG` 独立目标目录、Solana/Anchor `*-keypair.json` 私钥保护）。
/// - 自动穿透隐藏 Git Worktree 容器（如 `.cindy-worktrees`、`.worktrees`、`.claude/worktrees`）并解析 `.git/worktrees/*/gitdir` 发现外部关联工作区。
/// - 遍历完成后借助 `FastDirectorySizer` 并发测算百 GB 级产物真实磁盘占用并捕获最新构建活跃时间。
enum ProjectArtifactScanner {
    private struct ScanDirectoryNode {
        let path: String
        let depth: Int
        let inheritedWorktree: Bool
    }

    private struct DirectorySnapshot {
        let files: Set<String>
        let subdirs: [String]
    }

    private struct CandidateArtifact: Sendable {
        let path: String
        let projectDir: String
        let projectName: String
        let artifactKind: String
        let ecosystem: ProjectArtifactEcosystem
        let isWorktree: Bool
    }

    private struct ArtifactRule {
        let markersAny: Set<String>
        let artifactDirs: [String]
        let ecosystem: ProjectArtifactEcosystem
    }

    private final class ProgressThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var cumulativeBytes: Int64 = 0
        private var lastEmit: CFAbsoluteTime = 0
        private let handler: @Sendable (String, Int64) -> Void

        init(handler: @escaping @Sendable (String, Int64) -> Void) {
            self.handler = handler
        }

        func record(title: String, bytes: Int64, force: Bool = false) {
            var total: Int64 = 0
            var shouldEmit = false
            lock.lock()
            cumulativeBytes += max(0, bytes)
            total = cumulativeBytes
            let now = CFAbsoluteTimeGetCurrent()
            if force || (now - lastEmit >= 0.05) {
                lastEmit = now
                shouldEmit = true
            }
            lock.unlock()

            if shouldEmit {
                handler(title, total)
            }
        }
    }

    private static let cacheDirTagSignature = "Signature: 8a477f597d28d172789f06886806bc55"

    private static let skippedBundleExtensions: Set<String> = [
        "app", "framework", "xcassets", "xcodeproj", "xcworkspace",
        "bundle", "lproj", "photoslibrary", "appex", "pluginkit",
        "kext", "xpc", "playground",
    ]

    private static let heavyNonDescendNames: Set<String> = [
        "target", "node_modules", ".build", "DerivedData", "Pods",
        "vendor", ".venv", "venv", ".dart_tool", ".gradle", "__pycache__",
        ".next", ".nuxt", ".output", ".svelte-kit", ".turbo", ".vite",
        ".zig-cache", "zig-cache", "zig-out", "_build", "deps",
        ".stack-work", "dist-newstyle", "xwin-cache",
    ]

    private static let authoredManifestFiles: Set<String> = [
        "Cargo.toml", "Package.swift", "go.mod", "pom.xml",
        "build.gradle", "build.gradle.kts", "pyproject.toml",
    ]

    private static let tableRules: [ArtifactRule] = [
        ArtifactRule(
            markersAny: ["Cargo.toml"],
            artifactDirs: ["target", "xwin-cache"],
            ecosystem: .rust
        ),
        ArtifactRule(
            markersAny: ["Package.swift"],
            artifactDirs: [".build"],
            ecosystem: .swift
        ),
        ArtifactRule(
            markersAny: ["Podfile"],
            artifactDirs: ["Pods"],
            ecosystem: .swift
        ),
        ArtifactRule(
            markersAny: ["package.json", "pnpm-workspace.yaml", "turbo.json", "nx.json", "deno.json", "deno.jsonc"],
            artifactDirs: [
                "node_modules", ".next", ".nuxt", ".output", ".svelte-kit",
                ".astro", ".turbo", ".parcel-cache", ".vite", ".angular",
                ".cache", "storybook-static", "coverage",
            ],
            ecosystem: .nodejs
        ),
        ArtifactRule(
            markersAny: ["pyproject.toml", "setup.py", "setup.cfg", "requirements.txt", "Pipfile", "poetry.lock", "uv.lock"],
            artifactDirs: [
                ".venv", "venv", ".pytest_cache", ".mypy_cache",
                ".ruff_cache", ".tox", ".nox", "htmlcov", "__pycache__",
            ],
            ecosystem: .python
        ),
        ArtifactRule(
            markersAny: ["build.gradle", "build.gradle.kts"],
            artifactDirs: [".gradle", "build"],
            ecosystem: .jvm
        ),
        ArtifactRule(
            markersAny: ["build.sbt"],
            artifactDirs: ["target"],
            ecosystem: .jvm
        ),
        ArtifactRule(
            markersAny: ["pubspec.yaml"],
            artifactDirs: [".dart_tool", "build"],
            ecosystem: .flutter
        ),
        ArtifactRule(
            markersAny: ["CMakeLists.txt", "meson.build"],
            artifactDirs: [
                "cmake-build-debug", "cmake-build-release",
                "cmake-build-relwithdebinfo", "cmake-build-minsizerel",
            ],
            ecosystem: .cpp
        ),
        ArtifactRule(
            markersAny: ["build.zig"],
            artifactDirs: [".zig-cache", "zig-cache", "zig-out"],
            ecosystem: .zig
        ),
        ArtifactRule(
            markersAny: ["mix.exs"],
            artifactDirs: ["_build", "deps"],
            ecosystem: .elixir
        ),
        ArtifactRule(
            markersAny: ["project.godot"],
            artifactDirs: [".godot"],
            ecosystem: .game
        ),
    ]

    static func scan(
        roots: [String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        whitelistPatterns: [String] = [],
        minBytes: Int64 = 256 * 1024,
        maxDepth: Int = 6,
        onProgress: @escaping @Sendable (String, Int64) -> Void = { _, _ in }
    ) async -> [MolePurgeItem] {
        let resolvedRoots = resolveScanRoots(roots, homeDirectory: homeDirectory)
        guard !resolvedRoots.isEmpty else {
            onProgress("", 0)
            return []
        }

        let candidates = discoverCandidates(
            roots: resolvedRoots,
            homeDirectory: homeDirectory,
            whitelistPatterns: whitelistPatterns,
            maxDepth: maxDepth
        )
        guard !candidates.isEmpty, !Task.isCancelled else {
            onProgress("", 0)
            return []
        }

        onProgress(candidates.first?.projectName ?? "", 0)

        let progress = ProgressThrottle(handler: onProgress)
        let maxConcurrency = min(8, max(4, ProcessInfo.processInfo.activeProcessorCount))

        let measured = await withTaskGroup(of: MolePurgeItem?.self, returning: [MolePurgeItem].self) { group in
            var index = 0
            var items: [MolePurgeItem] = []

            func enqueue(_ candidate: CandidateArtifact) {
                group.addTask(priority: .userInitiated) {
                    guard !Task.isCancelled else { return nil }
                    let bytes = await FastDirectorySizer.directorySize(path: candidate.path)
                    guard !Task.isCancelled, bytes >= minBytes else { return nil }

                    let modifiedAt = FastDirectorySizer.latestModificationDate(at: candidate.path, maxDepth: 2)
                    progress.record(title: candidate.projectName, bytes: bytes)
                    let display = MoleModuleParsers.abbreviateHomePath(candidate.path, homeDirectory: homeDirectory)
                    return MolePurgeItem(
                        id: candidate.path,
                        projectName: candidate.projectName,
                        artifactKind: candidate.artifactKind,
                        displayPath: display,
                        path: candidate.path,
                        sizeText: CleanerByteFormatter.format(bytes),
                        estimatedBytes: bytes,
                        modifiedAt: modifiedAt,
                        ecosystem: candidate.ecosystem,
                        isWorktree: candidate.isWorktree
                    )
                }
            }

            while index < min(maxConcurrency, candidates.count) {
                if Task.isCancelled { break }
                enqueue(candidates[index])
                index += 1
            }

            while let item = await group.next() {
                if let item {
                    items.append(item)
                }
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if index < candidates.count {
                    enqueue(candidates[index])
                    index += 1
                }
            }

            return items
        }

        guard !Task.isCancelled else { return [] }

        let coveredInput = measured.map {
            MolePreviewItem(
                id: $0.id,
                section: "purge",
                title: $0.projectName,
                path: $0.path,
                sizeText: $0.sizeText,
                estimatedBytes: $0.estimatedBytes
            )
        }
        let coveredIDs = CleanerByteCalculator.coveredItemIDs(in: coveredInput)
        let deduped = measured.filter { !coveredIDs.contains($0.id) }
        let totalBytes = deduped.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
        onProgress("", totalBytes)

        return deduped.sorted { lhs, rhs in
            if lhs.estimatedBytes != rhs.estimatedBytes {
                return lhs.estimatedBytes > rhs.estimatedBytes
            }
            return lhs.projectName.localizedStandardCompare(rhs.projectName) == .orderedAscending
        }
    }

    // MARK: - 第一阶段：候选产物与隐藏 Worktree 发现

    private static func resolveScanRoots(_ rawRoots: [String], homeDirectory: URL) -> [String] {
        var seenCanonical: Set<String> = []
        var result: [String] = []
        for raw in rawRoots {
            let expanded = MoleModuleParsers.expandHomePath(raw, homeDirectory: homeDirectory)
            let std = CleanerByteCalculator.standardizedPath(expanded)
            var st = stat()
            guard Darwin.lstat(std, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFDIR
            else { continue }
            let canonical = canonicalPathKey(std)
            if seenCanonical.insert(canonical).inserted {
                result.append(std)
            }
        }
        return result
    }

    private static func discoverCandidates(
        roots: [String],
        homeDirectory: URL,
        whitelistPatterns: [String],
        maxDepth: Int
    ) -> [CandidateArtifact] {
        let canonicalHome = canonicalPathKey(CleanerByteCalculator.standardizedPath(homeDirectory.path))
        let standardizedHome = CleanerByteCalculator.standardizedPath(homeDirectory.path)
        var queue: [ScanDirectoryNode] = roots.map {
            ScanDirectoryNode(path: $0, depth: 0, inheritedWorktree: hasWorktreeComponent($0))
        }
        var visitedDirs: Set<String> = []
        var seenArtifactCanonical: Set<String> = []
        var candidates: [CandidateArtifact] = []

        while !queue.isEmpty {
            if Task.isCancelled { break }
            let node = queue.removeFirst()
            let canonicalDir = canonicalPathKey(node.path)
            guard visitedDirs.insert(canonicalDir).inserted else { continue }
            guard let snapshot = readDirectorySnapshot(path: node.path) else { continue }

            let dirIsWorktree = node.inheritedWorktree
                || snapshot.files.contains(".git")
                || hasWorktreeComponent(node.path)

            if snapshot.subdirs.contains(".git") {
                let externalWorktrees = discoverGitWorktrees(
                    repoDir: node.path,
                    homeDirectory: homeDirectory,
                    canonicalHome: canonicalHome,
                    standardizedHome: standardizedHome
                )
                for wtPath in externalWorktrees {
                    let wtCanonical = canonicalPathKey(wtPath)
                    if !visitedDirs.contains(wtCanonical) {
                        queue.append(ScanDirectoryNode(path: wtPath, depth: 0, inheritedWorktree: true))
                    }
                }
            }

            let subdirSet = Set(snapshot.subdirs)
            let matches = matchArtifacts(in: node.path, files: snapshot.files, subdirs: snapshot.subdirs, subdirSet: subdirSet)
            var matchedSubdirs: Set<String> = []

            for match in matches {
                matchedSubdirs.insert(match.subdir)
                let artifactPath = "\(node.path)/\(match.subdir)"
                let canonicalArtifact = canonicalPathKey(artifactPath)
                guard seenArtifactCanonical.insert(canonicalArtifact).inserted else { continue }

                guard isSafeArtifactCandidate(
                    path: artifactPath,
                    ecosystem: match.ecosystem,
                    kind: match.subdir,
                    homeDirectory: homeDirectory,
                    whitelistPatterns: whitelistPatterns
                ) else { continue }

                let projectName = deriveProjectName(
                    projectDir: node.path,
                    homeDirectory: homeDirectory
                )
                candidates.append(CandidateArtifact(
                    path: artifactPath,
                    projectDir: node.path,
                    projectName: projectName,
                    artifactKind: match.subdir,
                    ecosystem: match.ecosystem,
                    isWorktree: dirIsWorktree
                ))
            }

            guard node.depth < maxDepth else { continue }
            for subdir in snapshot.subdirs {
                if matchedSubdirs.contains(subdir) { continue }
                if heavyNonDescendNames.contains(subdir) { continue }
                if hasSkippedExtension(subdir) { continue }
                if !shouldDescendSubdir(subdir, parentPath: node.path) { continue }

                let childPath = "\(node.path)/\(subdir)"
                let childInheritedWorktree = dirIsWorktree || subdir.lowercased().contains("worktree")
                queue.append(ScanDirectoryNode(
                    path: childPath,
                    depth: node.depth + 1,
                    inheritedWorktree: childInheritedWorktree
                ))
            }
        }

        return candidates
    }

    private static func matchArtifacts(
        in dirPath: String,
        files: Set<String>,
        subdirs: [String],
        subdirSet: Set<String>
    ) -> [(subdir: String, ecosystem: ProjectArtifactEcosystem)] {
        var matched: [(subdir: String, ecosystem: ProjectArtifactEcosystem)] = []
        var claimedSubdirs: Set<String> = []

        func claim(_ name: String, ecosystem: ProjectArtifactEcosystem) {
            guard subdirSet.contains(name), claimedSubdirs.insert(name).inserted else { return }
            matched.append((name, ecosystem))
        }

        for rule in tableRules where !files.isDisjoint(with: rule.markersAny) {
            for artifactDir in rule.artifactDirs {
                claim(artifactDir, ecosystem: rule.ecosystem)
            }
        }

        if files.contains("package.json") {
            claim("dist", ecosystem: .nodejs)
        }
        if files.contains("pom.xml") && !files.contains("Cargo.toml") {
            claim("target", ecosystem: .jvm)
        }
        if !files.isDisjoint(with: ["CMakeLists.txt", "meson.build"]), subdirSet.contains("build") {
            let buildPath = "\(dirPath)/build"
            if isRegularFile("\(buildPath)/CMakeCache.txt") || isRegularFile("\(buildPath)/build.ninja") {
                claim("build", ecosystem: .cpp)
            }
        }
        if files.contains("composer.json"), subdirSet.contains("vendor") {
            if isRegularFile("\(dirPath)/vendor/autoload.php") {
                claim("vendor", ecosystem: .php)
            }
        }
        if files.contains(where: { $0.hasSuffix(".csproj") || $0.hasSuffix(".fsproj") }) {
            claim("bin", ecosystem: .dotnet)
            claim("obj", ecosystem: .dotnet)
        }
        if files.contains("stack.yaml") || files.contains(where: { $0.hasSuffix(".cabal") }) {
            claim(".stack-work", ecosystem: .haskell)
            claim("dist-newstyle", ecosystem: .haskell)
        }
        if subdirSet.contains("DerivedData"),
           subdirs.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") })
        {
            claim("DerivedData", ecosystem: .swift)
        }
        if subdirSet.contains("ProjectSettings"),
           isRegularFile("\(dirPath)/ProjectSettings/ProjectVersion.txt")
        {
            claim("Library", ecosystem: .game)
            claim("Temp", ecosystem: .game)
            claim("Obj", ecosystem: .game)
        }

        // 无同级 Cargo.toml 的独立 Rust target 目录（如 CARGO_TARGET_DIR）：通过 CACHEDIR.TAG + Cargo 指纹识别
        for subdir in subdirs where !claimedSubdirs.contains(subdir) {
            let subPath = "\(dirPath)/\(subdir)"
            if isStandaloneCargoTarget(at: subPath) {
                claim(subdir, ecosystem: .rust)
            }
        }

        return matched
    }

    private static func isStandaloneCargoTarget(at dirPath: String) -> Bool {
        let tagPath = "\(dirPath)/CACHEDIR.TAG"
        guard isRegularFile(tagPath) else { return false }

        let fd = Darwin.open(tagPath, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        var buffer = [UInt8](repeating: 0, count: 64)
        let bytesRead = Darwin.read(fd, &buffer, buffer.count)
        Darwin.close(fd)
        guard bytesRead >= cacheDirTagSignature.utf8.count else { return false }

        let prefix = String(decoding: buffer[0..<bytesRead], as: UTF8.self)
        guard prefix.hasPrefix(cacheDirTagSignature) else { return false }

        let markers = [".rustc_info.json", ".cargo-lock", ".fingerprint", "debug", "release"]
        return markers.contains { entryExists(at: "\(dirPath)/\($0)") }
    }

    private static func discoverGitWorktrees(
        repoDir: String,
        homeDirectory: URL,
        canonicalHome: String,
        standardizedHome: String
    ) -> [String] {
        let worktreesAdminDir = "\(repoDir)/.git/worktrees"
        guard let snapshot = readDirectorySnapshot(path: worktreesAdminDir) else { return [] }

        var result: [String] = []
        for entry in snapshot.subdirs {
            let gitdirFile = "\(worktreesAdminDir)/\(entry)/gitdir"
            guard let raw = try? String(contentsOfFile: gitdirFile, encoding: .utf8) else { continue }
            var pointer = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pointer.isEmpty else { continue }
            if !pointer.hasPrefix("/") {
                pointer = "\(worktreesAdminDir)/\(entry)/\(pointer)"
            }
            var std = CleanerByteCalculator.standardizedPath(pointer)
            if std.hasSuffix("/.git") {
                std = String(std.dropLast("/.git".count))
            }
            guard !std.isEmpty else { continue }

            var st = stat()
            guard Darwin.lstat(std, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }

            let canonical = canonicalPathKey(std)
            let insideHome = canonical.hasPrefix(canonicalHome + "/") || std.hasPrefix(standardizedHome + "/")
            guard insideHome, MoleSelectedPathGuard.isSafeSelectedPath(std, homeDirectory: homeDirectory) else {
                continue
            }
            result.append(std)
        }
        return result
    }

    private static func isSafeArtifactCandidate(
        path: String,
        ecosystem: ProjectArtifactEcosystem,
        kind: String,
        homeDirectory: URL,
        whitelistPatterns: [String]
    ) -> Bool {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR
        else { return false }

        guard MoleSelectedPathGuard.isSafeSelectedPath(path, homeDirectory: homeDirectory) else {
            return false
        }

        if whitelistPatterns.contains(where: {
            MoleWhitelistStore.matches(path: path, pattern: $0, homeDirectory: homeDirectory)
        }) {
            return false
        }

        guard let top = readDirectorySnapshot(path: path) else { return false }
        if top.files.contains(".git") || top.subdirs.contains(".git") {
            return false
        }
        if !top.files.isDisjoint(with: authoredManifestFiles) {
            return false
        }

        if ecosystem == .rust && kind == "target" && top.subdirs.contains("deploy") {
            let deployDir = "\(path)/deploy"
            if let deploySnap = readDirectorySnapshot(path: deployDir),
               deploySnap.files.contains(where: { $0.hasSuffix("-keypair.json") })
            {
                return false
            }
        }

        return true
    }

    // MARK: - 命名与路径辅助

    private static func deriveProjectName(projectDir: String, homeDirectory: URL) -> String {
        let std = CleanerByteCalculator.standardizedPath(projectDir)
        let leaf = (std as NSString).lastPathComponent
        let parentPath = (std as NSString).deletingLastPathComponent
        let parentName = (parentPath as NSString).lastPathComponent
        let grandparentPath = (parentPath as NSString).deletingLastPathComponent
        let grandparentName = (grandparentPath as NSString).lastPathComponent

        let containerNames: Set<String> = [
            "Projects", "Code", "Workspace", "Repos", "Developer", "Development",
            "GitHub", "Documents", "www", "dev", "worktrees",
        ]
        let homePath = CleanerByteCalculator.standardizedPath(homeDirectory.path)

        if !parentName.isEmpty,
           parentName.lowercased().contains("worktree"),
           !grandparentName.isEmpty,
           grandparentPath != "/",
           grandparentPath != homePath,
           !grandparentName.hasPrefix("."),
           !containerNames.contains(grandparentName)
        {
            return "\(grandparentName) / \(leaf)"
        }

        let genericSubdirs: Set<String> = [
            "macos", "ios", "android", "web", "app", "client", "server", "frontend", "backend",
        ]
        if genericSubdirs.contains(leaf.lowercased()),
           !parentName.isEmpty,
           parentPath != "/",
           parentPath != homePath,
           !parentName.hasPrefix(".")
        {
            return "\(parentName)/\(leaf)"
        }

        return leaf.isEmpty ? std : leaf
    }

    private static func shouldDescendSubdir(_ name: String, parentPath: String) -> Bool {
        guard name.hasPrefix(".") else { return true }
        if name == ".git" { return false }
        let lower = name.lowercased()
        if lower.contains("worktree") || lower == "worktrees" {
            return true
        }
        if [".t3", ".claude", ".codex", ".cursor"].contains(lower) {
            return entryExists(at: "\(parentPath)/\(name)/worktrees")
        }
        return false
    }

    private static func hasWorktreeComponent(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0.lowercased().contains("worktree") }
    }

    private static func hasSkippedExtension(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        let ext = String(name[name.index(after: dot)...]).lowercased()
        return skippedBundleExtensions.contains(ext)
    }

    private static func readDirectorySnapshot(path: String) -> DirectorySnapshot? {
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        guard let dir = Darwin.fdopendir(fd) else {
            Darwin.close(fd)
            return nil
        }

        var files: Set<String> = []
        var subdirs: [String] = []

        while let entry = Darwin.readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || name.isEmpty { continue }

            let dType = Int32(entry.pointee.d_type)
            if dType == DT_LNK {
                continue
            } else if dType == DT_DIR {
                subdirs.append(name)
            } else if dType == DT_REG {
                files.insert(name)
            } else {
                var childStat = stat()
                if Darwin.fstatat(fd, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0 {
                    let kind = childStat.st_mode & S_IFMT
                    if kind == S_IFDIR {
                        subdirs.append(name)
                    } else if kind == S_IFREG {
                        files.insert(name)
                    }
                }
            }
        }

        Darwin.closedir(dir)
        return DirectorySnapshot(files: files, subdirs: subdirs)
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    private static func entryExists(at path: String) -> Bool {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) != S_IFLNK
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
