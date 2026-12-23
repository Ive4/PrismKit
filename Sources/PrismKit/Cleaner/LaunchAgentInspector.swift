// SPDX-License-Identifier: MIT

import Darwin
import Foundation

struct LaunchAgentInspector: Sendable {
    enum InspectorError: LocalizedError {
        case protectedSystemItem
        case cannotEnableOrphan
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .protectedSystemItem:
                return L("受保护的 Apple 系统守护进程，拒绝修改")
            case .cannotEnableOrphan:
                return L("该孤儿启动项的可执行文件已不存在，请直接移入废纸篓")
            case .commandFailed(let detail):
                return detail
            }
        }
    }

    let executor: any SystemCommandExecuting
    let homeDirectory: URL
    let userAgentsDir: URL
    let systemAgentsDir: URL
    let systemDaemonsDir: URL
    let currentUID: uid_t

    init(
        executor: any SystemCommandExecuting = LiveSystemCommandExecutor(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        userAgentsDir: URL? = nil,
        systemAgentsDir: URL = URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true),
        systemDaemonsDir: URL = URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true),
        currentUID: uid_t = Darwin.getuid()
    ) {
        self.executor = executor
        self.homeDirectory = homeDirectory
        self.userAgentsDir = userAgentsDir ?? homeDirectory.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        self.systemAgentsDir = systemAgentsDir
        self.systemDaemonsDir = systemDaemonsDir
        self.currentUID = currentUID
    }

    // MARK: - 绝对安全过滤

    static func isProtectedSystemItem(plistPath: String, label: String?) -> Bool {
        let stdPath = CleanerByteCalculator.standardizedPath(plistPath)
        if stdPath == "/System/Library" || stdPath.hasPrefix("/System/Library/") {
            return true
        }
        let fileName = (stdPath as NSString).lastPathComponent.lowercased()
        if fileName.hasPrefix("com.apple.") {
            return true
        }
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           label.hasPrefix("com.apple.")
        {
            return true
        }
        return false
    }

    // MARK: - 扫描与元数据合并

    func scan() async -> [LaunchAgentItem] {
        async let launchctlListOutput = executor.run(
            executable: "/bin/launchctl",
            arguments: ["list"],
            timeoutSeconds: 10
        )
        async let disabledUserOutput = executor.run(
            executable: "/bin/launchctl",
            arguments: ["print-disabled", "gui/\(currentUID)"],
            timeoutSeconds: 10
        )
        async let disabledSystemOutput = executor.run(
            executable: "/bin/launchctl",
            arguments: ["print-disabled", "system"],
            timeoutSeconds: 10
        )
        async let psOutput = executor.run(
            executable: "/bin/ps",
            arguments: ["-axo", "pid=,rss="],
            timeoutSeconds: 10
        )

        let runtimeByLabel = await Self.parseLaunchctlList(launchctlListOutput.stdout)
        let disabledUser = await Self.parseDisabledLabels(disabledUserOutput.stdout)
        let disabledSystem = await Self.parseDisabledLabels(disabledSystemOutput.stdout)
        let rssByPID = await Self.parseProcessRSS(psOutput.stdout)

        let sources: [(URL, LaunchAgentScope)] = [
            (userAgentsDir, .userAgent),
            (systemAgentsDir, .systemAgent),
            (systemDaemonsDir, .systemDaemon),
        ]

        let fm = FileManager.default
        var items: [LaunchAgentItem] = []

        for (dirURL, scope) in sources {
            let stdDir = CleanerByteCalculator.standardizedPath(dirURL.path)
            if Self.isProtectedSystemItem(plistPath: stdDir, label: nil) {
                continue
            }
            guard let files = try? fm.contentsOfDirectory(atPath: stdDir) else { continue }
            for file in files.sorted() where file.lowercased().hasSuffix(".plist") {
                let fullPath = (stdDir as NSString).appendingPathComponent(file)
                if Self.isProtectedSystemItem(plistPath: fullPath, label: nil) {
                    continue
                }
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)),
                      let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
                else { continue }

                let fallbackLabel = (file as NSString).deletingPathExtension
                let rawLabel = (dict["Label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = (rawLabel?.isEmpty == false) ? rawLabel! : fallbackLabel

                if Self.isProtectedSystemItem(plistPath: fullPath, label: label) {
                    continue
                }

                let executablePath = Self.extractExecutablePath(from: dict, homeDirectory: homeDirectory)
                let executableExists = executablePath.map { Self.executableExistsOnDisk($0, fileManager: fm) } ?? true
                let isOrphan = (executablePath != nil && !executableExists)

                let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? false
                let keepAlive: Bool = {
                    if let flag = dict["KeepAlive"] as? Bool { return flag }
                    if let sub = dict["KeepAlive"] as? [String: Any] { return !sub.isEmpty }
                    return false
                }()
                let plistDisabled = (dict["Disabled"] as? Bool) ?? false
                let overrideDisabled: Bool? = (scope == .userAgent)
                    ? disabledUser[label]
                    : disabledSystem[label]
                let isDisabled = overrideDisabled ?? plistDisabled

                let pid = runtimeByLabel[label]
                let isRunning = pid != nil
                let rssBytes = pid.flatMap { rssByPID[$0] } ?? 0

                items.append(LaunchAgentItem(
                    label: label,
                    plistPath: fullPath,
                    scope: scope,
                    executablePath: executablePath,
                    executableExists: executableExists,
                    isOrphan: isOrphan,
                    runAtLoad: runAtLoad,
                    keepAlive: keepAlive,
                    isDisabled: isDisabled,
                    isRunning: isRunning,
                    pid: pid,
                    rssBytes: rssBytes
                ))
            }
        }

        return items.sorted { lhs, rhs in
            if lhs.isOrphan != rhs.isOrphan { return lhs.isOrphan && !rhs.isOrphan }
            if lhs.isRunning != rhs.isRunning { return lhs.isRunning && !rhs.isRunning }
            return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
        }
    }

    // MARK: - 启停与安全移入废纸篓

    func setEnabled(_ item: LaunchAgentItem, enabled: Bool) async throws {
        if Self.isProtectedSystemItem(plistPath: item.plistPath, label: item.label) {
            throw InspectorError.protectedSystemItem
        }
        if enabled && item.isOrphan {
            throw InspectorError.cannotEnableOrphan
        }

        let quotedPath = LiveSystemCommandExecutor.posixShellQuote(item.plistPath)
        if item.scope == .userAgent {
            let domain = "gui/\(currentUID)"
            if enabled {
                _ = await executor.run(
                    executable: "/bin/launchctl",
                    arguments: ["enable", "\(domain)/\(item.label)"],
                    timeoutSeconds: 10
                )
                let boot = await executor.run(
                    executable: "/bin/launchctl",
                    arguments: ["bootstrap", domain, item.plistPath],
                    timeoutSeconds: 10
                )
                if boot.exitCode != 0 {
                    // 已加载或需要重载时尝试 kickstart，避免无意义失败。
                    let lower = boot.combinedOutput.lowercased()
                    if !lower.contains("already loaded") && !lower.contains("service already") {
                        throw InspectorError.commandFailed(boot.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
            } else {
                _ = await executor.run(
                    executable: "/bin/launchctl",
                    arguments: ["disable", "\(domain)/\(item.label)"],
                    timeoutSeconds: 10
                )
                _ = await executor.run(
                    executable: "/bin/launchctl",
                    arguments: ["bootout", domain, item.plistPath],
                    timeoutSeconds: 10
                )
            }
            return
        }

        let target = LiveSystemCommandExecutor.posixShellQuote("system/\(item.label)")
        let script = enabled
            ? "/bin/launchctl enable \(target) && /bin/launchctl bootstrap system \(quotedPath)"
            : "/bin/launchctl disable \(target) && (/bin/launchctl bootout system \(quotedPath) 2>/dev/null || true)"
        let result = await executor.runPrivilegedBatch(
            shellScript: script,
            prompt: L("需要管理员授权以修改系统后台启动项"),
            timeoutSeconds: 60
        )
        if result.exitCode != 0 {
            throw InspectorError.commandFailed(
                result.isUserCanceled ? L("已取消管理员授权") : result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    func moveToTrash(_ item: LaunchAgentItem) async throws {
        if Self.isProtectedSystemItem(plistPath: item.plistPath, label: item.label) {
            throw InspectorError.protectedSystemItem
        }

        if item.scope == .userAgent {
            let domain = "gui/\(currentUID)"
            _ = await executor.run(
                executable: "/bin/launchctl",
                arguments: ["bootout", domain, item.plistPath],
                timeoutSeconds: 10
            )
            try FileManager.default.trashItem(
                at: URL(fileURLWithPath: item.plistPath),
                resultingItemURL: nil
            )
            return
        }

        let quotedPath = LiveSystemCommandExecutor.posixShellQuote(item.plistPath)
        let baseName = (item.plistPath as NSString).lastPathComponent
        let trashName = "\(baseName)-\(UUID().uuidString.prefix(8)).plist"
        let trashDest = homeDirectory.appendingPathComponent(".Trash/\(trashName)").path
        let quotedDest = LiveSystemCommandExecutor.posixShellQuote(trashDest)
        let script = "/bin/launchctl bootout system \(quotedPath) 2>/dev/null || true; mv -f \(quotedPath) \(quotedDest)"
        let result = await executor.runPrivilegedBatch(
            shellScript: script,
            prompt: L("需要管理员授权以停止并移除系统后台启动项"),
            timeoutSeconds: 60
        )
        if result.exitCode != 0 {
            throw InspectorError.commandFailed(
                result.isUserCanceled ? L("已取消管理员授权") : result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    // MARK: - 解析辅助方法

    static func extractExecutablePath(from plist: [String: Any], homeDirectory: URL) -> String? {
        let raw: String?
        if let program = plist["Program"] as? String, !program.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            raw = program
        } else if let args = plist["ProgramArguments"] as? [String],
                  let first = args.first,
                  !first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            raw = first
        } else {
            raw = nil
        }
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "~" {
            return homeDirectory.path
        }
        if trimmed.hasPrefix("~/") {
            return homeDirectory.appendingPathComponent(String(trimmed.dropFirst(2))).path
        }
        return trimmed
    }

    static func executableExistsOnDisk(_ path: String, fileManager: FileManager = .default) -> Bool {
        if path.hasPrefix("/") {
            return fileManager.fileExists(atPath: path)
        }
        let searchDirs = ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/usr/local/bin", "/opt/homebrew/bin"]
        return searchDirs.contains { dir in
            fileManager.fileExists(atPath: "\(dir)/\(path)")
        }
    }

    static func parseLaunchctlList(_ output: String) -> [String: Int32] {
        var result: [String: Int32] = [:]
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("PID") else { continue }
            let parts = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count == 3 else { continue }
            let pidToken = parts[0]
            let label = String(parts[2])
            if let pid = Int32(pidToken), pid > 0 {
                result[label] = pid
            }
        }
        return result
    }

    static func parseDisabledLabels(_ output: String) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("\""), let arrowRange = line.range(of: "=>") else { continue }
            let labelPart = line[line.index(after: line.startIndex)..<arrowRange.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let valuePart = line[arrowRange.upperBound...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !labelPart.isEmpty else { continue }
            if valuePart.hasPrefix("disabled") || valuePart.hasPrefix("true") {
                result[labelPart] = true
            } else if valuePart.hasPrefix("enabled") || valuePart.hasPrefix("false") {
                result[labelPart] = false
            }
        }
        return result
    }

    static func parseProcessRSS(_ psOutput: String) -> [Int32: Int64] {
        var map: [Int32: Int64] = [:]
        for rawLine in psOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count >= 2,
                  let pid = Int32(parts[0]),
                  let rssKiB = Int64(parts[1])
            else { continue }
            map[pid] = max(0, rssKiB) * 1024
        }
        return map
    }
}
