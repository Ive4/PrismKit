// SPDX-License-Identifier: MIT

import CoreGraphics
import SwiftUI

/// 显示器设置页的界面瞬态状态（不使用 @State，兼容命令行编译环境）。
@MainActor
private final class DisplaySettingsUIState: ObservableObject {
    @Published var ddcSupported: [CGDirectDisplayID: Bool] = [:]
    @Published var ddcProbing: Set<CGDirectDisplayID> = []
    @Published var ddcBrightness: [CGDirectDisplayID: Double] = [:]
    @Published var ddcVolume: [CGDirectDisplayID: Double] = [:]
    @Published var ddcHasVolume: [CGDirectDisplayID: Bool] = [:]
    @Published var newProfileName = ""
    @Published var statusMessage: String?

    private var writeWorkItems: [String: DispatchWorkItem] = [:]
    private var statusWorkItem: DispatchWorkItem?
    private let ddcWorker = DispatchQueue(label: "com.prismkit.display.settings.ddc", qos: .userInitiated)

    func probeExternalDisplays(_ displays: [DisplayInfo], softwareDimLevels: [String: Double]) {
        DisplayDDC.invalidateCache()
        let externalIDs = displays.map(\.id).filter { CGDisplayIsBuiltin($0) == 0 }
        let activeSet = Set(externalIDs)
        ddcSupported = ddcSupported.filter { activeSet.contains($0.key) }
        ddcBrightness = ddcBrightness.filter { activeSet.contains($0.key) }
        ddcVolume = ddcVolume.filter { activeSet.contains($0.key) }
        ddcHasVolume = ddcHasVolume.filter { activeSet.contains($0.key) }

        for id in externalIDs {
            ddcProbing.insert(id)
            ddcWorker.async { [weak self] in
                let result = DisplayDDC.probe(displayID: id)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.ddcProbing.remove(id)
                    if let brightness = result.brightness {
                        let bPercent = brightness.normalizedPercent
                        let vPercent = result.volume?.normalizedPercent
                        self.ddcSupported[id] = true
                        self.ddcBrightness[id] = Double(bPercent)
                        if let vPercent {
                            self.ddcHasVolume[id] = true
                            self.ddcVolume[id] = Double(vPercent)
                        } else {
                            self.ddcHasVolume[id] = false
                        }
                        DisplayExternalController.shared.noteProbeResult(
                            displayID: id,
                            brightness: bPercent,
                            volume: vPercent
                        )
                        DisplaySoftwareDimmer.shared.setBrightness(1.0, for: id)
                    } else {
                        self.ddcSupported[id] = false
                        self.ddcHasVolume[id] = false
                        DisplayExternalController.shared.noteProbeResult(
                            displayID: id,
                            brightness: nil,
                            volume: nil
                        )
                        DisplaySoftwareDimmer.shared.applyLevels(softwareDimLevels)
                    }
                }
            }
        }
    }

    func setDDCBrightness(_ percent: Double, for displayID: CGDirectDisplayID) {
        let clamped = min(100, max(0, percent.rounded()))
        ddcBrightness[displayID] = clamped
        DisplayExternalController.shared.noteProbeResult(
            displayID: displayID,
            brightness: Int(clamped),
            volume: ddcHasVolume[displayID] == true ? Int((ddcVolume[displayID] ?? 50).rounded()) : nil
        )
        scheduleDDCWrite(key: "b:\(displayID)") {
            _ = DisplayDDC.setBrightness(Int(clamped), displayID: displayID)
        }
    }

    func setDDCVolume(_ percent: Double, for displayID: CGDirectDisplayID) {
        let clamped = min(100, max(0, percent.rounded()))
        ddcVolume[displayID] = clamped
        DisplayExternalController.shared.noteProbeResult(
            displayID: displayID,
            brightness: Int((ddcBrightness[displayID] ?? 50).rounded()),
            volume: Int(clamped)
        )
        scheduleDDCWrite(key: "v:\(displayID)") {
            _ = DisplayDDC.setVolume(Int(clamped), displayID: displayID)
        }
    }

    func showStatus(_ text: String) {
        statusMessage = text
        statusWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.statusMessage = nil
        }
        statusWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    private func scheduleDDCWrite(key: String, action: @escaping () -> Void) {
        writeWorkItems[key]?.cancel()
        let item = DispatchWorkItem(block: action)
        writeWorkItems[key] = item
        ddcWorker.asyncAfter(deadline: .now() + 0.04, execute: item)
    }

    func releaseTransientState() {
        statusWorkItem?.cancel()
        statusWorkItem = nil
        statusMessage = nil
        ddcSupported.removeAll()
        ddcProbing.removeAll()
        ddcBrightness.removeAll()
        ddcVolume.removeAll()
        ddcHasVolume.removeAll()
        DisplayDDC.invalidateCache()
    }
}

