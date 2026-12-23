// SPDX-License-Identifier: MIT

import AppKit
import Foundation

enum CleanerPlatform {
    static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 {
            return value == 1
        }
        return false
        #endif
    }
}

enum CleanerModuleGroup: String, CaseIterable, Identifiable, Sendable {
    case cleanup
    case apps
    case utilities

    var id: Self { self }

    var title: String {
        switch self {
        case .cleanup: L("清理")
        case .apps: L("应用管理")
        case .utilities: L("工具")
        }
    }

    var modules: [CleanerModule] {
        switch self {
        case .cleanup: [.clean, .devCache, .chat, .largeFiles, .purge, .installer]
        case .apps: [.appUpdate, .uninstall, .slim]
        case .utilities: [.analyze, .optimize]
        }
    }
}

enum CleanerModule: String, CaseIterable, Identifiable, Hashable, Sendable {
    case clean
    case devCache
    case chat
    case largeFiles
    case purge
    case installer
    case appUpdate
    case uninstall
    case slim
    case analyze
    case optimize

    var id: Self { self }

    var title: String {
        switch self {
        case .clean: L("系统垃圾")
        case .devCache: L("语言缓存")
        case .chat: L("聊天清理")
        case .largeFiles: L("大文件")
        case .purge: L("构建产物")
        case .installer: L("旧安装包")
        case .appUpdate: L("应用升级")
        case .uninstall: L("应用卸载")
        case .slim: L("应用瘦身")
        case .analyze: L("空间透镜")
        case .optimize: L("系统维护")
        }
    }

    var subtitle: String {
        switch self {
        case .clean: L("清理系统缓存、应用日志与浏览器缓存")
        case .devCache: L("清理 Rust、Go、Node.js、Python、Swift、Java 等编程语言缓存")
        case .chat: L("清理微信、企业微信、QQ、钉钉、飞书与 Telegram 缓存与媒体（不动聊天数据库）")
        case .largeFiles: L("按体积与类型定位主目录下长期占空间的大文件")
        case .purge: L("清理代码项目构建缓存（node_modules、.build 等）")
        case .installer: L("清理下载或桌面遗留的安装包")
        case .appUpdate: L("统一检查与升级 Homebrew / mise，支持将独立应用转为 Brew 管理")
        case .uninstall: L("卸载应用及关联缓存与配置")
        case .slim: L("移除通用应用中的 Intel 代码以节省空间")
        case .analyze: L("查看磁盘占用排行，定位大文件")
        case .optimize: L("Siri 与模型控制、原生缓存修复、系统大资产审计与后台启动项管理")
        }
    }

    var symbol: String {
        switch self {
        case .clean: "bubbles.and.sparkles.fill"
        case .devCache: "chevron.left.forwardslash.chevron.right"
        case .chat: "bubble.left.and.bubble.right.fill"
        case .largeFiles: "doc.zipper"
        case .purge: "hammer.fill"
        case .installer: "shippingbox.and.arrow.backward.fill"
        case .appUpdate: "arrow.triangle.2.circlepath"
        case .uninstall: "trash.square.fill"
        case .slim: "arrow.down.right.and.arrow.up.left"
        case .analyze: "chart.pie.fill"
        case .optimize: "wand.and.stars"
        }
    }
}

enum CleanerTaskSlot: String, Hashable, Sendable {
    case installMole
    case updateMole
    case clean
    case cleanSystem
    case devCache
    case chat
    case largeFiles
    case worktree
    case leftover
    case uninstallList
    case uninstallPlan
    case uninstallClean
    case brewUninstallInspect
    case brewUninstallClean
    case installer
    case purge
    case analyze
    case optimize
    case slim
    case history
    case smartClean
}

enum CleanerTerminalLogTab: String, CaseIterable, Identifiable, Sendable {
    case cleaner
    case appUpdate

    var id: Self { self }

    var title: String {
        switch self {
        case .cleaner: L("清理日志")
        case .appUpdate: L("升级日志")
        }
    }
}

enum CleanerUninstallTab: String, CaseIterable, Identifiable, Sendable {
    case installed
    case homebrew
    case leftovers

    var id: Self { self }

    var title: String {
        switch self {
        case .installed: L("已安装应用")
        case .homebrew: "Homebrew"
        case .leftovers: L("卸载残留")
        }
    }
}

