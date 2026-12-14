// SPDX-License-Identifier: MIT

import AppKit
import Carbon
import Combine

/// 系统已启用的键盘输入源选项。
struct InputSourceOption: Identifiable, Equatable {
    let id: String
    let name: String
}

/// 按应用自动切换输入法：支持“按应用固定规则”与“自动记忆各应用上次输入法”。
/// 所有 Text Input Sources 调用严格在主线程执行；关闭时移除观察者，零后台开销。
@MainActor
final class InputSourceSwitcher: ObservableObject {
    private(set) static var isInstantiated = false
    static let shared = InputSourceSwitcher()

    private static let rememberedDefaultsKey = "prismkit.rememberedInputSources.v1"
    private static let maxRememberedApps = 120

    @Published private(set) var availableSources: [InputSourceOption] = []

    private var enabled = false
    private var indicatorEnabled = false
    private var rememberPerApp = true
    private var rules: [String: String] = [:]
    private var remembered: [String: String] = [:]
    private var rememberedLoaded = false

    private var workspaceObserver: NSObjectProtocol?
    private var inputSourceObserver: NSObjectProtocol?
    private var suppressRememberUntil: TimeInterval = 0
    private var lastHUDShownAt: TimeInterval = 0
    private var lastHUDSourceID: String?
    private var suppressIndicatorSourceID: String?
    private var suppressIndicatorUntil: TimeInterval = 0

    private init() {
        Self.isInstantiated = true
    }

    private func loadRememberedIfNeeded() {
        guard !rememberedLoaded else { return }
        rememberedLoaded = true
        if let saved = UserDefaults.standard.dictionary(forKey: Self.rememberedDefaultsKey) as? [String: String] {
            remembered = saved
        }
    }

    func apply(
        enabled: Bool,
        indicatorEnabled: Bool = false,
        rememberPerApp: Bool,
        rules: [String: String]
    ) {
        self.enabled = enabled
        self.indicatorEnabled = indicatorEnabled
        self.rememberPerApp = rememberPerApp
        self.rules = rules

        if enabled {
            if rememberPerApp { loadRememberedIfNeeded() }
            refreshAvailableSources()
        } else if !indicatorEnabled {
            availableSources.removeAll()
        }
        if enabled || indicatorEnabled {
            installObserversIfNeeded()
        } else {
            removeObserversIfNeeded()
        }
    }

    func clearIdleCache() {
        guard !enabled else { return }
        availableSources.removeAll()
    }

    func stop() {
        apply(enabled: false, indicatorEnabled: false, rememberPerApp: false, rules: [:])
        lastHUDShownAt = 0
        lastHUDSourceID = nil
        suppressIndicatorSourceID = nil
        suppressIndicatorUntil = 0
    }

    func clearRemembered() {
        remembered.removeAll()
        rememberedLoaded = false
        UserDefaults.standard.removeObject(forKey: Self.rememberedDefaultsKey)
    }

    func refreshAvailableSources() {
        let sources = Self.listSelectableInputSources()
        if availableSources != sources {
            availableSources = sources
        }
    }

