// SPDX-License-Identifier: MIT

import SwiftUI
import UniformTypeIdentifiers

private struct VolumeStepChoice: Hashable, Identifiable {
    let value: Int
    var id: Int { value }
    var title: String { "\(value)%" }
}

struct StatusTrioSettingsView: View {
    @Binding var config: StatusTrioConfig
    @ObservedObject var service: StatusTrioService
    @Binding var menuBarIconHidden: Bool
    var performanceConfig: PerformanceConfig = PerformanceConfig()
    var onOpenPerformanceSettings: () -> Void = {}
    var windowVisible = true
    @StateObject private var dragState = SectionDragState()

    var body: some View {
        SettingsScrollPage(
            tab: .statusTrio,
            subtitle: L("在菜单栏合并显示 Wi-Fi、电量与音量，支持滚轮调音和四合一快捷浮窗"),
            heroAnchor: .statusTrioEnabled
        ) {
            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("启用状态三合一"))
        } content: {
            if menuBarIconHidden {
                SettingsBanner(
                    tone: .warning,
                    symbol: "eye.slash",
                    title: L("菜单栏图标已隐藏"),
                    detail: L("当前已在“通用”中隐藏菜单栏图标，状态三合一图标不会显示在菜单栏中。"),
                    primaryTitle: L("恢复显示"),
                    primaryAction: { menuBarIconHidden = false }
                )
            }

            SettingsCard(title: L("图标外观")) {
                StatusTrioPreviewRow(
                    config: config,
                    performanceConfig: performanceConfig,
                    service: service,
                    windowVisible: windowVisible
                )

                SettingsCardDivider()

                SettingsRow(title: L("显示方式"), subtitle: placementSubtitle) {
                    SettingsSegmentedControl(
                        items: StatusTrioPlacement.allCases,
                        selection: $config.placement,
                        title: \.title,
                        equalWidth: false
                    )
                }
                .settingsAnchor(.statusTrioPlacement)

                SettingsCardDivider()

                if config.placement == .standalone {
                    SettingsToggleRow(
                        title: L("点击展开四合一控制浮窗"),
                        subtitle: L("关闭后仅保留菜单栏状态图标、滚轮调音、快捷静音与右键菜单"),
                        isOn: $config.popoverEnabled
                    )
                    .settingsAnchor(.statusTrioPopoverEnabled)
                } else {
                    let visiblePos = config.visibleMonitorPosition(in: performanceConfig)
                    let slotCount = StatusTrioConfig.visibleMonitorSlotCount(in: performanceConfig)
                    SettingsRow(
                        symbol: "gauge.with.dots.needle.50percent",
                        symbolColor: .cyan,
                        title: L("监控栏显示位置"),
                        subtitle: performanceConfig.isActive
                            ? L("默认位于监控栏最左侧，可用左右箭头快速调整，或前往“性能监控”拖拽排序；左键打开监控浮窗。")
                            : L("当前未启用任何监控指标，将单独显示状态三合一图标；启用监控后可与监控指标自由排序。")
                    ) {
                        HStack(spacing: 6) {
                            if performanceConfig.isActive && slotCount > 0 {
                                HStack(spacing: 2) {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            config.stepVisibleMonitorPosition(offset: -1, in: performanceConfig)
                                        }
                                    } label: {
                                        Image(systemName: "chevron.left")
                                            .font(.system(size: 13, weight: .medium))
                                            .frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(HoverIconStyle(size: .row))
                                    .disabled(visiblePos <= 0)
                                    .help(L("向左移动"))
                                    .accessibilityLabel(L("向左移动"))

                                    Button {
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            config.stepVisibleMonitorPosition(offset: 1, in: performanceConfig)
                                        }
                                    } label: {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 13, weight: .medium))
                                            .frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(HoverIconStyle(size: .row))
                                    .disabled(visiblePos >= slotCount)
                                    .help(L("向右移动"))
                                    .accessibilityLabel(L("向右移动"))
                                }
                            }

                            Button(L("监控设置")) {
                                onOpenPerformanceSettings()
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                        }
                    }
                    .settingsAnchor(.statusTrioPopoverEnabled)
                }

