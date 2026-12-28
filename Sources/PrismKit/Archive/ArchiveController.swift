// SPDX-License-Identifier: MIT

import AppKit
import Foundation

enum ArchiveSortKey: String, CaseIterable, Identifiable, Sendable {
    case name
    case size
    case modified

    var id: Self { self }

    var title: String {
        switch self {
        case .name: L("名称")
        case .size: L("大小")
        case .modified: L("修改日期")
        }
    }
}

struct ArchiveTabParametersSnapshot: Equatable, Sendable {
    var format: ArchiveFormat
    var compressionLevel: ArchiveCompressionLevel
    var splitSize: String
    var password: String
    var encryptHeaders: Bool
}

struct ArchiveToastMessage: Equatable, Identifiable, Sendable {
    enum Tone: Sendable {
        case info
        case success
        case warning
        case error
    }

    let id = UUID()
    let message: String
    let symbol: String
    let tone: Tone
    let actionTitle: String?
    let actionURL: URL?
    let secondaryActionTitle: String?
    let secondaryTabIDForTrash: UUID?

    init(
        message: String,
        symbol: String = "info.circle.fill",
        tone: Tone = .info,
        actionTitle: String? = nil,
        actionURL: URL? = nil,
        secondaryActionTitle: String? = nil,
        secondaryTabIDForTrash: UUID? = nil
    ) {
        self.message = message
        self.symbol = symbol
        self.tone = tone
        self.actionTitle = actionTitle
        self.actionURL = actionURL
        self.secondaryActionTitle = secondaryActionTitle
        self.secondaryTabIDForTrash = secondaryTabIDForTrash
    }
}

struct ArchiveAppInstallConflictPrompt: Identifiable, Equatable, Sendable {
    let id = UUID()
    let appInfo: ArchiveAppBundleInfo
    let destinationDir: URL
    let isRunning: Bool
    let isDestinationNotWritable: Bool
    let existingURL: URL?
    let comparison: ArchiveAppInstallComparison
}

struct ArchivePkgPayloadSheetState: Identifiable, Equatable, Sendable {
    let id = UUID()
    let packageName: String
    let payloadFiles: [String]
    let errorMessage: String?
}

enum ArchiveMoveValidationResult: Equatable, Sendable {
    case valid(destinationPath: String)
    case invalidSelf
    case invalidSameParent
    case invalidParentIntoDescendant
    case invalidTargetIsAppBundle
    case invalidReadOnly
}

struct ArchiveFolderTreeItem: Identifiable, Equatable, Sendable {
    var id: String { path }
    let name: String
    let path: String
    let depth: Int
}

struct ArchiveSummaryStats: Equatable, Sendable {
    let uncompressed: Int64
    let compressed: Int64
    let fileCount: Int
    let folderCount: Int
    let hasEncrypted: Bool
}

@MainActor
final class ArchiveTabSession: ObservableObject, Identifiable {
    let id: UUID
    @Published var archiveURL: URL?
    @Published var originalFormat: ArchiveFormat
    @Published var selectedFormat: ArchiveFormat
    @Published var compressionLevel: ArchiveCompressionLevel
    @Published var splitSize: String
    @Published var password: String
    @Published var encryptHeaders: Bool
    @Published var excludeSystemHiddenFiles: Bool
    @Published var baseEntries: [ArchiveEntry]
    @Published var draft: ArchiveDraftChanges
    @Published var currentFolderPath: String
    @Published var searchQuery: String
    @Published var sortKey: ArchiveSortKey
    @Published var sortAscending: Bool
    @Published var selectedEntryPaths: Set<String>
    @Published var needsPassword: Bool
    @Published var passwordErrorMessage: String?
    @Published var isLoading: Bool
    @Published var loadErrorMessage: String?
    @Published var lastTestSummary: String?

    @Published var dmgMountHandle: DMGMountHandle?
    @Published var pendingSLAText: String?
    @Published var slaAccepted: Bool = false
    @Published var detectedApps: [ArchiveAppBundleInfo] = []
    @Published var detectedPackages: [ArchivePkgItemInfo] = []
    @Published var hasApplicationsSymlink: Bool = false
    @Published var selectedHeroAppPath: String?
    @Published var expandedAppBundlePaths: Set<String> = []
    @Published var isInstallingApp: Bool = false
    @Published var lastInstalledAppURL: URL?
    @Published var lastInstalledAppName: String?
    @Published var installConflictPrompt: ArchiveAppInstallConflictPrompt?
    @Published var pkgPayloadSheet: ArchivePkgPayloadSheetState?
    @Published var appDetailSheet: ArchiveAppBundleInfo?

    var initialSnapshot: ArchiveTabParametersSnapshot

    init(
        id: UUID = UUID(),
        archiveURL: URL? = nil,
        format: ArchiveFormat = .zip,
        compressionLevel: ArchiveCompressionLevel = .normal,
        splitSize: String = "",
        password: String = "",
        encryptHeaders: Bool = false,
        excludeSystemHiddenFiles: Bool = true
    ) {
        self.id = id
        self.archiveURL = archiveURL
        self.originalFormat = format
        self.selectedFormat = format
        self.compressionLevel = compressionLevel
        self.splitSize = splitSize
        self.password = password
        self.encryptHeaders = encryptHeaders
        self.excludeSystemHiddenFiles = excludeSystemHiddenFiles
        self.baseEntries = []
        self.draft = ArchiveDraftChanges()
        self.currentFolderPath = ""
        self.searchQuery = ""
        self.sortKey = .name
        self.sortAscending = true
        self.selectedEntryPaths = []
        self.needsPassword = false
        self.passwordErrorMessage = nil
        self.isLoading = false
        self.loadErrorMessage = nil
        self.lastTestSummary = nil
        self.initialSnapshot = ArchiveTabParametersSnapshot(
            format: format,
            compressionLevel: compressionLevel,
            splitSize: splitSize,
            password: password,
            encryptHeaders: encryptHeaders
        )
    }

    var title: String {
        archiveURL?.lastPathComponent ?? L("未命名归档")
    }

    var capability: ArchiveCapability {
        originalFormat.capability
    }

    var isDiskImage: Bool {
        originalFormat.isDiskImage
    }

    var isReadOnly: Bool {
        archiveURL != nil && !capability.canModifyInWorkbench
    }

    var hasSoftwareBanner: Bool {
        !detectedApps.isEmpty || !detectedPackages.isEmpty
    }

    var activeHeroApp: ArchiveAppBundleInfo? {
        if let selectedHeroAppPath,
           let matched = detectedApps.first(where: { $0.relativePath == selectedHeroAppPath }) {
            return matched
        }
        return detectedApps.first
    }

    var currentParametersSnapshot: ArchiveTabParametersSnapshot {
        ArchiveTabParametersSnapshot(
            format: selectedFormat,
            compressionLevel: compressionLevel,
            splitSize: splitSize,
            password: password,
            encryptHeaders: encryptHeaders
        )
    }

    var parametersChangedFromInitial: Bool {
        archiveURL != nil && currentParametersSnapshot != initialSnapshot
    }

    var hasUnsavedChanges: Bool {
        if archiveURL == nil {
            return !draft.additions.isEmpty || !draft.virtualFolders.isEmpty
        }
        return !draft.isEmpty || parametersChangedFromInitial
    }

    var effectiveEntries: [ArchiveEntry] {
        ArchiveController.applyDraftOverlay(baseEntries: baseEntries, draft: draft)
    }

    var displayNodes: [ArchiveDisplayNode] {
        ArchiveController.buildTreeNodes(
            entries: effectiveEntries,
            folderPath: currentFolderPath,
            searchQuery: searchQuery,
            sortKey: sortKey,
            sortAscending: sortAscending,
            expandedAppBundles: expandedAppBundlePaths,
            dmgMountPoint: dmgMountHandle?.primaryMountPoint,
            hideApplicationsSymlinkAtRoot: hasApplicationsSymlink
        )
    }

    var folderTreeItems: [ArchiveFolderTreeItem] {
        var folderPaths = Set<String>()
        for entry in effectiveEntries {
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard !parts.isEmpty else { continue }
            let limit = entry.isDirectory ? parts.count : max(0, parts.count - 1)
            for idx in 0..<limit {
                let seg = parts[idx]
                let candidatePath = parts[...idx].joined(separator: "/")
                if (ArchiveAppBundleInspector.isAppBundlePath(seg) || ArchiveAppBundleInspector.isInstallerPackagePath(seg))
                    && !expandedAppBundlePaths.contains(candidatePath) {
                    break
                }
                if idx == 0 && hasApplicationsSymlink && entry.isSymlinkToApplications {
                    break
                }
                folderPaths.insert(candidatePath)
            }
        }

        let sortedPaths = folderPaths.sorted { lhs, rhs in
            let lParts = lhs.split(separator: "/", omittingEmptySubsequences: true)
            let rParts = rhs.split(separator: "/", omittingEmptySubsequences: true)
            for (l, r) in zip(lParts, rParts) {
                let cmp = l.localizedStandardCompare(r)
                if cmp != .orderedSame { return cmp == .orderedAscending }
            }
            return lParts.count < rParts.count
        }
        return sortedPaths.map { path in
            let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            return ArchiveFolderTreeItem(
                name: parts.last ?? path,
                path: path,
                depth: max(0, parts.count - 1)
            )
        }
    }

    var summaryStats: ArchiveSummaryStats {
        var uncompressed: Int64 = 0
        var compressed: Int64 = 0
        var fileCount = 0
        var folderCount = 0
        var hasEncrypted = false
        var seenFolders = Set<String>()

        for entry in effectiveEntries {
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            var insideCollapsedBundle = false
            if parts.count > 1 {
                for idx in 0..<(parts.count - 1) {
                    let seg = parts[idx]
                    if ArchiveAppBundleInspector.isAppBundlePath(seg) || ArchiveAppBundleInspector.isInstallerPackagePath(seg) {
                        let bundlePath = parts[...idx].joined(separator: "/")
                        if !expandedAppBundlePaths.contains(bundlePath) {
                            insideCollapsedBundle = true
                            break
                        }
                    }
                }
            }
            if insideCollapsedBundle { continue }
            if entry.isEncrypted { hasEncrypted = true }
            if entry.isDirectory {
                if seenFolders.insert(entry.path).inserted { folderCount += 1 }
            } else {
                fileCount += 1
                uncompressed += max(0, entry.uncompressedSize)
                compressed += max(0, entry.compressedSize)
            }
        }
        return ArchiveSummaryStats(
            uncompressed: uncompressed,
            compressed: compressed,
            fileCount: fileCount,
            folderCount: folderCount,
            hasEncrypted: hasEncrypted
        )
    }
}

@MainActor
final class ArchiveController: ObservableObject {
    static let shared: ArchiveController = {
        isInstantiated = true
        return ArchiveController()
    }()
    private(set) static var isInstantiated = false

    static let systemExcludePatterns = [".DS_Store", "__MACOSX", "._*"]

    private let bridge: ArchiveEngineBridge
    private let dmgService: ArchiveDMGService
    private let configStore: ConfigStore

    @Published var tabs: [ArchiveTabSession] = []
    @Published var activeTabID: UUID?
    @Published var engineAvailability: ArchiveEngineAvailability = .notFound
    @Published var isProbingEngine = false
    @Published var isInstallingEngine = false
    @Published var engineInstallProgress: Double = 0
    @Published var engineInstallError: String?
    @Published var saveErrorMessage: String?
    @Published var statusToast: ArchiveToastMessage?
    @Published var tasks: [ArchiveTaskItem] = []

    var activeTab: ArchiveTabSession? {
        guard let activeTabID else { return tabs.first }
        return tabs.first { $0.id == activeTabID } ?? tabs.first
    }