    /// 供单元测试验证精简输入法浮标名称。
    nonisolated static func shortBadge(for sourceID: String, localizedName: String?) -> String {
        let id = sourceID.lowercased()
        let name = (localizedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = name.lowercased()

        // 繁体中文输入法（注音、仓颉、速成、繁拼）
        if id.contains(".tcim") || id.contains("zhuyin") || id.contains("cangjie") || id.contains("sucheng") || id.contains("bopomofo")
            || lower.contains("繁") || lower.contains("倉頡") || lower.contains("仓颉") || lower.contains("注音") || lower.contains("速成") {
            return L("繁")
        }

        // 简体中文特定方案：双拼 / 五笔 / 拼音 / 通用中文输入法（搜狗、鼠须管/Rime、百度、微信、QQ 等）
        if id.contains("shuangpin") || lower.contains("双拼") {
            return L("双")
        }
        if id.contains("wubi") || id.contains(".wbx") || lower.contains("五笔") {
            return L("五")
        }
        if id.contains("pinyin") || id.contains(".itabc") || lower.contains("拼音") {
            return L("拼")
        }
        if id.contains(".scim") || id.contains("sogou") || id.contains("rime") || id.contains("squirrel")
            || id.contains("baidu") || id.contains("wetype") || id.contains("qqinput") || id.contains("chinese")
            || lower.contains("搜狗") || lower.contains("鼠须管") || lower.contains("微信输入") || lower.contains("百度") || lower.contains("简体") {
            return L("简")
        }

        // 常见英文 / ABC / 美式等拉丁基础键盘布局
        let englishLayoutPrefixes = [
            "com.apple.keylayout.abc",
            "com.apple.keylayout.us",
            "com.apple.keylayout.british",
            "com.apple.keylayout.australian",
            "com.apple.keylayout.canadian",
            "com.apple.keylayout.irish",
            "com.apple.keylayout.colemak",
            "com.apple.keylayout.dvorak",
            "com.apple.keylayout.english",
        ]
        if englishLayoutPrefixes.contains(where: { prefix in
            id == prefix || id.hasPrefix(prefix + "-") || id.hasPrefix(prefix + ".") || id.hasPrefix(prefix + "international")
        })
            || lower == "abc"
            || lower == "u.s."
            || lower == "english"
            || lower.hasPrefix("u.s. ") {
            return L("英")
        }

        // 日语 / 韩语
        if id.contains("kotoeri") || id.contains("japanese") || lower.contains("日") || lower.contains("hiragana") {
            return L("日")
        }
        if id.contains("korean") || id.contains("hangul") || lower.contains("韩") || lower.contains("한") {
            return L("韩")
        }

        // 兜底：优先从本地化名称提炼 1–4 字符短标签，其次取 sourceID 末段。
        let rawFallback = !name.isEmpty
            ? name
            : (sourceID.split(separator: ".").last.map(String.init) ?? "")
        let token = rawFallback
            .components(separatedBy: CharacterSet(charactersIn: " -–—()（）"))
            .first { !$0.isEmpty } ?? rawFallback
        if token.count <= 4 {
            return token.isEmpty ? "⌨" : token
        }
        return String(token.prefix(4))
    }

    /// 供单元测试验证目标输入源解析优先级（固定规则优先于记忆映射）。
    nonisolated static func resolveTargetSourceID(
        bundleID: String,
        rules: [String: String],
        remembered: [String: String],
        rememberPerApp: Bool
    ) -> String? {
        if let explicit = rules[bundleID], !explicit.isEmpty {
            return explicit
        }
        if rememberPerApp, let saved = remembered[bundleID], !saved.isEmpty {
            return saved
        }
        return nil
    }

    private func installObserversIfNeeded() {
        if workspaceObserver == nil {
            workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleID = app?.bundleIdentifier
                MainActor.assumeIsolated {
                    self?.handleAppActivated(bundleID: bundleID)
                }
            }
        }
        if inputSourceObserver == nil {
            inputSourceObserver = DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleInputSourceChanged()
                }
            }
        }
    }

    private func removeObserversIfNeeded() {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
        if let inputSourceObserver {
            DistributedNotificationCenter.default().removeObserver(inputSourceObserver)
            self.inputSourceObserver = nil
        }
    }

    private func handleAppActivated(bundleID: String?) {
        guard let bundleID, !bundleID.isEmpty,
              bundleID != Bundle.main.bundleIdentifier
        else { return }

        let beforeInfo = Self.currentInputSourceInfo()
        var switchedToID: String?

        if enabled,
           let targetID = Self.resolveTargetSourceID(
               bundleID: bundleID,
               rules: rules,
               remembered: remembered,
               rememberPerApp: rememberPerApp
           ),
           beforeInfo?.id != targetID {
            let now = ProcessInfo.processInfo.systemUptime
            suppressRememberUntil = now + 0.45
            if Self.selectInputSource(id: targetID) {
                switchedToID = targetID
                suppressIndicatorSourceID = targetID
                suppressIndicatorUntil = now + 0.30
            }
        }

        guard indicatorEnabled else { return }
        if let switchedToID {
            let name = Self.localizedName(for: switchedToID)
            showIndicatorIfNeeded(sourceID: switchedToID, localizedName: name)
        } else if let beforeInfo {
            showIndicatorIfNeeded(sourceID: beforeInfo.id, localizedName: beforeInfo.name)
        }
    }

    private func handleInputSourceChanged() {
        let now = ProcessInfo.processInfo.systemUptime
        let info = Self.currentInputSourceInfo()

        if indicatorEnabled, let info {
            if info.id == suppressIndicatorSourceID && now < suppressIndicatorUntil {
                // 刚由自动切应用触发的提示不再因延迟系统通知重复闪烁，消费一次后即清除。
                suppressIndicatorSourceID = nil
                suppressIndicatorUntil = 0
            } else {
                suppressIndicatorSourceID = nil
                suppressIndicatorUntil = 0
                showIndicatorIfNeeded(sourceID: info.id, localizedName: info.name)
            }
        }

        guard enabled, rememberPerApp else { return }
        guard now >= suppressRememberUntil else { return }
        guard let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              !bundleID.isEmpty,
              bundleID != Bundle.main.bundleIdentifier,
              rules[bundleID] == nil,
              let currentID = info?.id
        else { return }

        if remembered[bundleID] != currentID {
            remembered[bundleID] = currentID
            if remembered.count > Self.maxRememberedApps, let firstKey = remembered.keys.first {
                remembered.removeValue(forKey: firstKey)
            }
            UserDefaults.standard.set(remembered, forKey: Self.rememberedDefaultsKey)
        }
    }

    private func showIndicatorIfNeeded(sourceID: String, localizedName: String?) {
        let now = ProcessInfo.processInfo.systemUptime
        if sourceID == lastHUDSourceID, now - lastHUDShownAt < 0.15 {
            return
        }
        lastHUDSourceID = sourceID
        lastHUDShownAt = now
        let badge = Self.shortBadge(for: sourceID, localizedName: localizedName)
        InputSourceHUD.show(badge: badge)
    }

    // MARK: - Text Input Sources (TIS) 封装

    static func currentInputSourceID() -> String? {
        currentInputSourceInfo()?.id
    }

    private static func currentInputSourceInfo() -> (id: String, name: String?)? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
        else { return nil }
        let id = Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
        let name = TISGetInputSourceProperty(source, kTISPropertyLocalizedName)
            .map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
        return (id, name)
    }

    private static func localizedName(for id: String) -> String? {
        let filter: [CFString: Any] = [kTISPropertyInputSourceID: id]
        guard let list = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource],
              let source = list.first,
              let namePtr = TISGetInputSourceProperty(source, kTISPropertyLocalizedName)
        else { return nil }
        return Unmanaged<CFString>.fromOpaque(namePtr).takeUnretainedValue() as String
    }

    static func listSelectableInputSources() -> [InputSourceOption] {
        let filter: [CFString: Any] = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as Any,
            kTISPropertyInputSourceIsSelectCapable: true,
            kTISPropertyInputSourceIsEnabled: true,
        ]
        guard let list = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource] else {
            return []
        }
        var seen: Set<String> = []
        var result: [InputSourceOption] = []
        for source in list {
            guard let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
                  let namePtr = TISGetInputSourceProperty(source, kTISPropertyLocalizedName)
            else { continue }
            let id = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
            let name = Unmanaged<CFString>.fromOpaque(namePtr).takeUnretainedValue() as String
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            result.append(InputSourceOption(id: id, name: name))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @discardableResult
    static func selectInputSource(id: String) -> Bool {
        let filter: [CFString: Any] = [
            kTISPropertyInputSourceID: id,
            kTISPropertyInputSourceIsSelectCapable: true,
        ]
        guard let list = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource],
              let target = list.first
        else { return false }
        return TISSelectInputSource(target) == noErr
    }
}
