// SPDX-License-Identifier: MIT

import SwiftUI

struct QuitGuardSettingsView: View {
    @Binding var config: SystemEnhancementsConfig
    @ObservedObject var state: AppState

    var body: some View {
        SettingsScrollPage(
            tab: .quitGuard,
            subtitle: L("按 ⌘Q 时需二次确认或长按，避免手滑误关应用"),
            heroAnchor: .quitGuard
        ) {
            Toggle("", isOn: $config.quitGuardEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(L("防误触退出"))
        } content: {
            if config.quitGuardEnabled && !state.accessibilityGranted {
                SettingsBanner(
                    tone: .warning,
                    symbol: "accessibility",
                    title: L("需要“%@”权限", PermissionKind.accessibility.paneTitle),
                    detail: L("授予权限后才能拦截前台应用的 ⌘Q 快捷键。"),
                    primaryTitle: L("去授权"),
                    primaryAction: { PermissionGuide.shared.start([.accessibility], state: state) }
                )
            }

            SettingsCard(
                title: L("确认方式"),
                footer: L("开启后拦截前台应用的单次 ⌘Q，防止误按直接退出程序；Finder、登录窗口和 PrismKit 自身不受影响。")
            ) {
                SettingsRow(
                    symbol: "keyboard",
                    title: L("确认方式"),
                    subtitle: config.quitGuardMode == .doubleTap
                        ? L("第一次按 ⌘Q 弹出提示，0.65 秒内再按一次 ⌘Q 才退出")
                        : L("按住 ⌘Q 至少 0.5 秒后才真正触发退出")
                ) {
                    SettingsSegmentedControl(
                        items: QuitGuardMode.allCases,
                        selection: $config.quitGuardMode,
                        title: \.title,
                        equalWidth: false
                    )
                }
            }
            .disabled(!config.quitGuardEnabled)

            SettingsCard(
                title: L("排除应用"),
                headerTrailing: {
                    if !config.quitGuardExcludedApps.isEmpty {
                        SettingsStatusPill(text: L("%ld 个应用", config.quitGuardExcludedApps.count))
                    }
                }
            ) {
                ExcludedAppsCardContent(
                    bundleIDs: $config.quitGuardExcludedApps,
                    title: L("排除这些应用（直接允许 ⌘Q）"),
                    emptyTitle: L("暂无排除应用"),
                    emptySubtitle: L("添加到列表中的应用按 ⌘Q 将直接退出，无需二次确认")
                )
            }
            .disabled(!config.quitGuardEnabled)
        }
    }
}