                SettingsCardDivider()

                SettingsRow(title: L("图标样式")) {
                    SettingsSegmentedControl(
                        items: StatusTrioIconStyle.allCases,
                        selection: $config.iconStyle,
                        title: \.title,
                        equalWidth: false
                    )
                }
                .settingsAnchor(.statusTrioStyle)

                SettingsCardDivider()

                SettingsRow(title: L("图标尺寸")) {
                    SettingsSegmentedControl(
                        items: StatusTrioIconSize.allCases,
                        selection: $config.iconSize,
                        title: \.title,
                        equalWidth: false
                    )
                }

                SettingsCardDivider()

                SettingsRow(
                    title: L("配色模式"),
                    subtitle: config.colorMode == .semantic
                        ? L("电池环、电量条、状态徽标与蓝牙音频均按状态全彩着色，一眼区分充电、插电、节能、限充、航行与告警")
                        : L("主体随菜单栏保持单色自适应，在状态徽标、限充刻度与节能/低电告警处保留语义色点缀")
                ) {
                    SettingsSegmentedControl(
                        items: StatusTrioColorMode.allCases,
                        selection: $config.colorMode,
                        title: \.title,
                        equalWidth: false
                    )
                }

                SettingsCardDivider()

                SettingsToggleRow(
                    title: L("蓝牙音频优先显示耳机图标"),
                    subtitle: L("使用蓝牙耳机或音箱播放时，在中心槽位优先显示蓝牙耳机图标"),
                    isOn: $config.prioritizeBluetoothAudio
                )
            }
            .disabled(!config.enabled)

            SettingsCard(
                title: L("交互操作"),
                footer: interactionFooter
            ) {
                SettingsToggleRow(
                    symbol: "computermouse",
                    title: L("滚轮调节系统音量"),
                    subtitle: L("将鼠标悬停在状态三合一图标上滚动，即可直接调整输出音量"),
                    isOn: $config.scrollToAdjustVolume
                )
                .settingsAnchor(.statusTrioScrollVolume)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "dial.medium",
                    title: L("滚轮调音步进")
                ) {
                    SettingsSegmentedControl(
                        items: StatusTrioConfig.supportedVolumeSteps.map { VolumeStepChoice(value: $0) },
                        selection: Binding(
                            get: { VolumeStepChoice(value: StatusTrioConfig.normalizedVolumeStep(config.volumeScrollStep)) },
                            set: { config.volumeScrollStep = $0.value }
                        ),
                        title: \.title,
                        equalWidth: false
                    )
                }
                .disabled(!config.scrollToAdjustVolume)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "rectangle.badge.checkmark",
                    title: L("调音或静音时显示胶囊提示"),
                    subtitle: L("在屏幕顶部显示轻量悬浮音量进度胶囊"),
                    isOn: $config.showVolumeHUD
                )
            }
            .disabled(!config.enabled)

            SettingsCard(
                title: L("控制面板模块"),
                footer: sectionsFooter
            ) {
                let ordered = StatusTrioConfig.normalizedSectionOrder(config.sectionOrder)
                ForEach(Array(ordered.enumerated()), id: \.element) { index, section in
                    if index > 0 { SettingsCardDivider() }
                    sectionRow(section, index: index, count: ordered.count)
                }
            }
            .settingsAnchor(.statusTrioSections)
            .disabled(!config.enabled || config.placement == .integratedWithMonitor || !config.popoverEnabled)

            SettingsCard(
                title: L("隐私与权限"),
                footer: L("所有状态采集均在本机完成，不记录历史轨迹，也不保存任何 Wi-Fi 密码。")
            ) {
                SettingsRow(
                    symbol: "location.fill",
                    symbolColor: service.network.locationStatus.isAuthorized ? .green : .blue,
                    title: L("Wi-Fi 名称（定位服务）"),
                    subtitle: locationSubtitle
                ) {
                    if service.network.locationStatus.isAuthorized {
                        SettingsStatusPill(
                            text: L("已授权"),
                            dotColor: .green,
                            tint: .green
                        )
                    } else {
                        Button(locationButtonTitle) {
                            service.networkController.requestLocationAuthorization()
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }
                }
                .settingsAnchor(.statusTrioLocation)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "hand.raised.fill",
                    symbolColor: .secondary,
                    title: L("零提权与按需扫描"),
                    subtitle: L("状态读取不申请管理员权限或修改系统内核设置；蓝牙列表和附近 Wi-Fi 仅在展开控制浮窗时按需读取（仅开启限充等充电模式时才需按需授权）。")
                ) {
                    EmptyView()
                }
            }
        }
        .onAppear {
            if config.enabled {
                service.refreshAll(includeBluetooth: false)
            }
        }
    }

    private var placementSubtitle: String {
        switch config.placement {
        case .standalone:
            L("在顶部菜单栏作为独立状态图标展示")
        case .integratedWithMonitor:
            L("合并到系统监控栏并共用监控浮窗，默认位于最左侧且支持调整顺序（若监控未启用则单独展示）")
        }
    }

    private var interactionFooter: String {
        if config.placement == .integratedWithMonitor {
            return L("左键打开系统监控浮窗；悬停在三合一图标上可滚轮调音量、中键或 ⌥+左键静音；右键打开快捷菜单。")
        }
        if config.popoverEnabled {
            return L("左键点击打开四合一控制面板；⌥+左键或鼠标中键快速静音；右键打开快捷菜单。")
        }
        return L("已关闭左键控制浮窗；仍支持滚轮调音量、⌥+左键或鼠标中键静音与右键快捷菜单。")
    }

    private var sectionsFooter: String {
        if config.placement == .integratedWithMonitor {
            return L("当前已融入监控栏并共用系统监控浮窗；切回“独立图标”并开启浮窗后可定制下列模块。")
        }
        if !config.popoverEnabled {
            return L("开启“点击展开四合一控制浮窗”后，可调整各控制模块显示顺序与开关。")
        }
        return L("可拖拽或点击上下箭头调整顺序，隐藏的模块不会在左键浮窗中显示；无内置电池的桌面机型会自动跳过电池卡。")
    }

    private var locationSubtitle: String {
        switch service.network.locationStatus {
        case .authorized:
            return L("已获得定位权限，可正常显示当前连接的 Wi-Fi 名称（SSID）")
        case .notDetermined:
            return L("macOS 要求授权定位权限后才能读取当前 Wi-Fi 名称；未授权时仍可正常显示连接状态和信号强度")
        case .denied, .restricted:
            return L("定位权限未开启，请前往“系统设置 › 隐私与安全性 › 定位服务”为 PrismKit 开启")
        }
    }

    private var locationButtonTitle: String {
        service.network.locationStatus == .notDetermined
            ? L("授权定位")
            : L("打开定位设置")
    }

    private func sectionSubtitle(for section: StatusTrioSection) -> String {
        switch section {
        case .audio: L("系统音量滑块、静音开关及音频输出/输入设备切换")
        case .wifi: L("Wi-Fi 开关、连接状态、IPv4 复制及附近网络切换")
        case .bluetooth: L("已配对蓝牙设备列表、电量及一键连接/断开")
        case .battery: L("电池百分比、充放电功率、健康度及循环次数")
        }
    }

    private func sectionRow(_ section: StatusTrioSection, index: Int, count: Int) -> some View {
        let isOn = Binding(
            get: { config.isSectionEnabled(section) },
            set: { config.setSectionEnabled(section, $0) }
        )

        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: 14)
                .accessibilityHidden(true)

            Image(systemName: section.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(section.title)
                    .font(.system(size: 13))
                Text(sectionSubtitle(for: section))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        config.moveSection(section, offset: -1)
                    }
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .disabled(index == 0)
                .help(L("上移"))
                .accessibilityLabel(L("上移"))

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        config.moveSection(section, offset: 1)
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .disabled(index + 1 >= count)
                .help(L("下移"))
                .accessibilityLabel(L("下移"))
            }

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(section.title)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onDrag {
            dragState.dragging = section
            return NSItemProvider(object: section.rawValue as NSString)
        }
        .onDrop(of: [.plainText], delegate: SectionDropDelegate(target: section, config: $config, dragState: dragState))
    }
}

