// SPDX-License-Identifier: MIT

import SwiftUI

struct CleanerUninstallView: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var controller: CleanerController
    @ObservedObject var appUpdateController: AppUpdateController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                CleanerModuleHeader(module: .uninstall, tint: .red)

                Picker("", selection: Binding(
                    get: { controller.uninstallTab },
                    set: { controller.setUninstallTab($0) }
                )) {
                    ForEach(CleanerUninstallTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 288)
                .disabled(controller.uninstallCleaning || controller.brewUninstallCleaning || controller.isLeftoverBusy)

                switch controller.uninstallTab {
                case .installed:
                    if controller.isMoleInstalled {
                        if controller.uninstallLoadingList && !controller.installedApps.isEmpty {
                            HStack(spacing: 5) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(L("正在同步体积…"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Button {
                            controller.loadInstalledApps(forceRefresh: true)
                        } label: {
                            Label(L("刷新列表"), systemImage: "arrow.clockwise")
                                .font(.system(size: 12))
                        }
                        .nativeButtonHover()
                        .controlSize(.small)
                        .disabled(controller.uninstallCleaning)
                    }
                case .homebrew:
                    Button {
                        appUpdateController.refreshAll(configStore: configStore, syncBrewIndex: false)
                    } label: {
                        Label(L("刷新列表"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.brewUninstallCleaning || appUpdateController.isBusy)
                case .leftovers:
                    Button {
                        controller.scanLeftovers()
                    } label: {
                        Label(controller.leftoverHasScanned ? L("重新扫描") : L("扫描残留"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .nativeButtonHover()
                    .controlSize(.small)
                    .disabled(controller.isLeftoverBusy)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Rectangle()
                .fill(palette.sidebarSeparator)
                .frame(height: 0.5)

            switch controller.uninstallTab {
            case .leftovers:
                leftoversWorkspace
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .homebrew:
                homebrewWorkspace(palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .installed:
                if !controller.isMoleInstalled {
                    moleInlineOnboarding
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 0) {
                        appListColumn
                            .frame(width: 248)

                        Rectangle()
                            .fill(palette.sidebarSeparator)
                            .frame(width: 0.5)

                        VStack(spacing: 0) {
                            planDetailColumn
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                            if controller.uninstallPlan != nil && !controller.uninstallCleaning && !controller.uninstallLoadingPlan {
                                bottomActionBar
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    @ViewBuilder
    private var moleInlineOnboarding: some View {
        if case .installing(let status) = controller.phase {
            CleanerScanningStage(
                symbol: "arrow.down.circle.fill",
                tint: .mint,
                title: L("正在安装 Mole 清理引擎"),
                detail: status,
                subtitle: L("从 GitHub 安装到 ~/.local/bin（GPL-3.0，无需密码），完成后自动扫描。"),
                onStop: { controller.cancel(slot: .installMole) }
            )
        } else {
            CleanerHeroStage(
                symbol: "trash.square.fill",
                tint: .red,
                title: L("应用深度卸载需要 Mole"),
                subtitle: L("安装 Mole 后可扫描并彻底移除桌面应用及其关联缓存与个人数据；Homebrew 包与卸载残留无需 Mole，可直接使用。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "trash.square.fill", text: L("应用卸载")),
                    CleanerHeroHighlight(symbol: "mug.fill", text: "Homebrew"),
                    CleanerHeroHighlight(symbol: "trash.slash", text: L("卸载残留")),
                ],
                primaryTitle: L("一键下载并安装 Mole"),
                primarySymbol: "arrow.down.circle.fill",
                primaryAction: {
                    controller.installMoleAutomatically(configStore: configStore, autoScanAfterInstall: false)
                },
                secondaryTitle: L("切换到 Homebrew 卸载"),
                secondaryAction: {
                    controller.setUninstallTab(.homebrew)
                }
            ) {
                HStack(spacing: 14) {
                    Button(L("选择已有 mo…")) {
                        CleanerFilePickers.chooseCustomMoleExecutable(configStore: configStore, controller: controller)
                    }
                    .buttonStyle(.hoverLink)
                    .font(.system(size: 12))

                    Button(L("重新检测")) {
                        controller.probeMole(customPath: configStore.config.cleaner.customMolePath)
                    }
                    .buttonStyle(.hoverLink)
                    .font(.system(size: 12))
                    .disabled(controller.moleProbing)
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: - 左侧应用列表

    private var appListColumn: some View {
        VStack(spacing: 0) {
            CleanerSearchBar(text: $controller.uninstallSearchText, placeholder: L("搜索应用或路径…"))
                .padding(.horizontal, 10)
                .padding(.vertical, 10)

            if controller.uninstallLoadingList && controller.installedApps.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                    Text(L("正在读取已安装应用…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let apps = controller.filteredInstalledApps
                if apps.isEmpty {
                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: "app.dashed")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                        Text(controller.installedApps.isEmpty ? L("暂未读取到应用列表") : L("没有匹配的应用"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                        if controller.installedApps.isEmpty {
                            Button(L("读取应用列表")) {
                                controller.loadInstalledApps(forceRefresh: true)
                            }
                            .nativeButtonHover()
                            .controlSize(.small)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(apps) { app in
                                    appRow(app)
                                        .id(app.id)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 10)
                        }
                        .onAppear {
                            scrollToSelectedApp(using: proxy, animated: false)
                        }
                        .onChange(of: controller.selectedAppForUninstall?.id) { _, _ in
                            scrollToSelectedApp(using: proxy, animated: true)
                        }
                        .onChange(of: controller.installedApps.count) { _, _ in
                            scrollToSelectedApp(using: proxy, animated: false)
                        }
                    }
                }
            }
        }
    }

    private func appRow(_ app: MoleInstalledApp) -> some View {
        let isSelected = controller.selectedAppForUninstall?.path == app.path
        return Button {
            controller.selectAppForUninstall(app)
        } label: {
            HoverReader { hovering in
                HStack(spacing: 8.5) {
                    CleanerAppIconView(appPath: app.path, size: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(app.name)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                            if app.source.lowercased() == "homebrew" {
                                Text("Brew")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(isSelected ? Color.white : Color.orange)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 0.5)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? Color.white.opacity(0.22) : Color.orange.opacity(0.14))
                                    )
                            }
                        }
                        Text(app.bundleID == "unknown" ? app.path : app.bundleID)
                            .font(.system(size: 10.5))
                            .foregroundStyle(isSelected ? Color.white.opacity(0.84) : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    if app.sizeText != "--" && !app.sizeText.isEmpty {
                        Text(app.sizeText)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                    }
                }
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(hovering ? 0.05 : 0))
                )
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(controller.uninstallCleaning)
    }

    private func scrollToSelectedApp(using proxy: ScrollViewProxy, animated: Bool) {
        guard let targetID = controller.selectedAppForUninstall?.id,
              controller.filteredInstalledApps.contains(where: { $0.id == targetID })
        else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(targetID, anchor: .center)
            }
        } else {
            proxy.scrollTo(targetID, anchor: .center)
        }
    }

    // MARK: - Homebrew 包卸载

    @ViewBuilder
    private func homebrewWorkspace(palette: SettingsPalette) -> some View {
        if !appUpdateController.brewAvailability.isAvailable && appUpdateController.hasLoadedOnce {
            CleanerHeroStage(
                symbol: "mug.fill",
                tint: .brown,
                title: L("未检测到 Homebrew"),
                subtitle: L("安装 Homebrew 后，可在此统一卸载 Formula 工具、无应用 Cask 与残留登记。"),
                primaryTitle: L("重新检测"),
                primarySymbol: "arrow.clockwise",
                primaryAction: { appUpdateController.refreshAll(configStore: configStore, syncBrewIndex: false) }
            )
        } else {
            HStack(spacing: 0) {
                brewListColumn
                    .frame(width: 248)

                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(width: 0.5)

                VStack(spacing: 0) {
                    brewDetailColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if controller.selectedBrewPackageForUninstall != nil && !controller.brewUninstallCleaning {
                        brewBottomActionBar
                    }
                }
            }
        }
    }

    private var brewListColumn: some View {
        let packages = controller.filteredBrewPackagesForUninstall(from: appUpdateController.brewInstalled)
        return VStack(spacing: 0) {
            CleanerSearchBar(text: $controller.brewUninstallSearchText, placeholder: L("搜索 Formula、Cask 或残留…"))
                .padding(.horizontal, 10)
                .padding(.vertical, 10)

            if appUpdateController.isRefreshing && appUpdateController.brewInstalled.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                    Text(L("正在读取 Homebrew 包列表…"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if packages.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "mug")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                    Text(appUpdateController.brewInstalled.isEmpty ? L("暂无已安装的 Homebrew 包") : L("没有匹配的包"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    if appUpdateController.brewInstalled.isEmpty {
                        Button(L("刷新列表")) {
                            appUpdateController.refreshAll(configStore: configStore, syncBrewIndex: false)
                        }
                        .nativeButtonHover()
                        .controlSize(.small)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(packages) { pkg in
                                brewPackageListRow(pkg)
                                    .id(pkg.id)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 10)
                    }
                    .onAppear {
                        scrollToSelectedBrewPackage(using: proxy, animated: false)
                    }
                    .onChange(of: controller.selectedBrewPackageForUninstall?.id) { _, _ in
                        scrollToSelectedBrewPackage(using: proxy, animated: true)
                    }
                    .onChange(of: appUpdateController.brewInstalled.count) { _, _ in
                        scrollToSelectedBrewPackage(using: proxy, animated: false)
                    }
                }
            }
        }
    }

    private func scrollToSelectedBrewPackage(using proxy: ScrollViewProxy, animated: Bool) {
        let packages = controller.filteredBrewPackagesForUninstall(from: appUpdateController.brewInstalled)
        guard let targetID = controller.selectedBrewPackageForUninstall?.id,
              packages.contains(where: { $0.id == targetID })
        else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo(targetID, anchor: .center)
            }
        } else {
            proxy.scrollTo(targetID, anchor: .center)
        }
    }

    private func brewPackageListRow(_ pkg: BrewInstalledPackage) -> some View {
        let isSelected = controller.selectedBrewPackageForUninstall?.id == pkg.id
        return Button {
            controller.selectBrewPackageForUninstall(
                pkg,
                appUpdateController: appUpdateController,
                configStore: configStore
            )
        } label: {
            HoverReader { hovering in
                HStack(spacing: 8.5) {
                    if let appPath = pkg.appPaths.first {
                        CleanerAppIconView(appPath: appPath, size: 24)
                    } else {
                        IconBadge(
                            symbol: pkg.kind == .cask ? "macwindow" : "terminal.fill",
                            tint: pkg.isAppMissing ? .orange : (pkg.kind == .cask ? .blue : .orange),
                            size: 24
                        )
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 4) {
                            Text(pkg.displayName)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                            Text(pkg.kind.shortBadge)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(isSelected ? Color.white : (pkg.kind == .cask ? Color.blue : Color.orange))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? Color.white.opacity(0.22) : (pkg.kind == .cask ? Color.blue.opacity(0.14) : Color.orange.opacity(0.14)))
                                )
                            if pkg.isAppMissing {
                                Text(L("残留登记"))
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(isSelected ? Color.white : Color.orange)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 0.5)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? Color.white.opacity(0.22) : Color.orange.opacity(0.14))
                                    )
                            }
                        }
                        Text("\(pkg.name) · \(pkg.installedVersion)")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(isSelected ? Color.white.opacity(0.84) : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                }
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(hovering ? 0.05 : 0))
                )
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(controller.brewUninstallCleaning)
    }

    @ViewBuilder
    private var brewDetailColumn: some View {
        if controller.brewUninstallCleaning {
            CleanerScanningStage(
                symbol: CleanerModule.uninstall.symbol,
                tint: .red,
                title: L("正在通过 Homebrew 卸载…"),
                detail: controller.brewUninstallProgressText,
                subtitle: L("正在执行 brew uninstall，可通过左下角日志查看详细输出"),
                onStop: { controller.cancel(slot: .brewUninstallClean) }
            )
        } else if let pkg = controller.selectedBrewPackageForUninstall {
            brewPackageDetailContent(pkg)
        } else if let report = controller.lastBrewUninstallReport, report.failedItems.isEmpty {
            CleanerCompletionStage(
                report: report,
                tint: .red,
                primaryTitle: L("完成"),
                primaryAction: { controller.lastBrewUninstallReport = nil }
            )
        } else {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "arrow.left.circle")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                Text(L("选择要卸载的 Homebrew 包"))
                    .font(.headline)
                Text(L("点击左侧 Formula、Cask 或残留登记即可查看安装路径、反向依赖并确认卸载。"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        }
    }

    private func brewPackageDetailContent(_ pkg: BrewInstalledPackage) -> some View {
        let inspection = controller.brewUninstallInspection?.packageID == pkg.id
            ? controller.brewUninstallInspection
            : nil
        let target = BrewUninstallTarget(package: pkg)
        let sizeBadgeText: String = {
            guard let inspection else { return L("计算中…") }
            return inspection.estimatedBytes > 0
                ? CleanerByteFormatter.format(inspection.estimatedBytes)
                : L("未知大小")
        }()

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard {
                    HStack(spacing: 12) {
                        if let appPath = pkg.appPaths.first {
                            CleanerAppIconView(appPath: appPath, size: 42)
                        } else {
                            IconBadge(
                                symbol: pkg.kind == .cask ? "macwindow" : "terminal.fill",
                                tint: pkg.isAppMissing ? .orange : (pkg.kind == .cask ? .blue : .orange),
                                size: 42
                            )
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(pkg.displayName)
                                    .font(.headline)
                                SettingsStatusPill(text: pkg.kind.shortBadge, tint: pkg.kind == .cask ? .blue : .orange)
                                if pkg.isAppMissing {
                                    SettingsStatusPill(text: L("残留登记"), dotColor: .orange, tint: .orange)
                                }
                            }
                            Text("\(pkg.name) · v\(pkg.installedVersion)\(pkg.tap.isEmpty ? "" : " · \(pkg.tap)")")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                            if let desc = pkg.desc, !desc.isEmpty {
                                Text(desc)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        if target.prefersInstalledAppUninstaller && controller.isMoleInstalled {
                            Button(L("改用深度卸载 (.app)")) {
                                controller.openUninstall(
                                    forBrewTarget: target,
                                    appUpdateController: appUpdateController,
                                    configStore: configStore
                                )
                            }
                            .nativeButtonHover()
                            .controlSize(.small)
                        }
                        SettingsStatusPill(text: sizeBadgeText, tint: pkg.isAppMissing ? .orange : .red)
                    }
                    .padding(14)
                }

                if let report = controller.lastBrewUninstallReport, !report.failedItems.isEmpty {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("Homebrew 卸载未完成"),
                        detail: report.failedItems.joined(separator: "；")
                    )
                }

                if pkg.isAppMissing {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("应用本体已不存在，仅剩 Brew 登记"),
                        detail: L("本次操作将清理 Caskroom 中的残留登记，不会影响现有桌面应用。")
                    )
                }

                if pkg.kind == .formula {
                    if controller.brewUninstallInspecting {
                        SettingsCard(title: L("反向依赖检查")) {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(L("正在检查依赖 %@ 的其他已安装包…", pkg.name))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(14)
                        }
                    } else if let inspection {
                        if inspection.reverseDepsCheckFailed {
                            SettingsBanner(
                                tone: .warning,
                                symbol: "exclamationmark.triangle.fill",
                                title: L("未能完成反向依赖检查"),
                                detail: L("执行 brew uses --installed %@ 失败；请确认没有其他工具依赖此 Formula。", pkg.name)
                            )
                        } else if !inspection.reverseDependents.isEmpty {
                            SettingsBanner(
                                tone: .warning,
                                symbol: "exclamationmark.triangle.fill",
                                title: L("有 %ld 个已安装包依赖此 Formula", inspection.reverseDependents.count),
                                detail: L("依赖项：%@。直接卸载可能会被 Homebrew 拒绝或影响这些工具运行。", inspection.reverseDependents.joined(separator: "、"))
                            )
                        } else {
                            SettingsBanner(
                                tone: .success,
                                symbol: "checkmark.circle.fill",
                                title: L("未发现其他已安装包依赖此 Formula"),
                                detail: L("可以安全执行卸载。")
                            )
                        }
                    }
                }

                SettingsCard(title: L("实际安装路径")) {
                    if controller.brewUninstallInspecting && inspection == nil {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(L("正在解析安装路径与体积…"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                    } else if let paths = inspection?.installPaths, !paths.isEmpty {
                        ForEach(Array(paths.enumerated()), id: \.offset) { idx, path in
                            if idx > 0 { SettingsCardDivider() }
                            CleanerHoverRow(verticalPadding: 7.5) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                Text(MoleModuleParsers.abbreviateHomePath(path))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            } hoverActions: {
                                Button {
                                    controller.revealInFinder(path)
                                } label: {
                                    Image(systemName: "folder")
                                        .font(.system(size: 13, weight: .medium))
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(HoverIconStyle(size: .row))
                                .help(L("在访达中显示"))
                            } trailing: {
                                EmptyView()
                            }
                        }
                    } else {
                        Text(L("未在 Cellar / Caskroom 中检测到现存目录，仅将执行 Homebrew 注销或卸载命令。"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(14)
                    }
                }

                SettingsCard(title: L("将执行的命令")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(inspection?.commandPreview ?? ("brew " + pkg.brewUninstallArguments.joined(separator: " ")))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                        Text(L("Homebrew 卸载会直接移除包文件或登记记录，不经过废纸篓。"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                }
            }
            .padding(20)
        }
    }

    private var brewBottomActionBar: some View {
        let pkg = controller.selectedBrewPackageForUninstall
        let isMissing = pkg?.isAppMissing == true
        let actionLabel = isMissing ? L("移除登记") : L("卸载")
        let confirmLabel = isMissing ? L("确认移除") : L("确认卸载")

        return CleanerActionBar {
            if let pkg {
                Text(pkg.kind == .formula ? L("Formula 命令行工具 · %@", pkg.name) : (isMissing ? L("Cask 残留登记 · %@", pkg.name) : L("Cask 包 · %@", pkg.name)))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if controller.pendingBrewUninstallConfirm {
                Button(L("取消")) {
                    controller.pendingBrewUninstallConfirm = false
                }
                .nativeButtonHover()
                .controlSize(.small)

                Button(confirmLabel, role: .destructive) {
                    controller.confirmUninstallBrewPackage(
                        appUpdateController: appUpdateController,
                        configStore: configStore
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(isMissing ? .orange : .red)
                .nativeButtonHover()
            } else {
                Button(actionLabel) {
                    controller.requestUninstallBrewPackage(
                        appUpdateController: appUpdateController,
                        configStore: configStore
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(isMissing ? .orange : .red)
                .nativeButtonHover()
                .disabled(pkg == nil || controller.brewUninstallCleaning)
            }
        }
    }

    // MARK: - 右侧卸载详情

    @ViewBuilder
    private var planDetailColumn: some View {
        if controller.uninstallCleaning {
            CleanerScanningStage(
                symbol: CleanerModule.uninstall.symbol,
                tint: .red,
                title: L("正在卸载并清理关联文件…"),
                detail: controller.uninstallProgressText,
                subtitle: L("正在移除应用本体与残留配置"),
                onStop: { controller.cancel(slot: .uninstallClean) }
            )
        } else if controller.uninstallLoadingPlan {
            CleanerScanningStage(
                symbol: CleanerModule.uninstall.symbol,
                tint: .red,
                title: L("正在扫描 %@…", controller.selectedAppForUninstall?.name ?? ""),
                subtitle: L("仅预览，不修改文件"),
                onStop: { controller.cancel(slot: .uninstallPlan) }
            )
        } else if let plan = controller.uninstallPlan {
            uninstallPlanContent(plan)
        } else if let report = controller.lastUninstallReport {
            CleanerCompletionStage(
                report: report,
                tint: .red,
                primaryTitle: L("完成"),
                primaryAction: { controller.lastUninstallReport = nil }
            )
        } else {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "arrow.left.circle")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                Text(L("选择要卸载的应用"))
                    .font(.headline)
                Text(L("点击左侧应用即可预览关联缓存与配置，支持一键切换无需等待。"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        }
    }

    private func uninstallPlanContent(_ plan: MoleUninstallPlan) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard {
                    HStack(spacing: 12) {
                        CleanerAppIconView(appPath: plan.app.path, size: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(plan.app.name)
                                    .font(.headline)
                                if controller.isAppRunning(plan.app) {
                                    SettingsStatusPill(text: L("运行中"), tint: .orange)
                                }
                            }
                            Text(plan.app.path)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        if controller.isAppRunning(plan.app) {
                            Button(L("退出应用")) {
                                controller.quitRunningApp(plan.app)
                            }
                            .nativeButtonHover()
                            .controlSize(.small)
                        }
                        SettingsStatusPill(
                            text: L("共 %@", plan.totalSizeText),
                            tint: .red
                        )
                    }
                    .padding(14)
                }

                if let report = controller.lastUninstallReport, !report.failedItems.isEmpty {
                    SettingsBanner(
                        tone: .warning,
                        symbol: "exclamationmark.triangle.fill",
                        title: L("部分条目未能移除（%ld 项）", report.failedItems.count),
                        detail: report.failedItems.prefix(3).joined(separator: "；")
                    )
                }

                if !plan.coreItems.isEmpty {
                    SettingsCard(title: L("应用本体与缓存（%ld 项）", plan.coreItems.count)) {
                        ForEach(Array(plan.coreItems.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { SettingsCardDivider() }
                            uninstallFileRow(item)
                        }
                    }
                }

                if !plan.personalDataItems.isEmpty {
                    SettingsCard(
                        title: L("个人数据与配置（%ld 项）", plan.personalDataItems.count),
                        headerTrailing: {
                            Toggle(
                                L("同时删除个人数据"),
                                isOn: Binding(
                                    get: { controller.includePersonalDataInUninstall },
                                    set: { controller.toggleIncludePersonalData($0) }
                                )
                            )
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11.5))
                        },
                        footer: L("含 Application Support 等；重装保留设置请关闭。")
                    ) {
                        ForEach(Array(plan.personalDataItems.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 { SettingsCardDivider() }
                            uninstallFileRow(item)
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    private func uninstallFileRow(_ item: MoleUninstallFileItem) -> some View {
        let isSelected = controller.selectedUninstallFileIDs.contains(item.id)
        return CleanerHoverRow(verticalPadding: 7.5) {
            Button {
                controller.toggleUninstallFile(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.uninstallCleaning)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if item.isAppBundle {
                        SettingsStatusPill(text: L("应用程序"), tint: .red)
                    } else if item.isPersonalData {
                        SettingsStatusPill(text: L("个人数据"), tint: .orange)
                    }
                }
                Text(item.displayPath)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } hoverActions: {
            HStack(spacing: 2) {
                Button {
                    controller.inspectPath(
                        title: item.title,
                        path: item.path,
                        sizeText: item.sizeText,
                        categoryHint: controller.selectedAppForUninstall?.name ?? L("应用卸载"),
                        contextSummary: controller.selectedAppForUninstall.map { L("关联应用：%@", $0.name) }
                    )
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .blue, size: .row))
                .help(L("查询用途与清理建议"))

                Button {
                    controller.revealInFinder(item.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help(L("在访达中显示"))
            }
        } trailing: {
            Text(item.sizeText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .contextMenu {
            Button(isSelected ? L("取消勾选") : L("勾选此项")) {
                controller.toggleUninstallFile(item)
            }
            Button(L("查询用途与清理建议")) {
                controller.inspectPath(
                    title: item.title,
                    path: item.path,
                    sizeText: item.sizeText,
                    categoryHint: controller.selectedAppForUninstall?.name ?? L("应用卸载"),
                    contextSummary: controller.selectedAppForUninstall.map { L("关联应用：%@", $0.name) }
                )
            }
            Button(L("在访达中显示")) {
                controller.revealInFinder(item.path)
            }
        }
    }

    // MARK: - 卸载残留（leftovers）

    @ViewBuilder
    private var leftoversWorkspace: some View {
        if controller.leftoverScanning {
            CleanerScanningStage(
                symbol: "tray.and.arrow.up",
                tint: .red,
                title: L("正在扫描已卸载软件残留…"),
                detail: controller.leftoverProgressDetail,
                subtitle: L("比对本机现存应用清单与 ~/Library、隐藏配置中的孤立残留"),
                discoveredBytes: controller.leftoverDiscoveredBytes,
                onStop: { controller.cancel(slot: .leftover) }
            )
        } else if controller.leftoverCleaning {
            CleanerCleaningStage(
                title: configStore.config.cleaner.deletionMode == .trash
                    ? L("正在高速移入废纸篓…")
                    : L("正在高速清理卸载残留…"),
                tint: .red,
                target: controller.leftoverCleanTarget,
                completed: controller.leftoverCleanCompleted,
                total: max(1, controller.leftoverCleanTotal),
                freedBytes: controller.leftoverCleanFreedBytes,
                onCancel: { controller.cancel(slot: .leftover) }
            )
        } else if !controller.leftoverHasScanned {
            CleanerHeroStage(
                symbol: "trash.slash",
                tint: .red,
                title: L("卸载残留"),
                subtitle: L("识别已经删除软件本体后遗留在系统支持、缓存、偏好与隐藏目录中的孤立文件（默认不勾选，确认后再清理）。"),
                highlights: [
                    CleanerHeroHighlight(symbol: "folder.badge.minus", text: L("Application Support / 缓存")),
                    CleanerHeroHighlight(symbol: "doc.badge.gearshape", text: L("偏好 .plist / 容器 / 启动项")),
                    CleanerHeroHighlight(symbol: "questionmark.circle", text: L("一键查明未知路径用途")),
                ],
                primaryTitle: L("扫描卸载残留"),
                primarySymbol: "sparkle.magnifyingglass",
                primaryAction: { controller.scanLeftovers() }
            )
        } else if controller.leftoverGroups.isEmpty {
            if let report = controller.lastLeftoverReport {
                CleanerCompletionStage(
                    report: report,
                    tint: .red,
                    primaryTitle: L("完成"),
                    primaryAction: { controller.lastLeftoverReport = nil },
                    secondaryTitle: L("重新扫描"),
                    secondaryAction: { controller.scanLeftovers() }
                )
            } else {
                CleanerHeroStage(
                    symbol: "checkmark.circle.fill",
                    tint: .mint,
                    title: L("未发现卸载残留"),
                    subtitle: L("系统库目录与主目录隐藏配置均匹配现存软件或系统组件。"),
                    primaryTitle: L("重新扫描"),
                    primarySymbol: "arrow.clockwise",
                    primaryAction: { controller.scanLeftovers() }
                )
            }
        } else {
            let palette = SettingsPalette(colorScheme)
            let groups = controller.filteredLeftoverGroups

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    CleanerSearchBar(text: $controller.leftoverSearchText, placeholder: L("搜索残留软件名、Bundle ID 或路径…"))
                        .frame(maxWidth: 320)

                    Text(L("共 %ld 组 · %@", controller.leftoverGroups.count, CleanerByteFormatter.format(controller.leftoverTotalBytes)))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button(L("全选全部")) { controller.selectAllLeftovers() }
                        .nativeButtonHover()
                        .controlSize(.small)
                    Button(L("取消全选")) { controller.deselectAllLeftovers() }
                        .nativeButtonHover()
                        .controlSize(.small)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 9)

                Rectangle()
                    .fill(palette.sidebarSeparator)
                    .frame(height: 0.5)

                HStack(spacing: 0) {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(groups) { group in
                                leftoverGroupRow(group)
                            }
                        }
                        .padding(10)
                    }
                    .frame(width: 248)
                    .background(palette.subSurfaceFill.opacity(0.35))

                    Rectangle()
                        .fill(palette.sidebarSeparator)
                        .frame(width: 0.5)

                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 12) {
                            if let report = controller.lastLeftoverReport {
                                SettingsBanner(
                                    tone: report.failedItems.isEmpty ? .success : .warning,
                                    symbol: report.failedItems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                    title: L("卸载残留清理完成 · 已释放 %@", CleanerByteFormatter.format(report.freedBytes)),
                                    detail: L("共处理 %ld 项，失败或跳过 %ld 项", report.removedItems, report.failedItems.count)
                                )
                            }

                            if let group = controller.selectedLeftoverGroup {
                                leftoverDetailHeader(group, palette: palette)

                                SettingsCard {
                                    LazyVStack(alignment: .leading, spacing: 0) {
                                        ForEach(Array(group.items.enumerated()), id: \.element.id) { idx, item in
                                            if idx > 0 { SettingsCardDivider() }
                                            leftoverItemRow(item, group: group)
                                        }
                                    }
                                }
                            } else {
                                SettingsBanner(
                                    tone: .success,
                                    symbol: "checkmark.circle.fill",
                                    title: L("没有匹配的残留软件"),
                                    detail: L("请清空搜索关键字或点击右上角「重新扫描」。")
                                )
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                leftoverBottomActionBar
            }
        }
    }

    private func leftoverGroupRow(_ group: AppLeftoverGroup) -> some View {
        let isFocused = controller.selectedLeftoverGroupID == group.id
        let selectedCount = controller.selectedLeftoverCount(in: group)
        let totalCount = group.items.count
        let checkSymbol: String = {
            if totalCount > 0 && selectedCount == totalCount { return "checkmark.circle.fill" }
            if selectedCount > 0 { return "minus.circle.fill" }
            return "circle"
        }()

        return HStack(spacing: 8) {
            Button {
                controller.toggleLeftoverGroup(group)
            } label: {
                Image(systemName: checkSymbol)
                    .font(.system(size: 14))
                    .foregroundStyle(selectedCount > 0 ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.isLeftoverBusy)

            Button {
                controller.selectedLeftoverGroupID = group.id
            } label: {
                HStack(spacing: 8) {
                    IconBadge(symbol: "app.dashed", tint: .red, size: 22)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.displayName)
                            .font(.system(size: 12.5, weight: isFocused ? .semibold : .medium))
                            .lineLimit(1)
                        Text(L("%ld 项 · %@", group.items.count, CleanerByteFormatter.format(group.totalBytes)))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6.5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isFocused ? Color.accentColor.opacity(0.14) : Color.clear)
        )
    }

    private func leftoverDetailHeader(_ group: AppLeftoverGroup, palette: SettingsPalette) -> some View {
        let selectedCount = controller.selectedLeftoverCount(in: group)
        let allSelected = !group.items.isEmpty && selectedCount == group.items.count

        return HStack(spacing: 10) {
            IconBadge(symbol: "app.dashed", tint: .red, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(group.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                    SettingsStatusPill(text: L("疑似已卸载残留"), tint: .red)
                }
                Text(L("共发现 %ld 个关联路径 · 合计 %@", group.items.count, CleanerByteFormatter.format(group.totalBytes)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(allSelected ? L("取消勾选本组") : L("勾选本组全部")) {
                controller.toggleLeftoverGroup(group)
            }
            .nativeButtonHover()
            .controlSize(.small)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.sidebarSeparator, lineWidth: 0.75)
        )
    }

    private func leftoverItemRow(_ item: AppLeftoverItem, group: AppLeftoverGroup) -> some View {
        let isSelected = controller.selectedLeftoverIDs.contains(item.id)
        return CleanerHoverRow(verticalPadding: 7.5) {
            Button {
                controller.toggleLeftoverItem(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(controller.isLeftoverBusy)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    SettingsStatusPill(text: item.location.title, tint: .red)
                }
                Text(item.displayPath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } hoverActions: {
            HStack(spacing: 2) {
                Button {
                    controller.inspectPath(
                        title: item.title,
                        path: item.path,
                        sizeText: item.sizeText,
                        categoryHint: "\(group.displayName) · \(item.location.title)",
                        contextSummary: L("卸载残留检测命中，未匹配到本机现存应用的独立文件或目录")
                    )
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .blue, size: .row))
                .help(L("查询用途与清理建议"))

                Button {
                    controller.revealInFinder(item.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .help(L("在访达中显示"))

                Button {
                    controller.addToWhitelist(item.path)
                } label: {
                    Image(systemName: "shield")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(color: .mint, size: .row))
                .help(L("加入白名单"))
            }
        } trailing: {
            Text(item.sizeText)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 64, alignment: .trailing)
        }
        .contextMenu {
            Button(isSelected ? L("取消勾选") : L("勾选此项")) {
                controller.toggleLeftoverItem(item)
            }
            Button(L("查询用途与清理建议")) {
                controller.inspectPath(
                    title: item.title,
                    path: item.path,
                    sizeText: item.sizeText,
                    categoryHint: "\(group.displayName) · \(item.location.title)",
                    contextSummary: L("卸载残留检测命中，未匹配到本机现存应用的独立文件或目录")
                )
            }
            Button(L("在访达中显示")) {
                controller.revealInFinder(item.path)
            }
            Button(L("加入白名单")) {
                controller.addToWhitelist(item.path)
            }
        }
    }

    private var leftoverBottomActionBar: some View {
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedLeftoverTargets
        let bytesText = CleanerByteFormatter.format(controller.selectedLeftoverBytes)

        return CleanerActionBar {
            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.isLeftoverBusy)

            Text(selected.isEmpty
                ? L("未选择任何残留项")
                : L("已选 %ld 项 · %@", selected.count, bytesText))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if controller.pendingLeftoverConfirm {
                Button(CleanerFormatters.confirmVerbTitle(for: mode, count: selected.count, bytesText: bytesText), role: .destructive) {
                    controller.confirmCleanLeftovers(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(selected.isEmpty ? L("清理残留") : CleanerFormatters.actionVerbTitle(for: mode, bytesText: bytesText)) {
                    controller.requestCleanLeftovers(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
    }

    private var bottomActionBar: some View {
        let mode = configStore.config.cleaner.deletionMode
        let selected = controller.selectedUninstallItems
        let bytesText = CleanerByteFormatter.format(controller.selectedUninstallBytes)

        return CleanerActionBar {
            CleanerDeletionModeMenu(configStore: configStore, disabled: controller.uninstallCleaning)

            Text(selected.isEmpty
                ? L("未选择要移除的项")
                : L("已选 %ld 项 · 预计释放 %@", selected.count, bytesText))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if controller.pendingUninstallConfirm {
                Button(L("确认卸载 %ld 项（%@）", selected.count, bytesText), role: .destructive) {
                    controller.confirmUninstallSelected(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .nativeButtonHover()
            } else {
                Button(selected.isEmpty ? L("卸载并清理") : L("卸载并清理（%@）", bytesText)) {
                    controller.requestUninstallSelected(configStore: configStore)
                }
                .buttonStyle(.borderedProminent)
                .tint(mode == .permanent ? .red : .accentColor)
                .nativeButtonHover()
                .disabled(selected.isEmpty)
            }
        }
    }
}
