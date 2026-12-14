// SPDX-License-Identifier: MIT

import AppKit
import CoreGraphics
import Foundation

/// 解码系统媒体键（`NX_SYSDEFINED` subtype 8）为亮度、音量与静音动作。
enum MediaKeyDecoder {
    static let soundUp = 0
    static let soundDown = 1
    static let brightnessUp = 2
    static let brightnessDown = 3
    static let mute = 7

    static let normalStep = 6
    static let fineStep = 2

    enum Action: Equatable {
        case brightness(delta: Int)
        case volume(delta: Int)
        case muteToggle
    }

    static func decode(subtype: Int16, data1: Int, flags: CGEventFlags) -> Action? {
        guard subtype == 8 else { return nil }
        let keyCode = (data1 & 0xFFFF0000) >> 16
        let keyFlags = data1 & 0x0000FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        // 0x0A 表示按键按下（含按住重复）
        guard keyState == 0x0A else { return nil }

        let fine = flags.contains(.maskAlternate) && flags.contains(.maskShift)
        let step = fine ? fineStep : normalStep
        switch keyCode {
        case brightnessUp:
            return .brightness(delta: step)
        case brightnessDown:
            return .brightness(delta: -step)
        case soundUp:
            return .volume(delta: step)
        case soundDown:
            return .volume(delta: -step)
        case mute:
            return .muteToggle
        default:
            return nil
        }
    }
}

/// 管理外接屏键盘快捷键亮度/音量控制与 DDC 信号源一键切换。
@MainActor
final class DisplayExternalController: ObservableObject {
    static let shared = DisplayExternalController()

    /// 供 EventTap 线程无锁竞争查询：哪些外接屏确认支持 DDC 音量（仅这些屏才拦截系统音量键）。
    nonisolated static let externalDDCVolumeDisplays = Locked<Set<CGDirectDisplayID>>([])

    @Published private(set) var latestDDCBrightness: [CGDirectDisplayID: Int] = [:]
    @Published private(set) var latestDDCVolume: [CGDirectDisplayID: Int] = [:]

    private var ddcSupportCache: [CGDirectDisplayID: Bool] = [:]
    private var ddcVolumeSupportCache: [CGDirectDisplayID: Bool] = [:]
    private var probingDisplays: Set<CGDirectDisplayID> = []
    private var pendingBrightnessDelta: [CGDirectDisplayID: Int] = [:]
    private var pendingBrightnessConfigStore: [CGDirectDisplayID: ConfigStore] = [:]
    private var pendingVolumeDelta: [CGDirectDisplayID: Int] = [:]
    private var mutedVolumeBackup: [CGDirectDisplayID: Int] = [:]
    private var writeWorkItems: [String: DispatchWorkItem] = [:]
    private let ddcQueue = DispatchQueue(label: "com.prismkit.display.external.ddc", qos: .userInitiated)

    private init() {}

    func noteProbeResult(displayID: CGDirectDisplayID, brightness: Int?, volume: Int?) {
        if let brightness {
            ddcSupportCache[displayID] = true
            latestDDCBrightness[displayID] = brightness
        } else {
            ddcSupportCache[displayID] = false
        }
        if let volume {
            ddcVolumeSupportCache[displayID] = true
            latestDDCVolume[displayID] = volume
        } else {
            ddcVolumeSupportCache[displayID] = false
        }
        publishVolumeDisplaySet()
    }

    /// 当接有外接显示器时，在后台轻量探测每块外接屏的 DDC 亮度/音量支持。
    func refreshKnownExternalDisplays() {
        let externalIDs = activeExternalDisplayIDs()
        let activeSet = Set(externalIDs)
        ddcSupportCache = ddcSupportCache.filter { activeSet.contains($0.key) }
        ddcVolumeSupportCache = ddcVolumeSupportCache.filter { activeSet.contains($0.key) }
        latestDDCBrightness = latestDDCBrightness.filter { activeSet.contains($0.key) }
        latestDDCVolume = latestDDCVolume.filter { activeSet.contains($0.key) }
        publishVolumeDisplaySet()

        for id in externalIDs where ddcSupportCache[id] == nil && !probingDisplays.contains(id) {
            probeDisplay(id)
        }
    }

    func adjustBrightness(displayID: CGDirectDisplayID, delta: Int, configStore: ConfigStore) {
        guard CGDisplayIsBuiltin(displayID) == 0 else { return }

        if let supported = ddcSupportCache[displayID] {
            if supported {
                let current = latestDDCBrightness[displayID] ?? 50
                let next = min(100, max(0, current + delta))
                latestDDCBrightness[displayID] = next
                scheduleDDCWrite(key: "b:\(displayID)") {
                    _ = DisplayDDC.setBrightness(next, displayID: displayID)
                }
                showBrightnessHUD(displayID: displayID, percent: next, isSoftware: false)
            } else {
                adjustSoftwareBrightness(displayID: displayID, delta: delta, configStore: configStore)
            }
            return
        }

        pendingBrightnessDelta[displayID, default: 0] += delta
        pendingBrightnessConfigStore[displayID] = configStore
        if !probingDisplays.contains(displayID) {
            probeDisplay(displayID)
        }
    }

    func adjustVolume(displayID: CGDirectDisplayID, delta: Int) {
        guard CGDisplayIsBuiltin(displayID) == 0,
              ddcVolumeSupportCache[displayID] == true else { return }
        let current = latestDDCVolume[displayID] ?? 50
        let next = min(100, max(0, current + delta))
        if next > 0 {
            mutedVolumeBackup[displayID] = next
        }
        latestDDCVolume[displayID] = next
        scheduleDDCWrite(key: "v:\(displayID)") {
            _ = DisplayDDC.setVolume(next, displayID: displayID)
        }
        showVolumeHUD(displayID: displayID, percent: next)
    }

