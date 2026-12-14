// SPDX-License-Identifier: MIT

import AppKit
import CoreGraphics

/// 当外接显示器不支持 DDC/CI 时使用的软件调光遮罩管理：
/// 每块屏幕使用独立的不激活、鼠标穿透且不录入截图的黑色覆盖窗口，并将最低亮度限制在 25%（最高遮罩透明度 0.75）以防止误操作黑屏。
@MainActor
final class DisplaySoftwareDimmer {
    private(set) static var isInstantiated = false
    static let shared = DisplaySoftwareDimmer()

    private final class OverlayPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private var overlays: [CGDirectDisplayID: OverlayPanel] = [:]
    private var levelsByKey: [String: Double] = [:]
    private var observers: [NSObjectProtocol] = []

    /// 纯计算函数：将目标亮度（0.25...1.0）映射为黑色遮罩透明度（0.0...0.75）。
    nonisolated static func overlayAlpha(forBrightness level: Double) -> CGFloat {
        guard level.isFinite else { return 0 }
        let clamped = min(1.0, max(0.25, level))
        return min(0.75, max(0, CGFloat(1.0 - clamped)))
    }

    private init() {
        Self.isInstantiated = true
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func installObserversIfNeeded() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reapplyCurrentLevels()
            }
        })
        observers.append(center.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearAll()
            }
        })
    }

    private func removeObservers() {
        guard !observers.isEmpty else { return }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    func setBrightness(_ level: Double, for displayID: CGDirectDisplayID) {
        let alpha = Self.overlayAlpha(forBrightness: level)
        guard alpha > 0.001,
              let screen = screen(for: displayID)
        else {
            removeOverlay(for: displayID)
            return
        }

        installObserversIfNeeded()

        let panel: OverlayPanel
        if let existing = overlays[displayID] {
            panel = existing
        } else {
            let created = OverlayPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isOpaque = false
            created.hasShadow = false
            created.ignoresMouseEvents = true
            created.hidesOnDeactivate = false
            created.isReleasedWhenClosed = false
            created.level = .screenSaver
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            created.sharingType = .none
            overlays[displayID] = created
            panel = created
        }

        if panel.frame != screen.frame {
            panel.setFrame(screen.frame, display: true)
        }
        panel.backgroundColor = NSColor.black.withAlphaComponent(alpha)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func applyLevels(_ levels: [String: Double]) {
        levelsByKey = levels
        if !levels.isEmpty {
            installObserversIfNeeded()
        }
        reapplyCurrentLevels()
    }

    func clearAll() {
        levelsByKey.removeAll()
        for panel in overlays.values {
            panel.orderOut(nil)
            panel.close()
        }
        overlays.removeAll()
        removeObservers()
    }

    private func reapplyCurrentLevels() {
        let activeExternalIDs = activeExternalScreenIDs()
        for existingID in Array(overlays.keys) where !activeExternalIDs.contains(existingID) {
            removeOverlay(for: existingID)
        }
        guard !levelsByKey.isEmpty else {
            for id in Array(overlays.keys) {
                removeOverlay(for: id)
            }
            if overlays.isEmpty { removeObservers() }
            return
        }

        for displayID in activeExternalIDs {
            let key = DisplayProfileManager.displayKey(forDisplayID: displayID)
            let fallbackKey = "id:\(displayID)"
            if let level = levelsByKey[key] ?? levelsByKey[fallbackKey] {
                setBrightness(level, for: displayID)
            } else {
                removeOverlay(for: displayID)
            }
        }
        if levelsByKey.isEmpty && overlays.isEmpty { removeObservers() }
    }

    private func removeOverlay(for displayID: CGDirectDisplayID) {
        guard let panel = overlays.removeValue(forKey: displayID) else { return }
        panel.orderOut(nil)
        panel.close()
        if levelsByKey.isEmpty && overlays.isEmpty { removeObservers() }
    }

    private func activeExternalScreenIDs() -> [CGDirectDisplayID] {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[key] as? NSNumber)?.uint32Value,
                  CGDisplayIsActive(id) != 0,
                  CGDisplayIsBuiltin(id) == 0
            else { return nil }
            return id
        }
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return NSScreen.screens.first {
            ($0.deviceDescription[key] as? NSNumber)?.uint32Value == displayID
        }
    }
}
