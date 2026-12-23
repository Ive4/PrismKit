// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import Testing
@testable import PrismKit

private final class MockCommandExecutor: SystemCommandExecuting, @unchecked Sendable {
    struct Call: Equatable, Sendable {
        let executable: String
        let arguments: [String]
    }

    private let lock = NSLock()
    var recordedCalls: [Call] = []
    var privilegedScripts: [String] = []
    var signaledPIDs: [(Int32, Int32)] = []

    var handler: @Sendable (String, [String]) -> SystemCommandOutput
    var privilegedHandler: @Sendable (String, String) -> SystemCommandOutput
    var signalResult: Bool = true

    init(
        handler: @escaping @Sendable (String, [String]) -> SystemCommandOutput = { _, _ in
            SystemCommandOutput(exitCode: 0, stdout: "", stderr: "")
        },
        privilegedHandler: @escaping @Sendable (String, String) -> SystemCommandOutput = { _, _ in
            SystemCommandOutput(exitCode: 0, stdout: "", stderr: "")
        }
    ) {
        self.handler = handler
        self.privilegedHandler = privilegedHandler
    }

    func run(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) async -> SystemCommandOutput {
        let fn = lock.withLock { () -> @Sendable (String, [String]) -> SystemCommandOutput in
            recordedCalls.append(Call(executable: executable, arguments: arguments))
            return handler
        }
        return fn(executable, arguments)
    }

    func runPrivilegedBatch(
        shellScript: String,
        prompt: String,
        timeoutSeconds: TimeInterval
    ) async -> SystemCommandOutput {
        let fn = lock.withLock { () -> @Sendable (String, String) -> SystemCommandOutput in
            privilegedScripts.append(shellScript)
            return privilegedHandler
        }
        return fn(shellScript, prompt)
    }

    func sendSignal(_ signal: Int32, pid: Int32) -> Bool {
        lock.lock()
        signaledPIDs.append((signal, pid))
        let ok = signalResult
        lock.unlock()
        return ok
    }

    func snapshotCalls() -> [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recordedCalls
    }

    func snapshotPrivilegedScripts() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return privilegedScripts
    }

    func snapshotSignals() -> [(Int32, Int32)] {
        lock.lock()
        defer { lock.unlock() }
        return signaledPIDs
    }
}

private func makeTempDir(_ prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func writeFile(at url: URL, byteCount: Int) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 0x41, count: byteCount).write(to: url)
}

@Suite("原生系统维护与 Siri 控制中心")
struct SystemMaintenanceTests {

    // MARK: - SIP 解析

    @Test("csrutil status 解析：enabled/disabled/custom/异常输出保守回退 true")
    func parsesSIPStatusConservatively() {
        #expect(SiriControlService.parseSIPStatus(from: "System Integrity Protection status: enabled.", exitCode: 0) == true)
        #expect(SiriControlService.parseSIPStatus(from: "System Integrity Protection status: disabled.", exitCode: 0) == false)
        #expect(SiriControlService.parseSIPStatus(from: "System Integrity Protection status: unknown (Custom Configuration).", exitCode: 0) == true)
        #expect(SiriControlService.parseSIPStatus(from: "System Integrity Protection status: disabled.", exitCode: 1) == true)
        #expect(SiriControlService.parseSIPStatus(from: "", exitCode: 0) == true)
        #expect(SiriControlService.parseSIPStatus(from: "unexpected error", exitCode: 0) == true)
    }

    // MARK: - AssetsV2 模型目录与 SIP 保护

