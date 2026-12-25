// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// 设置页「测试连接」独立状态模型（避免在 SwiftUI 视图内使用 @State）。
@MainActor
final class TranslationEngineTestModel: ObservableObject {
    enum Status: Equatable {
        case idle
        case testing
        case success(String)
        case failure(String)
    }

    @Published var status: Status = .idle
    private var task: Task<Void, Never>?

    func reset() {
        task?.cancel()
        task = nil
        status = .idle
    }

    func runTest(config: TranslationConfig) {
        task?.cancel()
        status = .testing
        let started = Date()
        task = Task { @MainActor [weak self] in
            do {
                let result = try await TranslationService.shared.translate(
                    text: "Hello world",
                    source: .en,
                    target: .zhCN,
                    config: config,
                    bypassCache: true
                )
                guard !Task.isCancelled, let self else { return }
                let elapsedMs = max(1, Int(Date().timeIntervalSince(started) * 1000))
                self.status = .success(L("%@（%@ · %ld ms）", result.translatedText, result.providerName, elapsedMs))
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.status = .failure(error.localizedDescription)
            }
        }
    }
}

struct TranslationSettingsView: View {
    @Binding var config: TranslationConfig
    let otherShortcuts: (GlobalShortcutSlot) -> [WinShortcut]

    @StateObject private var testModel = TranslationEngineTestModel()

    private struct OpenAIPreset: Identifiable {
        let name: String
        let baseURL: String
        let model: String
        var id: String { name }
    }

    private static let openAIPresets: [OpenAIPreset] = [
        OpenAIPreset(name: "OpenAI", baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini"),
        OpenAIPreset(name: "DeepSeek", baseURL: "https://api.deepseek.com/v1", model: "deepseek-chat"),
        OpenAIPreset(name: L("硅基流动"), baseURL: "https://api.siliconflow.cn/v1", model: "Qwen/Qwen2.5-7B-Instruct"),
        OpenAIPreset(name: "Ollama", baseURL: "http://127.0.0.1:11434/v1", model: "qwen2.5:7b"),
        OpenAIPreset(name: "Strata", baseURL: "http://127.0.0.1:8080/v1", model: "strata"),
    ]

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
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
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
                    subtitle: config.provider.setupHint,
                    selection: $config.provider
                ) {
                    ForEach(TranslationProviderKind.freeProviders) { provider in
                        Text(provider.title).tag(provider)
                    }
                    Divider()
                    ForEach(TranslationProviderKind.apiProviders) { provider in
                        Text(provider.title).tag(provider)
                    }
                }
                .settingsAnchor(.translationProvider)

                providerConfigurationRows

                if let consoleURL = config.provider.consoleURL {
                    SettingsCardDivider()
                    consoleLinkRow(url: consoleURL)
                }

