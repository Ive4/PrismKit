// SPDX-License-Identifier: MIT

import Foundation

/// 防误触退出状态机（纯状态机，供单元测试与多线程事件拦截共用）。
struct QuitGuardState {
    enum Mode: Equatable {
        case doubleTap
        case hold

        init(_ mode: QuitGuardMode) {
            switch mode {
            case .doubleTap: self = .doubleTap
            case .hold: self = .hold
            }
        }
    }

    enum Outcome: Equatable {
        case allow
        case swallowWithHint
        case swallowSilent
    }

    static let doubleTapWindow: TimeInterval = 0.65
    static let holdDuration: TimeInterval = 0.50

    /// Finder、登录窗口等系统核心进程绝不拦截 ⌘Q。
    static let builtInExcludedBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.loginwindow",
    ]

    private var lastTapAt: TimeInterval?
    private var lastTapBundleID: String?

    private var holdStart: TimeInterval?
    private var holdBundleID: String?
    private var holdAllowedUntilKeyUp = false

    mutating func reset() {
        lastTapAt = nil
        lastTapBundleID = nil
        holdStart = nil
        holdBundleID = nil
        holdAllowedUntilKeyUp = false
    }

    static func isExcluded(
        bundleID: String?,
        excludedBundleIDs: [String],
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return true }
        if builtInExcludedBundleIDs.contains(bundleID) { return true }
        if let ownBundleID, !ownBundleID.isEmpty, bundleID == ownBundleID { return true }
        return excludedBundleIDs.contains(bundleID)
    }

    mutating func evaluate(
        bundleID: String?,
        isRepeat: Bool,
        isKeyDown: Bool,
        at now: TimeInterval,
        mode: Mode,
        excludedBundleIDs: [String],
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> Outcome {
        if Self.isExcluded(bundleID: bundleID, excludedBundleIDs: excludedBundleIDs, ownBundleID: ownBundleID) {
            reset()
            return .allow
        }

        switch mode {
        case .doubleTap:
            holdStart = nil
            holdBundleID = nil
            holdAllowedUntilKeyUp = false

            if !isKeyDown {
                // 等待第二次按下期间吞掉第一次的松键，放行时匹配松键。
                return lastTapAt != nil ? .swallowSilent : .allow
            }
            if isRepeat {
                return .swallowSilent
            }
            if let previous = lastTapAt,
               lastTapBundleID == bundleID,
               now - previous <= Self.doubleTapWindow {
                lastTapAt = nil
                lastTapBundleID = nil
                return .allow
            }
            lastTapAt = now
            lastTapBundleID = bundleID
            return .swallowWithHint

        case .hold:
            lastTapAt = nil
            lastTapBundleID = nil

            if !isKeyDown {
                let allowed = holdAllowedUntilKeyUp
                holdStart = nil
                holdBundleID = nil
                holdAllowedUntilKeyUp = false
                return allowed ? .allow : .swallowSilent
            }

            if !isRepeat {
                holdStart = now
                holdBundleID = bundleID
                holdAllowedUntilKeyUp = false
                return .swallowWithHint
            }

            if holdAllowedUntilKeyUp {
                return .swallowSilent
            }

            if let start = holdStart, holdBundleID == bundleID {
                if now - start >= Self.holdDuration {
                    holdStart = nil
                    holdBundleID = nil
                    holdAllowedUntilKeyUp = true
                    return .allow
                }
                return .swallowSilent
            }

            // 前台应用切换或中途切入时的首次重复键，重新开始计时。
            holdStart = now
            holdBundleID = bundleID
            holdAllowedUntilKeyUp = false
            return .swallowWithHint
        }
    }
}

/// 线程安全的防误触退出守卫，供事件拦截线程直接调用。
final class QuitGuard {
    struct Config: Equatable {
        var enabled: Bool
        var mode: QuitGuardState.Mode
        var excludedBundleIDs: [String]

        init(enabled: Bool, mode: QuitGuardState.Mode, excludedBundleIDs: [String]) {
            self.enabled = enabled
            self.mode = mode
            self.excludedBundleIDs = excludedBundleIDs
        }

        init(_ config: SystemEnhancementsConfig) {
            self.enabled = config.quitGuardEnabled
            self.mode = QuitGuardState.Mode(config.quitGuardMode)
            self.excludedBundleIDs = config.quitGuardExcludedApps
        }
    }

    private let state = Locked(QuitGuardState())

    func evaluate(
        bundleID: String?,
        isRepeat: Bool,
        isKeyDown: Bool,
        at now: TimeInterval,
        config: Config,
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> QuitGuardState.Outcome {
        guard config.enabled else {
            state.update { $0.reset() }
            return .allow
        }
        return state.update {
            $0.evaluate(
                bundleID: bundleID,
                isRepeat: isRepeat,
                isKeyDown: isKeyDown,
                at: now,
                mode: config.mode,
                excludedBundleIDs: config.excludedBundleIDs,
                ownBundleID: ownBundleID
            )
        }
    }

    func evaluate(
        bundleID: String?,
        isRepeat: Bool,
        isKeyDown: Bool,
        at now: TimeInterval,
        config: SystemEnhancementsConfig,
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> QuitGuardState.Outcome {
        evaluate(
            bundleID: bundleID,
            isRepeat: isRepeat,
            isKeyDown: isKeyDown,
            at: now,
            config: Config(config),
            ownBundleID: ownBundleID
        )
    }

    func reset() {
        state.update { $0.reset() }
    }

    static func hintText(appName: String, mode: QuitGuardMode) -> String {
        let displayName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        switch mode {
        case .doubleTap:
            return displayName.isEmpty ? L("再按一次 ⌘Q 退出") : L("再按一次 ⌘Q 退出 %@", displayName)
        case .hold:
            return displayName.isEmpty ? L("长按 ⌘Q 0.5 秒退出") : L("长按 ⌘Q 0.5 秒退出 %@", displayName)
        }
    }
}
