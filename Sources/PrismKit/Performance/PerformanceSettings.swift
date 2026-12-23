// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension PerformanceMenuBarStyle: Identifiable {
    var id: Self { self }
}

extension PerformanceRefreshInterval: Identifiable {
    var id: Self { self }
}

struct PerformanceSettings: View {
    @Binding var config: PerformanceConfig
    let monitor: PerformanceMonitor
    @Binding var menuBarIconHidden: Bool
    var cleanerEnabled: Bool = true
    @Binding var statusTrioConfig: StatusTrioConfig
    var onOpenCleanerSettings: () -> Void = {}
    var onOpenStatusTrioSettings: () -> Void = {}
    var windowVisible = true
    @StateObject private var dragState = MetricDragState()

    var body: some View {
        SettingsScrollPage(
            tab: .performance,
            subtitle: L("在菜单栏查看占用、温度和网速"),
            heroAnchor: .performanceEnabled
        ) {
            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("启用监控"))
        } content: {
            if menuBarIconHidden {
                SettingsBanner(
                    tone: .warning,
                    symbol: "eye.slash",
                    title: L("菜单栏图标已隐藏"),
                    detail: L("当前已在“通用”中隐藏菜单栏图标，监控内容不会显示在菜单栏中。"),
                    primaryTitle: L("恢复显示"),
                    primaryAction: { menuBarIconHidden = false }
                )
            }

            SettingsCard(title: L("菜单栏外观"), optionalFooter: styleHint) {
                MenuBarPreviewRow(
                    config: config,
                    monitor: monitor,
                    statusTrioConfig: statusTrioConfig,
                    windowVisible: windowVisible
                )

                if statusTrioConfig.isIntegratedWithMonitor {
                    SettingsCardDivider()

                    SettingsRow(
                        symbol: "switch.2",
                        symbolColor: .blue,
                        title: L("已融入状态三合一图标"),
                        subtitle: L("可在下方“菜单栏显示”中拖拽或用箭头调整它在监控栏中的顺序")
                    ) {
                        Button(L("前往设置")) {
                            onOpenStatusTrioSettings()
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsRow(title: L("菜单栏样式")) {
                    SettingsSegmentedControl(
                        items: PerformanceMenuBarStyle.allCases,
                        selection: $config.menuBarStyle,
                        title: \.title,
                        equalWidth: false
                    )
                }
                .settingsAnchor(.performanceMenuBarStyle)

                SettingsCardDivider()

                SettingsToggleRow(
                    title: L("合并 CPU 和 GPU"),
                    isOn: $config.combineProcessors
                )
                .disabled(!config.canCombineProcessors)
                .settingsAnchor(.combinePerformanceProcessors)

                SettingsCardDivider()

                SettingsRow(title: L("刷新间隔")) {
                    SettingsSegmentedControl(
                        items: PerformanceRefreshInterval.allCases,
                        selection: $config.refreshInterval,
                        title: \.title,
                        equalWidth: false
                    )
                }
                .settingsAnchor(.performanceRefreshInterval)
            }
            .disabled(!config.enabled)

            SettingsCard(
                title: L("菜单栏显示"),
                footer: L("可拖拽或点击上下箭头调整顺序，仅采集勾选的项目。左键点击菜单栏可查看监控详情，右键打开设置与快捷操作；低电量模式会放慢刷新，部分机型可能无法读取 GPU 或温度。")
            ) {
                if statusTrioConfig.isIntegratedWithMonitor {
                    let entries = StatusTrioConfig.combinedMonitorOrder(
                        performanceOrder: config.order,
                        trioIndex: statusTrioConfig.monitorBarIndex
                    )
                    ForEach(Array(entries.enumerated()), id: \.element) { index, item in
                        if index > 0 { SettingsCardDivider() }
                        switch item {
                        case .metric(let metric):
                            metricRow(metric, index: index, count: entries.count)
                        case .statusTrio:
                            statusTrioRow(index: index, count: entries.count)
                        }
                    }
                } else {
                    let ordered = PerformanceConfig.normalizedOrder(config.order)
                    ForEach(Array(ordered.enumerated()), id: \.element) { index, item in
                        if index > 0 { SettingsCardDivider() }
                        metricRow(item, index: index, count: ordered.count)
                    }
                }
            }
            .disabled(!config.enabled)

            SettingsCard(
                title: L("监控浮窗")
            ) {
                SettingsRow(
                    title: L("浮窗特效"),
                    subtitle: config.effectLevel.summary
                ) {
                    SettingsSegmentedControl(
                        items: PerformanceEffectLevel.allCases,
                        selection: $config.effectLevel,
                        title: \.title,
                        equalWidth: false
                    )
                }
                .settingsAnchor(.performanceEffects)

                SettingsCardDivider()

                SettingsToggleRow(
                    title: L("显示蓝牙外设电量"),
                    subtitle: L("在监控浮窗的“硬件”页展示已连接的蓝牙耳机、鼠标和键盘电量（仅打开浮窗时本机读取）"),
                    isOn: $config.showBluetoothBattery
                )
                .settingsAnchor(.bluetoothBattery)

                SettingsCardDivider()

                SettingsToggleRow(
                    title: L("显示本机监听端口"),
                    subtitle: L("在监控浮窗的“网络”页按需查看本机 TCP 监听端口并支持终止占用进程"),
                    isOn: $config.showListeningPorts
                )
                .settingsAnchor(.listeningPorts)
            }
            .disabled(!config.enabled)

            SettingsCard(title: L("提醒与告警")) {
                SettingsToggleRow(
                    symbol: "bell.badge",
                    title: L("资源与低电提醒"),
                    subtitle: L("CPU 持续过高、内存压力紧张或蓝牙外设低电量时发送系统通知（15 分钟内不重复打扰）"),
                    isOn: $config.alertsEnabled
                )
                .settingsAnchor(.performanceAlerts)
                .onChange(of: config.alertsEnabled) { _, enabled in
                    if enabled {
                        PerformanceAlertNotifier.requestAuthorizationIfNeeded()
                    }
                }

                if config.alertsEnabled {
                    SettingsCardDivider()

                    SettingsPickerRow(
                        symbol: "cpu",
                        title: L("CPU 持续高占用阈值"),
                        subtitle: L("连续 3 次采样达到或超过该阈值时提醒"),
                        selection: $config.cpuAlertThreshold
                    ) {
                        if ![75, 85, 95].contains(config.cpuAlertThreshold) {
                            Text("\(config.cpuAlertThreshold)%").tag(config.cpuAlertThreshold)
                        }
                        Text("75%").tag(75)
                        Text("85%").tag(85)
                        Text("95%").tag(95)
                    }

                    SettingsCardDivider()

                    SettingsPickerRow(
                        symbol: "battery.25",
                        title: L("蓝牙低电量提醒阈值"),
                        subtitle: L("已连接蓝牙外设电量低于或等于该阈值时提醒"),
                        selection: $config.bluetoothLowBatteryThreshold
                    ) {
                        if ![10, 15, 20].contains(config.bluetoothLowBatteryThreshold) {
                            Text("\(config.bluetoothLowBatteryThreshold)%").tag(config.bluetoothLowBatteryThreshold)
                        }
                        Text("10%").tag(10)
                        Text("15%").tag(15)
                        Text("20%").tag(20)
                    }
                }
            }
            .disabled(!config.enabled)

            SettingsCard(
                title: L("系统工具"),
                footer: L("想看哪个程序占用最多，可打开活动监视器；外接盘安全推出与占用进程排查可在监控浮窗的“硬件”页操作。内存占用不包含可回收的文件缓存。")
            ) {
                SettingsRow(
                    symbol: "waveform.path.ecg",
                    title: L("活动监视器"),
                    subtitle: L("查看各进程完整的 CPU、内存、能耗与网络详情")
                ) {
                    Button(L("打开活动监视器")) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "sparkles.rectangle.stack.fill",
                    symbolColor: .mint,
                    title: L("清理与升级"),
                    subtitle: cleanerEnabled
                        ? L("在监控浮窗右上角与“硬件”页也可快速直达清理与升级工作台")
                        : L("需先在“清理与升级”页开启功能")
                ) {
                    if cleanerEnabled {
                        Button(L("打开清理与升级…")) {
                            CleanerWindowController.shared.show()
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    } else {
                        Button(L("前往开启")) {
                            onOpenCleanerSettings()
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }
            }
        }
        .onAppear { monitor.setSettingsVisible(windowVisible) }
        .onChange(of: windowVisible) { _, visible in monitor.setSettingsVisible(visible) }
        .onDisappear { monitor.setSettingsVisible(false) }
    }

    private var styleHint: String? {
        let combined = config.canCombineProcessors && config.combineProcessors
        switch config.menuBarStyle {
        case .text:
            return L("图表样式可将 CPU 和 GPU 放在同一组。")
        case .icons:
            return combined ? L("芯片内左侧为 CPU，右侧为 GPU。悬停菜单栏可查看读数。")
                            : L("悬停菜单栏可查看读数。")
        case .trend:
            if combined && config.network {
                return L("处理器实线为 CPU、虚线为 GPU；网速实线为下载、虚线为上传。")
            } else if combined {
                return L("实线为 CPU，虚线为 GPU。")
            } else if config.network {
                return L("网速实线为下载，虚线为上传。")
            }
            return nil
        }
    }

    private func binding(for metric: PerformanceMetric) -> Binding<Bool> {
        switch metric {
        case .cpu: $config.cpu
        case .gpu: $config.gpu
        case .memory: $config.memory
        case .temperature: $config.temperature
        case .network: $config.network
        }
    }

    private func anchor(for metric: PerformanceMetric) -> SettingsItem.ID {
        switch metric {
        case .cpu: .cpuUsage
        case .gpu: .gpuUsage
        case .memory: .memoryUsage
        case .temperature: .chipTemperature
        case .network: .networkSpeed
        }
    }

    @ViewBuilder
    private func metricDetail(for metric: PerformanceMetric) -> some View {
        switch metric {
        case .cpu:
            Text(L("处理器总占用"))
        case .gpu:
            if config.enabled && config.gpu && windowVisible {
                LiveGPUDetail(monitor: monitor)
            } else {
                Text(monitor.currentSnapshot.gpuCount > 1 ? L("显示占用最高的一块 GPU") : L("图形处理器占用"))
            }
        case .memory:
            if config.enabled && config.memory && windowVisible {
                LiveMemoryDetail(monitor: monitor)
            } else {
                Text(config.enabled && config.memory
                     ? (monitor.currentSnapshot.memory?.description ?? L("应用、联动和压缩内存"))
                     : L("应用、联动和压缩内存"))
            }
        case .temperature:
            Text(L("CPU 核心传感器的平均温度"))
        case .network:
            Text(L("实时上传与下载速率"))
        }
    }

    private func moveEntry(_ entry: MonitorMenuBarEntry, offset: Int) {
        if statusTrioConfig.isIntegratedWithMonitor {
            StatusTrioConfig.moveCombinedMonitorEntry(
                entry,
                offset: offset,
                performance: &config,
                statusTrio: &statusTrioConfig
            )
        } else if case .metric(let metric) = entry {
            config.moveMetric(metric, offset: offset)
        }
    }

    private func metricRow(_ metric: PerformanceMetric, index: Int, count: Int) -> some View {
        let isOn = binding(for: metric)
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: 14)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(metric.title)
                    .font(.system(size: 13))
                metricDetail(for: metric)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Group {
                if config.enabled && isOn.wrappedValue {
                    if windowVisible {
                        LiveMetricReadout(monitor: monitor, metric: metric)
                    } else {
                        Text(monitor.currentSnapshot.text(metric))
                    }
                } else {
                    Text("—")
                }
            }
            .font(.callout)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(minWidth: 56, alignment: .trailing)
            .fixedSize()

            HStack(spacing: 2) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        moveEntry(.metric(metric), offset: -1)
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
                        moveEntry(.metric(metric), offset: 1)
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
                .accessibilityLabel(metric.title)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .settingsAnchor(anchor(for: metric))
        .onDrag {
            let entry = MonitorMenuBarEntry.metric(metric)
            dragState.dragging = entry
            return NSItemProvider(object: entry.id as NSString)
        }
        .onDrop(of: [.plainText], delegate: MetricDropDelegate(target: .metric(metric), config: $config, statusTrioConfig: $statusTrioConfig, dragState: dragState))
    }

    private func statusTrioRow(index: Int, count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: 14)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(L("状态三合一"))
                    .font(.system(size: 13))
                Text(L("Wi-Fi、电量与音量合并图标（悬停滚轮调音）"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            LiveStatusTrioRowBadge(service: StatusTrioService.shared, config: statusTrioConfig)
                .frame(minWidth: 56, alignment: .trailing)

            HStack(spacing: 2) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        moveEntry(.statusTrio, offset: -1)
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
                        moveEntry(.statusTrio, offset: 1)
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

            Button {
                onOpenStatusTrioSettings()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(HoverIconStyle(size: .row))
            .help(L("前往状态三合一设置"))
            .accessibilityLabel(L("前往状态三合一设置"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onDrag {
            dragState.dragging = .statusTrio
            return NSItemProvider(object: MonitorMenuBarEntry.statusTrio.id as NSString)
        }
        .onDrop(of: [.plainText], delegate: MetricDropDelegate(target: .statusTrio, config: $config, statusTrioConfig: $statusTrioConfig, dragState: dragState))
    }
}

// MARK: - 实时菜单栏样式预览

private struct MenuBarPreviewRow: View {
    let config: PerformanceConfig
    let monitor: PerformanceMonitor
    let statusTrioConfig: StatusTrioConfig
    let windowVisible: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var isLive: Bool { config.enabled && windowVisible && config.isActive }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text(L("菜单栏预览"))
                    .font(.system(size: 13))
                SettingsStatusPill(
                    text: isLive ? L("实时") : L("示例"),
                    dotColor: isLive ? .green : .secondary.opacity(0.5),
                    tint: isLive ? .green : .secondary
                )
            }
            Spacer(minLength: 12)

            Group {
                if config.enabled && windowVisible {
                    LiveMenuBarPreviewCanvas(config: config, monitor: monitor, statusTrioConfig: statusTrioConfig)
                } else {
                    MenuBarPreviewCanvas(
                        config: config,
                        statusTrioConfig: statusTrioConfig,
                        snapshot: PerformanceSnapshot(),
                        history: PerformanceHistory()
                    )
                }
            }
            .padding(.horizontal, 10)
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
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct LiveMenuBarPreviewCanvas: View {
    let config: PerformanceConfig
    @ObservedObject var monitor: PerformanceMonitor
    let statusTrioConfig: StatusTrioConfig

    var body: some View {
        MenuBarPreviewCanvas(
            config: config,
            statusTrioConfig: statusTrioConfig,
            snapshot: monitor.snapshot,
            history: monitor.history
        )
    }
}

private struct MenuBarPreviewCanvas: View {
    let config: PerformanceConfig
    let statusTrioConfig: StatusTrioConfig
    let snapshot: PerformanceSnapshot
    let history: PerformanceHistory
    @Environment(\.colorScheme) private var colorScheme

    private static let fallbackCurve: [(cpu: Double, gpu: Double, mem: Double, temp: Double, down: Double, up: Double)] = [
        (16, 12, 54, 50, 320_000, 48_000),
        (19, 14, 55, 51, 580_000, 62_000),
        (28, 22, 56, 52, 920_000, 95_000),
        (22, 16, 56, 52, 410_000, 54_000),
        (31, 25, 57, 53, 1_450_000, 180_000),
        (26, 20, 57, 53, 1_120_000, 120_000),
        (21, 15, 58, 53, 760_000, 88_000),
        (25, 19, 58, 54, 1_080_000, 115_000),
        (23, 17, 58, 54, 980_000, 102_000),
        (24, 18, 58, 54, 1_250_000, 140_000),
    ]

    var body: some View {
        let _ = PerformanceMenuBarImage.prepareForBackgroundRendering()
        let tint: PerformanceMenuBarImage.Tint = colorScheme == .dark ? .darkMenuBar : .lightMenuBar
        let previewConfig = effectivePreviewConfig
        let previewSnap = mergedSnapshot(snapshot)
        let previewHist = mergedHistory(history, latest: previewSnap)
        let brand = BrandMark.menuBarCGImage(needsAttention: false)

        let trioImage: NSImage? = statusTrioConfig.isIntegratedWithMonitor
            ? StatusTrioIconRenderer.renderNSImage(
                state: StatusTrioService.shared.iconState(config: statusTrioConfig),
                tint: colorScheme == .dark ? .darkMenuBar : .lightMenuBar
            )
            : nil
        let trioSlot = trioImage.flatMap { image in
            StatusMenu.trioSlot(
                performanceConfig: previewConfig,
                statusTrioConfig: statusTrioConfig,
                trioWidth: image.size.width
            )
        }
        let rendered = PerformanceMenuBarImage.makeCGImage(
            snapshot: previewSnap,
            history: previewHist,
            configuration: previewConfig,
            needsAttention: false,
            tint: tint,
            scale: PerformanceMenuBarImage.backingScale(),
            brandCG: brand,
            trioSlot: trioSlot
        )

        Group {
            if previewConfig.isActive, let rendered, let trioImage, let trioSlot {
                let image = NSImage(cgImage: rendered.image, size: rendered.size)
                let trioX = PerformanceMenuBarImage.trioOriginX(for: previewConfig, trioSlot: trioSlot)
                ZStack(alignment: .leading) {
                    Image(nsImage: image)
                        .interpolation(.high)
                        .frame(width: rendered.size.width, height: rendered.size.height)
                    Image(nsImage: trioImage)
                        .interpolation(.high)
                        .frame(width: trioImage.size.width, height: trioImage.size.height)
                        .offset(x: trioX)
                }
            } else if !previewConfig.isActive, let trioImage {
                Image(nsImage: trioImage)
                    .interpolation(.high)
                    .frame(width: trioImage.size.width, height: trioImage.size.height)
            } else if let rendered {
                let image = NSImage(cgImage: rendered.image, size: rendered.size)
                Image(nsImage: image)
                    .interpolation(.high)
                    .frame(width: rendered.size.width, height: rendered.size.height)
            } else if let trioImage {
                Image(nsImage: trioImage)
                    .interpolation(.high)
                    .frame(width: trioImage.size.width, height: trioImage.size.height)
            } else {
                Text("—")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var effectivePreviewConfig: PerformanceConfig {
        var copy = config
        if !copy.enabled {
            copy.enabled = true
        }
        return copy
    }

    private func mergedSnapshot(_ raw: PerformanceSnapshot) -> PerformanceSnapshot {
        var result = raw
        if result.cpu == nil { result.cpu = 24 }
        if result.gpu == nil { result.gpu = 18 }
        if result.memory == nil {
            result.memory = MemoryUsage(used: 18.4 * 1_073_741_824, total: 32 * 1_073_741_824)
        }
        if result.temperature == nil { result.temperature = 54 }
        if result.network == nil {
            result.network = NetworkUsage(downloadBytesPerSecond: 1_250_000, uploadBytesPerSecond: 140_000)
        }
        if result.sampledAt == nil { result.sampledAt = Date() }
        return result
    }

    private func mergedHistory(_ raw: PerformanceHistory, latest: PerformanceSnapshot) -> PerformanceHistory {
        let capacity = PerformanceHistory.capacity
        let cpus = raw.values(for: .cpu)
        let gpus = raw.values(for: .gpu)
        let mems = raw.values(for: .memory)
        let temps = raw.values(for: .temperature)
        let nets = raw.networkSeries()
        let liveCount = cpus.count

        var built = PerformanceHistory()
        for i in 0..<capacity {
            let fallback = Self.fallbackCurve[i % Self.fallbackCurve.count]
            let liveOffset = i - (capacity - liveCount)
            let isLiveIndex = liveOffset >= 0 && liveOffset < liveCount

            var point = PerformanceSnapshot()
            point.cpu = (isLiveIndex ? cpus[liveOffset] : nil) ?? (i == capacity - 1 ? latest.cpu : fallback.cpu)
            point.gpu = (isLiveIndex ? gpus[liveOffset] : nil) ?? (i == capacity - 1 ? latest.gpu : fallback.gpu)
            let memPct = (isLiveIndex ? mems[liveOffset] : nil) ?? (i == capacity - 1 ? latest.memory?.percent : fallback.mem) ?? fallback.mem
            point.memory = MemoryUsage(used: memPct, total: 100)
            point.temperature = (isLiveIndex ? temps[liveOffset] : nil) ?? (i == capacity - 1 ? latest.temperature : fallback.temp)
            let down = (isLiveIndex ? nets.download[liveOffset] : nil) ?? (i == capacity - 1 ? latest.network?.downloadBytesPerSecond : fallback.down) ?? fallback.down
            let up = (isLiveIndex ? nets.upload[liveOffset] : nil) ?? (i == capacity - 1 ? latest.network?.uploadBytesPerSecond : fallback.up) ?? fallback.up
            point.network = NetworkUsage(downloadBytesPerSecond: down, uploadBytesPerSecond: up)
            point.sampledAt = Date()
            built.append(point)
        }
        return built
    }
}

// MARK: - 拖拽排序与局部实时订阅

private final class MetricDragState: ObservableObject {
    @Published var dragging: MonitorMenuBarEntry?
}

private struct MetricDropDelegate: DropDelegate {
    let target: MonitorMenuBarEntry
    @Binding var config: PerformanceConfig
    @Binding var statusTrioConfig: StatusTrioConfig
    @ObservedObject var dragState: MetricDragState

    func dropEntered(info: DropInfo) {
        guard let source = dragState.dragging, source != target else { return }
        if statusTrioConfig.isIntegratedWithMonitor {
            let entries = StatusTrioConfig.combinedMonitorOrder(
                performanceOrder: config.order,
                trioIndex: statusTrioConfig.monitorBarIndex
            )
            guard let from = entries.firstIndex(of: source),
                  let to = entries.firstIndex(of: target)
            else { return }
            withAnimation(.easeInOut(duration: 0.16)) {
                StatusTrioConfig.moveCombinedMonitorEntries(
                    from: IndexSet(integer: from),
                    to: to > from ? to + 1 : to,
                    performance: &config,
                    statusTrio: &statusTrioConfig
                )
            }
        } else if case .metric(let sourceMetric) = source, case .metric(let targetMetric) = target {
            let ordered = PerformanceConfig.normalizedOrder(config.order)
            guard let from = ordered.firstIndex(of: sourceMetric),
                  let to = ordered.firstIndex(of: targetMetric)
            else { return }
            withAnimation(.easeInOut(duration: 0.16)) {
                config.moveMetrics(from: IndexSet(integer: from), to: to > from ? to + 1 : to)
            }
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

private struct LiveStatusTrioRowBadge: View {
    @ObservedObject var service: StatusTrioService
    let config: StatusTrioConfig
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tint: StatusTrioIconTint = colorScheme == .dark ? .darkMenuBar : .lightMenuBar
        if let image = StatusTrioIconRenderer.renderNSImage(state: service.iconState(config: config), tint: tint) {
            Image(nsImage: image)
                .interpolation(.high)
                .frame(width: image.size.width, height: image.size.height)
        }
    }
}

/// 仅在设置窗口可见且对应指标开启时订阅实时读数，避免整个表单每 2 秒重建和触发布局约束重算。
private struct LiveMetricReadout: View {
    @ObservedObject var monitor: PerformanceMonitor
    let metric: PerformanceMetric

    var body: some View {
        Text(monitor.snapshot.text(metric))
    }
}

private struct LiveGPUDetail: View {
    @ObservedObject var monitor: PerformanceMonitor

    var body: some View {
        Text(monitor.snapshot.gpuCount > 1 ? L("显示占用最高的一块 GPU") : L("图形处理器占用"))
    }
}

private struct LiveMemoryDetail: View {
    @ObservedObject var monitor: PerformanceMonitor

    var body: some View {
        Text(monitor.snapshot.memory?.description ?? L("应用、联动和压缩内存"))
    }
}