    @Test("AssetsV2 中文分类、体积降序、共享语音依赖告警、SIP 保护与预设绝不预选 ASR")
    func assetsV2CatalogSortAndSafety() async throws {
        let tempRoot = try makeTempDir("prismkit-assetsv2")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try writeFile(
            at: tempRoot.appendingPathComponent("com_apple_MobileAsset_UAF_Siri_Understanding/model.bin"),
            byteCount: 20_000
        )
        try writeFile(
            at: tempRoot.appendingPathComponent("com_apple_MobileAsset_UAF_Speech_AutomaticSpeechRecognition/asr.bin"),
            byteCount: 50_000
        )
        try writeFile(
            at: tempRoot.appendingPathComponent("com_apple_MobileAsset_CN_Guardrail/guard.bin"),
            byteCount: 5_000
        )
        try writeFile(
            at: tempRoot.appendingPathComponent("com_apple_MobileAsset_UAF_Translation_Assets/trans.bin"),
            byteCount: 10_000
        )
        // 非白名单系统目录必须被排除
        try writeFile(
            at: tempRoot.appendingPathComponent("com_apple_MobileAsset_PKITrustStore/trust.bin"),
            byteCount: 99_000
        )

        let service = SiriControlService(
            executor: MockCommandExecutor(),
            homeDirectory: tempRoot,
            assetsV2Directory: tempRoot
        )
        let models = await service.scanSystemModels()

        #expect(models.count == 4)
        #expect(!models.contains(where: { $0.directoryName == "com_apple_MobileAsset_PKITrustStore" }))
        // 按体积降序排列
        #expect(models[0].directoryName == "com_apple_MobileAsset_UAF_Speech_AutomaticSpeechRecognition")
        #expect(models[0].isSharedSpeechDependency)
        #expect(models[0].dependencyWarning == L("PrismKit 苹果语音输入与系统听写依赖"))
        #expect(models[0].displayName == L("离线语音识别模型"))
        #expect(models[1].directoryName == "com_apple_MobileAsset_UAF_Siri_Understanding")
        #expect(models[1].displayName == L("Siri 语义理解模型"))
        #expect(models[2].displayName == L("系统离线翻译模型"))
        #expect(models[3].displayName == L("内容安全护栏模型"))

        // SIP 开启时拒绝生成删除命令
        let sipOnCmds = service.buildPrivilegedDeleteModelsCommands(
            modelIDs: ["com_apple_MobileAsset_UAF_Siri_Understanding"],
            sipEnabled: true
        )
        #expect(sipOnCmds.isEmpty)

        // SIP 关闭时仅允许白名单目录并重启 mobileassetd
        let sipOffCmds = service.buildPrivilegedDeleteModelsCommands(
            modelIDs: [
                "com_apple_MobileAsset_UAF_Siri_Understanding",
                "com_apple_MobileAsset_PKITrustStore",
            ],
            sipEnabled: false
        )
        #expect(sipOffCmds.count == 2)
        #expect(sipOffCmds[0].contains("rm -rf"))
        #expect(sipOffCmds[0].contains("com_apple_MobileAsset_UAF_Siri_Understanding"))
        #expect(!sipOffCmds[0].contains("PKITrustStore"))
        #expect(sipOffCmds[1].contains("mobileassetd"))

        // siriSilenceAndTrim 预设即使在 SIP 关闭时也绝不自动勾选共享语音识别模型
        let snapshotSIPOff = makeTestSnapshot(sipEnabled: false, systemModels: models)
        let presetPlan = SystemMaintenanceBatchPlan.presetSelection(for: .siriSilenceAndTrim, snapshot: snapshotSIPOff)
        #expect(presetPlan.includeSiriSilence)
        #expect(presetPlan.includeSiriUserCache)
        #expect(presetPlan.includeSiriProcessTrim)
        #expect(presetPlan.selectedSystemModelIDs.contains("com_apple_MobileAsset_UAF_Siri_Understanding"))
        #expect(!presetPlan.selectedSystemModelIDs.contains(SiriControlService.sharedSpeechModelDirectoryName))

        // 恢复模式参考命令中共享语音识别行必须被注释警示
        let recovery = SiriControlService.buildRecoveryCommands(for: models)
        #expect(recovery.contains("# rm -rf '/Volumes/Data/System/Library/AssetsV2/com_apple_MobileAsset_UAF_Speech_AutomaticSpeechRecognition'"))
        #expect(recovery.contains("\nrm -rf '/Volumes/Data/System/Library/AssetsV2/com_apple_MobileAsset_UAF_Siri_Understanding'"))
    }

    // MARK: - LaunchAgentInspector 安全过滤与孤儿检测

