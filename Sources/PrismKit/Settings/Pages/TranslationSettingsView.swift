// SPDX-License-Identifier: MIT

import SwiftUI

struct TranslationSettingsView: View {
    @Binding var config: TranslationConfig
    let otherShortcuts: (GlobalShortcutSlot) -> [WinShortcut]

    var body: some View {
        SettingsScrollPage(
            tab: .translation,
            subtitle: L("独立翻译窗口、搜索框输入 fy 即时翻译，以及选中文字右键翻译。"),
            heroAnchor: .translationEnabled
        ) {
            Toggle("", isOn: $config.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("翻译"))
        } content: {
            SettingsCard(title: L("快捷入口")) {
                SettingsRow(symbol: "character.book.closed.fill", title: L("翻译窗口")) {
                    Button(L("现在试试")) {
                        NotificationCenter.default.post(name: .openTranslation, object: nil)
                    }
                    .controlSize(.small)
                    .nativeButtonHover()
                }

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "magnifyingglass",
                    title: L("搜索框 fy 快捷翻译"),
                    subtitle: L("在文件搜索框输入“fy hello”、“fy->ja 你好”或“翻译 你好”即时翻译，按 Enter 直接复制译文"),
                    isOn: $config.searchPrefixEnabled
                )
                .settingsAnchor(.translationSearchPrefix)

                SettingsCardDivider()

                SettingsToggleRow(
                    symbol: "cursorarrow.click.2",
                    title: L("选中文字右键翻译"),
                    subtitle: L("在任意应用选中文字后点击鼠标右键，在菜单旁显示轻量“翻译”按钮，并启用系统右键“使用 PrismKit 翻译”服务"),
                    isOn: $config.contextMenuEnabled
                )
                .settingsAnchor(.translationContextMenu)

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "keyboard",
                    title: L("打开翻译窗口"),
                    subtitle: L("可选。在任意应用呼出或收起悬浮翻译窗口"),
                    shortcut: $config.openShortcut
                ) { value in
                    validateShortcut(value, others: [config.selectionShortcut, config.captureShortcut], slot: .translationOpen)
                }
                .settingsAnchor(.translationShortcuts)

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "text.cursor",
                    title: L("划词翻译"),
                    subtitle: L("可选。一键翻译当前选中的文字"),
                    shortcut: $config.selectionShortcut
                ) { value in
                    validateShortcut(value, others: [config.openShortcut, config.captureShortcut], slot: .translationSelection)
                }

                SettingsCardDivider()

                SettingsShortcutRow(
                    symbol: "text.viewfinder",
                    title: L("截图翻译"),
                    subtitle: L("可选。框选屏幕区域后自动识别文字并贴出译文对照"),
                    shortcut: $config.captureShortcut
                ) { value in
                    validateShortcut(value, others: [config.openShortcut, config.selectionShortcut], slot: .translationCapture)
                }
            }
            .disabled(!config.enabled)

            SettingsCard(title: L("语种与引擎")) {
                SettingsPickerRow(
                    symbol: "globe",
                    title: L("默认目标语种"),
                    subtitle: L("输入外语时默认翻译为该语种"),
                    selection: $config.defaultTargetLanguage
                ) {
                    ForEach(TranslationLanguage.targetLanguages) { lang in
                        Text(lang.title).tag(lang)
                    }
                }
                .settingsAnchor(.translationLanguages)

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "arrow.left.arrow.right",
                    title: L("反向目标语种"),
                    subtitle: L("输入已是默认目标语种的文字时，自动反向翻译为此语种"),
                    selection: $config.secondaryTargetLanguage
                ) {
                    ForEach(TranslationLanguage.targetLanguages) { lang in
                        Text(lang.title).tag(lang)
                    }
                }

                SettingsCardDivider()

                SettingsPickerRow(
                    symbol: "network",
                    title: L("翻译引擎"),
                    subtitle: L("内置引擎无需配置，支持 Google 与必应自动回退；也可接入 OpenAI 兼容模型或 DeepL"),
                    selection: $config.provider
                ) {
                    ForEach(TranslationProviderKind.allCases) { provider in
                        Text(provider.title).tag(provider)
                    }
                }
                .settingsAnchor(.translationProvider)

                if config.provider == .openAI {
                    SettingsCardDivider()
                    SettingsRow(symbol: "link", title: L("接口地址")) {
                        TextField("https://api.openai.com/v1", text: $config.openAIBaseURL)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                    }
                    SettingsCardDivider()
                    SettingsRow(symbol: "cpu", title: L("模型名称")) {
                        TextField("gpt-4o-mini", text: $config.openAIModel)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                    }
                    SettingsCardDivider()
                    SettingsRow(symbol: "key", title: "API Key") {
                        SecureField("sk-...", text: $config.openAIAPIKey)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                    }
                }

                if config.provider == .deepL {
                    SettingsCardDivider()
                    SettingsRow(symbol: "key", title: "DeepL API Key") {
                        SecureField("...", text: $config.deepLAPIKey)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                    }
                    SettingsCardDivider()
                    SettingsToggleRow(
                        title: L("使用 DeepL 免费版接口"),
                        subtitle: L("开启时访问 api-free.deepl.com，关闭时访问 Pro 端点 api.deepl.com"),
                        isOn: $config.deepLUseFreeAPI
                    )
                }
            }
            .disabled(!config.enabled)
        }
    }

    private func validateShortcut(_ value: WinShortcut, others: [WinShortcut?], slot: GlobalShortcutSlot) -> String? {
        if others.contains(value) || otherShortcuts(slot).contains(value) {
            return L("该快捷键已被其他功能占用，请换一组快捷键。")
        }
        if !value.canBeGlobalHotkey(layout: FrontAppTracker.shared.keyboardLayout.get()) {
            return L("请使用带修饰键的组合或功能键。")
        }
        return nil
    }
}
