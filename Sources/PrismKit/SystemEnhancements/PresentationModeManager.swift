// SPDX-License-Identifier: MIT

import Combine
import Foundation

/// 演示/会议模式进入前捕获的系统与模块快照，退出时精确恢复受本模式修改的项目。
struct PresentationModeSnapshot: Equatable {
    var changedKeepAwake: Bool
    var previousKeepAwakeMode: KeepAwakeDuration
    var changedPinsHidden: Bool
    var previousPinsHidden: Bool
    var changedClipboardPaused: Bool
    var previousClipboardPaused: Bool
    var changedDesktopIcons: Bool
    var previousDesktopIconsVisible: Bool
    var changedMicMute: Bool
    var previousMicMuted: Bool
    var changedMicLock: Bool
    var previousMicLockEnabled: Bool
    var previousLockedMicUID: String
}

/// 一键演示/会议模式：按用户预设联动亮屏、贴图、剪贴板暂停、桌面图标与麦克风静音/锁定，并在退出或程序退出时恢复快照。
@MainActor
final class PresentationModeManager: ObservableObject {
    @MainActor
    struct Hooks {
        var currentKeepAwakeMode: () -> KeepAwakeDuration
        var setKeepAwakeMode: (KeepAwakeDuration) -> Void
        var arePinsHidden: () -> Bool
        var setPinsHidden: (Bool) -> Bool
        var isClipboardPaused: () -> Bool
        var setClipboardPaused: (Bool) -> Void
        var areDesktopIconsVisible: () -> Bool
        var setDesktopIconsVisible: (Bool) -> Void
        var isMicMuted: () -> Bool
        var setMicMuted: (Bool) -> Bool
        var applyMicLock: (Bool, String) -> Void
        var showHUD: (String, String, String?) -> Void

        static func live(
            clipboardIsPaused: @escaping () -> Bool,
            setClipboardPaused: @escaping (Bool) -> Void
        ) -> Hooks {
            Hooks(
                currentKeepAwakeMode: { KeepAwakeManager.shared.manualMode },
                setKeepAwakeMode: { mode in
                    if mode == .off {
                        KeepAwakeManager.shared.stop()
                    } else {
                        KeepAwakeManager.shared.start(mode)
                    }
                },
                arePinsHidden: { ScreenPins.shared.arePinsHidden },
                setPinsHidden: { ScreenPins.shared.setAllHidden($0) },
                isClipboardPaused: clipboardIsPaused,
                setClipboardPaused: setClipboardPaused,
                areDesktopIconsVisible: { DesktopIconsController.areIconsVisible },
                setDesktopIconsVisible: { _ = DesktopIconsController.setIconsVisible($0) },
                isMicMuted: {
                    MicrophoneLocker.shared.refreshMuteState()
                    return MicrophoneLocker.shared.isMuted
                },
                setMicMuted: { MicrophoneLocker.shared.setMuted($0) },
                applyMicLock: { enabled, targetUID in
                    MicrophoneLocker.shared.apply(enabled: enabled, targetUID: targetUID)
                },
                showHUD: { symbol, title, subtitle in
                    let message = subtitle.map { "\(title) · \($0)" } ?? title
                    EnhancementHUD.shared.show(symbol: symbol, text: message, duration: 1.4)
                }
            )
        }
    }

    static let shared = PresentationModeManager(isShared: true)
    private(set) static var isInstantiated = false

    @Published private(set) var isActive = false
    private(set) var snapshot: PresentationModeSnapshot?

    private var hooks: Hooks
    private var configProvider: () -> SystemEnhancementsConfig

    private init(isShared: Bool) {
        if isShared { Self.isInstantiated = true }
        self.configProvider = { ConfigStore.shared.config.enhancements }
        self.hooks = .live(clipboardIsPaused: { false }, setClipboardPaused: { _ in })
    }

    init(hooks: Hooks, configProvider: @escaping () -> SystemEnhancementsConfig) {
        self.hooks = hooks
        self.configProvider = configProvider
    }

    func configure(
        configProvider: @escaping () -> SystemEnhancementsConfig,
        clipboardIsPaused: @escaping () -> Bool,
        setClipboardPaused: @escaping (Bool) -> Void
    ) {
        self.configProvider = configProvider
        self.hooks = .live(
            clipboardIsPaused: clipboardIsPaused,
            setClipboardPaused: setClipboardPaused
        )
    }

    func toggle() {
        if isActive {
            deactivate()
        } else {
            activate()
        }
    }

