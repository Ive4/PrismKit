// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation

/// 多屏显示方案管理：捕获与一键恢复各显示器的缩放分辨率、HiDPI 与刷新率组合。
enum DisplayProfileManager {
    private static func hardwareIdentifiers(forDisplayID id: CGDirectDisplayID) -> (vendor: UInt32, model: UInt32) {
        let rawVendor = CGDisplayVendorNumber(id)
        let rawModel = CGDisplayModelNumber(id)
        return (
            rawVendor == UInt32.max ? 0 : rawVendor,
            rawModel == UInt32.max ? 0 : rawModel
        )
    }

    /// 生成显示器稳定标识（优先使用 `vendor:model`，无法读取时回退到 `id:<CGDirectDisplayID>`）。
    static func displayKey(forDisplayID id: CGDirectDisplayID) -> String {
        let (vendor, model) = hardwareIdentifiers(forDisplayID: id)
        if vendor != 0 || model != 0 {
            return "\(vendor):\(model)"
        }
        return "id:\(id)"
    }

    static func displayKey(for display: DisplayInfo) -> String {
        displayKey(forDisplayID: display.id)
    }

    static func captureProfile(name: String, from displays: [DisplayInfo]) -> DisplayProfile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = displays.map { display in
            let (vendor, model) = hardwareIdentifiers(forDisplayID: display.id)
            return DisplayProfileEntry(
                displayName: display.name,
                vendorID: vendor,
                modelID: model,
                width: display.current.width,
                height: display.current.height,
                isHiDPI: display.current.isHiDPI,
                refreshRate: display.current.refreshRate
            )
        }
        return DisplayProfile(name: trimmed, entries: entries)
    }

    static func bestMatch(for entry: DisplayProfileEntry, in displays: [DisplayInfo]) -> DisplayInfo? {
        let entryVendor = entry.vendorID == UInt32.max ? 0 : entry.vendorID
        let entryModel = entry.modelID == UInt32.max ? 0 : entry.modelID
        if entryVendor != 0 || entryModel != 0 {
            let hardwareMatches = displays.filter {
                let (vendor, model) = hardwareIdentifiers(forDisplayID: $0.id)
                return vendor == entryVendor && model == entryModel
            }
            if let exactName = hardwareMatches.first(where: { $0.name == entry.displayName }) {
                return exactName
            }
            if let firstHardware = hardwareMatches.first {
                return firstHardware
            }
        }

        if !entry.displayName.isEmpty {
            if let exactName = displays.first(where: { $0.name == entry.displayName }) {
                return exactName
            }
            if let ciMatch = displays.first(where: {
                $0.name.localizedCaseInsensitiveCompare(entry.displayName) == .orderedSame
            }) {
                return ciMatch
            }
        }

        return nil
    }

    static func matchingOption(for entry: DisplayProfileEntry, in display: DisplayInfo) -> DisplayScaling.Option? {
        if let exact = display.options.first(where: {
            $0.mode.width == entry.width
                && $0.mode.height == entry.height
                && $0.mode.isHiDPI == entry.isHiDPI
        }) {
            return exact
        }
        return display.options.first(where: {
            $0.mode.width == entry.width && $0.mode.height == entry.height
        })
    }

    static func matchingRefreshOption(
        for targetRate: Double,
        in display: DisplayInfo
    ) -> DisplayScaling.RefreshOption? {
        guard targetRate > 0, !display.refreshOptions.isEmpty else { return nil }
        return display.refreshOptions.min { lhs, rhs in
            abs(lhs.rate - targetRate) < abs(rhs.rate - targetRate)
        }
    }

    /// 将显示方案应用到当前已连接的显示器，返回匹配并应用的显示器数量。
    @MainActor
    @discardableResult
    static func apply(_ profile: DisplayProfile, using model: DisplayScalingModel) -> Int {
        model.refresh()
        var usedIDs: Set<CGDirectDisplayID> = []
        var appliedCount = 0

        for entry in profile.entries {
            let remaining = model.displays.filter { !usedIDs.contains($0.id) }
            guard let target = bestMatch(for: entry, in: remaining) else { continue }
            usedIDs.insert(target.id)

            var matchedAnySetting = false
            if let option = matchingOption(for: entry, in: target) {
                matchedAnySetting = true
                if target.current.width != option.mode.width
                    || target.current.height != option.mode.height
                    || target.current.isHiDPI != option.mode.isHiDPI {
                    model.select(option, for: target)
                }
            } else if target.current.width == entry.width
                && target.current.height == entry.height
                && target.current.isHiDPI == entry.isHiDPI {
                matchedAnySetting = true
            }

            let refreshedTarget = model.displays.first(where: { $0.id == target.id }) ?? target
            if entry.refreshRate > 0,
               let refreshOption = matchingRefreshOption(for: entry.refreshRate, in: refreshedTarget) {
                matchedAnySetting = true
                if abs(refreshOption.rate - refreshedTarget.current.refreshRate) >= 0.005 {
                    model.select(refreshOption, for: refreshedTarget)
                }
            }

            if matchedAnySetting {
                appliedCount += 1
            }
        }

        return appliedCount
    }
}
