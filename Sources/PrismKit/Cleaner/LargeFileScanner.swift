// SPDX-License-Identifier: MIT

import Darwin
import Foundation

enum LargeFileCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case video
    case archive
    case document
    case audio
    case other

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .video: L("视频")
        case .archive: L("压缩包与镜像")
        case .document: L("文档与设计")
        case .audio: L("音频")
        case .other: L("其他")
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2.fill"
        case .video: "film.fill"
        case .archive: "doc.zipper"
        case .document: "doc.richtext.fill"
        case .audio: "music.note"
        case .other: "doc.fill"
        }
    }

    static func classify(fileExtension ext: String) -> LargeFileCategory {
        let lower = ext.lowercased()
        switch lower {
        case "mp4", "mov", "mkv", "avi", "wmv", "flv", "webm", "m4v", "ts", "mpg", "mpeg":
            return .video
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "iso", "img", "pkg", "xip", "ipa", "apk":
            return .archive
        case "pdf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "key", "pages", "numbers", "psd", "ai", "sketch", "fig", "xd", "epub":
            return .document
        case "mp3", "wav", "flac", "aac", "m4a", "ogg", "aiff", "wma":
            return .audio
        default:
            return .other
        }
    }
}

enum LargeFileSizeThreshold: Int64, CaseIterable, Identifiable, Sendable {
    case mb50 = 50_000_000
    case mb100 = 100_000_000
    case mb500 = 500_000_000
    case gb1 = 1_000_000_000

    var id: Self { self }

    var bytes: Int64 { rawValue }

    var title: String {
        switch self {
        case .mb50: "≥ 50 MB"
        case .mb100: "≥ 100 MB"
        case .mb500: "≥ 500 MB"
        case .gb1: "≥ 1 GB"
        }
    }
}

enum LargeFileSortOrder: String, CaseIterable, Identifiable, Sendable {
    case sizeDesc
    case oldestFirst

    var id: Self { self }

    var title: String {
        switch self {
        case .sizeDesc: L("按体积")
        case .oldestFirst: L("最久未动")
        }
    }
}

struct LargeFileItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let path: String
    let displayPath: String
    let sizeBytes: Int64
    let sizeText: String
    let modifiedAt: Date?
    let category: LargeFileCategory

    var ageDays: Int? {
        guard let modifiedAt else { return nil }
        return Int(max(0, Date().timeIntervalSince(modifiedAt)) / 86_400)
    }

    func toPreviewItem() -> MolePreviewItem {
        MolePreviewItem(
            id: id,
            section: "largeFiles",
            title: name,
            path: path,
            sizeText: sizeText,
            estimatedBytes: sizeBytes
        )
    }
}

/// 大文件并发扫描引擎：
/// - 基于 POSIX `open`/`fdopendir`/`fstatat` 并发遍历用户主目录，跳过系统/敏感容器、版本库与开发构建依赖（避免与语言缓存/构建产物重叠）。
/// - 严格校验 `MoleSelectedPathGuard.isSafeExplicitUserFilePath`，仅采集普通大文件并按阈值筛选前 500 个最大文件。
enum LargeFileScanner {
    private static let skippedTopDirectories: Set<String> = [
        "Library", ".Trash", ".ssh", ".gnupg", ".aws", ".kube",
        ".cargo", ".rustup", ".npm", ".pnpm-store", ".pub-cache",
        ".cache", ".local", ".t3", ".claude", ".codex", ".gemini",
    ]

    private static let skippedRecursiveDirectoryNames: Set<String> = [
        ".git", "node_modules", "target", ".build", "DerivedData",
        "Pods", ".venv", "venv", ".dart_tool", ".gradle", "__pycache__",
        ".zig-cache", "zig-cache", "zig-out", ".stack-work",
    ]

    private static let skippedPackageExtensions: Set<String> = [
        "app", "photoslibrary", "framework", "bundle", "xcarchive",
        "vmwarevm", "parallels", "pvm", "xcodeproj", "xcworkspace",
        "lproj", "playground", "sparsebundle", "sparseimage",
    ]

