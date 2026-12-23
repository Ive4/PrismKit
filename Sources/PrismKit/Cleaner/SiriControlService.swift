// SPDX-License-Identifier: MIT

import AppKit
import Darwin
import Foundation
#if canImport(Speech)
import Speech
#endif

struct SiriControlService: Sendable {
    struct ModelCatalogEntry: Sendable {
        let directoryName: String
        let displayName: String
        let category: SiriAssetCategory
        let isSharedSpeechDependency: Bool
        let dependencyWarning: String?
        let impactNote: String
    }

    static let sharedSpeechModelDirectoryName = "com_apple_MobileAsset_UAF_Speech_AutomaticSpeechRecognition"

    static var modelCatalog: [ModelCatalogEntry] {
        [
            ModelCatalogEntry(
                directoryName: "com_apple_MobileAsset_UAF_Siri_Understanding",
                displayName: L("Siri 语义理解模型"),
                category: .siriCore,
                isSharedSpeechDependency: false,
                dependencyWarning: nil,
                impactNote: L("可随 Siri 停用清理")
            ),
            ModelCatalogEntry(
                directoryName: "com_apple_MobileAsset_UAF_Siri_TextToSpeech",
                displayName: L("Siri 语音合成模型"),
                category: .siriCore,
                isSharedSpeechDependency: false,
                dependencyWarning: nil,
                impactNote: L("影响 Siri 播报音色")
            ),
            ModelCatalogEntry(
                directoryName: sharedSpeechModelDirectoryName,
                displayName: L("离线语音识别模型"),
                category: .sharedDependency,
                isSharedSpeechDependency: true,
                dependencyWarning: L("PrismKit 苹果语音输入与系统听写依赖"),
                impactNote: L("影响系统听写与 PrismKit Apple 语音输入")
            ),
            ModelCatalogEntry(
                directoryName: "com_apple_MobileAsset_UAF_Siri_UnderstandingASRHammer",
                displayName: L("Siri ASR 辅助模型"),
                category: .siriVoice,
                isSharedSpeechDependency: false,
                dependencyWarning: nil,
                impactNote: L("可按需清理")
            ),
            ModelCatalogEntry(
                directoryName: "com_apple_MobileAsset_UAF_LinguisticData",
                displayName: L("语言基础数据"),
                category: .systemLanguage,
                isSharedSpeechDependency: false,
                dependencyWarning: nil,
                impactNote: L("影响离线拼写与分词建议")
            ),
            ModelCatalogEntry(
                directoryName: "com_apple_MobileAsset_UAF_Photos_MagicCleanup",
                displayName: L("照片智能消除模型"),
                category: .appleIntelligence,
                isSharedSpeechDependency: false,
                dependencyWarning: nil,
                impactNote: L("影响「照片」消除工具")
            ),
            ModelCatalogEntry(
                directoryName: "com_apple_MobileAsset_CN_Guardrail",
                displayName: L("内容安全护栏模型"),
                category: .safetyGuardrail,
                isSharedSpeechDependency: false,
                dependencyWarning: nil,
                impactNote: L("影响区域安全校验策略")
            ),
            ModelCatalogEntry(
                directoryName: "com_apple_MobileAsset_CN_GuardrailFramework",
                displayName: L("内容安全护栏模型"),
                category: .safetyGuardrail,
                isSharedSpeechDependency: false,
                dependencyWarning: nil,
                impactNote: L("影响区域安全校验策略")
            ),
            ModelCatalogEntry(
                directoryName: "com_apple_MobileAsset_UAF_SearchQueryUnderstanding",
                displayName: L("搜索语义理解模型"),
                category: .searchSuggestions,
                isSharedSpeechDependency: false,
                dependencyWarning: nil,
                impactNote: L("影响 Spotlight 自然语言检索")
            ),
            ModelCatalogEntry(
                directoryName: "com_apple_MobileAsset_TTSAXResourceModelAssets",
                displayName: L("辅助朗读音色"),
                category: .accessibility,
                isSharedSpeechDependency: false,
                dependencyWarning: nil,
                impactNote: L("影响「朗读内容」离线语音")
            ),
            ModelCatalogEntry(
                directoryName: "com_apple_MobileAsset_UAF_Translation_Assets",
                displayName: L("系统离线翻译模型"),
                category: .translation,
                isSharedSpeechDependency: false,
                dependencyWarning: nil,
                impactNote: L("影响系统原生离线翻译")
            ),
        ]
    }

