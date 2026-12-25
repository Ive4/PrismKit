// SPDX-License-Identifier: MIT

import AppKit
import Foundation

enum ArchiveAppArchitecture: String, Equatable, Sendable {
    case appleSilicon
    case universal
    case intel
    case unknown

    var title: String {
        switch self {
        case .appleSilicon: "Apple Silicon"
        case .universal: "Universal"
        case .intel: "Intel"
        case .unknown: L("未知架构")
        }
    }
}

enum ArchiveAppSignatureStatus: Equatable, Sendable {
    case checking
    case signed(teamName: String?, teamID: String?)
    case adHocSigned
    case unsignedOrInvalid(detail: String)

    var badgeText: String {
        switch self {
        case .checking:
            return L("检查签名中…")
        case .signed(let teamName, _):
            if let teamName, !teamName.isEmpty {
                return String(format: L("已签名 · %@"), teamName)
            }
            return L("已签名")
        case .adHocSigned:
            return L("临时签名（Ad-hoc）")
        case .unsignedOrInvalid:
            return L("未签名或异常")
        }
    }

    var isValidSigned: Bool {
        if case .signed = self { return true }
        return false
    }
}

enum ArchiveAppInstallComparison: Equatable, Sendable {
    case notInstalled
    case upgrade(installedVersion: String, existingURL: URL)
    case sameVersion(installedVersion: String, existingURL: URL)
    case downgrade(installedVersion: String, existingURL: URL)

    var existingURL: URL? {
        switch self {
        case .notInstalled: return nil
        case .upgrade(_, let url), .sameVersion(_, let url), .downgrade(_, let url): return url
        }
    }

    var badgeText: String {
        switch self {
        case .notInstalled:
            return L("尚未安装")
        case .upgrade(let ver, _):
            return String(format: L("可覆盖升级（当前 %@）"), ver)
        case .sameVersion(let ver, _):
            return String(format: L("已安装同版本（%@）"), ver)
        case .downgrade(let ver, _):
            return String(format: L("较旧版本（当前 %@）"), ver)
        }
    }

    var primaryActionTitle: String {
        switch self {
        case .notInstalled: L("安装到应用程序")
        case .upgrade: L("覆盖升级")
        case .sameVersion: L("重新安装")
        case .downgrade: L("替换安装")
        }
    }
}

enum ArchiveAppConflictResolution: String, Equatable, Sendable {
    case overwriteUpgrade
    case keepBoth
    case cancel
}

struct ArchiveAppBundleInfo: Identifiable, Equatable, Sendable {
    var id: String { relativePath }
    let relativePath: String
    let bundleFileName: String
    let displayName: String
    let bundleIdentifier: String?
    let shortVersion: String?
    let buildVersion: String?
    let minimumSystemVersion: String?
    let architecture: ArchiveAppArchitecture
    let sizeBytes: Int64
    var signatureStatus: ArchiveAppSignatureStatus
    var installComparison: ArchiveAppInstallComparison
    let localBundleURL: URL?
    let isFromDiskImage: Bool

    var versionSummary: String {
        switch (shortVersion, buildVersion) {
        case (let s?, let b?) where !s.isEmpty && !b.isEmpty && s != b:
            return "\(s) (\(b))"
        case (let s?, _) where !s.isEmpty:
            return s
        case (_, let b?) where !b.isEmpty:
            return b
        default:
            return L("未知版本")
        }
    }
}

struct ArchivePkgItemInfo: Identifiable, Equatable, Sendable {
    var id: String { relativePath }
    let relativePath: String
    let fileName: String
    let sizeBytes: Int64
    let localPackageURL: URL?
}

