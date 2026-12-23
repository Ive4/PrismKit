// SPDX-License-Identifier: MIT

import AppKit
import Foundation

struct SystemMaintenanceService: Sendable {
    private static let stepStartPrefix = "===PRISMKIT_STEP_START:"
    private static let stepEndPrefix = "===PRISMKIT_STEP_END:"

    let executor: any SystemCommandExecuting
    let siriService: SiriControlService
    let launchAgentInspector: LaunchAgentInspector
    let aerialWallpaperPath: String
    let systemUpdatesPath: String
    let systemFontsPath: String
    let systemDictionariesPath: String
    let varFoldersPath: String

    init(
        executor: any SystemCommandExecuting = LiveSystemCommandExecutor(),
        siriService: SiriControlService? = nil,
        launchAgentInspector: LaunchAgentInspector? = nil,
        aerialWallpaperPath: String = "/Library/Application Support/com.apple.idleassetsd/Customer",
        systemUpdatesPath: String = "/Library/Updates",
        systemFontsPath: String = "/System/Library/AssetsV2/com_apple_MobileAsset_Font8",
        systemDictionariesPath: String = "/System/Library/AssetsV2/com_apple_MobileAsset_DictionaryServices_dictionary3macOS",
        varFoldersPath: String = "/private/var/folders"
    ) {
        self.executor = executor
        self.siriService = siriService ?? SiriControlService(executor: executor)
        self.launchAgentInspector = launchAgentInspector ?? LaunchAgentInspector(executor: executor)
        self.aerialWallpaperPath = aerialWallpaperPath
        self.systemUpdatesPath = systemUpdatesPath
        self.systemFontsPath = systemFontsPath
        self.systemDictionariesPath = systemDictionariesPath
        self.varFoldersPath = varFoldersPath
    }

    // MARK: - 原生并发全面体检（无需 Mole，目标 < 1.5s）

    func performFullCheckup(
        voiceInputConfig: VoiceInputConfig,
        onStep: (@Sendable (String) -> Void)? = nil
    ) async -> SystemMaintenanceSnapshot {
        onStep?(L("SIP 与 Siri"))
        async let siriTask = siriService.inspect(voiceInputConfig: voiceInputConfig)
        onStep?(L("快照与内存压力"))
        async let cachesTask = inspectCaches()
        async let assetsTask = inspectLargeAssets()
        onStep?(L("第三方启动项"))
        async let agentsTask = launchAgentInspector.scan()

        let (siri, caches, assets, agents) = await (siriTask, cachesTask, assetsTask, agentsTask)
        onStep?(L("AssetsV2 模型"))
        return SystemMaintenanceSnapshot(
            scannedAt: Date(),
            siri: siri,
            caches: caches,
            assets: assets,
            launchAgents: agents
        )
    }

    // MARK: - 板块 2 预检探针

    func inspectCaches() async -> CacheMaintenanceSnapshot {
        async let mdnsTask = executor.run(
            executable: "/usr/bin/pgrep",
            arguments: ["-x", "mDNSResponder"],
            timeoutSeconds: 8
        )
        async let tmTask = executor.run(
            executable: "/usr/bin/tmutil",
            arguments: ["listlocalsnapshots", "/"],
            timeoutSeconds: 10
        )
        async let mdutilTask = executor.run(
            executable: "/usr/bin/mdutil",
            arguments: ["-s", "/"],
            timeoutSeconds: 10
        )
        async let memLevelTask = executor.run(
            executable: "/usr/sbin/sysctl",
            arguments: ["-n", "kern.memorystatus_vm_pressure_level"],
            timeoutSeconds: 8
        )
        async let vmStatTask = executor.run(
            executable: "/usr/bin/vm_stat",
            arguments: [],
            timeoutSeconds: 8
        )
        async let swapTask = executor.run(
            executable: "/usr/sbin/sysctl",
            arguments: ["vm.swapusage"],
            timeoutSeconds: 8
        )
        async let freePctTask = executor.run(
            executable: "/usr/bin/memory_pressure",
            arguments: ["-Q"],
            timeoutSeconds: 8
        )

        let mdnsRes = await mdnsTask
        let tmRes = await tmTask
        let mdutilRes = await mdutilTask
        let memLevelRes = await memLevelTask
        let vmStatRes = await vmStatTask
        let swapRes = await swapTask
        let freePctRes = await freePctTask

        let snapshotDates = tmRes.exitCode == 0 ? Self.parseTimeMachineSnapshots(tmRes.combinedOutput) : []
        let spotlight = Self.parseSpotlightStatus(mdutilRes.combinedOutput)
        let pressure = Self.parseMemoryPressure(
            pressureLevelOutput: memLevelRes.stdout,
            vmStatOutput: vmStatRes.stdout,
            swapUsageOutput: swapRes.stdout,
            freePercentOutput: freePctRes.combinedOutput
        )

        return CacheMaintenanceSnapshot(
            mDNSResponderRunning: mdnsRes.exitCode == 0,
            timeMachineSnapshots: TimeMachineSnapshotInfo(snapshotDates: snapshotDates),
            spotlightStatus: spotlight,
            memoryPressure: pressure
        )
    }