    static let allowlistedModelNames: Set<String> = Set(modelCatalog.map(\.directoryName))

    static let targetProcessNames: Set<String> = [
        "siri",
        "siri ai",
        "assistantd",
        "assistant_service",
        "assistant_cdmd",
        "corespeechd",
        "sirittsd",
        "siriactionsd",
        "siriinferenced",
        "siriknowledged",
        "intelligenceflowd",
        "intelligencecontextd",
        "intelligenceplatformd",
        "intelligencetasksd",
        "generativeexperiencesd",
        "visualintelligenced",
        "com.apple.siri.embeddedspeech",
        "speechmaintenanced",
        "siriausp",
    ]

    let executor: any SystemCommandExecuting
    let homeDirectory: URL
    let assetsV2Directory: URL
    let currentUID: uid_t
    let processReleaseDelayNanoseconds: UInt64

    init(
        executor: any SystemCommandExecuting = LiveSystemCommandExecutor(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        assetsV2Directory: URL = URL(fileURLWithPath: "/System/Library/AssetsV2", isDirectory: true),
        currentUID: uid_t = Darwin.getuid(),
        processReleaseDelayNanoseconds: UInt64 = 1_500_000_000
    ) {
        self.executor = executor
        self.homeDirectory = homeDirectory
        self.assetsV2Directory = assetsV2Directory
        self.currentUID = currentUID
        self.processReleaseDelayNanoseconds = processReleaseDelayNanoseconds
    }

    // MARK: - SIP 与 UF_RESTRICTED 检查

    /// 解析 `/usr/bin/csrutil status` 输出；任何未知或异常输出一律保守按 SIP 开启处理。
    static func parseSIPStatus(from output: String, exitCode: Int32) -> Bool {
        guard exitCode == 0 else { return true }
        let lower = output.lowercased()
        if lower.contains("enabled") || lower.contains("custom") {
            return true
        }
        if lower.contains("status: disabled") {
            return false
        }
        return true
    }

    static func hasRestrictedFlag(atPath path: String) -> Bool {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (st.st_flags & UInt32(SF_RESTRICTED)) != 0
    }

    static func isAllowlistedSystemModelName(_ name: String) -> Bool {
        allowlistedModelNames.contains(name)
    }

    func checkSIPEnabled() async -> Bool {
        let output = await executor.run(
            executable: "/usr/bin/csrutil",
            arguments: ["status"],
            timeoutSeconds: 10
        )
        return Self.parseSIPStatus(from: output.combinedOutput, exitCode: output.exitCode)
    }

    // MARK: - 实时体检

    func inspect(voiceInputConfig: VoiceInputConfig) async -> SiriControlSnapshot {
        async let sipTask = checkSIPEnabled()
        async let prefsTask = readPreferences()
        async let procsTask = scanProcesses()
        async let userCachesTask = scanUserCaches()
        async let modelsTask = scanSystemModels()
        async let localesTask = inspectReservedLocales(voiceInputConfig: voiceInputConfig)

        return await SiriControlSnapshot(
            sipEnabled: sipTask,
            preferences: prefsTask,
            processes: procsTask,
            userCaches: userCachesTask,
            systemModels: modelsTask,
            reservedLocales: localesTask
        )
    }

    // MARK: - 偏好读写（免密）

    func readPreferences() async -> SiriPreferenceState {
        async let assistant = readBoolDefault(domain: "com.apple.assistant.support", key: "Assistant Enabled")
        async let menuVisible = readBoolDefault(domain: "com.apple.Siri", key: "StatusMenuVisible")
        async let voiceTrigger = readBoolDefault(domain: "com.apple.Siri", key: "VoiceTriggerUserEnabled")
        async let typeToSiri = readBoolDefault(domain: "com.apple.Siri", key: "TypeToSiriEnabled")
        async let lockscreen = readBoolDefault(domain: "com.apple.Siri", key: "LockscreenEnabled")
        async let suggestions = readBoolDefault(domain: "com.apple.suggestions", key: "SuggestionsAppLibraryEnabled")
        async let optIn = readCloudOptInSummary()

        return await SiriPreferenceState(
            assistantEnabled: assistant,
            statusMenuVisible: menuVisible,
            voiceTriggerEnabled: voiceTrigger,
            typeToSiriEnabled: typeToSiri,
            lockscreenEnabled: lockscreen,
            suggestionsEnabled: suggestions,
            appleIntelligenceOptInSummary: optIn
        )
    }

    private func readBoolDefault(domain: String, key: String) async -> Bool {
        let output = await executor.run(
            executable: "/usr/bin/defaults",
            arguments: ["read", domain, key],
            timeoutSeconds: 8
        )
        guard output.exitCode == 0 else { return false }
        let trimmed = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed == "1" || trimmed == "true" || trimmed == "yes"
    }

    private func readCloudOptInSummary() async -> String {
        let output = await executor.run(
            executable: "/usr/bin/defaults",
            arguments: ["read", "com.apple.CloudSubscriptionFeatures.optIn"],
            timeoutSeconds: 8
        )
        guard output.exitCode == 0 else { return L("未开启或无记录") }
        let lines = output.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.contains("=") }
        guard !lines.isEmpty else { return L("未开启或无记录") }
        let optedIn = lines.contains { line in
            line.hasSuffix("= 1;") || line.hasSuffix("= 1")
        }
        return optedIn ? L("已加入订阅特性") : L("已关闭订阅特性")
    }

