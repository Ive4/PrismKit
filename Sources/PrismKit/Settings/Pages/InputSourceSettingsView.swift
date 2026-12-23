// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class InputSourceSettingsUIState: ObservableObject {
    @Published var feedback: String?
    private var clearTask: Task<Void, Never>?

    func show(_ text: String) {
        clearTask?.cancel()
        feedback = text
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled, self.feedback == text else { return }
            self.feedback = nil
        }
    }
}

struct InputSourceSettingsView: View {
    @Binding var config: SystemEnhancementsConfig
    @ObservedObject var inputSwitcher: InputSourceSwitcher
    @ObservedObject var state: AppState
    @StateObject private var ui = InputSourceSettingsUIState()

    private var anyFeatureEnabled: Bool {
        config.autoSwitchInputSourceEnabled || config.inputSourceIndicatorEnabled
    }

    var body: some View {
        SettingsScrollPage(
            tab: .inputSource,
            subtitle: L("按应用自动切换输入法，并在光标旁轻量提示当前中英状态")
        ) {
            if !anyFeatureEnabled {
                SettingsStatusPill(text: L("未开启"))
            } else if config.autoSwitchInputSourceEnabled && !config.appInputSourceRules.isEmpty {
                SettingsStatusPill(
                    text: L("已启 · %ld 条规则", config.appInputSourceRules.count),
                    dotColor: .green,
                    tint: .green
                )
            } else {
                SettingsStatusPill(
                    text: L("已开启"),
                    dotColor: .green,
                    tint: .green
                )
            }
        } content: {
            if config.inputSourceIndicatorEnabled && !state.accessibilityGranted {
                SettingsBanner(
                    tone: .info,
                    symbol: "accessibility",
                    title: L("未授予“%@”权限", PermissionKind.accessibility.paneTitle),
                    detail: L("未授予辅助功能权限时，输入法浮标将在鼠标旁而非文字光标旁显示。"),
                    primaryTitle: L("去授权"),
                    primaryAction: { PermissionGuide.shared.start([.accessibility], state: state) }
                )
            }

            SettingsCard(
                title: L("按应用自动切换"),
                footer: L("固定规则优先级高于自动记忆；仅在切换前台应用时触发，关闭后彻底停止监听。")
            ) {
                SettingsToggleRow(
                    symbol: "keyboard",
                    title: L("按应用自动切换输入法"),
                    subtitle: L("切到指定应用时自动切回习惯的输入法"),
                    isOn: $config.autoSwitchInputSourceEnabled
                )
                .settingsAnchor(.autoSwitchInputSource)

                if config.autoSwitchInputSourceEnabled {
                    SettingsCardDivider()

                    SettingsToggleRow(
                        symbol: "clock.arrow.circlepath",
                        title: L("自动记住每个应用上次的输入法"),
                        subtitle: L("未配置固定规则的应用，切回时自动恢复上次使用的输入法"),
                        isOn: $config.rememberInputSourcePerApp
                    )

                    if config.rememberInputSourcePerApp {
                        SettingsCardDivider()

                        SettingsRow(
                            title: L("已记忆的输入法状态"),
                            subtitle: ui.feedback
                        ) {
                            Button(L("清除记忆")) {
                                inputSwitcher.clearRemembered()
                                ui.show(L("已清除各应用的输入法记忆"))
                            }
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                    }
                }
            }

            SettingsCard(
                title: L("按应用固定规则"),
                headerTrailing: {
                    if !config.appInputSourceRules.isEmpty {
                        SettingsStatusPill(text: L("%ld 条规则", config.appInputSourceRules.count))
                    }
                }
            ) {
                SettingsRow(
                    symbol: "app.badge.checkmark",
                    title: L("按应用固定输入法规则"),
                    subtitle: L("例如让终端、代码编辑器始终使用英文，聊天软件始终使用中文")
                ) {
                    Button(L("添加应用…")) {
                        chooseAppForInputRule()
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                    .disabled(inputSwitcher.availableSources.isEmpty)
                }

                let sortedRules = config.appInputSourceRules.keys.sorted { lhs, rhs in
                    AppInfo.name(lhs).localizedStandardCompare(AppInfo.name(rhs)) == .orderedAscending
                }
                if sortedRules.isEmpty {
                    SettingsCardDivider()
                    SettingsRow(
                        symbol: "app.dashed",
                        title: L("暂无固定应用规则"),
                        subtitle: L("点右上角“添加应用…”为常用程序指定固定输入法")
                    ) {
                        EmptyView()
                    }
                } else {
                    ForEach(sortedRules, id: \.self) { bundleID in
                        SettingsCardDivider()
                        inputRuleRow(bundleID: bundleID)
                    }
                }
            }
            .disabled(!config.autoSwitchInputSourceEnabled)

            SettingsCard(title: L("状态指示")) {
                SettingsToggleRow(
                    symbol: "character.cursor.ibeam",
                    title: L("光标旁显示输入法浮标"),
                    subtitle: L("切换应用或输入法时，在输入光标或鼠标旁轻量提示当前中/英状态"),
                    isOn: $config.inputSourceIndicatorEnabled
                )
                .settingsAnchor(.inputSourceIndicator)
            }
        }
        .onAppear {
            inputSwitcher.refreshAvailableSources()
        }
        .onDisappear {
            inputSwitcher.clearIdleCache()
        }
    }

    private func inputRuleRow(bundleID: String) -> some View {
        HStack(spacing: 10) {
            if let icon = AppInfo.icon(bundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 22, height: 22)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(AppInfo.name(bundleID))
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text(bundleID)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Picker("", selection: Binding(
                get: { config.appInputSourceRules[bundleID] ?? inputSwitcher.availableSources.first?.id ?? "" },
                set: { config.appInputSourceRules[bundleID] = $0 }
            )) {
                ForEach(inputSwitcher.availableSources) { source in
                    Text(source.name).tag(source.id)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 180)

            Button {
                config.appInputSourceRules.removeValue(forKey: bundleID)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(HoverIconStyle(color: .red, size: .row))
            .help(L("移除规则"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func chooseAppForInputRule() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundle = Bundle(url: url),
              let bundleID = bundle.bundleIdentifier, !bundleID.isEmpty
        else { return }

        if config.appInputSourceRules[bundleID] == nil {
            let fallback = InputSourceSwitcher.currentInputSourceID()
                ?? inputSwitcher.availableSources.first?.id
                ?? ""
            if !fallback.isEmpty {
                config.appInputSourceRules[bundleID] = fallback
            }
        }
    }
}
