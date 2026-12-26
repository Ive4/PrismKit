// SPDX-License-Identifier: MIT

import SwiftUI

struct MicrophoneSettingsView: View {
    @Binding var config: SystemEnhancementsConfig
    @ObservedObject var micLocker: MicrophoneLocker
    let otherShortcuts: [WinShortcut]

    var body: some View {
        SettingsScrollPage(
            tab: .microphone,
            subtitle: L("锁定默认麦克风防蓝牙降音质，并支持全局一键闭麦")
        ) {
            if micLocker.isMuted {
                SettingsStatusPill(
                    text: L("已静音"),
                    symbol: "mic.slash.fill",
                    tint: .orange
                )
            } else if config.lockMicrophoneEnabled {
                SettingsStatusPill(
                    text: L("已锁定"),
                    symbol: "lock.fill",
                    tint: .green
                )
            }
        } content: {
            SettingsCard(
                title: L("默认麦克风锁定"),
                footer: L("开启后可阻止连接蓝牙耳机或打开会议软件时自动切换到蓝牙麦克风（HFP 模式），避免听歌和语音音质下降。")
            ) {
                SettingsToggleRow(
                    symbol: "lock.fill",
                    title: L("锁定默认麦克风"),
                    subtitle: L("自动防蓝牙耳机抢占输入导致音质变糊"),
                    isOn: $config.lockMicrophoneEnabled
                )
                .settingsAnchor(.lockMicrophone)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "mic.fill",
                    title: L("目标麦克风"),
                    subtitle: currentMicSubtitle
                ) {
                    HStack(spacing: 8) {
                        Picker("", selection: $config.lockedMicrophoneUID) {
                            Text(L("自动防蓝牙降音质（优先内置）")).tag("")
                            ForEach(micLocker.inputDevices) { device in
                                Text(deviceLabel(device)).tag(device.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220)
                        .disabled(!config.lockMicrophoneEnabled)

                        Button {
                            micLocker.refreshDevices()
                        } label: {
                            Label(L("刷新麦克风列表"), systemImage: "arrow.clockwise")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.prism(.secondary, size: .small, width: .square))
                        .help(L("刷新麦克风列表"))
                    }
                }
            }

            SettingsCard(title: L("全局静音")) {
                SettingsToggleRow(
                    symbol: micLocker.isMuted ? "mic.slash.fill" : "mic.fill",
                    symbolColor: micLocker.isMuted ? .orange : .secondary,
                    title: L("当前麦克风静音"),
                    subtitle: micLocker.isMuted
                        ? L("默认麦克风已静音，点击开关或按快捷键可恢复收音")
                        : L("直接静音或取消静音当前默认麦克风"),
                    isOn: Binding(
                        get: { micLocker.isMuted },
                        set: { _ = micLocker.setMuted($0) }
                    )
                )
                .disabled(micLocker.inputDevices.isEmpty)

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "keyboard",
                    title: L("全局静音快捷键"),
                    subtitle: micLocker.isMuted
                        ? L("当前默认麦克风已静音，按快捷键一键开关麦")
                        : L("在任意应用中一键静音或取消静音当前默认麦克风"),
                    shortcut: $config.toggleMicMuteShortcut
                ) { value in
                    if otherShortcuts.contains(value) {
                        return L("该快捷键已被其他功能占用，请换一组快捷键。")
                    }
                    if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                        return L("请使用带修饰键的组合或功能键。")
                    }
                    return nil
                }
                .settingsAnchor(.toggleMicMute)
            }
        }
        .onAppear {
            micLocker.refreshDevices()
        }
        .onDisappear {
            micLocker.clearIdleCache()
        }
    }

    private var currentMicSubtitle: String {
        if let current = micLocker.inputDevices.first(where: { $0.id == micLocker.currentInputUID }) {
            return L("当前输入：%@", current.name)
        }
        return L("未检测到可用的麦克风设备")
    }

    private func deviceLabel(_ device: AudioInputDevice) -> String {
        if device.isBuiltIn { return "\(device.name) (\(L("内置")))" }
        if device.isBluetooth { return "\(device.name) (\(L("蓝牙")))" }
        return device.name
    }
}
