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
        let proposedWidth = proposal.width
        let maxWidth = proposedWidth ?? .greatestFiniteMagnitude
        let subProposal = ProposedViewSize(width: proposedWidth, height: nil)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let raw = subview.sizeThatFits(subProposal)
            let itemWidth = proposedWidth.map { min(raw.width, $0) } ?? raw.width
            if x > 0 && x + itemWidth > maxWidth + 0.5 {
                usedWidth = max(usedWidth, x - spacing)
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += itemWidth + spacing
            usedWidth = max(usedWidth, x - spacing)
            rowHeight = max(rowHeight, raw.height)
        }
        let finalWidth = proposedWidth.map { min(usedWidth, $0) } ?? usedWidth
        return CGSize(width: finalWidth, height: subviews.isEmpty ? 0 : y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = max(0, bounds.width)
        let subProposal = ProposedViewSize(width: maxWidth, height: nil)
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let raw = subview.sizeThatFits(subProposal)
            let placedSize = CGSize(width: min(raw.width, maxWidth), height: raw.height)
            if x > bounds.minX && x + placedSize.width > bounds.maxX + 0.5 {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(placedSize))
            x += placedSize.width + spacing
            rowHeight = max(rowHeight, placedSize.height)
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
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        if stageState.isStageCollapsed {
            collapsedBanner(shape: shape)
        } else {
            VStack(spacing: 0) {
                headerBar
                if allSoftwareIDs.count >= 2 {
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    multiSoftwareSwitcher
                }
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                if showingPackageVariant, let pkg = activePkg {
                    pkgStageBody(pkg: pkg)
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    pkgFooterBar(pkg: pkg)
                } else if let app = tab.activeHeroApp {
                    appStageBody(app: app)
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    appFooterBar(app: app)
                }
            }
            .background(shape.fill(PrismColors.surfaceCard))
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        }
    }

    private func collapsedBanner(shape: RoundedRectangle) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                .fill(PrismColors.fillSecondary)
                .frame(width: 22, height: 22)
                .overlay {
                    Image(systemName: tab.isDiskImage ? "opticaldiscdrive.fill" : "app.badge.checkmark")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                }
            Text(tab.activeHeroApp.map { String(format: L("检测到 macOS 应用 · %@"), $0.displayName) } ?? L("已检测到一个或多个 macOS 软件"))
                .font(PrismTypography.rowTitle)
                .foregroundStyle(PrismColors.textPrimary)
                .lineLimit(1)
            if let app = tab.activeHeroApp {
                installComparisonPill(app.installComparison)
            }
            Spacer()
            if let app = tab.activeHeroApp {
                Button(L("试运行")) {
                    Task { await controller.trialRunApp(tabID: tab.id, appRelativePath: app.relativePath) }
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }
            Button(L("展开安装")) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    stageState.isStageCollapsed = false
                }
            }
            .buttonStyle(.prism(.secondary, size: .small))
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(shape.fill(PrismColors.surfaceCard))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            if tab.isDiskImage {
                RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                    .fill(PrismColors.fillSecondary)
                    .frame(width: 22, height: 22)
                    .overlay {
                        Image(systemName: "opticaldiscdrive.fill")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                Text(tab.dmgMountHandle?.volumeName ?? tab.title)
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                statusPill(
                    L("静音只读挂载"),
                    fg: PrismColors.statusInfoText,
                    bg: PrismColors.statusInfoFill
                )
                if tab.hasApplicationsSymlink {
                    statusPill(
                        L("已折叠 Applications 替身"),
                        fg: PrismColors.statusNeutralText,
                        bg: PrismColors.statusNeutralFill
                    )
                }
                Spacer(minLength: 6)
                Button {
                    Task { await controller.openDMGInFinder(tabID: tab.id) }
                } label: {
                    Label(L("挂载打开"), systemImage: "arrow.up.forward.square")
                }
                .buttonStyle(.prism(.secondary, size: .small))

                Button {
                    Task { await controller.ejectDMG(tabID: tab.id, closeTab: true) }
                } label: {
                    Label(L("卸载"), systemImage: "eject.fill")
                }
                .buttonStyle(.prism(.secondary, size: .small))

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
                }
                .buttonStyle(.prism(.quiet, size: .small))
            } else {
                RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                    .fill(PrismColors.fillSecondary)
                    .frame(width: 22, height: 22)
                    .overlay {
                        Image(systemName: "app.badge.checkmark")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                    }
                Text(L("检测到 macOS 应用"))
                    .font(PrismTypography.headline)
                    .foregroundStyle(PrismColors.textPrimary)
                statusPill(
                    "\(tab.originalFormat.displayName)",
                    fg: PrismColors.statusNeutralText,
                    bg: PrismColors.statusNeutralFill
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
                }
                .buttonStyle(.prism(.quiet, size: .small))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 40)
    }

    private var multiSoftwareSwitcher: some View {
        HStack(spacing: 10) {
            Text(String(format: L("发现 %ld 个软件"), allSoftwareIDs.count))
                .font(PrismTypography.metadataEmphasis.monospacedDigit())
                .foregroundStyle(PrismColors.textSecondary)
                .fixedSize()

            ScrollView(.horizontal, showsIndicators: false) {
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
                                    .foregroundStyle(selected ? PrismColors.textPrimary : PrismColors.textSecondary)
                                    .lineLimit(1)
                                if let ver = app.shortVersion {
                                    Text(ver)
                                        .font(PrismTypography.metadata.monospacedDigit())
                                        .foregroundStyle(PrismColors.textTertiary)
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
                                    tint: PrismColors.surfaceRaised,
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
                                    .foregroundStyle(PrismColors.statusCheckText)
                                Text(pkg.fileName)
                                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? PrismColors.textPrimary : PrismColors.textSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .modifier(
                                SettingsGlassPillModifier(
                                    selected: selected,
                                    shape: Capsule(),
                                    tint: PrismColors.surfaceRaised,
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
                        .fill(PrismColors.fillSecondary)
                        .overlay(Capsule().strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(PrismColors.surfaceBase.opacity(0.6))
    }

    // MARK: - .app Three-Column Drag Stage

    private func appStageBody(app: ArchiveAppBundleInfo) -> some View {
        HStack(spacing: 12) {
            draggableAppTile(app: app)
            dragGuideArrows
            applicationsDropZone(app: app)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func draggableAppTile(app: ArchiveAppBundleInfo) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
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
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 11))
                        .foregroundStyle(PrismColors.textTertiary)
                }
                HStack(spacing: 6) {
                    Text("v\(app.versionSummary)")
                        .font(PrismTypography.metadata.monospacedDigit())
                        .foregroundStyle(PrismColors.textSecondary)
                        .lineLimit(1)
                    archBadge(app.architecture)
                }
                HStack(spacing: 6) {
                    signatureBadge(app.signatureStatus)
                        .onTapGesture { tab.appDetailSheet = app }
                    Text("·")
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(ByteCountFormatter.string(fromByteCount: app.sizeBytes, countStyle: .file))
                        .font(PrismTypography.metadata.monospacedDigit())
                        .foregroundStyle(PrismColors.textSecondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minWidth: 200, maxWidth: .infinity, minHeight: 74, alignment: .leading)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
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
        let tint = active ? PrismColors.textPrimary : PrismColors.textTertiary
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
                .foregroundStyle(active ? PrismColors.textPrimary : PrismColors.textSecondary)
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
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        let installedURL = tab.lastInstalledAppURL
        let hasConflict = tab.installConflictPrompt != nil
        let isInstalled = installedURL != nil && !tab.isInstallingApp && !hasConflict

        let bg: Color
        let borderColor: Color
        let lineWidth: CGFloat
        let dash: [CGFloat]
        if stageState.isAppDropTargeted {
            bg = PrismColors.statusInfoFill
            borderColor = PrismColors.actionPrimary
            lineWidth = 2
            dash = []
        } else if tab.isInstallingApp {
            bg = PrismColors.statusInfoFill
            borderColor = PrismColors.statusInfoText.opacity(0.45)
            lineWidth = 1
            dash = []
        } else if isInstalled {
            bg = PrismColors.statusSafeFill
            borderColor = PrismColors.statusSafeText.opacity(0.35)
            lineWidth = 1
            dash = []
        } else if hasConflict {
            bg = PrismColors.statusCheckFill
            borderColor = PrismColors.statusCheckText.opacity(0.42)
            lineWidth = 1.25
            dash = []
        } else {
            bg = PrismColors.fillSecondary
            borderColor = PrismColors.borderStrong
            lineWidth = 1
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
                        .foregroundStyle(PrismColors.statusInfoText)
                        .background(Circle().fill(PrismColors.surfaceCard).padding(-2))
                } else if isInstalled {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(PrismColors.statusSafeText)
                        .background(Circle().fill(PrismColors.surfaceCard).padding(-2))
                } else if hasConflict {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(PrismColors.statusCheckText)
                        .background(Circle().fill(PrismColors.surfaceCard).padding(-2))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                if tab.isInstallingApp {
                    Text(L("正在安全拷贝到应用程序…"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(PrismColors.statusInfoText)
                    ProgressView()
                        .controlSize(.small)
                } else if isInstalled, let targetURL = installedURL {
                    Text(L("已安装到应用程序"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(PrismColors.statusSafeText)
                    HStack(spacing: 6) {
                        Button(L("打开应用")) {
                            Task { try? await ArchiveAppBundleInspector.launchAppForTrial(at: targetURL) }
                        }
                        .buttonStyle(.prism(.primary, size: .small))

                        if tab.isDiskImage {
                            Button {
                                Task { await controller.trashSourceDMG(tabID: tab.id) }
                            } label: {
                                Label(L("删原 DMG"), systemImage: "trash")
                            }
                            .buttonStyle(.prism(.secondary, size: .small))
                            .help(L("将先卸载只读镜像卷，再把原 DMG 移入废纸篓"))
                        }

                        Button(L("访达")) {
                            NSWorkspace.shared.activateFileViewerSelecting([targetURL])
                        }
                        .buttonStyle(.prism(.quiet, size: .small))
                    }
                    if tab.isDiskImage {
                        Text(L("将先卸载只读镜像卷，再把原 DMG 移入废纸篓"))
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                } else if stageState.isAppDropTargeted {
                    Text(L("松开以安装到应用程序"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    Text("/Applications")
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                } else {
                    Text(L("应用程序"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    Text("/Applications")
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                    installComparisonPill(app.installComparison)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minWidth: 200, maxWidth: .infinity, minHeight: 74, alignment: .leading)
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
                        Label(L("试运行"), systemImage: "play.fill")
                    }
                    .buttonStyle(.prism(.secondary))

                    Button {
                        windowController.presentExtractFolderPanel(for: tab, entryPaths: [app.relativePath])
                    } label: {
                        Label(L("提取"), systemImage: "arrow.up.bin")
                    }
                    .buttonStyle(.prism(.secondary))

                    Button {
                        tab.appDetailSheet = app
                    } label: {
                        Label(L("签名详情"), systemImage: "info.circle")
                    }
                    .buttonStyle(.prism(.secondary))
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await controller.trialRunApp(tabID: tab.id, appRelativePath: app.relativePath) }
                    } label: {
                        Label(L("试运行"), systemImage: "play.fill")
                    }
                    .buttonStyle(.prism(.secondary))

                    Button {
                        windowController.presentExtractFolderPanel(for: tab, entryPaths: [app.relativePath])
                    } label: {
                        Label(L("提取"), systemImage: "arrow.up.bin")
                    }
                    .buttonStyle(.prism(.secondary))

                    Button {
                        tab.appDetailSheet = app
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.prism(.secondary, width: .square))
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
                .buttonStyle(.prism(.secondary))
                .disabled(tab.isInstallingApp)
            } else {
                Button {
                    Task { await controller.initiateAppInstall(tabID: tab.id, appRelativePath: app.relativePath) }
                } label: {
                    Label(primaryTitle, systemImage: "arrow.down.app.fill")
                }
                .buttonStyle(.prism(.primary))
                .disabled(tab.isInstallingApp)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 46)
    }

    // MARK: - .pkg Installer Variant

    private func pkgStageBody(pkg: ArchivePkgItemInfo) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return HStack(spacing: 14) {
            HStack(spacing: 12) {
                if let local = pkg.localPackageURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: local.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 48, height: 48)
                } else {
                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                        .fill(PrismColors.statusCheckFill)
                        .frame(width: 48, height: 48)
                        .overlay {
                            Image(systemName: "cube.box.fill")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(PrismColors.statusCheckText)
                        }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(pkg.fileName)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(ByteCountFormatter.string(fromByteCount: pkg.sizeBytes, countStyle: .file))
                            .font(PrismTypography.metadata.monospacedDigit())
                            .foregroundStyle(PrismColors.textSecondary)
                        statusPill(
                            L("安装器"),
                            fg: PrismColors.statusCheckText,
                            bg: PrismColors.statusCheckFill
                        )
                    }
                    Text(L("需通过系统“安装器”按向导安装，不支持直接拖入应用程序"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
            .background(shape.fill(PrismColors.fillSecondary))
            .overlay(
                shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )

            Button {
                Task { await controller.inspectPkgPayload(tabID: tab.id, pkgRelativePath: pkg.relativePath) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("安装内容预览"))
                        .font(PrismTypography.rowTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(L("只读查看安装包内包含的文件路径清单。"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                        .multilineTextAlignment(.leading)
                    Text(L("查看完整清单"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.statusInfoText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minWidth: 190, maxWidth: 250, minHeight: 88, alignment: .leading)
                .background(shape.fill(PrismColors.fillSecondary))
                .overlay(
                    shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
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
                Label(L("提取"), systemImage: "arrow.up.bin")
            }
            .buttonStyle(.prism(.secondary))

            Button {
                Task { await controller.inspectPkgPayload(tabID: tab.id, pkgRelativePath: pkg.relativePath) }
            } label: {
                Label(L("安装清单"), systemImage: "list.bullet.rectangle")
            }
            .buttonStyle(.prism(.secondary))

            Spacer(minLength: 8)

            Button {
                Task { await controller.runPkgInstaller(tabID: tab.id, pkgRelativePath: pkg.relativePath) }
            } label: {
                Label(L("运行安装"), systemImage: "play.circle.fill")
            }
            .buttonStyle(.prism(.primary))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 46)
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
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(PrismColors.surfaceRaised)
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                )
                .overlay {
                    Image(systemName: "app.fill")
                        .font(.system(size: size * 0.52, weight: .medium))
                        .foregroundStyle(PrismColors.textPrimary)
                }
        }
    }

    private func archBadge(_ arch: ArchiveAppArchitecture) -> some View {
        let fg: Color
        let bg: Color
        switch arch {
        case .appleSilicon, .universal:
            fg = PrismColors.statusInfoText
            bg = PrismColors.statusInfoFill
        case .intel, .unknown:
            fg = PrismColors.statusNeutralText
            bg = PrismColors.statusNeutralFill
        }
        return statusPill(arch.title, fg: fg, bg: bg)
    }

    @ViewBuilder
    private func signatureBadge(_ status: ArchiveAppSignatureStatus) -> some View {
        switch status {
        case .checking:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(L("校验签名…"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.statusNeutralText)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(PrismColors.statusNeutralFill))
        case .signed(let team, _):
            statusPill(
                L("已签名"),
                fg: PrismColors.statusSafeText,
                bg: PrismColors.statusSafeFill,
                symbol: "checkmark.seal.fill"
            )
            .help(team ?? L("已签名"))
        case .adHocSigned:
            statusPill(
                L("临时签名（Ad-hoc）"),
                fg: PrismColors.statusNeutralText,
                bg: PrismColors.statusNeutralFill,
                symbol: "shield.lefthalf.filled"
            )
        case .unsignedOrInvalid(let detail):
            if tab.isDiskImage {
                statusPill(
                    L("未签名"),
                    fg: PrismColors.statusCheckText,
                    bg: PrismColors.statusCheckFill,
                    symbol: "exclamationmark.shield.fill"
                )
                .help(detail)
            } else {
                statusPill(
                    L("解压后校验"),
                    fg: PrismColors.statusNeutralText,
                    bg: PrismColors.statusNeutralFill,
                    symbol: "shield.lefthalf.filled"
                )
            }
        }
    }

    private func installComparisonPill(_ comparison: ArchiveAppInstallComparison) -> some View {
        switch comparison {
        case .notInstalled:
            return statusPill(
                L("未安装"),
                fg: PrismColors.statusNeutralText,
                bg: PrismColors.statusNeutralFill
            )
        case .upgrade(let ver, _):
            return statusPill(
                String(format: L("可从 %@ 升级"), ver),
                fg: PrismColors.statusInfoText,
                bg: PrismColors.statusInfoFill
            )
        case .sameVersion:
            return statusPill(
                L("已装同版本"),
                fg: PrismColors.statusSafeText,
                bg: PrismColors.statusSafeFill
            )
        case .downgrade(let ver, _):
            return statusPill(
                String(format: L("本机有新版 %@"), ver),
                fg: PrismColors.statusCheckText,
                bg: PrismColors.statusCheckFill
            )
        }
    }

    private func comparisonDotColor(for comparison: ArchiveAppInstallComparison) -> Color? {
        switch comparison {
        case .notInstalled: return nil
        case .upgrade: return PrismColors.statusInfoText
        case .sameVersion: return PrismColors.statusSafeText
        case .downgrade: return PrismColors.statusCheckText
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
        .background(RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous).fill(bg))
        .overlay(
            RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                .strokeBorder(fg.opacity(0.22), lineWidth: 0.5)
                .allowsHitTesting(false)
        )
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

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                if let url = node.localFileURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 24, height: 24)
                } else {
                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                        .fill(PrismColors.fillSecondary)
                        .frame(width: 24, height: 24)
                        .overlay {
                            Image(systemName: "app.fill")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(PrismColors.textPrimary)
                        }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name)
                        .font(PrismTypography.headline)
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                    Text(ByteCountFormatter.string(fromByteCount: node.uncompressedSize, countStyle: .file))
                        .font(PrismTypography.metadata.monospacedDigit())
                        .foregroundStyle(PrismColors.textSecondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5).padding(.vertical, 2)

            actionRow(
                title: L("安装到应用程序"),
                symbol: "arrow.down.app.fill",
                tint: PrismColors.statusInfoText,
                subtitle: nil,
                action: onInstall
            )
            actionRow(
                title: L("直接试运行"),
                symbol: "play.fill",
                tint: PrismColors.textPrimary,
                subtitle: isFromDiskImage ? nil : L("解压到临时缓存后试运行"),
                action: onTryRun
            )
            actionRow(
                title: L("仅提取到…"),
                symbol: "arrow.up.bin",
                tint: PrismColors.textPrimary,
                subtitle: nil,
                action: onExtractOnly
            )
            actionRow(
                title: L("查看应用信息与签名"),
                symbol: "info.circle",
                tint: PrismColors.textPrimary,
                subtitle: nil,
                action: onInspectInfo
            )

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5).padding(.vertical, 2)

            actionRow(
                title: L("显示包内容"),
                symbol: "folder",
                tint: PrismColors.textSecondary,
                subtitle: nil,
                action: onShowContents
            )
        }
        .padding(8)
        .frame(width: 248)
        .background(PrismColors.surfaceRaised)
    }

    private func actionRow(
        title: String,
        symbol: String,
        tint: Color,
        subtitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HoverReader { hovering in
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .font(.system(size: 12.5))
                        .foregroundStyle(tint)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                        if let subtitle {
                            Text(subtitle)
                                .font(PrismTypography.metadata)
                                .foregroundStyle(PrismColors.textSecondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                        .fill(hovering ? PrismColors.surfaceCardHover : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous))
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - App Inspector & Signature Sheet

struct ArchiveAppInspectorSheet: View {
    let info: ArchiveAppBundleInfo
    let onClose: () -> Void
    let onInstall: () -> Void

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)

        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                if let local = info.localBundleURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: local.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 56, height: 56)
                } else {
                    RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                        .fill(PrismColors.fillSecondary)
                        .frame(width: 56, height: 56)
                        .overlay(
                            RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
                                .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                        )
                        .overlay {
                            Image(systemName: "app.fill")
                                .font(.system(size: 26, weight: .medium))
                                .foregroundStyle(PrismColors.textPrimary)
                        }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.displayName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(PrismColors.textPrimary)
                    if let bid = info.bundleIdentifier {
                        HStack(spacing: 6) {
                            Text(bid)
                                .font(PrismTypography.metadata)
                                .foregroundStyle(PrismColors.textSecondary)
                                .textSelection(.enabled)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(bid, forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(PrismColors.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    HStack(spacing: 6) {
                        PrismBadgePill(
                            text: info.architecture.title,
                            textColor: PrismColors.statusInfoText,
                            bgTint: PrismColors.statusInfoText
                        )
                        PrismBadgePill(
                            text: info.installComparison.badgeText,
                            textColor: PrismColors.statusNeutralText,
                            bgTint: PrismColors.statusNeutralText
                        )
                    }
                }
            }

            VStack(spacing: 0) {
                metaRow(label: L("版本"), value: info.versionSummary)
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                metaRow(label: L("最低系统"), value: info.minimumSystemVersion.map { "macOS \($0)+" } ?? "—")
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                metaRow(label: L("大小"), value: ByteCountFormatter.string(fromByteCount: info.sizeBytes, countStyle: .file))
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                metaRow(label: L("来源路径"), value: info.relativePath)
            }
            .background(cardShape.fill(PrismColors.surfaceCard))
            .overlay(cardShape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))

            VStack(alignment: .leading, spacing: 0) {
                metaRow(label: L("签名状态"), value: info.signatureStatus.badgeText)
                if case .signed(let team, let teamID) = info.signatureStatus, (team != nil || teamID != nil) {
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    metaRow(label: L("开发团队"), value: [team, teamID].compactMap { $0 }.joined(separator: " · "))
                } else if case .unsignedOrInvalid(let detail) = info.signatureStatus, !detail.isEmpty {
                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    Text(detail)
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.statusDangerText)
                        .lineLimit(2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
            }
            .background(cardShape.fill(PrismColors.surfaceCard))
            .overlay(cardShape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))

            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(PrismColors.textTertiary)
                Text(L("PrismKit 完整保留 macOS Gatekeeper 隔离属性，绝不静默剥离 com.apple.quarantine。"))
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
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
                .buttonStyle(.prism(.secondary))

                Spacer()

                Button(L("关闭"), action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.prism(.secondary))

                Button(L("安装应用"), action: onInstall)
                    .buttonStyle(.prism(.primary))
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(PrismColors.surfaceBase)
    }

    private func metaRow(label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(PrismTypography.callout)
                .foregroundStyle(PrismColors.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(PrismTypography.callout.weight(.medium).monospacedDigit())
                .foregroundStyle(PrismColors.textPrimary)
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

    var body: some View {
        let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    .fill(PrismColors.statusCheckFill)
                    .frame(width: 34, height: 34)
                    .overlay {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(PrismColors.statusCheckText)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle)
                        .font(PrismTypography.sectionTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(headerSubtitle)
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if prompt.isDestinationNotWritable {
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(PrismColors.textSecondary)
                    Text("~/Applications/\(prompt.appInfo.bundleFileName)")
                        .font(PrismTypography.monospaced(12))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceCard))
                .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
            } else if !prompt.isRunning {
                versionComparisonRow
                Text(L("覆盖升级会先将旧应用移入废纸篓，再通过 ditto 完整写入新版本，可随时从废纸篓恢复。"))
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()
                Button(L("取消"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.prism(.secondary))

                if prompt.isDestinationNotWritable {
                    Button(L("装用户区")) {
                        onResolve(userApps, .overwriteUpgrade, false)
                    }
                    .buttonStyle(.prism(.primary))
                } else {
                    Button(L("保留两者")) {
                        onResolve(prompt.destinationDir, .keepBoth, false)
                    }
                    .buttonStyle(.prism(.secondary))

                    if prompt.isRunning {
                        Button(L("退并继续")) {
                            onResolve(prompt.destinationDir, .overwriteUpgrade, true)
                        }
                        .buttonStyle(.prism(.primary))
                    } else if case .downgrade = prompt.comparison {
                        Button(L("降级覆盖")) {
                            onResolve(prompt.destinationDir, .overwriteUpgrade, false)
                        }
                        .buttonStyle(.prism(.destructive))
                    } else {
                        Button(primaryOverwriteTitle) {
                            onResolve(prompt.destinationDir, .overwriteUpgrade, false)
                        }
                        .buttonStyle(.prism(.primary))
                    }
                }
            }
        }
        .padding(20)
        .frame(width: prompt.isDestinationNotWritable ? 420 : 440)
        .background(PrismColors.surfaceBase)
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

    private var versionComparisonRow: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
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
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                Text("v\(installedVersion)")
                    .font(PrismTypography.numbers(13, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(PrismColors.surfaceCard))
            .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))

            Image(systemName: "arrow.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isDowngrade ? PrismColors.statusCheckText : PrismColors.statusSafeText)

            VStack(alignment: .leading, spacing: 3) {
                Text(L("准备安装"))
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                Text("v\(prompt.appInfo.versionSummary)")
                    .font(PrismTypography.numbers(13, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(PrismColors.surfaceCard))
            .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
        }
    }
}

// MARK: - SLA / EULA & .pkg Payload Sheets

struct ArchiveDMGSLASheet: View {
    let imageName: String
    let licenseText: String
    let onDisagree: () -> Void
    let onAgree: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    .fill(PrismColors.fillSecondary)
                    .frame(width: 32, height: 32)
                    .overlay {
                        Image(systemName: "doc.text.fill")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(PrismColors.textPrimary)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("许可协议"))
                        .font(PrismTypography.sectionTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(imageName)
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                }
            }

            ScrollView {
                Text(licenseText)
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceCard))
            .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))

            HStack(spacing: 8) {
                Text(L("不同意许可协议将取消本次挂载"))
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                Spacer()
                Button(L("不同意"), action: onDisagree)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.prism(.secondary))
                Button(L("同意挂载"), action: onAgree)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.prism(.primary))
            }
        }
        .padding(20)
        .frame(width: 540, height: 440)
        .background(PrismColors.surfaceBase)
    }
}

struct ArchivePkgPayloadSheet: View {
    let state: ArchivePkgPayloadSheetState
    @ObservedObject var stageState: ArchiveSoftwareStageUIState
    let onClose: () -> Void

    private var filteredFiles: [String] {
        let q = stageState.pkgManifestSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return state.payloadFiles }
        return state.payloadFiles.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    .fill(PrismColors.statusCheckFill)
                    .frame(width: 32, height: 32)
                    .overlay {
                        Image(systemName: "list.bullet.rectangle")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(PrismColors.statusCheckText)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("安装包文件清单"))
                        .font(PrismTypography.sectionTitle)
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(state.packageName)
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textSecondary)
                }
                Spacer()
                PrismSearchField(text: $stageState.pkgManifestSearch, placeholder: L("搜索包内文件…"))
                    .frame(width: 190)
            }

            if let error = state.errorMessage {
                Text(error)
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.statusDangerText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(filteredFiles.enumerated()), id: \.offset) { _, path in
                            Text(path)
                                .font(PrismTypography.monospaced())
                                .foregroundStyle(PrismColors.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                }
                .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.surfaceCard))
                .overlay(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
            }

            HStack(spacing: 8) {
                Button(L("复制清单")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(filteredFiles.joined(separator: "\n"), forType: .string)
                }
                .buttonStyle(.prism(.secondary))

                Text(String(format: L("共 %ld 个文件项"), filteredFiles.count))
                    .font(PrismTypography.metadata.monospacedDigit())
                    .foregroundStyle(PrismColors.textSecondary)

                Spacer()

                Button(L("关闭"), action: onClose)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.prism(.primary))
            }
        }
        .padding(20)
        .frame(width: 520, height: 420)
        .background(PrismColors.surfaceBase)
        .onDisappear { stageState.pkgManifestSearch = "" }
    }
}
