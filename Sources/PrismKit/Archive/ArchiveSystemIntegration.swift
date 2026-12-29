// SPDX-License-Identifier: MIT

import AppKit
import FinderSync
import Foundation
import UniformTypeIdentifiers

enum ArchiveActionOperation: String, Equatable, Sendable {
    case compress
    case extract
    case open
}

struct ArchiveActionRequest: Equatable, Sendable {
    let operation: ArchiveActionOperation
    let urls: [URL]
}

enum ArchiveActionURLParser {
    static func parse(_ url: URL) -> ArchiveActionRequest? {
        guard url.scheme?.lowercased() == "prismkit",
              url.host?.lowercased() == "archive-action",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let opRaw = components.queryItems?.first(where: { $0.name == "op" })?.value,
              let op = ArchiveActionOperation(rawValue: opRaw.lowercased())
        else {
            return nil
        }

        let paths = (components.queryItems ?? [])
            .filter { $0.name == "p" }
            .compactMap(\.value)
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: $0).standardizedFileURL }

        guard !paths.isEmpty else { return nil }
        return ArchiveActionRequest(operation: op, urls: paths)
    }
}

struct ArchiveFormatAssociation: Identifiable, Hashable {
    let ext: String
    let contentType: UTType

    var id: String { ext }
}

struct ArchiveSystemIntegrationStatus: Equatable {
    let standardAssociatedExtensions: [String]
    let standardUnassociatedExtensions: [String]
    let diskImageAssociatedExtensions: [String]
    let diskImageUnassociatedExtensions: [String]
    let finderExtensionEnabled: Bool
    let isRunningAppBundle: Bool

    var associatedExtensions: [String] { standardAssociatedExtensions }
    var unassociatedExtensions: [String] { standardUnassociatedExtensions }
    var totalFormats: Int { standardAssociatedExtensions.count + standardUnassociatedExtensions.count }
    var associatedCount: Int { standardAssociatedExtensions.count }
    var isFullyAssociated: Bool { totalFormats > 0 && standardUnassociatedExtensions.isEmpty }

    var diskImageTotalFormats: Int { diskImageAssociatedExtensions.count + diskImageUnassociatedExtensions.count }
    var diskImageAssociatedCount: Int { diskImageAssociatedExtensions.count }
    var isDiskImagesFullyAssociated: Bool { diskImageTotalFormats > 0 && diskImageUnassociatedExtensions.isEmpty }
}

enum ArchiveAssociationGroup: String, Equatable, Sendable {
    case standardArchives
    case diskImages
    case all
}

enum ArchiveFinderMenuAction: String, Equatable, Sendable {
    case compress
    case extractHere
    case previewOrInstallDMG
    case openWorkbench
}

struct ArchiveDefaultApplyResult {
    let succeededCount: Int
    let failedCount: Int
    let firstErrorMessage: String?
}

@MainActor
enum ArchiveSystemIntegration {
    static let finderExtensionIdentifier = "io.github.lingcore.winshun.FinderSync"
    static let finderExtensionStateDidChangeNotification = Notification.Name("PrismKitArchiveFinderExtensionStateDidChange")
    static let standardArchiveExtensions: [String] = ArchiveFormat.standardArchiveExtensions
    static let diskImageExtensions: [String] = ArchiveFormat.diskImageExtensions
    static var archiveExtensions: [String] { standardArchiveExtensions }

    private static let pluginKitQueue = DispatchQueue(
        label: "io.github.lingcore.winshun.archive.pluginkit",
        qos: .userInitiated
    )
    private static var lastRequestedFinderExtensionEnabled: Bool?
    private static var syncGeneration: UInt64 = 0

    private static let fallbackTypeIdentifierByExtension: [String: String] = [
        "zip": "public.zip-archive",
        "7z": "org.7-zip.7-zip-archive",
        "rar": "com.rarlab.rar-archive",
        "tar": "public.tar-archive",
        "gz": "org.gnu.gnu-zip-archive",
        "tgz": "org.gnu.gnu-zip-tar-archive",
        "bz2": "public.bzip2-archive",
        "tbz2": "public.tar-bzip2-archive",
        "xz": "org.tukaani.xz-archive",
        "txz": "org.tukaani.tar-xz-archive",
        "zst": "public.zstd-archive",
        "tzst": "public.tar-zstd-archive",
        "iso": "public.iso-image",
        "dmg": "com.apple.disk-image-udif",
        "cab": "com.microsoft.cab",
        "wim": "com.microsoft.wim"
    ]

