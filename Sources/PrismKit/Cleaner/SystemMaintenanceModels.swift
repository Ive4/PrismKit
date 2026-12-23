// SPDX-License-Identifier: MIT

import Darwin
import Foundation

// MARK: - 命令执行抽象（便于单测注入 Mock，严禁触碰宿主系统状态）

struct SystemCommandOutput: Equatable, Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var combinedOutput: String {
        if stderr.isEmpty { return stdout }
        if stdout.isEmpty { return stderr }
        return stdout + "\n" + stderr
    }

    var isUserCanceled: Bool {
        let lower = combinedOutput.lowercased()
        return lower.contains("-128")
            || lower.contains("user canceled")
            || lower.contains("user cancelled")
            || lower.contains("用户已取消")
    }
}

protocol SystemCommandExecuting: Sendable {
    func run(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) async -> SystemCommandOutput

    func runPrivilegedBatch(
        shellScript: String,
        prompt: String,
        timeoutSeconds: TimeInterval
    ) async -> SystemCommandOutput

    func sendSignal(_ signal: Int32, pid: Int32) -> Bool
}

struct LiveSystemCommandExecutor: SystemCommandExecuting {
    static func posixShellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func run(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval = 30
    ) async -> SystemCommandOutput {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "prismkit.maintenance.exec", qos: .userInitiated)
            queue.async {
                let process = Process()
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let lock = NSLock()
                var stdoutData = Data()
                var stderrData = Data()
                var finished = false
                var timedOut = false

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else { return }
                    lock.lock()
                    stdoutData.append(chunk)
                    lock.unlock()
                }
                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else { return }
                    lock.lock()
                    stderrData.append(chunk)
                    lock.unlock()
                }

                let timeoutItem = DispatchWorkItem {
                    lock.lock()
                    let alreadyDone = finished
                    if !alreadyDone { timedOut = true }
                    lock.unlock()
                    guard !alreadyDone, process.isRunning else { return }
                    process.terminate()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                        if process.isRunning {
                            Darwin.kill(process.processIdentifier, SIGKILL)
                        }
                    }
                }
                let effectiveTimeout = max(1, timeoutSeconds)
                DispatchQueue.global().asyncAfter(deadline: .now() + effectiveTimeout, execute: timeoutItem)

                do {
                    try process.run()
                    process.waitUntilExit()
                } catch {
                    timeoutItem.cancel()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: SystemCommandOutput(
                        exitCode: -1,
                        stdout: "",
                        stderr: error.localizedDescription
                    ))
                    return
                }

                timeoutItem.cancel()
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                let tailOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let tailErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                lock.lock()
                finished = true
                if !tailOut.isEmpty { stdoutData.append(tailOut) }
                if !tailErr.isEmpty { stderrData.append(tailErr) }
                let didTimeout = timedOut
                lock.unlock()

                let outStr = String(data: stdoutData, encoding: .utf8) ?? ""
                var errStr = String(data: stderrData, encoding: .utf8) ?? ""
                let exitCode: Int32 = didTimeout ? 124 : process.terminationStatus
                if didTimeout && errStr.isEmpty {
                    errStr = L("命令执行超时")
                }
                continuation.resume(returning: SystemCommandOutput(
                    exitCode: exitCode,
                    stdout: outStr,
                    stderr: errStr
                ))
            }
        }
    }

    func runPrivilegedBatch(
        shellScript: String,
        prompt: String,
        timeoutSeconds: TimeInterval = 180
    ) async -> SystemCommandOutput {
        // 严禁拼接或保存密码；全部提权项合并到单次 osascript 系统授权弹窗中执行。
        let escapedPrompt = prompt
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = escapedPrompt.isEmpty
            ? "do shell script (item 1 of argv) with administrator privileges"
            : "do shell script (item 1 of argv) with prompt \"\(escapedPrompt)\" with administrator privileges"
        return await run(
            executable: "/usr/bin/osascript",
            arguments: [
                "-e", "on run argv",
                "-e", script,
                "-e", "end run",
                "--", shellScript,
            ],
            timeoutSeconds: timeoutSeconds
        )
    }

    func sendSignal(_ signal: Int32, pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        return Darwin.kill(pid, signal) == 0
    }
}

// MARK: - 板块 1：Siri 与 Apple 语音/智能模型控制中心

enum SiriPreferenceToggleKey: String, CaseIterable, Identifiable, Sendable {
    case assistantEnabled
    case voiceTrigger
    case lockscreenEnabled
    case statusMenuVisible
    case suggestionsAnalytics