enum CleanerPurgeTab: String, CaseIterable, Identifiable, Sendable {
    case artifacts
    case worktrees

    var id: Self { self }

    var title: String {
        switch self {
        case .artifacts: L("构建产物")
        case .worktrees: "Git Worktree"
        }
    }
}

enum CleanerChatPhase: Equatable {
    case idle
    case scanning
    case ready
    case cleaning(currentTarget: String, completed: Int, total: Int, freedBytes: Int64)
    case completed(CleanerRunReport)
}

enum CleanerLargeFilesPhase: Equatable {
    case idle
    case scanning
    case ready
    case cleaning(currentTarget: String, completed: Int, total: Int, freedBytes: Int64)
    case completed(CleanerRunReport)
}

enum CleanerDevCachePhase: Equatable {
    case idle
    case scanning
    case ready
    case cleaning(currentTarget: String, completed: Int, total: Int, freedBytes: Int64)
    case completed(CleanerRunReport)
}

enum CleanerSmartScanPhase: Equatable {
    case idle
    case scanning
    case ready
    case cleaning(currentTarget: String, completed: Int, total: Int, freedBytes: Int64)
    case completed(CleanerRunReport)
}

enum CleanerSubScanState: Equatable, Sendable {
    case idle
    case scanning
    case done
    case failed(String)
}

struct CleanerCleanSelectionStats: Equatable, Sendable {
    let selectedCount: Int
    let selectedNetBytes: Int64
    let coveredIDs: Set<String>
    let activePreset: CleanerSelectionPreset?
    let sectionSelectedCount: [String: Int]
    let sectionSelectedBytes: [String: Int64]
    let includesTrashItems: Bool

    static let empty = CleanerCleanSelectionStats(
        selectedCount: 0,
        selectedNetBytes: 0,
        coveredIDs: [],
        activePreset: nil,
        sectionSelectedCount: [:],
        sectionSelectedBytes: [:],
        includesTrashItems: false
    )
}

enum CleanerCleanSortOrder: String, CaseIterable, Identifiable, Sendable {
    case sizeDesc
    case nameAsc

    var id: Self { self }

    var title: String {
        switch self {
        case .sizeDesc: L("按体积")
        case .nameAsc: L("按名称")
        }
    }
}

enum CleanerRecommendationLevel: Equatable, Sendable {
    case recommended
    case optional
    case caution

    var badgeTitle: String {
        switch self {
        case .recommended: L("推荐")
        case .optional: L("按需")
        case .caution: L("谨慎")
        }
    }
}

enum CleanerSelectionPreset: String, CaseIterable, Identifiable {
    case recommended
    case all
    case none

    var id: Self { self }

    var title: String {
        switch self {
        case .recommended: L("推荐选项")
        case .all: L("全选")
        case .none: L("取消全选")
        }
    }
}

struct CleanerDiskSummary: Equatable, Sendable {
    let volumeName: String
    let totalBytes: Int64
    let availableBytes: Int64

    var usedBytes: Int64 {
        max(0, totalBytes - availableBytes)
    }

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(totalBytes), 0), 1)
    }

    static func current() -> CleanerDiskSummary? {
        let rootURL = URL(fileURLWithPath: "/", isDirectory: true)
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        guard let values = try? rootURL.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity,
              total > 0
        else { return nil }

        let available: Int64
        if let important = values.volumeAvailableCapacityForImportantUsage, important >= 0 {
            available = important
        } else if let basic = values.volumeAvailableCapacity, basic >= 0 {
            available = Int64(basic)
        } else {
            available = 0
        }

        let name = values.volumeName ?? "Macintosh HD"
        return CleanerDiskSummary(
            volumeName: name,
            totalBytes: Int64(total),
            availableBytes: min(Int64(total), available)
        )
    }
}

struct CleanerRunReport: Equatable, Sendable {
    let finishedAt: Date
    let freedBytes: Int64
    let removedItems: Int
    let skippedSystemCount: Int
    let failedItems: [String]
    let wasCancelled: Bool
    let succeededIDs: Set<String>
    let deletionMode: CleanerDeletionMode