// MARK: - 实时图标预览

private enum StatusTrioPreviewPreset: String, CaseIterable, Identifiable {
    case live
    case charging
    case plugged
    case lowPower
    case limitHolding
    case sailingHolding
    case discharging
    case topUp
    case heatPaused
    case lowBattery
    case muted

    var id: Self { self }

    var title: String {
        switch self {
        case .live: L("实时")
        case .charging: L("充电")
        case .plugged: L("插电")
        case .lowPower: L("节能")
        case .limitHolding: L("限充")
        case .sailingHolding: L("航行")
        case .discharging: L("放电")
        case .topUp: L("充满")
        case .heatPaused: L("高温")
        case .lowBattery: L("低电")
        case .muted: L("静音")
        }
    }

    var description: String {
        switch self {
        case .live:
            L("点击下方状态可预览各电池与充电模式在菜单栏中的图标样式")
        case .charging:
            L("绿色弧线/填充 + 镂空闪电，表示正在充电")
        case .plugged:
            L("薄荷绿 + 镂空插头，表示已接通电源但未充电")
        case .lowPower:
            L("明黄色 + 镂空叶片，表示系统处于低电量节能模式")
        case .limitHolding:
            L("青绿色 + 插头/暂停 + 上限刻度，表示已达限充上限并电源直供")
        case .sailingHolding:
            L("海蓝色上下限区间带与双刻度，表示处于航行养护区间")
        case .discharging:
            L("橙色 + 镂空向下箭头 + 目标刻度，表示正在主动放电至上限")
        case .topUp:
            L("充电色 + 橙色闪电与满电端点，表示临时充满至 100% 进行中")
        case .heatPaused:
            L("红色 + 镂空感叹号，表示电池温度过高已暂停充电")
        case .lowBattery:
            L("电量 ≤20% 呈红色告警，≤10% 额外显示镂空感叹号")
        case .muted:
            L("音量图标全部熄灭，简洁提示当前系统输出已静音")
        }
    }

