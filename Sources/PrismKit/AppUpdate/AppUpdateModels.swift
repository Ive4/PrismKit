// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI

enum AppUpdateSidebarTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case updates
    case migrate
    case homebrew
    case mise

    var id: Self { self }

    var title: String {
        switch self {
        case .updates: L("待升级")
        case .migrate: L("转为 Brew")
        case .homebrew: "Homebrew"
        case .mise: "mise"
        }
    }

    var subtitle: String {
        switch self {
        case .updates: L("统一检查并升级 Homebrew 与 mise 中的可更新项目")
        case .migrate: L("扫描本机独立安装的应用，安全转换为 Homebrew Cask 管理")
        case .homebrew: L("管理已安装的 Homebrew Cask 桌面应用与 Formula 工具")
        case .mise: L("管理由 mise 安装的编程语言运行时与命令行工具")
        }
    }

    var symbol: String {
        switch self {
        case .updates: "arrow.down.circle.fill"
        case .migrate: "shippingbox.fill"
        case .homebrew: "mug.fill"
        case .mise: "wrench.and.screwdriver.fill"
        }
    }

    var tint: Color {
        switch self {
        case .updates: .blue
        case .migrate: .orange
        case .homebrew: .brown
        case .mise: .purple
        }
    }
}

enum ToolChainAvailability: Equatable, Sendable {
    case available(path: String, version: String)
    case notFound

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    var executablePath: String? {
        if case .available(let path, _) = self { return path }
        return nil
    }

    var versionText: String? {
        if case .available(_, let version) = self { return version }
        return nil
    }
}

enum BrewPackageKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case cask
    case formula

    var id: Self { self }

    var title: String {
        switch self {
        case .cask: L("Cask 应用")
        case .formula: L("Formula 工具")
        }
    }

    var shortBadge: String {
        switch self {
        case .cask: "Cask"
        case .formula: "Formula"
        }
    }
}

struct BrewOutdatedItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let displayName: String
    let kind: BrewPackageKind
    let installedVersions: [String]
    let currentVersion: String
    let pinned: Bool
    let pinnedVersion: String?
    let autoUpdates: Bool
    let desc: String?
    let homepage: String?
    let appPath: String?

    init(
        name: String,
        displayName: String? = nil,
        kind: BrewPackageKind,
        installedVersions: [String],
        currentVersion: String,
        pinned: Bool = false,
        pinnedVersion: String? = nil,
        autoUpdates: Bool = false,
        desc: String? = nil,
        homepage: String? = nil,
        appPath: String? = nil
    ) {
        self.id = "\(kind.rawValue):\(name)"
        self.name = name
        self.displayName = (displayName?.isEmpty == false) ? displayName! : name
        self.kind = kind
        self.installedVersions = installedVersions
        self.currentVersion = currentVersion
        self.pinned = pinned
        self.pinnedVersion = pinnedVersion
        self.autoUpdates = autoUpdates
        self.desc = desc
        self.homepage = homepage
        self.appPath = appPath
    }

    var installedVersionSummary: String {
        installedVersions.isEmpty ? "—" : installedVersions.joined(separator: ", ")
    }
}

