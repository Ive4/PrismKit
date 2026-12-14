// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct CaptureSettingsView: View {
    @Binding var keyboard: KeyboardConfig
    @Binding var capture: CaptureConfig
    let otherShortcuts: (GlobalShortcutSlot) -> [WinShortcut]

    var body: some View {
        SettingsScrollPage(
            tab: .capture,
            subtitle: L("区域截图、屏幕取字、桌面贴图与保存美化设置")
        ) {
            SettingsCard(title: L("快捷键")) {
                captureRow(.image, $keyboard.captureShortcut, other: keyboard.captureTextShortcut, slot: .captureImage)
                    .settingsAnchor(.captureShortcuts)
                SettingsCardDivider()
                captureRow(.text, $keyboard.captureTextShortcut, other: keyboard.captureShortcut, slot: .captureText)
                SettingsCardDivider()
                SettingsShortcutRow(
                    symbol: "pin.slash",
                    title: L("显隐全部贴图"),
                    subtitle: L("可选。一键隐藏或恢复桌面上的所有屏幕贴图"),
                    shortcut: $capture.togglePinsShortcut
                ) { value in
                    if otherShortcuts(.togglePins).contains(value) {
                        return L("该快捷键已被其他功能占用，请换一组快捷键。")
                    }
                    if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                        return L("请使用带修饰键的组合或功能键。")
                    }
                    return nil
                }
                .settingsAnchor(.captureTogglePins)
            }

            SettingsCard(
                title: L("保存与美化"),
                footer: L("设置默认保存目录后，⌘S 将直接保存，⇧⌘S 仍可另存为。")
            ) {
                captureSaveDirectoryRow
                    .settingsAnchor(.captureSaveDirectory)
                SettingsCardDivider()
                SettingsToggleRow(
                    symbol: "arrow.down.right.and.arrow.up.left",
                    title: L("按 1x 逻辑尺寸复制"),
                    subtitle: L("高分屏下复制截图或贴图时按逻辑尺寸缩放，避免粘贴到聊天框过大"),
                    isOn: $capture.copyAtLogical1x
                )
                .settingsAnchor(.captureLogical1x)
                SettingsCardDivider()
                SettingsPickerRow(
                    symbol: "sparkles",
                    title: L("美化背景预设"),
                    subtitle: L("点击工具栏或贴图右键“美化并复制”时使用的渐变背景样式"),
                    selection: $capture.beautifierPreset
                ) {
                    ForEach(CaptureBeautifierPreset.allCases) { preset in
                        Text(preset.title).tag(preset.rawValue)
                    }
                }
                .settingsAnchor(.captureBeautifier)
            }

            SettingsCard(title: L("常用操作")) {
                SettingsRow(
                    symbol: "square.and.arrow.down",
                    title: L("保存截图"),
                    subtitle: L("已设默认目录时直接保存，未设时打开保存面板")
                ) {
                    SettingsKeyCombo(keys: ["⌘", "S"])
                }
                SettingsCardDivider()
                SettingsRow(
                    symbol: "folder",
                    title: L("另存为"),
                    subtitle: L("始终弹出保存对话框自选保存位置")
                ) {
                    SettingsKeyCombo(keys: ["⇧", "⌘", "S"])
                }
                SettingsCardDivider()
                SettingsRow(
                    symbol: "text.viewfinder",
                    title: L("选区内取字"),
                    subtitle: L("普通截图选好区域后一键识别文字并复制")
                ) {
                    SettingsKeyCombo(keys: ["⇧", "C"])
                }
                SettingsCardDivider()
                SettingsRow(
                    symbol: "clock.arrow.circlepath",
                    title: L("回看最近截图"),
                    subtitle: L("选区阶段可前后翻看最近截图记录")
                ) {
                    SettingsKeyCombo([.key(","), .joiner("/"), .key(".")])
                }
                SettingsCardDivider()
                SettingsRow(
                    symbol: "ruler",
                    title: L("像素测量"),
                    subtitle: L("截图选区后按 M 开启十字像素标尺，点击可固定测量")
                ) {
                    SettingsKeyCombo(keys: ["M"])
                }
            }
        }
    }

    private var captureSaveDirectoryRow: some View {
        let path = capture.saveDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        return SettingsRow(
            symbol: "folder.fill",
            title: L("默认保存目录"),
            subtitle: path.isEmpty ? L("未设置默认目录，按 ⌘S 时弹出保存对话框") : (path as NSString).abbreviatingWithTildeInPath
        ) {
            HStack(spacing: 8) {
                Text(path.isEmpty ? L("每次询问") : URL(fileURLWithPath: path).lastPathComponent)
                    .font(.callout)
                    .foregroundStyle(path.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path.isEmpty ? L("未设置默认目录，按 ⌘S 时弹出保存对话框") : path)
                Button(L("选择…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.canCreateDirectories = true
                    if !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true) }
                    if panel.runModal() == .OK, let url = panel.url {
                        capture.saveDirectory = url.path
                    }
                }
                .buttonStyle(.chip())
                if !path.isEmpty {
                    Button { capture.saveDirectory = "" } label: {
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

    private func captureRow(
        _ mode: CaptureMode,
        _ shortcut: Binding<WinShortcut?>,
        other: WinShortcut?,
        slot: GlobalShortcutSlot
    ) -> some View {
        SettingsShortcutRow(
            symbol: mode == .image ? "viewfinder" : "text.viewfinder",
            title: mode.title,
            subtitle: nil,
            shortcut: shortcut
        ) { value in
            if value == other { return L("两种截图操作需要不同的快捷键。") }
            if otherShortcuts(slot).contains(value) {
                return L("该快捷键已被其他功能占用，请换一组快捷键。")
            }
            if !value.canStartCapture(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                return L("请使用带修饰键的组合或功能键，并避开系统和聊天截图快捷键。")
            }
            return nil
        }
    }
}