enum ArchiveAppInstallError: LocalizedError, Equatable, Sendable {
    case destinationNotWritable(URL)
    case appCurrentlyRunning(appName: String, bundleID: String)
    case conflictNeedsResolution(appName: String, existingURL: URL, comparison: ArchiveAppInstallComparison)
    case sourceMissing
    case dittoFailed(exitCode: Int32, detail: String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .destinationNotWritable(let url):
            return String(format: L("没有写入“%@”的权限，可以改为安装到“~/Applications”。"), url.path)
        case .appCurrentlyRunning(let name, _):
            return String(format: L("“%@”正在运行，请先退出后再覆盖安装。"), name)
        case .conflictNeedsResolution(let name, _, _):
            return String(format: L("目标位置已存在“%@”，请选择处理方式。"), name)
        case .sourceMissing:
            return L("找不到待安装的应用包。")
        case .dittoFailed(let code, let detail):
            let clean = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty
                ? String(format: L("ditto 拷贝失败（退出码 %ld）"), Int(code))
                : clean
        case .cancelled:
            return L("已取消安装。")
        }
    }
}

/// `.app` / `.pkg` 元数据解析、签名异步核验与基于 `/usr/bin/ditto` 的安全安装器。
/// 绝不静默剥离 `com.apple.quarantine` 隔离属性。
enum ArchiveAppBundleInspector {
    static let dittoPath = "/usr/bin/ditto"
    static let codesignPath = "/usr/bin/codesign"
    static let pkgutilPath = "/usr/sbin/pkgutil"
    static let lipoPath = "/usr/bin/lipo"
    static let installerAppPath = "/System/Library/CoreServices/Installer.app"

    static func defaultApplicationsDirectories() -> [URL] {
        let userApps = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        return [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            userApps,
        ]
    }

    static func isAppBundlePath(_ path: String) -> Bool {
        let last = (path as NSString).lastPathComponent.lowercased()
        return last.hasSuffix(".app") && last.count > 4
    }

    static func isInstallerPackagePath(_ path: String) -> Bool {
        let last = (path as NSString).lastPathComponent.lowercased()
        return (last.hasSuffix(".pkg") && last.count > 4)
            || (last.hasSuffix(".mpkg") && last.count > 5)
    }

    /// 返回给定条目路径所属的最外层 `.app` 或 `.pkg`/`.mpkg` 相对路径（若存在）。
    static func enclosingBundlePath(for rawPath: String) -> String? {
        let components = rawPath.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty else { return nil }
        for idx in components.indices {
            let part = String(components[idx])
            if isAppBundlePath(part) || isInstallerPackagePath(part) {
                return components[...idx].joined(separator: "/")
            }
        }
        return nil
    }

    /// 识别顶层（或单一外层包装目录内）的 `.app`、`.pkg` 和 `Applications` 替身。
    static func detectTopLevelSoftwareItems(
        in entries: [ArchiveEntry]
    ) -> (appPaths: [String], pkgPaths: [String], hasApplicationsSymlink: Bool) {
        var topFolders: Set<String> = []
        var rootApps: Set<String> = []
        var rootPkgs: Set<String> = []
        var hasAppsSymlink = false
        var rootOtherFiles = 0

        for entry in entries {
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard let first = parts.first else { continue }
            if entry.isSymlinkToApplications || (parts.count == 1 && first.lowercased() == "applications" && entry.isSymlinkToApplications) {
                hasAppsSymlink = true
                continue
            }
            if isAppBundlePath(first) {
                rootApps.insert(first)
                continue
            }
            if isInstallerPackagePath(first) {
                rootPkgs.insert(first)
                continue
            }
            if parts.count == 1 && !entry.isDirectory {
                rootOtherFiles += 1
            } else {
                topFolders.insert(first)
            }
        }

        // 处理常见的「单层包装文件夹 / MyApp.app」结构
        if rootApps.isEmpty && rootPkgs.isEmpty && rootOtherFiles == 0 && topFolders.count == 1,
           let wrapper = topFolders.first {
            for entry in entries {
                let parts = entry.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                guard parts.count >= 2, parts[0] == wrapper else { continue }
                let second = parts[1]
                if entry.isSymlinkToApplications {
                    hasAppsSymlink = true
                    continue
                }
                if isAppBundlePath(second) {
                    rootApps.insert("\(wrapper)/\(second)")
                } else if isInstallerPackagePath(second) {
                    rootPkgs.insert("\(wrapper)/\(second)")
                }
            }
        }

        return (
            appPaths: rootApps.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            pkgPaths: rootPkgs.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            hasApplicationsSymlink: hasAppsSymlink
        )
    }