    @discardableResult
    func activate() -> Bool {
        guard !isActive else { return true }
        let config = configProvider()

        let previousKeepAwake = hooks.currentKeepAwakeMode()
        let previousPinsHidden = hooks.arePinsHidden()
        let previousClipboardPaused = hooks.isClipboardPaused()
        let previousIconsVisible = hooks.areDesktopIconsVisible()
        let previousMicMuted = hooks.isMicMuted()
        let previousMicLockEnabled = config.lockMicrophoneEnabled
        let previousLockedMicUID = config.lockedMicrophoneUID

        var changedKeepAwake = false
        if config.presentationKeepAwake && previousKeepAwake == .off {
            hooks.setKeepAwakeMode(.indefinite)
            changedKeepAwake = true
        }

        var changedPinsHidden = false
        if config.presentationHidePins && !previousPinsHidden {
            changedPinsHidden = hooks.setPinsHidden(true)
        }

        var changedClipboardPaused = false
        if config.presentationPauseClipboard && !previousClipboardPaused {
            hooks.setClipboardPaused(true)
            changedClipboardPaused = true
        }

        var changedDesktopIcons = false
        if config.presentationHideDesktopIcons && previousIconsVisible {
            hooks.setDesktopIconsVisible(false)
            changedDesktopIcons = true
        }

        var changedMicMute = false
        var changedMicLock = false
        switch config.presentationMicBehavior {
        case .keep:
            break
        case .mute:
            if !previousMicMuted {
                changedMicMute = hooks.setMicMuted(true)
            }
        case .forceLock:
            if !previousMicLockEnabled {
                hooks.applyMicLock(true, previousLockedMicUID)
                changedMicLock = true
            }
            if !previousMicMuted {
                changedMicMute = hooks.setMicMuted(true)
            }
        }

        snapshot = PresentationModeSnapshot(
            changedKeepAwake: changedKeepAwake,
            previousKeepAwakeMode: previousKeepAwake,
            changedPinsHidden: changedPinsHidden,
            previousPinsHidden: previousPinsHidden,
            changedClipboardPaused: changedClipboardPaused,
            previousClipboardPaused: previousClipboardPaused,
            changedDesktopIcons: changedDesktopIcons,
            previousDesktopIconsVisible: previousIconsVisible,
            changedMicMute: changedMicMute,
            previousMicMuted: previousMicMuted,
            changedMicLock: changedMicLock,
            previousMicLockEnabled: previousMicLockEnabled,
            previousLockedMicUID: previousLockedMicUID
        )
        isActive = true
        hooks.showHUD("person.wave.2", L("已开启演示模式"), activeSummarySubtitle(config))
        return true
    }

    func deactivate(showHUD: Bool = true) {
        guard isActive else { return }
        let captured = snapshot
        snapshot = nil
        isActive = false

        if let snap = captured {
            if snap.changedMicMute {
                _ = hooks.setMicMuted(snap.previousMicMuted)
            }
            if snap.changedMicLock {
                hooks.applyMicLock(snap.previousMicLockEnabled, snap.previousLockedMicUID)
            }
            if snap.changedDesktopIcons {
                hooks.setDesktopIconsVisible(snap.previousDesktopIconsVisible)
            }
            if snap.changedClipboardPaused {
                hooks.setClipboardPaused(snap.previousClipboardPaused)
            }
            if snap.changedPinsHidden {
                _ = hooks.setPinsHidden(snap.previousPinsHidden)
            }
            if snap.changedKeepAwake {
                hooks.setKeepAwakeMode(snap.previousKeepAwakeMode)
            }
        }

        if showHUD {
            hooks.showHUD("person.wave.2", L("已退出演示模式"), L("已恢复进入前状态"))
        }
    }

    func deactivateIfNeeded(synchronous: Bool = false) {
        guard isActive else { return }
        deactivate(showHUD: !synchronous)
    }

    private func activeSummarySubtitle(_ config: SystemEnhancementsConfig) -> String? {
        var tags: [String] = []
        if config.presentationKeepAwake { tags.append(L("亮屏")) }
        if config.presentationHidePins { tags.append(L("隐藏贴图")) }
        if config.presentationPauseClipboard { tags.append(L("暂停剪贴板")) }
        if config.presentationHideDesktopIcons { tags.append(L("隐藏桌面图标")) }
        switch config.presentationMicBehavior {
        case .keep: break
        case .mute: tags.append(L("静音麦克风"))
        case .forceLock: tags.append(L("锁定并静音麦克风"))
        }
        return tags.isEmpty ? nil : tags.joined(separator: " · ")
    }
}
