// SPDX-License-Identifier: MIT

import AppKit
import Darwin
import Foundation

enum AppLeftoverLocation: String, CaseIterable, Identifiable, Hashable, Sendable {
    case applicationSupport
    case caches
    case preferences
    case containers
    case groupContainers
    case webKit
    case httpStorages
    case logs
    case savedState
    case applicationScripts
    case launchAgents
    case homeDotfiles

    var id: Self { self }

    var title: String {
        switch self {
        case .applicationSupport: L("应用支持数据")
        case .caches: L("应用缓存")
        case .preferences: L("偏好配置 (.plist)")
        case .containers: L("沙盒容器")
        case .groupContainers: L("共享容器")
        case .webKit: L("WebKit 缓存")
        case .httpStorages: L("HTTP 存储")
        case .logs: L("运行日志")
        case .savedState: L("窗口恢复状态")
        case .applicationScripts: L("应用脚本")
        case .launchAgents: L("后台启动项")
        case .homeDotfiles: L("主目录隐藏配置")
        }
    }
}

struct AppLeftoverItem: Identifiable, Equatable, Sendable {
    let id: String
    let appKey: String
    let title: String
    let path: String
    let displayPath: String
    let location: AppLeftoverLocation
    let sizeText: String
    let estimatedBytes: Int64

    func toPreviewItem() -> MolePreviewItem {
        MolePreviewItem(
            id: id,
            section: "leftover",
            title: title,
            path: path,
            sizeText: sizeText,
            estimatedBytes: estimatedBytes
        )
    }
}

struct AppLeftoverGroup: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let items: [AppLeftoverItem]
    let totalBytes: Int64
}

/// 已卸载软件残留扫描器：
/// - 提取本机已安装应用（主包、LoginItems、Helpers、XPCServices、PlugIns、PreferencePanes）的完整指纹。
/// - 扫描 ~/Library 下 11 类目录中无法匹配任何现存软件且非系统/运行时的孤立条目，再关联 ~/.*、~/.config、~/.cache、~/.local/share 中的同名隐藏配置。
enum AppLeftoverScanner {
    private struct InstalledFingerprints {
        let bundleIDs: Set<String>
        let normalizedTokens: Set<String>
        let reverseDomainPrefixes: Set<String>
    }

    private struct RawCandidate: Sendable {
        let path: String
        let leaf: String
        let appKey: String
        let preferredName: String
        let location: AppLeftoverLocation
        let priority: Int
    }

    private static let ignoredExactLower: Set<String> = [
        "addressbook", "animoji", "askpermission", "baseband", "byhost",
        "callhistorydb", "callhistorytransactions", "categories",
        "cctclearcutlogger", "cef", "clouddocs", "cloudkit", "contextstoreagent",
        "contrl_ability_cache", "crashreporter", "dart", "databases",
        "diagnosticreports", "differentialprivacy", "diskimages", "electron",
        "facetime", "familycircled", "fileprovider", "gippseudonymousid",
        "gnpdatastore", "go", "google", "homeenergyd", "homebrew", "icdd",
        "icloud", "intelligenceflow", "keychains", "knowledge",
        "localizationswitcherd", "locationaccessstored", "loginwindow",
        "macshun", "microsoft", "mobilesync", "mole", "networkserviceproxy",
        "no_backup", "openai", "pbs", "prismkit", "python3", "rtk",
        "sesstorage", "sharedfilelistd", "swiftpm-testing-helper",
        "tokenbucketratelimiter", "uv", "vitest", "winshun",
        "com.github.electron", "io.github.lingcore.winshun",
        // 系统已内置输入法 / 常见开发者 CLI（非独立 .app）
        "codex", "claude", "antigravity", "comfy-cli", "douyin-open-cli",
        "cua-driver", "astro", "t3code-backend-recovery", "t3code-v2",
        "t3code-updater", "com.t3tools.t3code", "xinwechat", "weworkmac",
        "wecomagent", "doubaoime",
    ]