    /// 判断压缩包是否以 `.app` / `.pkg` 为主（用于静默解压分流）。
    static func isSoftwareDominantArchive(entries: [ArchiveEntry]) -> Bool {
        let detected = detectTopLevelSoftwareItems(in: entries)
        return !detected.appPaths.isEmpty || !detected.pkgPaths.isEmpty
    }

    // MARK: - Metadata Inspection

    static func inspectLocalAppBundle(
        at appURL: URL,
        relativePath: String,
        isFromDiskImage: Bool,
        sizeBytesOverride: Int64? = nil,
        applicationsDirs: [URL] = defaultApplicationsDirectories()
    ) -> ArchiveAppBundleInfo {
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        let dict = (try? Data(contentsOf: infoPlistURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]

        let bundleFileName = appURL.lastPathComponent
        let stemName = (bundleFileName as NSString).deletingPathExtension
        let displayName = nonEmptyString(dict["CFBundleDisplayName"])
            ?? nonEmptyString(dict["CFBundleName"])
            ?? stemName
        let bundleID = nonEmptyString(dict["CFBundleIdentifier"])
        let shortVersion = nonEmptyString(dict["CFBundleShortVersionString"])
        let buildVersion = nonEmptyString(dict["CFBundleVersion"])
        let minOS = nonEmptyString(dict["LSMinimumSystemVersion"])

        let arch: ArchiveAppArchitecture
        if let execName = nonEmptyString(dict["CFBundleExecutable"]) {
            let execURL = appURL
                .appendingPathComponent("Contents/MacOS", isDirectory: true)
                .appendingPathComponent(execName, isDirectory: false)
            arch = detectArchitecture(forExecutableAt: execURL)
        } else {
            arch = .unknown
        }

        let sizeBytes = sizeBytesOverride ?? ArchiveDMGService.recursiveDirectorySize(at: appURL)
        let comparison = compareWithInstalled(
            bundleFileName: bundleFileName,
            bundleIdentifier: bundleID,
            incomingShortVersion: shortVersion,
            incomingBuildVersion: buildVersion,
            applicationsDirs: applicationsDirs
        )

        return ArchiveAppBundleInfo(
            relativePath: relativePath,
            bundleFileName: bundleFileName,
            displayName: displayName,
            bundleIdentifier: bundleID,
            shortVersion: shortVersion,
            buildVersion: buildVersion,
            minimumSystemVersion: minOS,
            architecture: arch,
            sizeBytes: sizeBytes,
            signatureStatus: .checking,
            installComparison: comparison,
            localBundleURL: appURL,
            isFromDiskImage: isFromDiskImage
        )
    }

    static func inspectInfoPlistData(
        _ data: Data,
        relativePath: String,
        bundleSizeBytes: Int64,
        applicationsDirs: [URL] = defaultApplicationsDirectories()
    ) -> ArchiveAppBundleInfo {
        let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]) ?? [:]
        let bundleFileName = (relativePath as NSString).lastPathComponent
        let stemName = (bundleFileName as NSString).deletingPathExtension
        let displayName = nonEmptyString(dict["CFBundleDisplayName"])
            ?? nonEmptyString(dict["CFBundleName"])
            ?? stemName
        let bundleID = nonEmptyString(dict["CFBundleIdentifier"])
        let shortVersion = nonEmptyString(dict["CFBundleShortVersionString"])
        let buildVersion = nonEmptyString(dict["CFBundleVersion"])
        let minOS = nonEmptyString(dict["LSMinimumSystemVersion"])