    var id: Self { self }

    var domain: String {
        switch self {
        case .assistantEnabled: "com.apple.assistant.support"
        case .voiceTrigger, .lockscreenEnabled, .statusMenuVisible: "com.apple.Siri"
        case .suggestionsAnalytics: "com.apple.suggestions"
        }
    }

    var defaultsKey: String {
        switch self {
        case .assistantEnabled: "Assistant Enabled"
        case .voiceTrigger: "VoiceTriggerUserEnabled"
        case .lockscreenEnabled: "LockscreenEnabled"
        case .statusMenuVisible: "StatusMenuVisible"
        case .suggestionsAnalytics: "SuggestionsAppLibraryEnabled"
        }
    }

    var title: String {
        switch self {
        case .assistantEnabled: L("启用 Siri 主开关")
        case .voiceTrigger: L("聆听「嘿 Siri」")
        case .lockscreenEnabled: L("锁屏时允许使用 Siri")
        case .statusMenuVisible: L("菜单栏显示 Siri 图标")
        case .suggestionsAnalytics: L("Siri 建议与分析")
        }
    }

    var symbol: String {
        switch self {
        case .assistantEnabled: "waveform.circle.fill"
        case .voiceTrigger: "ear"
        case .lockscreenEnabled: "lock.fill"
        case .statusMenuVisible: "menubar.rectangle"
        case .suggestionsAnalytics: "lightbulb.fill"
        }
    }
}

struct SiriPreferenceState: Equatable, Sendable {
    var assistantEnabled: Bool
    var statusMenuVisible: Bool
    var voiceTriggerEnabled: Bool
    var typeToSiriEnabled: Bool
    var lockscreenEnabled: Bool
    var suggestionsEnabled: Bool
    var appleIntelligenceOptInSummary: String

    static let empty = SiriPreferenceState(
        assistantEnabled: false,
        statusMenuVisible: false,
        voiceTriggerEnabled: false,
        typeToSiriEnabled: false,
        lockscreenEnabled: false,
        suggestionsEnabled: false,
        appleIntelligenceOptInSummary: ""
    )

    func value(for key: SiriPreferenceToggleKey) -> Bool {
        switch key {
        case .assistantEnabled: assistantEnabled
        case .voiceTrigger: voiceTriggerEnabled
        case .lockscreenEnabled: lockscreenEnabled
        case .statusMenuVisible: statusMenuVisible
        case .suggestionsAnalytics: suggestionsEnabled
        }
    }

    mutating func setValue(_ value: Bool, for key: SiriPreferenceToggleKey) {
        switch key {
        case .assistantEnabled: assistantEnabled = value
        case .voiceTrigger: voiceTriggerEnabled = value
        case .lockscreenEnabled: lockscreenEnabled = value
        case .statusMenuVisible: statusMenuVisible = value
        case .suggestionsAnalytics: suggestionsEnabled = value
        }
    }
}

struct SiriProcessInfo: Identifiable, Equatable, Sendable {
    var id: Int32 { pid }
    let pid: Int32
    let name: String
    let executablePath: String
    let rssBytes: Int64
}

struct SiriUserCacheItem: Identifiable, Equatable, Sendable {
    var id: String { path }
    let title: String
    let path: String
    let bytes: Int64
}

enum SiriAssetCategory: String, CaseIterable, Identifiable, Sendable {
    case siriCore
    case sharedDependency
    case siriVoice
    case systemLanguage
    case appleIntelligence
    case safetyGuardrail
    case searchSuggestions
    case accessibility
    case translation

    var id: Self { self }

    var title: String {
        switch self {
        case .siriCore: L("Siri 核心")
        case .sharedDependency: L("共享依赖")
        case .siriVoice: L("Siri 语音")
        case .systemLanguage: L("系统语言")
        case .appleIntelligence: L("Apple 智能")
        case .safetyGuardrail: L("安全护栏")
        case .searchSuggestions: L("搜索建议")
        case .accessibility: L("辅助功能")
        case .translation: L("系统翻译")
        }
    }
}

struct SiriSystemModelAsset: Identifiable, Equatable, Sendable {
    var id: String { directoryName }
    let directoryName: String
    let path: String
    let displayName: String
    let category: SiriAssetCategory
    let bytes: Int64
    let isRestrictedFlagSet: Bool
    let isSharedSpeechDependency: Bool
    let dependencyWarning: String?
    let impactNote: String
}