    @discardableResult
    func setPreference(_ key: SiriPreferenceToggleKey, enabled: Bool) async -> Bool {
        let result = await executor.run(
            executable: "/usr/bin/defaults",
            arguments: ["write", key.domain, key.defaultsKey, "-bool", enabled ? "true" : "false"],
            timeoutSeconds: 10
        )
        _ = await executor.run(
            executable: "/usr/bin/killall",
            arguments: ["cfprefsd"],
            timeoutSeconds: 8
        )
        return result.exitCode == 0
    }

    @discardableResult
    func silenceAllSiri() async -> (succeeded: Bool, failedKeys: [SiriPreferenceToggleKey]) {
        var failed: [SiriPreferenceToggleKey] = []
        let targets: [(String, String, Bool)] = [
            ("com.apple.assistant.support", "Assistant Enabled", false),
            ("com.apple.Siri", "VoiceTriggerUserEnabled", false),
            ("com.apple.Siri", "LockscreenEnabled", false),
            ("com.apple.Siri", "StatusMenuVisible", false),
            ("com.apple.Siri", "TypeToSiriEnabled", false),
            ("com.apple.suggestions", "SuggestionsAppLibraryEnabled", false),
        ]
        for (domain, defaultsKey, value) in targets {
            let result = await executor.run(
                executable: "/usr/bin/defaults",
                arguments: ["write", domain, defaultsKey, "-bool", value ? "true" : "false"],
                timeoutSeconds: 10
            )
            if result.exitCode != 0 {
                if let matched = SiriPreferenceToggleKey.allCases.first(where: { $0.domain == domain && $0.defaultsKey == defaultsKey }) {
                    failed.append(matched)
                }
            }
        }
        _ = await executor.run(
            executable: "/usr/bin/killall",
            arguments: ["cfprefsd"],
            timeoutSeconds: 8
        )
        return (failed.isEmpty, failed)
    }

    @discardableResult
    func restoreDefaults() async -> Bool {
        let defaultsTargets: [(String, String, Bool)] = [
            ("com.apple.assistant.support", "Assistant Enabled", true),
            ("com.apple.Siri", "StatusMenuVisible", true),
            ("com.apple.suggestions", "SuggestionsAppLibraryEnabled", true),
        ]
        var allOK = true
        for (domain, key, value) in defaultsTargets {
            let res = await executor.run(
                executable: "/usr/bin/defaults",
                arguments: ["write", domain, key, "-bool", value ? "true" : "false"],
                timeoutSeconds: 10
            )
            if res.exitCode != 0 { allOK = false }
        }
        _ = await executor.run(
            executable: "/usr/bin/killall",
            arguments: ["cfprefsd"],
            timeoutSeconds: 8
        )
        return allOK
    }