        let comparison = compareWithInstalled(
            bundleFileName: bundleFileName,
            bundleIdentifier: bundleID,
            incomingShortVersion: shortVersion,
            incomingBuildVersion: buildVersion,
            applicationsDirs: applicationsDirs
        )

        return ArchiveAppBundleInfo(
            relativePath: relativePath,
            bundleFileName: bundleFileName,
            displayName: displayName,
            bundleIdentifier: bundleID,
            shortVersion: shortVersion,
            buildVersion: buildVersion,
            minimumSystemVersion: minOS,
            architecture: .unknown,
            sizeBytes: bundleSizeBytes,
            signatureStatus: .checking,
            installComparison: comparison,
            localBundleURL: nil,
            isFromDiskImage: false
        )
    }

    static func compareWithInstalled(
        bundleFileName: String,
        bundleIdentifier: String?,
        incomingShortVersion: String?,
        incomingBuildVersion: String?,
        applicationsDirs: [URL] = defaultApplicationsDirectories()
    ) -> ArchiveAppInstallComparison {
        let fm = FileManager.default
        var existingAppURL: URL?

        for dir in applicationsDirs {
            let candidate = dir.appendingPathComponent(bundleFileName, isDirectory: true)
            if fm.fileExists(atPath: candidate.path) {
                existingAppURL = candidate
                break
            }
        }
        if existingAppURL == nil, let bundleIdentifier, !bundleIdentifier.isEmpty {
            for dir in applicationsDirs {
                guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
                for item in items where item.pathExtension.lowercased() == "app" {
                    let plistURL = item.appendingPathComponent("Contents/Info.plist")
                    if let data = try? Data(contentsOf: plistURL),
                       let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                       nonEmptyString(dict["CFBundleIdentifier"]) == bundleIdentifier {
                        existingAppURL = item
                        break
                    }
                }
                if existingAppURL != nil { break }
            }
        }

        guard let installedURL = existingAppURL else { return .notInstalled }
        let plistURL = installedURL.appendingPathComponent("Contents/Info.plist")
        let installedDict = (try? Data(contentsOf: plistURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
        let installedShort = nonEmptyString(installedDict["CFBundleShortVersionString"])
        let installedBuild = nonEmptyString(installedDict["CFBundleVersion"])
        let displayInstalled = installedShort ?? installedBuild ?? L("已安装")

        guard let incoming = incomingShortVersion ?? incomingBuildVersion,
              let installed = installedShort ?? installedBuild else {
            return .sameVersion(installedVersion: displayInstalled, existingURL: installedURL)
        }

        let order = AppVersionComparator.compare(incoming, installed)
        if order == .orderedDescending {
            return .upgrade(installedVersion: displayInstalled, existingURL: installedURL)
        }
        if order == .orderedAscending {
            return .downgrade(installedVersion: displayInstalled, existingURL: installedURL)
        }
        if let incB = incomingBuildVersion, let insB = installedBuild, incB != insB {
            let buildOrder = AppVersionComparator.compare(incB, insB)
            if buildOrder == .orderedDescending {
                return .upgrade(installedVersion: "\(displayInstalled) (\(insB))", existingURL: installedURL)
            }
            if buildOrder == .orderedAscending {
                return .downgrade(installedVersion: "\(displayInstalled) (\(insB))", existingURL: installedURL)
            }
        }
        return .sameVersion(installedVersion: displayInstalled, existingURL: installedURL)
    }

    static func detectArchitecture(forExecutableAt url: URL) -> ArchiveAppArchitecture {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .unknown }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else { return .unknown }

        func readUInt32BE(_ offset: Int) -> UInt32 {
            header.subdata(in: offset..<(offset + 4)).reduce(0) { ($0 << 8) | UInt32($1) }
        }
        func readUInt32LE(_ offset: Int) -> UInt32 {
            let b0 = UInt32(header[offset])
            let b1 = UInt32(header[offset + 1])
            let b2 = UInt32(header[offset + 2])
            let b3 = UInt32(header[offset + 3])
            return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
        }

        let cpuARM64: UInt32 = 0x0100_000C
        let cpuX86_64: UInt32 = 0x0100_0007
        let magicBE = readUInt32BE(0)
        if magicBE == 0xCAFE_BABE {
            let archCount = Int(readUInt32BE(4))
            var hasArm = false
            var hasX64 = false
            for idx in 0..<min(archCount, 16) {
                let offset = 8 + idx * 20
                guard offset + 4 <= header.count else { break }
                let cpu = readUInt32BE(offset)
                if cpu == cpuARM64 { hasArm = true }
                if cpu == cpuX86_64 { hasX64 = true }
            }
            if hasArm && hasX64 { return .universal }
            if hasArm { return .appleSilicon }
            if hasX64 { return .intel }
        } else if magicBE == 0xFEED_FACF {
            let cpu = readUInt32BE(4)
            if cpu == cpuARM64 { return .appleSilicon }
            if cpu == cpuX86_64 { return .intel }
        } else if readUInt32LE(0) == 0xFEED_FACF {
            let cpu = readUInt32LE(4)
            if cpu == cpuARM64 { return .appleSilicon }
            if cpu == cpuX86_64 { return .intel }
        }

        // 回退 lipo -archs
        if let output = runToolSync(executable: lipoPath, arguments: ["-archs", url.path], timeoutSeconds: 5),
           output.exitCode == 0 {
            let tokens = Set(output.stdout.split(whereSeparator: { $0.isWhitespace }).map(String.init))
            if tokens.contains("arm64") && tokens.contains("x86_64") { return .universal }
            if tokens.contains("arm64") { return .appleSilicon }
            if tokens.contains("x86_64") { return .intel }
        }
        return .unknown
    }

    static func verifyCodeSignature(at appURL: URL) async -> ArchiveAppSignatureStatus {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                guard let verify = runToolSync(
                    executable: codesignPath,
                    arguments: ["--verify", "--deep", "--strict", appURL.path],
                    timeoutSeconds: 15
                ) else {
                    continuation.resume(returning: .unsignedOrInvalid(detail: L("无法运行 codesign")))
                    return
                }
                guard verify.exitCode == 0 else {
                    let detail = verify.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: .unsignedOrInvalid(detail: detail))
                    return
                }

                let details = runToolSync(
                    executable: codesignPath,
                    arguments: ["-dv", "--verbose=2", appURL.path],
                    timeoutSeconds: 10
                )
                let combined = (details?.stderr ?? "") + "\n" + (details?.stdout ?? "")
                if combined.localizedCaseInsensitiveContains("Signature=adhoc") {
                    continuation.resume(returning: .adHocSigned)
                    return
                }
                var authority: String?
                var teamID: String?
                for line in combined.components(separatedBy: .newlines) {
                    if authority == nil, line.hasPrefix("Authority=") {
                        authority = String(line.dropFirst("Authority=".count)).trimmingCharacters(in: .whitespaces)
                    } else if teamID == nil, line.hasPrefix("TeamIdentifier=") {
                        let val = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
                        if val != "not set" && !val.isEmpty { teamID = val }
                    }
                }
                continuation.resume(returning: .signed(teamName: authority, teamID: teamID))
            }
        }
    }

    // MARK: - Running Check & Safe Install via ditto

    @MainActor
    static func runningInstances(bundleIdentifier: String?) -> [NSRunningApplication] {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
    }

    @MainActor
    static func requestGracefulQuit(bundleIdentifier: String, timeout: TimeInterval = 5.0) async -> Bool {
        let apps = runningInstances(bundleIdentifier: bundleIdentifier)
        guard !apps.isEmpty else { return true }
        for app in apps {
            _ = app.terminate()
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if runningInstances(bundleIdentifier: bundleIdentifier).isEmpty {
                return true
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return runningInstances(bundleIdentifier: bundleIdentifier).isEmpty
    }

    static func uniqueKeepBothURL(for desiredURL: URL, fileManager: FileManager = .default) -> URL {
        if !fileManager.fileExists(atPath: desiredURL.path) {
            return desiredURL
        }
        let parent = desiredURL.deletingLastPathComponent()
        let ext = desiredURL.pathExtension
        let stem = ext.isEmpty ? desiredURL.lastPathComponent : desiredURL.deletingPathExtension().lastPathComponent
        var idx = 2
        while idx < 10_000 {
            let name = ext.isEmpty ? "\(stem) \(idx)" : "\(stem) \(idx).\(ext)"
            let candidate = parent.appendingPathComponent(name, isDirectory: true)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            idx += 1
        }
        return parent.appendingPathComponent("\(stem)-\(UUID().uuidString).\(ext)", isDirectory: true)
    }

    /// 统一走 `/usr/bin/ditto` 安装 `.app`；绝不静默移除 `com.apple.quarantine`。
    static func installLocalAppBundle(
        sourceAppURL: URL,
        destinationDir: URL,
        resolution: ArchiveAppConflictResolution,
        skipRunningCheck: Bool = false,
        applicationsDirsForCompare: [URL]? = nil
    ) async throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceAppURL.path) else {
            throw ArchiveAppInstallError.sourceMissing
        }
        let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        if destinationDir.standardizedFileURL == userApps.standardizedFileURL {
            try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        }
        guard fm.isWritableFile(atPath: destinationDir.path) else {
            throw ArchiveAppInstallError.destinationNotWritable(destinationDir)
        }

        let info = inspectLocalAppBundle(
            at: sourceAppURL,
            relativePath: sourceAppURL.lastPathComponent,
            isFromDiskImage: true,
            applicationsDirs: applicationsDirsForCompare ?? [destinationDir]
        )

        var targetAppURL = destinationDir.appendingPathComponent(sourceAppURL.lastPathComponent, isDirectory: true)
        let targetExists = fm.fileExists(atPath: targetAppURL.path)
        if targetExists {
            switch resolution {
            case .cancel:
                throw ArchiveAppInstallError.cancelled
            case .keepBoth:
                targetAppURL = uniqueKeepBothURL(for: targetAppURL, fileManager: fm)
            case .overwriteUpgrade:
                if !skipRunningCheck, let bundleID = info.bundleIdentifier {
                    let running = await MainActor.run { !runningInstances(bundleIdentifier: bundleID).isEmpty }
                    if running {
                        throw ArchiveAppInstallError.appCurrentlyRunning(appName: info.displayName, bundleID: bundleID)
                    }
                }
            }
        }

        var trashedOldURL: URL?
        if targetExists && resolution == .overwriteUpgrade {
            var resulting: NSURL?
            try fm.trashItem(at: targetAppURL, resultingItemURL: &resulting)
            trashedOldURL = resulting as URL?
        }

        do {
            try await copyWithDitto(from: sourceAppURL, to: targetAppURL)
        } catch {
            if let trashedOldURL, !fm.fileExists(atPath: targetAppURL.path) {
                try? fm.moveItem(at: trashedOldURL, to: targetAppURL)
            }
            throw error
        }
        return targetAppURL
    }

    /// 从 `.zip` 使用 `/usr/bin/ditto -x -k` 提取指定 `.app` 以 100% 保留软链接与签名；其他格式先经 `7zz` 提取到临时目录再 `ditto`。
    static func extractAppFromArchive(
        archiveURL: URL,
        format: ArchiveFormat,
        appRelativePath: String,
        password: String?,
        enginePath: String?,
        destinationDir: URL,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("PrismKit-app-extract-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let safeRel = ArchiveEngineBridge.sanitizeArchiveRelativePath(appRelativePath) ?? appRelativePath
        let extractedAppURL = stagingDir.appendingPathComponent(safeRel, isDirectory: true)

        if format == .zip && (password ?? "").isEmpty {
            onProgress(0.25, safeRel)
            try await extractZipWithDitto(zipURL: archiveURL, destinationDir: stagingDir)
            guard fm.fileExists(atPath: extractedAppURL.path) else {
                throw ArchiveAppInstallError.sourceMissing
            }
        } else {
            guard let enginePath else {
                throw ArchiveEngineError.engineNotFound
            }
            try await ArchiveEngineBridge.shared.extract(
                enginePath: enginePath,
                archiveURL: archiveURL,
                format: format,
                entries: [safeRel, "\(safeRel)/*"],
                destinationDir: stagingDir,
                password: password,
                onProgress: onProgress
            )
            guard fm.fileExists(atPath: extractedAppURL.path) else {
                throw ArchiveAppInstallError.sourceMissing
            }
        }

        let targetURL = ArchiveController.uniqueDestinationURL(
            for: destinationDir.appendingPathComponent((safeRel as NSString).lastPathComponent, isDirectory: true),
            fileManager: fm
        )
        onProgress(0.85, targetURL.lastPathComponent)
        try await copyWithDitto(from: extractedAppURL, to: targetURL)
        onProgress(1.0, targetURL.lastPathComponent)
        return targetURL
    }

    static func copyWithDitto(from source: URL, to destination: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = runToolSync(
                    executable: dittoPath,
                    arguments: [source.path, destination.path],
                    timeoutSeconds: 180
                )
                guard let res else {
                    continuation.resume(throwing: ArchiveAppInstallError.dittoFailed(exitCode: -1, detail: ""))
                    return
                }
                if res.exitCode == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: ArchiveAppInstallError.dittoFailed(exitCode: res.exitCode, detail: res.stderr))
                }
            }
        }
    }

    static func extractZipWithDitto(zipURL: URL, destinationDir: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = runToolSync(
                    executable: dittoPath,
                    arguments: ["-x", "-k", zipURL.path, destinationDir.path],
                    timeoutSeconds: 180
                )
                guard let res else {
                    continuation.resume(throwing: ArchiveAppInstallError.dittoFailed(exitCode: -1, detail: ""))
                    return
                }
                if res.exitCode == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: ArchiveAppInstallError.dittoFailed(exitCode: res.exitCode, detail: res.stderr))
                }
            }
        }
    }

    // MARK: - Trial Run & .pkg Installer Helpers

    @MainActor
    static func launchAppForTrial(at appURL: URL) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
    }

    @MainActor
    static func runInstaller(at pkgURL: URL) {
        let installerURL = URL(fileURLWithPath: installerAppPath, isDirectory: true)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([pkgURL], withApplicationAt: installerURL, configuration: config) { _, error in
            if let error {
                Log.archive.warning("Installer.app open failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    static func listPackagePayloadFiles(at pkgURL: URL) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let res = runToolSync(
                    executable: pkgutilPath,
                    arguments: ["--payload-files", pkgURL.path],
                    timeoutSeconds: 20
                ) else {
                    continuation.resume(throwing: ArchiveEngineError.processFailed(exitCode: -1, detail: L("无法调用 pkgutil")))
                    return
                }
                guard res.exitCode == 0 else {
                    continuation.resume(throwing: ArchiveEngineError.processFailed(exitCode: res.exitCode, detail: res.stderr))
                    return
                }
                let lines = res.stdout
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                continuation.resume(returning: lines)
            }
        }
    }

    // MARK: - Private Utilities

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let str = raw as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func runToolSync(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) -> (exitCode: Int32, stdout: String, stderr: String)? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + timeoutSeconds)
        timer.setEventHandler {
            if proc.isRunning { proc.terminate() }
        }

        do {
            try proc.run()
            timer.resume()
        } catch {
            timer.cancel()
            return nil
        }

        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        proc.waitUntilExit()
        group.wait()
        timer.cancel()

        return (
            exitCode: proc.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }
}

private enum AppVersionComparator {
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
