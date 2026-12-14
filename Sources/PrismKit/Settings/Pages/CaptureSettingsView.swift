// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct CaptureSettingsView: View {
    @Binding var keyboard: KeyboardConfig
    @Binding var capture: CaptureConfig
    let translationEnabled: Bool
    @Binding var translationCaptureShortcut: WinShortcut?
    let otherShortcuts: (GlobalShortcutSlot) -> [WinShortcut]
    @EnvironmentObject private var selection: SettingsSelection

    var body: some View {
        SettingsScrollPage(
            tab: .capture,
            subtitle: L("区域截图、屏幕取字、桌面贴图与保存美化设置"),
            heroAnchor: .captureEnabled
        ) {
            Toggle("", isOn: $capture.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("启用截图与贴图"))
        } content: {
            SettingsCard(title: L("快捷入口与快捷键")) {
                SettingsRow(
                    symbol: "camera.viewfinder",
                    title: L("立即开始"),
                    subtitle: L("快速触发区域截图、屏幕取字或 3 秒延时截图")
                ) {
                    HStack(spacing: 6) {
                        Button(L("开始截图")) {
                            NotificationCenter.default.post(
                                name: .startCapture,
                                object: nil,
                                userInfo: ["mode": CaptureMode.image]
                            )
                        }
                        .controlSize(.small)
                        .nativeButtonHover()

                        Button(L("屏幕取字")) {
                            NotificationCenter.default.post(
                                name: .startCapture,
                                object: nil,
                                userInfo: ["mode": CaptureMode.text]
                            )
                        }
                        .controlSize(.small)
                        .nativeButtonHover()

                        Button(L("3 秒延时")) {
                            NotificationCenter.default.post(
                                name: .startCapture,
                                object: nil,
                                userInfo: ["mode": CaptureMode.image, "delay": 3]
                            )
                        }
                        .controlSize(.small)
                        .nativeButtonHover()
                    }
                }
                SettingsCardDivider()
                captureRow(.image, $keyboard.captureShortcut, other: keyboard.captureTextShortcut, slot: .captureImage)
                    .settingsAnchor(.captureShortcuts)
                SettingsCardDivider()
                captureRow(.text, $keyboard.captureTextShortcut, other: keyboard.captureShortcut, slot: .captureText)
                SettingsCardDivider()
                if translationEnabled {
                    SettingsShortcutRow(
                        symbol: "character.book.closed",
                        title: L("截图翻译"),
                        subtitle: L("可选。框选屏幕区域后自动识别文字并贴出译文对照"),
                        shortcut: $translationCaptureShortcut
                    ) { value in
                        if otherShortcuts(.translationCapture).contains(value) {
                            return L("该快捷键已被其他功能占用，请换一组快捷键。")
                        }
                        if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
                            return L("请使用带修饰键的组合或功能键。")
                        }
                        return nil
                    }
                } else {
                    SettingsRow(
                        symbol: "character.book.closed",
                        title: L("截图翻译"),
                        subtitle: L("需先在“翻译”页开启翻译功能")
                    ) {
                        Button(L("前往开启")) {
                            selection.reveal(.translationEnabled, in: .translation)
                        }
                        .controlSize(.small)
                        .nativeButtonHover()
                    }
                }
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
                .disabled(!capture.enableScreenPins)
                .settingsAnchor(.captureTogglePins)
            }
            .disabled(!capture.enabled)

            SettingsCard(title: L("选区与取色")) {
                SettingsToggleRow(
                    symbol: "macwindow.on.rectangle",
                    title: L("智能识别界面元素"),
                    subtitle: L("自动识别按钮、列表与内容分区；关闭后默认仅框选窗口（截图中按 Tab 亦可切换）"),
                    isOn: $capture.detectUIElements
                )
                .settingsAnchor(.captureDetectElements)
                SettingsCardDivider()
                SettingsToggleRow(
                    symbol: "questionmark.circle",
                    title: L("显示快捷键提示浮卡"),
                    subtitle: L("在选区角落显示常用快捷键速查；截图中按 ? 或 F1 可临时切换"),
                    isOn: $capture.showKeyHints
                )
                .settingsAnchor(.captureKeyHints)
                SettingsCardDivider()
                SettingsToggleRow(
                    symbol: "clock.arrow.circlepath",
                    title: L("保留最近截图历史"),
                    subtitle: L("暂存最近截图画面以便在后续截图时按 , 或 . 翻看回溯"),
                    isOn: $capture.keepCaptureHistory
                )
                .settingsAnchor(.captureHistory)
                SettingsCardDivider()
                SettingsRow(
                    symbol: "eyedropper",
                    title: L("取色默认格式"),
                    subtitle: L("截图放大镜下按 C 复制的颜色格式，选区时轻点 Shift 可快速切换")
                ) {
                    SettingsSegmentedControl(
                        items: CaptureColorFormat.allCases,
                        selection: $capture.defaultColorFormat,
                        title: \.title,
                        equalWidth: true
                    )
                    .frame(width: 168)
                }
                .settingsAnchor(.captureColorFormat)
            }
            .disabled(!capture.enabled)

            SettingsCard(
                title: L("扩展功能"),
                footer: L("关闭某项功能后，将同步从截图工具栏、贴图及剪贴板右键菜单隐藏并禁用对应快捷键。")
            ) {
                SettingsToggleRow(
                    symbol: "pin.fill",
                    title: L("桌面贴图（F3）"),
                    subtitle: L("将截图选区或剪贴板图文悬浮置顶在桌面，支持缩放、透明与二次标注"),
                    isOn: $capture.enableScreenPins
                )
                .settingsAnchor(.captureScreenPins)
                SettingsCardDivider()
                SettingsToggleRow(
                    symbol: "arrow.up.and.down.text.horizontal",
                    title: L("长截图（滚动拼接）"),
                    subtitle: L("框选区域后按 ⌘L 向下滚动自动拼接长图，并支持拼接后二次标注"),
                    isOn: $capture.enableScrollingCapture
                )
                .settingsAnchor(.captureScrolling)
                SettingsCardDivider()
                SettingsToggleRow(
                    symbol: "record.circle",
                    title: L("选区录屏 / GIF"),
                    subtitle: L("在截图工具栏录制选定屏幕区域的 MP4 视频或 GIF 动图"),
                    isOn: $capture.enableAreaRecording
                )
                .settingsAnchor(.captureRecording)
                SettingsCardDivider()
                SettingsToggleRow(
                    symbol: "checkmark.shield",
                    title: L("辅助打码（敏感信息识别）"),
                    subtitle: L("本机快速识别手机号、邮箱、身份证、银行卡、密钥令牌与 IPv4 并一键遮挡"),
                    isOn: $capture.enableSmartRedaction
                )
                .settingsAnchor(.captureRedaction)
                SettingsCardDivider()
                SettingsToggleRow(
                    symbol: "scissors",
                    title: L("一键抠图（去背景）"),
                    subtitle: L("使用本机 Vision 能力分离前景主体并复制为透明背景 PNG"),
                    isOn: $capture.enableCutout
                )
                .settingsAnchor(.captureCutout)
                SettingsCardDivider()
                SettingsToggleRow(
                    symbol: "qrcode.viewfinder",
                    title: L("二维码 / 条码识别"),
                    subtitle: L("识别截图选区或剪贴板图片中的二维码和条形码并复制内容"),
                    isOn: $capture.enableBarcodeScan
                )
                .settingsAnchor(.captureBarcode)
                SettingsCardDivider()
                SettingsToggleRow(
                    symbol: "sparkles",
                    title: L("渐变背景美化"),
                    subtitle: L("为截图或桌面贴图添加圆角、阴影和渐变背景边框"),
                    isOn: $capture.enableBeautifier
                )
                .settingsAnchor(.captureBeautifier)
            }
            .disabled(!capture.enabled)

            SettingsCard(
                title: L("保存与输出"),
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
                    symbol: "paintpalette",
                    title: L("美化背景预设"),
                    subtitle: L("点击工具栏或贴图右键“美化并复制”时使用的渐变背景样式"),
                    selection: $capture.beautifierPreset
                ) {
                    ForEach(CaptureBeautifierPreset.allCases) { preset in
                        Text(preset.title).tag(preset.rawValue)
                    }
                }
                .disabled(!capture.enableBeautifier)
            }
            .disabled(!capture.enabled)

            SettingsDisclosureCard(
                symbol: "keyboard",
                title: L("常用操作速查"),
                subtitle: L("保存、取字、测量、历史选区与贴图快捷键")
            ) {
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
                    symbol: "character.book.closed",
                    title: L("选区内截图翻译"),
                    subtitle: L("选好区域后按段翻译并直接贴出译文覆盖图")
                ) {
                    SettingsKeyCombo(keys: ["⇧", "T"])
                }
                SettingsCardDivider()
                SettingsRow(
                    symbol: "pin",
                    title: L("贴到屏幕"),
                    subtitle: L("将当前选区或剪贴板条目悬浮置顶在桌面")
                ) {
                    SettingsKeyCombo(keys: ["F3"])
                }
                SettingsCardDivider()
                SettingsRow(
                    symbol: "arrow.up.and.down.text.horizontal",
                    title: L("开始长截图"),
                    subtitle: L("框选可滚动区域后向下滚动自动拼接")
                ) {
                    SettingsKeyCombo(keys: ["⌘", "L"])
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
                    symbol: "arrow.counterclockwise",
                    title: L("恢复最近选区"),
                    subtitle: L("在未落选区前循环恢复最近 10 个截图选区")
                ) {
                    SettingsKeyCombo([.key("R"), .joiner("/"), .key("⇧R")])
                }
                SettingsCardDivider()
                SettingsRow(
                    symbol: "ruler",
                    title: L("像素测量"),
                    subtitle: L("截图选区后按 M 开启十字像素标尺，点击可固定测量")
                ) {
                    SettingsKeyCombo(keys: ["M"])
                }
                SettingsCardDivider()
                SettingsRow(
                    symbol: "point.3.connected.trianglepath.dotted",
                    title: L("锚点选区与尺寸预设"),
                    subtitle: L("P 切换多边形锚点选区；F 弹出像素尺寸与比例预设气泡")
                ) {
                    SettingsKeyCombo([.key("P"), .joiner("/"), .key("F")])
                }
            }
            .disabled(!capture.enabled)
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