                SettingsCardDivider()
                testConnectionRow
            }
            .disabled(!config.enabled)
            .onChange(of: config.provider) {
                testModel.reset()
            }
        }
    }

    @ViewBuilder
    private var providerConfigurationRows: some View {
        switch config.provider {
        case .builtIn, .bing, .google:
            EmptyView()

        case .baidu:
            SettingsCardDivider()
            textFieldRow(symbol: "person.text.rectangle", title: "APP ID", placeholder: "2024...", text: $config.baiduAppID)
            SettingsCardDivider()
            secureFieldRow(symbol: "key", title: L("密钥"), placeholder: "...", text: $config.baiduSecretKey)

        case .tencent:
            SettingsCardDivider()
            textFieldRow(symbol: "person.text.rectangle", title: "SecretId", placeholder: "AKID...", text: $config.tencentSecretId)
            SettingsCardDivider()
            secureFieldRow(symbol: "key", title: "SecretKey", placeholder: "...", text: $config.tencentSecretKey)
            SettingsCardDivider()
            SettingsPickerRow(
                symbol: "mappin.and.ellipse",
                title: L("服务地域"),
                subtitle: L("就近选择腾讯云 TMT 接入地域，默认北京"),
                selection: $config.tencentRegion
            ) {
                ForEach(TencentTranslationRegion.allCases) { region in
                    Text(region.title).tag(region.rawValue)
                }
            }

        case .youdao:
            SettingsCardDivider()
            textFieldRow(symbol: "person.text.rectangle", title: L("应用 ID"), placeholder: "appKey...", text: $config.youdaoAppKey)
            SettingsCardDivider()
            secureFieldRow(symbol: "key", title: L("应用密钥"), placeholder: "...", text: $config.youdaoAppSecret)

        case .aliyun:
            SettingsCardDivider()
            textFieldRow(symbol: "person.text.rectangle", title: "AccessKey ID", placeholder: "LTAI...", text: $config.aliyunAccessKeyId)
            SettingsCardDivider()
            secureFieldRow(symbol: "key", title: "AccessKey Secret", placeholder: "...", text: $config.aliyunAccessKeySecret)

        case .caiyun:
            SettingsCardDivider()
            secureFieldRow(symbol: "key", title: "API Token", placeholder: "...", text: $config.caiyunToken)

        case .deepL:
            SettingsCardDivider()
            secureFieldRow(symbol: "key", title: "DeepL API Key", placeholder: "...", text: $config.deepLAPIKey)
            SettingsCardDivider()
            SettingsToggleRow(
                title: L("使用 DeepL 免费版接口"),
                subtitle: L("开启时访问 api-free.deepl.com，关闭时访问 Pro 端点 api.deepl.com"),
                isOn: $config.deepLUseFreeAPI
            )
            SettingsCardDivider()
            textFieldRow(
                symbol: "link",
                title: L("自定义接口地址"),
                subtitle: L("可选。支持 DeepLX（/translate）或兼容代理地址，留空则使用官方接口"),
                placeholder: "https://...",
                text: $config.deepLCustomURL
            )

        case .openAI:
            SettingsCardDivider()
            openAIPresetsRow
            SettingsCardDivider()
            textFieldRow(symbol: "link", title: L("接口地址"), placeholder: "https://api.openai.com/v1", text: $config.openAIBaseURL)
            SettingsCardDivider()
            textFieldRow(symbol: "cpu", title: L("模型名称"), placeholder: "gpt-4o-mini", text: $config.openAIModel)
            SettingsCardDivider()
            secureFieldRow(symbol: "key", title: "API Key", placeholder: "sk-...", text: $config.openAIAPIKey)
        }
    }

    private func textFieldRow(
        symbol: String,
        title: String,
        subtitle: String? = nil,
        placeholder: String,
        text: Binding<String>
    ) -> some View {
        SettingsRow(symbol: symbol, title: title, subtitle: subtitle) {
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
        }
    }

    private func secureFieldRow(
        symbol: String,
        title: String,
        placeholder: String,
        text: Binding<String>
    ) -> some View {
        SettingsRow(symbol: symbol, title: title) {
            SecureField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
        }
    }

    private var openAIPresetsRow: some View {
        SettingsRow(symbol: "sparkles", title: L("常用接口预设"), subtitle: L("一键填入接口地址与推荐模型（保留已有密钥）")) {
            HStack(spacing: 6) {
                ForEach(Self.openAIPresets) { preset in
                    Button(preset.name) {
                        config.openAIBaseURL = preset.baseURL
                        config.openAIModel = preset.model
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
        }
    }

    private func consoleLinkRow(url: URL) -> some View {
        SettingsRow(
            symbol: "arrow.up.forward.app",
            title: L("开放平台控制台"),
            subtitle: L("前往服务商控制台创建应用并获取密钥")
        ) {
            Button(L("申请")) {
                NSWorkspace.shared.open(url)
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
        }
    }

    private var testConnectionRow: some View {
        let isTesting: Bool = {
            if case .testing = testModel.status { return true }
            return false
        }()
        return HStack(alignment: .center, spacing: 12) {
            testStatusIcon
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("测试连接"))
                    .font(.system(size: 13))
                testStatusDetail
                    .font(.system(size: 11.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button {
                testModel.runTest(config: config)
            } label: {
                if isTesting {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(L("测试中…"))
                    }
                } else {
                    Text(L("立即测试"))
                }
            }
            .nativeButtonHover()
            .controlSize(.regular)
            .frame(minHeight: 28)
            .disabled(isTesting)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 42)
    }

    @ViewBuilder
    private var testStatusIcon: some View {
        switch testModel.status {
        case .idle, .testing:
            Image(systemName: "bolt.horizontal.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
        case .success:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.green)
        case .failure:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private var testStatusDetail: some View {
        switch testModel.status {
        case .idle:
            Text(L("发送测试词组“Hello world”验证当前翻译引擎是否可用"))
                .foregroundStyle(.secondary)
        case .testing:
            Text(L("正在请求翻译服务…"))
                .foregroundStyle(.secondary)
        case .success(let summary):
            Text(summary)
                .foregroundStyle(.green)
                .textSelection(.enabled)
        case .failure(let message):
            Text(message)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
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