struct BrewInstalledPackage: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let displayName: String
    let kind: BrewPackageKind
    let installedVersion: String
    let latestVersion: String
    let outdated: Bool
    let pinned: Bool
    let autoUpdates: Bool
    let tap: String
    let desc: String?
    let homepage: String?
    let appBundleNames: [String]
    let appPaths: [String]
    let uninstallBundleIDs: [String]

    init(
        name: String,
        displayName: String? = nil,
        kind: BrewPackageKind,
        installedVersion: String,
        latestVersion: String,
        outdated: Bool,
        pinned: Bool = false,
        autoUpdates: Bool = false,
        tap: String = "",
        desc: String? = nil,
        homepage: String? = nil,
        appBundleNames: [String] = [],
        appPaths: [String] = [],
        uninstallBundleIDs: [String] = []
    ) {
        self.id = "\(kind.rawValue):\(name)"
        self.name = name
        self.displayName = (displayName?.isEmpty == false) ? displayName! : name
        self.kind = kind
        self.installedVersion = installedVersion
        self.latestVersion = latestVersion
        self.outdated = outdated
        self.pinned = pinned
        self.autoUpdates = autoUpdates
        self.tap = tap
        self.desc = desc
        self.homepage = homepage
        self.appBundleNames = appBundleNames
        self.appPaths = appPaths
        self.uninstallBundleIDs = uninstallBundleIDs
    }

    /// 声明了桌面 .app 产物但本机路径均不存在（已手动删除或未注销 Caskroom 的残留登记）。
    var isAppMissing: Bool {
        kind == .cask && !appBundleNames.isEmpty && appPaths.isEmpty
    }

    var brewUninstallArguments: [String] {
        Self.uninstallArguments(name: name, kind: kind, isAppMissing: isAppMissing)
    }

    static func uninstallArguments(name: String, kind: BrewPackageKind, isAppMissing: Bool) -> [String] {
        switch kind {
        case .formula:
            return ["uninstall", "--formula", name]
        case .cask:
            if isAppMissing {
                return ["uninstall", "--cask", "--force", name]
            }
            return ["uninstall", "--cask", name]
        }
    }
}

enum BrewInstalledFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case cask
    case formula
    case missingApp

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .cask: L("Cask 应用")
        case .formula: L("Formula 工具")
        case .missingApp: L("残留登记")
        }
    }
}

struct BrewUninstallTarget: Equatable, Sendable {
    let name: String
    let displayName: String
    let kind: BrewPackageKind
    let isAppMissing: Bool
    let appPaths: [String]
    let appBundleNames: [String]
    let bundleIDs: [String]

    var packageID: String {
        "\(kind.rawValue):\(name)"
    }

    var prefersInstalledAppUninstaller: Bool {
        kind == .cask && !isAppMissing && (!appPaths.isEmpty || !appBundleNames.isEmpty || !bundleIDs.isEmpty)
    }

    init(
        name: String,
        displayName: String,
        kind: BrewPackageKind,
        isAppMissing: Bool,
        appPaths: [String] = [],
        appBundleNames: [String] = [],
        bundleIDs: [String] = []
    ) {
        self.name = name
        self.displayName = displayName
        self.kind = kind
        self.isAppMissing = isAppMissing
        self.appPaths = appPaths
        self.appBundleNames = appBundleNames
        self.bundleIDs = bundleIDs
    }

    init(package: BrewInstalledPackage) {
        self.init(
            name: package.name,
            displayName: package.displayName,
            kind: package.kind,
            isAppMissing: package.isAppMissing,
            appPaths: package.appPaths,
            appBundleNames: package.appBundleNames,
            bundleIDs: package.uninstallBundleIDs
        )
    }
}

struct BrewUninstallInspection: Equatable, Sendable {
    let packageID: String
    let installPaths: [String]
    let estimatedBytes: Int64
    let reverseDependents: [String]
    let reverseDepsCheckFailed: Bool
    let commandArguments: [String]

    var commandPreview: String {
        "brew " + commandArguments.joined(separator: " ")
    }
}