    func dotColor(isLive: Bool) -> Color? {
        switch self {
        case .live: return isLive ? .green : .secondary.opacity(0.5)
        case .charging: return .green
        case .plugged: return .mint
        case .lowPower: return .yellow
        case .limitHolding: return .teal
        case .sailingHolding: return .cyan
        case .discharging, .topUp: return .orange
        case .heatPaused, .lowBattery: return .red
        case .muted: return .secondary.opacity(0.65)
        }
    }

    func makeIconState(config: StatusTrioConfig) -> StatusTrioIconState {
        var state = StatusTrioIconState(
            style: config.iconStyle,
            size: config.iconSize,
            colorMode: config.colorMode,
            hasBattery: true,
            batteryPercent: 82,
            isCharging: false,
            externalConnected: false,
            isLowPowerMode: false,
            chargingState: .system,
            connectionKind: .wifi,
            signalBars: 3,
            isBluetoothAudioActive: false,
            volume: 0.65,
            isOutputMuted: false
        )
        switch self {
        case .live:
            break
        case .charging:
            state.batteryPercent = 68
            state.isCharging = true
            state.externalConnected = true
        case .plugged:
            state.batteryPercent = 80
            state.externalConnected = true
        case .lowPower:
            state.batteryPercent = 64
            state.isLowPowerMode = true
        case .limitHolding:
            state.batteryPercent = 80
            state.externalConnected = true
            state.chargingState = .holdingAtLimit(limit: 80, fallbackCutoff: false)
        case .sailingHolding:
            state.batteryPercent = 75
            state.externalConnected = true
            state.chargingState = .sailingHolding(lower: 70, upper: 80, fallbackCutoff: false)
        case .discharging:
            state.batteryPercent = 86
            state.externalConnected = true
            state.chargingState = .dischargingToLimit(target: 80)
        case .topUp:
            state.batteryPercent = 88
            state.isCharging = true
            state.externalConnected = true
            state.chargingState = .toppingUp
        case .heatPaused:
            state.batteryPercent = 72
            state.externalConnected = true
            state.chargingState = .heatPaused
        case .lowBattery:
            state.batteryPercent = 16
        case .muted:
            state.volume = 0.0
            state.isOutputMuted = true
        }
        return state
    }
}

