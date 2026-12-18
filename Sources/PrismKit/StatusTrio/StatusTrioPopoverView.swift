// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
final class StatusTrioPopoverModel: ObservableObject {
    @Published var isPresented = false
    @Published var audioOutputsExpanded = false
    @Published var audioInputsExpanded = false
    @Published var wifiNetworksExpanded = false
    @Published var bluetoothShowAll = false
    @Published var passwordTargetID: String?
    @Published var passwordInput = ""
    @Published var passwordError: String?
    @Published var copiedTextID: String?
    @Published var actionNotice: String?
    @Published var measuredContentHeight: CGFloat = 380
    @Published var maxPanelBodyHeight: CGFloat = 560
    @Published var needsScrolling = false

    var collapsedContentHeight: CGFloat?
    var lastMeasuredContentHeight: CGFloat?

    var hasExpandedSubsections: Bool {
        audioOutputsExpanded
            || audioInputsExpanded
            || wifiNetworksExpanded
            || bluetoothShowAll
            || passwordTargetID != nil
    }

    private var copiedWorkItem: DispatchWorkItem?
    private var noticeWorkItem: DispatchWorkItem?

    func recordMeasuredHeight(_ height: CGFloat) {
        guard height > 0 else { return }
        lastMeasuredContentHeight = height
        if !hasExpandedSubsections {
            collapsedContentHeight = height
        }
        if abs(measuredContentHeight - height) > 0.5 {
            measuredContentHeight = height
        }
    }

    func beginPasswordPrompt(for networkID: String) {
        passwordTargetID = networkID
        passwordInput = ""
        passwordError = nil
    }

    func cancelPasswordPrompt() {
        passwordTargetID = nil
        passwordInput = ""
        passwordError = nil
    }

    func markCopied(_ id: String, value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        copiedTextID = id
        showNotice(L("已复制：%@", value))
        copiedWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            if self?.copiedTextID == id {
                self?.copiedTextID = nil
            }
        }
        copiedWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: item)
    }

    func showNotice(_ message: String) {
        actionNotice = message
        noticeWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            if self?.actionNotice == message {
                self?.actionNotice = nil
            }
        }
        noticeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }

    func resetTransientState(clearHeightCache: Bool = false) {
        copiedWorkItem?.cancel()
        copiedWorkItem = nil
        noticeWorkItem?.cancel()
        noticeWorkItem = nil
        isPresented = false
        audioOutputsExpanded = false
        audioInputsExpanded = false
        wifiNetworksExpanded = false
        bluetoothShowAll = false
        passwordTargetID = nil
        passwordInput = ""
        passwordError = nil
        copiedTextID = nil
        actionNotice = nil
        needsScrolling = false
        if clearHeightCache {
            collapsedContentHeight = nil
            lastMeasuredContentHeight = nil
            measuredContentHeight = 380
        } else if let cached = collapsedContentHeight ?? lastMeasuredContentHeight {
            measuredContentHeight = cached
        }
    }
}

private struct StatusTrioContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct TrioPalette {
    let isDark: Bool

    init(_ colorScheme: ColorScheme) {
        self.isDark = colorScheme == .dark
    }

    var primaryText: Color {
        isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.88)
    }

    var secondaryText: Color {
        isDark ? Color.white.opacity(0.72) : Color.black.opacity(0.58)
    }

    var tertiaryText: Color {
        isDark ? Color.white.opacity(0.54) : Color.black.opacity(0.45)
    }

    var dividerColor: Color {
        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.09)
    }

    var trackFill: Color {
        isDark ? Color.white.opacity(0.13) : Color.black.opacity(0.08)
    }

    var subTileFill: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.045)
    }

    var rowHoverFill: Color {
        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
    }

    var controlGlassTint: Color? {
        isDark ? Color.white.opacity(0.10) : nil
    }

    var toastTint: Color {
        isDark ? Color.black.opacity(0.32) : Color.white.opacity(0.58)
    }
}

private struct TrioCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(Color.white.opacity(isDark ? 0.08 : 0.48)))
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isDark ? 0.22 : 0.75),
                            Color.white.opacity(isDark ? 0.05 : 0.16),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
            )
    }
}

