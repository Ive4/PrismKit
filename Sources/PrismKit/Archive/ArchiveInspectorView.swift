// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

enum ArchiveInspectorTab: String, CaseIterable, Identifiable {
    case details
    case packaging
    case drafts

    var id: Self { self }

    var title: String {
        switch self {
        case .details: L("详情 / 预览")
        case .packaging: L("打包参数")
        case .drafts: L("草稿")
        }
    }
}

@MainActor
final class ArchiveInlinePreviewLoader: ObservableObject {
    enum Content: Equatable {
        case idle
        case loading
        case image(NSImage)
        case text(String)
        case unavailable

        static func == (lhs: Content, rhs: Content) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle), (.loading, .loading), (.unavailable, .unavailable):
                return true
            case (.image(let a), .image(let b)):
                return a === b
            case (.text(let a), .text(let b)):
                return a == b
            default:
                return false
            }
        }
    }

    @Published var content: Content = .idle
    private var loadedKey: String?
    private var activeTask: Task<Void, Never>?

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "icns", "tiff", "tif", "bmp", "heic",
    ]
    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "swift", "js", "ts", "tsx", "jsx", "py", "go", "rs",
        "json", "yml", "yaml", "toml", "xml", "html", "css", "sh", "zsh", "bash",
        "c", "h", "m", "mm", "cpp", "hpp", "strings", "plist", "ini", "cfg", "log",
        "csv", "gitignore", "license", "makefile", "dockerfile",
    ]

    private enum RawPreview: Sendable {
        case imageData(Data)
        case text(String)
        case unavailable
    }

    private static let maxInlineImageBytes: Int64 = 25 * 1024 * 1024
    private static let maxInlineTextBytes: Int64 = 131_072

    func load(url: URL?, key: String) {
        if loadedKey == key { return }
        activeTask?.cancel()
        loadedKey = key
        guard let url else {
            content = .unavailable
            return
        }
        content = .loading
        let ext = url.pathExtension.lowercased()
        let baseName = url.lastPathComponent.lowercased()
        let isImage = Self.imageExtensions.contains(ext)
        let isText = Self.textExtensions.contains(ext) || baseName == "license" || baseName == "readme" || baseName == "makefile"
        guard isImage || isText else {
            content = .unavailable
            return
        }

        let maxImageBytes = Self.maxInlineImageBytes
        let maxTextBytes = Self.maxInlineTextBytes
        activeTask = Task { @MainActor [weak self] in
            let raw = await Task.detached(priority: .userInitiated) { () -> RawPreview in
                guard !Task.isCancelled else { return .unavailable }
                let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                if isImage {
                    guard fileSize > 0, fileSize <= maxImageBytes,
                          let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                        return .unavailable
                    }
                    return .imageData(data)
                } else {
                    guard fileSize <= maxTextBytes,
                          let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                          let text = String(data: data, encoding: .utf8) else {
                        return .unavailable
                    }
                    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(18)
                    let snippet = lines.joined(separator: "\n")
                    return snippet.isEmpty ? .unavailable : .text(snippet)
                }
            }.value
            guard !Task.isCancelled, let self, self.loadedKey == key else { return }
            switch raw {
            case .imageData(let data):
                self.content = NSImage(data: data).map(Content.image) ?? .unavailable
            case .text(let snippet):
                self.content = .text(snippet)
            case .unavailable:
                self.content = .unavailable
            }
        }
    }

    func reset() {
        activeTask?.cancel()
        loadedKey = nil
        content = .idle
    }
}

struct ArchiveInspectorView: View {
    @ObservedObject var tab: ArchiveTabSession
    @ObservedObject var controller: ArchiveController
    let windowController: ArchiveWindowController
    @Binding var activeTab: ArchiveInspectorTab
    let draftCount: Int
    let onAddFiles: () -> Void
    let onNewFolder: () -> Void
    let onClose: () -> Void

    @StateObject private var previewLoader = ArchiveInlinePreviewLoader()

