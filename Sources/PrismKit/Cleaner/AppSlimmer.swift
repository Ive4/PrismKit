// SPDX-License-Identifier: MIT

import AppKit
import Darwin
import Foundation
import MachO

struct MachOArm64Slice: Equatable, Sendable {
    let offset: UInt64
    let size: UInt64
    let originalFileSize: UInt64
}

/// 纯 Swift 实现的 Universal Mach-O (FAT) 二进制分析与 arm64 切片提取器，不依赖 Xcode / lipo。
enum MachOFatThinner {
    private static let minimumBinaryBytes: UInt64 = 4096
    private static let arm64CPUType: UInt32 = 0x0100_000C
    private static let fatMagic32: UInt32 = 0xCAFE_BABE
    private static let fatMagic64: UInt32 = 0xCAFE_BABF
    private static let machOMagic64LE: UInt32 = 0xFEED_FACF

    static func inspectArm64Slice(at url: URL) -> MachOArm64Slice? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let fileType = attrs[.type] as? FileAttributeType,
              fileType == .typeRegular,
              let sizeNum = attrs[.size] as? NSNumber
        else { return nil }

        let fileSize = sizeNum.uint64Value
        guard fileSize >= minimumBinaryBytes,
              let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 8), header.count == 8 else {
            return nil
        }

        let magic = header.readUInt32BE(at: 0)
        let nfat = header.readUInt32BE(at: 4)

        // Java .class 魔数同为 0xCAFEBABE，但次版本/主版本字段通常 > 16；合法 Universal Mach-O 切片数一般为 2...16
        guard nfat >= 2, nfat <= 16 else { return nil }

        let is64BitFat: Bool
        let archRecordSize: Int
        if magic == fatMagic32 {
            is64BitFat = false
            archRecordSize = 20
        } else if magic == fatMagic64 {
            is64BitFat = true
            archRecordSize = 32
        } else {
            return nil
        }

        let tableBytes = Int(nfat) * archRecordSize
        let headerEnd = UInt64(8 + tableBytes)
        guard fileSize > headerEnd,
              let tableData = try? handle.read(upToCount: tableBytes),
              tableData.count == tableBytes
        else { return nil }

        var arm64Candidate: (offset: UInt64, size: UInt64)?
        var hasIntelOrOtherSlice = false

        for index in 0..<Int(nfat) {
            let base = index * archRecordSize
            let cpuType = tableData.readUInt32BE(at: base)
            let offset: UInt64
            let size: UInt64
            if is64BitFat {
                offset = tableData.readUInt64BE(at: base + 8)
                size = tableData.readUInt64BE(at: base + 16)
            } else {
                offset = UInt64(tableData.readUInt32BE(at: base + 8))
                size = UInt64(tableData.readUInt32BE(at: base + 12))
            }

            guard offset >= headerEnd, size >= minimumBinaryBytes, offset <= fileSize, size <= fileSize - offset else {
                return nil
            }

            if cpuType == arm64CPUType {
                // 若同时存在多个 arm64 变体，保留首个标准 arm64 切片
                if arm64Candidate == nil {
                    arm64Candidate = (offset, size)
                }
            } else {
                hasIntelOrOtherSlice = true
            }
        }

        guard hasIntelOrOtherSlice, let slice = arm64Candidate else { return nil }

        do {
            try handle.seek(toOffset: slice.offset)
            guard let sliceMagicData = try handle.read(upToCount: 4),
                  sliceMagicData.count == 4,
                  sliceMagicData.readUInt32LE(at: 0) == machOMagic64LE
            else { return nil }
        } catch {
            return nil
        }

        return MachOArm64Slice(offset: slice.offset, size: slice.size, originalFileSize: fileSize)
    }

    @discardableResult
    static func thinToArm64InPlace(at url: URL) throws -> Int64 {
        guard let slice = inspectArm64Slice(at: url) else { return 0 }

        let fm = FileManager.default
        let originalAttrs = try fm.attributesOfItem(atPath: url.path)
        let readHandle = try FileHandle(forReadingFrom: url)
        defer { try? readHandle.close() }
        try readHandle.seek(toOffset: slice.offset)

        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".prismkit-thin-\(UUID().uuidString)", isDirectory: false)
        guard fm.createFile(atPath: tempURL.path, contents: nil) else {
            throw NSError(domain: "PrismKit.AppSlimmer", code: -1, userInfo: [
                NSLocalizedDescriptionKey: L("无法创建临时切片文件")
            ])
        }

        var cleanupTemp = true
        defer {
            if cleanupTemp {
                try? fm.removeItem(at: tempURL)
            }
        }

        let writeHandle = try FileHandle(forWritingTo: tempURL)
        do {
            let chunkSize = 4_194_304
            var remaining = slice.size
            while remaining > 0 {
                let toRead = Int(min(UInt64(chunkSize), remaining))
                guard let chunk = try readHandle.read(upToCount: toRead), !chunk.isEmpty else {
                    throw NSError(domain: "PrismKit.AppSlimmer", code: -2, userInfo: [
                        NSLocalizedDescriptionKey: L("读取通用二进制切片失败")
                    ])
                }
                try writeHandle.write(contentsOf: chunk)
                remaining -= UInt64(chunk.count)
            }
            try writeHandle.close()
        } catch {
            try? writeHandle.close()
            throw error
        }

        var attrsToApply: [FileAttributeKey: Any] = [:]
        if let permissions = originalAttrs[.posixPermissions] {
            attrsToApply[.posixPermissions] = permissions
        }
        if let modified = originalAttrs[.modificationDate] {
            attrsToApply[.modificationDate] = modified
        }
        if !attrsToApply.isEmpty {
            try? fm.setAttributes(attrsToApply, ofItemAtPath: tempURL.path)
        }

        if Darwin.rename(tempURL.path, url.path) != 0 {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        cleanupTemp = false
        return Int64(slice.originalFileSize - slice.size)
    }
}

