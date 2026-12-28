// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DownloadQuickAddState: ObservableObject {
    @Published var urlsText = ""
    @Published var selectedTorrentFiles: [URL] = []
    @Published var customDirectory: URL?
    @Published var customFilename = ""
    @Published var connectionsChoice = 0 // 0 = default, else explicit
    @Published var detectedClipboardURL: String?
    @Published var expectedSHA256 = ""
    @Published var customHeadersText = ""
    @Published var showOptionsDrawer = false

    var parsedHTTPURLs: [URL] {
        DownloadWorkbenchController.parseSupportedInputs(from: urlsText, allowMagnet: true).httpURLs
    }

    var parsedMagnetURLs: [URL] {
        DownloadWorkbenchController.parseSupportedInputs(from: urlsText, allowMagnet: true).magnetURLs
    }

    var parsedHeaders: [String: String] {
        DownloadWorkbenchController.parseCustomHeaders(from: customHeadersText)
    }

    var hasMagnetOrTorrent: Bool {
        !parsedMagnetURLs.isEmpty || !selectedTorrentFiles.isEmpty
    }

    var totalItemCount: Int {
        parsedHTTPURLs.count + parsedMagnetURLs.count + selectedTorrentFiles.count
    }

    var hasCustomOptions: Bool {
        customDirectory != nil
            || !customFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || connectionsChoice > 0
            || !expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !customHeadersText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !selectedTorrentFiles.isEmpty
    }

    var isExpectedSHAInvalid: Bool {
        let trimmed = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, parsedHTTPURLs.count == 1 else { return false }
        return DownloadEngineService.normalizedSHA256(trimmed) == nil
    }

    var hasNonEmptyInvalidLines: Bool {
        let lines = urlsText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return false }
        return lines.contains { line in
            if DownloadRedactor.isMagnetURI(line) { return false }
            guard let url = URL(string: line),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  url.host != nil else {
                return true
            }
            return false
        }
    }

    func prefillURLs(_ urls: [String], expandOptions: Bool = false) {
        urlsText = urls.joined(separator: "\n")
        if expandOptions || urls.count > 1 {
            showOptionsDrawer = true
        }
    }

    func resetAfterSubmit() {
        urlsText = ""
        selectedTorrentFiles = []
        customFilename = ""
        expectedSHA256 = ""
        customHeadersText = ""
        showOptionsDrawer = false
    }
}

struct DownloadQuickAddBar: View {
    @ObservedObject var controller: DownloadWorkbenchController
    @ObservedObject var state: DownloadQuickAddState
    var urlFieldFocus: FocusState<Bool>.Binding
    let onOpenSettings: () -> Void

    private var config: DownloadConfig {
        controller.engine.currentConfig()
    }

    private var defaultDirectory: URL {
        config.resolvedDirectoryURL
    }

    private var effectiveDirectory: URL {
        state.customDirectory ?? defaultDirectory
    }

    private var hasAria2: Bool {
        controller.detectedBinary != nil
    }

    private var needsMagnetEnable: Bool {
        state.hasMagnetOrTorrent && !config.enableMagnetBT
    }