    private var singleSelectedNode: ArchiveDisplayNode? {
        guard tab.selectedEntryPaths.count == 1,
              let path = tab.selectedEntryPaths.first
        else { return nil }
        if let node = tab.displayNodes.first(where: { $0.fullPath == path }) {
            return node
        }
        guard let entry = tab.effectiveEntries.first(where: { $0.path == path }) else { return nil }
        let kind: ArchiveNodeKind
        if entry.isSymlinkToApplications {
            kind = .applicationsSymlink
        } else if ArchiveAppBundleInspector.isAppBundlePath(entry.name) && entry.isDirectory {
            kind = .macAppBundle
        } else if ArchiveAppBundleInspector.isInstallerPackagePath(entry.name) {
            kind = .macInstallerPackage
        } else if entry.isDirectory {
            kind = .folder
        } else {
            kind = .file
        }
        return ArchiveDisplayNode(
            name: entry.name,
            fullPath: entry.path,
            isDirectory: entry.isDirectory,
            uncompressedSize: entry.uncompressedSize,
            compressedSize: entry.compressedSize,
            modifiedAt: entry.modifiedAt,
            isEncrypted: entry.isEncrypted,
            crc: entry.crc,
            method: entry.method,
            isStagedAddition: entry.isStagedAddition,
            isStagedRename: entry.isStagedRename,
            childCount: 0,
            nodeKind: kind,
            localFileURL: localURLForNode(path: entry.path)
        )
    }