/// 读取应用及嵌套包内 `_CodeSignature/CodeResources`，找出按普通文件整包哈希密封的组件，避免误改导致签名损坏。
enum CodeResourcesInspector {
    static func sealedPlainFilePaths(inAppBundle appURL: URL) -> Set<String> {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: appURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else { return [] }

        var sealedPaths: Set<String> = []
        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent == "CodeResources",
                  fileURL.deletingLastPathComponent().lastPathComponent == "_CodeSignature",
                  let values = try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
                  values.isSymbolicLink != true
            else { continue }

            let bundleBase = fileURL.deletingLastPathComponent().deletingLastPathComponent()
            guard let data = try? Data(contentsOf: fileURL),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
            else { continue }

            for key in ["files", "files2"] {
                guard let entries = plist[key] as? [String: Any] else { continue }
                for (relativePath, rawEntry) in entries {
                    if isPlainFileSignatureEntry(rawEntry) {
                        let resolved = bundleBase.resolvingSymlinksInPath()
                            .appendingPathComponent(relativePath)
                            .standardizedFileURL.path
                        sealedPaths.insert(resolved)
                    }
                }
            }
        }
        return sealedPaths
    }

    private static func isPlainFileSignatureEntry(_ entry: Any) -> Bool {
        if entry is Data {
            return true
        }
        guard let dict = entry as? [String: Any] else {
            return false
        }
        // 含 nested / cdhash 的条目对应有独立签名的嵌套 bundle/framework，可安全单独瘦身
        if dict["nested"] != nil || dict["cdhash"] != nil {
            return false
        }
        return dict["hash"] != nil || dict["hash2"] != nil
    }
}

struct AppSlimOutcome: Equatable, Sendable {
    let appName: String
    let appPath: String
    let thinnedBinaries: Int
    let savedBytes: Int64
    let succeeded: Bool
    let errorMessage: String?
}