struct SiriProcessReleaseResult: Equatable, Sendable {
    let beforeCount: Int
    let afterCount: Int
    let beforeRSSBytes: Int64
    let afterRSSBytes: Int64
    let reclaimedBytes: Int64
}

struct SiriReservedLocaleSummary: Equatable, Sendable {
    let isSupportedOS: Bool
    let reservedLocaleIDs: [String]
    let protectedLocaleID: String?
    let protectedLocaleDisplayName: String?

    static let unsupported = SiriReservedLocaleSummary(
        isSupportedOS: false,
        reservedLocaleIDs: [],
        protectedLocaleID: nil,
        protectedLocaleDisplayName: nil
    )
}

struct SiriControlSnapshot: Equatable, Sendable {
    let sipEnabled: Bool
    let preferences: SiriPreferenceState
    let processes: [SiriProcessInfo]
    let userCaches: [SiriUserCacheItem]
    let systemModels: [SiriSystemModelAsset]
    let reservedLocales: SiriReservedLocaleSummary

    var totalProcessRSSBytes: Int64 {
        processes.reduce(0) { $0 + max(0, $1.rssBytes) }
    }

    var userCacheTotalBytes: Int64 {
        userCaches.reduce(0) { $0 + max(0, $1.bytes) }
    }

    var systemModelsTotalBytes: Int64 {
        systemModels.reduce(0) { $0 + max(0, $1.bytes) }
    }

    var isSilenced: Bool {
        !preferences.assistantEnabled
            && !preferences.voiceTriggerEnabled
            && !preferences.lockscreenEnabled
            && !preferences.statusMenuVisible
    }
}

// MARK: - 板块 2：原生系统缓存与卡顿修复

enum MaintenanceTaskID: String, CaseIterable, Identifiable, Sendable {
    // 免密即时维护（4 项）
    case quicklook
    case launchServices
    case servicesMenu
    case userFontCache
    // 按需提权维护（5 项）
    case dnsCache
    case systemFontCache
    case timeMachineSnapshots
    case spotlightIndex
    case inactiveMemory

    var id: Self { self }

    static let passwordlessTasks: [MaintenanceTaskID] = [
        .quicklook, .launchServices, .servicesMenu, .userFontCache,
    ]

    static let elevatedTasks: [MaintenanceTaskID] = [
        .dnsCache, .systemFontCache, .timeMachineSnapshots, .spotlightIndex, .inactiveMemory,
    ]

    var requiresElevation: Bool {
        switch self {
        case .quicklook, .launchServices, .servicesMenu, .userFontCache:
            return false
        case .dnsCache, .systemFontCache, .timeMachineSnapshots, .spotlightIndex, .inactiveMemory:
            return true
        }
    }

    var highCPUWarning: Bool {
        self == .spotlightIndex
    }

    var title: String {
        switch self {
        case .quicklook: L("刷新访达缩略图与预览缓存")
        case .launchServices: L("重建右键「打开方式」列表")
        case .servicesMenu: L("刷新系统右键「服务」菜单")
        case .userFontCache: L("清理当前用户字体缓存")
        case .dnsCache: L("刷新 DNS 与 mDNS 缓存")
        case .systemFontCache: L("重置全局系统字体缓存")
        case .timeMachineSnapshots: L("清理时间机器本地快照")
        case .spotlightIndex: L("重建 Spotlight 索引")
        case .inactiveMemory: L("释放非活跃内存")
        }
    }

    var subtitle: String {
        switch self {
        case .quicklook: L("修复 QuickLook 空白、文件缩略图错乱或预览卡死")
        case .launchServices: L("清除重复应用、已卸载旧版本残留项")
        case .servicesMenu: L("让新安装或更新的应用右键服务即时生效")
        case .userFontCache: L("修复个别应用文字发虚、方块乱码或渲染残影")
        case .dnsCache: L("适合网页打不开、局域网地址或域名解析滞后")
        case .systemFontCache: L("涉及系统共享字体库，建议先试免密的用户字体缓存")
        case .timeMachineSnapshots: L("瘦身或移除本地时间机器快照以释放 APFS 空间")
        case .spotlightIndex: L("重新建立根目录搜索索引，解决搜不到文件或应用")
        case .inactiveMemory: L("通知系统回收闲置文件缓存页，缓解内存压力")
        }
    }

