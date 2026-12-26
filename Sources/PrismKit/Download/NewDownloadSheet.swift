// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class NewDownloadSheetState: ObservableObject {
    @Published var urlsText = ""
    @Published var selectedTorrentFiles: [URL] = []
    @Published var customDirectory: URL?
    @Published var customFilename = ""
    @Published var connectionsChoice = 0 // 0 = default, else explicit
    @Published var detectedClipboardURL: String?
    @Published var expectedSHA256 = ""
    @Published var customHeadersText = ""
    @Published var showAdvancedOptions = false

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
}

struct NewDownloadSheet: View {
    @ObservedObject var controller: DownloadWorkbenchController
    @Binding var isPresented: Bool
    var initialURLs: [String] = []
    @StateObject private var st = NewDownloadSheetState()
    @Environment(\.colorScheme) private var colorScheme

    private var config: DownloadConfig {
        controller.engine.currentConfig()
    }

    private var defaultDirectory: URL {
        config.resolvedDirectoryURL
    }

    private var effectiveDirectory: URL {
        st.customDirectory ?? defaultDirectory
    }

    private var hasAria2: Bool {
        controller.detectedBinary != nil
    }

    private var needsMagnetEnable: Bool {
        st.hasMagnetOrTorrent && !config.enableMagnetBT
    }

    private var needsAria2ForBT: Bool {
        st.hasMagnetOrTorrent && !hasAria2
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let httpURLs = st.parsedHTTPURLs
        let magnetURLs = st.parsedMagnetURLs
        let totalCount = st.totalItemCount
        let canSubmit = totalCount > 0 && !st.isExpectedSHAInvalid && !needsAria2ForBT

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("新建下载"))
                    .font(.headline)
                Spacer()
                Button {
                    isPresented = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(L("关闭"))
            }