struct AppSlimBatchReport: Equatable, Sendable {
    let finishedAt: Date
    let slimmedApps: Int
    let savedBytes: Int64
    let succeededAppPaths: Set<String>
    let failures: [String]
    let wasCancelled: Bool
}

/// 在应用副本上安全剥离 Intel 切片，经 codesign 与 Gatekeeper 校验通过后将原应用移入废纸篓再替换。
enum AppSlimmer {
    private static let skippedAssetExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "icns", "ico", "car",
        "plist", "strings", "stringsdict", "json", "xml", "yaml", "yml",
        "html", "css", "js", "mjs", "map", "ts", "md", "txt", "pdf",
        "nib", "storyboardc", "ttf", "otf", "woff", "woff2", "mp3", "wav",
        "m4a", "mp4", "mov", "zip", "gz", "pak", "dat", "asar", "db", "sqlite",
    ]

    static func slimApps(
        _ apps: [MoleSlimApp],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        onProgress: @escaping @Sendable (String, String, Int, Int, Int64) -> Void = { _, _, _, _, _ in }
    ) async -> AppSlimBatchReport {
        final class SlimBatchState: @unchecked Sendable {
            private let lock = NSLock()
            var completedCount = 0
            var slimmedCount = 0
            var totalSaved: Int64 = 0
            var succeededPaths: Set<String> = []
            var failures: [String] = []
            var lastEmit: CFAbsoluteTime = 0

            func emit(appName: String, stage: String, total: Int, force: Bool = false, handler: @Sendable (String, String, Int, Int, Int64) -> Void) {
                lock.lock()
                let now = CFAbsoluteTimeGetCurrent()
                if !force && (now - lastEmit < 0.06) {
                    lock.unlock()
                    return
                }
                lastEmit = now
                let done = completedCount
                let saved = totalSaved
                lock.unlock()
                handler(appName, stage, done, total, saved)
            }

            func record(_ outcome: AppSlimOutcome) {
                lock.lock()
                completedCount += 1
                if outcome.succeeded {
                    slimmedCount += 1
                    totalSaved += max(0, outcome.savedBytes)
                    succeededPaths.insert(outcome.appPath)
                } else {
                    let reason = outcome.errorMessage ?? L("未知错误")
                    failures.append("\(outcome.appName): \(reason)")
                }
                lock.unlock()
            }

            func snapshot(wasCancelled: Bool) -> AppSlimBatchReport {
                lock.lock()
                defer { lock.unlock() }
                return AppSlimBatchReport(
                    finishedAt: Date(),
                    slimmedApps: slimmedCount,
                    savedBytes: totalSaved,
                    succeededAppPaths: succeededPaths,
                    failures: failures,
                    wasCancelled: wasCancelled
                )
            }
        }

        let state = SlimBatchState()
        let total = apps.count
        let concurrency = min(3, max(1, total))
        var wasCancelled = false

        await withTaskGroup(of: Void.self) { group in
            var nextIdx = 0

            func enqueue(_ app: MoleSlimApp) {
                group.addTask(priority: .userInitiated) {
                    if Task.isCancelled { return }
                    state.emit(appName: app.name, stage: L("准备中…"), total: total, handler: onProgress)
                    let outcome = slimApp(at: app.appPath, appName: app.name, homeDirectory: homeDirectory) { stage in
                        state.emit(appName: app.name, stage: stage, total: total, handler: onProgress)
                    }
                    state.record(outcome)
                    state.emit(appName: app.name, stage: outcome.succeeded ? L("已完成") : (outcome.errorMessage ?? L("已跳过")), total: total, force: true, handler: onProgress)
                }
            }

            while nextIdx < min(concurrency, total) {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }
                enqueue(apps[nextIdx])
                nextIdx += 1
            }

            while await group.next() != nil {
                if Task.isCancelled {
                    wasCancelled = true
                    group.cancelAll()
                    break
                }
                if nextIdx < total {
                    enqueue(apps[nextIdx])
                    nextIdx += 1
                }
            }
        }

        if Task.isCancelled {
            wasCancelled = true
        }
        state.emit(appName: "", stage: "", total: total, force: true, handler: onProgress)
        return state.snapshot(wasCancelled: wasCancelled)
    }

    static func slimApp(
        at appPath: String,
        appName: String? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        onStage: @Sendable (String) -> Void = { _ in }
    ) -> AppSlimOutcome {
        let displayName = appName ?? URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
        guard CleanerPlatform.isAppleSilicon else {
            return AppSlimOutcome(appName: displayName, appPath: appPath, thinnedBinaries: 0, savedBytes: 0, succeeded: false, errorMessage: L("仅支持 Apple Silicon Mac"))
        }
        guard MoleSelectedPathGuard.isSafeUninstallPath(appPath, homeDirectory: homeDirectory) else {
            return AppSlimOutcome(appName: displayName, appPath: appPath, thinnedBinaries: 0, savedBytes: 0, succeeded: false, errorMessage: L("受保护路径，已跳过"))
        }

        let fm = FileManager.default
        let appURL = URL(fileURLWithPath: appPath, isDirectory: true)
        guard fm.fileExists(atPath: appURL.path) else {
            return AppSlimOutcome(appName: displayName, appPath: appPath, thinnedBinaries: 0, savedBytes: 0, succeeded: false, errorMessage: L("应用不存在"))
        }

        let receiptURL = appURL.appendingPathComponent("Contents/_MASReceipt/receipt", isDirectory: false)
        if fm.fileExists(atPath: receiptURL.path) {
            return AppSlimOutcome(appName: displayName, appPath: appPath, thinnedBinaries: 0, savedBytes: 0, succeeded: false, errorMessage: L("App Store 应用不支持瘦身"))
        }

        if isApplicationRunning(at: appURL) {
            return AppSlimOutcome(appName: displayName, appPath: appPath, thinnedBinaries: 0, savedBytes: 0, succeeded: false, errorMessage: L("应用正在运行，请先退出"))
        }

        let parentURL = appURL.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: appURL.path), fm.isWritableFile(atPath: parentURL.path) else {
            return AppSlimOutcome(appName: displayName, appPath: appPath, thinnedBinaries: 0, savedBytes: 0, succeeded: false, errorMessage: L("缺少写入权限，无法直接瘦身"))
        }

        do {
            onStage(L("创建安全副本…"))
            let stagingDir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: appURL, create: true)
            defer { try? fm.removeItem(at: stagingDir) }

            let stagedAppURL = stagingDir.appendingPathComponent(appURL.lastPathComponent, isDirectory: true)
            try fm.copyItem(at: appURL, to: stagedAppURL)

            if Task.isCancelled {
                return AppSlimOutcome(appName: displayName, appPath: appPath, thinnedBinaries: 0, savedBytes: 0, succeeded: false, errorMessage: L("已取消"))
            }

            onStage(L("移除 Intel 代码…"))
            let sealedPlainPaths = CodeResourcesInspector.sealedPlainFilePaths(inAppBundle: stagedAppURL)
            var thinnedCount = 0
            var savedBytes: Int64 = 0

            if let enumerator = fm.enumerator(
                at: stagedAppURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: []
            ) {
                for case let itemURL as URL in enumerator {
                    if Task.isCancelled {
                        return AppSlimOutcome(appName: displayName, appPath: appPath, thinnedBinaries: 0, savedBytes: 0, succeeded: false, errorMessage: L("已取消"))
                    }
                    let path = itemURL.path
                    if path.contains("/_CodeSignature/") || itemURL.lastPathComponent == "_CodeSignature" {
                        enumerator.skipDescendants()
                        continue
                    }
                    guard let values = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                          values.isSymbolicLink != true,
                          values.isRegularFile == true
                    else { continue }

                    let ext = itemURL.pathExtension.lowercased()
                    if !ext.isEmpty && skippedAssetExtensions.contains(ext) {
                        continue
                    }
                    let canonicalItemPath = itemURL.deletingLastPathComponent()
                        .resolvingSymlinksInPath()
                        .appendingPathComponent(itemURL.lastPathComponent)
                        .standardizedFileURL.path
                    if sealedPlainPaths.contains(canonicalItemPath) {
                        continue
                    }

                    if let freed = try? MachOFatThinner.thinToArm64InPlace(at: itemURL), freed > 0 {
                        thinnedCount += 1
                        savedBytes += freed
                    }
                }
            }

            guard thinnedCount > 0, savedBytes > 0 else {
                return AppSlimOutcome(appName: displayName, appPath: appPath, thinnedBinaries: 0, savedBytes: 0, succeeded: false, errorMessage: L("未发现可移除的 Intel 代码"))
            }

            onStage(L("校验签名与安全性…"))
            guard verifyCodeSignatureAndGatekeeper(at: stagedAppURL.path) else {
                return AppSlimOutcome(appName: displayName, appPath: appPath, thinnedBinaries: 0, savedBytes: 0, succeeded: false, errorMessage: L("签名校验未通过，已保留原应用"))
            }

            if isApplicationRunning(at: appURL) {
                return AppSlimOutcome(appName: displayName, appPath: appPath, thinnedBinaries: 0, savedBytes: 0, succeeded: false, errorMessage: L("应用正在运行，已中止替换"))
            }

            onStage(L("替换应用并移入废纸篓…"))
            var trashedURL: NSURL?
            try fm.trashItem(at: appURL, resultingItemURL: &trashedURL)
            do {
                try fm.moveItem(at: stagedAppURL, to: appURL)
            } catch {
                if let backupPath = trashedURL?.path {
                    try? fm.moveItem(atPath: backupPath, toPath: appURL.path)
                }
                throw error
            }

            return AppSlimOutcome(
                appName: displayName,
                appPath: appPath,
                thinnedBinaries: thinnedCount,
                savedBytes: savedBytes,
                succeeded: true,
                errorMessage: nil
            )
        } catch {
            return AppSlimOutcome(
                appName: displayName,
                appPath: appPath,
                thinnedBinaries: 0,
                savedBytes: 0,
                succeeded: false,
                errorMessage: error.localizedDescription
            )
        }
    }

    private static func isApplicationRunning(at appURL: URL) -> Bool {
        let target = CleanerByteCalculator.standardizedPath(appURL.path)
        let bundleID = Bundle(url: appURL)?.bundleIdentifier?.lowercased()
        return NSWorkspace.shared.runningApplications.contains { running in
            if !running.isTerminated {
                if let bundleURL = running.bundleURL,
                   CleanerByteCalculator.standardizedPath(bundleURL.path) == target
                {
                    return true
                }
                if let bundleID,
                   let runningID = running.bundleIdentifier?.lowercased(),
                   runningID == bundleID
                {
                    return true
                }
            }
            return false
        }
    }

    private static func verifyCodeSignatureAndGatekeeper(at appPath: String) -> Bool {
        runCheck("/usr/bin/codesign", arguments: ["--verify", "--deep", appPath])
            && runCheck("/usr/sbin/spctl", arguments: ["--assess", "--type", "execute", appPath])
    }

    private static func runCheck(_ executablePath: String, arguments: [String]) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }
}

private extension Data {
    func readUInt32BE(at offset: Int) -> UInt32 {
        (UInt32(self[offset]) << 24)
            | (UInt32(self[offset + 1]) << 16)
            | (UInt32(self[offset + 2]) << 8)
            | UInt32(self[offset + 3])
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }

    func readUInt64BE(at offset: Int) -> UInt64 {
        (UInt64(readUInt32BE(at: offset)) << 32) | UInt64(readUInt32BE(at: offset + 4))
    }
}