@MainActor
private final class StatusTrioPreviewModel: ObservableObject {
    @Published var selectedPreset: StatusTrioPreviewPreset = .live
}

private struct StatusTrioPreviewRow: View {
    let config: StatusTrioConfig
    let performanceConfig: PerformanceConfig
    @ObservedObject var service: StatusTrioService
    let windowVisible: Bool
    @StateObject private var previewModel = StatusTrioPreviewModel()
    @Environment(\.colorScheme) private var colorScheme

    private var isLive: Bool { config.enabled && windowVisible }

    private var previewState: StatusTrioIconState {
        if previewModel.selectedPreset == .live, isLive {
            return service.iconState(config: config)
        }
        return previewModel.selectedPreset.makeIconState(config: config)
    }

    private var previewTrioConfig: StatusTrioConfig {
        var copy = config
        copy.enabled = true
        return copy
    }

    private func renderedPerformancePreview(trioSlot: PerformanceMenuBarImage.MenuBarTrioSlot?) -> (image: CGImage, size: NSSize)? {
        guard config.placement == .integratedWithMonitor, performanceConfig.isActive else { return nil }
        let _ = PerformanceMenuBarImage.prepareForBackgroundRendering()
        let tint: PerformanceMenuBarImage.Tint = colorScheme == .dark ? .darkMenuBar : .lightMenuBar
        var snap = PerformanceSnapshot()
        snap.cpu = 24
        snap.gpu = 18
        snap.memory = MemoryUsage(used: 18.4 * 1_073_741_824, total: 32 * 1_073_741_824)
        snap.temperature = 54
        snap.network = NetworkUsage(downloadBytesPerSecond: 1_250_000, uploadBytesPerSecond: 140_000)
        return PerformanceMenuBarImage.makeCGImage(
            snapshot: snap,
            history: PerformanceHistory(),
            configuration: performanceConfig,
            needsAttention: false,
            tint: tint,
            scale: PerformanceMenuBarImage.backingScale(),
            brandCG: performanceConfig.hideBrandIcon ? nil : BrandMark.menuBarCGImage(needsAttention: false),
            trioSlot: trioSlot
        )
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let tint: StatusTrioIconTint = colorScheme == .dark ? .darkMenuBar : .lightMenuBar
        let rendered = StatusTrioIconRenderer.renderNSImage(state: previewState, tint: tint)
        let previewTrioSlot: PerformanceMenuBarImage.MenuBarTrioSlot? = if config.placement == .integratedWithMonitor,
                                                                           performanceConfig.isActive,
                                                                           let rendered {
            StatusMenu.trioSlot(
                performanceConfig: performanceConfig,
                statusTrioConfig: previewTrioConfig,
                trioWidth: rendered.size.width
            )
        } else {
            nil
        }
        let perfRendered = renderedPerformancePreview(trioSlot: previewTrioSlot)
        let isShowingLive = previewModel.selectedPreset == .live && isLive

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text(L("菜单栏预览"))
                        .font(.system(size: 13))
                    SettingsStatusPill(
                        text: isShowingLive ? L("实时") : (previewModel.selectedPreset == .live ? L("示例") : previewModel.selectedPreset.title),
                        dotColor: previewModel.selectedPreset.dotColor(isLive: isLive),
                        tint: isShowingLive ? .green : .secondary
                    )
                }
                Spacer(minLength: 12)