    var symbol: String {
        switch self {
        case .quicklook: "photo.on.rectangle"
        case .launchServices: "arrow.up.forward.app"
        case .servicesMenu: "list.bullet.rectangle"
        case .userFontCache, .systemFontCache: "textformat"
        case .dnsCache: "network"
        case .timeMachineSnapshots: "clock.arrow.circlepath"
        case .spotlightIndex: "magnifyingglass"
        case .inactiveMemory: "memorychip"
        }
    }

    var commandSummary: String {
        switch self {
        case .quicklook: "/usr/bin/qlmanage -r && /usr/bin/qlmanage -r cache"
        case .launchServices: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -kill -r -domain local -domain system -domain user"
        case .servicesMenu: "/System/Library/CoreServices/pbs -flush"
        case .userFontCache: "/usr/bin/atsutil databases -removeUser"
        case .dnsCache: "/usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder"
        case .systemFontCache: "/usr/bin/atsutil databases -remove"
        case .timeMachineSnapshots: "/usr/bin/tmutil deletelocalsnapshots <date>"
        case .spotlightIndex: "/usr/bin/mdutil -E /"
        case .inactiveMemory: "/usr/sbin/purge"
        }
    }
}

enum MaintenanceMemoryPressureLevel: String, Equatable, Sendable {
    case normal
    case warning
    case critical

    var title: String {
        switch self {
        case .normal: L("正常")
        case .warning: L("偏高")
        case .critical: L("紧缺")
        }
    }
}

struct MemoryPressureSnapshot: Equatable, Sendable {
    let level: MaintenanceMemoryPressureLevel
    let compressedBytes: Int64
    let swapUsedBytes: Int64
    let freePercent: Int?

    static let empty = MemoryPressureSnapshot(
        level: .normal,
        compressedBytes: 0,
        swapUsedBytes: 0,
        freePercent: nil
    )

    var shouldAutoSelectInLagPreset: Bool {
        level != .normal || swapUsedBytes >= 1_073_741_824
    }
}

struct TimeMachineSnapshotInfo: Equatable, Sendable {
    let snapshotDates: [String]

    var count: Int { snapshotDates.count }

    static let empty = TimeMachineSnapshotInfo(snapshotDates: [])
}

struct SpotlightIndexStatus: Equatable, Sendable {
    let isEnabled: Bool
    let rawSummary: String

    static let unknown = SpotlightIndexStatus(isEnabled: true, rawSummary: "")
}

struct MaintenanceTaskDescriptor: Identifiable, Equatable, Sendable {
    let id: MaintenanceTaskID
    let badgeText: String?
    let isDisabled: Bool
}

struct CacheMaintenanceSnapshot: Equatable, Sendable {
    let mDNSResponderRunning: Bool
    let timeMachineSnapshots: TimeMachineSnapshotInfo
    let spotlightStatus: SpotlightIndexStatus
    let memoryPressure: MemoryPressureSnapshot

    var tasks: [MaintenanceTaskDescriptor] {
        MaintenanceTaskID.allCases.map { taskID in
            switch taskID {
            case .dnsCache:
                return MaintenanceTaskDescriptor(
                    id: taskID,
                    badgeText: mDNSResponderRunning ? L("运行中") : L("未运行"),
                    isDisabled: false
                )
            case .timeMachineSnapshots:
                let count = timeMachineSnapshots.count
                return MaintenanceTaskDescriptor(
                    id: taskID,
                    badgeText: count == 0
                        ? L("当前 0 个快照 · 无需清理")
                        : L("发现 %ld 个快照", count),
                    isDisabled: count == 0
                )
            case .spotlightIndex:
                return MaintenanceTaskDescriptor(
                    id: taskID,
                    badgeText: spotlightStatus.isEnabled ? L("已启用") : L("已停用"),
                    isDisabled: false
                )
            default:
                return MaintenanceTaskDescriptor(
                    id: taskID,
                    badgeText: nil,
                    isDisabled: false
                )
            }
        }
    }

    func descriptor(for id: MaintenanceTaskID) -> MaintenanceTaskDescriptor {
        tasks.first(where: { $0.id == id })
            ?? MaintenanceTaskDescriptor(id: id, badgeText: nil, isDisabled: false)
    }
}

// MARK: - 板块 3：隐藏系统大资产透视与清理

struct AerialWallpaperAsset: Equatable, Sendable {
    let directoryPath: String
    let videoCount: Int
    let bytes: Int64

