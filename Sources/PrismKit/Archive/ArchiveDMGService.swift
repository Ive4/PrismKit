// SPDX-License-Identifier: MIT

import AppKit
import Darwin
import Foundation

struct DMGImageInfo: Equatable, Sendable {
    var format: String
    var isEncrypted: Bool
    var hasSLA: Bool
    var slaText: String?
}

struct DMGMountHandle: Equatable, Sendable {
    let tabID: UUID
    let dmgURL: URL
    let mountBaseDir: URL
    let mountPoints: [URL]
    let devEntries: [String]
    let primaryMountPoint: URL
    let volumeName: String
}

enum ArchiveDMGError: LocalizedError, Equatable, Sendable {
    case invalidImagePath
    case passwordRequired
    case wrongPassword
    case slaRequired(text: String)
    case noMountPointFound
    case commandFailed(exitCode: Int32, detail: String)
    case detachFailed(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .invalidImagePath:
            return L("找不到指定的 DMG 磁盘镜像文件。")
        case .passwordRequired:
            return L("此 DMG 镜像已加密，请输入密码。")
        case .wrongPassword:
            return L("DMG 镜像密码不正确，请重新输入。")
        case .slaRequired:
            return L("此 DMG 镜像包含许可协议，请先阅读并同意后挂载。")
        case .noMountPointFound:
            return L("镜像已附加但未发现可浏览的卷。")
        case .commandFailed(let code, let detail):
            let clean = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty
                ? String(format: L("hdiutil 执行失败（退出码 %ld）"), Int(code))
                : clean
        case .detachFailed(let reason):
            return String(format: L("卸载镜像失败：%@"), reason)
        case .timeout:
            return L("hdiutil 操作超时，请重试。")
        }
    }
}

/// 基于 macOS 原生 `/usr/bin/hdiutil` 的后台静音只读 DMG 挂载管理器。
/// 绝不调用 `7zz` 处理 `.dmg`，密码仅通过 stdin `-stdinpass` 传递。
final class ArchiveDMGService: @unchecked Sendable {
    static let shared = ArchiveDMGService()
    static let hdiutilPath = "/usr/bin/hdiutil"
    static let diskImageMounterPath = "/System/Library/CoreServices/DiskImageMounter.app"

    private static let ignoredVolumeItems: Set<String> = [
        ".Trashes",
        ".fseventsd",
        ".Spotlight-V100",
        ".VolumeIcon.icns",
        ".DS_Store",
        ".background",
        ".DocumentRevisions-V100",
        ".TemporaryItems",
    ]

    private let activeMounts = Locked<[UUID: DMGMountHandle]>([:])

    static func mountRootDirectory(
        tempRoot: URL = FileManager.default.temporaryDirectory
    ) -> URL {
        tempRoot.appendingPathComponent("PrismKit-DMG", isDirectory: true)
    }

    static func mountBaseDirectory(
        for tabID: UUID,
        tempRoot: URL = FileManager.default.temporaryDirectory
    ) -> URL {
        mountRootDirectory(tempRoot: tempRoot).appendingPathComponent(tabID.uuidString, isDirectory: true)
    }

    func activeHandle(for tabID: UUID) -> DMGMountHandle? {
        activeMounts.withLock { $0[tabID] }
    }

    // MARK: - Pure Plist & Text Helpers

    /// 从 stdout 字节中精准截取 XML plist 区间，避开 macOS 26/27 `hdiutil` 警告或协议前置文本干扰。
    static func extractPlistData(from data: Data) -> Data? {
        let xmlStart = Data("<?xml".utf8)
        let plistStart = Data("<plist".utf8)
        let plistEnd = Data("</plist>".utf8)

        let startRange = data.range(of: xmlStart) ?? data.range(of: plistStart)
        guard let start = startRange?.lowerBound,
              let endRange = data.range(of: plistEnd, in: start..<data.endIndex)
        else {
            return nil
        }
        return data.subdata(in: start..<endRange.upperBound)
    }