    @Test("LaunchAgentInspector 严排 com.apple.* 与 /System/Library/*，精准识别孤儿启动项并先 bootout 再移除")
    func launchAgentInspectorFiltersAndDetectsOrphans() async throws {
        #expect(LaunchAgentInspector.isProtectedSystemItem(plistPath: "/System/Library/LaunchAgents/com.foo.bar.plist", label: "com.foo.bar"))
        #expect(LaunchAgentInspector.isProtectedSystemItem(plistPath: "/System/Library/LaunchDaemons/any.plist", label: "custom.label"))
        #expect(LaunchAgentInspector.isProtectedSystemItem(plistPath: "/Library/LaunchAgents/com.apple.helper.plist", label: "custom.label"))
        #expect(LaunchAgentInspector.isProtectedSystemItem(plistPath: "/Users/test/Library/LaunchAgents/alias.plist", label: "com.apple.fake"))
        #expect(!LaunchAgentInspector.isProtectedSystemItem(plistPath: "/Users/test/Library/LaunchAgents/com.vendor.app.plist", label: "com.vendor.app"))

        let tempHome = try makeTempDir("prismkit-launch-home")
        let userAgents = tempHome.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let sysAgents = tempHome.appendingPathComponent("sys-agents", isDirectory: true)
        let sysDaemons = tempHome.appendingPathComponent("sys-daemons", isDirectory: true)
        try FileManager.default.createDirectory(at: userAgents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sysAgents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sysDaemons, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        // 现存可执行文件
        let aliveExec = tempHome.appendingPathComponent("bin/vendor-agent")
        try writeFile(at: aliveExec, byteCount: 64)

        func writePlist(dir: URL, fileName: String, dict: [String: Any]) throws -> URL {
            let url = dir.appendingPathComponent(fileName)
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            try data.write(to: url)
            return url
        }

        // 1. 合法运行中的第三方用户项
        _ = try writePlist(dir: userAgents, fileName: "com.vendor.alive.plist", dict: [
            "Label": "com.vendor.alive",
            "ProgramArguments": [aliveExec.path, "--daemon"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
        ])
        // 2. 孤儿用户项（可执行文件不存在）
        let orphanURL = try writePlist(dir: userAgents, fileName: "com.vendor.orphan.plist", dict: [
            "Label": "com.vendor.orphan",
            "Program": tempHome.appendingPathComponent("bin/deleted-app").path,
            "RunAtLoad": true,
        ])
        // 3. com.apple.* 伪装项（文件名正常但 Label 是 com.apple.*）
        _ = try writePlist(dir: userAgents, fileName: "sneaky.plist", dict: [
            "Label": "com.apple.sneaky",
            "Program": aliveExec.path,
        ])
        // 4. 系统域第三方项
        _ = try writePlist(dir: sysDaemons, fileName: "com.vendor.helper.plist", dict: [
            "Label": "com.vendor.helper",
            "Program": aliveExec.path,
            "Disabled": true,
        ])

        let mockExec = MockCommandExecutor(handler: { executable, arguments in
            if executable == "/bin/launchctl", arguments == ["list"] {
                return SystemCommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n4242\t0\tcom.vendor.alive\n", stderr: "")
            }
            if executable == "/bin/launchctl", arguments.first == "print-disabled" {
                return SystemCommandOutput(exitCode: 0, stdout: "\t\"com.vendor.helper\" => disabled\n", stderr: "")
            }
            if executable == "/bin/ps" {
                return SystemCommandOutput(exitCode: 0, stdout: " 4242 20480\n", stderr: "")
            }
            return SystemCommandOutput(exitCode: 0, stdout: "", stderr: "")
        })

        let inspector = LaunchAgentInspector(
            executor: mockExec,
            homeDirectory: tempHome,
            userAgentsDir: userAgents,
            systemAgentsDir: sysAgents,
            systemDaemonsDir: sysDaemons,
            currentUID: 501
        )
        let items = await inspector.scan()

        #expect(items.count == 3)
        #expect(!items.contains(where: { $0.label.hasPrefix("com.apple.") }))

        // 排序：孤儿项排在最前
        let orphan = try #require(items.first(where: { $0.label == "com.vendor.orphan" }))
        #expect(items[0].label == "com.vendor.orphan")
        #expect(orphan.isOrphan)
        #expect(!orphan.executableExists)

        let alive = try #require(items.first(where: { $0.label == "com.vendor.alive" }))
        #expect(!alive.isOrphan)
        #expect(alive.isRunning)
        #expect(alive.pid == 4242)
        #expect(alive.rssBytes == 20_480 * 1024)
        #expect(alive.runAtLoad)
        #expect(alive.keepAlive)

        let sysHelper = try #require(items.first(where: { $0.label == "com.vendor.helper" }))
        #expect(sysHelper.scope == .systemDaemon)
        #expect(sysHelper.isDisabled)

        // 拒绝修改受保护项
        let protectedItem = LaunchAgentItem(
            label: "com.apple.Finder",
            plistPath: "/System/Library/LaunchAgents/com.apple.Finder.plist",
            scope: .systemAgent,
            executablePath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
            executableExists: true,
            isOrphan: false,
            runAtLoad: true,
            keepAlive: true,
            isDisabled: false,
            isRunning: true,
            pid: 100,
            rssBytes: 0
        )
        await #expect(throws: LaunchAgentInspector.InspectorError.self) {
            try await inspector.moveToTrash(protectedItem)
        }

        // 移除用户域孤儿项必须先 bootout 再移走文件
        try await inspector.moveToTrash(orphan)
        let calls = mockExec.snapshotCalls()
        #expect(calls.contains(where: {
            $0.executable == "/bin/launchctl" && $0.arguments == ["bootout", "gui/501", orphanURL.path]
        }))
        #expect(!FileManager.default.fileExists(atPath: orphanURL.path))
    }

    // MARK: - 维护批处理分层与单次提权

    @Test("纯免密任务零提权弹窗；混合提权任务合并单次授权；0 快照跳过不提权；取消授权安全回退")
    func maintenanceBatchSplittingAndElevation() async throws {
        let tempRoot = try makeTempDir("prismkit-batch")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. 纯免密（dailyNoPassword）：0 次 runPrivilegedBatch
        let freeExec = MockCommandExecutor()
        let freeService = SystemMaintenanceService(
            executor: freeExec,
            siriService: SiriControlService(executor: freeExec, homeDirectory: tempRoot, assetsV2Directory: tempRoot, processReleaseDelayNanoseconds: 0),
            launchAgentInspector: LaunchAgentInspector(executor: freeExec, homeDirectory: tempRoot, userAgentsDir: tempRoot, systemAgentsDir: tempRoot, systemDaemonsDir: tempRoot),
            aerialWallpaperPath: tempRoot.appendingPathComponent("missing-aerial").path,
            systemUpdatesPath: tempRoot.appendingPathComponent("missing-updates").path,
            systemFontsPath: tempRoot.appendingPathComponent("missing-fonts").path,
            systemDictionariesPath: tempRoot.appendingPathComponent("missing-dicts").path,
            varFoldersPath: tempRoot.appendingPathComponent("missing-var").path
        )
        let snapshotNoSnap = makeTestSnapshot(sipEnabled: true, systemModels: [], snapshotDates: [], aerialBytes: 0)
        let dailyPlan = SystemMaintenanceBatchPlan.presetSelection(for: .dailyNoPassword, snapshot: snapshotNoSnap)
        #expect(!dailyPlan.requiresElevation(snapshot: snapshotNoSnap))

        let dailyReport = await freeService.executeBatch(plan: dailyPlan, snapshot: snapshotNoSnap)
        #expect(freeExec.snapshotPrivilegedScripts().isEmpty)
        #expect(dailyReport.usedElevation == false)
        #expect(dailyReport.succeededCount == 4)
        #expect(dailyReport.failedCount == 0)

        // 2. 零快照单独勾选：不触发提权且标记 skipped
        let zeroTMExec = MockCommandExecutor()
        let zeroTMService = SystemMaintenanceService(
            executor: zeroTMExec,
            siriService: SiriControlService(executor: zeroTMExec, homeDirectory: tempRoot, assetsV2Directory: tempRoot, processReleaseDelayNanoseconds: 0),
            launchAgentInspector: LaunchAgentInspector(executor: zeroTMExec, homeDirectory: tempRoot, userAgentsDir: tempRoot, systemAgentsDir: tempRoot, systemDaemonsDir: tempRoot)
        )
        var zeroPlan = SystemMaintenanceBatchPlan.empty
        zeroPlan.selectedCacheIDs = [.timeMachineSnapshots]
        #expect(!zeroPlan.requiresElevation(snapshot: snapshotNoSnap))
        let zeroReport = await zeroTMService.executeBatch(plan: zeroPlan, snapshot: snapshotNoSnap)
        #expect(zeroTMExec.snapshotPrivilegedScripts().isEmpty)
        #expect(zeroReport.skippedCount == 1)
        #expect(zeroReport.steps.first?.status == .skipped)

        // 3. 混合批处理：免密 + 多项提权（DNS + 全局字体 + 航拍壁纸）只调用 1 次 runPrivilegedBatch
        let aerialDir = tempRoot.appendingPathComponent("aerial", isDirectory: true)
        try writeFile(at: aerialDir.appendingPathComponent("4KSDR240FPS/clip.mov"), byteCount: 4096)
        let mixedSnapshot = makeTestSnapshot(
            sipEnabled: true,
            systemModels: [],
            snapshotDates: ["2026-12-21-100000"],
            aerialBytes: 4096,
            aerialPath: aerialDir.path
        )
        let mixedExec = MockCommandExecutor(privilegedHandler: { script, _ in
            // 模拟全部步骤成功
            let stdout = [
                "===PRISMKIT_STEP_END:dnsCache:0===",
                "===PRISMKIT_STEP_END:systemFontCache:0===",
                "===PRISMKIT_STEP_END:timeMachineSnapshots:0===",
                "===PRISMKIT_STEP_END:asset.aerialWallpaper:0===",
            ].joined(separator: "\n")
            _ = script
            return SystemCommandOutput(exitCode: 0, stdout: stdout, stderr: "")
        })
        let mixedService = SystemMaintenanceService(
            executor: mixedExec,
            siriService: SiriControlService(executor: mixedExec, homeDirectory: tempRoot, assetsV2Directory: tempRoot, processReleaseDelayNanoseconds: 0),
            launchAgentInspector: LaunchAgentInspector(executor: mixedExec, homeDirectory: tempRoot, userAgentsDir: tempRoot, systemAgentsDir: tempRoot, systemDaemonsDir: tempRoot),
            aerialWallpaperPath: aerialDir.path
        )
        let mixedPlan = SystemMaintenanceBatchPlan(
            selectedCacheIDs: [.quicklook, .dnsCache, .systemFontCache, .timeMachineSnapshots],
            includeAerialWallpaper: true,
            includeSiriSilence: false,
            includeSiriUserCache: false,
            includeSiriProcessTrim: false,
            selectedSystemModelIDs: []
        )
        #expect(mixedPlan.requiresElevation(snapshot: mixedSnapshot))
        let mixedReport = await mixedService.executeBatch(plan: mixedPlan, snapshot: mixedSnapshot)
        let scripts = mixedExec.snapshotPrivilegedScripts()
        #expect(scripts.count == 1)
        #expect(scripts[0].contains("dscacheutil -flushcache"))
        #expect(scripts[0].contains("atsutil databases -remove"))
        #expect(scripts[0].contains("tmutil deletelocalsnapshots '2026-12-21-100000'"))
        #expect(scripts[0].contains("4KSDR240FPS"))
        #expect(mixedReport.usedElevation == true)
        #expect(mixedReport.succeededCount == 5)

        // 4. 用户取消管理员授权（-128）：保留免密成功项，提权项全部标记 skipped
        let cancelExec = MockCommandExecutor(privilegedHandler: { _, _ in
            SystemCommandOutput(exitCode: 1, stdout: "", stderr: "User canceled. (-128)")
        })
        let cancelService = SystemMaintenanceService(
            executor: cancelExec,
            siriService: SiriControlService(executor: cancelExec, homeDirectory: tempRoot, assetsV2Directory: tempRoot, processReleaseDelayNanoseconds: 0),
            launchAgentInspector: LaunchAgentInspector(executor: cancelExec, homeDirectory: tempRoot, userAgentsDir: tempRoot, systemAgentsDir: tempRoot, systemDaemonsDir: tempRoot)
        )
        let cancelPlan = SystemMaintenanceBatchPlan(
            selectedCacheIDs: [.servicesMenu, .dnsCache, .inactiveMemory]
        )
        let cancelReport = await cancelService.executeBatch(plan: cancelPlan, snapshot: mixedSnapshot)
        #expect(cancelExec.snapshotPrivilegedScripts().count == 1)
        #expect(cancelReport.succeededCount == 1)
        #expect(cancelReport.skippedCount == 2)
        #expect(cancelReport.failedCount == 0)
    }

    // MARK: - Siri 偏好切换、临时目录用户缓存清理与进程 RSS 差值

    @Test("Siri 偏好静默、用户态缓存清理不误删其他缓存、进程 RSS 回收计算")
    func siriPreferencesCacheAndProcessTrim() async throws {
        let tempHome = try makeTempDir("prismkit-siri-home")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        // 待清理用户态 Siri 缓存
        let assistantFile = tempHome.appendingPathComponent("Library/Assistant/test.db")
        let inferenceFile = tempHome.appendingPathComponent("Library/Application Support/com.apple.siri.inference/cache.bin")
        let siriCacheFile = tempHome.appendingPathComponent("Library/Caches/com.apple.Siri.test/blob")
        // 必须保留的无关缓存与偏好文件
        let unrelatedCache = tempHome.appendingPathComponent("Library/Caches/com.other.app/keep.txt")
        let prefsFile = tempHome.appendingPathComponent("Library/Preferences/com.apple.Siri.plist")

        try writeFile(at: assistantFile, byteCount: 1024)
        try writeFile(at: inferenceFile, byteCount: 2048)
        try writeFile(at: siriCacheFile, byteCount: 512)
        try writeFile(at: unrelatedCache, byteCount: 256)
        try writeFile(at: prefsFile, byteCount: 128)

        let psCallCount = Locked(0)
        let mockExec = MockCommandExecutor(handler: { executable, _ in
            if executable == "/bin/ps" {
                let n = psCallCount.update { value -> Int in
                    value += 1
                    return value
                }
                if n == 1 {
                    return SystemCommandOutput(
                        exitCode: 0,
                        stdout: """
                          689  10000 /System/Library/PrivateFrameworks/AssistantServices.framework/assistantd
                          690   5000 /System/Library/PrivateFrameworks/CoreSpeech.framework/corespeechd
                          999  80000 /Applications/Unrelated.app/Contents/MacOS/Unrelated
                        """,
                        stderr: ""
                    )
                }
                return SystemCommandOutput(
                    exitCode: 0,
                    stdout: """
                      689   2000 /System/Library/PrivateFrameworks/AssistantServices.framework/assistantd
                    """,
                    stderr: ""
                )
            }
            return SystemCommandOutput(exitCode: 0, stdout: "", stderr: "")
        })

        let service = SiriControlService(
            executor: mockExec,
            homeDirectory: tempHome,
            assetsV2Directory: tempHome,
            currentUID: 501,
            processReleaseDelayNanoseconds: 0
        )

        // 1. 偏好静默（调用 defaults write + killall cfprefsd）
        let silenced = await service.silenceAllSiri()
        #expect(silenced.succeeded)
        let calls = mockExec.snapshotCalls()
        #expect(calls.contains(where: { $0.executable == "/usr/bin/defaults" && $0.arguments == ["write", "com.apple.assistant.support", "Assistant Enabled", "-bool", "false"] }))
        #expect(calls.contains(where: { $0.executable == "/usr/bin/killall" && $0.arguments == ["cfprefsd"] }))

        // 2. 用户态缓存清理（APFS 按物理块 4KB 对齐计入）
        let cacheRes = await service.clearUserCaches()
        #expect(cacheRes.failures.isEmpty)
        #expect(cacheRes.removedCount == 3)
        #expect(cacheRes.freedBytes >= 1024 + 2048 + 512)
        #expect(!FileManager.default.fileExists(atPath: assistantFile.path))
        #expect(!FileManager.default.fileExists(atPath: inferenceFile.path))
        #expect(!FileManager.default.fileExists(atPath: siriCacheFile.path))
        #expect(FileManager.default.fileExists(atPath: unrelatedCache.path))
        #expect(FileManager.default.fileExists(atPath: prefsFile.path))

        // 3. 进程温和 SIGTERM + RSS 回收差值
        let release = await service.releaseIdleProcesses()
        #expect(release.beforeCount == 2)
        #expect(release.afterCount == 1)
        #expect(release.beforeRSSBytes == 15_000 * 1024)
        #expect(release.afterRSSBytes == 2_000 * 1024)
        #expect(release.reclaimedBytes == 13_000 * 1024)
        let signals = mockExec.snapshotSignals()
        #expect(signals.count == 2)
        #expect(signals.allSatisfy { $0.0 == SIGTERM })
        #expect(!signals.contains(where: { $0.1 == 999 }))
    }

    // MARK: - 解除 Mole 强制依赖 & 预检解析

    @Test("optimize 模块不再强制依赖 Mole；快照与内存压力解析准确")
    func moleIndependenceAndParsers() {
        #expect(!CleanerWindowView.selectionRequiresMole(.module(.optimize), uninstallTab: .installed))
        #expect(CleanerWindowView.selectionRequiresMole(.module(.clean), uninstallTab: .installed))

        let tmOut = """
        Snapshots for disk /:
        com.apple.TimeMachine.2026-12-20-120000.local
        com.apple.TimeMachine.2026-12-21-093015.local
        """
        #expect(SystemMaintenanceService.parseTimeMachineSnapshots(tmOut) == ["2026-12-20-120000", "2026-12-21-093015"])
        #expect(SystemMaintenanceService.parseTimeMachineSnapshots("Snapshots for disk /:\n").isEmpty)

        #expect(SystemMaintenanceService.parseSpotlightStatus("/:\n\tIndexing enabled.").isEnabled)
        #expect(!SystemMaintenanceService.parseSpotlightStatus("/:\n\tIndexing disabled.").isEnabled)

        let vmStat = """
        Mach Virtual Memory Statistics: (page size of 16384 bytes)
        Pages occupied by compressor:                   1000.
        """
        let pressure = SystemMaintenanceService.parseMemoryPressure(
            pressureLevelOutput: "2\n",
            vmStatOutput: vmStat,
            swapUsageOutput: "vm.swapusage: total = 2048.00M  used = 1536.00M  free = 512.00M",
            freePercentOutput: "System-wide memory free percentage: 42%"
        )
        #expect(pressure.level == .warning)
        #expect(pressure.compressedBytes == 16_384_000)
        #expect(pressure.swapUsedBytes == Int64(1536.0 * 1_048_576))
        #expect(pressure.freePercent == 42)
        #expect(pressure.shouldAutoSelectInLagPreset)
    }

    // MARK: - 辅助构造

    private func makeTestSnapshot(
        sipEnabled: Bool,
        systemModels: [SiriSystemModelAsset],
        snapshotDates: [String] = [],
        aerialBytes: Int64 = 0,
        aerialPath: String = "/tmp/aerial"
    ) -> SystemMaintenanceSnapshot {
        SystemMaintenanceSnapshot(
            scannedAt: Date(),
            siri: SiriControlSnapshot(
                sipEnabled: sipEnabled,
                preferences: .empty,
                processes: [],
                userCaches: [],
                systemModels: systemModels,
                reservedLocales: .unsupported
            ),
            caches: CacheMaintenanceSnapshot(
                mDNSResponderRunning: true,
                timeMachineSnapshots: TimeMachineSnapshotInfo(snapshotDates: snapshotDates),
                spotlightStatus: SpotlightIndexStatus(isEnabled: true, rawSummary: "enabled"),
                memoryPressure: .empty
            ),
            assets: SystemLargeAssetsSnapshot(
                aerialWallpaper: AerialWallpaperAsset(directoryPath: aerialPath, videoCount: aerialBytes > 0 ? 1 : 0, bytes: aerialBytes),
                systemUpdates: SystemUpdateLeftoverAsset(directoryPath: "/Library/Updates", itemCount: 0, bytes: 0),
                fontsAndDictionaries: SystemFontDictionaryAsset(fontsPath: "", fontsBytes: 0, dictionariesPath: "", dictionariesBytes: 0),
                tempAndAPFS: TempAndAPFSSnapshot(varFoldersPath: "", varFoldersBytes: 0, volumeName: "Macintosh HD", totalBytes: 100, usedBytes: 50, purgeableBytes: 10, availableBytes: 40)
            ),
            launchAgents: []
        )
    }
}