struct MiseToolItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let version: String
    let requestedVersion: String?
    let installPath: String?
    let sourceType: String?
    let sourcePath: String?
    let installed: Bool
    let active: Bool
    let broken: Bool
    let latestVersion: String?
    let bumpVersion: String?
    let isOutdated: Bool

    init(
        name: String,
        version: String,
        requestedVersion: String? = nil,
        installPath: String? = nil,
        sourceType: String? = nil,
        sourcePath: String? = nil,
        installed: Bool = true,
        active: Bool = true,
        broken: Bool = false,
        latestVersion: String? = nil,
        bumpVersion: String? = nil,
        isOutdated: Bool = false
    ) {
        self.id = "\(name)@\(version)#\(installPath ?? sourcePath ?? "default")"
        self.name = name
        self.version = version
        self.requestedVersion = requestedVersion
        self.installPath = installPath
        self.sourceType = sourceType
        self.sourcePath = sourcePath
        self.installed = installed
        self.active = active
        self.broken = broken
        self.latestVersion = latestVersion
        self.bumpVersion = bumpVersion
        self.isOutdated = isOutdated
    }

    var targetUpgradeVersion: String {
        if let bumpVersion, !bumpVersion.isEmpty {
            return bumpVersion
        }
        return latestVersion ?? version
    }

    var sourceDisplay: String {
        if let sourcePath, !sourcePath.isEmpty {
            return MoleModuleParsers.abbreviateHomePath(sourcePath)
        }
        if let sourceType, !sourceType.isEmpty {
            return sourceType
        }
        return L("全局/默认")
    }
}

struct MasOutdatedItem: Identifiable, Equatable, Sendable {
    let id: String
    let appID: String
    let name: String
    let installedVersion: String
    let latestVersion: String

    init(appID: String, name: String, installedVersion: String, latestVersion: String) {
        self.id = "mas:\(appID)"
        self.appID = appID
        self.name = name
        self.installedVersion = installedVersion
        self.latestVersion = latestVersion
    }
}

enum AppUpgradeItemState: Equatable, Sendable {
    case queued
    case fetching
    case waitingAppQuit
    case installing(stage: String?)
    case failed(message: String, commandToCopy: String?)

    var isActive: Bool {
        switch self {
        case .queued, .fetching, .waitingAppQuit, .installing:
            return true
        case .failed:
            return false
        }
    }
}

enum AppVersionComparator {
    static func normalizedCoreVersion(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text = String(text.dropFirst())
        }
        if let comma = text.firstIndex(of: ",") {
            text = String(text[..<comma])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        guard let leftParts = numericComponents(lhs),
              let rightParts = numericComponents(rhs) else {
            return .orderedSame
        }
        let maxCount = max(leftParts.count, rightParts.count)
        for idx in 0 ..< maxCount {
            let l = idx < leftParts.count ? leftParts[idx] : 0
            let r = idx < rightParts.count ? rightParts[idx] : 0
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        return .orderedSame
    }

    static func isDowngrade(localVersion: String, targetVersion: String) -> Bool {
        guard numericComponents(localVersion) != nil,
              numericComponents(targetVersion) != nil else {
            return false
        }
        return compare(localVersion, targetVersion) == .orderedDescending
    }

    private static func numericComponents(_ raw: String) -> [Int]? {
        let core = normalizedCoreVersion(raw)
        guard !core.isEmpty, core.lowercased() != "latest" else { return nil }
        // Split on "." and extract leading digits of each segment (handles suffixes like "1.2.3-beta1" or "1.2.3b").
        let rawSegments = core.split(separator: ".", omittingEmptySubsequences: true)
        guard !rawSegments.isEmpty else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(rawSegments.count)
        for seg in rawSegments {
            let digits = seg.prefix { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty, let value = Int(digits) else { return nil }
            nums.append(value)
        }
        return nums
    }
}

enum AppUpdateSourceFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case brewCask
    case brewFormula
    case mise
    case mas

    var id: Self { self }

    var title: String {
        switch self {
        case .all: L("全部")
        case .brewCask: L("Brew 应用")
        case .brewFormula: L("Brew 工具")
        case .mise: "mise"
        case .mas: "App Store"
        }
    }
}

enum UnifiedUpdateSource: Equatable, Hashable, Sendable {
    case brewCask(name: String)
    case brewFormula(name: String)
    case mise(name: String, useBump: Bool)
    case mas(appID: String, name: String)
}

struct UnifiedUpdateItem: Identifiable, Equatable, Sendable {
    let id: String
    let source: UnifiedUpdateSource
    let title: String
    let identifier: String
    let currentVersion: String
    let latestVersion: String
    let detail: String?
    let badgeText: String
    let tint: Color
    let pinned: Bool
    let autoUpdates: Bool
    let appPath: String?
    let homepage: String?
}

enum BrewMatchConfidence: Int, Comparable, Equatable, Sendable {
    case exactBundleID = 3
    case exactAppName = 2
    case nameMatch = 1
    case manual = 0