    var isCleanable: Bool { bytes > 0 }
}

struct SystemUpdateLeftoverAsset: Equatable, Sendable {
    let directoryPath: String
    let itemCount: Int
    let bytes: Int64

    var hasNotableLeftovers: Bool { bytes > 10 * 1024 * 1024 }
}

struct SystemFontDictionaryAsset: Equatable, Sendable {
    let fontsPath: String
    let fontsBytes: Int64
    let dictionariesPath: String
    let dictionariesBytes: Int64
}

struct TempAndAPFSSnapshot: Equatable, Sendable {
    let varFoldersPath: String
    let varFoldersBytes: Int64
    let volumeName: String
    let totalBytes: Int64
    let usedBytes: Int64
    let purgeableBytes: Int64
    let availableBytes: Int64
}

struct SystemLargeAssetsSnapshot: Equatable, Sendable {
    let aerialWallpaper: AerialWallpaperAsset
    let systemUpdates: SystemUpdateLeftoverAsset
    let fontsAndDictionaries: SystemFontDictionaryAsset
    let tempAndAPFS: TempAndAPFSSnapshot
}

// MARK: - 板块 4：第三方后台启动项与孤儿启动项

enum LaunchAgentScope: String, CaseIterable, Identifiable, Sendable {
    case userAgent
    case systemAgent
    case systemDaemon

    var id: Self { self }

    var requiresElevation: Bool {
        self != .userAgent
    }

    var shortTitle: String {
        switch self {
        case .userAgent: L("用户")
        case .systemAgent, .systemDaemon: L("系统")
        }
    }

    var fullPathLabel: String {
        switch self {
        case .userAgent: L("用户 ~/Library/LaunchAgents")
        case .systemAgent: L("系统 /Library/LaunchAgents")
        case .systemDaemon: L("系统 /Library/LaunchDaemons")
        }
    }

    var symbol: String {
        switch self {
        case .userAgent: "person.fill"
        case .systemAgent, .systemDaemon: "desktopcomputer"
        }
    }
}

struct LaunchAgentItem: Identifiable, Equatable, Sendable {
    var id: String { plistPath }
    let label: String
    let plistPath: String
    let scope: LaunchAgentScope
    let executablePath: String?
    let executableExists: Bool
    let isOrphan: Bool
    let runAtLoad: Bool
    let keepAlive: Bool
    let isDisabled: Bool
    let isRunning: Bool
    let pid: Int32?
    let rssBytes: Int64
}

// MARK: - 板块 5：场景预设、批处理计划、执行报告与总快照

enum SystemMaintenancePreset: String, CaseIterable, Identifiable, Sendable {
    case dailyNoPassword
    case networkAndLag
    case siriSilenceAndTrim

    var id: Self { self }

    var title: String {
        switch self {
        case .dailyNoPassword: L("日常轻维护（免密）")
        case .networkAndLag: L("网络与卡顿修复")
        case .siriSilenceAndTrim: L("Siri 彻底静默与瘦身")
        }
    }

    var symbol: String {
        switch self {
        case .dailyNoPassword: "leaf.fill"
        case .networkAndLag: "network"
        case .siriSilenceAndTrim: "waveform.slash"
        }
    }
}

enum MaintenanceTaskRunStatus: String, Equatable, Sendable {
    case pending
    case running
    case succeeded
    case skipped
    case failed
}

struct MaintenanceStepResult: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let status: MaintenanceTaskRunStatus
    let durationSeconds: TimeInterval
    let freedBytes: Int64
    let reclaimedMemoryBytes: Int64
    let detailMessage: String
}

struct SystemMaintenanceRunReport: Equatable, Sendable {
    let finishedAt: Date
    let steps: [MaintenanceStepResult]
    let totalFreedBytes: Int64
    let totalReclaimedMemoryBytes: Int64
    let succeededCount: Int
    let skippedCount: Int
    let failedCount: Int
    let usedElevation: Bool
}

struct SystemMaintenanceBatchPlan: Equatable, Sendable {
    var selectedCacheIDs: Set<MaintenanceTaskID> = []
    var includeAerialWallpaper = false
    var includeSiriSilence = false
    var includeSiriUserCache = false
    var includeSiriProcessTrim = false
    var selectedSystemModelIDs: Set<String> = []

    static let empty = SystemMaintenanceBatchPlan()