            if let clip = st.detectedClipboardURL, !st.urlsText.contains(clip) {
                HStack(spacing: 10) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 13))
                        .foregroundStyle(DownloadContrastColor.downloadAccentText(colorScheme))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("检测到剪贴板中有 %ld 条下载链接", 1))
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(DownloadRedactor.sanitizeURLString(clip))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Button(L("填入")) {
                        if st.urlsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            st.urlsText = clip
                        } else {
                            st.urlsText += "\n\(clip)"
                        }
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                        .fill(PrismColors.statusInfoFill)
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L("下载链接（支持 HTTP(S) / Magnet，每行一条）"))
                    .font(.system(size: 12, weight: .medium))
                TextEditor(text: $st.urlsText)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 88)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.searchFieldFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(palette.searchFieldBorder, lineWidth: 0.75)
                    )

                HStack {
                    if st.hasNonEmptyInvalidLines {
                        Text(L("包含无效链接，仅支持 http://、https:// 或 magnet:? 地址。"))
                            .font(.system(size: 11))
                            .foregroundStyle(DownloadContrastColor.dangerText(colorScheme))
                    } else if totalCount > 0 {
                        Text(L("已识别 %ld 条 HTTP(S) · %ld 条 Magnet · %ld 个种子", httpURLs.count, magnetURLs.count, st.selectedTorrentFiles.count))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(DownloadContrastColor.successText(colorScheme))
                    } else {
                        Text(L("可粘贴直链、磁力链接或选择 .torrent 种子文件。"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            if needsAria2ForBT {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(DownloadContrastColor.warningText(colorScheme))
                    Text(L("Magnet / BitTorrent 下载需要安装 aria2c 引擎。"))
                        .font(.system(size: 11))
                        .foregroundStyle(DownloadContrastColor.warningText(colorScheme))
                    Spacer(minLength: 4)
                    Button(L("复制命令")) {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString("brew install aria2", forType: .string)
                        controller.showToast(L("已复制命令，请在终端粘贴执行"), symbol: "checkmark.circle.fill", tint: .green)
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(PrismColors.statusCheckFill)
                )
            } else if needsMagnetEnable {
                HStack(spacing: 8) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 12))
                        .foregroundStyle(PrismColors.statusInfoText)
                    Text(L("当前尚未开启 Magnet / BitTorrent 支持。"))
                        .font(.system(size: 11))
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
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(PrismColors.statusInfoFill)
                )
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text(L("种子文件"))
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 66, alignment: .leading)
                    if st.selectedTorrentFiles.isEmpty {
                        Text(L("可选，支持拖入 .torrent 文件"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(st.selectedTorrentFiles, id: \.self) { file in
                                    HStack(spacing: 4) {
                                        Text(file.lastPathComponent)
                                            .font(.system(size: 11))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Button {
                                            st.selectedTorrentFiles.removeAll { $0 == file }
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 9, weight: .bold))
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
                    Spacer(minLength: 4)
                    Button(L("选择 .torrent")) {
                        chooseTorrentFiles()
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }

                HStack(spacing: 10) {
                    Text(L("保存目录"))
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 66, alignment: .leading)
                    Text(abbreviateHome(effectiveDirectory.path))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(palette.nestedCardFill)
                        )
                    Button(L("更改")) {
                        chooseDirectory()
                    }
                    .buttonStyle(.prism(.secondary, size: .small))
                }

                if httpURLs.count <= 1 && !st.hasMagnetOrTorrent {
                    HStack(spacing: 10) {
                        Text(L("文件名"))
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 66, alignment: .leading)
                        TextField(L("留空则自动使用远程文件名"), text: $st.customFilename)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                    }
                }

                HStack(spacing: 12) {
                    Text(L("并发分片"))
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 66, alignment: .leading)
                    Picker("", selection: $st.connectionsChoice) {
                        Text(L("默认 %ld", config.maxConnectionsPerServer)).tag(0)
                        Text("4").tag(4)
                        Text("8").tag(8)
                        Text("16").tag(16)
                    }
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        st.showAdvancedOptions.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(st.showAdvancedOptions ? 90 : 0))
                        Text(L("高级选项（SHA-256 校验与请求头）"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if st.showAdvancedOptions {
                    VStack(alignment: .leading, spacing: 8) {
                        if httpURLs.count <= 1 {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L("期望 SHA-256（可选，下载完成后自动校验）"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                TextField("sha256:...", text: $st.expectedSHA256)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5, design: .monospaced))
                                if st.isExpectedSHAInvalid {
                                    Text(L("请输入 64 位十六进制 SHA-256 摘要（可带 sha256: 前缀）。"))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(DownloadContrastColor.dangerText(colorScheme))
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("自定义 HTTP 请求头（每行 Key: Value，仅保留在内存）"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                            TextEditor(text: $st.customHeadersText)
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(height: 54)
                                .padding(4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(palette.searchFieldFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(palette.searchFieldBorder, lineWidth: 0.75)
                                )
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.nestedCardFill)
                    )
                }
            }

            Rectangle().fill(palette.divider).frame(height: 0.5)

            HStack(spacing: 10) {
                Spacer(minLength: 8)
                Button(L("取消")) {
                    isPresented = false
                }
                .buttonStyle(.prism(.secondary, size: .regular))

                Button(totalCount > 1 ? L("下载 (%ld)", totalCount) : L("下载")) {
                    submitDownloads(httpURLs: httpURLs, magnetURLs: magnetURLs)
                }
                .buttonStyle(.prism(.primary, size: .regular))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSubmit)
            }
        }
        .padding(20)
        .frame(width: 540)
        .background(palette.canvasBackground)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleTorrentDrop(providers: providers)
        }
        .onAppear {
            if !initialURLs.isEmpty {
                st.urlsText = initialURLs.joined(separator: "\n")
            } else {
                st.detectedClipboardURL = controller.prefillURLFromClipboardIfAllowed()
            }
        }
    }

    private func submitDownloads(httpURLs: [URL], magnetURLs: [URL]) {
        if st.hasMagnetOrTorrent && !config.enableMagnetBT {
            var cfg = ConfigStore.shared.config
            cfg.downloads.enableMagnetBT = true
            ConfigStore.shared.config = cfg
            controller.applyConfig(cfg.downloads)
        }
        let connOverride = st.connectionsChoice > 0 ? st.connectionsChoice : nil
        let headers = st.parsedHeaders
        if !httpURLs.isEmpty {
            let nameOverride = (httpURLs.count == 1 && !st.customFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                ? st.customFilename
                : nil
            let shaOverride = httpURLs.count == 1 ? DownloadEngineService.normalizedSHA256(st.expectedSHA256) : nil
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
        if !st.selectedTorrentFiles.isEmpty {
            controller.addTorrentFiles(
                urls: st.selectedTorrentFiles,
                destinationDirectory: effectiveDirectory,
                maxConnectionsOverride: connOverride
            )
        }
        isPresented = false
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = effectiveDirectory
        if let hostWindow = NSApp.keyWindow ?? NSApp.mainWindow, hostWindow.isVisible {
            panel.beginSheetModal(for: hostWindow) { [weak st] response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor in
                    st?.customDirectory = url
                }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            st.customDirectory = url
        }
    }

    private func chooseTorrentFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        let appendSelection: () -> Void = { [weak st] in
            guard let st else { return }
            for url in panel.urls where url.pathExtension.lowercased() == "torrent" {
                if !st.selectedTorrentFiles.contains(url) {
                    st.selectedTorrentFiles.append(url)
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
        var matched = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            matched = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil),
                      url.pathExtension.lowercased() == "torrent" else { return }
                Task { @MainActor in
                    if !self.st.selectedTorrentFiles.contains(url) {
                        self.st.selectedTorrentFiles.append(url)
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