    /// 与 `FinderSyncExtension.swift` 保持完全一致的分流规则，便于单测核验。
    nonisolated static func finderMenuActions(for urls: [URL]) -> [ArchiveFinderMenuAction] {
        guard !urls.isEmpty else { return [] }
        let nonExcluded = urls.filter { !ArchiveFormat.isExcludedSoftwareOrContainer($0) }
        guard !nonExcluded.isEmpty else {
            return [.compress]
        }

        let hasDMG = nonExcluded.contains { $0.pathExtension.lowercased() == "dmg" }
        let hasStandardArchive = nonExcluded.contains { url in
            guard let fmt = ArchiveFormat.detect(from: url, isDirectory: false) else { return false }
            return !fmt.isDiskImage
        }

        var actions: [ArchiveFinderMenuAction] = [.compress]
        if hasDMG {
            actions.append(.previewOrInstallDMG)
        }
        if hasStandardArchive {
            actions.append(.extractHere)
        }
        if !hasDMG || hasStandardArchive {
            actions.append(.openWorkbench)
        }
        return actions
    }

    static func supportedAssociations(for group: ArchiveAssociationGroup = .standardArchives) -> [ArchiveFormatAssociation] {
        let extensions: [String]
        switch group {
        case .standardArchives: extensions = standardArchiveExtensions
        case .diskImages: extensions = diskImageExtensions
        case .all: extensions = standardArchiveExtensions + diskImageExtensions
        }
        var result: [ArchiveFormatAssociation] = []
        for ext in extensions where !ArchiveFormat.excludedSoftwareAndContainerExtensions.contains(ext) {
            if let rawID = fallbackTypeIdentifierByExtension[ext], let ut = UTType(rawID) {
                result.append(ArchiveFormatAssociation(ext: ext, contentType: ut))
            } else if let ut = UTType(filenameExtension: ext) {
                result.append(ArchiveFormatAssociation(ext: ext, contentType: ut))
            }
        }
        return result
    }

    static func targetAppBundleURL() -> URL? {
        let current = Bundle.main.bundleURL.standardizedFileURL
        if current.pathExtension.lowercased() == "app" {
            return current
        }
        let installed = URL(fileURLWithPath: "/Applications/PrismKit.app")
        return FileManager.default.fileExists(atPath: installed.path) ? installed : nil
    }

    static func inspectStatus() -> ArchiveSystemIntegrationStatus {
        let stdAssociations = supportedAssociations(for: .standardArchives)
        let imgAssociations = supportedAssociations(for: .diskImages)
        guard let appURL = targetAppBundleURL() else {
            return ArchiveSystemIntegrationStatus(
                standardAssociatedExtensions: [],
                standardUnassociatedExtensions: stdAssociations.map(\.ext),
                diskImageAssociatedExtensions: [],
                diskImageUnassociatedExtensions: imgAssociations.map(\.ext),
                finderExtensionEnabled: FIFinderSyncController.isExtensionEnabled,
                isRunningAppBundle: false
            )
        }

        let targetID = Bundle(url: appURL)?.bundleIdentifier ?? Bundle.main.bundleIdentifier
        func split(_ list: [ArchiveFormatAssociation]) -> ([String], [String]) {
            var associated: [String] = []
            var missing: [String] = []
            for item in list {
                if let handlerURL = NSWorkspace.shared.urlForApplication(toOpen: item.contentType) {
                    let handlerID = Bundle(url: handlerURL)?.bundleIdentifier
                    if handlerURL.standardizedFileURL == appURL || (targetID != nil && handlerID == targetID) {
                        associated.append(item.ext)
                    } else {
                        missing.append(item.ext)
                    }
                } else {
                    missing.append(item.ext)
                }
            }
            return (associated, missing)
        }

        let (stdOK, stdMissing) = split(stdAssociations)
        let (imgOK, imgMissing) = split(imgAssociations)

        return ArchiveSystemIntegrationStatus(
            standardAssociatedExtensions: stdOK,
            standardUnassociatedExtensions: stdMissing,
            diskImageAssociatedExtensions: imgOK,
            diskImageUnassociatedExtensions: imgMissing,
            finderExtensionEnabled: FIFinderSyncController.isExtensionEnabled,
            isRunningAppBundle: true
        )
    }

    static func setAsDefaultArchiveApplication(includeDiskImages: Bool = false) async -> ArchiveDefaultApplyResult {
        await setAsDefault(for: includeDiskImages ? .all : .standardArchives)
    }

