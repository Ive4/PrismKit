// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Contrast-Safe Semantic Text Palette

enum ArchiveContrastColor {
    static func actionBlueText(_ scheme: ColorScheme) -> Color { PrismContrastColor.accentBlue(scheme) }
    static func indigoText(_ scheme: ColorScheme) -> Color { PrismContrastColor.indigo(scheme) }
    static func diskImageText(_ scheme: ColorScheme) -> Color { PrismContrastColor.cyan(scheme) }
    static func successText(_ scheme: ColorScheme) -> Color { PrismContrastColor.success(scheme) }
    static func warningText(_ scheme: ColorScheme) -> Color { PrismContrastColor.warning(scheme) }
    static func dangerText(_ scheme: ColorScheme) -> Color { PrismContrastColor.danger(scheme) }
    static func neutralBadgeText(_ scheme: ColorScheme) -> Color { PrismContrastColor.neutral(scheme) }
}

// MARK: - Simple Flow Layout for Bilingual Chips

struct ArchiveFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            usedWidth = max(usedWidth, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Shared UI State Objects (ObservableObject Only)

@MainActor
final class ArchiveSoftwareStageUIState: ObservableObject {
    @Published var selectedPkgPath: String?
    @Published var isStageCollapsed = false
    @Published var isAppDropTargeted = false
    @Published var isDraggingAppCard = false
    @Published var chevronPhase = 0
    @Published var doubleClickPopoverPath: String?
    @Published var pkgManifestSearch = ""
}

@MainActor
final class ArchiveDragMoveUIState: ObservableObject {
    @Published var targetedFolderPath: String?
    @Published var rejectedFolderPath: String?
    @Published var rejectedReason: String?
    @Published var targetedBreadcrumbPath: String?
    @Published var hoverDiversionMessage: String?
    @Published var hoverDiversionIsWarning = false
    @Published var hoverDiversionIsDMG = false
}

// MARK: - Top Software Drag-to-Install & Package Stage Card

struct ArchiveSoftwareStageCard: View {
    @ObservedObject var tab: ArchiveTabSession
    @ObservedObject var controller: ArchiveController
    let windowController: ArchiveWindowController
    @ObservedObject var stageState: ArchiveSoftwareStageUIState
    let palette: SettingsPalette

    @Namespace private var switcherNamespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var allSoftwareIDs: [String] {
        tab.detectedApps.map { "app:\($0.relativePath)" } + tab.detectedPackages.map { "pkg:\($0.relativePath)" }
    }

    private var activePkg: ArchivePkgItemInfo? {
        if let selectedPkgPath = stageState.selectedPkgPath,
           let matched = tab.detectedPackages.first(where: { $0.relativePath == selectedPkgPath }) {
            return matched
        }
        return tab.detectedPackages.first
    }

    private var showingPackageVariant: Bool {
        if let selectedPkgPath = stageState.selectedPkgPath,
           tab.detectedPackages.contains(where: { $0.relativePath == selectedPkgPath }) {
            return true
        }
        return tab.detectedApps.isEmpty && !tab.detectedPackages.isEmpty
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if !tab.isDiskImage && stageState.isStageCollapsed {
            collapsedBanner(shape: shape)
        } else {
            VStack(spacing: 0) {
                headerBar
                if allSoftwareIDs.count >= 2 {
                    Divider().overlay(palette.divider)
                    multiSoftwareSwitcher
                }
                Divider().overlay(palette.divider)
                if showingPackageVariant, let pkg = activePkg {
                    pkgStageBody(pkg: pkg)
                    Divider().overlay(palette.divider)
                    pkgFooterBar(pkg: pkg)
                } else if let app = tab.activeHeroApp {
                    appStageBody(app: app)
                    Divider().overlay(palette.divider)
                    appFooterBar(app: app)
                }
            }
            .background(shape.fill(palette.cardFill))
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [palette.cardBorderTop, palette.cardBorderBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
            )
            .shadow(color: palette.cardShadow, radius: 5, y: 1)
        }
    }

    private func collapsedBanner(shape: RoundedRectangle) -> some View {
        HStack(spacing: 10) {
            IconBadge(symbol: "app.badge.checkmark", tint: .indigo, size: 22)
            Text(L("已检测到一个或多个 macOS 软件"))
                .font(.system(size: 12.5, weight: .medium))
            Spacer()
            Button(L("展开安装卡片")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    stageState.isStageCollapsed = false
                }
            }
            .buttonStyle(.hoverLink)
            .font(.system(size: 12, weight: .semibold))
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .background(shape.fill(palette.cardFill))
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [palette.cardBorderTop, palette.cardBorderBottom],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.75
            )
        )
        .shadow(color: palette.cardShadow, radius: 3, y: 1)
    }

    private var headerBar: some View {
        let isDark = colorScheme == .dark
        return HStack(spacing: 8) {
            if tab.isDiskImage {
                IconBadge(symbol: "opticaldiscdrive.fill", tint: .teal, size: 22)
                Text(tab.dmgMountHandle?.volumeName ?? tab.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                statusPill(
                    L("静音只读挂载"),
                    fg: ArchiveContrastColor.diskImageText(colorScheme),
                    bg: Color.teal.opacity(isDark ? 0.22 : 0.12)
                )
                if tab.hasApplicationsSymlink {
                    statusPill(
                        L("已折叠 Applications 替身"),
                        fg: ArchiveContrastColor.neutralBadgeText(colorScheme),
                        bg: palette.subSurfaceFill
                    )
                }
                Spacer(minLength: 6)
                Button {
                    Task { await controller.openDMGInFinder(tabID: tab.id) }
                } label: {
                    Label(L("在访达挂载打开"), systemImage: "arrow.up.forward.square")
                }
                .buttonStyle(.bordered)
                .nativeButtonHover()
                .controlSize(.small)

                Button {
                    Task { await controller.ejectDMG(tabID: tab.id, closeTab: true) }
                } label: {
                    Label(L("卸载"), systemImage: "eject.fill")
                }
                .buttonStyle(.bordered)
                .nativeButtonHover()
                .controlSize(.small)
            } else {
                IconBadge(symbol: "app.badge.checkmark", tint: .indigo, size: 22)
                Text(L("检测到 macOS 应用"))
                    .font(.system(size: 13, weight: .semibold))
                statusPill(
                    "\(tab.originalFormat.displayName)",
                    fg: ArchiveContrastColor.indigoText(colorScheme),
                    bg: Color.indigo.opacity(isDark ? 0.22 : 0.12)
                )
                Spacer(minLength: 6)
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        stageState.isStageCollapsed = true
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(L("收起"))
                        Image(systemName: "chevron.up")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 38)
    }

    private var multiSoftwareSwitcher: some View {
        HStack(spacing: 10) {
            Text(String(format: L("发现 %ld 个软件"), allSoftwareIDs.count))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()

            ScrollView(.horizontal, showsIndicators: false) {
                SettingsGlassGroup(spacing: 4) {
                    HStack(spacing: 4) {
                        ForEach(tab.detectedApps) { app in
                            let selected = !showingPackageVariant && tab.activeHeroApp?.relativePath == app.relativePath
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    stageState.selectedPkgPath = nil
                                    tab.selectedHeroAppPath = app.relativePath
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    appSmallIcon(for: app, size: 15)
                                    Text(app.displayName)
                                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                        .lineLimit(1)
                                    if let ver = app.shortVersion {
                                        Text(ver)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                    if let dotColor = comparisonDotColor(for: app.installComparison) {
                                        Circle().fill(dotColor).frame(width: 6, height: 6)
                                    }
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .modifier(
                                    SettingsGlassPillModifier(
                                        selected: selected,
                                        shape: Capsule(),
                                        tint: palette.segmentedPillTint,
                                        id: "app:\(app.relativePath)",
                                        namespace: switcherNamespace
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(tab.detectedPackages) { pkg in
                            let selected = showingPackageVariant && activePkg?.relativePath == pkg.relativePath
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    stageState.selectedPkgPath = pkg.relativePath
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "cube.box.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.orange)
                                    Text(pkg.fileName)
                                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .modifier(
                                    SettingsGlassPillModifier(
                                        selected: selected,
                                        shape: Capsule(),
                                        tint: palette.segmentedPillTint,
                                        id: "pkg:\(pkg.relativePath)",
                                        namespace: switcherNamespace
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(
                        Capsule()
                            .fill(palette.segmentedTrackFill)
                            .overlay(Capsule().strokeBorder(palette.segmentedTrackBorder, lineWidth: 0.5))
                    )
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(palette.nestedCardFill)
    }

    // MARK: - .app Three-Column Drag Stage

    private func appStageBody(app: ArchiveAppBundleInfo) -> some View {
        HStack(spacing: 14) {
            draggableAppTile(app: app)
            dragGuideArrows
            applicationsDropZone(app: app)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func draggableAppTile(app: ArchiveAppBundleInfo) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let isDark = colorScheme == .dark
        let node = ArchiveDisplayNode(
            name: app.bundleFileName,
            fullPath: app.relativePath,
            isDirectory: true,
            uncompressedSize: app.sizeBytes,
            compressedSize: app.sizeBytes,
            modifiedAt: nil,
            isEncrypted: false,
            crc: nil,
            method: nil,
            isStagedAddition: false,
            isStagedRename: false,
            childCount: 0,
            nodeKind: .macAppBundle,
            localFileURL: app.localBundleURL
        )

        return HStack(spacing: 12) {
            appSmallIcon(for: app, size: 48)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(app.displayName)
                        .font(.system(size: 14.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.primary.opacity(0.28))
                }
                HStack(spacing: 6) {
                    Text("v\(app.versionSummary)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                    archBadge(app.architecture, isDark: isDark)
                }
                HStack(spacing: 6) {
                    signatureBadge(app.signatureStatus, isDark: isDark)
                        .onTapGesture { tab.appDetailSheet = app }
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(ByteCountFormatter.string(fromByteCount: app.sizeBytes, countStyle: .file))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minWidth: 220, maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .background(shape.fill(palette.nestedCardFill))
        .overlay(
            shape.strokeBorder(palette.cardBorderTop, lineWidth: 0.75)
        )
        .opacity(stageState.isDraggingAppCard ? 0.55 : 1.0)
        .scaleEffect(stageState.isDraggingAppCard && !reduceMotion ? 0.98 : 1.0)
        .overlay {
            ArchiveDragSourceOverlay(
                tabID: tab.id,
                primaryNode: node,
                dragItemsProvider: {
                    [ArchiveFilePromiseItemPayload(
                        tabID: tab.id,
                        entryPath: app.relativePath,
                        fileName: app.bundleFileName,
                        nodeKind: .macAppBundle,
                        isDirectory: true,
                        isDiskImage: tab.isDiskImage
                    )]
                },
                dragIconProvider: {
                    if let url = app.localBundleURL {
                        return NSWorkspace.shared.icon(forFile: url.path)
                    }
                    return NSWorkspace.shared.icon(for: .applicationBundle)
                },
                onDoubleClick: {
                    tab.appDetailSheet = app
                },
                onDragStarted: {
                    stageState.isDraggingAppCard = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        stageState.isDraggingAppCard = false
                    }
                }
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(app.displayName)
    }

    private var dragGuideArrows: some View {
        let active = stageState.isAppDropTargeted
        let tint = active ? ArchiveContrastColor.actionBlueText(colorScheme) : Color.secondary
        return VStack(spacing: 4) {
            if reduceMotion {
                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            } else {
                HStack(spacing: 1) {
                    ForEach(0..<3, id: \.self) { idx in
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(tint)
                            .opacity(active ? 0.95 : (idx == stageState.chevronPhase ? 0.85 : 0.25))
                    }
                }
            }
            Text(active ? L("松手安装") : L("拖入安装"))
                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                .foregroundStyle(tint)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: 58)
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 520_000_000)
                stageState.chevronPhase = (stageState.chevronPhase + 1) % 3
            }
        }
    }

    private func applicationsDropZone(app: ArchiveAppBundleInfo) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let isDark = colorScheme == .dark
        let installedURL = tab.lastInstalledAppURL
        let hasConflict = tab.installConflictPrompt != nil
        let isInstalled = installedURL != nil && !tab.isInstallingApp && !hasConflict

        let bg: Color
        let borderColor: Color
        let lineWidth: CGFloat
        let dash: [CGFloat]
        if stageState.isAppDropTargeted {
            bg = Color.accentColor.opacity(isDark ? 0.20 : 0.10)
            borderColor = Color.accentColor
            lineWidth = 2
            dash = []
        } else if tab.isInstallingApp {
            bg = Color.accentColor.opacity(isDark ? 0.12 : 0.06)
            borderColor = Color.accentColor.opacity(isDark ? 0.45 : 0.35)
            lineWidth = 1
            dash = []
        } else if isInstalled {
            bg = Color.green.opacity(isDark ? 0.14 : 0.08)
            borderColor = Color.green.opacity(isDark ? 0.42 : 0.32)
            lineWidth = 1
            dash = []
        } else if hasConflict {
            bg = Color.orange.opacity(isDark ? 0.15 : 0.09)
            borderColor = Color.orange.opacity(isDark ? 0.50 : 0.40)
            lineWidth = 1.25
            dash = []
        } else {
            bg = palette.nestedCardFill
            borderColor = isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.16)
            lineWidth = 1.25
            dash = [5, 4]
        }

        return HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: "/Applications"))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 40, height: 40)
                if stageState.isAppDropTargeted {
                    Image(systemName: "arrow.down.app.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(ArchiveContrastColor.actionBlueText(colorScheme))
                        .background(Circle().fill(palette.cardFill).padding(-2))
                } else if isInstalled {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(ArchiveContrastColor.successText(colorScheme))
                        .background(Circle().fill(palette.cardFill).padding(-2))
                } else if hasConflict {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(ArchiveContrastColor.warningText(colorScheme))
                        .background(Circle().fill(palette.cardFill).padding(-2))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                if tab.isInstallingApp {
                    Text(L("正在安全拷贝到应用程序…"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(ArchiveContrastColor.actionBlueText(colorScheme))
                    ProgressView()
                        .controlSize(.small)
                } else if isInstalled, let targetURL = installedURL {
                    Text(L("已安装到应用程序"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ArchiveContrastColor.successText(colorScheme))
                    HStack(spacing: 6) {
                        Button(L("打开应用")) {
                            Task { try? await ArchiveAppBundleInspector.launchAppForTrial(at: targetURL) }
                        }
                        .buttonStyle(.borderedProminent)
                        .nativeButtonHover()
                        .controlSize(.small)

                        if tab.isDiskImage {
                            Button {
                                Task { await controller.trashSourceDMG(tabID: tab.id) }
                            } label: {
                                Label(L("将原 DMG 移入废纸篓"), systemImage: "trash")
                            }
                            .buttonStyle(.bordered)
                            .nativeButtonHover()
                            .controlSize(.small)
                            .help(L("将先卸载只读镜像卷，再把原 DMG 移入废纸篓"))
                        }

                        Button(L("在访达中显示")) {
                            NSWorkspace.shared.activateFileViewerSelecting([targetURL])
                        }
                        .buttonStyle(.hoverLink)
                        .font(.system(size: 11.5))
                    }
                    if tab.isDiskImage {
                        Text(L("将先卸载只读镜像卷，再把原 DMG 移入废纸篓"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                } else if stageState.isAppDropTargeted {
                    Text(L("松开以安装到应用程序"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(ArchiveContrastColor.actionBlueText(colorScheme))
                    Text("/Applications")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text(L("应用程序"))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("/Applications")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    installComparisonPill(app.installComparison, isDark: isDark)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minWidth: 220, maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .background(shape.fill(bg))
        .overlay(
            shape.strokeBorder(
                borderColor,
                style: StrokeStyle(lineWidth: lineWidth, dash: dash)
            )
        )
        .scaleEffect(stageState.isAppDropTargeted && !reduceMotion ? 1.01 : 1.0)
        .animation(.easeOut(duration: 0.14), value: stageState.isAppDropTargeted)
        .onDrop(
            of: [ArchiveInternalDragPasteboard.pasteboardType.rawValue],
            isTargeted: $stageState.isAppDropTargeted
        ) { providers in
            stageState.isDraggingAppCard = false
            return ArchiveInternalDragPasteboard.decode(from: providers) { payload in
                guard let payload, payload.tabID == tab.id else { return }
                let targetPath = payload.entryPaths.first(where: { ArchiveAppBundleInspector.isAppBundlePath($0) })
                    ?? app.relativePath
                tab.selectedHeroAppPath = targetPath
                Task {
                    await controller.initiateAppInstall(tabID: tab.id, appRelativePath: targetPath)
                }
            }
        }
    }

    private func appFooterBar(app: ArchiveAppBundleInfo) -> some View {
        let isInstalled = tab.lastInstalledAppURL != nil && !tab.isInstallingApp && tab.installConflictPrompt == nil
        let primaryTitle: String
        switch app.installComparison {
        case .notInstalled: primaryTitle = L("安装到应用程序")
        case .upgrade: primaryTitle = L("升级到应用程序")
        case .sameVersion: primaryTitle = L("重新安装")
        case .downgrade: primaryTitle = L("覆盖安装…")
        }

        return HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Button {
                        Task { await controller.trialRunApp(tabID: tab.id, appRelativePath: app.relativePath) }
                    } label: {
                        Label(L("直接试运行"), systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .nativeButtonHover()
                    .controlSize(.regular)

                    Button {
                        windowController.presentExtractFolderPanel(for: tab, entryPaths: [app.relativePath])
                    } label: {
                        Label(L("仅提取到…"), systemImage: "arrow.up.bin")
                    }
                    .buttonStyle(.bordered)
                    .nativeButtonHover()
                    .controlSize(.regular)

                    Button {
                        tab.appDetailSheet = app
                    } label: {
                        Label(L("查看签名与详情"), systemImage: "info.circle")
                    }
                    .buttonStyle(.bordered)
                    .nativeButtonHover()
                    .controlSize(.regular)
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await controller.trialRunApp(tabID: tab.id, appRelativePath: app.relativePath) }
                    } label: {
                        Label(L("直接试运行"), systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .nativeButtonHover()
                    .controlSize(.regular)

                    Button {
                        windowController.presentExtractFolderPanel(for: tab, entryPaths: [app.relativePath])
                    } label: {
                        Label(L("仅提取到…"), systemImage: "arrow.up.bin")
                    }
                    .buttonStyle(.bordered)
                    .nativeButtonHover()
                    .controlSize(.regular)

                    Button {
                        tab.appDetailSheet = app
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.bordered)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .help(L("查看签名与详情"))
                    .accessibilityLabel(L("查看签名与详情"))
                }
            }

            Spacer(minLength: 8)

            if isInstalled {
                Button {
                    Task { await controller.initiateAppInstall(tabID: tab.id, appRelativePath: app.relativePath) }
                } label: {
                    Label(L("重新安装"), systemImage: "arrow.down.app.fill")
                }
                .buttonStyle(.bordered)
                .nativeButtonHover()
                .controlSize(.regular)
                .disabled(tab.isInstallingApp)
            } else {
                Button {
                    Task { await controller.initiateAppInstall(tabID: tab.id, appRelativePath: app.relativePath) }
                } label: {
                    Label(primaryTitle, systemImage: "arrow.down.app.fill")
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .disabled(tab.isInstallingApp)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 44)
    }

    // MARK: - .pkg Installer Variant

    private func pkgStageBody(pkg: ArchivePkgItemInfo) -> some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(spacing: 14) {
            HStack(spacing: 12) {
                if let local = pkg.localPackageURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: local.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 48, height: 48)
                } else {
                    IconBadge(symbol: "cube.box.fill", tint: .orange, size: 48)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(pkg.fileName)
                        .font(.system(size: 14.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(ByteCountFormatter.string(fromByteCount: pkg.sizeBytes, countStyle: .file))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        statusPill(
                            L("安装器"),
                            fg: ArchiveContrastColor.warningText(colorScheme),
                            bg: Color.orange.opacity(isDark ? 0.22 : 0.12)
                        )
                    }
                    Text(L("需通过系统“安装器”按向导安装，不支持直接拖入应用程序"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
            .background(shape.fill(palette.nestedCardFill))
            .overlay(shape.strokeBorder(palette.cardBorderTop, lineWidth: 0.75))

            Button {
                Task { await controller.inspectPkgPayload(tabID: tab.id, pkgRelativePath: pkg.relativePath) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("安装内容预览"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(L("只读查看安装包内包含的文件路径清单。"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                    Text(L("查看完整清单"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ArchiveContrastColor.actionBlueText(colorScheme))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minWidth: 190, maxWidth: 250, minHeight: 88, alignment: .leading)
                .background(shape.fill(palette.nestedCardFill))
                .overlay(shape.strokeBorder(palette.cardBorderTop, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func pkgFooterBar(pkg: ArchivePkgItemInfo) -> some View {
        HStack(spacing: 8) {
            Button {
                windowController.presentExtractFolderPanel(for: tab, entryPaths: [pkg.relativePath])
            } label: {
                Label(L("仅提取到…"), systemImage: "arrow.up.bin")
            }
            .buttonStyle(.bordered)
            .nativeButtonHover()
            .controlSize(.regular)

            Button {
                Task { await controller.inspectPkgPayload(tabID: tab.id, pkgRelativePath: pkg.relativePath) }
            } label: {
                Label(L("查看安装清单"), systemImage: "list.bullet.rectangle")
            }
            .buttonStyle(.bordered)
            .nativeButtonHover()
            .controlSize(.regular)

            Spacer(minLength: 8)

            Button {
                Task { await controller.runPkgInstaller(tabID: tab.id, pkgRelativePath: pkg.relativePath) }
            } label: {
                Label(L("运行安装器"), systemImage: "play.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .nativeButtonHover()
            .controlSize(.regular)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 44)
    }

    // MARK: - Small Reusable Badges

    @ViewBuilder
    private func appSmallIcon(for app: ArchiveAppBundleInfo, size: CGFloat) -> some View {
        if let local = app.localBundleURL {
            Image(nsImage: NSWorkspace.shared.icon(forFile: local.path))
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            IconBadge(symbol: "app.fill", tint: .indigo, size: size)
        }
    }

    private func archBadge(_ arch: ArchiveAppArchitecture, isDark: Bool) -> some View {
        let fg: Color
        let bg: Color
        switch arch {
        case .appleSilicon:
            fg = ArchiveContrastColor.indigoText(colorScheme)
            bg = Color.indigo.opacity(isDark ? 0.22 : 0.12)
        case .universal:
            fg = ArchiveContrastColor.diskImageText(colorScheme)
            bg = Color.teal.opacity(isDark ? 0.22 : 0.12)
        case .intel, .unknown:
            fg = ArchiveContrastColor.neutralBadgeText(colorScheme)
            bg = palette.subSurfaceFill
        }
        return statusPill(arch.title, fg: fg, bg: bg)
    }

    @ViewBuilder
    private func signatureBadge(_ status: ArchiveAppSignatureStatus, isDark: Bool) -> some View {
        switch status {
        case .checking:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(L("校验签名…"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(ArchiveContrastColor.neutralBadgeText(colorScheme))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(palette.subSurfaceFill))
        case .signed(let team, _):
            statusPill(
                L("已签名"),
                fg: ArchiveContrastColor.successText(colorScheme),
                bg: Color.green.opacity(isDark ? 0.22 : 0.12),
                symbol: "checkmark.seal.fill"
            )
            .help(team ?? L("已签名"))
        case .adHocSigned:
            statusPill(
                L("临时签名（Ad-hoc）"),
                fg: ArchiveContrastColor.neutralBadgeText(colorScheme),
                bg: palette.subSurfaceFill,
                symbol: "shield.lefthalf.filled"
            )
        case .unsignedOrInvalid(let detail):
            if tab.isDiskImage {
                statusPill(
                    L("未签名"),
                    fg: ArchiveContrastColor.warningText(colorScheme),
                    bg: Color.orange.opacity(isDark ? 0.22 : 0.12),
                    symbol: "exclamationmark.shield.fill"
                )
                .help(detail)
            } else {
                statusPill(
                    L("解压后校验"),
                    fg: ArchiveContrastColor.neutralBadgeText(colorScheme),
                    bg: palette.subSurfaceFill,
                    symbol: "shield.lefthalf.filled"
                )
            }
        }
    }

    private func installComparisonPill(_ comparison: ArchiveAppInstallComparison, isDark: Bool) -> some View {
        switch comparison {
        case .notInstalled:
            return statusPill(
                L("未安装"),
                fg: ArchiveContrastColor.neutralBadgeText(colorScheme),
                bg: palette.subSurfaceFill
            )
        case .upgrade(let ver, _):
            return statusPill(
                String(format: L("可从 %@ 升级"), ver),
                fg: ArchiveContrastColor.actionBlueText(colorScheme),
                bg: Color.accentColor.opacity(isDark ? 0.22 : 0.12)
            )
        case .sameVersion:
            return statusPill(
                L("已装同版本"),
                fg: ArchiveContrastColor.successText(colorScheme),
                bg: Color.green.opacity(isDark ? 0.22 : 0.12)
            )
        case .downgrade(let ver, _):
            return statusPill(
                String(format: L("本机有新版 %@"), ver),
                fg: ArchiveContrastColor.warningText(colorScheme),
                bg: Color.orange.opacity(isDark ? 0.22 : 0.12)
            )
        }
    }

    private func comparisonDotColor(for comparison: ArchiveAppInstallComparison) -> Color? {
        switch comparison {
        case .notInstalled: return nil
        case .upgrade: return .blue
        case .sameVersion: return .green
        case .downgrade: return .orange
        }
    }

    private func statusPill(_ text: String, fg: Color, bg: Color, symbol: String? = nil) -> some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2)
        .background(Capsule().fill(bg))
    }
}

// MARK: - Double-Click .app Action Popover

struct ArchiveAppDoubleClickPopover: View {
    let node: ArchiveDisplayNode
    let isFromDiskImage: Bool
    let onInstall: () -> Void
    let onTryRun: () -> Void
    let onExtractOnly: () -> Void
    let onInspectInfo: () -> Void
    let onShowContents: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                if let url = node.localFileURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 24, height: 24)
                } else {
                    IconBadge(symbol: "app.fill", tint: .indigo, size: 24)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(ByteCountFormatter.string(fromByteCount: node.uncompressedSize, countStyle: .file))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider().padding(.vertical, 2)

            actionRow(
                title: L("安装到应用程序"),
                symbol: "arrow.down.app.fill",
                tint: ArchiveContrastColor.actionBlueText(colorScheme),
                subtitle: nil,
                action: onInstall
            )
            actionRow(
                title: L("直接试运行"),
                symbol: "play.fill",
                tint: .primary,
                subtitle: isFromDiskImage ? nil : L("解压到临时缓存后试运行"),
                action: onTryRun
            )
            actionRow(
                title: L("仅提取到…"),
                symbol: "arrow.up.bin",
                tint: .primary,
                subtitle: nil,
                action: onExtractOnly
            )
            actionRow(
                title: L("查看应用信息与签名"),
                symbol: "info.circle",
                tint: .primary,
                subtitle: nil,
                action: onInspectInfo
            )

            Divider().padding(.vertical, 2)

            actionRow(
                title: L("显示包内容"),
                symbol: "folder",
                tint: .secondary,
                subtitle: nil,
                action: onShowContents
            )
        }
        .padding(8)
        .frame(width: 248)
    }

    private func actionRow(
        title: String,
        symbol: String,
        tint: Color,
        subtitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5))
                    .foregroundStyle(tint)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - App Inspector & Signature Sheet

struct ArchiveAppInspectorSheet: View {
    let info: ArchiveAppBundleInfo
    let onClose: () -> Void
    let onInstall: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                if let local = info.localBundleURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: local.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 56, height: 56)
                } else {
                    IconBadge(symbol: "app.fill", tint: .indigo, size: 56)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.displayName)
                        .font(.system(size: 16, weight: .semibold))
                    if let bid = info.bundleIdentifier {
                        HStack(spacing: 6) {
                            Text(bid)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(bid, forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    HStack(spacing: 6) {
                        Text(info.architecture.title)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(ArchiveContrastColor.indigoText(colorScheme))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.indigo.opacity(colorScheme == .dark ? 0.22 : 0.12)))
                        Text(info.installComparison.badgeText)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(ArchiveContrastColor.neutralBadgeText(colorScheme))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(palette.subSurfaceFill))
                    }
                }
            }

            VStack(spacing: 0) {
                metaRow(label: L("版本"), value: info.versionSummary)
                Divider().overlay(palette.divider)
                metaRow(label: L("最低系统"), value: info.minimumSystemVersion.map { "macOS \($0)+" } ?? "—")
                Divider().overlay(palette.divider)
                metaRow(label: L("大小"), value: ByteCountFormatter.string(fromByteCount: info.sizeBytes, countStyle: .file))
                Divider().overlay(palette.divider)
                metaRow(label: L("来源路径"), value: info.relativePath)
            }
            .background(cardShape.fill(palette.nestedCardFill))
            .overlay(cardShape.strokeBorder(palette.divider, lineWidth: 0.5))

            VStack(alignment: .leading, spacing: 6) {
                metaRow(label: L("签名状态"), value: info.signatureStatus.badgeText)
                if case .signed(let team, let teamID) = info.signatureStatus, (team != nil || teamID != nil) {
                    Divider().overlay(palette.divider)
                    metaRow(label: L("开发团队"), value: [team, teamID].compactMap { $0 }.joined(separator: " · "))
                } else if case .unsignedOrInvalid(let detail) = info.signatureStatus, !detail.isEmpty {
                    Divider().overlay(palette.divider)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(ArchiveContrastColor.dangerText(colorScheme))
                        .lineLimit(2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
            }
            .background(cardShape.fill(palette.nestedCardFill))
            .overlay(cardShape.strokeBorder(palette.divider, lineWidth: 0.5))

            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(L("PrismKit 完整保留 macOS Gatekeeper 隔离属性，绝不静默剥离 com.apple.quarantine。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button(L("复制摘要")) {
                    let summary = """
                    \(info.displayName) (\(info.versionSummary))
                    Bundle ID: \(info.bundleIdentifier ?? "—")
                    Architecture: \(info.architecture.title)
                    Signature: \(info.signatureStatus.badgeText)
                    Path: \(info.relativePath)
                    """
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(summary, forType: .string)
                }
                .buttonStyle(.bordered)
                .nativeButtonHover()
                .controlSize(.regular)

                Spacer()

                Button(L("关闭"), action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)

                Button(L("安装到应用程序"), action: onInstall)
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func metaRow(label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - Conflict / Running / Fallback Permission Sheet

struct ArchiveAppInstallConflictSheet: View {
    let prompt: ArchiveAppInstallConflictPrompt
    let onResolve: (_ destinationDir: URL, _ resolution: ArchiveAppConflictResolution, _ quitIfRunning: Bool) -> Void
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconBadge(symbol: "exclamationmark.triangle.fill", tint: .orange, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle)
                        .font(.headline)
                    Text(headerSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if prompt.isDestinationNotWritable {
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.blue)
                    Text("~/Applications/\(prompt.appInfo.bundleFileName)")
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.nestedCardFill))
            } else if !prompt.isRunning {
                versionComparisonRow(palette: palette)
                Text(L("覆盖升级会先将旧应用移入废纸篓，再通过 ditto 完整写入新版本，可随时从废纸篓恢复。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()
                Button(L("取消"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)

                if prompt.isDestinationNotWritable {
                    Button(L("安装到 ~/Applications")) {
                        onResolve(userApps, .overwriteUpgrade, false)
                    }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                } else {
                    Button(L("保留两者")) {
                        onResolve(prompt.destinationDir, .keepBoth, false)
                    }
                    .buttonStyle(.bordered)
                    .nativeButtonHover()
                    .controlSize(.regular)

                    if prompt.isRunning {
                        Button(L("退出应用并继续")) {
                            onResolve(prompt.destinationDir, .overwriteUpgrade, true)
                        }
                        .buttonStyle(.borderedProminent)
                        .nativeButtonHover()
                        .controlSize(.regular)
                    } else if case .downgrade = prompt.comparison {
                        Button(L("仍要降级覆盖")) {
                            onResolve(prompt.destinationDir, .overwriteUpgrade, false)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .nativeButtonHover()
                        .controlSize(.regular)
                    } else {
                        Button(primaryOverwriteTitle) {
                            onResolve(prompt.destinationDir, .overwriteUpgrade, false)
                        }
                        .buttonStyle(.borderedProminent)
                        .nativeButtonHover()
                        .controlSize(.regular)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: prompt.isDestinationNotWritable ? 420 : 440)
    }

    private var headerTitle: String {
        if prompt.isDestinationNotWritable {
            return L("无法写入“应用程序”文件夹")
        }
        if prompt.isRunning {
            return String(format: L("“%@”正在运行"), prompt.appInfo.displayName)
        }
        switch prompt.comparison {
        case .upgrade: return L("发现已安装的旧版本")
        case .sameVersion: return L("检测到相同版本")
        case .downgrade: return L("目标位置存在更新版本")
        case .notInstalled: return L("检测到相同版本")
        }
    }

    private var headerSubtitle: String {
        if prompt.isDestinationNotWritable {
            return L("当前账户对 /Applications 没有写入权限，可改为安装到当前用户的“应用程序”文件夹（~/Applications），无需管理员密码。")
        }
        if prompt.isRunning {
            return L("覆盖安装前需要先退出正在运行的旧版本，以免文件被占用或状态异常。")
        }
        return prompt.existingURL?.path ?? "/Applications"
    }

    private var primaryOverwriteTitle: String {
        if case .upgrade = prompt.comparison {
            return L("覆盖升级")
        }
        return L("覆盖安装…")
    }

    private func versionComparisonRow(palette: SettingsPalette) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let installedVersion: String
        let isDowngrade: Bool
        switch prompt.comparison {
        case .upgrade(let v, _): installedVersion = v; isDowngrade = false
        case .sameVersion(let v, _): installedVersion = v; isDowngrade = false
        case .downgrade(let v, _): installedVersion = v; isDowngrade = true
        case .notInstalled: installedVersion = "—"; isDowngrade = false
        }

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("当前已安装"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("v\(installedVersion)")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(palette.nestedCardFill))

            Image(systemName: "arrow.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isDowngrade ? ArchiveContrastColor.warningText(colorScheme) : ArchiveContrastColor.successText(colorScheme))

            VStack(alignment: .leading, spacing: 3) {
                Text(L("准备安装"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("v\(prompt.appInfo.versionSummary)")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(palette.nestedCardFill))
        }
    }
}

// MARK: - SLA / EULA & .pkg Payload Sheets

struct ArchiveDMGSLASheet: View {
    let imageName: String
    let licenseText: String
    let onDisagree: () -> Void
    let onAgree: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconBadge(symbol: "doc.text.fill", tint: .teal, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("许可协议"))
                        .font(.headline)
                    Text(imageName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                Text(licenseText)
                    .font(.system(size: 12))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.nestedCardFill))

            HStack {
                Text(L("不同意许可协议将取消本次挂载"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("不同意"), action: onDisagree)
                    .keyboardShortcut(.cancelAction)
                    .nativeButtonHover()
                    .controlSize(.regular)
                Button(L("同意并挂载"), action: onAgree)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
            }
        }
        .padding(20)
        .frame(width: 540, height: 440)
    }
}

struct ArchivePkgPayloadSheet: View {
    let state: ArchivePkgPayloadSheetState
    @ObservedObject var stageState: ArchiveSoftwareStageUIState
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var filteredFiles: [String] {
        let q = stageState.pkgManifestSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return state.payloadFiles }
        return state.payloadFiles.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconBadge(symbol: "list.bullet.rectangle", tint: .orange, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("安装包文件清单"))
                        .font(.headline)
                    Text(state.packageName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                TextField(L("搜索包内文件…"), text: $stageState.pkgManifestSearch)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
            }

            if let error = state.errorMessage {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(ArchiveContrastColor.dangerText(colorScheme))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(filteredFiles.enumerated()), id: \.offset) { _, path in
                            Text(path)
                                .font(.system(size: 11.5, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.nestedCardFill))
            }

            HStack {
                Button(L("复制清单")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(filteredFiles.joined(separator: "\n"), forType: .string)
                }
                .buttonStyle(.bordered)
                .nativeButtonHover()
                .controlSize(.regular)

                Text(String(format: L("共 %ld 个文件项"), filteredFiles.count))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer()

                Button(L("关闭"), action: onClose)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
            }
        }
        .padding(20)
        .frame(width: 520, height: 420)
        .onDisappear { stageState.pkgManifestSearch = "" }
    }
}