struct DisplaySettingsView: View {
    @ObservedObject var model: DisplayScalingModel
    @Binding var config: DisplayConfig
    @StateObject private var ui = DisplaySettingsUIState()

    var body: some View {
        let firstExternalID = model.displays.first(where: { CGDisplayIsBuiltin($0.id) == 0 })?.id

        SettingsScrollPage(
            tab: .display,
            subtitle: L("按屏幕调节缩放、刷新率与外接屏亮度音量，并保存多屏显示方案")
        ) {
            if model.displays.isEmpty {
                SettingsCard {
                    SettingsInfoRow(
                        symbol: "display.trianglebadge.exclamationmark",
                        title: L("没有找到显示器"),
                        detail: L("未检测到可用显示器，接上或唤醒显示器后会自动更新。")
                    )
                }
            }

            ForEach(Array(model.displays.enumerated()), id: \.element.id) { position, display in
                SettingsCard(
                    title: display.isMain ? L("%@（主显示器）", display.name) : display.name,
                    headerTrailing: {
                        HStack(spacing: 6) {
                            if display.isMain {
                                SettingsStatusPill(text: L("主显示器"), tint: .teal)
                            }
                            SettingsStatusPill(text: Self.size(display.nativeWidth, display.nativeHeight))
                        }
                    },
                    optionalFooter: display.isNonRetinaLimited
                        ? L("这块屏幕不是高分屏，macOS 只给它 100% 和 200% 两个清晰的档位，其他档位文字会发虚，所以没有列出。")
                        : nil
                ) {
                    SettingsPickerRow(
                        symbol: "aspectratio",
                        title: L("缩放"),
                        subtitle: L("越大，文字和图标越大"),
                        selection: selection(for: display)
                    ) {
                        if display.currentOption == nil {
                            Text(L("现在：看起来像 %@（不清晰）", Self.size(display.current.width, display.current.height)))
                                .tag(String?.none)
                        }
                        ForEach(display.options) { option in
                            Text(L("%ld%%（看起来像 %@）", option.percent, Self.size(option.mode.width, option.mode.height)))
                                .tag(Optional(option.id))
                        }
                    }
                    .settingsAnchor(position == 0 ? .displayScale : nil)

                    if display.refreshOptions.count > 1 {
                        SettingsCardDivider()
                        SettingsPickerRow(
                            symbol: "speedometer",
                            title: L("刷新率"),
                            subtitle: L("越高，画面和鼠标越流畅"),
                            selection: refreshSelection(for: display)
                        ) {
                            if display.currentRefresh == nil {
                                Text(verbatim: display.current.refreshRate > 0 ? DisplayScaling.label(forRefresh: display.current.refreshRate) : "—")
                                    .tag(String?.none)
                            }
                            ForEach(display.refreshOptions) { option in
                                Text(verbatim: option.label).tag(Optional(option.id))
                            }
                        }
                        // 主显示器可能没有刷新率可选（例如内建屏幕），搜索时跳到第一个能选的
                        .settingsAnchor(position == model.displays.firstIndex(where: { $0.refreshOptions.count > 1 }) ? .refreshRate : nil)
                    }

                    SettingsCardDivider()

                    SettingsRow(symbol: "display", title: L("屏幕分辨率")) {
                        Group {
                            if display.refreshOptions.count == 1, let only = display.refreshOptions.first {
                                // 只有一个刷新率，不给选，顺便写在这里
                                Text(L("%@，%@", Self.size(display.nativeWidth, display.nativeHeight), only.label))
                            } else {
                                Text(verbatim: Self.size(display.nativeWidth, display.nativeHeight))
                            }
                        }
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }

                    if CGDisplayIsBuiltin(display.id) == 0 {
                        SettingsCardDivider()
                        externalControls(for: display, isFirstExternal: display.id == firstExternalID)
                    }
                }
            }

            profilesCard

            keyboardControlCard

            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "info.circle")
                    .font(.system(size: 12))
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("和系统设置里改分辨率、刷新率一样"))
                        .fontWeight(.medium)
                    Text(L("只列出文字清晰的档位。改动会一直保留，退出 PrismKit 也不会恢复。"))
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
        }
        .onAppear {
            model.beginObserving()
            ui.probeExternalDisplays(model.displays, softwareDimLevels: config.softwareDimLevels)
        }
        .onDisappear {
            model.endObserving()
            ui.releaseTransientState()
        }
        .onChange(of: model.displays.map(\.id)) { _, _ in
            ui.probeExternalDisplays(model.displays, softwareDimLevels: config.softwareDimLevels)
        }
        .onReceive(DisplayExternalController.shared.$latestDDCBrightness) { latest in
            for (id, value) in latest where ui.ddcSupported[id] == true {
                if Int((ui.ddcBrightness[id] ?? -1).rounded()) != value {
                    ui.ddcBrightness[id] = Double(value)
                }
            }
        }
        .onReceive(DisplayExternalController.shared.$latestDDCVolume) { latest in
            for (id, value) in latest where ui.ddcHasVolume[id] == true {
                if Int((ui.ddcVolume[id] ?? -1).rounded()) != value {
                    ui.ddcVolume[id] = Double(value)
                }
            }
        }
    }

    @ViewBuilder
    private func externalControls(for display: DisplayInfo, isFirstExternal: Bool) -> some View {
        let anchor: SettingsItem.ID? = isFirstExternal ? .displayBrightness : nil
        if ui.ddcProbing.contains(display.id) && ui.ddcSupported[display.id] == nil {
            SettingsRow(
                title: L("外接屏亮度与音量"),
                subtitle: L("正在检测外接显示器 DDC/CI 支持…")
            ) {
                ProgressView()
                    .controlSize(.small)
            }
            .settingsAnchor(anchor)
        } else if ui.ddcSupported[display.id] == true {
            let brightness = ui.ddcBrightness[display.id] ?? 50
            SettingsSliderRow(
                title: L("外接屏亮度"),
                valueText: "\(Int(brightness.rounded()))%",
                value: Binding(
                    get: { ui.ddcBrightness[display.id] ?? 50 },
                    set: { ui.setDDCBrightness($0, for: display.id) }
                ),
                in: 0...100,
                step: 1,
                minLabel: "0%",
                maxLabel: "100%"
            ) {
                HStack(spacing: 6) {
                    SettingsStatusPill(text: "DDC", tint: .blue)
                    Text(L("通过 DDC/CI 硬件调节背光亮度"))
                }
            }
            .settingsAnchor(anchor)

            if ui.ddcHasVolume[display.id] == true {
                let volume = ui.ddcVolume[display.id] ?? 50
                SettingsCardDivider()
                SettingsSliderRow(
                    title: L("外接屏音量"),
                    valueText: "\(Int(volume.rounded()))%",
                    value: Binding(
                        get: { ui.ddcVolume[display.id] ?? 50 },
                        set: { ui.setDDCVolume($0, for: display.id) }
                    ),
                    in: 0...100,
                    step: 1,
                    minLabel: "0%",
                    maxLabel: "100%"
                ) {
                    HStack(spacing: 6) {
                        SettingsStatusPill(text: "DDC", tint: .blue)
                        Text(L("通过 DDC/CI 调节显示器音频音量"))
                    }
                }
            }

            SettingsCardDivider()
            SettingsRow(
                symbol: "rectangle.connected.to.line.below",
                title: L("输入信号源"),
                subtitle: L("通过 DDC/CI 一键切换外接显示器信号源")
            ) {
                Menu(L("切换信号源")) {
                    ForEach(DisplayInputSource.allCases) { source in
                        Button(source.title) {
                            DisplayExternalController.shared.switchInputSource(source, displayID: display.id)
                        }
                    }
                }
                .menuStyle(.borderedButton)
                .controlSize(.regular)
                .frame(minHeight: 28)
                .fixedSize()
            }
            .settingsAnchor(isFirstExternal ? .displayInputSource : nil)
        } else {
            let key = DisplayProfileManager.displayKey(for: display)
            let dimPercent = (config.softwareDimLevels[key] ?? 1.0) * 100.0
            SettingsSliderRow(
                title: L("外接屏亮度"),
                valueText: "\(Int(dimPercent.rounded()))%",
                value: Binding(
                    get: {
                        let raw = config.softwareDimLevels[key] ?? 1.0
                        return min(100, max(25, raw * 100.0))
                    },
                    set: { newPercent in
                        let clamped = min(1.0, max(0.25, newPercent / 100.0))
                        if clamped >= 0.995 {
                            config.softwareDimLevels.removeValue(forKey: key)
                            DisplaySoftwareDimmer.shared.setBrightness(1.0, for: display.id)
                        } else {
                            config.softwareDimLevels[key] = clamped
                            DisplaySoftwareDimmer.shared.setBrightness(clamped, for: display.id)
                        }
                    }
                ),
                in: 25...100,
                step: 1,
                minLabel: "25%",
                maxLabel: "100%"
            ) {
                HStack(spacing: 6) {
                    SettingsStatusPill(text: L("软件调光"), tint: .orange)
                    Text(L("当前屏幕不支持 DDC/CI，通过屏幕遮罩调节亮度（最低 25%）"))
                }
            }
            .settingsAnchor(anchor)
        }
    }

    private var keyboardControlCard: some View {
        SettingsCard(
            title: L("快捷键控制"),
            footer: L("光标位于外接显示器时直接用键盘亮度/音量键调节该屏；光标回到内建屏时自动恢复系统原生控制。")
        ) {
            SettingsToggleRow(
                symbol: "sun.max",
                title: L("键盘亮度键控制外接屏"),
                subtitle: L("支持 Mac 亮度键（含 F14/F15），按住 ⌥⇧ 可精细微调"),
                isOn: $config.keyboardBrightnessControlEnabled
            )
            .settingsAnchor(.displayKeyboardControl)

            SettingsCardDivider()

            SettingsToggleRow(
                symbol: "speaker.wave.2",
                title: L("键盘音量键控制外接屏"),
                subtitle: L("仅接管确认支持 DDC/CI 音量的外接屏，其余屏幕或耳机仍走系统音量"),
                isOn: $config.keyboardVolumeControlEnabled
            )
        }
    }

    private var profilesCard: some View {
        SettingsCard(
            title: L("显示方案"),
            optionalFooter: ui.statusMessage ?? L("保存当前各显示器的缩放与刷新率组合，切换办公场景时一键恢复。")
        ) {
            SettingsRow(
                symbol: "display.2",
                title: L("新建显示方案"),
                subtitle: L("记录当前 %ld 块屏幕的缩放和刷新率", model.displays.count)
            ) {
                HStack(spacing: 8) {
                    TextField(L("方案名称（如：工位双屏）"), text: $ui.newProfileName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 170)
                        .onSubmit {
                            saveCurrentProfile()
                        }

                    Button(L("保存当前布局")) {
                        saveCurrentProfile()
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .disabled(model.displays.isEmpty)
                }
            }
            .settingsAnchor(.displayProfiles)

            if config.profiles.isEmpty {
                SettingsCardDivider()
                SettingsRow(
                    symbol: "rectangle.3.group",
                    title: L("暂无已保存的显示方案"),
                    subtitle: L("调整好各屏幕缩放与刷新率后，点上方“保存当前布局”")
                ) {
                    EmptyView()
                }
            } else {
                ForEach(config.profiles) { profile in
                    SettingsCardDivider()
                    SettingsRow(
                        symbol: "rectangle.on.rectangle",
                        title: profile.name,
                        subtitle: profileSummary(profile)
                    ) {
                        HStack(spacing: 6) {
                            Button(L("应用")) {
                                applyProfile(profile)
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)

                            Button {
                                deleteProfile(profile)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(HoverIconStyle(color: .red, size: .row))
                            .help(L("删除方案"))
                            .accessibilityLabel(L("删除方案"))
                        }
                    }
                }
            }
        }
    }

    private func saveCurrentProfile() {
        guard !model.displays.isEmpty else { return }
        let trimmed = ui.newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? L("方案 %ld", config.profiles.count + 1) : trimmed
        let profile = DisplayProfileManager.captureProfile(name: name, from: model.displays)
        config.profiles.append(profile)
        ui.newProfileName = ""
        ui.showStatus(L("已保存显示方案“%@”", profile.name))
    }

    private func applyProfile(_ profile: DisplayProfile) {
        let applied = DisplayProfileManager.apply(profile, using: model)
        if applied > 0 {
            ui.showStatus(L("已应用方案“%@”（匹配 %ld 块屏幕）", profile.name, applied))
        } else {
            ui.showStatus(L("未找到与“%@”匹配的在线显示器", profile.name))
        }
    }

    private func deleteProfile(_ profile: DisplayProfile) {
        config.profiles.removeAll { $0.id == profile.id }
        ui.showStatus(L("已删除显示方案“%@”", profile.name))
    }

    private func profileSummary(_ profile: DisplayProfile) -> String {
        profile.entries.map { entry in
            let res = "\(entry.width)×\(entry.height)\(entry.isHiDPI ? " HiDPI" : "")"
            if entry.refreshRate > 0 {
                return "\(entry.displayName) \(res) \(DisplayScaling.label(forRefresh: entry.refreshRate))"
            }
            return "\(entry.displayName) \(res)"
        }.joined(separator: " · ")
    }

    /// 分辨率不加千位分隔符：1920 × 1080
    private static func size(_ width: Int, _ height: Int) -> String { "\(width) × \(height)" }

    private func selection(for display: DisplayInfo) -> Binding<String?> {
        Binding(
            get: { display.currentOption?.id },
            set: { id in
                guard let option = display.options.first(where: { $0.id == id }) else { return }
                model.select(option, for: display)
            }
        )
    }

    private func refreshSelection(for display: DisplayInfo) -> Binding<String?> {
        Binding(
            get: { display.currentRefresh?.id },
            set: { id in
                guard let option = display.refreshOptions.first(where: { $0.id == id }) else { return }
                model.select(option, for: display)
            }
        )
    }
}