    init(
        finishedAt: Date,
        freedBytes: Int64,
        removedItems: Int,
        skippedSystemCount: Int,
        failedItems: [String],
        wasCancelled: Bool,
        succeededIDs: Set<String> = [],
        deletionMode: CleanerDeletionMode = .permanent
    ) {
        self.finishedAt = finishedAt
        self.freedBytes = freedBytes
        self.removedItems = removedItems
        self.skippedSystemCount = skippedSystemCount
        self.failedItems = failedItems
        self.wasCancelled = wasCancelled
        self.succeededIDs = succeededIDs
        self.deletionMode = deletionMode
    }
}

enum CleanerPhase: Equatable {
    case idle
    case installing(status: String)
    case scanning
    case ready
    case cleaning(currentTarget: String, completed: Int, total: Int, freedBytes: Int64)
    case completed(CleanerRunReport)
}

enum MoleAvailability: Equatable, Sendable {
    case available(path: String, version: String)
    case notFound
}

struct MolePreviewItem: Identifiable, Equatable, Sendable {
    let id: String
    let section: String
    let title: String
    let path: String?
    let sizeText: String
    let estimatedBytes: Int64
    let isDuplicateUnderAncestor: Bool

    init(
        id: String,
        section: String,
        title: String,
        path: String?,
        sizeText: String,
        estimatedBytes: Int64,
        isDuplicateUnderAncestor: Bool = false
    ) {
        self.id = id
        self.section = section
        self.title = title
        self.path = path
        self.sizeText = sizeText
        self.estimatedBytes = estimatedBytes
        self.isDuplicateUnderAncestor = isDuplicateUnderAncestor
    }
}

enum CleanerByteCalculator {
    static func standardizedPath(_ path: String) -> String {
        var result: String
        if path.hasPrefix("/"),
           !path.contains("/./"),
           !path.contains("/../"),
           !path.hasSuffix("/."),
           !path.hasSuffix("/.."),
           !path.contains("//")
        {
            result = path
        } else {
            result = URL(fileURLWithPath: path).standardizedFileURL.path
        }
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    /// 根据传入集合动态计算去重后的净体积（仅当祖先目录也存在于集合中时才排除子项）。
    static func netBytes(for items: [MolePreviewItem]) -> Int64 {
        let covered = coveredItemIDs(in: items)
        return items.reduce(Int64(0)) { sum, item in
            if covered.contains(item.id) { return sum }
            if item.path == nil && item.isDuplicateUnderAncestor { return sum }
            return sum + max(0, item.estimatedBytes)
        }
    }

    static func coveredItemIDs(in items: [MolePreviewItem]) -> Set<String> {
        var entries: [(id: String, components: [Substring], pathCount: Int)] = []
        entries.reserveCapacity(items.count)
        for item in items {
            guard let path = item.path else { continue }
            let std = standardizedPath(path)
            entries.append((item.id, std.split(separator: "/"), std.count))
        }
        guard entries.count > 1 else { return [] }

        entries.sort { lhs, rhs in
            let common = min(lhs.components.count, rhs.components.count)
            for i in 0..<common {
                if lhs.components[i] != rhs.components[i] {
                    return lhs.components[i] < rhs.components[i]
                }
            }
            if lhs.components.count != rhs.components.count {
                return lhs.components.count < rhs.components.count
            }
            return lhs.id < rhs.id
        }

        var covered: Set<String> = []
        var activeRoot: [Substring]?
        for entry in entries {
            if let root = activeRoot, entry.components.starts(with: root) {
                covered.insert(entry.id)
            } else {
                activeRoot = entry.components
            }
        }
        return covered
    }
}

struct CleanerItemGroup: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let rootPath: String?
    let items: [MolePreviewItem]

    var totalBytes: Int64 {
        CleanerByteCalculator.netBytes(for: items)
    }

    var isExpandable: Bool {
        items.count > 1
    }