    // MARK: - 当前 UID 可恢复 Siri 进程（免密）

    static func parseProcesses(from psOutput: String) -> [SiriProcessInfo] {
        var result: [SiriProcessInfo] = []
        for rawLine in psOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count == 3,
                  let pid = Int32(parts[0]),
                  let rssKiB = Int64(parts[1])
            else { continue }
            let comm = String(parts[2]).trimmingCharacters(in: .whitespaces)
            let baseName = (comm as NSString).lastPathComponent
            let lowerName = baseName.lowercased()
            guard targetProcessNames.contains(lowerName) else { continue }
            result.append(SiriProcessInfo(
                pid: pid,
                name: baseName,
                executablePath: comm,
                rssBytes: max(0, rssKiB) * 1024
            ))
        }
        return result.sorted { lhs, rhs in
            if lhs.rssBytes != rhs.rssBytes { return lhs.rssBytes > rhs.rssBytes }
            return lhs.pid < rhs.pid
        }
    }

    func scanProcesses() async -> [SiriProcessInfo] {
        let output = await executor.run(
            executable: "/bin/ps",
            arguments: ["-u", "\(currentUID)", "-o", "pid=,rss=,comm="],
            timeoutSeconds: 10
        )
        guard output.exitCode == 0 else { return [] }
        return Self.parseProcesses(from: output.stdout)
    }

    func releaseIdleProcesses() async -> SiriProcessReleaseResult {
        // 仅向当前 UID 可恢复进程发送 SIGTERM，绝不触碰 /System/Library/LaunchAgents。
        let before = await scanProcesses()
        let beforeRSS = before.reduce(Int64(0)) { $0 + max(0, $1.rssBytes) }

        for proc in before {
            _ = executor.sendSignal(SIGTERM, pid: proc.pid)
        }

        if processReleaseDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: processReleaseDelayNanoseconds)
        }

        let after = await scanProcesses()
        let afterRSS = after.reduce(Int64(0)) { $0 + max(0, $1.rssBytes) }
        return SiriProcessReleaseResult(
            beforeCount: before.count,
            afterCount: after.count,
            beforeRSSBytes: beforeRSS,
            afterRSSBytes: afterRSS,
            reclaimedBytes: max(0, beforeRSS - afterRSS)
        )
    }

    // MARK: - 用户态 Siri 缓存（免密）

    func scanUserCaches() async -> [SiriUserCacheItem] {
        let fm = FileManager.default
        let stdHome = CleanerByteCalculator.standardizedPath(homeDirectory.path)
        var candidates: [(title: String, path: String)] = []

        let fixedTargets: [(String, String)] = [
            (L("Siri 助手数据"), "\(stdHome)/Library/Assistant"),
            (L("Siri 推断缓存"), "\(stdHome)/Library/Application Support/com.apple.siri.inference"),
        ]
        for (title, path) in fixedTargets where fm.fileExists(atPath: path) {
            candidates.append((title, path))
        }

        let cachesDir = "\(stdHome)/Library/Caches"
        if let entries = try? fm.contentsOfDirectory(atPath: cachesDir) {
            let prefixes = ["com.apple.siri", "com.apple.assistant", "com.apple.speech"]
            for entry in entries.sorted() {
                let lower = entry.lowercased()
                if prefixes.contains(where: { lower.hasPrefix($0) }) {
                    let fullPath = "\(cachesDir)/\(entry)"
                    candidates.append((entry, fullPath))
                }
            }
        }

        return await withTaskGroup(of: SiriUserCacheItem.self) { group in
            for item in candidates {
                group.addTask {
                    let bytes = await FastDirectorySizer.directorySize(path: item.path)
                    return SiriUserCacheItem(title: item.title, path: item.path, bytes: bytes)
                }
            }
            var items: [SiriUserCacheItem] = []
            for await item in group {
                items.append(item)
            }
            return items.sorted { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
    }

    func clearUserCaches() async -> (removedCount: Int, freedBytes: Int64, failures: [String]) {
        let fm = FileManager.default
        let stdHome = CleanerByteCalculator.standardizedPath(homeDirectory.path)
        let items = await scanUserCaches()
        var removedCount = 0
        var freedBytes: Int64 = 0
        var failures: [String] = []

        for item in items {
            let stdPath = CleanerByteCalculator.standardizedPath(item.path)
            // 严格限制在当前用户家目录内且绝不触碰 Preferences。
            guard stdPath.hasPrefix(stdHome + "/Library/"),
                  !stdPath.hasPrefix(stdHome + "/Library/Preferences")
            else { continue }

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: stdPath, isDirectory: &isDir) else { continue }

            if isDir.boolValue {
                guard let children = try? fm.contentsOfDirectory(atPath: stdPath) else {
                    failures.append(item.title)
                    continue
                }
                for child in children {
                    let childPath = "\(stdPath)/\(child)"
                    do {
                        try fm.removeItem(atPath: childPath)
                        removedCount += 1
                    } catch {
                        failures.append(child)
                    }
                }
            } else {
                do {
                    try fm.removeItem(atPath: stdPath)
                    removedCount += 1
                } catch {
                    failures.append(item.title)
                }
            }
            let remainingBytes = await FastDirectorySizer.directorySize(path: stdPath)
            freedBytes += max(0, item.bytes - remainingBytes)
        }
        return (removedCount, freedBytes, failures)
    }

    // MARK: - 系统级 MobileAsset / UAF 模型账本

    func scanSystemModels() async -> [SiriSystemModelAsset] {
        let fm = FileManager.default
        let catalogByName = Dictionary(
            uniqueKeysWithValues: Self.modelCatalog.map { ($0.directoryName, $0) }
        )
        let rootPath = assetsV2Directory.path
        guard let entries = try? fm.contentsOfDirectory(atPath: rootPath) else { return [] }

        let matched = entries.compactMap { name -> (ModelCatalogEntry, String)? in
            guard let entry = catalogByName[name] else { return nil }
            return (entry, (rootPath as NSString).appendingPathComponent(name))
        }

        return await withTaskGroup(of: SiriSystemModelAsset.self) { group in
            for (entry, path) in matched {
                group.addTask {
                    let bytes = await FastDirectorySizer.directorySize(path: path)
                    let restricted = Self.hasRestrictedFlag(atPath: path)
                    return SiriSystemModelAsset(
                        directoryName: entry.directoryName,
                        path: path,
                        displayName: entry.displayName,
                        category: entry.category,
                        bytes: bytes,
                        isRestrictedFlagSet: restricted,
                        isSharedSpeechDependency: entry.isSharedSpeechDependency,
                        dependencyWarning: entry.dependencyWarning,
                        impactNote: entry.impactNote
                    )
                }
            }
            var result: [SiriSystemModelAsset] = []
            for await model in group {
                result.append(model)
            }
            return result.sorted { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.directoryName.localizedStandardCompare(rhs.directoryName) == .orderedAscending
            }
        }
    }

    static func buildRecoveryCommands(for models: [SiriSystemModelAsset]) -> String {
        var lines: [String] = [
            "# " + L("仅在 macOS 恢复模式终端可执行以下参考命令"),
            "# " + L("操作前请确认已备份重要数据，删除后不可从废纸篓恢复"),
        ]
        if models.isEmpty {
            lines.append("rm -rf /Volumes/Data/System/Library/AssetsV2/com_apple_MobileAsset_UAF_Siri_Understanding")
            lines.append("rm -rf /Volumes/Data/System/Library/AssetsV2/com_apple_MobileAsset_UAF_Siri_TextToSpeech")
            return lines.joined(separator: "\n")
        }

        for model in models {
            let quotedPath = LiveSystemCommandExecutor.posixShellQuote(
                "/Volumes/Data/System/Library/AssetsV2/\(model.directoryName)"
            )
            if model.isSharedSpeechDependency {
                lines.append("# " + L("谨慎：删除会影响系统听写与 PrismKit Apple 语音输入"))
                lines.append("# rm -rf \(quotedPath)")
            } else {
                lines.append("rm -rf \(quotedPath)")
            }
        }
        return lines.joined(separator: "\n")
    }

    func buildPrivilegedDeleteModelsCommands(
        modelIDs: Set<String>,
        sipEnabled: Bool
    ) -> [String] {
        guard !sipEnabled else { return [] }
        let validIDs = modelIDs
            .filter { Self.isAllowlistedSystemModelName($0) }
            .sorted()
        guard !validIDs.isEmpty else { return [] }

        var commands: [String] = validIDs.map { id in
            let fullPath = (assetsV2Directory.path as NSString).appendingPathComponent(id)
            return "rm -rf \(LiveSystemCommandExecutor.posixShellQuote(fullPath))"
        }
        commands.append("/usr/bin/killall -HUP mobileassetd 2>/dev/null || /usr/bin/killall mobileassetd 2>/dev/null || true")
        return commands
    }

    // MARK: - Speech.AssetInventory 离线语种预约（macOS 26+）

    static func normalizedLocaleKey(_ raw: String) -> String {
        raw.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    static func localesMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalizedLocaleKey(lhs)
        let b = normalizedLocaleKey(rhs)
        if a == b { return true }
        let aParts = a.split(separator: "-")
        let bParts = b.split(separator: "-")
        guard let aLang = aParts.first, let bLang = bParts.first, aLang == bLang else {
            return false
        }
        if aParts.count >= 2 && bParts.count >= 2 {
            return aParts.last == bParts.last
        }
        return true
    }

    func inspectReservedLocales(voiceInputConfig: VoiceInputConfig) async -> SiriReservedLocaleSummary {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            let reserved = await AssetInventory.reservedLocales
            let ids = reserved.map(\.identifier).sorted()
            let protectedID: String?
            if voiceInputConfig.enabled && voiceInputConfig.selectedASRSource == .appleBuiltIn {
                protectedID = AppleSpeechEngine.resolveLocale(preferredLanguage: voiceInputConfig.preferredLanguage).identifier
            } else {
                protectedID = nil
            }
            let displayName = protectedID.flatMap { Locale.current.localizedString(forIdentifier: $0) ?? $0 }
            return SiriReservedLocaleSummary(
                isSupportedOS: true,
                reservedLocaleIDs: ids,
                protectedLocaleID: protectedID,
                protectedLocaleDisplayName: displayName
            )
        }
        #endif
        return .unsupported
    }

    func releaseIdleReservedLocales(voiceInputConfig: VoiceInputConfig) async -> (released: [String], skippedProtected: [String]) {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            let protectedID: String?
            if voiceInputConfig.enabled && voiceInputConfig.selectedASRSource == .appleBuiltIn {
                protectedID = AppleSpeechEngine.resolveLocale(preferredLanguage: voiceInputConfig.preferredLanguage).identifier
            } else {
                protectedID = nil
            }
            let reserved = await AssetInventory.reservedLocales
            var released: [String] = []
            var skipped: [String] = []
            for locale in reserved {
                if let protectedID, Self.localesMatch(locale.identifier, protectedID) {
                    skipped.append(locale.identifier)
                    continue
                }
                if await AssetInventory.release(reservedLocale: locale) {
                    released.append(locale.identifier)
                }
            }
            return (released, skipped)
        }
        #endif
        return ([], [])
    }

    // MARK: - 官方系统设置深链

    @MainActor
    static func openAppleIntelligenceAndSiriSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    static func openSpokenContentSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent"),
           NSWorkspace.shared.open(url)
        {
            return
        }
        if let fallback = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension") {
            NSWorkspace.shared.open(fallback)
        }
    }

    @MainActor
    static func openStorageSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") {
            NSWorkspace.shared.open(url)
        }
    }
}
