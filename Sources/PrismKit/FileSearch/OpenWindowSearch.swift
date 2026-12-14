// SPDX-License-Identifier: MIT

import AppKit
import ApplicationServices

/// 搜索面板展示的已打开应用窗口条目。
struct OpenWindowItem: Equatable, Identifiable {
    let id: String
    let pid: pid_t
    let appName: String
    let bundleID: String?
    let windowTitle: String
    let appIcon: NSImage?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.pid == rhs.pid
            && lhs.appName == rhs.appName
            && lhs.bundleID == rhs.bundleID
            && lhs.windowTitle == rhs.windowTitle
    }
}

/// 按需读取并筛选已打开窗口（仅在搜索会话开启或查询时快照，零后台轮询）。
enum OpenWindowSearch {
    private static let appTimeoutSeconds: Float = 0.06
    private static let windowTimeoutSeconds: Float = 0.04
    private static let minWindowSize = CGSize(width: 80, height: 60)

    /// 采集当前已打开的常规应用窗口列表。仅在辅助功能已授权时查询 AX，绝不触发系统授权弹窗。
    @MainActor
    static func snapshot() -> [OpenWindowItem] {
        guard AXIsProcessTrusted() else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var items: [OpenWindowItem] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  !app.isTerminated,
                  app.processIdentifier != ownPID
            else { continue }

            let pid = app.processIdentifier
            let appName = resolvedAppName(for: app)
            guard !appName.isEmpty else { continue }

            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, appTimeoutSeconds)
            let windows = axApp.axElements(kAXWindowsAttribute)
            guard !windows.isEmpty else { continue }

            let icon = app.icon
            for (index, window) in windows.enumerated() {
                AXUIElementSetMessagingTimeout(window, windowTimeoutSeconds)
                if let minimized: Bool = window.value(kAXMinimizedAttribute), minimized {
                    continue
                }
                if let size: CGSize = window.axValue(kAXSizeAttribute, type: .cgSize),
                   size.width < minWindowSize.width || size.height < minWindowSize.height {
                    continue
                }
                guard let rawTitle = window.string(kAXTitleAttribute) else { continue }
                let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }

                items.append(OpenWindowItem(
                    id: "\(pid):\(index)",
                    pid: pid,
                    appName: appName,
                    bundleID: app.bundleIdentifier,
                    windowTitle: title,
                    appIcon: icon
                ))
            }
        }
        return items
    }

    /// 纯本地筛选窗口：支持窗口标题、应用名称的子串匹配与 `PinyinIndex` 拼音/首字母匹配。
    nonisolated static func filter(_ items: [OpenWindowItem], query: String, limit: Int = 5) -> [OpenWindowItem] {
        guard limit > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map { PinyinIndex.Query(String($0)) }
        guard !tokens.isEmpty else { return [] }

        let fullQuery = trimmed.lowercased()
        var scored: [(score: Int, index: Int, item: OpenWindowItem)] = []
        scored.reserveCapacity(min(items.count, limit))

        for (index, item) in items.enumerated() {
            guard let score = matchScore(item: item, fullQuery: fullQuery, tokens: tokens) else { continue }
            scored.append((score, index, item))
        }

        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.index < $1.index
        }
        return scored.prefix(limit).map(\.item)
    }

    /// 激活所属应用并将目标窗口置前聚焦。
    @MainActor
    static func focus(_ item: OpenWindowItem) {
        guard let app = NSRunningApplication(processIdentifier: item.pid), !app.isTerminated else { return }

        if AXIsProcessTrusted() {
            let axApp = AXUIElementCreateApplication(item.pid)
            AXUIElementSetMessagingTimeout(axApp, 0.08)
            let windows = axApp.axElements(kAXWindowsAttribute)
            let target = matchingWindow(for: item, in: windows)
            if let target {
                AXUIElementSetMessagingTimeout(target, 0.08)
                AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(target, kAXRaiseAction as CFString)
            }
        }
        app.activate()
    }

    private static func resolvedAppName(for app: NSRunningApplication) -> String {
        if let localized = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines), !localized.isEmpty {
            return localized
        }
        if let url = app.bundleURL {
            var name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name.removeLast(4) }
            if !name.isEmpty { return name }
        }
        return app.bundleIdentifier ?? ""
    }

    private static func matchingWindow(for item: OpenWindowItem, in windows: [AXUIElement]) -> AXUIElement? {
        for window in windows {
            AXUIElementSetMessagingTimeout(window, windowTimeoutSeconds)
            let title = window.string(kAXTitleAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if title == item.windowTitle {
                return window
            }
        }
        if let suffix = item.id.split(separator: ":").last,
           let index = Int(suffix),
           windows.indices.contains(index) {
            return windows[index]
        }
        return windows.first
    }

    private nonisolated static func matchScore(item: OpenWindowItem, fullQuery: String, tokens: [PinyinIndex.Query]) -> Int? {
        let titleLower = item.windowTitle.lowercased()
        let appLower = item.appName.lowercased()

        var titleIndex: PinyinIndex?
        var appIndex: PinyinIndex?
        func getTitlePinyin() -> PinyinIndex {
            if let existing = titleIndex { return existing }
            let created = PinyinIndex(text: item.windowTitle)
            titleIndex = created
            return created
        }
        func getAppPinyin() -> PinyinIndex {
            if let existing = appIndex { return existing }
            let created = PinyinIndex(text: item.appName)
            appIndex = created
            return created
        }

        var totalScore = 0
        for token in tokens {
            if token.matchesText(titleLower) {
                totalScore += titleLower.hasPrefix(token.lower) ? 100 : 75
            } else if token.matchesText(appLower) {
                totalScore += appLower.hasPrefix(token.lower) ? 85 : 65
            } else if getTitlePinyin().matches(token) {
                totalScore += 50
            } else if getAppPinyin().matches(token) {
                totalScore += 40
            } else {
                return nil
            }
        }

        if titleLower == fullQuery || appLower == fullQuery {
            totalScore += 120
        } else if titleLower.hasPrefix(fullQuery) || appLower.hasPrefix(fullQuery) {
            totalScore += 40
        }
        return totalScore
    }
}
