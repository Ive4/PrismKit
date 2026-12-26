// SPDX-License-Identifier: MIT

import CryptoKit
import Darwin
import Foundation

enum ArchiveEngineSource: String, Equatable, Sendable {
    case custom
    case managed
    case localBin
    case homebrew
    case systemPath

    var title: String {
        switch self {
        case .custom: L("自定义路径")
        case .managed: L("PrismKit 托管引擎")
        case .localBin: "~/.local/bin"
        case .homebrew: "Homebrew"
        case .systemPath: "PATH"
        }
    }
}

enum ArchiveEngineAvailability: Equatable, Sendable {
    case available(path: String, version: String, source: ArchiveEngineSource)
    case notFound

    var path: String? {
        if case .available(let path, _, _) = self { return path }
        return nil
    }
}

final class ArchiveEngineBridge: @unchecked Sendable {
    struct GitHubAsset: Decodable, Equatable, Sendable {
        let name: String
        let browserDownloadURL: String
        let digest: String?

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case digest
        }
    }

    private struct GitHubReleaseResponse: Decodable {
        let tagName: String
        let assets: [GitHubAsset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case assets
        }
    }

    static let shared = ArchiveEngineBridge()
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/ip7z/7zip/releases/latest")!

    private let activeProcesses = Locked<[UUID: [Process]]>([:])

    static func managedBinaryURL(
        appSupportBase: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> URL {
        let base = appSupportBase ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("PrismKit/bin", isDirectory: true)
            .appendingPathComponent("7zz", isDirectory: false)
    }

    static func currentArchitecture() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "arm64"
        #endif
    }

    static func selectReleaseAsset(from assets: [GitHubAsset], arch: String = currentArchitecture()) -> GitHubAsset? {
        let macAssets = assets.filter { $0.name.lowercased().hasSuffix(".tar.xz") && $0.name.lowercased().contains("mac") }
        if arch == "x86_64" {
            if let x64 = macAssets.first(where: { $0.name.lowercased().contains("-mac-x64.tar.xz") }) {
                return x64
            }
            return macAssets.first(where: { $0.name.lowercased().contains("-mac.tar.xz") })
        }
        if let universal = macAssets.first(where: {
            let lower = $0.name.lowercased()
            return lower.contains("-mac.tar.xz") && !lower.contains("-x64")
        }) {
            return universal
        }
        return macAssets.first
    }

    static func isAllowedGitHubAssetURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else {
            return false
        }
        return host == "github.com"
            || host.hasSuffix(".github.com")
            || host == "objects.githubusercontent.com"
            || host.hasSuffix(".githubusercontent.com")
    }

    static func detectExecutable(
        customPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appSupportBase: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> (path: String, source: ArchiveEngineSource)? {
        let fm = FileManager.default
        let trimmed = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded: String
            if trimmed == "~" {
                expanded = homeDirectory.path
            } else if trimmed.hasPrefix("~/") {
                expanded = homeDirectory.appendingPathComponent(String(trimmed.dropFirst(2))).path
            } else {
                expanded = trimmed
            }
            if fm.isExecutableFile(atPath: expanded) {
                return (expanded, .custom)
            }
        }

        let managed = managedBinaryURL(appSupportBase: appSupportBase).path
        if fm.isExecutableFile(atPath: managed) {
            return (managed, .managed)
        }

        let localCandidates = [
            homeDirectory.appendingPathComponent(".local/bin/7zz").path,
            homeDirectory.appendingPathComponent(".local/bin/7z").path,
        ]
        for path in localCandidates where fm.isExecutableFile(atPath: path) {
            return (path, .localBin)
        }

        let homebrewCandidates = [
            "/opt/homebrew/bin/7zz",
            "/opt/homebrew/bin/7z",
            "/usr/local/bin/7zz",
            "/usr/local/bin/7z",
        ]
        for path in homebrewCandidates where fm.isExecutableFile(atPath: path) {
            return (path, .homebrew)
        }

        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                for name in ["7zz", "7z", "7za"] {
                    let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent(name).path
                    if fm.isExecutableFile(atPath: candidate) {
                        return (candidate, .systemPath)
                    }
                }
            }
        }

        return nil
    }

    func probe(customPath: String) async -> ArchiveEngineAvailability {
        guard let detected = Self.detectExecutable(customPath: customPath) else {
            return .notFound
        }
        do {
            let result = try await runSimpleProcess(
                executablePath: detected.path,
                arguments: ["i"],
                timeoutSeconds: 5
            )
            guard result.exitCode == 0, let version = Self.parseEngineVersion(result.stdout) else {
                return .notFound
            }
            return .available(path: detected.path, version: version, source: detected.source)
        } catch {
            Log.archive.warning("7zz probe failed at \(detected.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .notFound
        }
    }

    static func parseEngineVersion(_ output: String) -> String? {
        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.contains("7-Zip") else { continue }
            let tokens = trimmed.split(separator: " ")
            if let idx = tokens.firstIndex(where: { $0.first?.isNumber == true && $0.contains(".") }) {
                return String(tokens[idx])
            }
        }
        return nil
    }

    func installOfficialEngine(
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> ArchiveEngineAvailability {
        progress(0.05)
        var req = URLRequest(url: Self.latestReleaseAPIURL)
        req.timeoutInterval = 20
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("PrismKit", forHTTPHeaderField: "User-Agent")

        let (releaseData, releaseResp) = try await URLSession.shared.data(for: req)
        if let http = releaseResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ArchiveEngineError.engineInstallFailed("GitHub API HTTP \(http.statusCode)")
        }

        let release = try JSONDecoder().decode(GitHubReleaseResponse.self, from: releaseData)
        guard let asset = Self.selectReleaseAsset(from: release.assets),
              let assetURL = URL(string: asset.browserDownloadURL),
              Self.isAllowedGitHubAssetURL(assetURL) else {
            throw ArchiveEngineError.engineInstallFailed(L("未在官方发布列表找到兼容的 macOS 7zz 资产"))
        }

        progress(0.20)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKit-7zz-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tarballURL = tempDir.appendingPathComponent("7zz-release.tar.xz", isDirectory: false)
        let expectedSHA: String? = {
            guard let digest = asset.digest, digest.lowercased().hasPrefix("sha256:") else { return nil }
            return DownloadEngineService.normalizedSHA256(digest)
        }()
        let dlTaskID = UUID()
        await MainActor.run {
            DownloadWorkbenchController.shared.beginExternalTask(
                taskID: dlTaskID,
                originKind: .archive7zz,
                title: asset.name,
                sourceLabel: L("7zz 引擎"),
                url: assetURL,
                destinationPath: tarballURL.path,
                expectedSize: 0,
                expectedSHA256: expectedSHA
            )
        }
        do {
            let dlReq = EngineDownloadRequest(
                taskID: dlTaskID,
                uris: [assetURL],
                destinationURL: tarballURL,
                originKind: .archive7zz,
                expectedSize: 0,
                expectedSHA256: expectedSHA,
                maxConnections: 4,
                minSplitSize: "5M",
                allowResume: false,
                allowSessionSave: false,
                headers: ["User-Agent": "PrismKit"]
            )
            let dlResult = try await DownloadEngineService.shared.downloadFile(
                dlReq,
                onTaskRegistered: { kind, gid in
                    Task { @MainActor in
                        DownloadWorkbenchController.shared.registerExternalTaskEngine(
                            taskID: dlTaskID,
                            engineKind: kind,
                            aria2GID: gid
                        )
                    }
                },
                onVerifying: {
                    Task { @MainActor in
                        DownloadWorkbenchController.shared.markExternalTaskVerifying(taskID: dlTaskID)
                    }
                },
                onProgress: { badge, done, total, bitfield, numPieces in
                    progress(0.20 + 0.45 * min(1.0, max(0.0, badge.progress)))
                    Task { @MainActor in
                        DownloadWorkbenchController.shared.updateExternalTaskProgress(
                            taskID: dlTaskID,
                            badge: badge,
                            completed: done,
                            total: total,
                            bitfield: bitfield,
                            numPieces: numPieces
                        )
                    }
                }
            )
            guard dlResult.bytesWritten > 0 else {
                throw ArchiveEngineError.engineInstallFailed(L("下载文件为空"))
            }
            if let expectedSHA, dlResult.verifiedSHA256 == nil {
                let actualHex = try await DownloadEngineService.computeSHA256(of: tarballURL)
                guard actualHex == expectedSHA else {
                    throw ArchiveEngineError.engineInstallFailed(L("安装包 SHA-256 校验失败"))
                }
            }
            await MainActor.run {
                DownloadWorkbenchController.shared.finishExternalTask(taskID: dlTaskID, result: dlResult)
            }
        } catch let engineErr as DownloadEngineError {
            await MainActor.run {
                DownloadWorkbenchController.shared.failExternalTask(taskID: dlTaskID, error: engineErr, cancelled: false)
            }
            if case .checksumMismatch = engineErr {
                throw ArchiveEngineError.engineInstallFailed(L("安装包 SHA-256 校验失败"))
            }
            throw ArchiveEngineError.engineInstallFailed(engineErr.localizedDescription)
        } catch {
            let cancelled = (error is CancellationError) || Task.isCancelled
            await MainActor.run {
                DownloadWorkbenchController.shared.failExternalTask(taskID: dlTaskID, error: error, cancelled: cancelled)
            }
            throw ArchiveEngineError.engineInstallFailed(error.localizedDescription)
        }

        progress(0.65)

        let extractRes = try await runSimpleProcess(
            executablePath: "/usr/bin/tar",
            arguments: ["-xf", tarballURL.path, "-C", tempDir.path, "7zz"],
            timeoutSeconds: 30
        )
        guard extractRes.exitCode == 0 else {
            throw ArchiveEngineError.engineInstallFailed(extractRes.stderr)
        }

        let extractedBinary = tempDir.appendingPathComponent("7zz", isDirectory: false)
        guard FileManager.default.fileExists(atPath: extractedBinary.path) else {
            throw ArchiveEngineError.engineInstallFailed(L("解包后未找到 7zz 可执行文件"))
        }

        progress(0.85)
        let fm = FileManager.default
        let targetURL = Self.managedBinaryURL()
        let binDir = targetURL.deletingLastPathComponent()
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        let stagedURL = binDir.appendingPathComponent("7zz.tmp-\(UUID().uuidString)", isDirectory: false)
        try fm.copyItem(at: extractedBinary, to: stagedURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagedURL.path)

        if fm.fileExists(atPath: targetURL.path) {
            let backupURL = binDir.appendingPathComponent("7zz.bak-\(UUID().uuidString)", isDirectory: false)
            try fm.moveItem(at: targetURL, to: backupURL)
            do {
                try fm.moveItem(at: stagedURL, to: targetURL)
                try? fm.removeItem(at: backupURL)
            } catch {
                try? fm.removeItem(at: targetURL)
                try? fm.moveItem(at: backupURL, to: targetURL)
                throw error
            }
        } else {
            try fm.moveItem(at: stagedURL, to: targetURL)
        }

        _ = try? await runSimpleProcess(
            executablePath: "/usr/bin/xattr",
            arguments: ["-d", "com.apple.quarantine", targetURL.path],
            timeoutSeconds: 5
        )

        progress(1.0)
        return await probe(customPath: "")
    }

    // MARK: - Path Security & Parsers

    static func sanitizeArchiveRelativePath(_ rawPath: String) -> String? {
        guard !rawPath.contains("\0") else { return nil }
        var normalized = rawPath
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        if normalized.hasPrefix("/") {
            return nil
        }
        // 拦截 Windows 盘符绝对路径（如 C:/foo）
        if let firstSlash = normalized.firstIndex(of: "/"),
           normalized[..<firstSlash].contains(":") {
            return nil
        } else if normalized.count >= 2, normalized[normalized.index(after: normalized.startIndex)] == ":" {
            return nil
        }
        while normalized.hasPrefix("./") {
            normalized.removeFirst(2)
        }
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        guard !normalized.isEmpty, normalized != "." else { return nil }

        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
        var cleaned: [String] = []
        cleaned.reserveCapacity(parts.count)
        for part in parts {
            if part.isEmpty || part == "." {
                continue
            }
            if part == ".." {
                return nil
            }
            cleaned.append(String(part))
        }
        guard !cleaned.isEmpty else { return nil }
        return cleaned.joined(separator: "/")
    }

    static func parseTechnicalListing(_ output: String) -> [ArchiveEntry] {
        (try? parseTechnicalListingInternal(output, throwOnUnsafePath: false)) ?? []
    }

    static func validateTechnicalListing(_ output: String) throws -> [ArchiveEntry] {
        try parseTechnicalListingInternal(output, throwOnUnsafePath: true)
    }

    private static func parseTechnicalListingInternal(
        _ output: String,
        throwOnUnsafePath: Bool
    ) throws -> [ArchiveEntry] {
        let lines = output.components(separatedBy: .newlines)
        let startIndex: Int
        if let marker = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "----------" }) {
            startIndex = marker + 1
        } else {
            startIndex = 0
        }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var entries: [ArchiveEntry] = []
        var block: [String: String] = [:]

        func flushBlock() throws {
            guard !block.isEmpty else { return }
            defer { block.removeAll(keepingCapacity: true) }

            if block["Type"] != nil && block["Physical Size"] != nil && block["Folder"] == nil {
                return
            }

            guard let rawPath = block["Path"] else { return }
            guard let safePath = sanitizeArchiveRelativePath(rawPath) else {
                if throwOnUnsafePath {
                    throw ArchiveEngineError.unsafeArchiveEntryPath(rawPath)
                }
                return
            }

            let size = Int64(block["Size"] ?? "") ?? 0
            let packed = Int64(block["Packed Size"] ?? "") ?? size
            let folderFlag = (block["Folder"] ?? "").trimmingCharacters(in: .whitespaces)
            let attrs = (block["Attributes"] ?? "").trimmingCharacters(in: .whitespaces)
            let isDir = folderFlag == "+" || attrs.hasPrefix("D")
            let isEncrypted = (block["Encrypted"] ?? "").trimmingCharacters(in: .whitespaces) == "+"
            let crc = block["CRC"].flatMap { $0.isEmpty ? nil : $0 }
            let method = block["Method"].flatMap { $0.isEmpty ? nil : $0 }

            var modifiedAt: Date?
            if let modRaw = block["Modified"], !modRaw.isEmpty {
                let basePart = String(modRaw.prefix(19))
                modifiedAt = dateFormatter.date(from: basePart)
            }

            entries.append(ArchiveEntry(
                path: safePath,
                uncompressedSize: size,
                compressedSize: packed,
                modifiedAt: modifiedAt,
                isDirectory: isDir,
                isEncrypted: isEncrypted,
                crc: crc,
                method: method
            ))
        }

        for line in lines[startIndex...] {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                try flushBlock()
                continue
            }
            guard let eqRange = line.range(of: " = ") else { continue }
            let key = String(line[..<eqRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let val = String(line[eqRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            block[key] = val
        }
        try flushBlock()

        return entries
    }

    static func parseProgressLine(_ line: String) -> (percent: Double?, currentFile: String?) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil) }

        guard let percentRange = trimmed.range(of: #"\b\d{1,3}%"#, options: .regularExpression) else {
            return (nil, nil)
        }
        let numStr = trimmed[percentRange].dropLast()
        guard let pct = Int(numStr) else { return (nil, nil) }
        let clamped = min(max(Double(pct) / 100.0, 0.0), 1.0)

        let suffix = trimmed[percentRange.upperBound...].trimmingCharacters(in: .whitespaces)
        if let dashRange = suffix.range(of: " - ") {
            let file = String(suffix[dashRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            return (clamped, file.isEmpty ? nil : file)
        }
        return (clamped, nil)
    }

    static func classifyError(
        stderr: String,
        exitCode: Int32,
        attemptedPassword: Bool = false
    ) -> ArchiveEngineError {
        let lower = stderr.lowercased()
        let mentionsEncryptedArchive = lower.contains("can't open encrypted archive")
            || lower.contains("enter password")
        let mentionsWrongPassword = lower.contains("wrong password")
            || lower.contains("data error in encrypted file")
        if mentionsEncryptedArchive {
            return attemptedPassword ? .wrongPassword : .passwordRequired
        }
        if mentionsWrongPassword {
            return .wrongPassword
        }
        return .processFailed(exitCode: exitCode, detail: stderr)
    }

    private static func safeRelativeArgument(_ relativePath: String) -> String {
        relativePath.hasPrefix("-") ? "./\(relativePath)" : relativePath
    }

    // MARK: - Archive Operations

    func listEntries(
        enginePath: String,
        archiveURL: URL,
        format: ArchiveFormat,
        password: String?,
        strictPathValidation: Bool = false
    ) async throws -> [ArchiveEntry] {
        if format.isDiskImage || archiveURL.pathExtension.lowercased() == "dmg" {
            throw ArchiveEngineError.unsupportedOperation(L("DMG 磁盘镜像由系统原生 hdiutil 处理，不支持使用 7zz。"))
        }
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            throw ArchiveEngineError.invalidArchivePath
        }
        let hasPassword = !(password ?? "").isEmpty
        let pwdArg = "-p\(password ?? "")"

        if format.isCompoundTar {
            return try await listCompoundTarEntries(
                enginePath: enginePath,
                archiveURL: archiveURL,
                pwdArg: pwdArg,
                hasPassword: hasPassword,
                strictPathValidation: strictPathValidation
            )
        }

        let res = try await runSimpleProcess(
            executablePath: enginePath,
            arguments: ["l", "-slt", "-sccUTF-8", pwdArg, "-y", archiveURL.path],
            timeoutSeconds: 120
        )
        if res.exitCode != 0 {
            throw Self.classifyError(
                stderr: res.stderr + "\n" + res.stdout,
                exitCode: res.exitCode,
                attemptedPassword: hasPassword
            )
        }
        return strictPathValidation
            ? try Self.validateTechnicalListing(res.stdout)
            : Self.parseTechnicalListing(res.stdout)
    }

    private func listCompoundTarEntries(
        enginePath: String,
        archiveURL: URL,
        pwdArg: String,
        hasPassword: Bool,
        strictPathValidation: Bool,
        taskID: UUID = UUID()
    ) async throws -> [ArchiveEntry] {
        let output: String = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let pipe = Pipe()
                let p1Err = Pipe()
                let p2Out = Pipe()
                let p2Err = Pipe()

                let p1 = Process()
                p1.executableURL = URL(fileURLWithPath: enginePath)
                p1.arguments = ["x", "-so", pwdArg, "-y", archiveURL.path]
                p1.standardOutput = pipe
                p1.standardError = p1Err

                let p2 = Process()
                p2.executableURL = URL(fileURLWithPath: enginePath)
                p2.arguments = ["l", "-si", "-ttar", "-slt", "-sccUTF-8", "-y"]
                p2.standardInput = pipe
                p2.standardOutput = p2Out
                p2.standardError = p2Err

                let lock = NSLock()
                var timedOut = false
                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + 120)
                timer.setEventHandler {
                    lock.lock()
                    timedOut = true
                    lock.unlock()
                    if p1.isRunning { p1.terminate() }
                    if p2.isRunning { p2.terminate() }
                }

                self?.activeProcesses.update { $0[taskID] = [p1, p2] }
                do {
                    try p1.run()
                } catch {
                    timer.cancel()
                    self?.activeProcesses.update { _ = $0.removeValue(forKey: taskID) }
                    continuation.resume(throwing: error)
                    return
                }
                do {
                    try p2.run()
                    try? pipe.fileHandleForWriting.close()
                    timer.resume()
                } catch {
                    timer.cancel()
                    if p1.isRunning { p1.terminate() }
                    self?.activeProcesses.update { _ = $0.removeValue(forKey: taskID) }
                    continuation.resume(throwing: error)
                    return
                }

                let drainGroup = DispatchGroup()
                var p2StdoutData = Data()
                var p1StderrData = Data()
                var p2StderrData = Data()

                drainGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    p2StdoutData = p2Out.fileHandleForReading.readDataToEndOfFile()
                    drainGroup.leave()
                }
                drainGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    p1StderrData = p1Err.fileHandleForReading.readDataToEndOfFile()
                    drainGroup.leave()
                }
                drainGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    p2StderrData = p2Err.fileHandleForReading.readDataToEndOfFile()
                    drainGroup.leave()
                }

                p1.waitUntilExit()
                p2.waitUntilExit()
                drainGroup.wait()
                timer.cancel()
                self?.activeProcesses.update { _ = $0.removeValue(forKey: taskID) }

                lock.lock()
                let didTimeout = timedOut
                lock.unlock()
                if didTimeout {
                    continuation.resume(throwing: ArchiveEngineError.processFailed(exitCode: -1, detail: L("执行超时")))
                    return
                }
                if p1.terminationReason == .uncaughtSignal || p2.terminationReason == .uncaughtSignal {
                    continuation.resume(throwing: ArchiveEngineError.cancelled)
                    return
                }

                if p1.terminationStatus != 0 || p2.terminationStatus != 0 {
                    let msg = (String(data: p1StderrData, encoding: .utf8) ?? "")
                        + "\n"
                        + (String(data: p2StderrData, encoding: .utf8) ?? "")
                    let err = Self.classifyError(
                        stderr: msg,
                        exitCode: p1.terminationStatus != 0 ? p1.terminationStatus : p2.terminationStatus,
                        attemptedPassword: hasPassword
                    )
                    continuation.resume(throwing: err)
                    return
                }

                continuation.resume(returning: String(data: p2StdoutData, encoding: .utf8) ?? "")
            }
        }

        return strictPathValidation
            ? try Self.validateTechnicalListing(output)
            : Self.parseTechnicalListing(output)
    }

    func extract(
        enginePath: String,
        archiveURL: URL,
        format: ArchiveFormat,
        entries: [String]?,
        destinationDir: URL,
        flatten: Bool = false,
        password: String?,
        alreadyValidated: Bool = false,
        taskID: UUID = UUID(),
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws {
        if format.isDiskImage || archiveURL.pathExtension.lowercased() == "dmg" {
            throw ArchiveEngineError.unsupportedOperation(L("DMG 磁盘镜像由系统原生 hdiutil 处理，不支持使用 7zz。"))
        }
        guard FileManager.default.fileExists(atPath: archiveURL.path) else {
            throw ArchiveEngineError.invalidArchivePath
        }
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        if let entries {
            for path in entries where Self.sanitizeArchiveRelativePath(path) == nil {
                throw ArchiveEngineError.unsafeArchiveEntryPath(path)
            }
        }
        if !alreadyValidated {
            _ = try await listEntries(
                enginePath: enginePath,
                archiveURL: archiveURL,
                format: format,
                password: password,
                strictPathValidation: true
            )
        }

        let hasPassword = !(password ?? "").isEmpty
        let pwdArg = "-p\(password ?? "")"
        if format.isCompoundTar {
            try await extractCompoundTar(
                enginePath: enginePath,
                archiveURL: archiveURL,
                entries: entries,
                destinationDir: destinationDir,
                flatten: flatten,
                pwdArg: pwdArg,
                hasPassword: hasPassword,
                taskID: taskID,
                onProgress: onProgress
            )
            return
        }

        var args = [flatten ? "e" : "x", "-y", "-bsp1", "-sccUTF-8", pwdArg, "-o\(destinationDir.path)", archiveURL.path]
        var tempListURL: URL?
        if let entries, !entries.isEmpty {
            let listURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("prismkit-extract-\(UUID().uuidString).txt")
            try entries.joined(separator: "\n").write(to: listURL, atomically: true, encoding: .utf8)
            tempListURL = listURL
            args.append("@\(listURL.path)")
        }
        defer {
            if let tempListURL {
                try? FileManager.default.removeItem(at: tempListURL)
            }
        }

        let res = try await runStreamingProcess(
            executablePath: enginePath,
            arguments: args,
            taskID: taskID,
            onProgress: onProgress
        )
        if res.exitCode != 0 {
            throw Self.classifyError(
                stderr: res.stderr + "\n" + res.stdout,
                exitCode: res.exitCode,
                attemptedPassword: hasPassword
            )
        }
    }

    private func extractCompoundTar(
        enginePath: String,
        archiveURL: URL,
        entries: [String]?,
        destinationDir: URL,
        flatten: Bool,
        pwdArg: String,
        hasPassword: Bool,
        taskID: UUID,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKit-tar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        onProgress(0.1, archiveURL.lastPathComponent)
        let stage1 = try await runStreamingProcess(
            executablePath: enginePath,
            arguments: ["x", "-y", "-bsp1", pwdArg, "-o\(tempDir.path)", archiveURL.path],
            taskID: taskID,
            onProgress: { pct, file in onProgress(pct * 0.5, file) }
        )
        if stage1.exitCode != 0 {
            throw Self.classifyError(
                stderr: stage1.stderr + "\n" + stage1.stdout,
                exitCode: stage1.exitCode,
                attemptedPassword: hasPassword
            )
        }

        let tarFiles = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
        guard let innerTar = tarFiles.first else {
            throw ArchiveEngineError.processFailed(exitCode: 1, detail: L("复合压缩包未解出内层 tar 数据"))
        }

        var args = [flatten ? "e" : "x", "-y", "-bsp1", "-sccUTF-8", "-o\(destinationDir.path)", innerTar.path]
        var tempListURL: URL?
        if let entries, !entries.isEmpty {
            let listURL = tempDir.appendingPathComponent("entries.txt")
            try entries.joined(separator: "\n").write(to: listURL, atomically: true, encoding: .utf8)
            tempListURL = listURL
            args.append("@\(listURL.path)")
        }
        defer {
            if let tempListURL {
                try? FileManager.default.removeItem(at: tempListURL)
            }
        }

        let stage2 = try await runStreamingProcess(
            executablePath: enginePath,
            arguments: args,
            taskID: taskID,
            onProgress: { pct, file in onProgress(0.5 + pct * 0.5, file) }
        )
        if stage2.exitCode != 0 {
            throw Self.classifyError(
                stderr: stage2.stderr + "\n" + stage2.stdout,
                exitCode: stage2.exitCode,
                attemptedPassword: hasPassword
            )
        }
    }

    func testArchive(
        enginePath: String,
        archiveURL: URL,
        password: String?,
        taskID: UUID = UUID(),
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws {
        if archiveURL.pathExtension.lowercased() == "dmg" {
            throw ArchiveEngineError.unsupportedOperation(L("DMG 磁盘镜像由系统原生 hdiutil 处理，不支持使用 7zz。"))
        }
        let hasPassword = !(password ?? "").isEmpty
        let pwdArg = "-p\(password ?? "")"
        let res = try await runStreamingProcess(
            executablePath: enginePath,
            arguments: ["t", "-y", "-bsp1", "-sccUTF-8", pwdArg, archiveURL.path],
            taskID: taskID,
            onProgress: onProgress
        )
        if res.exitCode != 0 {
            throw Self.classifyError(
                stderr: res.stderr + "\n" + res.stdout,
                exitCode: res.exitCode,
                attemptedPassword: hasPassword
            )
        }
    }

    func createArchive(
        enginePath: String,
        archiveURL: URL,
        format: ArchiveFormat,
        workingDirectory: URL,
        relativeInputs: [String],
        compression: ArchiveCompressionLevel,
        password: String?,
        encryptHeaders: Bool,
        splitSize: String?,
        excludePatterns: [String],
        taskID: UUID = UUID(),
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws {
        if format.isDiskImage || archiveURL.pathExtension.lowercased() == "dmg" {
            throw ArchiveEngineError.unsupportedOperation(L("DMG 磁盘镜像由系统原生 hdiutil 处理，不支持使用 7zz。"))
        }
        let safeInputs = relativeInputs.map(Self.safeRelativeArgument)
        if format.isCompoundTar {
            try await createCompoundTarArchive(
                enginePath: enginePath,
                archiveURL: archiveURL,
                format: format,
                workingDirectory: workingDirectory,
                relativeInputs: safeInputs,
                compression: compression,
                excludePatterns: excludePatterns,
                taskID: taskID,
                onProgress: onProgress
            )
            return
        }

        var args = ["a", "-t\(format.sevenZipTypeFlag)", "-y", "-bsp1", "-sccUTF-8", compression.sevenZipArgument]
        let pwd = password ?? ""
        if !pwd.isEmpty && format.supportsEncryption {
            args.append("-p\(pwd)")
            if format == .zip {
                args.append("-mem=AES256")
            } else if format.supportsHeaderEncryption && encryptHeaders {
                args.append("-mhe=on")
            }
        }
        if let split = splitSize?.trimmingCharacters(in: .whitespacesAndNewlines),
           !split.isEmpty,
           format.supportsSplitVolumes {
            args.append("-v\(split)")
        }
        for pattern in excludePatterns {
            args.append("-xr!\(pattern)")
        }
        args.append(archiveURL.path)
        args.append(contentsOf: safeInputs)

        let res = try await runStreamingProcess(
            executablePath: enginePath,
            arguments: args,
            currentDirectory: workingDirectory,
            taskID: taskID,
            onProgress: onProgress
        )
        if res.exitCode != 0 {
            throw Self.classifyError(
                stderr: res.stderr + "\n" + res.stdout,
                exitCode: res.exitCode,
                attemptedPassword: !pwd.isEmpty
            )
        }
    }

    private func createCompoundTarArchive(
        enginePath: String,
        archiveURL: URL,
        format: ArchiveFormat,
        workingDirectory: URL,
        relativeInputs: [String],
        compression: ArchiveCompressionLevel,
        excludePatterns: [String],
        taskID: UUID,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismKit-pack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tarName = ArchiveFormat.archiveBaseName(for: archiveURL) + ".tar"
        let tempTarURL = tempDir.appendingPathComponent(tarName, isDirectory: false)

        var tarArgs = ["a", "-ttar", "-y", "-bsp1", "-sccUTF-8"]
        for pattern in excludePatterns {
            tarArgs.append("-xr!\(pattern)")
        }
        tarArgs.append(tempTarURL.path)
        tarArgs.append(contentsOf: relativeInputs)

        let step1 = try await runStreamingProcess(
            executablePath: enginePath,
            arguments: tarArgs,
            currentDirectory: workingDirectory,
            taskID: taskID,
            onProgress: { pct, file in onProgress(pct * 0.45, file) }
        )
        if step1.exitCode != 0 {
            throw Self.classifyError(stderr: step1.stderr + "\n" + step1.stdout, exitCode: step1.exitCode)
        }

        let step2 = try await runStreamingProcess(
            executablePath: enginePath,
            arguments: ["a", "-t\(format.sevenZipTypeFlag)", "-y", "-bsp1", compression.sevenZipArgument, archiveURL.path, Self.safeRelativeArgument(tempTarURL.lastPathComponent)],
            currentDirectory: tempDir,
            taskID: taskID,
            onProgress: { pct, file in onProgress(0.45 + pct * 0.55, file) }
        )
        if step2.exitCode != 0 {
            throw Self.classifyError(stderr: step2.stderr + "\n" + step2.stdout, exitCode: step2.exitCode)
        }
    }

    func updateArchiveInPlace(
        enginePath: String,
        archiveURL: URL,
        workingAdditionsDir: URL?,
        additionRelativeInputs: [String],
        entriesToDelete: [String],
        renames: [(from: String, to: String)],
        password: String?,
        excludePatterns: [String],
        taskID: UUID = UUID(),
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws {
        let hasPassword = !(password ?? "").isEmpty
        let pwdArg = "-p\(password ?? "")"
        let totalSteps = (entriesToDelete.isEmpty ? 0 : 1) + (renames.isEmpty ? 0 : 1) + (additionRelativeInputs.isEmpty ? 0 : 1)
        guard totalSteps > 0 else { return }
        var stepIndex = 0

        if !entriesToDelete.isEmpty {
            let listURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("prismkit-del-\(UUID().uuidString).txt")
            try entriesToDelete.joined(separator: "\n").write(to: listURL, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: listURL) }

            let baseProgress = Double(stepIndex) / Double(totalSteps)
            let span = 1.0 / Double(totalSteps)
            let res = try await runStreamingProcess(
                executablePath: enginePath,
                arguments: ["d", "-y", "-bsp1", "-sccUTF-8", pwdArg, archiveURL.path, "@\(listURL.path)"],
                taskID: taskID,
                onProgress: { pct, file in onProgress(baseProgress + pct * span, file) }
            )
            if res.exitCode != 0 {
                throw Self.classifyError(stderr: res.stderr + "\n" + res.stdout, exitCode: res.exitCode, attemptedPassword: hasPassword)
            }
            stepIndex += 1
        }

        if !renames.isEmpty {
            var args = ["rn", "-y", "-bsp1", "-sccUTF-8", pwdArg, archiveURL.path]
            for pair in renames {
                args.append(pair.from)
                args.append(pair.to)
            }
            let baseProgress = Double(stepIndex) / Double(totalSteps)
            let span = 1.0 / Double(totalSteps)
            let res = try await runStreamingProcess(
                executablePath: enginePath,
                arguments: args,
                taskID: taskID,
                onProgress: { pct, file in onProgress(baseProgress + pct * span, file) }
            )
            if res.exitCode != 0 {
                throw Self.classifyError(stderr: res.stderr + "\n" + res.stdout, exitCode: res.exitCode, attemptedPassword: hasPassword)
            }
            stepIndex += 1
        }

        if !additionRelativeInputs.isEmpty, let workingAdditionsDir {
            var args = ["a", "-y", "-bsp1", "-sccUTF-8", pwdArg]
            for pattern in excludePatterns {
                args.append("-xr!\(pattern)")
            }
            args.append(archiveURL.path)
            args.append(contentsOf: additionRelativeInputs.map(Self.safeRelativeArgument))
            let baseProgress = Double(stepIndex) / Double(totalSteps)
            let span = 1.0 / Double(totalSteps)
            let res = try await runStreamingProcess(
                executablePath: enginePath,
                arguments: args,
                currentDirectory: workingAdditionsDir,
                taskID: taskID,
                onProgress: { pct, file in onProgress(baseProgress + pct * span, file) }
            )
            if res.exitCode != 0 {
                throw Self.classifyError(stderr: res.stderr + "\n" + res.stdout, exitCode: res.exitCode, attemptedPassword: hasPassword)
            }
        }
    }

    func cancelTask(_ taskID: UUID) {
        let procs = activeProcesses.withLock { $0[taskID] } ?? []
        guard !procs.isEmpty else { return }
        for proc in procs where proc.isRunning {
            proc.terminate()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
            for proc in procs where proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
    }

    func cancelAll() {
        let allRunning = activeProcesses.withLock { Array($0.values).flatMap { $0 } }
        for proc in allRunning where proc.isRunning {
            proc.terminate()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
            for proc in allRunning where proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
    }

    // MARK: - Process Runners

    private struct ProcessOutput {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private func runSimpleProcess(
        executablePath: String,
        arguments: [String],
        currentDirectory: URL? = nil,
        timeoutSeconds: TimeInterval
    ) async throws -> ProcessOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executablePath)
                proc.arguments = arguments
                if let currentDirectory {
                    proc.currentDirectoryURL = currentDirectory
                }

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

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
                }

                do {
                    try proc.run()
                    timer.resume()
                } catch {
                    timer.cancel()
                    continuation.resume(throwing: error)
                    return
                }

                let drainGroup = DispatchGroup()
                var stdoutData = Data()
                var stderrData = Data()
                drainGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    drainGroup.leave()
                }
                drainGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    drainGroup.leave()
                }

                proc.waitUntilExit()
                drainGroup.wait()
                timer.cancel()

                lock.lock()
                let didTimeout = timedOut
                lock.unlock()
                if didTimeout {
                    continuation.resume(throwing: ArchiveEngineError.processFailed(exitCode: -1, detail: L("执行超时")))
                    return
                }

                continuation.resume(returning: ProcessOutput(
                    exitCode: proc.terminationStatus,
                    stdout: String(data: stdoutData, encoding: .utf8) ?? "",
                    stderr: String(data: stderrData, encoding: .utf8) ?? ""
                ))
            }
        }
    }

    private func runStreamingProcess(
        executablePath: String,
        arguments: [String],
        currentDirectory: URL? = nil,
        taskID: UUID,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> ProcessOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executablePath)
                proc.arguments = arguments
                if let currentDirectory {
                    proc.currentDirectoryURL = currentDirectory
                }

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                proc.standardOutput = stdoutPipe
                proc.standardError = stderrPipe

                let accLock = NSLock()
                var stdoutBuf = Data()
                var stderrBuf = Data()
                var lineBuffer = Data()
                var lastEmitUptime: TimeInterval = 0
                var lastEmittedPct: Double = -1

                func emitThrottled(_ pct: Double, _ file: String?) {
                    let now = ProcessInfo.processInfo.systemUptime
                    let isFinal = pct >= 1.0
                    let delta = abs(pct - lastEmittedPct)
                    if isFinal || (delta >= 0.01 && now - lastEmitUptime >= 0.05) {
                        lastEmitUptime = now
                        lastEmittedPct = pct
                        onProgress(pct, file)
                    }
                }

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else { return }
                    accLock.lock()
                    stdoutBuf.append(chunk)
                    lineBuffer.append(chunk)
                    while let sepIdx = lineBuffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                        let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<sepIdx)
                        lineBuffer.removeSubrange(lineBuffer.startIndex...sepIdx)
                        if let line = String(data: lineData, encoding: .utf8) {
                            let parsed = Self.parseProgressLine(line)
                            if let pct = parsed.percent {
                                emitThrottled(pct, parsed.currentFile)
                            }
                        }
                    }
                    accLock.unlock()
                }

                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else { return }
                    accLock.lock()
                    stderrBuf.append(chunk)
                    accLock.unlock()
                }

                self?.activeProcesses.update { $0[taskID] = [proc] }
                do {
                    try proc.run()
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    self?.activeProcesses.update { _ = $0.removeValue(forKey: taskID) }
                    continuation.resume(throwing: error)
                    return
                }

                proc.waitUntilExit()
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                self?.activeProcesses.update { _ = $0.removeValue(forKey: taskID) }

                let remOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let remErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                accLock.lock()
                stdoutBuf.append(remOut)
                stderrBuf.append(remErr)
                let finalOut = String(data: stdoutBuf, encoding: .utf8) ?? ""
                let finalErr = String(data: stderrBuf, encoding: .utf8) ?? ""
                accLock.unlock()

                if proc.terminationReason == .uncaughtSignal {
                    continuation.resume(throwing: ArchiveEngineError.cancelled)
                    return
                }

                continuation.resume(returning: ProcessOutput(
                    exitCode: proc.terminationStatus,
                    stdout: finalOut,
                    stderr: finalErr
                ))
            }
        }
    }
}