    func toggleMute(displayID: CGDirectDisplayID) {
        guard CGDisplayIsBuiltin(displayID) == 0,
              ddcVolumeSupportCache[displayID] == true else { return }
        let current = latestDDCVolume[displayID] ?? 50
        let target: Int
        if current > 0 {
            mutedVolumeBackup[displayID] = current
            target = 0
        } else {
            let restored = mutedVolumeBackup[displayID] ?? 30
            target = restored > 0 ? restored : 30
        }
        latestDDCVolume[displayID] = target
        scheduleDDCWrite(key: "v:\(displayID)") {
            _ = DisplayDDC.setVolume(target, displayID: displayID)
        }
        showVolumeHUD(displayID: displayID, percent: target)
    }

    func switchInputSource(_ source: DisplayInputSource, displayID: CGDirectDisplayID) {
        guard CGDisplayIsBuiltin(displayID) == 0 else { return }
        let name = displayName(for: displayID)
        ddcQueue.async {
            let ok = DisplayDDC.setInputSource(source, displayID: displayID)
            DispatchQueue.main.async {
                if ok {
                    EnhancementHUD.shared.show(
                        symbol: "rectangle.connected.to.line.below",
                        text: L("%@ 已切换：%@", name, source.title),
                        duration: 1.5
                    )
                } else {
                    EnhancementHUD.shared.show(
                        symbol: "exclamationmark.triangle",
                        text: L("%@ 不支持切换此信号源", name),
                        duration: 1.5
                    )
                }
            }
        }
    }

    private func probeDisplay(_ displayID: CGDirectDisplayID) {
        probingDisplays.insert(displayID)
        ddcQueue.async { [weak self] in
            let result = DisplayDDC.probe(displayID: displayID)
            DispatchQueue.main.async {
                guard let self else { return }
                self.probingDisplays.remove(displayID)
                self.noteProbeResult(
                    displayID: displayID,
                    brightness: result.brightness?.normalizedPercent,
                    volume: result.volume?.normalizedPercent
                )
                let store = self.pendingBrightnessConfigStore.removeValue(forKey: displayID) ?? ConfigStore.shared
                if let pendingB = self.pendingBrightnessDelta.removeValue(forKey: displayID), pendingB != 0 {
                    self.adjustBrightness(displayID: displayID, delta: pendingB, configStore: store)
                }
                if let pendingV = self.pendingVolumeDelta.removeValue(forKey: displayID), pendingV != 0 {
                    self.adjustVolume(displayID: displayID, delta: pendingV)
                }
            }
        }
    }

    private func adjustSoftwareBrightness(displayID: CGDirectDisplayID, delta: Int, configStore: ConfigStore) {
        let key = DisplayProfileManager.displayKey(forDisplayID: displayID)
        let currentLevel = configStore.config.display.softwareDimLevels[key] ?? 1.0
        let currentPercent = min(100, max(25, Int((currentLevel * 100.0).rounded())))
        let nextPercent = min(100, max(25, currentPercent + delta))
        let nextLevel = Double(nextPercent) / 100.0

        if nextLevel >= 0.995 {
            configStore.config.display.softwareDimLevels.removeValue(forKey: key)
            DisplaySoftwareDimmer.shared.setBrightness(1.0, for: displayID)
        } else {
            configStore.config.display.softwareDimLevels[key] = nextLevel
            DisplaySoftwareDimmer.shared.setBrightness(nextLevel, for: displayID)
        }
        showBrightnessHUD(displayID: displayID, percent: nextPercent, isSoftware: true)
    }

    private func showBrightnessHUD(displayID: CGDirectDisplayID, percent: Int, isSoftware: Bool) {
        let name = displayName(for: displayID)
        let text = isSoftware
            ? L("%@ %ld%%（软件调光）", name, percent)
            : "\(name) \(percent)%"
        let progress = Double(percent) / 100.0
        EnhancementHUD.shared.show(
            symbol: "sun.max.fill",
            text: text,
            progress: progress,
            duration: 1.1
        )
    }

    private func showVolumeHUD(displayID: CGDirectDisplayID, percent: Int) {
        let name = displayName(for: displayID)
        let symbol = percent == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill"
        EnhancementHUD.shared.show(
            symbol: symbol,
            text: "\(name) \(percent)%",
            progress: Double(percent) / 100.0,
            duration: 1.1
        )
    }

    private func displayName(for displayID: CGDirectDisplayID) -> String {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        if let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[key] as? NSNumber)?.uint32Value == displayID
        }), !screen.localizedName.isEmpty {
            return screen.localizedName
        }
        return L("外接显示器")
    }

    private func activeExternalDisplayIDs() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter {
            CGDisplayIsActive($0) != 0
                && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay
                && CGDisplayIsBuiltin($0) == 0
        }
    }

    private func publishVolumeDisplaySet() {
        let supported = Set(ddcVolumeSupportCache.compactMap { $0.value ? $0.key : nil })
        Self.externalDDCVolumeDisplays.set(supported)
    }

    private func scheduleDDCWrite(key: String, action: @escaping () -> Void) {
        writeWorkItems[key]?.cancel()
        let item = DispatchWorkItem(block: action)
        writeWorkItems[key] = item
        ddcQueue.asyncAfter(deadline: .now() + 0.04, execute: item)
    }
}