                Group {
                    if let rendered, let previewTrioSlot, let perfRendered {
                        let perfNS = NSImage(cgImage: perfRendered.image, size: perfRendered.size)
                        let trioX = PerformanceMenuBarImage.trioOriginX(for: performanceConfig, trioSlot: previewTrioSlot)
                        ZStack(alignment: .leading) {
                            Image(nsImage: perfNS)
                                .interpolation(.high)
                                .frame(width: perfRendered.size.width, height: perfRendered.size.height)
                            Image(nsImage: rendered)
                                .interpolation(.high)
                                .frame(width: rendered.size.width, height: rendered.size.height)
                                .offset(x: trioX)
                        }
                    } else if let rendered {
                        Image(nsImage: rendered)
                            .interpolation(.high)
                            .frame(width: rendered.size.width, height: rendered.size.height)
                    } else if let perfRendered {
                        let perfNS = NSImage(cgImage: perfRendered.image, size: perfRendered.size)
                        Image(nsImage: perfNS)
                            .interpolation(.high)
                            .frame(width: perfRendered.size.width, height: perfRendered.size.height)
                    } else {
                        Text("—")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(colorScheme == .dark ? Color.black.opacity(0.36) : Color.black.opacity(0.055))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.divider, lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
            }

            StatusTrioPreviewFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                ForEach(StatusTrioPreviewPreset.allCases) { preset in
                    let selected = previewModel.selectedPreset == preset
                    let label = preset == .live ? (isLive ? L("实时") : L("示例")) : preset.title
                    let dot = preset.dotColor(isLive: isLive)
                    Button {
                        previewModel.selectedPreset = preset
                    } label: {
                        HStack(spacing: 4) {
                            if let dot {
                                Circle()
                                    .fill(dot)
                                    .frame(width: 5.5, height: 5.5)
                            }
                            Text(label)
                                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? PrismColors.textPrimary : PrismColors.textSecondary)
                        }
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous).fill(
                                selected
                                    ? PrismColors.surfaceRaised
                                    : PrismColors.fillSecondary
                            )
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(selected ? PrismColors.borderStrong : PrismColors.borderSubtle, lineWidth: 0.75)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(previewModel.selectedPreset.description)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct StatusTrioPreviewFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedWidth = proposal.width
        let maxWidth = proposedWidth ?? .greatestFiniteMagnitude
        let subProposal = ProposedViewSize(width: proposedWidth, height: nil)
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let raw = subview.sizeThatFits(subProposal)
            let itemWidth = proposedWidth.map { min(raw.width, $0) } ?? raw.width
            if currentX > 0 && currentX + itemWidth > maxWidth + 0.5 {
                totalWidth = max(totalWidth, currentX - horizontalSpacing)
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            currentX += itemWidth + horizontalSpacing
            rowHeight = max(rowHeight, raw.height)
        }
        if currentX > 0 {
            totalWidth = max(totalWidth, currentX - horizontalSpacing)
        }
        return CGSize(
            width: proposedWidth ?? totalWidth,
            height: subviews.isEmpty ? 0 : currentY + rowHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = max(0, bounds.width)
        let subProposal = ProposedViewSize(width: maxWidth, height: nil)
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let raw = subview.sizeThatFits(subProposal)
            let placedSize = CGSize(width: min(raw.width, maxWidth), height: raw.height)
            if currentX > bounds.minX && currentX + placedSize.width > bounds.maxX + 0.5 {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(placedSize))
            currentX += placedSize.width + horizontalSpacing
            rowHeight = max(rowHeight, placedSize.height)
        }
    }
}

// MARK: - 拖拽排序

private final class SectionDragState: ObservableObject {
    @Published var dragging: StatusTrioSection?
}

private struct SectionDropDelegate: DropDelegate {
    let target: StatusTrioSection
    @Binding var config: StatusTrioConfig
    @ObservedObject var dragState: SectionDragState

    func dropEntered(info: DropInfo) {
        guard let source = dragState.dragging, source != target else { return }
        let ordered = StatusTrioConfig.normalizedSectionOrder(config.sectionOrder)
        guard let from = ordered.firstIndex(of: source),
              let to = ordered.firstIndex(of: target)
        else { return }
        withAnimation(.easeInOut(duration: 0.16)) {
            config.moveSections(from: IndexSet(integer: from), to: to > from ? to + 1 : to)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragState.dragging = nil
        return true
    }
}