    static func parseIsEncryptedPlist(_ stdoutData: Data) -> Bool {
        guard let plistData = extractPlistData(from: stdoutData),
              let dict = (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any]
        else {
            return false
        }
        if let encrypted = dict["encrypted"] as? Bool {
            return encrypted
        }
        if let encrypted = dict["Encrypted"] as? Bool {
            return encrypted
        }
        if let num = dict["encrypted"] as? NSNumber {
            return num.boolValue
        }
        return false
    }

    static func parseImageInfoPlist(_ stdoutData: Data, fallbackEncrypted: Bool = false) -> DMGImageInfo {
        guard let plistData = extractPlistData(from: stdoutData),
              let dict = (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any]
        else {
            return DMGImageInfo(format: "Unknown", isEncrypted: fallbackEncrypted, hasSLA: false, slaText: nil)
        }
        let format = (dict["Format"] as? String) ?? "Unknown"
        let props = dict["Properties"] as? [String: Any] ?? [:]
        let isEncrypted = (props["Encrypted"] as? Bool)
            ?? (dict["Encrypted"] as? Bool)
            ?? fallbackEncrypted
        let hasSLA = (props["Software License Agreement"] as? Bool)
            ?? (dict["Software License Agreement"] as? Bool)
            ?? false
        return DMGImageInfo(
            format: format,
            isEncrypted: isEncrypted,
            hasSLA: hasSLA,
            slaText: nil
        )
    }

    static func parseAttachPlist(
        _ stdoutData: Data,
        tabID: UUID,
        dmgURL: URL,
        mountBaseDir: URL
    ) throws -> DMGMountHandle {
        guard let plistData = extractPlistData(from: stdoutData),
              let dict = (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any],
              let entities = dict["system-entities"] as? [[String: Any]]
        else {
            throw ArchiveDMGError.noMountPointFound
        }

        var mountPoints: [URL] = []
        var devEntries: [String] = []
        for entity in entities {
            if let dev = entity["dev-entry"] as? String, !dev.isEmpty, !devEntries.contains(dev) {
                devEntries.append(dev)
            }
            if let mp = entity["mount-point"] as? String, !mp.isEmpty {
                let url = URL(fileURLWithPath: mp, isDirectory: true).standardizedFileURL
                if !mountPoints.contains(url) {
                    mountPoints.append(url)
                }
            }
        }
        guard let primary = mountPoints.first else {
            throw ArchiveDMGError.noMountPointFound
        }

        let volumeName = (try? primary.resourceValues(forKeys: [.volumeNameKey]).volumeName)
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? dmgURL.deletingPathExtension().lastPathComponent

        return DMGMountHandle(
            tabID: tabID,
            dmgURL: dmgURL.standardizedFileURL,
            mountBaseDir: mountBaseDir,
            mountPoints: mountPoints,
            devEntries: devEntries,
            primaryMountPoint: primary,
            volumeName: volumeName
        )
    }