private struct TrioGlassPillModifier: ViewModifier {
    var tint: Color? = nil
    var interactive = true
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), ScreenshotRenderMode.shouldUseLiquidGlass {
            var glass: Glass = .regular
            if let tint { glass = glass.tint(tint) }
            if interactive { glass = glass.interactive() }
            return AnyView(content.glassEffect(glass, in: Capsule()))
        } else {
            let isDark = colorScheme == .dark
            return AnyView(
                content
                    .background(Capsule().fill(.ultraThinMaterial))
                    .overlay {
                        if let tint {
                            Capsule().fill(tint).allowsHitTesting(false)
                        }
                    }
                    .overlay(
                        Capsule().strokeBorder(
                            Color.white.opacity(isDark ? 0.20 : 0.65),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                    )
            )
        }
    }
}

/// Status Trio 左键四合一控制面板视图（通过独立 Model 持有局部状态，兼容仅安装 Command Line Tools 的构建环境）。
struct StatusTrioPopoverView: View {
    static let panelWidth: CGFloat = 348

    @ObservedObject var configStore: ConfigStore
    @ObservedObject var service: StatusTrioService
    @ObservedObject var model: StatusTrioPopoverModel
    @ObservedObject private var chargingManager = ChargingManager.shared
    let onOpenSettings: (SettingsTab?) -> Void
    let onDismiss: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: TrioPalette { TrioPalette(colorScheme) }
    private var config: StatusTrioConfig { configStore.config.statusTrio }