    private static let ignoredPrefixesLower: [String] = [
        "com.apple.", "apple.", "group.com.apple.", "systemgroup.com.apple.",
        ".globalpreferences", "installreporttests", "macshun.", "prismkittests",
        "243lu875e5.groups.com.apple.",
    ]

    private static let protectedDotNamesLower: Set<String> = [
        ".ssh", ".gnupg", ".aws", ".kube", ".git", ".gitconfig", ".gitignore",
        ".cargo", ".rustup", ".npm", ".npmrc", ".pnpm-store", ".pub-cache",
        ".zsh_history", ".zprofile", ".zshrc", ".zsh_sessions",
        ".bash_history", ".bash_profile", ".bashrc", ".viminfo",
        ".ds_store", ".trash", ".cfusertextencoding", ".localized",
        ".config", ".cache", ".local", ".t3", ".claude", ".codex",
        ".gemini", ".agents", ".docker", ".android", ".swiftpm",
        ".dart-tool", ".dartserver", ".homebrew", ".skills-manager",
        "fish", "gh", "htop", "iterm2", "mise", "mole", "uv", "npm", "pip",
        "yarn", "pnpm", "go", "cargo", "rust", "ohpm", "lldb", "zsh",
    ]

    static func defaultAppDirectories(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/Library/Input Methods", isDirectory: true),
            URL(fileURLWithPath: "/Library/PreferencePanes", isDirectory: true),
            homeDirectory.appendingPathComponent("Library/PreferencePanes", isDirectory: true),
        ]
    }

    static func scan(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appDirectories: [URL]? = nil,
        includeRunningWorkspaceApps: Bool = true,
        whitelistPatterns: [String] = [],
        onProgress: @escaping @Sendable (String, Int64) -> Void = { _, _ in }
    ) async -> [AppLeftoverGroup] {
        let appRoots = appDirectories ?? defaultAppDirectories(homeDirectory: homeDirectory)
        let fingerprints = collectInstalledFingerprints(
            appDirectories: appRoots,
            includeRunningWorkspaceApps: includeRunningWorkspaceApps
        )

        var candidates = collectLibraryCandidates(
            homeDirectory: homeDirectory,
            fingerprints: fingerprints,
            whitelistPatterns: whitelistPatterns
        )

        // 基于主库确认的卸载应用，再关联主目录隐藏点目录（如 ~/.cindy、~/.config/cindy-*）
        let relatedCandidates = collectCorrelatedDotCandidates(
            homeDirectory: homeDirectory,
            primaryCandidates: candidates,
            fingerprints: fingerprints,
            whitelistPatterns: whitelistPatterns
        )
        candidates.append(contentsOf: relatedCandidates)

        // 去重相同路径
        var seenPaths: Set<String> = []
        candidates = candidates.filter { seenPaths.insert($0.path).inserted }
        guard !candidates.isEmpty, !Task.isCancelled else {
            onProgress("", 0)
            return []
        }

        // 合并近亲 key（例如 cindy 和 cindycn -> 同一应用分组）
        candidates = mergeRelatedKeys(candidates)

        let maxConcurrency = min(8, max(4, ProcessInfo.processInfo.activeProcessorCount))
        let measuredItems: [(candidate: RawCandidate, item: AppLeftoverItem)] = await withTaskGroup(
            of: (RawCandidate, AppLeftoverItem)?.self,
            returning: [(RawCandidate, AppLeftoverItem)].self
        ) { group in
            var index = 0
            var collected: [(RawCandidate, AppLeftoverItem)] = []

            func enqueue(_ cand: RawCandidate) {
                group.addTask(priority: .userInitiated) {
                    guard !Task.isCancelled else { return nil }
                    let bytes = await FastDirectorySizer.directorySize(path: cand.path)
                    guard !Task.isCancelled else { return nil }
                    let display = MoleModuleParsers.abbreviateHomePath(cand.path, homeDirectory: homeDirectory)
                    let item = AppLeftoverItem(
                        id: cand.path,
                        appKey: cand.appKey,
                        title: cand.leaf,
                        path: cand.path,
                        displayPath: display,
                        location: cand.location,
                        sizeText: bytes > 0 ? CleanerByteFormatter.format(bytes) : L("极小"),
                        estimatedBytes: max(0, bytes)
                    )
                    return (cand, item)
                }
            }

            while index < min(maxConcurrency, candidates.count) {
                enqueue(candidates[index])
                index += 1
            }

            var cumulative: Int64 = 0
            while let result = await group.next() {
                if let pair = result {
                    collected.append(pair)
                    cumulative += pair.1.estimatedBytes
                    onProgress(pair.0.preferredName, cumulative)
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
            return collected
        }

        guard !Task.isCancelled else { return [] }

        var grouped: [String: [(candidate: RawCandidate, item: AppLeftoverItem)]] = [:]
        for pair in measuredItems {
            grouped[pair.0.appKey, default: []].append(pair)
        }

        let mappedGroups: [AppLeftoverGroup] = grouped.map { key, pairs in
            let sortedItems = pairs.map(\.item).sorted { lhs, rhs in
                if lhs.estimatedBytes != rhs.estimatedBytes {
                    return lhs.estimatedBytes > rhs.estimatedBytes
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            let displayName = pairs
                .sorted { lhs, rhs in
                    if lhs.candidate.priority != rhs.candidate.priority {
                        return lhs.candidate.priority > rhs.candidate.priority
                    }
                    return lhs.item.estimatedBytes > rhs.item.estimatedBytes
                }
                .first?.candidate.preferredName ?? key
            let total = sortedItems.reduce(Int64(0)) { $0 + max(0, $1.estimatedBytes) }
            return AppLeftoverGroup(
                id: key,
                displayName: displayName,
                items: sortedItems,
                totalBytes: total
            )
        }
        let groups = mappedGroups.sorted { lhs, rhs in
            if lhs.totalBytes != rhs.totalBytes {
                return lhs.totalBytes > rhs.totalBytes
            }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }

        let finalTotal = groups.reduce(Int64(0)) { $0 + max(0, $1.totalBytes) }
        onProgress("", finalTotal)
        return groups
    }

    // MARK: - 已安装应用指纹采集

    private static func collectInstalledFingerprints(
        appDirectories: [URL],
        includeRunningWorkspaceApps: Bool
    ) -> InstalledFingerprints {
        let fm = FileManager.default
        var bundleIDs: Set<String> = []
        var tokens: Set<String> = []
        var prefixes: Set<String> = []

        func ingestInfoPlist(at plistURL: URL, bundleURL: URL? = nil) {
            if let bundleURL {
                let stem = bundleURL.deletingPathExtension().lastPathComponent
                addToken(stem)
            }
            guard let data = try? Data(contentsOf: plistURL),
                  let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
            else { return }

            if let bid = dict["CFBundleIdentifier"] as? String, !bid.isEmpty {
                let lower = bid.lowercased()
                bundleIDs.insert(lower)
                let appDisplayHint = alphaNumericLower(
                    (dict["CFBundleDisplayName"] as? String)
                        ?? (dict["CFBundleName"] as? String)
                        ?? (bundleURL?.deletingPathExtension().lastPathComponent ?? "")
                )
                addReverseDNSPrefix(lower, appNameToken: appDisplayHint)
                addToken(bid)
                if lower == "com.ime.ime" {
                    bundleIDs.insert("ru.keepcoder.degen")
                    bundleIDs.insert("ru.keepcoder.degen.share")
                }
                for seg in lower.split(separator: ".") where seg.count >= 4 {
                    if !["com", "org", "net", "app", "mac", "macos", "desktop", "helper", "agent", "client"].contains(String(seg)) {
                        addToken(String(seg))
                    }
                }
            }
            for key in ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"] {
                if let val = dict[key] as? String, !val.isEmpty {
                    addToken(val)
                }
            }
        }

        func addToken(_ raw: String) {
            let stripped = stripAppSuffixes(raw.lowercased())
            let alpha = alphaNumericLower(stripped)
            if alpha.count >= 3 {
                tokens.insert(alpha)
            }
            let norm = alphaNumericLower(raw.lowercased())
            if norm.count >= 3 {
                tokens.insert(norm)
            }
        }

        func addReverseDNSPrefix(_ bid: String, appNameToken: String = "") {
            let parts = bid.split(separator: ".")
            if parts.count >= 3 {
                prefixes.insert("\(parts[0]).\(parts[1]).\(parts[2])")
            }
            if parts.count >= 2 {
                let seg1 = alphaNumericLower(String(parts[1]))
                let prefix2 = "\(parts[0]).\(parts[1])"
                let genericVendors: Set<String> = ["com.apple", "org.gnu", "io.github", "com.github", "net.sourceforge"]
                if !genericVendors.contains(prefix2),
                   !appNameToken.isEmpty,
                   (seg1 == appNameToken || appNameToken.contains(seg1) || seg1.contains(appNameToken)),
                   seg1.count >= 4
                {
                    prefixes.insert(prefix2)
                }
            }
        }

        func inspectBundle(_ url: URL) {
            ingestInfoPlist(at: url.appendingPathComponent("Contents/Info.plist", isDirectory: false), bundleURL: url)
            let nestedDirs = [
                "Contents/Library/LoginItems",
                "Contents/Helpers",
                "Contents/XPCServices",
                "Contents/PlugIns",
            ]
            for rel in nestedDirs {
                let dir = url.appendingPathComponent(rel, isDirectory: true)
                guard let children = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for child in children {
                    ingestInfoPlist(at: child.appendingPathComponent("Contents/Info.plist", isDirectory: false), bundleURL: child)
                }
            }
        }

        for root in appDirectories {
            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in children {
                let ext = item.pathExtension.lowercased()
                if ext == "app" || ext == "prefpane" {
                    inspectBundle(item)
                } else {
                    let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir, let nested = try? fm.contentsOfDirectory(
                        at: item,
                        includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles]
                    ) {
                        for sub in nested where ["app", "prefpane"].contains(sub.pathExtension.lowercased()) {
                            inspectBundle(sub)
                        }
                    }
                }
            }
        }

        if includeRunningWorkspaceApps {
            for running in NSWorkspace.shared.runningApplications {
                if let bid = running.bundleIdentifier {
                    let lower = bid.lowercased()
                    bundleIDs.insert(lower)
                    addReverseDNSPrefix(lower)
                    addToken(bid)
                }
                if let name = running.localizedName {
                    addToken(name)
                }
            }
        }

        return InstalledFingerprints(
            bundleIDs: bundleIDs,
            normalizedTokens: tokens,
            reverseDomainPrefixes: prefixes
        )
    }

    // MARK: - 主目录 Library 扫瞄

    private static func collectLibraryCandidates(
        homeDirectory: URL,
        fingerprints: InstalledFingerprints,
        whitelistPatterns: [String]
    ) -> [RawCandidate] {
        let fm = FileManager.default
        let libDir = homeDirectory.appendingPathComponent("Library", isDirectory: true)
        let specs: [(rel: String, loc: AppLeftoverLocation)] = [
            ("Application Support", .applicationSupport),
            ("Caches", .caches),
            ("Preferences", .preferences),
            ("Containers", .containers),
            ("Group Containers", .groupContainers),
            ("WebKit", .webKit),
            ("HTTPStorages", .httpStorages),
            ("Logs", .logs),
            ("Saved Application State", .savedState),
            ("Application Scripts", .applicationScripts),
            ("LaunchAgents", .launchAgents),
        ]

        var results: [RawCandidate] = []
        for spec in specs {
            let folder = libDir.appendingPathComponent(spec.rel, isDirectory: true)
            guard let entries = try? fm.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in entries {
                let isSymlink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
                if isSymlink { continue }

                let leaf = url.lastPathComponent
                let stdPath = CleanerByteCalculator.standardizedPath(url.path)

                // Containers 下纯 UUID 目录检查 containermanager metadata 拿真实 bundleID
                var effectiveLeaf = leaf
                if spec.loc == .containers && isUUIDLike(leaf) {
                    if let metaID = readContainerMetadataID(at: url) {
                        effectiveLeaf = metaID
                    } else {
                        continue
                    }
                }

                // Application Scripts 常带 10 位 TeamID 或纯 UUID，纯 UUID 跳过
                if spec.loc == .applicationScripts && isUUIDLike(leaf) {
                    continue
                }

                guard !shouldIgnoreLibraryEntry(effectiveLeaf, location: spec.loc) else { continue }
                guard MoleSelectedPathGuard.isSafeUninstallPath(stdPath, homeDirectory: homeDirectory) else { continue }
                if whitelistPatterns.contains(where: {
                    MoleWhitelistStore.matches(path: stdPath, pattern: $0, homeDirectory: homeDirectory)
                }) {
                    continue
                }

                if matchesInstalledApp(name: effectiveLeaf, fingerprints: fingerprints) {
                    continue
                }

                let derived = deriveKeyAndDisplayName(from: effectiveLeaf)
                guard derived.key.count >= 3 else { continue }

                results.append(RawCandidate(
                    path: stdPath,
                    leaf: leaf,
                    appKey: derived.key,
                    preferredName: derived.preferredName,
                    location: spec.loc,
                    priority: derived.priority
                ))
            }
        }

        return results
    }

    private static func collectCorrelatedDotCandidates(
        homeDirectory: URL,
        primaryCandidates: [RawCandidate],
        fingerprints: InstalledFingerprints,
        whitelistPatterns: [String]
    ) -> [RawCandidate] {
        let primaryKeys = Set(primaryCandidates.map(\.appKey).filter { $0.count >= 4 })
        guard !primaryKeys.isEmpty else { return [] }

        let primaryByKey: [String: RawCandidate] = Dictionary(
            primaryCandidates.map { ($0.appKey, $0) },
            uniquingKeysWith: { a, b in a.priority >= b.priority ? a : b }
        )

        let fm = FileManager.default
        let scanBases: [(url: URL, dotRequired: Bool)] = [
            (homeDirectory, true),
            (homeDirectory.appendingPathComponent(".config", isDirectory: true), false),
            (homeDirectory.appendingPathComponent(".cache", isDirectory: true), false),
            (homeDirectory.appendingPathComponent(".local/share", isDirectory: true), false),
        ]

        var extras: [RawCandidate] = []
        for base in scanBases {
            guard let children = try? fm.contentsOfDirectory(
                at: base.url,
                includingPropertiesForKeys: [.isSymbolicLinkKey],
                options: []
            ) else { continue }

            for url in children {
                let leaf = url.lastPathComponent
                if leaf == "." || leaf == ".." { continue }
                if base.dotRequired && !leaf.hasPrefix(".") { continue }

                let isSymlink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
                if isSymlink { continue }

                let lowerLeaf = leaf.lowercased()
                if protectedDotNamesLower.contains(lowerLeaf) { continue }
                if lowerLeaf.hasPrefix(".zsh") || lowerLeaf.hasPrefix(".bash") { continue }

                let cleanedAlpha = alphaNumericLower(stripAppSuffixes(lowerLeaf.hasPrefix(".") ? String(lowerLeaf.dropFirst()) : lowerLeaf))
                guard cleanedAlpha.count >= 4 else { continue }
                guard !ignoredExactLower.contains(cleanedAlpha) else { continue }
                if matchesInstalledApp(name: leaf, fingerprints: fingerprints) { continue }

                guard let matchedKey = primaryKeys.first(where: { key in
                    cleanedAlpha == key || cleanedAlpha.hasPrefix(key) || key.hasPrefix(cleanedAlpha)
                }) else { continue }

                let stdPath = CleanerByteCalculator.standardizedPath(url.path)
                guard MoleSelectedPathGuard.isSafeUninstallPath(stdPath, homeDirectory: homeDirectory) else { continue }
                if whitelistPatterns.contains(where: {
                    MoleWhitelistStore.matches(path: stdPath, pattern: $0, homeDirectory: homeDirectory)
                }) {
                    continue
                }

                let master = primaryByKey[matchedKey]
                extras.append(RawCandidate(
                    path: stdPath,
                    leaf: leaf,
                    appKey: matchedKey,
                    preferredName: master?.preferredName ?? leaf,
                    location: .homeDotfiles,
                    priority: 1
                ))
            }
        }

        return extras
    }

    // MARK: - 匹配与分组命名辅助

    private static func readContainerMetadataID(at containerURL: URL) -> String? {
        let metaURL = containerURL.appendingPathComponent(".com.apple.containermanagerd.metadata.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: metaURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let ident = dict["MCMMetadataIdentifier"] as? String,
              !ident.isEmpty
        else { return nil }
        return ident
    }

    private static func shouldIgnoreLibraryEntry(_ name: String, location: AppLeftoverLocation) -> Bool {
        let lower = name.lowercased()
        if lower.isEmpty || lower.hasPrefix(".") { return true }
        if ignoredPrefixesLower.contains(where: { lower.hasPrefix($0) }) { return true }

        let stripped = stripLibrarySuffixes(stripTeamAndGroupPrefix(name)).lowercased()
        if ignoredExactLower.contains(lower) || ignoredExactLower.contains(stripped) {
            return true
        }
        if stripped.contains("test") && (stripped.contains("macshun") || stripped.contains("prismkit")) {
            return true
        }
        // 无后缀无意义的通用文件名跳过（仅 Preferences 下允许明确三方 plist/目录）
        if location == .preferences && ["default", "global", "cache"].contains(stripped) {
            return true
        }
        return false
    }

    private static func matchesInstalledApp(name: String, fingerprints: InstalledFingerprints) -> Bool {
        let lower = stripLibrarySuffixes(stripTeamAndGroupPrefix(name)).lowercased()
        if fingerprints.bundleIDs.contains(lower) {
            return true
        }
        if fingerprints.bundleIDs.contains(where: {
            lower.hasPrefix($0 + ".") || $0.hasPrefix(lower + ".")
        }) {
            return true
        }
        if fingerprints.reverseDomainPrefixes.contains(where: { lower.hasPrefix($0 + ".") || lower == $0 }) {
            return true
        }

        let norm = alphaNumericLower(stripAppSuffixes(lower))
        if norm.count >= 3 && fingerprints.normalizedTokens.contains(norm) {
            return true
        }
        if norm.count >= 4 && fingerprints.normalizedTokens.contains(where: { token in
            norm.hasPrefix(token) || token.hasPrefix(norm)
        }) {
            return true
        }

        // 若是 reverse-DNS（如 com.netease.uuremote.updater），拆最后有效分段再查一遍
        let dotParts = lower.split(separator: ".").map(String.init)
        if dotParts.count >= 2 {
            let lastMeaningful = alphaNumericLower(stripAppSuffixes(dotParts.last ?? ""))
            if lastMeaningful.count >= 4 && fingerprints.normalizedTokens.contains(lastMeaningful) {
                return true
            }
            if dotParts.count >= 3 {
                let mid = alphaNumericLower(stripAppSuffixes(dotParts[dotParts.count - 2]))
                if mid.count >= 4 && fingerprints.normalizedTokens.contains(mid) {
                    return true
                }
            }
        }
        return false
    }

    private static func deriveKeyAndDisplayName(from rawName: String) -> (key: String, preferredName: String, priority: Int) {
        let clean = stripLibrarySuffixes(stripTeamAndGroupPrefix(rawName))
        let parts = clean.split(separator: ".").map(String.init)

        // 形如 com.xd.cindycn -> 取有效主体 token
        if parts.count >= 3, ["com", "org", "net", "io", "ai", "dev", "app", "club", "ru", "cn"].contains(parts[0].lowercased()) {
            let meaningful = parts.dropFirst(2)
            let targetSeg = meaningful.first(where: {
                !["desktop", "app", "mac", "client", "helper", "agent", "renderer", "server"].contains($0.lowercased())
            }) ?? parts.last ?? clean
            let key = alphaNumericLower(stripAppSuffixes(targetSeg))
            return (key: key, preferredName: clean, priority: 2)
        }

        // 普通名称如 "Cindy Eval Lab" -> 取首核心词作聚合 key，并给予最高展示名优先级
        let words = clean
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        if let firstWord = words.first, firstWord.count >= 4 {
            let firstLower = firstWord.lowercased()
            let key = firstLower
            let hasSpacesOrCaps = clean.contains(" ") || clean.contains("-") || clean.first?.isUppercase == true
            return (key: key, preferredName: clean, priority: hasSpacesOrCaps ? 4 : 3)
        }

        let key = alphaNumericLower(stripAppSuffixes(clean))
        return (key: key, preferredName: clean, priority: 3)
    }

    private static func mergeRelatedKeys(_ candidates: [RawCandidate]) -> [RawCandidate] {
        let distinctKeys = Array(Set(candidates.map(\.appKey))).sorted { $0.count < $1.count }
        var redirect: [String: String] = [:]

        for shorter in distinctKeys where shorter.count >= 4 {
            for longer in distinctKeys where longer.count > shorter.count {
                if longer.hasPrefix(shorter) {
                    redirect[longer] = redirect[shorter] ?? shorter
                }
            }
        }

        guard !redirect.isEmpty else { return candidates }
        return candidates.map { cand in
            let targetKey = redirect[cand.appKey] ?? cand.appKey
            return RawCandidate(
                path: cand.path,
                leaf: cand.leaf,
                appKey: targetKey,
                preferredName: cand.preferredName,
                location: cand.location,
                priority: cand.priority
            )
        }
    }

    private static func stripTeamAndGroupPrefix(_ raw: String) -> String {
        var s = raw
        if s.lowercased().hasPrefix("group.") {
            s = String(s.dropFirst("group.".count))
        }
        // 10 位 TeamID + "."
        if s.count > 11 {
            let idx = s.index(s.startIndex, offsetBy: 10)
            if s[idx] == ".", s[..<idx].allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
                s = String(s[s.index(after: idx)...])
            }
        }
        return s
    }

    private static func stripLibrarySuffixes(_ raw: String) -> String {
        var s = raw
        let suffixes = [".savedState", ".savedstate", ".plist", ".binarycookies", ".app"]
        for suffix in suffixes {
            if s.hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count))
                break
            }
        }
        return s
    }

    private static func stripAppSuffixes(_ raw: String) -> String {
        var s = raw.lowercased()
        let suffixes = [
            " eval lab", ".nightly", ".desktop", ".renderer", ".helper",
            ".agent", ".daemon", ".updater", ".quicklook", ".server",
            ".launcher", ".share", ".extension", ".widgets", "-tui",
            "-device-hub", "-auth-nodejs", "-config-nodejs",
        ]
        for suffix in suffixes where s.hasSuffix(suffix) && s.count > suffix.count + 2 {
            s = String(s.dropLast(suffix.count))
        }
        return s
    }

    private static func alphaNumericLower(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func isUUIDLike(_ text: String) -> Bool {
        text.count == 36 && UUID(uuidString: text) != nil
    }
}
