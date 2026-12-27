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
    let titleLower: String
    let appLower: String
    let titlePinyin: [UInt8]
    let appPinyin: [UInt8]

    init(
        id: String,
        pid: pid_t,
        appName: String,
        bundleID: String?,
        windowTitle: String,
        appIcon: NSImage?
    ) {
        self.id = id
        self.pid = pid
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.appIcon = appIcon
        self.titleLower = windowTitle.lowercased()
        self.appLower = appName.lowercased()
        self.titlePinyin = PinyinIndex.encodeSyllables(windowTitle)
        self.appPinyin = PinyinIndex.encodeSyllables(appName)
    }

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

    private struct AppCandidate: Sendable {
        let pid: pid_t
        let appName: String
        let bundleID: String?
    }

    private struct RawWindow: Sendable {
        let id: String
        let pid: pid_t
        let appName: String
        let bundleID: String?
        let windowTitle: String
    }

    /// 采集当前已打开的常规应用窗口列表（同步版）。仅在辅助功能已授权时查询 AX，绝不触发系统授权弹窗。
    @MainActor
    static func snapshot() -> [OpenWindowItem] {
        guard AXIsProcessTrusted() else { return [] }
        let candidates = gatherCandidates()
        guard !candidates.isEmpty else { return [] }
        let rawWindows = collectWindows(from: candidates)
        return rawWindows.isEmpty ? [] : attachIcons(to: rawWindows)
    }

    /// 异步采集当前已打开的常规应用窗口列表：跨进程 AX 查询在后台线程执行，避免阻塞呼出首帧。
    @MainActor
    static func snapshotAsync() async -> [OpenWindowItem] {
        guard AXIsProcessTrusted() else { return [] }
        let candidates = gatherCandidates()
        guard !candidates.isEmpty else { return [] }
        let rawWindows = await Task.detached(priority: .userInitiated) {
            collectWindows(from: candidates, isCancelled: { Task.isCancelled })
        }.value
        guard !Task.isCancelled, !rawWindows.isEmpty else { return [] }
        return attachIcons(to: rawWindows)
    }

    @MainActor
    private static func gatherCandidates() -> [AppCandidate] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var candidates: [AppCandidate] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  !app.isTerminated,
                  app.processIdentifier != ownPID
            else { continue }
            let appName = resolvedAppName(for: app)
            guard !appName.isEmpty else { continue }
            candidates.append(AppCandidate(
                pid: app.processIdentifier,
                appName: appName,
                bundleID: app.bundleIdentifier
            ))
        }
        return candidates
    }

    nonisolated private static func collectWindows(
        from candidates: [AppCandidate],
        isCancelled: () -> Bool = { false }
    ) -> [RawWindow] {
        var items: [RawWindow] = []
        for candidate in candidates {
            if isCancelled() { return [] }
            let axApp = AXUIElementCreateApplication(candidate.pid)
            AXUIElementSetMessagingTimeout(axApp, appTimeoutSeconds)
            let windows = axApp.axElements(kAXWindowsAttribute)
            guard !windows.isEmpty else { continue }

            for (index, window) in windows.enumerated() {
                if isCancelled() { return [] }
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

                items.append(RawWindow(
                    id: "\(candidate.pid):\(index)",
                    pid: candidate.pid,
                    appName: candidate.appName,
                    bundleID: candidate.bundleID,
                    windowTitle: title
                ))
            }
        }
        return items
    }

    @MainActor
    private static func attachIcons(to rawWindows: [RawWindow]) -> [OpenWindowItem] {
        var iconByPID: [pid_t: NSImage?] = [:]
        return rawWindows.map { raw in
            let icon: NSImage?
            if let cached = iconByPID[raw.pid] {
                icon = cached
            } else {
                let resolved = AppInfo.icon(raw.bundleID) ?? NSRunningApplication(processIdentifier: raw.pid)?.icon
                iconByPID[raw.pid] = resolved
                icon = resolved
            }
            return OpenWindowItem(
                id: raw.id,
                pid: raw.pid,
                appName: raw.appName,
                bundleID: raw.bundleID,
                windowTitle: raw.windowTitle,
                appIcon: icon
            )
        }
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
        let titleLower = item.titleLower
        let appLower = item.appLower

        var totalScore = 0
        for token in tokens {
            if token.matchesText(titleLower) {
                totalScore += titleLower.hasPrefix(token.lower) ? 100 : 75
            } else if token.matchesText(appLower) {
                totalScore += appLower.hasPrefix(token.lower) ? 85 : 65
            } else if PinyinIndex.matchesEncoded(token, encoded: item.titlePinyin) {
                totalScore += 50
            } else if PinyinIndex.matchesEncoded(token, encoded: item.appPinyin) {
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