    init(
        bridge: ArchiveEngineBridge = .shared,
        dmgService: ArchiveDMGService = .shared,
        configStore: ConfigStore = .shared
    ) {
        self.bridge = bridge
        self.dmgService = dmgService
        self.configStore = configStore
    }

    // MARK: - Engine Management

    func refreshEngineAvailability() async {
        isProbingEngine = true
        let custom = configStore.config.archive.customEnginePath
        let availability = await bridge.probe(customPath: custom)
        engineAvailability = availability
        isProbingEngine = false
    }

    @discardableResult
    func installOfficialEngine() async -> Bool {
        guard !isInstallingEngine else { return false }
        isInstallingEngine = true
        engineInstallProgress = 0.05
        engineInstallError = nil

        let taskID = beginTask(kind: .installEngine, title: L("下载并安装官方 7zz 引擎"), subtitle: "ip7z/7zip")
        do {
            let availability = try await bridge.installOfficialEngine { [weak self] pct in
                DispatchQueue.main.async {
                    self?.engineInstallProgress = pct
                    self?.updateTask(id: taskID, progress: pct, currentFile: nil)
                }
            }
            engineAvailability = availability
            isInstallingEngine = false
            if case .available = availability {
                finishTask(id: taskID, status: .succeeded, outputURL: nil)
                return true
            }
            let msg = L("安装完成但未检测到可用 7zz")
            engineInstallError = msg
            finishTask(id: taskID, status: .failed(msg), outputURL: nil)
            return false
        } catch {
            isInstallingEngine = false
            engineInstallError = error.localizedDescription
            finishTask(id: taskID, status: .failed(error.localizedDescription), outputURL: nil)
            return false
        }
    }

    private func requireEnginePath() async throws -> String {
        if case .available(let path, _, _) = engineAvailability {
            return path
        }
        await refreshEngineAvailability()
        if case .available(let path, _, _) = engineAvailability {
            return path
        }
        throw ArchiveEngineError.engineNotFound
    }

    // MARK: - Tabs & Loading

    func ensureInitialTabIfEmpty() {
        if tabs.isEmpty {
            openNewDraftTab()
        }
    }

    @discardableResult
    func openNewDraftTab(
        prefilledFiles: [URL] = [],
        preset: ArchiveCompressPreset? = nil
    ) -> ArchiveTabSession {
        let cfg = configStore.config.archive
        let defaultPreset = preset
            ?? cfg.compressPresets.first { $0.id == cfg.defaultCompressPresetID }
            ?? ArchiveCompressPreset.builtInDefaults.first
        let tab = ArchiveTabSession(
            archiveURL: nil,
            format: defaultPreset?.format ?? .zip,
            compressionLevel: defaultPreset?.compressionLevel ?? .normal,
            splitSize: defaultPreset?.splitVolumeSpec ?? "",
            password: "",
            encryptHeaders: defaultPreset?.encryptHeaders ?? false,
            excludeSystemHiddenFiles: defaultPreset?.excludeSystemHiddenFiles ?? cfg.excludeSystemHiddenFiles
        )
        tabs.append(tab)
        activeTabID = tab.id
        if !prefilledFiles.isEmpty {
            stageAdditions(prefilledFiles, intoFolder: "", tabID: tab.id)
        }
        return tab
    }

    func openArchive(url rawURL: URL, password: String? = nil) {
        let url = rawURL.standardizedFileURL
        if ArchiveFormat.isExcludedSoftwareOrContainer(url) {
            statusToast = ArchiveToastMessage(
                message: String(format: L("“%@”属于软件或容器文件，不支持作为压缩包解压。"), url.lastPathComponent),
                symbol: "info.circle.fill",
                tone: .warning
            )
            return
        }

        if let existing = tabs.first(where: { $0.archiveURL?.standardizedFileURL == url }) {
            activeTabID = existing.id
            if let password {
                existing.password = password
                Task { await reloadTab(id: existing.id) }
            }
            return
        }

        if tabs.count == 1, let only = tabs.first, only.archiveURL == nil, !only.hasUnsavedChanges {
            let detected = ArchiveFormat.detect(from: url) ?? .zip
            only.archiveURL = url
            only.originalFormat = detected
            only.selectedFormat = detected
            only.password = password ?? ""
            only.initialSnapshot = only.currentParametersSnapshot
            only.currentFolderPath = ""
            only.searchQuery = ""
            only.selectedEntryPaths = []
            only.dmgMountHandle = nil
            only.pendingSLAText = nil
            only.slaAccepted = false
            only.detectedApps = []
            only.detectedPackages = []
            only.hasApplicationsSymlink = false
            only.selectedHeroAppPath = nil
            only.expandedAppBundlePaths = []
            only.lastInstalledAppURL = nil
            only.lastInstalledAppName = nil
            activeTabID = only.id
            configStore.config.archive.recordRecentArchive(url.path)
            Task { await reloadTab(id: only.id) }
            return
        }

        let detected = ArchiveFormat.detect(from: url) ?? .zip
        let tab = ArchiveTabSession(
            archiveURL: url,
            format: detected,
            compressionLevel: .normal,
            splitSize: "",
            password: password ?? "",
            encryptHeaders: false,
            excludeSystemHiddenFiles: configStore.config.archive.excludeSystemHiddenFiles
        )
        tabs.append(tab)
        activeTabID = tab.id
        configStore.config.archive.recordRecentArchive(url.path)
        Task { await reloadTab(id: tab.id) }
    }

    func reloadTab(id: UUID) async {
        guard let tab = tabs.first(where: { $0.id == id }), let url = tab.archiveURL else { return }
        if tab.isDiskImage {
            await reloadDMGTab(tab, url: url)
            return
        }

        tab.isLoading = true
        tab.loadErrorMessage = nil
        tab.passwordErrorMessage = nil

        let attemptedPwd = !tab.password.isEmpty
        do {
            let enginePath = try await requireEnginePath()
            let entries = try await bridge.listEntries(
                enginePath: enginePath,
                archiveURL: url,
                format: tab.originalFormat,
                password: tab.password.isEmpty ? nil : tab.password,
                strictPathValidation: false
            )
            tab.baseEntries = entries
            // 解锁现有加密归档成功后，将密码同步进初始快照，避免直接触发未保存状态。
            tab.initialSnapshot.password = tab.password
            tab.needsPassword = false
            tab.isLoading = false
            await refreshArchiveSoftwareSummary(tab: tab, enginePath: enginePath)
        } catch let err as ArchiveEngineError {
            tab.isLoading = false
            switch err {
            case .passwordRequired:
                tab.needsPassword = true
                if attemptedPwd {
                    tab.passwordErrorMessage = L("密码不正确，请重试。")
                    tab.password = ""
                } else {
                    tab.passwordErrorMessage = nil
                }
            case .wrongPassword:
                tab.needsPassword = true
                tab.passwordErrorMessage = L("密码不正确，请重试。")
                tab.password = ""
            default:
                tab.loadErrorMessage = err.localizedDescription
            }
        } catch {
            tab.isLoading = false
            tab.loadErrorMessage = error.localizedDescription
        }
    }

    private func reloadDMGTab(_ tab: ArchiveTabSession, url: URL) async {
        tab.isLoading = true
        tab.loadErrorMessage = nil
        tab.passwordErrorMessage = nil
        tab.pendingSLAText = nil

        let taskID = beginTask(kind: .mountDMG, title: url.lastPathComponent, subtitle: L("后台只读静音挂载"))
        do {
            let handle = try await dmgService.attach(
                dmgURL: url,
                tabID: tab.id,
                password: tab.password.isEmpty ? nil : tab.password,
                acceptSLA: tab.slaAccepted
            )
            tab.dmgMountHandle = handle
            let entries = try dmgService.listMountedEntries(
                at: handle.primaryMountPoint,
                expandedAppBundles: tab.expandedAppBundlePaths
            )
            tab.baseEntries = entries
            tab.initialSnapshot.password = tab.password
            tab.needsPassword = false
            tab.isLoading = false
            finishTask(id: taskID, status: .succeeded, outputURL: nil)
            refreshDMGSoftwareSummary(tab: tab, mountPoint: handle.primaryMountPoint, entries: entries)
        } catch let err as ArchiveDMGError {
            tab.isLoading = false
            switch err {
            case .passwordRequired:
                tab.needsPassword = true
                tab.passwordErrorMessage = nil
                finishTask(id: taskID, status: .cancelled, outputURL: nil)
            case .wrongPassword:
                tab.needsPassword = true
                tab.passwordErrorMessage = L("DMG 镜像密码不正确，请重新输入。")
                tab.password = ""
                finishTask(id: taskID, status: .failed(err.localizedDescription), outputURL: nil)
            case .slaRequired(let text):
                tab.pendingSLAText = text
                finishTask(id: taskID, status: .cancelled, outputURL: nil)
            default:
                tab.loadErrorMessage = err.localizedDescription
                finishTask(id: taskID, status: .failed(err.localizedDescription), outputURL: nil)
            }
        } catch {
            tab.isLoading = false
            tab.loadErrorMessage = error.localizedDescription
            finishTask(id: taskID, status: .failed(error.localizedDescription), outputURL: nil)
        }
    }