    static func parseTimeMachineSnapshots(_ output: String) -> [String] {
        var dates: [String] = []
        let marker = "com.apple.TimeMachine."
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let range = line.range(of: marker) else { continue }
            var token = String(line[range.upperBound...])
            if let dotIndex = token.firstIndex(of: ".") {
                token = String(token[..<dotIndex])
            }
            let sanitized = token.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789-").inverted)
            if !sanitized.isEmpty && !dates.contains(sanitized) {
                dates.append(sanitized)
            }
        }
        return dates
    }

    static func parseSpotlightStatus(_ output: String) -> SpotlightIndexStatus {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let enabled = lower.contains("indexing enabled") && !lower.contains("disabled")
        return SpotlightIndexStatus(isEnabled: enabled, rawSummary: trimmed)
    }

    static func parseMemoryPressure(
        pressureLevelOutput: String,
        vmStatOutput: String,
        swapUsageOutput: String,
        freePercentOutput: String
    ) -> MemoryPressureSnapshot {
        let levelNum = Int(pressureLevelOutput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
        let level: MaintenanceMemoryPressureLevel
        if levelNum >= 4 {
            level = .critical
        } else if levelNum == 2 {
            level = .warning
        } else {
            level = .normal
        }

        let compressedBytes = parseVMStatCompressedBytes(vmStatOutput)
        let swapUsedBytes = parseSwapUsedBytes(swapUsageOutput)
        let freePercent = parseMemoryPressureFreePercent(freePercentOutput)

        return MemoryPressureSnapshot(
            level: level,
            compressedBytes: compressedBytes,
            swapUsedBytes: swapUsedBytes,
            freePercent: freePercent
        )
    }

    static func parseVMStatCompressedBytes(_ output: String) -> Int64 {
        var pageSize: Int64 = 16_384
        var compressedPages: Int64 = 0
        for rawLine in output.components(separatedBy: .newlines) {
            if let psRange = rawLine.range(of: "page size of ") {
                let tail = rawLine[psRange.upperBound...]
                let digits = tail.prefix(while: { $0.isNumber })
                if let parsed = Int64(digits), parsed > 0 {
                    pageSize = parsed
                }
            }
            if rawLine.contains("Pages occupied by compressor:") {
                let digits = rawLine.filter(\.isNumber)
                if let parsed = Int64(digits), parsed >= 0 {
                    compressedPages = parsed
                }
            }
        }
        return compressedPages * pageSize
    }

    static func parseSwapUsedBytes(_ output: String) -> Int64 {
        guard let usedRange = output.range(of: "used =") else { return 0 }
        let after = output[usedRange.upperBound...].trimmingCharacters(in: .whitespaces)
        let token = after.prefix(while: { !$0.isWhitespace })
        guard let unit = token.last else { return 0 }
        let numberString = String(token.dropLast())
        guard let value = Double(numberString), value >= 0 else { return 0 }
        switch unit.uppercased() {
        case "G": return Int64(value * 1_073_741_824)
        case "M": return Int64(value * 1_048_576)
        case "K": return Int64(value * 1024)
        case "B": return Int64(value)
        default: return 0
        }
    }

    static func parseMemoryPressureFreePercent(_ output: String) -> Int? {
        guard let range = output.range(of: "free percentage:") else { return nil }
        let tail = output[range.upperBound...].trimmingCharacters(in: .whitespaces)
        let digits = tail.prefix(while: { $0.isNumber })
        return Int(digits)
    }

    // MARK: - 板块 3 隐藏系统大资产透视

    func inspectLargeAssets() async -> SystemLargeAssetsSnapshot {
        async let aerialTask = inspectAerialWallpaper()
        async let updatesTask = inspectSystemUpdates()
        async let fontsBytesTask = FastDirectorySizer.directorySize(path: systemFontsPath)
        async let dictsBytesTask = FastDirectorySizer.directorySize(path: systemDictionariesPath)
        async let varFoldersBytesTask = FastDirectorySizer.directorySize(path: varFoldersPath)

        let (aerial, updates, fontsBytes, dictsBytes, varBytes) = await (
            aerialTask,
            updatesTask,
            fontsBytesTask,
            dictsBytesTask,
            varFoldersBytesTask
        )
        let apfs = Self.readAPFSSnapshot(varFoldersPath: varFoldersPath, varFoldersBytes: varBytes)

        return SystemLargeAssetsSnapshot(
            aerialWallpaper: aerial,
            systemUpdates: updates,
            fontsAndDictionaries: SystemFontDictionaryAsset(
                fontsPath: systemFontsPath,
                fontsBytes: fontsBytes,
                dictionariesPath: systemDictionariesPath,
                dictionariesBytes: dictsBytes
            ),
            tempAndAPFS: apfs
        )
    }

    private func inspectAerialWallpaper() async -> AerialWallpaperAsset {
        let fm = FileManager.default
        guard fm.fileExists(atPath: aerialWallpaperPath) else {
            return AerialWallpaperAsset(directoryPath: aerialWallpaperPath, videoCount: 0, bytes: 0)
        }
        var videoCount = 0
        if let enumerator = fm.enumerator(atPath: aerialWallpaperPath) {
            while let rel = enumerator.nextObject() as? String {
                if rel.lowercased().hasSuffix(".mov") {
                    videoCount += 1
                }
            }
        }
        let bytes = await FastDirectorySizer.directorySize(path: aerialWallpaperPath)
        return AerialWallpaperAsset(directoryPath: aerialWallpaperPath, videoCount: videoCount, bytes: bytes)
    }

    private func inspectSystemUpdates() async -> SystemUpdateLeftoverAsset {
        let fm = FileManager.default
        guard fm.fileExists(atPath: systemUpdatesPath) else {
            return SystemUpdateLeftoverAsset(directoryPath: systemUpdatesPath, itemCount: 0, bytes: 0)
        }
        let count = (try? fm.contentsOfDirectory(atPath: systemUpdatesPath))?.count ?? 0
        let bytes = await FastDirectorySizer.directorySize(path: systemUpdatesPath)
        return SystemUpdateLeftoverAsset(directoryPath: systemUpdatesPath, itemCount: count, bytes: bytes)
    }

    private static func readAPFSSnapshot(varFoldersPath: String, varFoldersBytes: Int64) -> TempAndAPFSSnapshot {
        let rootURL = URL(fileURLWithPath: "/", isDirectory: true)
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        let values = try? rootURL.resourceValues(forKeys: keys)
        let total = Int64(values?.volumeTotalCapacity ?? 0)
        let basicAvailable = Int64(max(0, values?.volumeAvailableCapacity ?? 0))
        let importantAvailable = max(basicAvailable, values?.volumeAvailableCapacityForImportantUsage ?? basicAvailable)
        let purgeable = max(0, importantAvailable - basicAvailable)
        let used = max(0, total - importantAvailable)
        let name = values?.volumeName ?? "Macintosh HD"

        return TempAndAPFSSnapshot(
            varFoldersPath: varFoldersPath,
            varFoldersBytes: varFoldersBytes,
            volumeName: name,
            totalBytes: total,
            usedBytes: used,
            purgeableBytes: purgeable,
            availableBytes: basicAvailable
        )
    }

    // MARK: - 严格分层批处理执行（纯免密零弹窗；多项提权合并单次授权）

    private struct PrivilegedStep: Sendable {
        let id: String
        let title: String
        let shellCommand: String
        let preBytes: Int64
        let measureRemainingBytes: (@Sendable () async -> Int64)?
    }

    func executeBatch(
        plan: SystemMaintenanceBatchPlan,
        snapshot: SystemMaintenanceSnapshot,
        onStepStatus: (@Sendable (String, MaintenanceTaskRunStatus, String) -> Void)? = nil,
        onLog: (@Sendable (String) -> Void)? = nil
    ) async -> SystemMaintenanceRunReport {
        var results: [MaintenanceStepResult] = []
        var totalFreed: Int64 = 0
        var totalReclaimedMem: Int64 = 0

        // 阶段 A：纯免密任务（绝不触发管理员密码框）
        let orderedPasswordless = MaintenanceTaskID.passwordlessTasks.filter { plan.selectedCacheIDs.contains($0) }
        for taskID in orderedPasswordless {
            let start = Date()
            onStepStatus?(taskID.rawValue, .running, "")
            onLog?("\n$ \(taskID.commandSummary)\n")
            let outcome = await runPasswordlessTask(taskID)
            let duration = Date().timeIntervalSince(start)
            let status: MaintenanceTaskRunStatus = outcome.exitCode == 0 ? .succeeded : .failed
            let detail = status == .succeeded
                ? ""
                : Self.trimmedFailureMessage(outcome.combinedOutput)
            if !outcome.combinedOutput.isEmpty {
                onLog?(outcome.combinedOutput + "\n")
            }
            onStepStatus?(taskID.rawValue, status, detail)
            results.append(MaintenanceStepResult(
                id: taskID.rawValue,
                title: taskID.title,
                status: status,
                durationSeconds: duration,
                freedBytes: 0,
                reclaimedMemoryBytes: 0,
                detailMessage: detail
            ))
        }

        if plan.includeSiriSilence {
            let start = Date()
            let stepID = "siri.silence"
            let title = L("关闭 Siri 全部开关")
            onStepStatus?(stepID, .running, "")
            onLog?("\n$ defaults write com.apple.assistant.support/Siri/suggestions -> false && killall cfprefsd\n")
            let silenceRes = await siriService.silenceAllSiri()
            let duration = Date().timeIntervalSince(start)
            let status: MaintenanceTaskRunStatus = silenceRes.succeeded ? .succeeded : .failed
            let detail = silenceRes.succeeded
                ? ""
                : L("部分开关写入失败：%ld 项", silenceRes.failedKeys.count)
            onStepStatus?(stepID, status, detail)
            results.append(MaintenanceStepResult(
                id: stepID,
                title: title,
                status: status,
                durationSeconds: duration,
                freedBytes: 0,
                reclaimedMemoryBytes: 0,
                detailMessage: detail
            ))
        }

        if plan.includeSiriUserCache {
            let start = Date()
            let stepID = "siri.userCache"
            let title = L("用户态 Siri 与语音缓存")
            onStepStatus?(stepID, .running, "")
            onLog?("\n# Clear user-space Siri caches\n")
            let cacheRes = await siriService.clearUserCaches()
            let duration = Date().timeIntervalSince(start)
            let status: MaintenanceTaskRunStatus
            let detail: String
            if cacheRes.failures.isEmpty {
                status = .succeeded
                detail = ""
            } else if cacheRes.removedCount > 0 {
                status = .skipped
                detail = L("部分文件未能移除：%ld 项", cacheRes.failures.count)
            } else {
                status = .failed
                detail = L("清理用户态缓存失败：%ld 项", cacheRes.failures.count)
            }
            totalFreed += cacheRes.freedBytes
            onStepStatus?(stepID, status, detail)
            results.append(MaintenanceStepResult(
                id: stepID,
                title: title,
                status: status,
                durationSeconds: duration,
                freedBytes: cacheRes.freedBytes,
                reclaimedMemoryBytes: 0,
                detailMessage: detail
            ))
        }

        if plan.includeSiriProcessTrim {
            let start = Date()
            let stepID = "siri.processTrim"
            let title = L("释放 Siri 空转进程内存")
            onStepStatus?(stepID, .running, "")
            onLog?("\n# SIGTERM recoverable user-UID Siri processes\n")
            let releaseRes = await siriService.releaseIdleProcesses()
            let duration = Date().timeIntervalSince(start)
            totalReclaimedMem += releaseRes.reclaimedBytes
            let detail = L("进程 %ld → %ld · 常驻内存 %@ → %@（已回收 %@）", releaseRes.beforeCount, releaseRes.afterCount, CleanerByteFormatter.format(releaseRes.beforeRSSBytes), CleanerByteFormatter.format(releaseRes.afterRSSBytes), CleanerByteFormatter.format(releaseRes.reclaimedBytes))
            onStepStatus?(stepID, .succeeded, detail)
            results.append(MaintenanceStepResult(
                id: stepID,
                title: title,
                status: .succeeded,
                durationSeconds: duration,
                freedBytes: 0,
                reclaimedMemoryBytes: releaseRes.reclaimedBytes,
                detailMessage: detail
            ))
        }

        // 阶段 B：预检可跳过的项目（避免无意义弹出密码框）
        var privilegedSteps: [PrivilegedStep] = []

        for taskID in MaintenanceTaskID.elevatedTasks where plan.selectedCacheIDs.contains(taskID) {
            if taskID == .timeMachineSnapshots {
                let dates = snapshot.caches.timeMachineSnapshots.snapshotDates
                if dates.isEmpty {
                    let msg = L("当前 0 个快照 · 无需清理")
                    onStepStatus?(taskID.rawValue, .skipped, msg)
                    results.append(MaintenanceStepResult(
                        id: taskID.rawValue,
                        title: taskID.title,
                        status: .skipped,
                        durationSeconds: 0,
                        freedBytes: 0,
                        reclaimedMemoryBytes: 0,
                        detailMessage: msg
                    ))
                    continue
                }
                let deleteCmds = dates.map { date in
                    "/usr/bin/tmutil deletelocalsnapshots \(LiveSystemCommandExecutor.posixShellQuote(date))"
                }
                privilegedSteps.append(PrivilegedStep(
                    id: taskID.rawValue,
                    title: taskID.title,
                    shellCommand: deleteCmds.joined(separator: " && "),
                    preBytes: 0,
                    measureRemainingBytes: nil
                ))
            } else {
                privilegedSteps.append(PrivilegedStep(
                    id: taskID.rawValue,
                    title: taskID.title,
                    shellCommand: Self.elevatedShellCommand(for: taskID),
                    preBytes: 0,
                    measureRemainingBytes: nil
                ))
            }
        }

        if plan.includeAerialWallpaper {
            let aerial = snapshot.assets.aerialWallpaper
            if aerial.isCleanable {
                let videosDir = (aerial.directoryPath as NSString).appendingPathComponent("4KSDR240FPS")
                let quotedBase = LiveSystemCommandExecutor.posixShellQuote(aerial.directoryPath)
                let quotedVideos = LiveSystemCommandExecutor.posixShellQuote(videosDir)
                let cmd = "if [ -d \(quotedVideos) ]; then rm -rf \(quotedVideos)/*; fi && find \(quotedBase) -maxdepth 2 -type f -name '*.mov' -delete 2>/dev/null || true"
                let capturedPath = aerial.directoryPath
                privilegedSteps.append(PrivilegedStep(
                    id: "asset.aerialWallpaper",
                    title: L("macOS 航拍动态壁纸缓存"),
                    shellCommand: cmd,
                    preBytes: aerial.bytes,
                    measureRemainingBytes: {
                        await FastDirectorySizer.directorySize(path: capturedPath)
                    }
                ))
            } else {
                let msg = L("暂无缓存")
                onStepStatus?("asset.aerialWallpaper", .skipped, msg)
                results.append(MaintenanceStepResult(
                    id: "asset.aerialWallpaper",
                    title: L("macOS 航拍动态壁纸缓存"),
                    status: .skipped,
                    durationSeconds: 0,
                    freedBytes: 0,
                    reclaimedMemoryBytes: 0,
                    detailMessage: msg
                ))
            }
        }

        if !plan.selectedSystemModelIDs.isEmpty {
            let liveSIP = await siriService.checkSIPEnabled()
            if liveSIP {
                let msg = L("受 SIP 保护")
                onStepStatus?("siri.systemModels", .skipped, msg)
                results.append(MaintenanceStepResult(
                    id: "siri.systemModels",
                    title: L("系统级 MobileAsset / UAF 模型"),
                    status: .skipped,
                    durationSeconds: 0,
                    freedBytes: 0,
                    reclaimedMemoryBytes: 0,
                    detailMessage: msg
                ))
            } else {
                let cmds = siriService.buildPrivilegedDeleteModelsCommands(
                    modelIDs: plan.selectedSystemModelIDs,
                    sipEnabled: false
                )
                if !cmds.isEmpty {
                    let validIDs = plan.selectedSystemModelIDs.filter {
                        SiriControlService.isAllowlistedSystemModelName($0)
                    }
                    let preBytes = snapshot.siri.systemModels
                        .filter { validIDs.contains($0.id) }
                        .reduce(Int64(0)) { $0 + max(0, $1.bytes) }
                    let assetsDir = siriService.assetsV2Directory.path
                    privilegedSteps.append(PrivilegedStep(
                        id: "siri.systemModels",
                        title: L("删除已选系统模型（%ld 项）", validIDs.count),
                        shellCommand: cmds.joined(separator: " && "),
                        preBytes: preBytes,
                        measureRemainingBytes: {
                            var remaining: Int64 = 0
                            for id in validIDs {
                                let p = (assetsDir as NSString).appendingPathComponent(id)
                                remaining += await FastDirectorySizer.directorySize(path: p)
                            }
                            return remaining
                        }
                    ))
                }
            }
        }

        // 阶段 C：若存在提权项，严格合并为单次管理员授权批处理执行
        let usedElevation = !privilegedSteps.isEmpty
        if usedElevation {
            for step in privilegedSteps {
                onStepStatus?(step.id, .running, "")
            }
            let scriptBody = privilegedSteps.map { step in
                "echo '\(Self.stepStartPrefix)\(step.id)==='; ( \(step.shellCommand) ); rc=$?; echo '\(Self.stepEndPrefix)\(step.id):'$rc'==='"
            }.joined(separator: "; ")

            let batchStart = Date()
            onLog?("\n$ [admin batch · \(privilegedSteps.count) steps]\n\(scriptBody)\n")
            let batchOutput = await executor.runPrivilegedBatch(
                shellScript: scriptBody,
                prompt: L("需要 1 次管理员授权以执行所选系统维护项"),
                timeoutSeconds: 240
            )
            let batchDuration = Date().timeIntervalSince(batchStart)
            if !batchOutput.combinedOutput.isEmpty {
                onLog?(batchOutput.combinedOutput + "\n")
            }

            if batchOutput.isUserCanceled {
                let msg = L("已取消管理员授权")
                for step in privilegedSteps {
                    onStepStatus?(step.id, .skipped, msg)
                    results.append(MaintenanceStepResult(
                        id: step.id,
                        title: step.title,
                        status: .skipped,
                        durationSeconds: batchDuration / Double(privilegedSteps.count),
                        freedBytes: 0,
                        reclaimedMemoryBytes: 0,
                        detailMessage: msg
                    ))
                }
            } else {
                let codesByID = Self.parseBatchStepExitCodes(batchOutput.combinedOutput)
                let perStepDuration = batchDuration / Double(privilegedSteps.count)
                for step in privilegedSteps {
                    let rc = codesByID[step.id] ?? batchOutput.exitCode
                    let status: MaintenanceTaskRunStatus = rc == 0 ? .succeeded : .failed
                    let detail = status == .succeeded
                        ? ""
                        : (rc == -1
                            ? Self.trimmedFailureMessage(batchOutput.combinedOutput)
                            : L("命令返回状态码 %ld", Int(rc)))
                    var freed: Int64 = 0
                    if status == .succeeded, let measure = step.measureRemainingBytes {
                        let remaining = await measure()
                        freed = max(0, step.preBytes - remaining)
                        totalFreed += freed
                    }
                    onStepStatus?(step.id, status, detail)
                    results.append(MaintenanceStepResult(
                        id: step.id,
                        title: step.title,
                        status: status,
                        durationSeconds: perStepDuration,
                        freedBytes: freed,
                        reclaimedMemoryBytes: 0,
                        detailMessage: detail
                    ))
                }
            }
        }

        let succeeded = results.filter { $0.status == .succeeded }.count
        let skipped = results.filter { $0.status == .skipped }.count
        let failed = results.filter { $0.status == .failed }.count

        return SystemMaintenanceRunReport(
            finishedAt: Date(),
            steps: results,
            totalFreedBytes: totalFreed,
            totalReclaimedMemoryBytes: totalReclaimedMem,
            succeededCount: succeeded,
            skippedCount: skipped,
            failedCount: failed,
            usedElevation: usedElevation
        )
    }

    private func runPasswordlessTask(_ taskID: MaintenanceTaskID) async -> SystemCommandOutput {
        switch taskID {
        case .quicklook:
            let first = await executor.run(executable: "/usr/bin/qlmanage", arguments: ["-r"], timeoutSeconds: 20)
            let second = await executor.run(executable: "/usr/bin/qlmanage", arguments: ["-r", "cache"], timeoutSeconds: 20)
            return SystemCommandOutput(
                exitCode: first.exitCode == 0 && second.exitCode == 0 ? 0 : (second.exitCode != 0 ? second.exitCode : first.exitCode),
                stdout: [first.stdout, second.stdout].filter { !$0.isEmpty }.joined(separator: "\n"),
                stderr: [first.stderr, second.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
            )
        case .launchServices:
            return await executor.run(
                executable: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                arguments: ["-kill", "-r", "-domain", "local", "-domain", "system", "-domain", "user"],
                timeoutSeconds: 60
            )
        case .servicesMenu:
            return await executor.run(
                executable: "/System/Library/CoreServices/pbs",
                arguments: ["-flush"],
                timeoutSeconds: 20
            )
        case .userFontCache:
            return await executor.run(
                executable: "/usr/bin/atsutil",
                arguments: ["databases", "-removeUser"],
                timeoutSeconds: 30
            )
        case .dnsCache, .systemFontCache, .timeMachineSnapshots, .spotlightIndex, .inactiveMemory:
            return SystemCommandOutput(exitCode: -1, stdout: "", stderr: L("该操作需要管理员授权"))
        }
    }

    static func elevatedShellCommand(for taskID: MaintenanceTaskID) -> String {
        switch taskID {
        case .dnsCache:
            return "/usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder"
        case .systemFontCache:
            return "/usr/bin/atsutil databases -remove"
        case .spotlightIndex:
            return "/usr/bin/mdutil -E /"
        case .inactiveMemory:
            return "/usr/sbin/purge"
        default:
            return "true"
        }
    }

    static func parseBatchStepExitCodes(_ output: String) -> [String: Int32] {
        var result: [String: Int32] = [:]
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix(stepEndPrefix), line.hasSuffix("===") else { continue }
            let inner = line
                .dropFirst(stepEndPrefix.count)
                .dropLast(3)
            let parts = inner.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let code = Int32(parts[1]) else { continue }
            result[String(parts[0])] = code
        }
        return result
    }

    private static func trimmedFailureMessage(_ raw: String) -> String {
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix(stepStartPrefix) && !$0.hasPrefix(stepEndPrefix) }
        return lines.last ?? L("执行失败")
    }

    // MARK: - 板块 3 快捷跳转

    @MainActor
    static func openSoftwareUpdateSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    static func openFontBook() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Font Book.app"))
    }

    @MainActor
    static func openDictionary() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Dictionary.app"))
    }
}