    private final class ProgressCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var totalBytes: Int64 = 0
        private var lastEmit: CFAbsoluteTime = 0
        private let handler: @Sendable (String, Int64) -> Void

        init(handler: @escaping @Sendable (String, Int64) -> Void) {
            self.handler = handler
        }

        func record(fileName: String, bytes: Int64) {
            var shouldEmit = false
            var snapshotBytes: Int64 = 0
            lock.lock()
            count += 1
            totalBytes += bytes
            snapshotBytes = totalBytes
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastEmit >= 0.06 {
                lastEmit = now
                shouldEmit = true
            }
            lock.unlock()

            if shouldEmit {
                handler(fileName, snapshotBytes)
            }
        }
    }

    static func scan(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        thresholdBytes: Int64 = LargeFileSizeThreshold.mb100.bytes,
        whitelistPatterns: [String] = [],
        maxResults: Int = 500,
        onProgress: @escaping @Sendable (String, Int64) -> Void = { _, _ in }
    ) async -> [LargeFileItem] {
        let home = CleanerByteCalculator.standardizedPath(homeDirectory.path)
        let (rootFiles, topSubdirs) = scanSingleDirectory(
            path: home,
            homeDirectory: homeDirectory,
            thresholdBytes: thresholdBytes,
            whitelistPatterns: whitelistPatterns,
            skipTopFilters: true
        )

        let progress = ProgressCounter(handler: onProgress)
        for f in rootFiles {
            progress.record(fileName: f.name, bytes: f.sizeBytes)
        }

        let maxConcurrency = min(8, max(4, ProcessInfo.processInfo.activeProcessorCount))
        var allFiles = rootFiles

        let subResults = await withTaskGroup(of: [LargeFileItem].self, returning: [LargeFileItem].self) { group in
            var index = 0
            var merged: [LargeFileItem] = []

            while index < min(maxConcurrency, topSubdirs.count) {
                if Task.isCancelled { break }
                let subdir = "\(home)/\(topSubdirs[index])"
                index += 1
                group.addTask(priority: .userInitiated) {
                    scanTreeIterative(
                        rootPath: subdir,
                        homeDirectory: homeDirectory,
                        thresholdBytes: thresholdBytes,
                        whitelistPatterns: whitelistPatterns,
                        progress: progress
                    )
                }
            }

            while let batch = await group.next() {
                merged.append(contentsOf: batch)
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if index < topSubdirs.count {
                    let subdir = "\(home)/\(topSubdirs[index])"
                    index += 1
                    group.addTask(priority: .userInitiated) {
                        scanTreeIterative(
                            rootPath: subdir,
                            homeDirectory: homeDirectory,
                            thresholdBytes: thresholdBytes,
                            whitelistPatterns: whitelistPatterns,
                            progress: progress
                        )
                    }
                }
            }
            return merged
        }

        guard !Task.isCancelled else { return [] }
        allFiles.append(contentsOf: subResults)

        // 去重与排序截取前 maxResults 条
        var seen: Set<String> = []
        let deduped = allFiles.filter { seen.insert($0.path).inserted }
        let sorted = deduped.sorted { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes {
                return lhs.sizeBytes > rhs.sizeBytes
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        let clipped = Array(sorted.prefix(maxResults))
        let clippedBytes = clipped.reduce(Int64(0)) { $0 + $1.sizeBytes }
        onProgress("", clippedBytes)
        return clipped
    }

    private static func scanTreeIterative(
        rootPath: String,
        homeDirectory: URL,
        thresholdBytes: Int64,
        whitelistPatterns: [String],
        progress: ProgressCounter
    ) -> [LargeFileItem] {
        var found: [LargeFileItem] = []
        var stack: [String] = [rootPath]

        while let currentDir = stack.popLast() {
            if Task.isCancelled { break }
            let (files, subdirs) = scanSingleDirectory(
                path: currentDir,
                homeDirectory: homeDirectory,
                thresholdBytes: thresholdBytes,
                whitelistPatterns: whitelistPatterns,
                skipTopFilters: false
            )
            for item in files {
                progress.record(fileName: item.name, bytes: item.sizeBytes)
                found.append(item)
            }
            for sub in subdirs {
                stack.append("\(currentDir)/\(sub)")
            }
        }
        return found
    }

    private static func scanSingleDirectory(
        path: String,
        homeDirectory: URL,
        thresholdBytes: Int64,
        whitelistPatterns: [String],
        skipTopFilters: Bool
    ) -> (files: [LargeFileItem], subdirs: [String]) {
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return ([], []) }
        guard let dir = Darwin.fdopendir(fd) else {
            Darwin.close(fd)
            return ([], [])
        }

        var items: [LargeFileItem] = []
        var subdirs: [String] = []

        while let entry = Darwin.readdir(dir) {
            if Task.isCancelled { break }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || name.isEmpty { continue }

            let dType = Int32(entry.pointee.d_type)
            if dType == DT_LNK { continue }

            var childStat = stat()
            var hasStat = false
            var isDir = false
            var isReg = false

            if dType == DT_DIR {
                isDir = true
            } else if dType == DT_REG {
                isReg = true
            } else if Darwin.fstatat(fd, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0 {
                hasStat = true
                let kind = childStat.st_mode & S_IFMT
                isDir = (kind == S_IFDIR)
                isReg = (kind == S_IFREG)
            }

            if isDir {
                if shouldSkipDirectory(name, isTopLevel: skipTopFilters) { continue }
                let subPath = "\(path)/\(name)"
                if whitelistPatterns.contains(where: {
                    MoleWhitelistStore.matches(path: subPath, pattern: $0, homeDirectory: homeDirectory)
                }) {
                    continue
                }
                subdirs.append(name)
            } else if isReg {
                if !hasStat {
                    guard Darwin.fstatat(fd, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                }
                let size = fileSizeBytes(childStat)
                guard size >= thresholdBytes else { continue }

                let filePath = "\(path)/\(name)"
                guard MoleSelectedPathGuard.isSafeExplicitUserFilePath(filePath, homeDirectory: homeDirectory) else {
                    continue
                }
                if whitelistPatterns.contains(where: {
                    MoleWhitelistStore.matches(path: filePath, pattern: $0, homeDirectory: homeDirectory)
                }) {
                    continue
                }

                let ext = (name as NSString).pathExtension
                let modifiedAt = Date(
                    timeIntervalSince1970: TimeInterval(childStat.st_mtimespec.tv_sec)
                        + TimeInterval(childStat.st_mtimespec.tv_nsec) / 1_000_000_000
                )
                items.append(LargeFileItem(
                    id: filePath,
                    name: name,
                    path: filePath,
                    displayPath: MoleModuleParsers.abbreviateHomePath(filePath, homeDirectory: homeDirectory),
                    sizeBytes: size,
                    sizeText: CleanerByteFormatter.format(size),
                    modifiedAt: modifiedAt,
                    category: LargeFileCategory.classify(fileExtension: ext)
                ))
            }
        }

        Darwin.closedir(dir)
        return (items, subdirs)
    }

    private static func fileSizeBytes(_ st: stat) -> Int64 {
        Int64(max(0, st.st_size))
    }

    private static func shouldSkipDirectory(_ name: String, isTopLevel: Bool) -> Bool {
        if isTopLevel && skippedTopDirectories.contains(name) {
            return true
        }
        if skippedRecursiveDirectoryNames.contains(name) {
            return true
        }
        if let dot = name.lastIndex(of: ".") {
            let ext = String(name[name.index(after: dot)...]).lowercased()
            if skippedPackageExtensions.contains(ext) {
                return true
            }
        }
        return false
    }
}