    @discardableResult
    func closeTab(id: UUID, force: Bool = false) -> Bool {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return true }
        let tab = tabs[idx]
        if !force && tab.hasUnsavedChanges {
            return false
        }
        cleanupPreviewCache(for: id)
        if tab.isDiskImage || tab.dmgMountHandle != nil {
            let tabIDToDetach = id
            Task { await self.dmgService.detach(tabID: tabIDToDetach) }
        }
        tabs.remove(at: idx)
        if activeTabID == id {
            if tabs.indices.contains(idx) {
                activeTabID = tabs[idx].id
            } else {
                activeTabID = tabs.last?.id
            }
        }
        return true
    }

    // MARK: - Staged Draft Editing

    func stageAdditions(_ urls: [URL], intoFolder folderPath: String, tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        guard tab.archiveURL == nil || tab.capability.canModifyInWorkbench else { return }

        let fm = FileManager.default
        let normalizedFolder = ArchiveEngineBridge.sanitizeArchiveRelativePath(folderPath) ?? ""

        for rawURL in urls {
            let url = rawURL.standardizedFileURL
            guard fm.fileExists(atPath: url.path) else { continue }
            var isDir: ObjCBool = false
            _ = fm.fileExists(atPath: url.path, isDirectory: &isDir)
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let size: Int64 = isDir.boolValue ? 0 : ((attrs?[.size] as? NSNumber)?.int64Value ?? 0)

            let targetPath = normalizedFolder.isEmpty
                ? url.lastPathComponent
                : "\(normalizedFolder)/\(url.lastPathComponent)"

            guard let safeTarget = ArchiveEngineBridge.sanitizeArchiveRelativePath(targetPath) else { continue }
            tab.draft.additions.removeAll { $0.targetPath == safeTarget }
            tab.draft.deletions.remove(safeTarget)
            tab.draft.additions.append(ArchivePendingAddition(
                sourceURL: url,
                targetPath: safeTarget,
                isDirectory: isDir.boolValue,
                size: size
            ))
        }
    }

    func stageDeletions(_ paths: Set<String>, tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }), !paths.isEmpty else { return }
        guard tab.archiveURL == nil || tab.capability.canModifyInWorkbench else { return }

        for path in paths {
            tab.draft.additions.removeAll { $0.targetPath == path || $0.targetPath.hasPrefix(path + "/") }
            tab.draft.virtualFolders.remove(path)
            tab.draft.virtualFolders = tab.draft.virtualFolders.filter { !$0.hasPrefix(path + "/") }

            for entry in tab.baseEntries where !tab.draft.deletions.contains(entry.path) {
                let mapped = tab.draft.renames[entry.path] ?? entry.path
                if mapped == path || mapped.hasPrefix(path + "/") {
                    tab.draft.deletions.insert(entry.path)
                    tab.draft.renames.removeValue(forKey: entry.path)
                }
            }
        }
        tab.selectedEntryPaths.subtract(paths)
    }

    func stageRename(oldPath: String, newName: String, tabID: UUID) {
        let cleanName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanName.contains("/"), !cleanName.contains("\\"), cleanName != "..", cleanName != "." else {
            return
        }
        let parent = (oldPath as NSString).deletingLastPathComponent
        let newPath = parent.isEmpty ? cleanName : "\(parent)/\(cleanName)"
        stageRenamePath(oldPath: oldPath, newPath: newPath, tabID: tabID)
    }

    nonisolated static func validateMove(
        sourcePath: String,
        intoFolder folderPath: String,
        targetNodeKind: ArchiveNodeKind = .folder,
        isReadOnly: Bool = false
    ) -> ArchiveMoveValidationResult {
        guard !isReadOnly else { return .invalidReadOnly }
        if targetNodeKind == .macAppBundle || targetNodeKind == .macInstallerPackage {
            return .invalidTargetIsAppBundle
        }
        guard let safeSource = ArchiveEngineBridge.sanitizeArchiveRelativePath(sourcePath) else {
            return .invalidSelf
        }
        let safeFolder = ArchiveEngineBridge.sanitizeArchiveRelativePath(folderPath) ?? ""
        if safeSource == safeFolder {
            return .invalidSelf
        }
        if !safeFolder.isEmpty && safeFolder.hasPrefix(safeSource + "/") {
            return .invalidParentIntoDescendant
        }
        let sourceParent = (safeSource as NSString).deletingLastPathComponent
        let normalizedParent = (sourceParent == "." ? "" : sourceParent)
        if normalizedParent == safeFolder {
            return .invalidSameParent
        }
        let name = (safeSource as NSString).lastPathComponent
        let destinationPath = safeFolder.isEmpty ? name : "\(safeFolder)/\(name)"
        guard let safeDestination = ArchiveEngineBridge.sanitizeArchiveRelativePath(destinationPath) else {
            return .invalidSelf
        }
        if safeDestination == safeSource {
            return .invalidSameParent
        }
        return .valid(destinationPath: safeDestination)
    }

    @discardableResult
    func stageMove(
        paths: [String],
        intoFolder folderPath: String,
        targetNodeKind: ArchiveNodeKind = .folder,
        tabID: UUID
    ) -> Bool {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return false }
        let readOnly = tab.isReadOnly
        let existingPaths = Set(tab.effectiveEntries.map(\.path))
        var movedAny = false

        for rawPath in paths {
            let result = Self.validateMove(
                sourcePath: rawPath,
                intoFolder: folderPath,
                targetNodeKind: targetNodeKind,
                isReadOnly: readOnly
            )
            switch result {
            case .valid(let destinationPath):
                if existingPaths.contains(destinationPath) && destinationPath != rawPath {
                    statusToast = ArchiveToastMessage(
                        message: String(format: L("目标文件夹已存在同名项“%@”。"), (destinationPath as NSString).lastPathComponent),
                        symbol: "exclamationmark.circle.fill",
                        tone: .warning
                    )
                    continue
                }
                stageRenamePath(oldPath: rawPath, newPath: destinationPath, tabID: tabID)
                movedAny = true
            case .invalidTargetIsAppBundle:
                statusToast = ArchiveToastMessage(
                    message: L("不能将文件拖入 .app 应用或安装包内部。"),
                    symbol: "hand.raised.fill",
                    tone: .warning
                )
            case .invalidParentIntoDescendant:
                statusToast = ArchiveToastMessage(
                    message: L("不能将文件夹移动到它自己的子文件夹中。"),
                    symbol: "arrow.uturn.backward.circle.fill",
                    tone: .warning
                )
            case .invalidSelf, .invalidSameParent, .invalidReadOnly:
                break
            }
        }
        return movedAny
    }

    private func stageRenamePath(oldPath: String, newPath: String, tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        guard tab.archiveURL == nil || tab.capability.canModifyInWorkbench else { return }
        guard newPath != oldPath else { return }

        for i in tab.draft.additions.indices {
            let p = tab.draft.additions[i].targetPath
            if p == oldPath {
                tab.draft.additions[i].targetPath = newPath
            } else if p.hasPrefix(oldPath + "/") {
                let suffix = String(p.dropFirst(oldPath.count))
                tab.draft.additions[i].targetPath = newPath + suffix
            }
        }

        if !tab.draft.virtualFolders.isEmpty {
            var updatedFolders: Set<String> = []
            for folder in tab.draft.virtualFolders {
                if folder == oldPath {
                    updatedFolders.insert(newPath)
                } else if folder.hasPrefix(oldPath + "/") {
                    updatedFolders.insert(newPath + String(folder.dropFirst(oldPath.count)))
                } else {
                    updatedFolders.insert(folder)
                }
            }
            tab.draft.virtualFolders = updatedFolders
        }

        for entry in tab.baseEntries where !tab.draft.deletions.contains(entry.path) {
            let current = tab.draft.renames[entry.path] ?? entry.path
            if current == oldPath {
                if newPath == entry.path {
                    tab.draft.renames.removeValue(forKey: entry.path)
                } else {
                    tab.draft.renames[entry.path] = newPath
                }
            } else if current.hasPrefix(oldPath + "/") {
                let suffix = String(current.dropFirst(oldPath.count))
                let target = newPath + suffix
                if target == entry.path {
                    tab.draft.renames.removeValue(forKey: entry.path)
                } else {
                    tab.draft.renames[entry.path] = target
                }
            }
        }
    }

    func stageNewFolder(name: String, inFolder folderPath: String, tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        guard tab.archiveURL == nil || tab.capability.canModifyInWorkbench else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !clean.contains("/"), clean != "..", clean != "." else { return }
        let raw = folderPath.isEmpty ? clean : "\(folderPath)/\(clean)"
        guard let safe = ArchiveEngineBridge.sanitizeArchiveRelativePath(raw) else { return }
        tab.draft.virtualFolders.insert(safe)
    }

    func revertRename(originalPath: String, tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        tab.draft.renames.removeValue(forKey: originalPath)
    }

    func revertDeletion(path: String, tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        tab.draft.deletions.remove(path)
    }

    func resetPackagingParameters(tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        tab.selectedFormat = tab.initialSnapshot.format
        tab.compressionLevel = tab.initialSnapshot.compressionLevel
        tab.splitSize = tab.initialSnapshot.splitSize
        tab.password = tab.initialSnapshot.password
        tab.encryptHeaders = tab.initialSnapshot.encryptHeaders
    }

    func discardDraftChanges(tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        tab.draft = ArchiveDraftChanges()
        tab.selectedFormat = tab.initialSnapshot.format
        tab.compressionLevel = tab.initialSnapshot.compressionLevel
        tab.splitSize = tab.initialSnapshot.splitSize
        tab.password = tab.initialSnapshot.password
        tab.encryptHeaders = tab.initialSnapshot.encryptHeaders
    }

    // MARK: - Pure Helpers (Tree, Draft Overlay, Rename, Smart Extract, Collision)

    nonisolated static func applyDraftOverlay(
        baseEntries: [ArchiveEntry],
        draft: ArchiveDraftChanges
    ) -> [ArchiveEntry] {
        var resultByPath: [String: ArchiveEntry] = [:]

        for entry in baseEntries {
            if draft.deletions.contains(entry.path) {
                continue
            }
            if let renamedPath = draft.renames[entry.path] {
                var copy = entry
                copy.path = renamedPath
                copy.isStagedRename = true
                resultByPath[copy.path] = copy
            } else {
                resultByPath[entry.path] = entry
            }
        }

        for folder in draft.virtualFolders {
            if resultByPath[folder] == nil {
                resultByPath[folder] = ArchiveEntry(
                    path: folder,
                    uncompressedSize: 0,
                    compressedSize: 0,
                    modifiedAt: Date(),
                    isDirectory: true,
                    isEncrypted: false,
                    crc: nil,
                    method: nil,
                    isStagedAddition: true
                )
            }
        }

        for addition in draft.additions {
            resultByPath[addition.targetPath] = ArchiveEntry(
                path: addition.targetPath,
                uncompressedSize: addition.size,
                compressedSize: addition.size,
                modifiedAt: Date(),
                isDirectory: addition.isDirectory,
                isEncrypted: false,
                crc: nil,
                method: nil,
                isStagedAddition: true
            )
        }

        return Array(resultByPath.values).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    nonisolated static func buildTreeNodes(
        entries: [ArchiveEntry],
        folderPath: String,
        searchQuery: String,
        sortKey: ArchiveSortKey = .name,
        sortAscending: Bool = true,
        expandedAppBundles: Set<String> = [],
        dmgMountPoint: URL? = nil,
        hideApplicationsSymlinkAtRoot: Bool = false
    ) -> [ArchiveDisplayNode] {
        func classifyNodeKind(name: String, fullPath: String, isDir: Bool, isAppsLink: Bool) -> ArchiveNodeKind {
            if isAppsLink { return .applicationsSymlink }
            if ArchiveAppBundleInspector.isAppBundlePath(name) && isDir { return .macAppBundle }
            if ArchiveAppBundleInspector.isInstallerPackagePath(name) { return .macInstallerPackage }
            if isDir { return .folder }
            return .file
        }

        func localURLIfMounted(fullPath: String) -> URL? {
            guard let dmgMountPoint else { return nil }
            guard let safe = ArchiveEngineBridge.sanitizeArchiveRelativePath(fullPath) else { return nil }
            return dmgMountPoint.appendingPathComponent(safe)
        }

        func isInsideCollapsedBundle(_ path: String) -> Bool {
            let parts = path.split(separator: "/", omittingEmptySubsequences: true)
            guard parts.count > 1 else { return false }
            for idx in 0..<(parts.count - 1) {
                let seg = String(parts[idx])
                if ArchiveAppBundleInspector.isAppBundlePath(seg) || ArchiveAppBundleInspector.isInstallerPackagePath(seg) {
                    let bundlePath = parts[...idx].joined(separator: "/")
                    if !expandedAppBundles.contains(bundlePath) {
                        return true
                    }
                }
            }
            return false
        }

        func sortNodes(_ nodes: [ArchiveDisplayNode]) -> [ArchiveDisplayNode] {
            nodes.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory && !rhs.isDirectory
                }
                let comparison: ComparisonResult
                switch sortKey {
                case .name:
                    comparison = lhs.name.localizedStandardCompare(rhs.name)
                case .size:
                    if lhs.uncompressedSize == rhs.uncompressedSize {
                        comparison = lhs.name.localizedStandardCompare(rhs.name)
                    } else {
                        comparison = lhs.uncompressedSize < rhs.uncompressedSize ? .orderedAscending : .orderedDescending
                    }
                case .modified:
                    let lDate = lhs.modifiedAt ?? .distantPast
                    let rDate = rhs.modifiedAt ?? .distantPast
                    if lDate == rDate {
                        comparison = lhs.name.localizedStandardCompare(rhs.name)
                    } else {
                        comparison = lDate < rDate ? .orderedAscending : .orderedDescending
                    }
                }
                return sortAscending ? (comparison == .orderedAscending) : (comparison == .orderedDescending)
            }
        }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty {
            let matches = entries.filter { entry in
                if isInsideCollapsedBundle(entry.path) { return false }
                return entry.path.localizedCaseInsensitiveContains(trimmedQuery)
                    || entry.name.localizedCaseInsensitiveContains(trimmedQuery)
            }
            let mapped = matches.map { entry in
                let kind = classifyNodeKind(
                    name: entry.name,
                    fullPath: entry.path,
                    isDir: entry.isDirectory,
                    isAppsLink: entry.isSymlinkToApplications
                )
                return ArchiveDisplayNode(
                    name: entry.name,
                    fullPath: entry.path,
                    isDirectory: entry.isDirectory,
                    uncompressedSize: entry.uncompressedSize,
                    compressedSize: entry.compressedSize,
                    modifiedAt: entry.modifiedAt,
                    isEncrypted: entry.isEncrypted,
                    crc: entry.crc,
                    method: entry.method,
                    isStagedAddition: entry.isStagedAddition,
                    isStagedRename: entry.isStagedRename,
                    childCount: 0,
                    nodeKind: kind,
                    localFileURL: localURLIfMounted(fullPath: entry.path)
                )
            }
            return sortNodes(mapped)
        }

        let normalizedFolder = ArchiveEngineBridge.sanitizeArchiveRelativePath(folderPath) ?? ""
        let prefix = normalizedFolder.isEmpty ? "" : normalizedFolder + "/"

        struct Bucket {
            var entry: ArchiveEntry?
            var childNames: Set<String> = []
            var totalSize: Int64 = 0
            var totalPacked: Int64 = 0
            var anyEncrypted = false
            var anyStagedAdd = false
            var anyStagedRename = false
            var anyAppsSymlink = false
            var latestModified: Date?
        }

        var buckets: [String: Bucket] = [:]

        for entry in entries {
            guard prefix.isEmpty || entry.path.hasPrefix(prefix) else { continue }
            let remainder = prefix.isEmpty ? entry.path : String(entry.path.dropFirst(prefix.count))
            guard !remainder.isEmpty else { continue }

            let components = remainder.split(separator: "/", omittingEmptySubsequences: true)
            guard let first = components.first else { continue }
            let childName = String(first)

            var bucket = buckets[childName] ?? Bucket()
            if components.count == 1 {
                bucket.entry = entry
                bucket.totalSize += entry.uncompressedSize
                bucket.totalPacked += entry.compressedSize
                bucket.anyEncrypted = bucket.anyEncrypted || entry.isEncrypted
                bucket.anyStagedAdd = bucket.anyStagedAdd || entry.isStagedAddition
                bucket.anyStagedRename = bucket.anyStagedRename || entry.isStagedRename
                bucket.anyAppsSymlink = bucket.anyAppsSymlink || entry.isSymlinkToApplications
                if let mod = entry.modifiedAt, (bucket.latestModified == nil || mod > bucket.latestModified!) {
                    bucket.latestModified = mod
                }
            } else {
                let subName = String(components[1])
                bucket.childNames.insert(subName)
                bucket.totalSize += entry.uncompressedSize
                bucket.totalPacked += entry.compressedSize
                bucket.anyEncrypted = bucket.anyEncrypted || entry.isEncrypted
                bucket.anyStagedAdd = bucket.anyStagedAdd || entry.isStagedAddition
                if let mod = entry.modifiedAt, (bucket.latestModified == nil || mod > bucket.latestModified!) {
                    bucket.latestModified = mod
                }
            }
            buckets[childName] = bucket
        }

        let nodes: [ArchiveDisplayNode] = buckets.compactMap { childName, bucket in
            let fullPath = prefix + childName
            let isDir = (bucket.entry?.isDirectory ?? false) || !bucket.childNames.isEmpty
            let kind = classifyNodeKind(
                name: childName,
                fullPath: fullPath,
                isDir: isDir,
                isAppsLink: bucket.entry?.isSymlinkToApplications == true || bucket.anyAppsSymlink
            )
            if hideApplicationsSymlinkAtRoot && normalizedFolder.isEmpty && kind == .applicationsSymlink {
                return nil
            }
            let isAtomicBundle = (kind == .macAppBundle || kind == .macInstallerPackage)
            let showChildCount = isAtomicBundle && !expandedAppBundles.contains(fullPath) ? 0 : bucket.childNames.count
            let resolvedSize = isAtomicBundle ? bucket.totalSize : (isDir ? bucket.totalSize : (bucket.entry?.uncompressedSize ?? bucket.totalSize))
            let resolvedPacked = isAtomicBundle ? bucket.totalPacked : (isDir ? bucket.totalPacked : (bucket.entry?.compressedSize ?? bucket.totalPacked))
            return ArchiveDisplayNode(
                name: childName,
                fullPath: fullPath,
                isDirectory: isDir,
                uncompressedSize: resolvedSize,
                compressedSize: resolvedPacked,
                modifiedAt: bucket.entry?.modifiedAt ?? bucket.latestModified,
                isEncrypted: bucket.entry?.isEncrypted ?? bucket.anyEncrypted,
                crc: isDir ? nil : bucket.entry?.crc,
                method: isDir ? nil : bucket.entry?.method,
                isStagedAddition: bucket.entry?.isStagedAddition ?? bucket.anyStagedAdd,
                isStagedRename: bucket.entry?.isStagedRename ?? bucket.anyStagedRename,
                childCount: showChildCount,
                nodeKind: kind,
                localFileURL: localURLIfMounted(fullPath: fullPath)
            )
        }

        return sortNodes(nodes)
    }

    /// 过滤掉已被父目录重命名覆盖的子路径，保留最顶层重命名项并按路径长度升序排列。
    nonisolated static func topLevelRenamePairs(from renames: [String: String]) -> [(from: String, to: String)] {
        let sortedKeys = renames.keys.sorted { $0.count < $1.count }
        var kept: [(from: String, to: String)] = []
        for oldPath in sortedKeys {
            guard let newPath = renames[oldPath] else { continue }
            let coveredByAncestor = kept.contains { ancestor in
                oldPath.hasPrefix(ancestor.from + "/")
            }
            if !coveredByAncestor {
                kept.append((from: oldPath, to: newPath))
            }
        }
        return kept
    }

    nonisolated static func applyRenamesToStagingDirectory(
        renames: [String: String],
        in contentDir: URL,
        fileManager: FileManager = .default
    ) throws {
        for pair in topLevelRenamePairs(from: renames) {
            guard let safeOld = ArchiveEngineBridge.sanitizeArchiveRelativePath(pair.from),
                  let safeNew = ArchiveEngineBridge.sanitizeArchiveRelativePath(pair.to) else { continue }
            let oldURL = contentDir.appendingPathComponent(safeOld)
            let newURL = contentDir.appendingPathComponent(safeNew)
            guard fileManager.fileExists(atPath: oldURL.path) else { continue }
            try fileManager.createDirectory(at: newURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try moveMergingIfDirectory(from: oldURL, to: newURL, fileManager: fileManager)
        }
    }

    private nonisolated static func moveMergingIfDirectory(
        from src: URL,
        to dst: URL,
        fileManager: FileManager
    ) throws {
        if !fileManager.fileExists(atPath: dst.path) {
            try fileManager.moveItem(at: src, to: dst)
            return
        }
        var srcIsDir: ObjCBool = false
        var dstIsDir: ObjCBool = false
        _ = fileManager.fileExists(atPath: src.path, isDirectory: &srcIsDir)
        _ = fileManager.fileExists(atPath: dst.path, isDirectory: &dstIsDir)

        if srcIsDir.boolValue && dstIsDir.boolValue {
            let children = try fileManager.contentsOfDirectory(at: src, includingPropertiesForKeys: nil)
            for child in children {
                try moveMergingIfDirectory(
                    from: child,
                    to: dst.appendingPathComponent(child.lastPathComponent),
                    fileManager: fileManager
                )
            }
            try? fileManager.removeItem(at: src)
        } else {
            try fileManager.removeItem(at: dst)
            try fileManager.moveItem(at: src, to: dst)
        }
    }

    nonisolated static func smartExtractRootFolder(for entries: [ArchiveEntry], archiveURL: URL) -> String? {
        var topLevelNames: Set<String> = []
        for entry in entries {
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: true)
            guard let first = parts.first else { continue }
            topLevelNames.insert(String(first))
            if topLevelNames.count > 1 {
                return ArchiveFormat.archiveBaseName(for: archiveURL)
            }
        }
        if topLevelNames.count == 1 {
            return nil
        }
        return ArchiveFormat.archiveBaseName(for: archiveURL)
    }

    nonisolated static func resolveExtractDestination(
        entries: [ArchiveEntry],
        archiveURL: URL,
        baseDirectory: URL,
        smartRoot: Bool,
        fileManager: FileManager = .default
    ) -> URL {
        guard smartRoot else {
            return baseDirectory
        }
        if let multiFolder = smartExtractRootFolder(for: entries, archiveURL: archiveURL) {
            return uniqueDestinationURL(for: baseDirectory.appendingPathComponent(multiFolder, isDirectory: true), fileManager: fileManager)
        }
        if let singleRootName = entries.compactMap({ $0.path.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init) }).first {
            let desiredRoot = baseDirectory.appendingPathComponent(singleRootName)
            if fileManager.fileExists(atPath: desiredRoot.path) {
                return uniqueDestinationURL(
                    for: baseDirectory.appendingPathComponent(ArchiveFormat.archiveBaseName(for: archiveURL), isDirectory: true),
                    fileManager: fileManager
                )
            }
        }
        return baseDirectory
    }

    nonisolated static func uniqueDestinationURL(
        for desiredURL: URL,
        fileManager: FileManager = .default
    ) -> URL {
        if !fileManager.fileExists(atPath: desiredURL.path) {
            return desiredURL
        }
        let parent = desiredURL.deletingLastPathComponent()
        let detected = ArchiveFormat.detect(from: desiredURL)

        let stem: String
        let extSuffix: String
        if let detected {
            let name = desiredURL.lastPathComponent
            let lower = name.lowercased()
            if let matched = ArchiveFormat.supportedCompoundSuffixes.first(where: { lower.hasSuffix($0.0) }) {
                stem = String(name.dropLast(matched.0.count))
                extSuffix = String(name.suffix(matched.0.count))
            } else {
                stem = desiredURL.deletingPathExtension().lastPathComponent
                let rawExt = desiredURL.pathExtension
                extSuffix = rawExt.isEmpty ? ".\(detected.primaryExtension)" : ".\(rawExt)"
            }
        } else {
            let rawExt = desiredURL.pathExtension
            if rawExt.isEmpty {
                stem = desiredURL.lastPathComponent
                extSuffix = ""
            } else {
                stem = desiredURL.deletingPathExtension().lastPathComponent
                extSuffix = ".\(rawExt)"
            }
        }

        var index = 2
        while index < 10_000 {
            let candidate = parent.appendingPathComponent("\(stem) (\(index))\(extSuffix)")
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
        return parent.appendingPathComponent("\(stem)-\(UUID().uuidString)\(extSuffix)")
    }

    nonisolated static func defaultCombinedArchiveURL(
        for items: [URL],
        format: ArchiveFormat,
        fileManager: FileManager = .default
    ) -> URL {
        guard let first = items.first else {
            return fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop", isDirectory: true)
                .appendingPathComponent("Archive.\(format.primaryExtension)")
        }
        let parent = first.deletingLastPathComponent()
        let targetFormat = items.count > 1 ? format.multiItemWrappedFormat : format
        let baseName: String
        if items.count == 1 {
            var isDir: ObjCBool = false
            _ = fileManager.fileExists(atPath: first.path, isDirectory: &isDir)
            if isDir.boolValue {
                baseName = first.lastPathComponent
            } else {
                let stem = first.deletingPathExtension().lastPathComponent
                baseName = stem.isEmpty ? first.lastPathComponent : stem
            }
        } else {
            let parentName = parent.lastPathComponent
            baseName = (parentName.isEmpty || parentName == "/") ? L("归档") : parentName
        }

        let desired = parent.appendingPathComponent("\(baseName).\(targetFormat.primaryExtension)")
        return uniqueDestinationURL(for: desired, fileManager: fileManager)
    }

    // MARK: - Save & Repack Pipeline

    func saveTab(id: UUID) async throws {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        guard let existingURL = tab.archiveURL else {
            throw ArchiveEngineError.unsupportedOperation(L("新建压缩包请先选择保存位置。"))
        }
        try await commitTab(tab, to: existingURL)
    }

    func saveTabAs(id: UUID, destinationURL: URL) async throws {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        try await commitTab(tab, to: destinationURL)
    }

    private func commitTab(_ tab: ArchiveTabSession, to destinationURL: URL) async throws {
        let enginePath = try await requireEnginePath()
        let excludes = tab.excludeSystemHiddenFiles ? Self.systemExcludePatterns : []

        let hasMultipleItems = tab.effectiveEntries.count > 1 || tab.draft.additions.contains { $0.isDirectory } || !tab.draft.virtualFolders.isEmpty
        var targetFormat = tab.selectedFormat
        if hasMultipleItems && targetFormat.capability == .singleStream {
            targetFormat = targetFormat.multiItemWrappedFormat
            tab.selectedFormat = targetFormat
        }

        let taskID = beginTask(
            kind: .save,
            title: destinationURL.lastPathComponent,
            subtitle: L("保存压缩包改动")
        )

        do {
            let finalURL: URL
            if let sourceURL = tab.archiveURL,
               sourceURL == destinationURL,
               !tab.parametersChangedFromInitial,
               tab.originalFormat.capability == .writable,
               tab.draft.virtualFolders.isEmpty {
                try await commitIncrementalWritable(
                    tab: tab,
                    enginePath: enginePath,
                    sourceURL: sourceURL,
                    excludes: excludes,
                    taskID: taskID
                )
                finalURL = destinationURL
            } else {
                finalURL = try await commitFullRebuild(
                    tab: tab,
                    enginePath: enginePath,
                    destinationURL: destinationURL,
                    targetFormat: targetFormat,
                    excludes: excludes,
                    taskID: taskID
                )
            }

            cleanupPreviewCache(for: tab.id)
            tab.archiveURL = finalURL
            tab.originalFormat = targetFormat
            tab.draft = ArchiveDraftChanges()
            tab.initialSnapshot = tab.currentParametersSnapshot
            configStore.config.archive.recordRecentArchive(finalURL.path)
            finishTask(id: taskID, status: .succeeded, outputURL: finalURL)
            await reloadTab(id: tab.id)
        } catch {
            finishTask(id: taskID, status: .failed(error.localizedDescription), outputURL: nil)
            throw error
        }
    }

    private func commitIncrementalWritable(
        tab: ArchiveTabSession,
        enginePath: String,
        sourceURL: URL,
        excludes: [String],
        taskID: UUID
    ) async throws {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("PrismKit-save-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let workingArchive = stagingDir.appendingPathComponent(sourceURL.lastPathComponent)
        try fm.copyItem(at: sourceURL, to: workingArchive)

        var additionsRoot: URL?
        var additionInputs: [String] = []
        if !tab.draft.additions.isEmpty {
            let addDir = stagingDir.appendingPathComponent("additions", isDirectory: true)
            try fm.createDirectory(at: addDir, withIntermediateDirectories: true)
            additionsRoot = addDir
            for addition in tab.draft.additions {
                guard let safeRel = ArchiveEngineBridge.sanitizeArchiveRelativePath(addition.targetPath) else { continue }
                let dest = addDir.appendingPathComponent(safeRel)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: addition.sourceURL, to: dest)
                let top = String(safeRel.split(separator: "/").first ?? Substring(safeRel))
                if !additionInputs.contains(top) {
                    additionInputs.append(top)
                }
            }
        }

        let renamePairs = Self.topLevelRenamePairs(from: tab.draft.renames)
        try await bridge.updateArchiveInPlace(
            enginePath: enginePath,
            archiveURL: workingArchive,
            workingAdditionsDir: additionsRoot,
            additionRelativeInputs: additionInputs,
            entriesToDelete: Array(tab.draft.deletions),
            renames: renamePairs,
            password: tab.password.isEmpty ? nil : tab.password,
            excludePatterns: excludes,
            taskID: taskID,
            onProgress: { [weak self] pct, file in
                DispatchQueue.main.async { self?.updateTask(id: taskID, progress: pct, currentFile: file) }
            }
        )

        try atomicReplaceFile(at: sourceURL, with: workingArchive)
    }

    private func commitFullRebuild(
        tab: ArchiveTabSession,
        enginePath: String,
        destinationURL: URL,
        targetFormat: ArchiveFormat,
        excludes: [String],
        taskID: UUID
    ) async throws -> URL {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("PrismKit-rebuild-\(UUID().uuidString)", isDirectory: true)
        let contentDir = stagingDir.appendingPathComponent("content", isDirectory: true)
        let outDir = stagingDir.appendingPathComponent("out", isDirectory: true)
        try fm.createDirectory(at: contentDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        if let sourceURL = tab.archiveURL {
            // 保留原始空目录
            for entry in tab.baseEntries where entry.isDirectory && !tab.draft.deletions.contains(entry.path) {
                guard let safeDir = ArchiveEngineBridge.sanitizeArchiveRelativePath(entry.path) else { continue }
                try fm.createDirectory(at: contentDir.appendingPathComponent(safeDir, isDirectory: true), withIntermediateDirectories: true)
            }

            let keepBasePaths = tab.baseEntries
                .filter { !tab.draft.deletions.contains($0.path) && !$0.isDirectory }
                .map(\.path)
            if !keepBasePaths.isEmpty {
                try await bridge.extract(
                    enginePath: enginePath,
                    archiveURL: sourceURL,
                    format: tab.originalFormat,
                    entries: keepBasePaths,
                    destinationDir: contentDir,
                    password: tab.password.isEmpty ? nil : tab.password,
                    alreadyValidated: true,
                    taskID: taskID,
                    onProgress: { [weak self] pct, file in
                        DispatchQueue.main.async { self?.updateTask(id: taskID, progress: pct * 0.45, currentFile: file) }
                    }
                )
            }

            try Self.applyRenamesToStagingDirectory(renames: tab.draft.renames, in: contentDir, fileManager: fm)
        }

        for folder in tab.draft.virtualFolders {
            guard let safeFolder = ArchiveEngineBridge.sanitizeArchiveRelativePath(folder) else { continue }
            try fm.createDirectory(at: contentDir.appendingPathComponent(safeFolder, isDirectory: true), withIntermediateDirectories: true)
        }

        for addition in tab.draft.additions {
            guard let safeRel = ArchiveEngineBridge.sanitizeArchiveRelativePath(addition.targetPath) else { continue }
            let target = contentDir.appendingPathComponent(safeRel)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
            }
            try fm.copyItem(at: addition.sourceURL, to: target)
        }

        let topItems = try fm.contentsOfDirectory(atPath: contentDir.path)
        guard !topItems.isEmpty else {
            throw ArchiveEngineError.unsupportedOperation(L("归档内没有可打包的文件。"))
        }

        let tempOutURL = outDir.appendingPathComponent(destinationURL.lastPathComponent)
        let splitSpec = tab.splitSize.trimmingCharacters(in: .whitespacesAndNewlines)
        try await bridge.createArchive(
            enginePath: enginePath,
            archiveURL: tempOutURL,
            format: targetFormat,
            workingDirectory: contentDir,
            relativeInputs: topItems,
            compression: tab.compressionLevel,
            password: tab.password.isEmpty ? nil : tab.password,
            encryptHeaders: tab.encryptHeaders,
            splitSize: splitSpec.isEmpty ? nil : splitSpec,
            excludePatterns: excludes,
            taskID: taskID,
            onProgress: { [weak self] pct, file in
                DispatchQueue.main.async { self?.updateTask(id: taskID, progress: 0.45 + pct * 0.55, currentFile: file) }
            }
        )

        let producedFiles = try fm.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !producedFiles.isEmpty else {
            throw ArchiveEngineError.processFailed(exitCode: 1, detail: L("未生成输出压缩包文件"))
        }

        let destDir = destinationURL.deletingLastPathComponent()
        if producedFiles.count == 1, let single = producedFiles.first {
            let finalSingleURL = single.lastPathComponent == destinationURL.lastPathComponent
                ? destinationURL
                : destDir.appendingPathComponent(single.lastPathComponent)
            try atomicReplaceFile(at: finalSingleURL, with: single)
            return finalSingleURL
        }

        for part in producedFiles {
            let target = destDir.appendingPathComponent(part.lastPathComponent)
            try atomicReplaceFile(at: target, with: part)
        }
        return destDir.appendingPathComponent(producedFiles[0].lastPathComponent)
    }

    private func atomicReplaceFile(at targetURL: URL, with replacementURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: targetURL.path) {
            let backupURL = targetURL.deletingLastPathComponent()
                .appendingPathComponent(".\(targetURL.lastPathComponent).prismkit-bak-\(UUID().uuidString)")
            try fm.moveItem(at: targetURL, to: backupURL)
            do {
                try fm.moveItem(at: replacementURL, to: targetURL)
                try? fm.removeItem(at: backupURL)
            } catch {
                try? fm.removeItem(at: targetURL)
                try? fm.moveItem(at: backupURL, to: targetURL)
                throw error
            }
        } else {
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: replacementURL, to: targetURL)
        }
    }

    // MARK: - Extract, Test, Quick Look & Silent Finder Actions

    func extractEntries(
        tabID: UUID,
        entryPaths: [String]?,
        to explicitDir: URL?,
        preset: ArchiveExtractPreset?
    ) async {
        guard let tab = tabs.first(where: { $0.id == tabID }), let archiveURL = tab.archiveURL else { return }
        let cfg = configStore.config.archive
        let effectivePreset = preset ?? cfg.extractPresets.first
        let destinationBase: URL
        if let explicitDir {
            destinationBase = explicitDir
        } else {
            destinationBase = resolveExtractBaseDirectory(
                for: archiveURL,
                mode: effectivePreset?.destinationMode ?? cfg.defaultExtractDestinationMode,
                customPath: effectivePreset?.customDirectoryPath ?? cfg.customExtractDirectory
            )
        }

        let targetDir: URL
        if tab.isDiskImage {
            targetDir = destinationBase
        } else if entryPaths == nil {
            targetDir = Self.resolveExtractDestination(
                entries: tab.baseEntries,
                archiveURL: archiveURL,
                baseDirectory: destinationBase,
                smartRoot: effectivePreset?.smartRootFolder ?? true
            )
        } else {
            targetDir = destinationBase
        }

        if tab.isDiskImage, let mountPoint = tab.dmgMountHandle?.primaryMountPoint {
            let taskID = beginTask(kind: .extract, title: archiveURL.lastPathComponent, subtitle: targetDir.path)
            do {
                try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                let itemsToCopy: [String]
                if let entryPaths, !entryPaths.isEmpty {
                    itemsToCopy = entryPaths
                } else {
                    itemsToCopy = tab.baseEntries
                        .filter { !$0.path.contains("/") && !$0.isSymlinkToApplications }
                        .map(\.path)
                }
                for (idx, rel) in itemsToCopy.enumerated() {
                    guard let safe = ArchiveEngineBridge.sanitizeArchiveRelativePath(rel) else { continue }
                    let src = mountPoint.appendingPathComponent(safe)
                    guard FileManager.default.fileExists(atPath: src.path) else { continue }
                    let dst = Self.uniqueDestinationURL(
                        for: targetDir.appendingPathComponent((safe as NSString).lastPathComponent)
                    )
                    updateTask(id: taskID, progress: Double(idx) / Double(max(itemsToCopy.count, 1)), currentFile: (safe as NSString).lastPathComponent)
                    try await ArchiveAppBundleInspector.copyWithDitto(from: src, to: dst)
                }
                finishTask(id: taskID, status: .succeeded, outputURL: targetDir)
                let shouldReveal = effectivePreset?.revealDestinationInFinder ?? cfg.autoOpenDestinationAfterExtract
                if shouldReveal {
                    NSWorkspace.shared.activateFileViewerSelecting([targetDir])
                }
            } catch {
                finishTask(id: taskID, status: .failed(error.localizedDescription), outputURL: nil)
                saveErrorMessage = error.localizedDescription
            }
            return
        }

        let taskID = beginTask(kind: .extract, title: archiveURL.lastPathComponent, subtitle: targetDir.path)
        do {
            let enginePath = try await requireEnginePath()
            try await bridge.extract(
                enginePath: enginePath,
                archiveURL: archiveURL,
                format: tab.originalFormat,
                entries: entryPaths,
                destinationDir: targetDir,
                password: tab.password.isEmpty ? nil : tab.password,
                taskID: taskID,
                onProgress: { [weak self] pct, file in
                    DispatchQueue.main.async { self?.updateTask(id: taskID, progress: pct, currentFile: file) }
                }
            )
            finishTask(id: taskID, status: .succeeded, outputURL: targetDir)

            let shouldTrash = effectivePreset?.moveArchiveToTrashAfterExtract ?? cfg.moveArchiveToTrashAfterExtract
            if entryPaths == nil && shouldTrash {
                try? FileManager.default.trashItem(at: archiveURL, resultingItemURL: nil)
            }
            let shouldReveal = effectivePreset?.revealDestinationInFinder ?? cfg.autoOpenDestinationAfterExtract
            if shouldReveal {
                NSWorkspace.shared.activateFileViewerSelecting([targetDir])
            }
        } catch let err as ArchiveEngineError {
            finishTask(id: taskID, status: .failed(err.localizedDescription), outputURL: nil)
            if err == .passwordRequired || err == .wrongPassword {
                tab.needsPassword = true
                tab.passwordErrorMessage = err == .wrongPassword ? L("密码不正确，请重试。") : nil
                if err == .wrongPassword { tab.password = "" }
            }
        } catch {
            finishTask(id: taskID, status: .failed(error.localizedDescription), outputURL: nil)
        }
    }

    func testTabArchive(id: UUID) async {
        guard let tab = tabs.first(where: { $0.id == id }), let archiveURL = tab.archiveURL else { return }
        let taskID = beginTask(kind: .test, title: archiveURL.lastPathComponent, subtitle: L("完整性校验"))
        do {
            let enginePath = try await requireEnginePath()
            try await bridge.testArchive(
                enginePath: enginePath,
                archiveURL: archiveURL,
                password: tab.password.isEmpty ? nil : tab.password,
                taskID: taskID,
                onProgress: { [weak self] pct, file in
                    DispatchQueue.main.async { self?.updateTask(id: taskID, progress: pct, currentFile: file) }
                }
            )
            tab.lastTestSummary = L("完整性校验通过，未发现损坏。")
            finishTask(id: taskID, status: .succeeded, outputURL: nil)
        } catch {
            tab.lastTestSummary = error.localizedDescription
            finishTask(id: taskID, status: .failed(error.localizedDescription), outputURL: nil)
        }
    }

    func prepareQuickLookURLs(tabID: UUID, entryPaths: [String]) async throws -> [URL] {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return [] }
        let cacheRoot = previewCacheDirectory(for: tabID)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)

        var resolved: [URL] = []
        var archivePathsToExtract: [(origin: String, cacheDir: URL)] = []

        if tab.isDiskImage, let mountPoint = tab.dmgMountHandle?.primaryMountPoint {
            for path in entryPaths {
                guard let safe = ArchiveEngineBridge.sanitizeArchiveRelativePath(path) else { continue }
                let fileURL = mountPoint.appendingPathComponent(safe)
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    resolved.append(fileURL)
                }
            }
            return resolved
        }

        for path in entryPaths {
            guard let safe = ArchiveEngineBridge.sanitizeArchiveRelativePath(path) else { continue }
            if let staged = tab.draft.additions.first(where: { $0.targetPath == safe }) {
                resolved.append(staged.sourceURL)
                continue
            }
            let entry = tab.effectiveEntries.first { $0.path == safe }
            let versionKey = "\(entry?.crc ?? "0")-\(entry?.uncompressedSize ?? 0)"
            let versionedRoot = cacheRoot.appendingPathComponent(versionKey, isDirectory: true)
            let originPath = tab.draft.renames.first(where: { $0.value == safe })?.key ?? safe
            guard let safeOrigin = ArchiveEngineBridge.sanitizeArchiveRelativePath(originPath) else { continue }
            let cachedFile = versionedRoot.appendingPathComponent(safeOrigin)
            if FileManager.default.fileExists(atPath: cachedFile.path) {
                resolved.append(cachedFile)
            } else {
                archivePathsToExtract.append((origin: safeOrigin, cacheDir: versionedRoot))
            }
        }

        if !archivePathsToExtract.isEmpty, let archiveURL = tab.archiveURL {
            let enginePath = try await requireEnginePath()
            let groupedByDir = Dictionary(grouping: archivePathsToExtract, by: \.cacheDir)
            do {
                for (destDir, items) in groupedByDir {
                    try await bridge.extract(
                        enginePath: enginePath,
                        archiveURL: archiveURL,
                        format: tab.originalFormat,
                        entries: items.map(\.origin),
                        destinationDir: destDir,
                        password: tab.password.isEmpty ? nil : tab.password,
                        onProgress: { _, _ in }
                    )
                    for item in items {
                        let extracted = destDir.appendingPathComponent(item.origin)
                        if FileManager.default.fileExists(atPath: extracted.path) {
                            resolved.append(extracted)
                        }
                    }
                }
            } catch let err as ArchiveEngineError {
                if err == .passwordRequired || err == .wrongPassword {
                    tab.needsPassword = true
                    tab.passwordErrorMessage = err == .wrongPassword ? L("密码不正确，请重试。") : nil
                    if err == .wrongPassword { tab.password = "" }
                }
                throw err
            }
        }
        return resolved
    }

    func previewCacheDirectory(for tabID: UUID) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
        return caches
            .appendingPathComponent("PrismKit/ArchivePreview", isDirectory: true)
            .appendingPathComponent(tabID.uuidString, isDirectory: true)
    }

    func cleanupPreviewCache(for tabID: UUID) {
        try? FileManager.default.removeItem(at: previewCacheDirectory(for: tabID))
    }

    func cleanupAllPreviewCaches() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
        let root = caches.appendingPathComponent("PrismKit/ArchivePreview", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
    }

    func cancelAllTasks() {
        bridge.cancelAll()
        for idx in tasks.indices where tasks[idx].status == .running {
            tasks[idx].status = .cancelled
            tasks[idx].finishedAt = Date()
        }
    }

    func cancelTask(id: UUID) {
        bridge.cancelTask(id)
        if let idx = tasks.firstIndex(where: { $0.id == id }), tasks[idx].status == .running {
            tasks[idx].status = .cancelled
            tasks[idx].finishedAt = Date()
        }
    }

    func runSilentCompress(items: [URL], preset: ArchiveCompressPreset?) async -> Result<URL, Error> {
        let cfg = configStore.config.archive
        let chosenPreset = preset
            ?? cfg.compressPresets.first { $0.id == cfg.defaultCompressPresetID }
            ?? ArchiveCompressPreset.builtInDefaults.first!

        // 若预设要求加密，绝不静默降级为明文打包。
        if chosenPreset.encryptHeaders {
            return .failure(ArchiveEngineError.passwordRequired)
        }

        let targetFormat = items.count > 1 ? chosenPreset.format.multiItemWrappedFormat : chosenPreset.format
        let outputURL = Self.defaultCombinedArchiveURL(for: items, format: targetFormat)

        let taskID = beginTask(kind: .compress, title: outputURL.lastPathComponent, subtitle: L("静默打包"))
        do {
            let enginePath = try await requireEnginePath()
            let fm = FileManager.default
            let excludes = chosenPreset.excludeSystemHiddenFiles ? Self.systemExcludePatterns : []

            let parents = Set(items.map { $0.deletingLastPathComponent().standardizedFileURL })
            let uniqueNames = Set(items.map(\.lastPathComponent))
            let canRunDirectly = parents.count == 1 && uniqueNames.count == items.count

            let workingDir: URL
            var tempStagingDir: URL?
            let relativeNames: [String]
            if canRunDirectly, let sharedParent = parents.first {
                workingDir = sharedParent
                relativeNames = items.map(\.lastPathComponent)
            } else {
                let stagingDir = fm.temporaryDirectory.appendingPathComponent("PrismKit-silent-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                tempStagingDir = stagingDir
                workingDir = stagingDir
                var names: [String] = []
                for item in items {
                    let target = Self.uniqueDestinationURL(for: stagingDir.appendingPathComponent(item.lastPathComponent), fileManager: fm)
                    try fm.copyItem(at: item, to: target)
                    names.append(target.lastPathComponent)
                }
                relativeNames = names
            }
            defer {
                if let tempStagingDir {
                    try? fm.removeItem(at: tempStagingDir)
                }
            }

            let splitSpec = chosenPreset.splitVolumeSpec.trimmingCharacters(in: .whitespacesAndNewlines)
            try await bridge.createArchive(
                enginePath: enginePath,
                archiveURL: outputURL,
                format: targetFormat,
                workingDirectory: workingDir,
                relativeInputs: relativeNames,
                compression: chosenPreset.compressionLevel,
                password: nil,
                encryptHeaders: false,
                splitSize: splitSpec.isEmpty ? nil : splitSpec,
                excludePatterns: excludes,
                taskID: taskID,
                onProgress: { [weak self] pct, file in
                    DispatchQueue.main.async { self?.updateTask(id: taskID, progress: pct, currentFile: file) }
                }
            )
            let actualOutput: URL
            if !splitSpec.isEmpty {
                let firstVolume = outputURL.deletingLastPathComponent().appendingPathComponent("\(outputURL.lastPathComponent).001")
                actualOutput = fm.fileExists(atPath: firstVolume.path) ? firstVolume : outputURL
            } else {
                actualOutput = outputURL
            }
            finishTask(id: taskID, status: .succeeded, outputURL: actualOutput)
            return .success(actualOutput)
        } catch {
            finishTask(id: taskID, status: .failed(error.localizedDescription), outputURL: nil)
            return .failure(error)
        }
    }

    func runSilentExtract(archiveURL: URL, preset: ArchiveExtractPreset?) async -> Result<URL, Error> {
        let cfg = configStore.config.archive
        if ArchiveFormat.isExcludedSoftwareOrContainer(archiveURL) {
            return .failure(ArchiveEngineError.unsupportedOperation(
                String(format: L("“%@”属于软件或容器文件，不支持直接解压。"), archiveURL.lastPathComponent)
            ))
        }
        guard let format = ArchiveFormat.detect(from: archiveURL) else {
            return .failure(ArchiveEngineError.unsupportedOperation(
                L("请拖入 7z、ZIP、RAR 等支持的压缩包文件")
            ))
        }
        if format.isDiskImage {
            return .failure(ArchiveEngineError.unsupportedOperation(
                L("DMG 磁盘镜像不支持直接解压，请打开工作台预览或安装。")
            ))
        }
        let taskID = beginTask(kind: .extract, title: archiveURL.lastPathComponent, subtitle: L("静默解压"))

        do {
            let enginePath = try await requireEnginePath()
            let entries = try await bridge.listEntries(
                enginePath: enginePath,
                archiveURL: archiveURL,
                format: format,
                password: nil,
                strictPathValidation: true
            )
            if cfg.appArchiveBehavior == .promptInstall
                && ArchiveAppBundleInspector.isSoftwareDominantArchive(entries: entries) {
                finishTask(id: taskID, status: .cancelled, outputURL: nil)
                return .failure(ArchiveEngineError.softwareArchiveRequiresWorkbench)
            }
            let baseDir = resolveExtractBaseDirectory(
                for: archiveURL,
                mode: preset?.destinationMode ?? cfg.defaultExtractDestinationMode,
                customPath: preset?.customDirectoryPath ?? cfg.customExtractDirectory
            )
            let targetDir = Self.resolveExtractDestination(
                entries: entries,
                archiveURL: archiveURL,
                baseDirectory: baseDir,
                smartRoot: preset?.smartRootFolder ?? true
            )

            try await bridge.extract(
                enginePath: enginePath,
                archiveURL: archiveURL,
                format: format,
                entries: nil,
                destinationDir: targetDir,
                password: nil,
                alreadyValidated: true,
                taskID: taskID,
                onProgress: { [weak self] pct, file in
                    DispatchQueue.main.async { self?.updateTask(id: taskID, progress: pct, currentFile: file) }
                }
            )
            if (preset?.moveArchiveToTrashAfterExtract ?? cfg.moveArchiveToTrashAfterExtract) {
                try? FileManager.default.trashItem(at: archiveURL, resultingItemURL: nil)
            }
            if (preset?.revealDestinationInFinder ?? cfg.autoOpenDestinationAfterExtract) {
                NSWorkspace.shared.activateFileViewerSelecting([targetDir])
            }
            finishTask(id: taskID, status: .succeeded, outputURL: targetDir)
            return .success(targetDir)
        } catch {
            finishTask(id: taskID, status: .failed(error.localizedDescription), outputURL: nil)
            return .failure(error)
        }
    }

    func resolveExtractBaseDirectory(
        for archiveURL: URL,
        mode: ArchiveExtractDestinationMode,
        customPath: String
    ) -> URL {
        let fm = FileManager.default
        switch mode {
        case .sameFolderSmart, .askEachTime:
            return archiveURL.deletingLastPathComponent()
        case .desktop:
            return fm.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        case .downloads:
            return fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        case .custom:
            let trimmed = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true)
            }
            return archiveURL.deletingLastPathComponent()
        }
    }

    // MARK: - DMG, Software Detection, Install & File Promise

    func acceptSLAAndReload(tabID: UUID) async {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        tab.slaAccepted = true
        tab.pendingSLAText = nil
        await reloadTab(id: tabID)
    }

    func ejectDMG(tabID: UUID, closeTab shouldClose: Bool = false) async {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        await dmgService.detach(tabID: tabID)
        tab.dmgMountHandle = nil
        if shouldClose {
            _ = closeTab(id: tabID, force: true)
        } else {
            statusToast = ArchiveToastMessage(
                message: String(format: L("已安全卸载镜像“%@”"), tab.title),
                symbol: "eject.fill",
                tone: .success
            )
        }
    }

    func openDMGInFinder(tabID: UUID) async {
        guard let tab = tabs.first(where: { $0.id == tabID }), let dmgURL = tab.archiveURL else { return }
        await dmgService.openInFinder(dmgURL: dmgURL, detachingTabID: tabID)
        tab.dmgMountHandle = nil
    }

    func trashSourceDMG(tabID: UUID) async {
        guard let tab = tabs.first(where: { $0.id == tabID }), let dmgURL = tab.archiveURL else { return }
        let name = dmgURL.lastPathComponent
        await dmgService.detach(tabID: tabID)
        tab.dmgMountHandle = nil
        do {
            try FileManager.default.trashItem(at: dmgURL, resultingItemURL: nil)
            _ = closeTab(id: tabID, force: true)
            statusToast = ArchiveToastMessage(
                message: String(format: L("已卸载并将“%@”移入废纸篓"), name),
                symbol: "trash.fill",
                tone: .success
            )
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }

    func detachAllDMGsSync() {
        dmgService.detachAllSync()
    }

    func detachAllDMGsForWindowClose() {
        let dmgTabIDs = tabs.filter { $0.isDiskImage || $0.dmgMountHandle != nil }.map(\.id)
        guard !dmgTabIDs.isEmpty else { return }
        for tabID in dmgTabIDs {
            if let tab = tabs.first(where: { $0.id == tabID }) {
                tab.dmgMountHandle = nil
            }
            Task { await self.dmgService.detach(tabID: tabID) }
        }
    }

    func expandAppBundleContents(appPath: String, tabID: UUID) async {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        tab.expandedAppBundlePaths.insert(appPath)
        tab.currentFolderPath = appPath
        tab.searchQuery = ""
        tab.selectedEntryPaths.removeAll()

        if tab.isDiskImage, let mountPoint = tab.dmgMountHandle?.primaryMountPoint {
            if let entries = try? dmgService.listMountedEntries(
                at: mountPoint,
                expandedAppBundles: tab.expandedAppBundlePaths
            ) {
                tab.baseEntries = entries
            }
        }
    }

    private func refreshDMGSoftwareSummary(tab: ArchiveTabSession, mountPoint: URL, entries: [ArchiveEntry]) {
        let detected = ArchiveAppBundleInspector.detectTopLevelSoftwareItems(in: entries)
        tab.hasApplicationsSymlink = detected.hasApplicationsSymlink

        var apps: [ArchiveAppBundleInfo] = []
        for rel in detected.appPaths {
            let appURL = mountPoint.appendingPathComponent(rel)
            let sizeOverride = entries.first(where: { $0.path == rel })?.uncompressedSize
            let info = ArchiveAppBundleInspector.inspectLocalAppBundle(
                at: appURL,
                relativePath: rel,
                isFromDiskImage: true,
                sizeBytesOverride: sizeOverride
            )
            apps.append(info)
        }
        tab.detectedApps = apps
        if tab.selectedHeroAppPath == nil || !apps.contains(where: { $0.relativePath == tab.selectedHeroAppPath }) {
            tab.selectedHeroAppPath = apps.first?.relativePath
        }

        tab.detectedPackages = detected.pkgPaths.map { rel in
            let pkgURL = mountPoint.appendingPathComponent(rel)
            let size = entries.first(where: { $0.path == rel })?.uncompressedSize ?? 0
            return ArchivePkgItemInfo(
                relativePath: rel,
                fileName: (rel as NSString).lastPathComponent,
                sizeBytes: size,
                localPackageURL: pkgURL
            )
        }

        for app in apps {
            guard let localURL = app.localBundleURL else { continue }
            let targetPath = app.relativePath
            let tabID = tab.id
            Task {
                let sig = await ArchiveAppBundleInspector.verifyCodeSignature(at: localURL)
                await MainActor.run {
                    guard let liveTab = self.tabs.first(where: { $0.id == tabID }),
                          let idx = liveTab.detectedApps.firstIndex(where: { $0.relativePath == targetPath })
                    else { return }
                    liveTab.detectedApps[idx].signatureStatus = sig
                    if liveTab.appDetailSheet?.relativePath == targetPath {
                        liveTab.appDetailSheet?.signatureStatus = sig
                    }
                }
            }
        }
    }

    private func refreshArchiveSoftwareSummary(tab: ArchiveTabSession, enginePath: String) async {
        guard let archiveURL = tab.archiveURL else { return }
        let entries = tab.baseEntries
        let detected = ArchiveAppBundleInspector.detectTopLevelSoftwareItems(in: entries)
        tab.hasApplicationsSymlink = detected.hasApplicationsSymlink

        tab.detectedPackages = detected.pkgPaths.map { rel in
            let size = entries
                .filter { $0.path == rel || $0.path.hasPrefix(rel + "/") }
                .reduce(Int64(0)) { $0 + $1.uncompressedSize }
            return ArchivePkgItemInfo(
                relativePath: rel,
                fileName: (rel as NSString).lastPathComponent,
                sizeBytes: size,
                localPackageURL: nil
            )
        }

        guard !detected.appPaths.isEmpty else {
            tab.detectedApps = []
            tab.selectedHeroAppPath = nil
            return
        }

        var infos: [ArchiveAppBundleInfo] = []
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKit-plist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        for rel in detected.appPaths {
            let bundleSize = entries
                .filter { $0.path == rel || $0.path.hasPrefix(rel + "/") }
                .reduce(Int64(0)) { $0 + $1.uncompressedSize }
            let plistRel = "\(rel)/Contents/Info.plist"
            var info: ArchiveAppBundleInfo
            if entries.contains(where: { $0.path == plistRel }) {
                try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                do {
                    try await bridge.extract(
                        enginePath: enginePath,
                        archiveURL: archiveURL,
                        format: tab.originalFormat,
                        entries: [plistRel],
                        destinationDir: tempDir,
                        password: tab.password.isEmpty ? nil : tab.password,
                        alreadyValidated: true,
                        onProgress: { _, _ in }
                    )
                    let plistURL = tempDir.appendingPathComponent(plistRel)
                    let data = try Data(contentsOf: plistURL)
                    info = ArchiveAppBundleInspector.inspectInfoPlistData(data, relativePath: rel, bundleSizeBytes: bundleSize)
                } catch {
                    info = ArchiveAppBundleInspector.inspectInfoPlistData(Data(), relativePath: rel, bundleSizeBytes: bundleSize)
                }
            } else {
                info = ArchiveAppBundleInspector.inspectInfoPlistData(Data(), relativePath: rel, bundleSizeBytes: bundleSize)
            }
            info.signatureStatus = .unsignedOrInvalid(detail: L("解压或安装后可校验完整签名"))
            infos.append(info)
        }
        tab.detectedApps = infos
        if tab.selectedHeroAppPath == nil || !infos.contains(where: { $0.relativePath == tab.selectedHeroAppPath }) {
            tab.selectedHeroAppPath = infos.first?.relativePath
        }
    }

    func initiateAppInstall(
        tabID: UUID,
        appRelativePath: String,
        destinationDir: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    ) async {
        guard let tab = tabs.first(where: { $0.id == tabID }),
              let appInfo = tab.detectedApps.first(where: { $0.relativePath == appRelativePath })
        else { return }

        let fm = FileManager.default
        let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        let isUserApps = destinationDir.standardizedFileURL == userApps.standardizedFileURL
        if isUserApps {
            try? fm.createDirectory(at: userApps, withIntermediateDirectories: true)
        }

        guard fm.isWritableFile(atPath: destinationDir.path) else {
            tab.installConflictPrompt = ArchiveAppInstallConflictPrompt(
                appInfo: appInfo,
                destinationDir: destinationDir,
                isRunning: false,
                isDestinationNotWritable: true,
                existingURL: appInfo.installComparison.existingURL,
                comparison: appInfo.installComparison
            )
            return
        }

        let targetAppURL = destinationDir.appendingPathComponent(appInfo.bundleFileName, isDirectory: true)
        let exists = fm.fileExists(atPath: targetAppURL.path)
        let isRunning = !ArchiveAppBundleInspector.runningInstances(bundleIdentifier: appInfo.bundleIdentifier).isEmpty

        if isRunning || exists {
            let comparison = ArchiveAppBundleInspector.compareWithInstalled(
                bundleFileName: appInfo.bundleFileName,
                bundleIdentifier: appInfo.bundleIdentifier,
                incomingShortVersion: appInfo.shortVersion,
                incomingBuildVersion: appInfo.buildVersion,
                applicationsDirs: [destinationDir]
            )
            tab.installConflictPrompt = ArchiveAppInstallConflictPrompt(
                appInfo: appInfo,
                destinationDir: destinationDir,
                isRunning: isRunning,
                isDestinationNotWritable: false,
                existingURL: exists ? targetAppURL : comparison.existingURL,
                comparison: comparison
            )
            return
        }

        await performAppInstall(
            tabID: tabID,
            appInfo: appInfo,
            destinationDir: destinationDir,
            resolution: .overwriteUpgrade,
            quitIfRunning: false
        )
    }

    func performAppInstall(
        tabID: UUID,
        appInfo: ArchiveAppBundleInfo,
        destinationDir: URL,
        resolution: ArchiveAppConflictResolution,
        quitIfRunning: Bool
    ) async {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        tab.installConflictPrompt = nil
        if resolution == .cancel { return }

        if quitIfRunning, let bundleID = appInfo.bundleIdentifier {
            let closed = await ArchiveAppBundleInspector.requestGracefulQuit(bundleIdentifier: bundleID)
            if !closed {
                saveErrorMessage = String(format: L("未能退出正在运行的“%@”，请手动退出后重试。"), appInfo.displayName)
                return
            }
        }

        tab.isInstallingApp = true
        let taskID = beginTask(kind: .installApp, title: appInfo.displayName, subtitle: destinationDir.path)
        defer { tab.isInstallingApp = false }

        do {
            let installedURL: URL
            if let localAppURL = appInfo.localBundleURL, tab.isDiskImage {
                updateTask(id: taskID, progress: 0.3, currentFile: appInfo.bundleFileName)
                installedURL = try await ArchiveAppBundleInspector.installLocalAppBundle(
                    sourceAppURL: localAppURL,
                    destinationDir: destinationDir,
                    resolution: resolution,
                    skipRunningCheck: quitIfRunning,
                    applicationsDirsForCompare: [destinationDir]
                )
            } else if let archiveURL = tab.archiveURL {
                let enginePath = (tab.originalFormat == .zip && tab.password.isEmpty) ? nil : (try? await requireEnginePath())
                let fm = FileManager.default
                let stagingDir = fm.temporaryDirectory
                    .appendingPathComponent("PrismKit-install-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: stagingDir) }

                let extractedApp = try await ArchiveAppBundleInspector.extractAppFromArchive(
                    archiveURL: archiveURL,
                    format: tab.originalFormat,
                    appRelativePath: appInfo.relativePath,
                    password: tab.password.isEmpty ? nil : tab.password,
                    enginePath: enginePath,
                    destinationDir: stagingDir,
                    onProgress: { [weak self] pct, file in
                        DispatchQueue.main.async { self?.updateTask(id: taskID, progress: pct * 0.7, currentFile: file) }
                    }
                )
                installedURL = try await ArchiveAppBundleInspector.installLocalAppBundle(
                    sourceAppURL: extractedApp,
                    destinationDir: destinationDir,
                    resolution: resolution,
                    skipRunningCheck: quitIfRunning,
                    applicationsDirsForCompare: [destinationDir]
                )
            } else {
                throw ArchiveAppInstallError.sourceMissing
            }

            finishTask(id: taskID, status: .succeeded, outputURL: installedURL)
            tab.lastInstalledAppURL = installedURL
            tab.lastInstalledAppName = appInfo.displayName
            if let idx = tab.detectedApps.firstIndex(where: { $0.relativePath == appInfo.relativePath }) {
                tab.detectedApps[idx].installComparison = ArchiveAppBundleInspector.compareWithInstalled(
                    bundleFileName: appInfo.bundleFileName,
                    bundleIdentifier: appInfo.bundleIdentifier,
                    incomingShortVersion: appInfo.shortVersion,
                    incomingBuildVersion: appInfo.buildVersion
                )
            }
            statusToast = ArchiveToastMessage(
                message: String(format: L("已将“%@”安装到 %@"), appInfo.displayName, destinationDir.lastPathComponent),
                symbol: "checkmark.circle.fill",
                tone: .success,
                actionTitle: L("打开应用"),
                actionURL: installedURL,
                secondaryActionTitle: tab.isDiskImage ? L("卸载并移入废纸篓") : nil,
                secondaryTabIDForTrash: tab.isDiskImage ? tab.id : nil
            )
        } catch let err as ArchiveAppInstallError {
            finishTask(id: taskID, status: .failed(err.localizedDescription), outputURL: nil)
            saveErrorMessage = err.localizedDescription
        } catch {
            finishTask(id: taskID, status: .failed(error.localizedDescription), outputURL: nil)
            saveErrorMessage = error.localizedDescription
        }
    }

    func trialRunApp(tabID: UUID, appRelativePath: String) async {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        if tab.isDiskImage, let mountPoint = tab.dmgMountHandle?.primaryMountPoint {
            let appURL = mountPoint.appendingPathComponent(appRelativePath)
            do {
                try await ArchiveAppBundleInspector.launchAppForTrial(at: appURL)
            } catch {
                saveErrorMessage = error.localizedDescription
            }
            return
        }
        guard let archiveURL = tab.archiveURL else { return }
        let taskID = beginTask(kind: .extract, title: (appRelativePath as NSString).lastPathComponent, subtitle: L("提取到预览缓存并试运行"))
        do {
            let enginePath = (tab.originalFormat == .zip && tab.password.isEmpty) ? nil : (try await requireEnginePath())
            let cacheRoot = previewCacheDirectory(for: tabID).appendingPathComponent("trial", isDirectory: true)
            try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
            let extracted = try await ArchiveAppBundleInspector.extractAppFromArchive(
                archiveURL: archiveURL,
                format: tab.originalFormat,
                appRelativePath: appRelativePath,
                password: tab.password.isEmpty ? nil : tab.password,
                enginePath: enginePath,
                destinationDir: cacheRoot,
                onProgress: { [weak self] pct, file in
                    DispatchQueue.main.async { self?.updateTask(id: taskID, progress: pct, currentFile: file) }
                }
            )
            finishTask(id: taskID, status: .succeeded, outputURL: extracted)
            try await ArchiveAppBundleInspector.launchAppForTrial(at: extracted)
        } catch {
            finishTask(id: taskID, status: .failed(error.localizedDescription), outputURL: nil)
            saveErrorMessage = error.localizedDescription
        }
    }

    func runPkgInstaller(tabID: UUID, pkgRelativePath: String) async {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        if tab.isDiskImage, let mountPoint = tab.dmgMountHandle?.primaryMountPoint {
            let pkgURL = mountPoint.appendingPathComponent(pkgRelativePath)
            ArchiveAppBundleInspector.runInstaller(at: pkgURL)
            return
        }
        guard tab.archiveURL != nil else { return }
        do {
            let urls = try await prepareQuickLookURLs(tabID: tabID, entryPaths: [pkgRelativePath])
            if let pkgURL = urls.first {
                ArchiveAppBundleInspector.runInstaller(at: pkgURL)
            }
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }

    func inspectPkgPayload(tabID: UUID, pkgRelativePath: String) async {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        let pkgName = (pkgRelativePath as NSString).lastPathComponent
        let targetURL: URL?
        if tab.isDiskImage, let mountPoint = tab.dmgMountHandle?.primaryMountPoint {
            targetURL = mountPoint.appendingPathComponent(pkgRelativePath)
        } else {
            targetURL = try? await prepareQuickLookURLs(tabID: tabID, entryPaths: [pkgRelativePath]).first
        }
        guard let pkgURL = targetURL else {
            tab.pkgPayloadSheet = ArchivePkgPayloadSheetState(packageName: pkgName, payloadFiles: [], errorMessage: L("无法读取安装包内容。"))
            return
        }
        do {
            let files = try await ArchiveAppBundleInspector.listPackagePayloadFiles(at: pkgURL)
            tab.pkgPayloadSheet = ArchivePkgPayloadSheetState(packageName: pkgName, payloadFiles: files, errorMessage: nil)
        } catch {
            tab.pkgPayloadSheet = ArchivePkgPayloadSheetState(packageName: pkgName, payloadFiles: [], errorMessage: error.localizedDescription)
        }
    }

    func fulfillFilePromise(payload: ArchiveFilePromiseItemPayload, destinationURL: URL) async throws {
        let fm = FileManager.default
        guard let tab = tabs.first(where: { $0.id == payload.tabID }) else {
            throw ArchiveEngineError.invalidArchivePath
        }
        let safePath = ArchiveEngineBridge.sanitizeArchiveRelativePath(payload.entryPath) ?? payload.entryPath

        if let staged = tab.draft.additions.first(where: { $0.targetPath == safePath }) {
            try await ArchiveAppBundleInspector.copyWithDitto(from: staged.sourceURL, to: destinationURL)
            return
        }

        if payload.isDiskImage, let mountPoint = tab.dmgMountHandle?.primaryMountPoint {
            let src = mountPoint.appendingPathComponent(safePath)
            guard fm.fileExists(atPath: src.path) else {
                throw ArchiveEngineError.invalidArchivePath
            }
            try await ArchiveAppBundleInspector.copyWithDitto(from: src, to: destinationURL)
            return
        }

        guard let archiveURL = tab.archiveURL else {
            throw ArchiveEngineError.invalidArchivePath
        }
        let taskID = beginTask(kind: .extract, title: payload.fileName, subtitle: destinationURL.deletingLastPathComponent().path)
        do {
            let originPath = tab.draft.renames.first(where: { $0.value == safePath })?.key ?? safePath
            let safeOrigin = ArchiveEngineBridge.sanitizeArchiveRelativePath(originPath) ?? originPath
            let stagingDir = fm.temporaryDirectory
                .appendingPathComponent("PrismKit-promise-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stagingDir) }

            if payload.nodeKind == .macAppBundle && tab.originalFormat == .zip && tab.password.isEmpty {
                try await ArchiveAppBundleInspector.extractZipWithDitto(zipURL: archiveURL, destinationDir: stagingDir)
            } else {
                let enginePath = try await requireEnginePath()
                let extractList = payload.isDirectory ? [safeOrigin, "\(safeOrigin)/*"] : [safeOrigin]
                try await bridge.extract(
                    enginePath: enginePath,
                    archiveURL: archiveURL,
                    format: tab.originalFormat,
                    entries: extractList,
                    destinationDir: stagingDir,
                    password: tab.password.isEmpty ? nil : tab.password,
                    alreadyValidated: true,
                    taskID: taskID,
                    onProgress: { [weak self] pct, file in
                        DispatchQueue.main.async { self?.updateTask(id: taskID, progress: pct * 0.85, currentFile: file) }
                    }
                )
            }

            let extracted = stagingDir.appendingPathComponent(safeOrigin)
            guard fm.fileExists(atPath: extracted.path) else {
                throw ArchiveEngineError.invalidArchivePath
            }
            try await ArchiveAppBundleInspector.copyWithDitto(from: extracted, to: destinationURL)
            finishTask(id: taskID, status: .succeeded, outputURL: destinationURL)
        } catch {
            finishTask(id: taskID, status: .failed(error.localizedDescription), outputURL: nil)
            throw error
        }
    }

    // MARK: - Task Queue Helpers

    private func beginTask(kind: ArchiveTaskKind, title: String, subtitle: String) -> UUID {
        let id = UUID()
        let item = ArchiveTaskItem(
            id: id,
            kind: kind,
            title: title,
            subtitle: subtitle,
            progress: 0,
            currentFile: nil,
            status: .running,
            outputURL: nil,
            startedAt: Date(),
            finishedAt: nil
        )
        tasks.insert(item, at: 0)
        if tasks.count > 30 {
            tasks = Array(tasks.prefix(30))
        }
        return id
    }

    private func updateTask(id: UUID, progress: Double, currentFile: String?) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].progress = min(max(progress, 0), 1)
        if let currentFile {
            tasks[idx].currentFile = currentFile
        }
    }

    private func finishTask(id: UUID, status: ArchiveTaskStatus, outputURL: URL?) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].status = status
        tasks[idx].progress = status == .succeeded ? 1.0 : tasks[idx].progress
        tasks[idx].outputURL = outputURL
        tasks[idx].finishedAt = Date()
    }
}