    static func setAsDefault(for group: ArchiveAssociationGroup) async -> ArchiveDefaultApplyResult {
        let associations = supportedAssociations(for: group)
        guard let appURL = targetAppBundleURL() else {
            return ArchiveDefaultApplyResult(
                succeededCount: 0,
                failedCount: associations.count,
                firstErrorMessage: L("请先将 PrismKit.app 安装到“应用程序”文件夹后重试。")
            )
        }

        var uniqueTypes: [UTType] = []
        var seenIDs: Set<String> = []
        for item in associations where !seenIDs.contains(item.contentType.identifier) {
            seenIDs.insert(item.contentType.identifier)
            uniqueTypes.append(item.contentType)
        }

        var succeeded = 0
        var failed = 0
        var firstError: String?

        for ut in uniqueTypes {
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: ut)
                succeeded += 1
            } catch {
                failed += 1
                if firstError == nil {
                    firstError = error.localizedDescription
                }
            }
        }

        return ArchiveDefaultApplyResult(
            succeededCount: succeeded,
            failedCount: failed,
            firstErrorMessage: firstError
        )
    }

    static func restoreSystemDefaultForDiskImages() async -> ArchiveDefaultApplyResult {
        let mounterURL = URL(fileURLWithPath: ArchiveDMGService.diskImageMounterPath, isDirectory: true)
        guard let dmgType = UTType("com.apple.disk-image-udif") ?? UTType(filenameExtension: "dmg") else {
            return ArchiveDefaultApplyResult(succeededCount: 0, failedCount: 1, firstErrorMessage: L("无法识别 DMG 类型"))
        }
        do {
            try await NSWorkspace.shared.setDefaultApplication(at: mounterURL, toOpen: dmgType)
            return ArchiveDefaultApplyResult(succeededCount: 1, failedCount: 0, firstErrorMessage: nil)
        } catch {
            return ArchiveDefaultApplyResult(succeededCount: 0, failedCount: 1, firstErrorMessage: error.localizedDescription)
        }
    }

    static func syncFinderExtensionIfNeeded(enabled: Bool) {
        if lastRequestedFinderExtensionEnabled == nil && FIFinderSyncController.isExtensionEnabled == enabled {
            lastRequestedFinderExtensionEnabled = enabled
            return
        }
        if lastRequestedFinderExtensionEnabled == enabled {
            return
        }
        lastRequestedFinderExtensionEnabled = enabled
        Task { @MainActor in
            _ = await setFinderExtensionEnabled(enabled)
        }
    }

    @discardableResult
    static func setFinderExtensionEnabled(_ enabled: Bool) async -> Bool {
        lastRequestedFinderExtensionEnabled = enabled
        syncGeneration &+= 1
        let generation = syncGeneration
        let extPath = targetAppBundleURL()?
            .appendingPathComponent("Contents/PlugIns/PrismKitFinderSync.appex", isDirectory: true)
            .path
        let identifier = finderExtensionIdentifier

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pluginKitQueue.async {
                if enabled {
                    if let extPath, FileManager.default.fileExists(atPath: extPath) {
                        runPluginKitSync(args: ["-a", extPath])
                    }
                    runPluginKitSync(args: ["-e", "use", "-i", identifier])
                } else {
                    runPluginKitSync(args: ["-e", "ignore", "-i", identifier])
                }
                continuation.resume()
            }
        }

        var actual = FIFinderSyncController.isExtensionEnabled
        if actual != enabled {
            try? await Task.sleep(nanoseconds: 180_000_000)
            actual = FIFinderSyncController.isExtensionEnabled
        }
        if generation == syncGeneration {
            NotificationCenter.default.post(name: finderExtensionStateDidChangeNotification, object: nil)
        }
        return actual
    }

    private static func registerFinderExtensionIfNeeded() {
        guard let extPath = targetAppBundleURL()?
            .appendingPathComponent("Contents/PlugIns/PrismKitFinderSync.appex", isDirectory: true)
            .path,
            FileManager.default.fileExists(atPath: extPath)
        else {
            return
        }
        pluginKitQueue.async {
            runPluginKitSync(args: ["-a", extPath])
        }
    }

    static func openFinderExtensionSettings() {
        registerFinderExtensionIfNeeded()
        FIFinderSyncController.showExtensionManagementInterface()
    }

    nonisolated private static func runPluginKitSync(args: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = args
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
    }
}