    static func < (lhs: BrewMatchConfidence, rhs: BrewMatchConfidence) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var title: String {
        switch self {
        case .exactBundleID: L("精确匹配")
        case .exactAppName: L("包名匹配")
        case .nameMatch: L("名称匹配")
        case .manual: L("手动指定")
        }
    }

    var tint: Color {
        switch self {
        case .exactBundleID: .green
        case .exactAppName: .blue
        case .nameMatch: .orange
        case .manual: .purple
        }
    }
}

struct BrewCaskCatalogEntry: Identifiable, Equatable, Hashable, Sendable {
    var id: String { token }
    let token: String
    let names: [String]
    let desc: String?
    let homepage: String?
    let version: String
    let autoUpdates: Bool
    let tap: String
    let appBundleNames: [String]
    let bundleIDs: [String]

    var primaryName: String {
        names.first ?? token
    }

    var isVariantToken: Bool {
        token.contains("@") || token.hasSuffix("-beta") || token.hasSuffix("-nightly") || token.hasSuffix("-dev")
    }
}

struct BrewCaskMatch: Equatable, Hashable, Sendable {
    let entry: BrewCaskCatalogEntry
    let confidence: BrewMatchConfidence
}

enum AppInstallOrigin: Equatable, Sendable {
    case brewCask(token: String, autoUpdates: Bool, version: String)
    case appStore
    case convertible(BrewCaskMatch)
    case unmatched

    var sortOrder: Int {
        switch self {
        case .convertible: 0
        case .unmatched: 1
        case .appStore: 2
        case .brewCask: 3
        }
    }
}

struct DiscoveredLocalApp: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let bundleFilename: String
    let bundleID: String
    let version: String
    let buildVersion: String
    let path: String
    let sizeBytes: Int64
    let sizeText: String
    let hasMASReceipt: Bool
    let origin: AppInstallOrigin

    var displayVersion: String {
        if !version.isEmpty { return version }
        if !buildVersion.isEmpty { return buildVersion }
        return "—"
    }
}

enum AppMigrateFilter: String, CaseIterable, Identifiable, Sendable {
    case convertible
    case brewManaged
    case appStore
    case unmatched
    case all

    var id: Self { self }

    var title: String {
        switch self {
        case .convertible: L("可转 Brew")
        case .brewManaged: L("已由 Brew 管理")
        case .appStore: "App Store"
        case .unmatched: L("未匹配")
        case .all: L("全部应用")
        }
    }
}

enum AppUpdateTaskSlot: String, Hashable, Sendable {
    case probe
    case refreshAll
    case brewUpdate
    case upgrade
    case migrate
    case brewAction
    case miseAction
    case installToolchain
}

enum AppUpdateToolchainKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case brew
    case mise
    case mas

    var id: Self { self }

    var displayName: String {
        switch self {
        case .brew: "Homebrew"
        case .mise: "mise"
        case .mas: "mas"
        }
    }

    var chipTitle: String {
        switch self {
        case .brew: "Brew"
        case .mise: "mise"
        case .mas: "mas"
        }
    }

    var symbol: String {
        switch self {
        case .brew: "mug.fill"
        case .mise: "wrench.and.screwdriver.fill"
        case .mas: "bag.fill"
        }
    }
}

enum ToolchainInstallState: Equatable, Sendable {
    case installing(status: String)
    case waitingInTerminal(command: String)
    case failed(message: String, commandToCopy: String?)

    var isInstalling: Bool {
        if case .installing = self { return true }
        return false
    }
}

struct AppUpdateRunSummary: Equatable, Sendable {
    let finishedAt: Date
    let title: String
    let succeededCount: Int
    let failedItems: [String]
    let wasCancelled: Bool
}