    static func cleanSLAText(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        text = text.replacingOccurrences(of: "\r", with: "\n")
        if let range = text.range(of: "Agree Y/N?", options: [.caseInsensitive, .backwards]) {
            text = String(text[..<range.lowerBound])
        }
        let filteredLines = text
            .components(separatedBy: .newlines)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("hdiutil: WARNING:") { return false }
                return true
            }
        let cleaned = filteredLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? L("此磁盘镜像附带软件许可协议，继续挂载即表示您同意协议条款。") : cleaned
    }

    static func isPasswordFailure(stderr: String, stdout: String) -> Bool {
        let combined = (stderr + "\n" + stdout).lowercased()
        return combined.contains("authentication error")
            || combined.contains("bad password")
            || combined.contains("incorrect password")
            || combined.contains("wrong password")
            || combined.contains("decryption failed")
            || combined.contains("passphrase")
    }

    // MARK: - Inspect / Attach / Detach

    func inspectImage(at dmgURL: URL, password: String? = nil) async throws -> DMGImageInfo {
        let standardized = dmgURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else {
            throw ArchiveDMGError.invalidImagePath
        }

        let encRes = try await runHdiutil(
            arguments: ["isencrypted", standardized.path, "-plist"],
            stdinData: nil,
            timeoutSeconds: 15
        )
        let isEncrypted = encRes.exitCode == 0 && Self.parseIsEncryptedPlist(encRes.stdoutData)
        if isEncrypted && (password ?? "").isEmpty {
            return DMGImageInfo(format: "Encrypted", isEncrypted: true, hasSLA: false, slaText: nil)
        }

        var infoArgs = ["imageinfo", standardized.path, "-plist"]
        var infoStdin: Data?
        if let pwd = password, !pwd.isEmpty {
            infoArgs.append("-stdinpass")
            infoStdin = Self.passwordStdinData(pwd)
        }

        let infoRes = try await runHdiutil(
            arguments: infoArgs,
            stdinData: infoStdin,
            timeoutSeconds: 20
        )
        if infoRes.exitCode != 0 {
            if Self.isPasswordFailure(stderr: infoRes.stderr, stdout: infoRes.stdout) || isEncrypted {
                throw (password ?? "").isEmpty ? ArchiveDMGError.passwordRequired : ArchiveDMGError.wrongPassword
            }
            throw ArchiveDMGError.commandFailed(exitCode: infoRes.exitCode, detail: infoRes.stderr)
        }

        var info = Self.parseImageInfoPlist(infoRes.stdoutData, fallbackEncrypted: isEncrypted)
        if info.hasSLA {
            info.slaText = await fetchSLAText(at: standardized, password: password)
        }
        return info
    }

    private func fetchSLAText(at dmgURL: URL, password: String?) async -> String {
        var args = [
            "attach", dmgURL.path,
            "-nobrowse", "-readonly", "-noautoopen", "-noverify", "-nomount",
        ]
        var input = Data()
        if let pwd = password, !pwd.isEmpty {
            args.append("-stdinpass")
            input.append(Self.passwordStdinData(pwd))
        }
        input.append(Data("N\n".utf8))

        if let res = try? await runHdiutil(arguments: args, stdinData: input, timeoutSeconds: 15) {
            let combined = res.stdout.isEmpty ? res.stderr : res.stdout
            return Self.cleanSLAText(combined)
        }
        return L("此磁盘镜像附带软件许可协议，继续挂载即表示您同意协议条款。")
    }

    func attach(
        dmgURL: URL,
        tabID: UUID,
        password: String? = nil,
        acceptSLA: Bool = false
    ) async throws -> DMGMountHandle {
        let standardized = dmgURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else {
            throw ArchiveDMGError.invalidImagePath
        }

        if let existing = activeMounts.withLock({ $0[tabID] }),
           existing.dmgURL == standardized,
           FileManager.default.fileExists(atPath: existing.primaryMountPoint.path) {
            return existing
        }

        // 同一 DMG 已被其他标签挂载时，复用现有只读挂载点并按引用计数卸载。
        if let shared = activeMounts.withLock({ mounts in
            mounts.values.first { $0.dmgURL == standardized && FileManager.default.fileExists(atPath: $0.primaryMountPoint.path) }
        }) {
            let aliasHandle = DMGMountHandle(
                tabID: tabID,
                dmgURL: standardized,
                mountBaseDir: shared.mountBaseDir,
                mountPoints: shared.mountPoints,
                devEntries: shared.devEntries,
                primaryMountPoint: shared.primaryMountPoint,
                volumeName: shared.volumeName
            )
            activeMounts.update { $0[tabID] = aliasHandle }
            return aliasHandle
        }

        let info = try await inspectImage(at: standardized, password: password)
        if info.isEncrypted && (password ?? "").isEmpty {
            throw ArchiveDMGError.passwordRequired
        }
        if info.hasSLA && !acceptSLA {
            throw ArchiveDMGError.slaRequired(text: info.slaText ?? L("此磁盘镜像附带软件许可协议，继续挂载即表示您同意协议条款。"))
        }

        let fm = FileManager.default
        let baseDir = Self.mountBaseDirectory(for: tabID)
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)

        var args = [
            "attach", standardized.path,
            "-nobrowse", "-readonly", "-noautoopen", "-noverify",
            "-mountrandom", baseDir.path,
            "-plist",
        ]
        var stdinData = Data()
        let hasPassword = !(password ?? "").isEmpty
        if let pwd = password, !pwd.isEmpty {
            args.append("-stdinpass")
            stdinData.append(Self.passwordStdinData(pwd))
        }
        if info.hasSLA && acceptSLA {
            stdinData.append(Data("Y\n".utf8))
        }

        let res: HdiutilOutput
        do {
            res = try await runHdiutil(
                arguments: args,
                stdinData: stdinData.isEmpty ? nil : stdinData,
                timeoutSeconds: 45
            )
        } catch {
            removeEmptyMountDirectory(baseDir)
            throw error
        }

        if res.exitCode != 0 {
            removeEmptyMountDirectory(baseDir)
            if Self.isPasswordFailure(stderr: res.stderr, stdout: res.stdout) || info.isEncrypted {
                throw hasPassword ? ArchiveDMGError.wrongPassword : ArchiveDMGError.passwordRequired
            }
            if !acceptSLA && res.stdout.localizedCaseInsensitiveContains("Agree Y/N") {
                throw ArchiveDMGError.slaRequired(text: Self.cleanSLAText(res.stdout))
            }
            throw ArchiveDMGError.commandFailed(exitCode: res.exitCode, detail: res.stderr)
        }

        do {
            let handle = try Self.parseAttachPlist(
                res.stdoutData,
                tabID: tabID,
                dmgURL: standardized,
                mountBaseDir: baseDir
            )
            activeMounts.update { $0[tabID] = handle }
            return handle
        } catch {
            removeEmptyMountDirectory(baseDir)
            throw error
        }
    }

    func detach(tabID: UUID) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.detachSync(tabID: tabID)
                continuation.resume()
            }
        }
    }

    func detachSync(tabID: UUID) {
        let lookup = activeMounts.withLock { mounts -> (handle: DMGMountHandle, stillShared: Bool)? in
            guard let target = mounts[tabID] else { return nil }
            let shared = mounts.contains { key, value in
                key != tabID && value.primaryMountPoint == target.primaryMountPoint
            }
            return (target, shared)
        }

        guard let lookup else {
            let orphanDir = Self.mountBaseDirectory(for: tabID)
            removeEmptyMountDirectory(orphanDir)
            return
        }

        if !lookup.stillShared {
            performDetachSync(handle: lookup.handle)
        }
        // 在卸载完成后才移除登记，避免退出时的 `detachAllSync()` 漏掉进行中的卸载。
        activeMounts.update { _ = $0.removeValue(forKey: tabID) }
    }

    func detachAllSync() {
        let snapshot = activeMounts.withLock { $0 }
        var detachedMounts: Set<URL> = []
        for handle in snapshot.values {
            guard !detachedMounts.contains(handle.primaryMountPoint) else { continue }
            detachedMounts.insert(handle.primaryMountPoint)
            performDetachSync(handle: handle)
        }
        activeMounts.update { $0.removeAll() }
    }

    private func performDetachSync(handle: DMGMountHandle) {
        if isMounted(handle.primaryMountPoint) {
            let normal = runHdiutilSync(arguments: ["detach", handle.primaryMountPoint.path], timeoutSeconds: 15)
            if normal.exitCode != 0 && isMounted(handle.primaryMountPoint) {
                let forced = runHdiutilSync(arguments: ["detach", "-force", handle.primaryMountPoint.path], timeoutSeconds: 15)
                if forced.exitCode != 0, let wholeDisk = preferredWholeDiskDevice(from: handle.devEntries) {
                    _ = runHdiutilSync(arguments: ["detach", "-force", wholeDisk], timeoutSeconds: 15)
                }
            }
        }

        for mp in handle.mountPoints where mp != handle.primaryMountPoint && isMounted(mp) {
            let res = runHdiutilSync(arguments: ["detach", mp.path], timeoutSeconds: 10)
            if res.exitCode != 0 && isMounted(mp) {
                _ = runHdiutilSync(arguments: ["detach", "-force", mp.path], timeoutSeconds: 10)
            }
        }

        if !handle.mountPoints.contains(where: { isMounted($0) }) {
            removeEmptyMountDirectory(handle.mountBaseDir)
        }
    }

    private func preferredWholeDiskDevice(from devEntries: [String]) -> String? {
        for dev in devEntries {
            if let range = dev.range(of: #"^/dev/disk\d+"#, options: .regularExpression) {
                return String(dev[range])
            }
        }
        return devEntries.first
    }

    private func isMounted(_ url: URL) -> Bool {
        var childStat = stat()
        guard stat(url.path, &childStat) == 0 else { return false }
        var parentStat = stat()
        let parentURL = url.deletingLastPathComponent()
        guard stat(parentURL.path, &parentStat) == 0 else { return true }
        return childStat.st_dev != parentStat.st_dev
    }

    private func removeEmptyMountDirectory(_ baseDir: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: baseDir.path) else { return }
        if let contents = try? fm.contentsOfDirectory(atPath: baseDir.path) {
            for item in contents {
                let child = baseDir.appendingPathComponent(item)
                if isMounted(child) {
                    return
                }
                if let sub = try? fm.contentsOfDirectory(atPath: child.path), sub.isEmpty {
                    try? fm.removeItem(at: child)
                }
            }
        }
        if let remaining = try? fm.contentsOfDirectory(atPath: baseDir.path), remaining.isEmpty {
            try? fm.removeItem(at: baseDir)
        }
        let root = Self.mountRootDirectory()
        if let rootRemaining = try? fm.contentsOfDirectory(atPath: root.path), rootRemaining.isEmpty {
            try? fm.removeItem(at: root)
        }
    }

    // MARK: - Open In Finder (System DiskImageMounter)

    /// 显式交给系统 `DiskImageMounter.app` 打开，避免当 PrismKit 是默认 `.dmg` 应用时循环重入。
    @MainActor
    static func openWithSystemDiskImageMounter(_ dmgURL: URL) {
        let mounterURL = URL(fileURLWithPath: diskImageMounterPath, isDirectory: true)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([dmgURL.standardizedFileURL], withApplicationAt: mounterURL, configuration: config) { _, error in
            if let error {
                Log.archive.warning("DiskImageMounter open failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func openInFinder(dmgURL: URL, detachingTabID tabID: UUID?) async {
        if let tabID {
            await detach(tabID: tabID)
        }
        await MainActor.run {
            Self.openWithSystemDiskImageMounter(dmgURL)
        }
    }

    // MARK: - Mounted Volume Enumeration

    /// 枚举已挂载 DMG 内容；默认原子折叠 `.app` / `.pkg` / `.mpkg`，仅在 `expandedAppBundles` 显式展开时递归进入包内。
    func listMountedEntries(
        at mountPoint: URL,
        expandedAppBundles: Set<String> = []
    ) throws -> [ArchiveEntry] {
        let fm = FileManager.default
        let rootURL = mountPoint.standardizedFileURL
        guard fm.fileExists(atPath: rootURL.path) else {
            throw ArchiveDMGError.noMountPointFound
        }

        var entries: [ArchiveEntry] = []

        func walk(directory: URL, relativePrefix: String) {
            let keys: [URLResourceKey] = [
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .isAliasFileKey,
                .fileSizeKey,
                .contentModificationDateKey,
                .nameKey,
            ]
            guard let children = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys,
                options: []
            ) else {
                return
            }

            for child in children {
                let name = child.lastPathComponent
                if Self.ignoredVolumeItems.contains(name) {
                    continue
                }
                let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
                let values = try? child.resourceValues(forKeys: Set(keys))
                let isSymlink = values?.isSymbolicLink == true
                let isAlias = values?.isAliasFile == true
                let isDir = (values?.isDirectory == true) && !isSymlink
                let modified = values?.contentModificationDate
                let ext = name.lowercased().hasSuffix(".mpkg")
                    ? "mpkg"
                    : child.pathExtension.lowercased()

                let pointsToApps = Self.isApplicationsLink(url: child, isSymlink: isSymlink, isAlias: isAlias)

                if isDir && (ext == "app" || ext == "pkg" || ext == "mpkg") {
                    let bundleSize = Self.recursiveDirectorySize(at: child, fileManager: fm)
                    entries.append(ArchiveEntry(
                        path: relPath,
                        uncompressedSize: bundleSize,
                        compressedSize: bundleSize,
                        modifiedAt: modified,
                        isDirectory: true,
                        isEncrypted: false,
                        crc: nil,
                        method: "DMG",
                        isSymlinkToApplications: false
                    ))
                    if expandedAppBundles.contains(relPath) {
                        walk(directory: child, relativePrefix: relPath)
                    }
                    continue
                }

                if isDir {
                    entries.append(ArchiveEntry(
                        path: relPath,
                        uncompressedSize: 0,
                        compressedSize: 0,
                        modifiedAt: modified,
                        isDirectory: true,
                        isEncrypted: false,
                        crc: nil,
                        method: "DMG",
                        isSymlinkToApplications: pointsToApps
                    ))
                    walk(directory: child, relativePrefix: relPath)
                } else {
                    let size = Int64(values?.fileSize ?? 0)
                    entries.append(ArchiveEntry(
                        path: relPath,
                        uncompressedSize: size,
                        compressedSize: size,
                        modifiedAt: modified,
                        isDirectory: false,
                        isEncrypted: false,
                        crc: nil,
                        method: "DMG",
                        isSymlinkToApplications: pointsToApps
                    ))
                }
            }
        }

        walk(directory: rootURL, relativePrefix: "")
        return entries.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func isApplicationsLink(url: URL, isSymlink: Bool, isAlias: Bool) -> Bool {
        if isSymlink, let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
            let trimmed = dest.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if dest == "/Applications" || dest == "/Applications/" || trimmed == "Applications" {
                return true
            }
        }
        if isAlias,
           let resolved = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]),
           resolved.standardizedFileURL.path == "/Applications" {
            return true
        }
        return false
    }

    static func recursiveDirectorySize(at url: URL, fileManager: FileManager = .default) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: []
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if values?.isSymbolicLink == true { continue }
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    // MARK: - Process Runners

    private struct HdiutilOutput {
        let exitCode: Int32
        let stdoutData: Data
        let stderrData: Data
        var stdout: String { String(data: stdoutData, encoding: .utf8) ?? "" }
        var stderr: String { String(data: stderrData, encoding: .utf8) ?? "" }
    }

    private static func passwordStdinData(_ password: String) -> Data {
        var data = Data(password.utf8)
        data.append(0)
        return data
    }

    private func runHdiutil(
        arguments: [String],
        stdinData: Data?,
        timeoutSeconds: TimeInterval
    ) async throws -> HdiutilOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: ArchiveDMGError.commandFailed(exitCode: -1, detail: ""))
                    return
                }
                let result = self.runHdiutilSync(arguments: arguments, stdinData: stdinData, timeoutSeconds: timeoutSeconds)
                if result.timedOut {
                    continuation.resume(throwing: ArchiveDMGError.timeout)
                } else {
                    continuation.resume(returning: HdiutilOutput(
                        exitCode: result.exitCode,
                        stdoutData: result.stdoutData,
                        stderrData: result.stderrData
                    ))
                }
            }
        }
    }

    private func runHdiutilSync(
        arguments: [String],
        stdinData: Data? = nil,
        timeoutSeconds: TimeInterval
    ) -> (exitCode: Int32, stdoutData: Data, stderrData: Data, timedOut: Bool) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: Self.hdiutilPath)
        proc.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let stdinPipe: Pipe?
        if stdinData != nil {
            let pipe = Pipe()
            proc.standardInput = pipe
            stdinPipe = pipe
        } else {
            proc.standardInput = FileHandle.nullDevice
            stdinPipe = nil
        }

        let lock = NSLock()
        var timedOut = false
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + timeoutSeconds)
        timer.setEventHandler {
            lock.lock()
            timedOut = true
            lock.unlock()
            if proc.isRunning {
                proc.terminate()
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
        }

        do {
            try proc.run()
            timer.resume()
        } catch {
            timer.cancel()
            return (-1, Data(), Data(error.localizedDescription.utf8), false)
        }

        if let stdinPipe, let stdinData {
            DispatchQueue.global(qos: .userInitiated).async {
                try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                try? stdinPipe.fileHandleForWriting.close()
            }
        }

        let group = DispatchGroup()
        var stdoutData = Data()
        var stderrData = Data()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        proc.waitUntilExit()
        group.wait()
        timer.cancel()

        lock.lock()
        let didTimeout = timedOut
        lock.unlock()
        return (proc.terminationStatus, stdoutData, stderrData, didTimeout)
    }
}