    static func build(
        from items: [MolePreviewItem],
        sortOrder: CleanerCleanSortOrder = .sizeDesc,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [CleanerItemGroup] {
        let homePath = CleanerByteCalculator.standardizedPath(homeDirectory.path)
        let knownContainers: [String] = [
            "\(homePath)/Library/Caches",
            "\(homePath)/Library/Application Support",
            "\(homePath)/Library/Containers",
            "\(homePath)/Library/Group Containers",
            "\(homePath)/Library/Logs",
            "\(homePath)/Library/Saved Application State",
            "\(homePath)/Library/WebKit",
            "\(homePath)/Library/Developer/Xcode",
            "\(homePath)/Library/Developer/CoreSimulator",
            "\(homePath)/.Trash",
        ]

        // 先为每条带路径的项推断候选父目录，非已知容器下只有当同一父目录出现 >= 2 项时才聚合
        var rawBuckets: [String: [MolePreviewItem]] = [:]
        var standalone: [MolePreviewItem] = []

        func containerGroupRoot(for standardized: String) -> String? {
            for container in knownContainers {
                let prefix = container + "/"
                guard standardized.hasPrefix(prefix) else { continue }
                let rel = String(standardized.dropFirst(prefix.count))
                guard let topComponent = rel.split(separator: "/").first, !topComponent.isEmpty else { continue }
                return "\(container)/\(topComponent)"
            }
            return nil
        }

        var fallbackParentCounts: [String: Int] = [:]
        for item in items {
            guard let rawPath = item.path else { continue }
            let std = CleanerByteCalculator.standardizedPath(rawPath)
            if containerGroupRoot(for: std) == nil {
                let parent = CleanerByteCalculator.standardizedPath((std as NSString).deletingLastPathComponent)
                if !parent.isEmpty && parent != "/" && parent != homePath && parent != "\(homePath)/Library" {
                    fallbackParentCounts[parent, default: 0] += 1
                }
            }
        }

        for item in items {
            guard let rawPath = item.path else {
                standalone.append(item)
                continue
            }
            let std = CleanerByteCalculator.standardizedPath(rawPath)
            if let root = containerGroupRoot(for: std) {
                rawBuckets[root, default: []].append(item)
            } else {
                let parent = CleanerByteCalculator.standardizedPath((std as NSString).deletingLastPathComponent)
                if (fallbackParentCounts[parent] ?? 0) >= 2 {
                    rawBuckets[parent, default: []].append(item)
                } else {
                    standalone.append(item)
                }
            }
        }

        func abbreviate(_ path: String) -> String {
            if path == homePath { return "~" }
            if path.hasPrefix(homePath + "/") {
                return "~" + String(path.dropFirst(homePath.count))
            }
            return path
        }

        var groups: [CleanerItemGroup] = []
        for (root, bucket) in rawBuckets {
            let sortedItems = bucket.sorted { lhs, rhs in
                if lhs.estimatedBytes != rhs.estimatedBytes {
                    return lhs.estimatedBytes > rhs.estimatedBytes
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            let leaf = (root as NSString).lastPathComponent
            let title = leaf.isEmpty ? root : leaf
            groups.append(CleanerItemGroup(
                id: "group:\(root)",
                title: title,
                subtitle: abbreviate(root),
                rootPath: root,
                items: sortedItems
            ))
        }

        for item in standalone {
            groups.append(CleanerItemGroup(
                id: "item:\(item.id)",
                title: item.title,
                subtitle: item.path.map { abbreviate(CleanerByteCalculator.standardizedPath($0)) },
                rootPath: item.path,
                items: [item]
            ))
        }

        return groups.sorted { lhs, rhs in
            switch sortOrder {
            case .sizeDesc:
                if lhs.totalBytes != rhs.totalBytes {
                    return lhs.totalBytes > rhs.totalBytes
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .nameAsc:
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
    }
}

struct MolePreviewSection: Identifiable, Equatable, Sendable {
    var id: String { title }
    let title: String
    let items: [MolePreviewItem]

    var totalBytes: Int64 {
        items.reduce(0) { $0 + ($1.isDuplicateUnderAncestor ? 0 : max(0, $1.estimatedBytes)) }
    }

    var selectableItems: [MolePreviewItem] {
        items.filter { $0.path != nil }
    }

    var displayTitle: String {
        switch title {
        case "User essentials": L("系统与用户缓存")
        case "App caches": L("应用临时缓存")
        case "Browsers": L("浏览器缓存")
        case "Application Support": L("应用运行缓存")
        case "Apps & utilities": L("常用软件缓存")
        case "Developer tools": L("开发与构建缓存")
        case L("废纸篓（~/.Trash）"): L("废纸篓")
        default: title
        }
    }

    var recommendation: CleanerRecommendationLevel {
        let lower = title.lowercased()
        if title == L("废纸篓（~/.Trash）") || lower.contains("trash") || title.contains("废纸篓") {
            return .caution
        }
        if title == "Developer tools" || lower.contains("developer") {
            return .optional
        }
        return .recommended
    }

    var symbol: String {
        if recommendation == .caution { return "trash.fill" }
        switch title {
        case "User essentials": return "shippingbox.fill"
        case "App caches": return "app.badge.checkmark"
        case "Browsers": return "safari.fill"
        case "Application Support": return "folder.fill"
        case "Apps & utilities": return "square.grid.2x2.fill"
        case "Developer tools": return "hammer.fill"
        default: return "sparkles"
        }
    }

    var subtitle: String {
        switch recommendation {
        case .caution:
            return L("清理后无法恢复，默认不勾选")
        case .optional:
            return L("构建与开发缓存，清理后按需重建")
        case .recommended:
            switch title {
            case "User essentials":
                return L("系统缓存与日志，可安全清理")
            case "Browsers":
                return L("网页缓存，不影响书签与登录态")
            default:
                return L("临时缓存，使用时自动重建")
            }
        }
    }
}

struct MolePreviewResult: Equatable, Sendable {
    let items: [MolePreviewItem]
    let estimatedTotalBytes: Int64
    let rawOutput: String
    let skippedSystemCount: Int
    let sections: [MolePreviewSection]

    init(
        items: [MolePreviewItem],
        estimatedTotalBytes: Int64,
        rawOutput: String,
        skippedSystemCount: Int
    ) {
        self.items = items
        self.estimatedTotalBytes = estimatedTotalBytes
        self.rawOutput = rawOutput
        self.skippedSystemCount = skippedSystemCount
        self.sections = Self.buildSections(from: items)
    }

    private static func buildSections(from items: [MolePreviewItem]) -> [MolePreviewSection] {
        var order: [String] = []
        var grouped: [String: [MolePreviewItem]] = [:]
        for item in items {
            if grouped[item.section] == nil {
                order.append(item.section)
                grouped[item.section] = []
            }
            grouped[item.section]?.append(item)
        }
        let unsorted = order.enumerated().map { index, title -> (Int, MolePreviewSection) in
            let sortedItems = (grouped[title] ?? []).sorted { lhs, rhs in
                if lhs.estimatedBytes != rhs.estimatedBytes {
                    return lhs.estimatedBytes > rhs.estimatedBytes
                }
                return lhs.title < rhs.title
            }
            return (index, MolePreviewSection(title: title, items: sortedItems))
        }
        return unsorted.sorted { lhs, rhs in
            if lhs.1.totalBytes != rhs.1.totalBytes {
                return lhs.1.totalBytes > rhs.1.totalBytes
            }
            return lhs.0 < rhs.0
        }.map(\.1)
    }
}

// MARK: - 扩展清理模块数据模型

struct MoleInstalledApp: Identifiable, Codable, Equatable, Sendable {
    var id: String { path }
    let name: String
    let bundleID: String
    let source: String
    let uninstallName: String
    let path: String
    let sizeText: String

    enum CodingKeys: String, CodingKey {
        case name
        case bundleID = "bundle_id"
        case source
        case uninstallName = "uninstall_name"
        case path
        case sizeText = "size"
    }
}

struct MoleUninstallFileItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let displayPath: String
    let path: String
    let sizeText: String
    let estimatedBytes: Int64
    let isPersonalData: Bool
    let isAppBundle: Bool
}

struct MoleUninstallPlan: Equatable, Sendable {
    let app: MoleInstalledApp
    let totalSizeText: String
    let totalBytes: Int64
    let coreItems: [MoleUninstallFileItem]
    let personalDataItems: [MoleUninstallFileItem]
    let rawOutput: String

    var allItems: [MoleUninstallFileItem] {
        coreItems + personalDataItems
    }
}

struct MoleInstallerItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let path: String
    let sourceLabel: String
    let sizeText: String
    let estimatedBytes: Int64
    let modifiedAt: Date?
}

enum ProjectArtifactEcosystem: String, CaseIterable, Identifiable, Hashable, Sendable {
    case rust
    case swift
    case nodejs
    case python
    case jvm
    case flutter
    case cpp
    case zig
    case dotnet
    case php
    case elixir
    case haskell
    case game
    case other

    var id: Self { self }

    var title: String {
        switch self {
        case .rust: "Rust"
        case .swift: "Swift / Apple"
        case .nodejs: "Node.js"
        case .python: "Python"
        case .jvm: "Java / JVM"
        case .flutter: "Flutter / Dart"
        case .cpp: "C / C++"
        case .zig: "Zig"
        case .dotnet: ".NET"
        case .php: "PHP"
        case .elixir: "Elixir"
        case .haskell: "Haskell"
        case .game: "Unity / Godot"
        case .other: L("其他")
        }
    }

    var symbol: String {
        switch self {
        case .rust: "gearshape.2.fill"
        case .swift: "hammer.fill"
        case .nodejs: "cube.box.fill"
        case .python: "terminal.fill"
        case .jvm: "cup.and.saucer.fill"
        case .flutter: "sparkles.rectangle.stack.fill"
        case .cpp: "cpu.fill"
        case .zig: "bolt.fill"
        case .dotnet: "shippingbox.fill"
        case .php: "globe"
        case .elixir: "flame.fill"
        case .haskell: "function"
        case .game: "gamecontroller.fill"
        case .other: "folder.fill"
        }
    }
}

struct MolePurgeItem: Identifiable, Equatable, Sendable {
    let id: String
    let projectName: String
    let artifactKind: String
    let displayPath: String
    let path: String
    let sizeText: String
    let estimatedBytes: Int64
    let modifiedAt: Date?
    let ecosystem: ProjectArtifactEcosystem
    let isWorktree: Bool

    init(
        id: String,
        projectName: String,
        artifactKind: String,
        displayPath: String,
        path: String,
        sizeText: String,
        estimatedBytes: Int64,
        modifiedAt: Date?,
        ecosystem: ProjectArtifactEcosystem = .other,
        isWorktree: Bool = false
    ) {
        self.id = id
        self.projectName = projectName
        self.artifactKind = artifactKind
        self.displayPath = displayPath
        self.path = path
        self.sizeText = sizeText
        self.estimatedBytes = estimatedBytes
        self.modifiedAt = modifiedAt
        self.ecosystem = ecosystem
        self.isWorktree = isWorktree
    }

    var ageDays: Int? {
        guard let modifiedAt else { return nil }
        return Int(max(0, Date().timeIntervalSince(modifiedAt)) / 86_400)
    }
}

struct MoleAnalyzeEntry: Identifiable, Codable, Equatable, Sendable {
    var id: String { path }
    let scanStatus: String?
    let name: String
    let path: String
    let size: Int64
    let isDir: Bool
    let lastAccess: String?
    let insight: Bool?

    enum CodingKeys: String, CodingKey {
        case scanStatus = "scan_status"
        case name
        case path
        case size
        case isDir = "is_dir"
        case lastAccess = "last_access"
        case insight
    }
}

struct MoleAnalyzeResult: Codable, Equatable, Sendable {
    let scanStatus: String?
    let path: String
    let overview: Bool
    let entries: [MoleAnalyzeEntry]
    let totalSize: Int64?
    let totalFiles: Int?
    let durationMs: Int?

    enum CodingKeys: String, CodingKey {
        case scanStatus = "scan_status"
        case path
        case overview
        case entries
        case totalSize = "total_size"
        case totalFiles = "total_files"
        case durationMs = "duration_ms"
    }

    var effectiveTotalSize: Int64 {
        if let totalSize, totalSize > 0 { return totalSize }
        return entries.reduce(0) { $0 + max(0, $1.size) }
    }
}

struct MoleOptimizeSection: Identifiable, Equatable, Sendable {
    var id: String { title }
    let title: String
    let items: [String]
}

struct MoleOptimizePreview: Equatable, Sendable {
    let systemSummary: String
    let diagnosisLines: [String]
    let sections: [MoleOptimizeSection]
    let rawOutput: String
}

struct MoleSlimApp: Identifiable, Equatable, Sendable {
    var id: String { appPath }
    let name: String
    let appPath: String
    let sizeText: String
    let estimatedBytes: Int64
}

struct MoleSlimSkippedApp: Identifiable, Equatable, Sendable {
    var id: String { path }
    let name: String
    let path: String
    let reason: String
}

struct MoleSlimPreview: Equatable, Sendable {
    let apps: [MoleSlimApp]
    let skippedApps: [MoleSlimSkippedApp]
    let totalBytes: Int64
    let rawOutput: String
}

struct MoleHistoryActions: Codable, Equatable, Sendable {
    let removed: Int
    let trashed: Int
    let skipped: Int
    let failed: Int
    let rebuilt: Int
    let other: Int
}

struct MoleHistorySession: Identifiable, Codable, Equatable, Sendable {
    var id: String { runID }
    let command: String
    let runID: String
    let attribution: String?
    let startedAt: String
    let endedAt: String?
    let items: Int
    let size: String
    let operationCount: Int
    let failedTasks: Int
    let actions: MoleHistoryActions?

    enum CodingKeys: String, CodingKey {
        case command
        case runID = "run_id"
        case attribution
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case items
        case size
        case operationCount = "operation_count"
        case failedTasks = "failed_tasks"
        case actions
    }

    var isDryRun: Bool {
        command.lowercased().contains("dry-run")
    }
}

struct MoleHistoryResponse: Codable, Equatable, Sendable {
    let sessions: [MoleHistorySession]
}

enum CleanerByteFormatter {
    private static let formatter = Locked<ByteCountFormatter>({
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useTB, .useGB, .useMB, .useKB, .useBytes]
        f.isAdaptive = true
        return f
    }())

    static func format(_ bytes: Int64) -> String {
        guard bytes >= 0 else { return "—" }
        return formatter.withLock { $0.string(fromByteCount: bytes) }
    }
}

@MainActor
final class CleanerAppIconCache {
    static let shared = CleanerAppIconCache()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 160
        return c
    }()

    private init() {}

    func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let raw = NSWorkspace.shared.icon(forFile: path)
        let copy = (raw.copy() as? NSImage) ?? raw
        copy.size = NSSize(width: 64, height: 64)
        cache.setObject(copy, forKey: key)
        return copy
    }

    func clear() {
        cache.removeAllObjects()
    }
}

enum FastAppEnumerator {
    static func defaultDirectories(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/Library/Input Methods", isDirectory: true),
        ]
    }