    func selectedCount(snapshot: SystemMaintenanceSnapshot?) -> Int {
        var count = 0
        for id in selectedCacheIDs {
            if let snapshot, id == .timeMachineSnapshots, snapshot.caches.timeMachineSnapshots.count == 0 {
                continue
            }
            count += 1
        }
        if includeAerialWallpaper, snapshot?.assets.aerialWallpaper.isCleanable ?? true {
            count += 1
        }
        if includeSiriSilence { count += 1 }
        if includeSiriUserCache { count += 1 }
        if includeSiriProcessTrim { count += 1 }
        if let snapshot, !snapshot.siri.sipEnabled {
            count += selectedSystemModelIDs.count
        }
        return count
    }

    func requiresElevation(snapshot: SystemMaintenanceSnapshot) -> Bool {
        for id in selectedCacheIDs where id.requiresElevation {
            if id == .timeMachineSnapshots && snapshot.caches.timeMachineSnapshots.count == 0 {
                continue
            }
            return true
        }
        if includeAerialWallpaper && snapshot.assets.aerialWallpaper.isCleanable {
            return true
        }
        if !snapshot.siri.sipEnabled && !selectedSystemModelIDs.isEmpty {
            return true
        }
        return false
    }

    func estimatedReclaimBytes(snapshot: SystemMaintenanceSnapshot) -> Int64 {
        var total: Int64 = 0
        if includeSiriUserCache {
            total += snapshot.siri.userCacheTotalBytes
        }
        if includeAerialWallpaper && snapshot.assets.aerialWallpaper.isCleanable {
            total += snapshot.assets.aerialWallpaper.bytes
        }
        if !snapshot.siri.sipEnabled && !selectedSystemModelIDs.isEmpty {
            for model in snapshot.siri.systemModels where selectedSystemModelIDs.contains(model.id) {
                total += model.bytes
            }
        }
        return total
    }

    static func presetSelection(
        for preset: SystemMaintenancePreset,
        snapshot: SystemMaintenanceSnapshot
    ) -> SystemMaintenanceBatchPlan {
        switch preset {
        case .dailyNoPassword:
            return SystemMaintenanceBatchPlan(
                selectedCacheIDs: Set(MaintenanceTaskID.passwordlessTasks),
                includeAerialWallpaper: false,
                includeSiriSilence: false,
                includeSiriUserCache: false,
                includeSiriProcessTrim: false,
                selectedSystemModelIDs: []
            )

        case .networkAndLag:
            var caches: Set<MaintenanceTaskID> = [.dnsCache, .launchServices]
            if snapshot.caches.timeMachineSnapshots.count > 0 {
                caches.insert(.timeMachineSnapshots)
            }
            if snapshot.caches.memoryPressure.shouldAutoSelectInLagPreset {
                caches.insert(.inactiveMemory)
            }
            return SystemMaintenanceBatchPlan(
                selectedCacheIDs: caches,
                includeAerialWallpaper: false,
                includeSiriSilence: false,
                includeSiriUserCache: false,
                includeSiriProcessTrim: false,
                selectedSystemModelIDs: []
            )

        case .siriSilenceAndTrim:
            // 任何预设与 SIP 关闭解锁态下，均绝不自动勾选共享语音识别模型。
            var preselectedModels: Set<String> = []
            if !snapshot.siri.sipEnabled {
                for model in snapshot.siri.systemModels
                where (model.category == .siriCore || model.category == .siriVoice)
                    && !model.isSharedSpeechDependency
                {
                    preselectedModels.insert(model.id)
                }
            }
            return SystemMaintenanceBatchPlan(
                selectedCacheIDs: [],
                includeAerialWallpaper: false,
                includeSiriSilence: true,
                includeSiriUserCache: true,
                includeSiriProcessTrim: true,
                selectedSystemModelIDs: preselectedModels
            )
        }
    }
}

struct SystemMaintenanceSnapshot: Equatable, Sendable {
    let scannedAt: Date
    let siri: SiriControlSnapshot
    let caches: CacheMaintenanceSnapshot
    let assets: SystemLargeAssetsSnapshot
    let launchAgents: [LaunchAgentItem]

    var reclaimableBytes: Int64 {
        siri.userCacheTotalBytes + assets.aerialWallpaper.bytes
    }

    var orphanLaunchAgentCount: Int {
        launchAgents.filter(\.isOrphan).count
    }

    var passwordlessAvailableCount: Int {
        MaintenanceTaskID.passwordlessTasks.count
    }
}