    private func localURLForNode(path: String) -> URL? {
        if let addition = tab.draft.additions.first(where: { $0.targetPath == path }) {
            return addition.sourceURL
        }
        if let mount = tab.dmgMountHandle?.primaryMountPoint,
           let safe = ArchiveEngineBridge.sanitizeArchiveRelativePath(path) {
            return mount.appendingPathComponent(safe)
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            inspectorHeader
            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    switch activeTab {
                    case .details:
                        detailsContent
                    case .packaging:
                        packagingContent
                    case .drafts:
                        draftsContent
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(PrismColors.surfaceCard)
        .onChange(of: tab.selectedEntryPaths) {
            refreshPreview()
        }
        .onChange(of: activeTab) {
            if activeTab == .details {
                refreshPreview()
            }
        }
        .onAppear {
            refreshPreview()
        }
    }

    private func refreshPreview() {
        guard let node = singleSelectedNode, !node.isDirectory else {
            previewLoader.reset()
            return
        }
        let url = node.localFileURL ?? localURLForNode(path: node.fullPath)
        previewLoader.load(url: url, key: "\(tab.id.uuidString):\(node.fullPath):\(url?.path ?? "")")
    }

    // MARK: - Segmented Header

    private var inspectorHeader: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(ArchiveInspectorTab.allCases) { item in
                    let selected = activeTab == item
                    let title = item == .drafts && draftCount > 0
                        ? "\(item.title) (\(draftCount))"
                        : item.title
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            activeTab = item
                        }
                    } label: {
                        Text(title)
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? PrismColors.textPrimary : PrismColors.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                                    .fill(selected ? PrismColors.surfaceRaised : Color.clear)
                                    .shadow(color: selected ? Color.black.opacity(0.06) : .clear, radius: 1, y: 0.5)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                    .fill(PrismColors.fillSecondary)
            )

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(.prism(.quiet, size: .small, width: .square))
            .help(L("收起检查器"))
            .accessibilityLabel(L("收起检查器"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: - Tab 1: Details & Preview

    @ViewBuilder
    private var detailsContent: some View {
        if let node = singleSelectedNode {
            singleNodeDetail(node)
        } else {
            archiveSummaryDetail
        }
    }

    private func singleNodeDetail(_ node: ArchiveDisplayNode) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L("快速预览"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer()
                    PrismBadgePill(
                        text: nodeKindBadgeText(node.nodeKind),
                        textColor: PrismColors.statusNeutralText,
                        bgTint: PrismColors.statusNeutralText
                    )
                }

                Text(node.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)

                inlinePreviewBlock(for: node)
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 8) {
                Text(L("条目元数据"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)

                kvRow(L("路径"), node.fullPath, monospaced: true)
                if node.nodeKind != .applicationsSymlink {
                    kvRow(
                        L("原始大小"),
                        node.isDirectory && node.uncompressedSize <= 0
                            ? "—"
                            : ByteCountFormatter.string(fromByteCount: node.uncompressedSize, countStyle: .file),
                        numeric: true
                    )
                }
                if !tab.isDiskImage && !node.isDirectory && node.uncompressedSize > 0 {
                    kvRow(
                        L("压缩后"),
                        ByteCountFormatter.string(fromByteCount: node.compressedSize, countStyle: .file),
                        numeric: true
                    )
                    let pct = max(0, Int((1.0 - Double(node.compressedSize) / Double(node.uncompressedSize)) * 100.0))
                    kvRow(L("节省空间"), "\(pct)%", numeric: true)
                }
                kvRow(L("修改日期"), node.modifiedAt.map { Self.dateFormatter.string(from: $0) } ?? "—", numeric: true)
                kvRow(L("加密状态"), node.isEncrypted ? L("已加密") : L("未加密"))
                if let method = node.method, !method.isEmpty {
                    kvRow(L("压缩算法"), method, monospaced: true)
                }
                if let crc = node.crc, !crc.isEmpty {
                    kvRow("CRC32", crc, monospaced: true)
                }
            }

            HStack(spacing: 8) {
                if !node.isDirectory {
                    Button {
                        windowController.previewSelectedEntries(in: tab)
                    } label: {
                        Label("QuickLook", systemImage: "eye")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.prism(.secondary, size: .small, width: .fill))
                }
                if tab.archiveURL != nil {
                    Button {
                        windowController.presentExtractFolderPanel(for: tab, entryPaths: [node.fullPath])
                    } label: {
                        Label(L("单独提取"), systemImage: "arrow.up.bin")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.prism(.primary, size: .small, width: .fill))
                }
            }
        }
    }

    @ViewBuilder
    private func inlinePreviewBlock(for node: ArchiveDisplayNode) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        if node.nodeKind == .macAppBundle,
           let app = tab.detectedApps.first(where: { $0.relativePath == node.fullPath }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 9) {
                    if let local = app.localBundleURL {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: local.path))
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 34, height: 34)
                    } else {
                        RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                            .fill(PrismColors.surfaceRaised)
                            .frame(width: 34, height: 34)
                            .overlay {
                                Image(systemName: "app.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(PrismColors.textPrimary)
                            }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.displayName)
                            .font(PrismTypography.headline)
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                        Text("v\(app.versionSummary) · \(app.architecture.title)")
                            .font(PrismTypography.metadata.monospacedDigit())
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                }

                if case .signed(let team, _) = app.signatureStatus {
                    kvRow(L("签名团队"), team ?? L("已签名"))
                } else if case .adHocSigned = app.signatureStatus {
                    kvRow(L("签名状态"), L("临时签名（Ad-hoc）"))
                }

                HStack(spacing: 6) {
                    Button(L("安装应用")) {
                        Task { await controller.initiateAppInstall(tabID: tab.id, appRelativePath: app.relativePath) }
                    }
                    .buttonStyle(.prism(.primary, size: .small))
                    Button(L("签名详情")) {
                        tab.appDetailSheet = app
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(PrismColors.fillSecondary))
            .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
        } else {
            switch previewLoader.content {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("正在加载预览…"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 84)
                .background(shape.fill(PrismColors.fillSecondary))
                .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
            case .image(let img):
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 168)
                    .padding(10)
                    .background(shape.fill(PrismColors.fillSecondary))
                    .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
            case .text(let snippet):
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(verbatim: snippet)
                        .font(PrismTypography.monospaced(10.5))
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxWidth: .infinity, minHeight: 72, maxHeight: 180, alignment: .leading)
                .background(shape.fill(PrismColors.surfaceBase))
                .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
            case .idle, .unavailable:
                VStack(spacing: 6) {
                    Image(systemName: previewSymbol(for: node))
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(PrismColors.textSecondary)
                    Text(node.isDirectory
                         ? String(format: L("%ld 个子项"), node.childCount)
                         : ((node.localFileURL ?? localURLForNode(path: node.fullPath)) != nil ? L("此格式不支持内联预览") : L("按空格调用 QuickLook 预览")))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textTertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 20)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .background(shape.fill(PrismColors.fillSecondary))
                .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
            }
        }
    }

    private var archiveSummaryDetail: some View {
        let stats = tab.summaryStats
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        let savedRatio: Double = stats.uncompressed > 0
            ? max(0, 1.0 - Double(stats.compressed) / Double(stats.uncompressed))
            : 0
        let barRatio: Double = stats.uncompressed > 0
            ? min(1, max(0, Double(stats.compressed) / Double(stats.uncompressed)))
            : 0

        return VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L("归档摘要"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textSecondary)
                    Spacer()
                    PrismBadgePill(
                        text: tab.selectedFormat.displayName,
                        textColor: PrismColors.statusNeutralText,
                        bgTint: PrismColors.statusNeutralText
                    )
                }

                Text(tab.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)

                VStack(alignment: .leading, spacing: 8) {
                    if !tab.isDiskImage && stats.uncompressed > 0 {
                        HStack {
                            Text("\(ByteCountFormatter.string(fromByteCount: stats.uncompressed, countStyle: .file)) → \(ByteCountFormatter.string(fromByteCount: stats.compressed, countStyle: .file))")
                                .font(PrismTypography.numbers(11.5, weight: .semibold))
                                .foregroundStyle(PrismColors.textPrimary)
                            Spacer()
                            Text(String(format: L("省 %.1f%%"), savedRatio * 100.0))
                                .font(PrismTypography.numbers(11, weight: .semibold))
                                .foregroundStyle(PrismColors.statusSafeText)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(PrismColors.Chart.track)
                                Capsule().fill(PrismColors.actionPrimary)
                                    .frame(width: barRatio > 0 ? max(6, geo.size.width * barRatio) : 0)
                            }
                        }
                        .frame(height: 7)
                    } else if stats.uncompressed > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: stats.uncompressed, countStyle: .file))
                            .font(PrismTypography.numbers(12, weight: .semibold))
                            .foregroundStyle(PrismColors.textPrimary)
                    }

                    Text(String(format: L("%ld 文件 · %ld 目录 · %@", stats.fileCount, stats.folderCount, tab.isReadOnly ? L("只读浏览") : L("可读写"))))
                        .font(PrismTypography.metadata.monospacedDigit())
                        .foregroundStyle(PrismColors.textSecondary)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(PrismColors.fillSecondary))
                .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 8) {
                Text(L("安全校验"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)

                kvRow(L("路径防护"), L("Zip Slip 校验开启"))
                kvRow(
                    L("加密状态"),
                    !tab.password.isEmpty
                        ? "AES-256"
                        : (stats.hasEncrypted ? L("含加密条目") : L("未加密"))
                )
                if let summary = tab.lastTestSummary, !summary.isEmpty {
                    kvRow(L("校验结果"), summary)
                }

                if tab.archiveURL != nil {
                    Button {
                        Task { await controller.testTabArchive(id: tab.id) }
                    } label: {
                        Label(L("校验归档完整性"), systemImage: "checkmark.shield")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.prism(.secondary, size: .small, width: .fill))
                    .padding(.top, 2)
                }

                if tab.isReadOnly && tab.archiveURL != nil && !tab.isDiskImage {
                    Button {
                        if !ArchiveFormat.creatableFormats.contains(tab.selectedFormat) {
                            tab.selectedFormat = .zip
                        }
                        windowController.triggerSave(for: tab, forceSaveAs: true)
                    } label: {
                        Label(L("另存为"), systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.prism(.primary, size: .small, width: .fill))
                }
            }

            Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

            Text(L("单击文件可在此预览详情，双击文件夹进入下级，按空格调用系统 QuickLook。"))
                .font(PrismTypography.metadata)
                .foregroundStyle(PrismColors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Tab 2: Packaging Parameters

    private var packagingContent: some View {
        let trimmedSplit = tab.splitSize.trimmingCharacters(in: .whitespacesAndNewlines)
        let splitValid = trimmedSplit.isEmpty || trimmedSplit.range(of: #"^[1-9]\d*[kmgKMG]?$"#, options: .regularExpression) != nil

        return VStack(alignment: .leading, spacing: 14) {
            if tab.isReadOnly {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.statusCheckText)
                    Text(L("当前格式仅支持只读浏览，调整后可通过「另存为」转为可编辑归档。"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.statusCheckFill))
            }

            VStack(alignment: .leading, spacing: 7) {
                Text(L("目标格式"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)
                ArchiveFlowLayout(spacing: 5) {
                    ForEach(ArchiveFormat.creatableFormats) { fmt in
                        choicePill(title: fmt.displayName, selected: tab.selectedFormat == fmt) {
                            tab.selectedFormat = fmt
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                Text(L("压缩等级"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)
                ArchiveFlowLayout(spacing: 5) {
                    ForEach(ArchiveCompressionLevel.allCases) { level in
                        choicePill(title: level.title, selected: tab.compressionLevel == level) {
                            tab.compressionLevel = level
                        }
                    }
                }
            }

            if tab.selectedFormat.supportsSplitVolumes {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("分卷大小（如 100m / 1g）"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textSecondary)
                    TextField(L("留空表示不分卷"), text: $tab.splitSize)
                        .textFieldStyle(.roundedBorder)
                        .font(PrismTypography.monospaced(11.5))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(PrismColors.statusDangerText.opacity(splitValid ? 0 : 0.75), lineWidth: 1)
                        )
                    if !splitValid {
                        Text(L("分卷格式示例：100m 或 1g"))
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.statusDangerText)
                    }
                }
            }

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("排除 .DS_Store 与系统隐藏文件"))
                        .font(PrismTypography.callout.weight(.medium))
                        .foregroundStyle(PrismColors.textPrimary)
                    Text(L("自动跳过 .DS_Store、__MACOSX 与 AppleDouble 文件"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Toggle("", isOn: $tab.excludeSystemHiddenFiles)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            if tab.selectedFormat.supportsEncryption {
                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                VStack(alignment: .leading, spacing: 8) {
                    Text(L("加密保护（AES-256）"))
                        .font(PrismTypography.metadataEmphasis)
                        .foregroundStyle(PrismColors.textSecondary)

                    SecureField(L("留空表示不加密"), text: $tab.password)
                        .textFieldStyle(.roundedBorder)

                    if tab.selectedFormat.supportsHeaderEncryption {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("加密文件列表头 (-mhe)"))
                                    .font(PrismTypography.callout.weight(.medium))
                                    .foregroundStyle(PrismColors.textPrimary)
                                Text(tab.password.isEmpty
                                     ? L("需先填写上方归档密码才能启用文件名加密")
                                     : L("打开压缩包时隐藏内部文件名，仅输入正确密码后可见"))
                                    .font(PrismTypography.metadata)
                                    .foregroundStyle(PrismColors.textTertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 4)
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { !tab.password.isEmpty && tab.encryptHeaders },
                                    set: { tab.encryptHeaders = $0 }
                                )
                            )
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(tab.password.isEmpty)
                        }
                    }
                }
            }

            if tab.isReadOnly && tab.archiveURL != nil && !tab.isDiskImage {
                Button {
                    if !ArchiveFormat.creatableFormats.contains(tab.selectedFormat) {
                        tab.selectedFormat = .zip
                    }
                    windowController.triggerSave(for: tab, forceSaveAs: true)
                } label: {
                    Label(L("另存为"), systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.prism(.primary, size: .small, width: .fill))
            }
        }
        .disabled(tab.isReadOnly && tab.isDiskImage)
    }

    // MARK: - Tab 3: Drafts (Git-diff Style)

    private var draftsContent: some View {
        let sortedFolders = Array(tab.draft.virtualFolders).sorted()
        let sortedRenames = tab.draft.renames.sorted(by: { $0.key < $1.key })
        let sortedDeletions = Array(tab.draft.deletions).sorted()
        let hasParams = tab.parametersChangedFromInitial

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("草稿改动清单"))
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textSecondary)
                Spacer()
                Text(String(format: L("%ld 项"), draftCount))
                    .font(PrismTypography.metadata.monospacedDigit())
                    .foregroundStyle(PrismColors.textTertiary)
            }

            if !tab.isReadOnly {
                HStack(spacing: 8) {
                    Button(action: onAddFiles) {
                        Label(L("添加文件"), systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.prism(.secondary, size: .small, width: .fill))

                    Button(action: onNewFolder) {
                        Label(L("新建目录"), systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.prism(.secondary, size: .small, width: .fill))
                }
            }

            if !tab.hasUnsavedChanges {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 24))
                        .foregroundStyle(PrismColors.textTertiary)
                    Text(L("暂无待保存改动"))
                        .font(PrismTypography.callout.weight(.medium))
                        .foregroundStyle(PrismColors.textSecondary)
                    Text(L("对包内文件增删改或调整格式参数后会集中显示在这里"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textTertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 6) {
                    ForEach(tab.draft.additions) { item in
                        draftDiffRow(
                            sigil: "+",
                            fg: PrismColors.statusSafeText,
                            bg: PrismColors.statusSafeFill,
                            title: item.targetPath,
                            subtitle: item.isDirectory ? L("文件夹") : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file),
                            actionTitle: L("移除")
                        ) {
                            controller.stageDeletions([item.targetPath], tabID: tab.id)
                        }
                    }
                    ForEach(sortedFolders, id: \.self) { folder in
                        draftDiffRow(
                            sigil: "+",
                            fg: PrismColors.statusInfoText,
                            bg: PrismColors.statusInfoFill,
                            title: folder,
                            subtitle: L("新建文件夹"),
                            actionTitle: L("移除")
                        ) {
                            controller.stageDeletions([folder], tabID: tab.id)
                        }
                    }
                    ForEach(sortedRenames, id: \.key) { pair in
                        draftDiffRow(
                            sigil: "~",
                            fg: PrismColors.statusCheckText,
                            bg: PrismColors.statusCheckFill,
                            title: pair.value,
                            subtitle: String(format: L("原路径：%@"), pair.key),
                            actionTitle: L("还原")
                        ) {
                            controller.revertRename(originalPath: pair.key, tabID: tab.id)
                        }
                    }
                    ForEach(sortedDeletions, id: \.self) { path in
                        draftDiffRow(
                            sigil: "−",
                            fg: PrismColors.statusDangerText,
                            bg: PrismColors.statusDangerFill,
                            title: path,
                            subtitle: L("保存后将从归档中删除"),
                            actionTitle: L("还原")
                        ) {
                            controller.revertDeletion(path: path, tabID: tab.id)
                        }
                    }
                    if hasParams {
                        draftDiffRow(
                            sigil: "⚙",
                            fg: PrismColors.statusInfoText,
                            bg: PrismColors.statusInfoFill,
                            title: L("打包参数已调整"),
                            subtitle: "\(tab.selectedFormat.displayName) · \(tab.compressionLevel.title)",
                            actionTitle: L("重置")
                        ) {
                            controller.resetPackagingParameters(tabID: tab.id)
                        }
                    }
                }

                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)
                    .padding(.top, 4)

                HStack(spacing: 8) {
                    Button(L("放弃全部")) {
                        controller.discardDraftChanges(tabID: tab.id)
                    }
                    .buttonStyle(.prism(.secondary, size: .small, width: .fill))

                    Button(L("保存 ⌘S")) {
                        windowController.triggerSave(for: tab, forceSaveAs: false)
                    }
                    .buttonStyle(.prism(.primary, size: .small, width: .fill))
                }
            }
        }
    }

    // MARK: - Small Helpers

    private func kvRow(_ key: String, _ value: String, monospaced: Bool = false, numeric: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .font(PrismTypography.metadata)
                .foregroundStyle(PrismColors.textTertiary)
                .frame(width: 68, alignment: .leading)
            Text(value)
                .font(monospaced ? PrismTypography.monospaced(10.5) : (numeric ? PrismTypography.numbers(11.5, weight: .regular) : PrismTypography.metadata))
                .foregroundStyle(PrismColors.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func choicePill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? PrismColors.onActionPrimary : PrismColors.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                        .fill(selected ? PrismColors.actionPrimary : PrismColors.fillSecondary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                        .strokeBorder(selected ? PrismColors.actionPrimary : PrismColors.borderSubtle, lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
    }

    private func draftDiffRow(
        sigil: String,
        fg: Color,
        bg: Color,
        title: String,
        subtitle: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return HStack(spacing: 8) {
            Text(verbatim: sigil)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(fg)
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(bg))

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(PrismTypography.metadataEmphasis)
                    .foregroundStyle(PrismColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(PrismTypography.metadata)
                    .foregroundStyle(PrismColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            Button(actionTitle, action: action)
                .buttonStyle(.prism(.quiet, size: .small))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(shape.fill(PrismColors.fillSecondary))
        .overlay(shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5))
    }

    private func nodeKindBadgeText(_ kind: ArchiveNodeKind) -> String {
        switch kind {
        case .macAppBundle: return L("应用")
        case .macInstallerPackage: return L("安装器")
        case .applicationsSymlink: return L("系统替身")
        case .folder: return L("文件夹")
        case .file: return L("文件")
        }
    }

    private func previewSymbol(for node: ArchiveDisplayNode) -> String {
        switch node.nodeKind {
        case .macAppBundle: return "app.fill"
        case .macInstallerPackage: return "cube.box.fill"
        case .applicationsSymlink: return "folder.fill"
        case .folder: return "folder.fill"
        case .file:
            let ext = (node.name as NSString).pathExtension.lowercased()
            switch ext {
            case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg": return "photo"
            case "swift", "js", "ts", "py", "go", "rs", "json", "yml", "yaml": return "doc.text"
            case "zip", "7z", "rar", "tar", "gz", "xz": return "doc.zipper"
            case "pdf": return "doc.richtext"
            default: return "doc"
            }
        }
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}