    static func scan(
        appDirectories: [URL]? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [MoleInstalledApp] {
        let dirs = appDirectories ?? defaultDirectories(homeDirectory: homeDirectory)
        let fm = FileManager.default
        var seenPaths: Set<String> = []
        var apps: [MoleInstalledApp] = []

        for dir in dirs {
            guard let contents = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in contents where url.pathExtension.lowercased() == "app" {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }

                let stdPath = CleanerByteCalculator.standardizedPath(url.path)
                let lowerLeaf = url.lastPathComponent.lowercased()
                if ["prismkit.app", "macshun.app", "winshun.app"].contains(lowerLeaf) {
                    continue
                }

                let stem = url.deletingPathExtension().lastPathComponent
                let infoURL = url.appendingPathComponent("Contents/Info.plist", isDirectory: false)
                var displayName = stem
                var bundleID = "unknown"

                if let data = try? Data(contentsOf: infoURL),
                   let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
                {
                    if let id = plist["CFBundleIdentifier"] as? String, !id.isEmpty {
                        bundleID = id
                    }
                    if let display = plist["CFBundleDisplayName"] as? String, !display.isEmpty {
                        displayName = display
                    } else if let name = plist["CFBundleName"] as? String, !name.isEmpty {
                        displayName = name
                    }
                }

                let lowerBundle = bundleID.lowercased()
                if lowerBundle == "io.github.lingcore.winshun" || lowerBundle.hasPrefix("com.apple.") {
                    continue
                }
                guard seenPaths.insert(stdPath).inserted else { continue }

                apps.append(MoleInstalledApp(
                    name: displayName,
                    bundleID: bundleID,
                    source: "App",
                    uninstallName: stem,
                    path: stdPath,
                    sizeText: "--"
                ))
            }
        }

        return apps.sorted { lhs, rhs in
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
