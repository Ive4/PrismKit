// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

private struct RecordingIntChoice: Hashable, Identifiable {
    let value: Int
    let title: String
    var id: Int { value }
}

struct RecordingSettingsView: View {
    @Binding var recording: RecordingConfig
    let otherShortcuts: (GlobalShortcutSlot) -> [WinShortcut]

    private var mp4FPSChoices: [RecordingIntChoice] {
        [30, 60].map { RecordingIntChoice(value: $0, title: "\($0) FPS") }
    }

    private var gifFPSChoices: [RecordingIntChoice] {
        [10, 12, 15].map { RecordingIntChoice(value: $0, title: "\($0) FPS") }
    }

    private var gifMaxDurationChoices: [RecordingIntChoice] {
        [30, 60, 120].map { RecordingIntChoice(value: $0, title: L("%ld 秒", $0)) }
    }

    var body: some View {
        SettingsScrollPage(
            tab: .recording,
            subtitle: L("独立区域录屏、全屏录制与 GIF 动图参数设置"),
            heroAnchor: .recordingEnabled
        ) {
            Toggle("", isOn: $recording.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("启用录屏与 GIF"))
        } content: {
            SettingsCard(title: L("快捷入口与快捷键")) {
                SettingsRow(
                    symbol: "record.circle",
                    symbolColor: .red,
                    title: L("立即开始"),
                    subtitle: L("快速选择屏幕区域或直接录制当前屏幕")
                ) {
                    HStack(spacing: 6) {
                        Button(L("选择区域录制")) {
                            NotificationCenter.default.post(
                                name: .startRecording,
                                object: nil,
                                userInfo: ["fullscreen": false]
                            )
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)

                        Button(L("录制全屏")) {
                            NotificationCenter.default.post(
                                name: .startRecording,
                                object: nil,
                                userInfo: ["fullscreen": true]
                            )
                        }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    }
                }

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "keyboard",
                    title: L("录屏快捷键"),
                    subtitle: L("可选。快速选择区域开始录屏；录制中再按一次即停止并保存"),
                    shortcut: $recording.shortcut
                ) { value in
                    if otherShortcuts(.startRecording).contains(value) {
                        return L("该快捷键已被其他功能占用，请换一组快捷键。")
                    }
                    if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                        return L("请使用带修饰键的组合或功能键。")
                    }
                    return nil
                }
                .settingsAnchor(.recordingShortcut)
            }
            .disabled(!recording.enabled)

            SettingsCard(title: L("录制参数")) {
                SettingsRow(
                    symbol: "film",
                    title: L("默认格式"),
                    subtitle: L("每次进入录屏浮窗时的默认输出格式，仍可在浮窗内临时切换")
                ) {
                    SettingsSegmentedControl(
                        items: RecordingFormatOption.allCases,
                        selection: $recording.defaultFormat,
                        title: \.title,
                        equalWidth: true
                    )
                    .frame(width: 152)
                }
                .settingsAnchor(.recordingFormat)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "cursorarrow.motionlines",
                    title: L("录制鼠标指针"),
                    subtitle: L("在录制的视频或 GIF 中显示鼠标光标轨迹，也可在浮窗内临时切换"),
                    isOn: $recording.showsCursor
                )
                .settingsAnchor(.recordingCursor)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "speedometer",
                    title: L("MP4 帧率"),
                    subtitle: L("选择 H.264 视频录制的目标帧率")
                ) {
                    SettingsSegmentedControl(
                        items: mp4FPSChoices,
                        selection: choiceBinding(\.mp4FPS, items: mp4FPSChoices),
                        title: \.title,
                        equalWidth: true
                    )
                    .frame(width: 152)
                }
                .settingsAnchor(.recordingFPS)

                SettingsCardDivider()

                SettingsRow(
                    symbol: "sparkles.tv",
                    title: L("GIF 帧率"),
                    subtitle: L("帧率越高动图越流畅，但文件体积也会相应增大")
                ) {
                    SettingsSegmentedControl(
                        items: gifFPSChoices,
                        selection: choiceBinding(\.gifFPS, items: gifFPSChoices),
                        title: \.title,
                        equalWidth: true
                    )
                    .frame(width: 210)
                }

                SettingsCardDivider()

                SettingsRow(
                    symbol: "timer",
                    title: L("GIF 最长时长"),
                    subtitle: L("达到上限时自动停止并保存，避免动图体积过大")
                ) {
                    SettingsSegmentedControl(
                        items: gifMaxDurationChoices,
                        selection: choiceBinding(\.gifMaxDuration, items: gifMaxDurationChoices),
                        title: \.title,
                        equalWidth: true
                    )
                    .frame(width: 210)
                }
            }
            .disabled(!recording.enabled)

            SettingsCard(
                title: L("保存位置"),
                footer: L("设置默认保存目录后，停止录制将直接保存；未设置时每次弹出保存面板。保存完成后会自动将文件复制到剪贴板。")
            ) {
                saveDirectoryRow
                    .settingsAnchor(.recordingSaveDirectory)
            }
            .disabled(!recording.enabled)
        }
    }

    private var saveDirectoryRow: some View {
        let path = recording.saveDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        return SettingsRow(
            symbol: "folder.fill",
            title: L("默认保存目录"),
            subtitle: path.isEmpty ? L("未设置默认目录，停止录制时弹出保存对话框") : (path as NSString).abbreviatingWithTildeInPath
        ) {
            HStack(spacing: 8) {
                Text(path.isEmpty ? L("每次询问") : URL(fileURLWithPath: path).lastPathComponent)
                    .font(.callout)
                    .foregroundStyle(path.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path.isEmpty ? L("未设置默认目录，停止录制时弹出保存对话框") : path)
                Button(L("选择…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.canCreateDirectories = true
                    if !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true) }
                    if panel.runModal() == .OK, let url = panel.url {
                        recording.saveDirectory = url.path
                    }
                }
                .buttonStyle(.chip())
                if !path.isEmpty {
                    Button { recording.saveDirectory = "" } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.medium))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.chip())
                    .help(L("恢复每次询问"))
                    .accessibilityLabel(L("恢复每次询问"))
                }
            }
        }
    }

    private func choiceBinding(
        _ keyPath: WritableKeyPath<RecordingConfig, Int>,
        items: [RecordingIntChoice]
    ) -> Binding<RecordingIntChoice> {
        let values = items.map(\.value)
        return Binding(
            get: {
                let raw = recording[keyPath: keyPath]
                let matched = values.contains(raw)
                    ? raw
                    : (values.min { abs($0 - raw) < abs($1 - raw) } ?? values[0])
                return items.first { $0.value == matched } ?? items[0]
            },
            set: { recording[keyPath: keyPath] = $0.value }
        )
    }
}