    private var needsAria2ForBT: Bool {
        state.hasMagnetOrTorrent && !hasAria2
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        let httpURLs = state.parsedHTTPURLs
        let magnetURLs = state.parsedMagnetURLs
        let totalCount = state.totalItemCount
        let canSubmit = totalCount > 0 && !state.isExpectedSHAInvalid && !needsAria2ForBT

        VStack(alignment: .leading, spacing: 8) {
            // Primary compact single-row command bar
            HStack(spacing: 7) {
                HStack(spacing: 7) {
                    Image(systemName: "link")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PrismColors.textTertiary)

                    TextField(L("粘贴 HTTP(S) / Magnet 链接，回车立即下载…"), text: $state.urlsText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(PrismTypography.callout)
                        .foregroundStyle(PrismColors.textPrimary)
                        .lineLimit(1...4)
                        .focused(urlFieldFocus)
                        .onKeyPress(keys: [.return], phases: .down) { press in
                            if press.modifiers.contains(.shift) {
                                return .ignored
                            }
                            if canSubmit {
                                submitDownloads(httpURLs: httpURLs, magnetURLs: magnetURLs)
                            }
                            return .handled
                        }

                    if !state.urlsText.isEmpty {
                        Button {
                            state.urlsText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(PrismColors.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("清空"))
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .frame(minHeight: 30)
                .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(PrismColors.fillSecondary))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(
                        urlFieldFocus.wrappedValue ? PrismColors.actionPrimary : PrismColors.borderSubtle,
                        lineWidth: 1
                    )
                )

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        state.showOptionsDrawer.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(state.showOptionsDrawer ? L("选项 ▴") : L("选项 ▾"))
                    }
                }
                .buttonStyle(.prism(state.showOptionsDrawer || state.hasCustomOptions ? .secondary : .quiet, size: .small))

                Button {
                    submitDownloads(httpURLs: httpURLs, magnetURLs: magnetURLs)
                } label: {
                    Label(totalCount > 1 ? L("下载 (%ld)", totalCount) : L("下载"), systemImage: "arrow.down")
                }
                .buttonStyle(.prism(.primary))
                .disabled(!canSubmit)
            }

            // Clipboard suggestion chip
            if let clip = state.detectedClipboardURL, !state.urlsText.contains(clip) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PrismColors.statusInfoText)
                    Text(String(format: L("剪贴板：%@"), clipboardDisplayName(for: clip)))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.statusInfoText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button(L("一键填入")) {
                        if state.urlsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            state.urlsText = clip
                        } else {
                            state.urlsText += "\n\(clip)"
                        }
                        urlFieldFocus.wrappedValue = true
                    }
                    .buttonStyle(.prism(.secondary, size: .small))

                    Button {
                        state.detectedClipboardURL = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(PrismColors.statusInfoText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("关闭"))
                }
                .padding(.leading, 9)
                .padding(.trailing, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(PrismColors.statusInfoFill))
            }

            // Inline validation / Magnet / aria2 missing notice
            if state.hasNonEmptyInvalidLines {
                inlineNotice(
                    symbol: "exclamationmark.circle.fill",
                    tint: PrismColors.statusDangerText,
                    bg: PrismColors.statusDangerFill,
                    text: L("包含无效链接，仅支持 http://、https:// 或 magnet:? 地址。")
                )
            } else if needsAria2ForBT {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.statusCheckText)
                    Text(L("Magnet / BitTorrent 下载需先在设置中配置加速组件。"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.statusCheckText)
                    Spacer(minLength: 4)
                    Button(L("前往设置")) {
                        onOpenSettings()
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.statusCheckFill))
            } else if needsMagnetEnable {
                HStack(spacing: 8) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 11.5))
                        .foregroundStyle(PrismColors.statusInfoText)
                    Text(L("当前尚未开启 Magnet / BitTorrent 支持。"))
                        .font(PrismTypography.metadata)
                        .foregroundStyle(PrismColors.textPrimary)
                    Spacer(minLength: 4)
                    Button(L("开启支持")) {
                        var cfg = ConfigStore.shared.config
                        cfg.downloads.enableMagnetBT = true
                        ConfigStore.shared.config = cfg
                        controller.applyConfig(cfg.downloads)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(PrismColors.statusInfoFill))
            }

            // Selected .torrent chips when options drawer is collapsed
            if !state.showOptionsDrawer && !state.selectedTorrentFiles.isEmpty {
                torrentChipsRow
            }

            // Expandable inline options drawer
            if state.showOptionsDrawer {
                Rectangle()
                    .fill(PrismColors.borderSubtle)
                    .frame(height: 0.5)

                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("保存目录"))
                                .font(PrismTypography.metadataEmphasis)
                                .foregroundStyle(PrismColors.textSecondary)
                            HStack(spacing: 6) {
                                Text(abbreviateHome(effectiveDirectory.path))
                                    .font(PrismTypography.monospaced(11))
                                    .foregroundStyle(PrismColors.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .frame(height: 26)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(PrismColors.fillSecondary))
                                Button(L("更改")) {
                                    chooseDirectory()
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                            }
                        }
                        .frame(maxWidth: .infinity)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("文件名"))
                                .font(PrismTypography.metadataEmphasis)
                                .foregroundStyle(PrismColors.textSecondary)
                            TextField(L("留空则自动使用远程文件名"), text: $state.customFilename)
                                .textFieldStyle(.roundedBorder)
                                .font(PrismTypography.callout)
                                .disabled(httpURLs.count > 1 || state.hasMagnetOrTorrent)
                        }
                        .frame(maxWidth: .infinity)
                    }

                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("并发分片"))
                                .font(PrismTypography.metadataEmphasis)
                                .foregroundStyle(PrismColors.textSecondary)
                            HStack(spacing: 5) {
                                connPill(label: L("默认 %ld", config.maxConnectionsPerServer), value: 0)
                                connPill(label: "4", value: 4)
                                connPill(label: "8", value: 8)
                                connPill(label: "16", value: 16)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("期望 SHA-256（可选，下载完成后自动校验）"))
                                .font(PrismTypography.metadataEmphasis)
                                .foregroundStyle(PrismColors.textSecondary)
                            TextField("sha256:...", text: $state.expectedSHA256)
                                .textFieldStyle(.roundedBorder)
                                .font(PrismTypography.monospaced(11))
                            if state.isExpectedSHAInvalid {
                                Text(L("请输入 64 位十六进制 SHA-256 摘要（可带 sha256: 前缀）。"))
                                    .font(PrismTypography.metadata)
                                    .foregroundStyle(PrismColors.statusDangerText)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }

                    HStack(spacing: 8) {
                        TextField(L("自定义 HTTP 请求头（如 Authorization: Bearer ...，仅保留在内存）"), text: $state.customHeadersText)
                            .textFieldStyle(.roundedBorder)
                            .font(PrismTypography.monospaced(11))

                        Button(L("选择 .torrent")) {
                            chooseTorrentFiles()
                        }
                        .buttonStyle(.prism(.secondary, size: .small))
                    }

                    if !state.selectedTorrentFiles.isEmpty {
                        torrentChipsRow
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(shape.fill(PrismColors.surfaceCard))
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleTorrentDrop(providers: providers)
        }
        .onAppear {
            if state.detectedClipboardURL == nil {
                state.detectedClipboardURL = controller.prefillURLFromClipboardIfAllowed()
            }
        }
    }

    private var torrentChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(state.selectedTorrentFiles, id: \.self) { file in
                    HStack(spacing: 4) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(PrismColors.textSecondary)
                        Text(file.lastPathComponent)
                            .font(PrismTypography.metadata)
                            .foregroundStyle(PrismColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            state.selectedTorrentFiles.removeAll { $0 == file }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(PrismColors.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("移除"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(PrismColors.fillSecondary))
                }
            }
        }
    }

    private func connPill(label: String, value: Int) -> some View {
        let selected = state.connectionsChoice == value
        return Button {
            state.connectionsChoice = value
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(selected ? PrismColors.onActionPrimary : PrismColors.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: PrismRadius.sm, style: .continuous)
                        .fill(selected ? PrismColors.actionPrimary : PrismColors.fillSecondary)
                )
        }
        .buttonStyle(.plain)
    }

    private func inlineNotice(symbol: String, tint: Color, bg: Color, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11.5))
                .foregroundStyle(tint)
            Text(text)
                .font(PrismTypography.metadata)
                .foregroundStyle(tint)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous).fill(bg))
    }

    private func clipboardDisplayName(for urlString: String) -> String {
        if let url = URL(string: urlString) {
            if DownloadRedactor.isMagnetURI(urlString) {
                return DownloadWorkbenchController.magnetDisplayTitle(from: url)
            }
            let last = url.lastPathComponent
            if !last.isEmpty && last != "/" {
                return last
            }
        }
        return DownloadRedactor.sanitizeURLString(urlString)
    }

    private func submitDownloads(httpURLs: [URL], magnetURLs: [URL]) {
        if state.hasMagnetOrTorrent && !config.enableMagnetBT {
            var cfg = ConfigStore.shared.config
            cfg.downloads.enableMagnetBT = true
            ConfigStore.shared.config = cfg
            controller.applyConfig(cfg.downloads)
        }
        let connOverride = state.connectionsChoice > 0 ? state.connectionsChoice : nil
        let headers = state.parsedHeaders
        if !httpURLs.isEmpty {
            let nameOverride = (httpURLs.count == 1 && !state.customFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                ? state.customFilename
                : nil
            let shaOverride = httpURLs.count == 1 ? DownloadEngineService.normalizedSHA256(state.expectedSHA256) : nil
            controller.addManualDownloads(
                urls: httpURLs,
                destinationDirectory: effectiveDirectory,
                customFilename: nameOverride,
                maxConnectionsOverride: connOverride,
                expectedSHA256: shaOverride,
                headers: headers
            )
        }
        if !magnetURLs.isEmpty {
            controller.addManualDownloads(
                urls: magnetURLs,
                destinationDirectory: effectiveDirectory,
                maxConnectionsOverride: connOverride
            )
        }
        if !state.selectedTorrentFiles.isEmpty {
            controller.addTorrentFiles(
                urls: state.selectedTorrentFiles,
                destinationDirectory: effectiveDirectory,
                maxConnectionsOverride: connOverride
            )
        }
        if let clip = state.detectedClipboardURL,
           state.urlsText.contains(clip) {
            state.detectedClipboardURL = nil
        }
        state.resetAfterSubmit()
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = effectiveDirectory
        if let hostWindow = NSApp.keyWindow ?? NSApp.mainWindow, hostWindow.isVisible {
            panel.beginSheetModal(for: hostWindow) { [weak state] response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor in
                    state?.customDirectory = url
                }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            state.customDirectory = url
        }
    }

    private func chooseTorrentFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        let appendSelection: () -> Void = { [weak state] in
            guard let state else { return }
            for url in panel.urls where url.pathExtension.lowercased() == "torrent" {
                if !state.selectedTorrentFiles.contains(url) {
                    state.selectedTorrentFiles.append(url)
                }
            }
        }
        if let hostWindow = NSApp.keyWindow ?? NSApp.mainWindow, hostWindow.isVisible {
            panel.beginSheetModal(for: hostWindow) { response in
                guard response == .OK else { return }
                Task { @MainActor in
                    appendSelection()
                }
            }
        } else if panel.runModal() == .OK {
            appendSelection()
        }
    }

    private func handleTorrentDrop(providers: [NSItemProvider]) -> Bool {
        let targetState = state
        var matched = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            matched = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil),
                      url.pathExtension.lowercased() == "torrent" else { return }
                Task { @MainActor in
                    if !targetState.selectedTorrentFiles.contains(url) {
                        targetState.selectedTorrentFiles.append(url)
                    }
                }
            }
        }
        return matched
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