    private var renderedSections: [StatusTrioSection] {
        config.visibleSections.filter { section in
            section != .battery || service.hasBattery
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(.vertical) {
                VStack(spacing: 10) {
                    headerBar

                    LinearGradient(
                        colors: [.clear, palette.dividerColor, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: 0.75)

                    if renderedSections.isEmpty {
                        emptyCard
                    } else {
                        ForEach(renderedSections) { section in
                            sectionView(for: section)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 12)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: StatusTrioContentHeightKey.self, value: geo.size.height)
                    }
                )
            }
            .scrollIndicators(model.needsScrolling ? .automatic : .hidden)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDisabled(!model.needsScrolling)
            .onPreferenceChange(StatusTrioContentHeightKey.self) { height in
                model.recordMeasuredHeight(height)
            }

            if let notice = model.actionNotice {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryText)
                    Text(notice)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .modifier(TrioGlassPillModifier(tint: palette.toastTint, interactive: false))
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .foregroundStyle(palette.primaryText)
        .frame(width: Self.panelWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .opacity(reduceMotion || model.isPresented ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.actionNotice)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.16))
                    .frame(width: 28, height: 28)
                Image(systemName: "switch.2")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(L("状态三合一"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Text(L("音频 · 网络 · 蓝牙 · 电池"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.secondaryText)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                headerButton(symbol: "arrow.clockwise", help: L("立即刷新状态")) {
                    service.refreshAll(includeBluetooth: true)
                    if model.wifiNetworksExpanded {
                        service.networkController.scanNearbyNetworks()
                    }
                }
                headerButton(symbol: "gearshape", help: L("打开状态三合一设置")) {
                    onDismiss()
                    onOpenSettings(.statusTrio)
                }
            }
        }
    }

    private func headerButton(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.primaryText)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
                .modifier(TrioGlassPillModifier(tint: palette.controlGlassTint, interactive: true))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var emptyCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 18))
                .foregroundStyle(palette.secondaryText)
            Text(L("未启用任何控制面板模块"))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.primaryText)
            Button(L("前往状态三合一设置")) {
                onDismiss()
                onOpenSettings(.statusTrio)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .modifier(TrioCardModifier())
    }

    @ViewBuilder
    private func sectionView(for section: StatusTrioSection) -> some View {
        switch section {
        case .audio:
            audioCard
        case .wifi:
            wifiCard
        case .bluetooth:
            bluetoothCard
        case .battery:
            if let battery = service.battery {
                batteryCard(battery)
            }
        }
    }

    // MARK: - Audio Card

    private var audioCard: some View {
        let audio = service.audio
        let volPct = Int((audio.outputVolume * 100).rounded())
        let symbol = StatusTrioAudioController.volumeSymbol(volume: audio.outputVolume, isMuted: audio.isOutputMuted)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(audio.isOutputMuted ? Color.orange : Color.accentColor)
                    .frame(width: 16)
                Text(L("音频"))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button {
                    _ = service.audioController.toggleOutputMute()
                } label: {
                    Text(audio.isOutputMuted ? L("已静音") : "\(volPct)%")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(audio.isOutputMuted ? Color.orange : palette.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.subTileFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .help(audio.isOutputMuted ? L("取消静音") : L("静音输出"))
            }

            HStack(spacing: 8) {
                Button {
                    _ = service.audioController.toggleOutputMute()
                } label: {
                    Image(systemName: symbol)
                        .font(.system(size: 12))
                        .foregroundStyle(audio.isOutputMuted ? Color.orange : palette.secondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Slider(
                    value: Binding(
                        get: { audio.isOutputMuted ? 0 : audio.outputVolume },
                        set: { _ = service.audioController.setOutputVolume($0) }
                    ),
                    in: 0...1
                )
                .disabled(!audio.canAdjustVolume)
                .controlSize(.small)
            }

            if !audio.canAdjustVolume {
                Text(L("当前输出设备不支持系统音量调节"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.tertiaryText)
            }

            // 输出设备选择器
            Button {
                model.audioOutputsExpanded.toggle()
            } label: {
                HoverReader { hovering in
                    HStack(spacing: 7) {
                        Image(systemName: audio.defaultOutput?.category.symbol ?? "speaker.wave.2")
                            .font(.system(size: 11.5))
                            .foregroundStyle(audio.isBluetoothOutputActive ? Color.blue : palette.secondaryText)
                            .frame(width: 15)
                        Text(audio.defaultOutput?.name ?? L("无可用输出设备"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(L("输出"))
                            .font(.system(size: 10))
                            .foregroundStyle(palette.tertiaryText)
                        Image(systemName: model.audioOutputsExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(hovering ? palette.rowHoverFill : palette.subTileFill)
                    )
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)

            if model.audioOutputsExpanded && !audio.outputDevices.isEmpty {
                VStack(spacing: 2) {
                    ForEach(audio.outputDevices) { device in
                        deviceSelectionRow(
                            symbol: device.category.symbol,
                            name: device.name,
                            selected: device.isDefault,
                            accent: device.isBluetooth ? .blue : .accentColor
                        ) {
                            _ = service.audioController.setDefaultOutputDevice(uid: device.id)
                        }
                    }
                }
                .padding(.leading, 4)
            }

            // 麦克风快捷行
            HStack(spacing: 6) {
                Button {
                    _ = service.audioController.toggleInputMute()
                } label: {
                    Image(systemName: audio.isInputMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(audio.isInputMuted ? Color.orange : palette.secondaryText)
                        .frame(width: 24, height: 24)
                        .background(palette.subTileFill, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(audio.defaultInput == nil)
                .help(audio.isInputMuted ? L("取消麦克风静音") : L("静音麦克风"))

                Button {
                    model.audioInputsExpanded.toggle()
                } label: {
                    HoverReader { hovering in
                        HStack(spacing: 6) {
                            Text(audio.defaultInput?.name ?? L("无可用麦克风"))
                                .font(.system(size: 11))
                                .foregroundStyle(audio.isInputMuted ? Color.orange : palette.secondaryText)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(audio.isInputMuted ? L("已闭麦") : L("输入"))
                                .font(.system(size: 10))
                                .foregroundStyle(audio.isInputMuted ? Color.orange : palette.tertiaryText)
                            Image(systemName: model.audioInputsExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(hovering ? palette.rowHoverFill : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
            }

            if model.audioInputsExpanded && !audio.inputDevices.isEmpty {
                VStack(spacing: 2) {
                    ForEach(audio.inputDevices) { device in
                        deviceSelectionRow(
                            symbol: "mic.fill",
                            name: device.name,
                            selected: device.isDefault,
                            accent: .accentColor
                        ) {
                            _ = service.audioController.setDefaultInputDevice(uid: device.id)
                        }
                    }
                }
                .padding(.leading, 4)
            }
        }
        .padding(11)
        .modifier(TrioCardModifier())
    }

    private func deviceSelectionRow(
        symbol: String,
        name: String,
        selected: Bool,
        accent: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: 7) {
                    Image(systemName: symbol)
                        .font(.system(size: 10.5))
                        .foregroundStyle(selected ? accent : palette.secondaryText)
                        .frame(width: 14)
                    Text(name)
                        .font(.system(size: 11.5, weight: selected ? .medium : .regular))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(hovering ? palette.rowHoverFill : Color.clear)
                )
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Wi-Fi Card

    private var wifiCard: some View {
        let net = service.network

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: wifiCardSymbol(for: net.connectionKind))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(wifiCardColor(for: net.connectionKind))
                    .frame(width: 16)
                Text(net.connectionKind == .ethernet ? L("网络") : L("Wi-Fi"))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if net.wifiAvailable {
                    Toggle("", isOn: Binding(
                        get: { net.wifiPowerOn },
                        set: { service.networkController.setWiFiPower($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(net.isTogglingPower)
                    .accessibilityLabel(L("Wi-Fi 开关"))
                }
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(networkHeadline(for: net))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    if let sub = networkSubline(for: net) {
                        Text(sub)
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)

                if net.connectionKind == .wifi {
                    SignalBarsBadge(bars: net.signalBars)
                }
            }

            // 网络元信息芯片（IPv4 可点击复制）
            if net.ipv4Address != nil || net.bandLabel != nil || net.transmitRateMbps != nil {
                HStack(spacing: 6) {
                    if let ip = net.ipv4Address {
                        Button {
                            model.markCopied("wifi.ip", value: ip)
                        } label: {
                            HStack(spacing: 4) {
                                Text(ip)
                                    .font(.system(size: 10.5))
                                    .monospacedDigit()
                                Image(systemName: model.copiedTextID == "wifi.ip" ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 9))
                                    .foregroundStyle(model.copiedTextID == "wifi.ip" ? Color.green : palette.secondaryText)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(palette.subTileFill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(L("点击复制本机 IP"))
                    }
                    if let band = net.bandLabel {
                        metaChip(band)
                    }
                    if let rate = net.transmitRateMbps {
                        metaChip(String(format: "%.0f Mbps", rate))
                    }
                }
            }

            // 未授权定位时的温和按需提示
            if net.connectionKind == .wifi && net.ssid == nil && !net.locationStatus.isAuthorized {
                Button {
                    service.networkController.requestLocationAuthorization()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "location.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.blue)
                        Text(net.locationStatus == .notDetermined
                             ? L("授权定位以显示 Wi-Fi 名称")
                             : L("在系统设置中开启定位以显示 Wi-Fi 名称"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.blue.opacity(colorScheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if net.wifiPowerOn {
                HStack(spacing: 6) {
                    Button {
                        model.wifiNetworksExpanded.toggle()
                        if model.wifiNetworksExpanded {
                            service.networkController.scanNearbyNetworks()
                        } else {
                            model.cancelPasswordPrompt()
                        }
                    } label: {
                        HoverReader { hovering in
                            HStack(spacing: 6) {
                                Text(L("附近网络"))
                                    .font(.system(size: 11.5, weight: .medium))
                                if net.isScanning {
                                    ProgressView()
                                        .controlSize(.mini)
                                } else if !net.nearbyNetworks.isEmpty {
                                    Text("\(net.nearbyNetworks.count)")
                                        .font(.system(size: 10.5))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.secondaryText)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: model.wifiNetworksExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(hovering ? palette.rowHoverFill : palette.subTileFill)
                            )
                            .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)

                    if model.wifiNetworksExpanded {
                        Button {
                            service.networkController.scanNearbyNetworks()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 24, height: 24)
                                .background(palette.subTileFill, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(net.isScanning)
                        .help(L("重新扫描附近网络"))
                    }
                }

                if model.wifiNetworksExpanded {
                    nearbyNetworksList(net)
                }
            }

            if let err = net.lastError, !err.isEmpty {
                Text(err)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button(L("Wi-Fi 设置…")) {
                    onDismiss()
                    StatusTrioNetworkController.openWiFiSystemSettings()
                }
                .buttonStyle(.link)
                .font(.system(size: 10.5))
            }
        }
        .padding(11)
        .modifier(TrioCardModifier())
    }

    @ViewBuilder
    private func nearbyNetworksList(_ net: StatusTrioNetworkState) -> some View {
        if net.nearbyNetworks.isEmpty {
            Text(net.isScanning ? L("正在扫描附近网络…") : L("未发现附近 Wi-Fi 网络"))
                .font(.system(size: 11))
                .foregroundStyle(palette.secondaryText)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
        } else {
            VStack(spacing: 3) {
                ForEach(net.nearbyNetworks.prefix(10)) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Button {
                            handleNetworkTap(item)
                        } label: {
                            HoverReader { hovering in
                                HStack(spacing: 7) {
                                    SignalBarsBadge(bars: item.signalBars)
                                    Text(item.ssid)
                                        .font(.system(size: 11.5, weight: item.isCurrent ? .semibold : .regular))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    if let band = item.bandLabel {
                                        Text(band)
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(palette.tertiaryText)
                                    }
                                    if item.isSecured {
                                        Image(systemName: "lock.fill")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                    if net.connectingNetworkID == item.id {
                                        ProgressView()
                                            .controlSize(.mini)
                                    } else if item.isCurrent {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(hovering ? palette.rowHoverFill : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(net.connectingNetworkID != nil)

                        if model.passwordTargetID == item.id {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    SecureField(L("输入网络密码"), text: $model.passwordInput)
                                        .textFieldStyle(.roundedBorder)
                                        .controlSize(.small)
                                        .onSubmit { submitPasswordConnect(for: item) }
                                    Button(L("连接")) {
                                        submitPasswordConnect(for: item)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(model.passwordInput.isEmpty || net.connectingNetworkID != nil)

                                    Button(L("取消")) {
                                        model.cancelPasswordPrompt()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                if let pwErr = model.passwordError {
                                    Text(pwErr)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.red)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 4)
                        }
                    }
                }
            }
        }
    }

    private func handleNetworkTap(_ network: StatusTrioWiFiNetwork) {
        guard !network.isCurrent else { return }
        if network.requiresPassword {
            if model.passwordTargetID == network.id {
                model.cancelPasswordPrompt()
            } else {
                model.beginPasswordPrompt(for: network.id)
            }
            return
        }
        connectNetwork(id: network.id, password: nil)
    }

    private func submitPasswordConnect(for network: StatusTrioWiFiNetwork) {
        guard !model.passwordInput.isEmpty else { return }
        connectNetwork(id: network.id, password: model.passwordInput)
    }

    private func connectNetwork(id: String, password: String?) {
        service.networkController.connect(to: id, password: password) { result in
            switch result {
            case .connected:
                model.cancelPasswordPrompt()
                model.showNotice(L("已连接至 %@", id))
            case .needsPassword:
                model.beginPasswordPrompt(for: id)
            case .failed(let msg):
                if model.passwordTargetID == id {
                    model.passwordError = msg
                } else {
                    model.showNotice(msg)
                }
            }
        }
    }

    private func wifiCardSymbol(for kind: StatusTrioConnectionKind) -> String {
        switch kind {
        case .wifi: "wifi"
        case .ethernet: "cable.connector"
        case .wifiOff: "wifi.slash"
        case .disconnected: "wifi.exclamationmark"
        }
    }

    private func wifiCardColor(for kind: StatusTrioConnectionKind) -> Color {
        switch kind {
        case .wifi: .blue
        case .ethernet: .green
        case .wifiOff, .disconnected: .secondary
        }
    }

    private func networkHeadline(for net: StatusTrioNetworkState) -> String {
        switch net.connectionKind {
        case .wifi:
            net.ssid ?? L("已连接 Wi-Fi")
        case .ethernet:
            L("已连接以太网")
        case .wifiOff:
            L("Wi-Fi 已关闭")
        case .disconnected:
            L("未连接网络")
        }
    }

    private func networkSubline(for net: StatusTrioNetworkState) -> String? {
        switch net.connectionKind {
        case .wifi:
            var parts: [String] = []
            if net.rssi < 0 {
                parts.append("\(net.rssi) dBm")
            }
            if let iface = net.interfaceName {
                parts.append(iface)
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case .ethernet:
            return net.interfaceName
        case .wifiOff:
            return L("点击右上角开关可重新开启 Wi-Fi")
        case .disconnected:
            return net.wifiPowerOn ? L("展开下方附近网络可快速连接") : nil
        }
    }

    // MARK: - Bluetooth Card

    private var bluetoothCard: some View {
        let bt = service.bluetooth
        let visibleDevices = model.bluetoothShowAll ? bt.devices : Array(bt.devices.prefix(4))

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(bt.isPoweredOn ? Color.blue : Color.secondary)
                    .frame(width: 16)
                Text(L("蓝牙"))
                    .font(.system(size: 12.5, weight: .semibold))
                Text(bt.isPoweredOn ? L("已开启") : L("已关闭"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.subTileFill, in: Capsule())
                Spacer()
                Button(L("蓝牙设置…")) {
                    onDismiss()
                    StatusTrioBluetoothController.openBluetoothSystemSettings()
                }
                .buttonStyle(.link)
                .font(.system(size: 10.5))
            }

            if !bt.isPoweredOn {
                Text(L("蓝牙已关闭，可在系统设置中开启"))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText)
            } else if bt.devices.isEmpty {
                Text(L("未发现已配对蓝牙设备，或需在系统设置中授予蓝牙权限"))
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 3) {
                    ForEach(visibleDevices) { device in
                        bluetoothDeviceRow(device, busy: bt.busyDeviceIDs.contains(device.id))
                    }
                }

                if bt.devices.count > 4 {
                    Button {
                        model.bluetoothShowAll.toggle()
                    } label: {
                        Text(model.bluetoothShowAll
                             ? L("收起部分设备")
                             : L("显示全部 %ld 台设备", bt.devices.count))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(palette.subTileFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            if let err = bt.lastError, !err.isEmpty {
                Text(err)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.red)
            }
        }
        .padding(11)
        .modifier(TrioCardModifier())
    }

    private func bluetoothDeviceRow(_ device: StatusTrioBluetoothDevice, busy: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: device.kind.symbol)
                .font(.system(size: 11.5))
                .foregroundStyle(device.isConnected ? Color.blue : palette.secondaryText)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(device.name)
                    .font(.system(size: 11.5, weight: device.isConnected ? .medium : .regular))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                if let batteryText = bluetoothBatteryLabel(device.battery) {
                    let low = (device.battery?.primaryPercent ?? 100) <= 20
                    Text(batteryText)
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(low ? Color.red : palette.secondaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            Button {
                service.bluetoothController.toggleConnection(deviceID: device.id)
            } label: {
                Group {
                    if busy {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Text(device.isConnected ? L("断开") : L("连接"))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                }
                .foregroundStyle(device.isConnected ? palette.primaryText : Color.accentColor)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(
                    Capsule().fill(device.isConnected ? palette.subTileFill : Color.accentColor.opacity(0.14))
                )
            }
            .buttonStyle(.plain)
            .disabled(busy)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    private func bluetoothBatteryLabel(_ reading: BluetoothBatteryReading?) -> String? {
        guard let reading else { return nil }
        var parts: [String] = []
        if let left = reading.leftPercent {
            parts.append("L \(left)%")
        }
        if let right = reading.rightPercent {
            parts.append("R \(right)%")
        }
        if let casePct = reading.casePercent {
            parts.append(L("盒 %ld%%", casePct))
        }
        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }
        if let single = reading.percent {
            return "\(single)%"
        }
        return nil
    }

    // MARK: - Battery Card

    private func batteryCard(_ battery: BatteryDetails) -> some View {
        let (tint, symbol) = batteryCardVisual(for: battery, chargingState: service.chargingState)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 16)
                Text(L("电池"))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text("\(battery.percent)%")
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(palette.primaryText)
            }

            GeometryReader { geo in
                let fraction = CGFloat(min(100, max(0, battery.percent))) / 100.0
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(palette.trackFill)
                    if fraction > 0 {
                        Capsule()
                            .fill(tint)
                            .frame(width: max(6, geo.size.width * fraction))
                    }
                }
            }
            .frame(height: 6)

            Text(StatusTrioBatteryController.statusSummary(for: battery))
                .font(.system(size: 11))
                .foregroundStyle(palette.secondaryText)

            HStack(spacing: 6) {
                if let watts = battery.powerWatts, abs(watts) >= 0.2 {
                    metaChip(String(format: "%+.1f W", watts))
                }
                if let health = battery.healthPercent {
                    metaChip(L("健康度 %ld%%", Int(health.rounded())))
                }
                if let cycles = battery.cycleCount {
                    metaChip(L("%ld 次循环", cycles))
                }
                if battery.isLowPowerMode {
                    metaChip(L("低电量模式"), tint: .yellow)
                }
                Spacer(minLength: 0)
                Button(L("电池设置…")) {
                    onDismiss()
                    StatusTrioBatteryController.openBatterySystemSettings()
                }
                .buttonStyle(.link)
                .font(.system(size: 10.5))
            }

            Rectangle()
                .fill(palette.dividerColor)
                .frame(height: 0.75)

            ChargingQuickControlStrip(
                configStore: configStore,
                manager: chargingManager,
                isDark: palette.isDark,
                compactSpacing: false,
                onNotice: { model.showNotice($0) },
                onOpenChargingSettings: {
                    onDismiss()
                    onOpenSettings(.battery)
                }
            )
        }
        .padding(11)
        .modifier(TrioCardModifier())
    }

    private func batteryCardVisual(
        for battery: BatteryDetails,
        chargingState: StatusTrioChargingVisualState
    ) -> (tint: Color, symbol: String) {
        let ecoOr: (Color) -> Color = { battery.isLowPowerMode ? .yellow : $0 }
        switch chargingState {
        case .heatPaused, .heatWarning:
            return (.red, "thermometer.sun.fill")
        case .dischargingToLimit:
            return (.orange, "arrow.down.circle.fill")
        case .toppingUp:
            return (ecoOr(.green), "battery.100percent.bolt")
        case .holdingAtLimit:
            return (ecoOr(.teal), "powerplug.fill")
        case .sailingHolding:
            return (ecoOr(.cyan), "powerplug.fill")
        case .chargingToLimit, .sailingCharging:
            return (ecoOr(.green), "battery.100percent.bolt")
        case .system:
            if battery.isCharging {
                return (ecoOr(.green), "battery.100percent.bolt")
            }
            if battery.externalConnected {
                return (ecoOr(.mint), "powerplug.fill")
            }
            if battery.isLowPowerMode {
                return (battery.percent <= 10 ? .red : .yellow, battery.percent <= 10 ? "battery.0" : "leaf.fill")
            }
            if battery.percent <= 20 {
                return (.red, "battery.25")
            }
            return (.accentColor, "battery.100percent")
        }
    }

    private func metaChip(_ text: String, tint: Color? = nil) -> some View {
        Text(text)
            .font(.system(size: 10))
            .monospacedDigit()
            .foregroundStyle(tint ?? palette.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background((tint?.opacity(0.14) ?? palette.subTileFill), in: Capsule())
    }
}

private struct SignalBarsBadge: View {
    let bars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(1...3, id: \.self) { level in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(level <= bars ? Color.primary.opacity(0.85) : Color.primary.opacity(0.22))
                    .frame(width: 2.5, height: CGFloat(level) * 3.0 + 2.0)
            }
        }
        .frame(height: 11, alignment: .bottom)
    }
}
