// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

@MainActor
private final class NewDownloadSheetState: ObservableObject {
    @Published var urlsText = ""
    @Published var customDirectory: URL?
    @Published var customFilename = ""
    @Published var connectionsChoice = 0 // 0 = default, else explicit
    @Published var detectedClipboardURL: String?
    @Published var showMagnetSection = false

    var parsedURLs: [URL] {
        DownloadWorkbenchController.parseValidHTTPURLs(from: urlsText)
    }

    var hasMagnetInput: Bool {
        urlsText.lowercased().contains("magnet:?")
    }

    var hasNonEmptyInvalidLines: Bool {
        let lines = urlsText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return false }
        return lines.contains { line in
            let lower = line.lowercased()
            if lower.hasPrefix("magnet:?") { return false }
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

    private var defaultDirectory: URL {
        controller.engine.currentConfig().resolvedDirectoryURL
    }

    private var effectiveDirectory: URL {
        st.customDirectory ?? defaultDirectory
    }

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        let validURLs = st.parsedURLs
        let canSubmit = !validURLs.isEmpty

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
                    Button(L("一键填入")) {
                        if st.urlsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            st.urlsText = clip
                        } else {
                            st.urlsText += "\n\(clip)"
                        }
                        if clip.lowercased().hasPrefix("magnet:?") {
                            st.showMagnetSection = true
                        }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.cyan.opacity(colorScheme == .dark ? 0.14 : 0.09))
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L("下载链接（支持单条或每行一条批量粘贴）"))
                    .font(.system(size: 12, weight: .medium))
                TextEditor(text: $st.urlsText)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 92)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.searchFieldFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(palette.searchFieldBorder, lineWidth: 0.75)
                    )
                    .onChange(of: st.urlsText) {
                        if st.hasMagnetInput {
                            st.showMagnetSection = true
                        }
                    }

                HStack {
                    if st.hasNonEmptyInvalidLines {
                        Text(L("包含无效链接，仅支持 http:// 或 https:// 地址。"))
                            .font(.system(size: 11))
                            .foregroundStyle(DownloadContrastColor.dangerText(colorScheme))
                    } else if !validURLs.isEmpty {
                        Text(L("已识别 %ld 条有效 HTTP(S) 链接", validURLs.count))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(DownloadContrastColor.successText(colorScheme))
                    } else {
                        Text(L("可粘贴直链或批量 URL，每行一条。"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            VStack(alignment: .leading, spacing: 10) {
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
                    Button(L("更改…")) {
                        chooseDirectory()
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }

                if validURLs.count <= 1 {
                    HStack(spacing: 10) {
                        Text(L("文件名"))
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 66, alignment: .leading)
                        TextField(L("留空则自动识别（仅单条链接可用）"), text: $st.customFilename)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                    }
                }

                HStack(spacing: 12) {
                    Text(L("并发分片"))
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 66, alignment: .leading)
                    Picker("", selection: $st.connectionsChoice) {
                        Text(L("默认 %ld", controller.engine.currentConfig().maxConnectionsPerServer)).tag(0)
                        Text("4").tag(4)
                        Text("8").tag(8)
                        Text("16").tag(16)
                    }
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        st.showMagnetSection.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(st.showMagnetSection ? 90 : 0))
                        Text(L("Magnet / BitTorrent（Phase 2 规划，默认折叠）"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if st.showMagnetSection {
                    Text(L("Magnet / BT 下载将在 Phase 2 支持，当前仅开放 HTTP(S) 直链与模型分片下载。"))
                        .font(.system(size: 11))
                        .foregroundStyle(DownloadContrastColor.warningText(colorScheme))
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.orange.opacity(colorScheme == .dark ? 0.12 : 0.08))
                        )
                }
            }

            Rectangle().fill(palette.divider).frame(height: 0.5)

            HStack(spacing: 10) {
                Text(L("若需下载大模型，推荐从「AI 工作台」选择内存适配档位。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button(L("取消")) {
                    isPresented = false
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)

                Button(validURLs.count > 1 ? L("开始下载 (%ld)", validURLs.count) : L("开始下载")) {
                    let connOverride = st.connectionsChoice > 0 ? st.connectionsChoice : nil
                    let nameOverride = (validURLs.count == 1 && !st.customFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        ? st.customFilename
                        : nil
                    controller.addManualDownloads(
                        urls: validURLs,
                        destinationDirectory: effectiveDirectory,
                        customFilename: nameOverride,
                        maxConnectionsOverride: connOverride
                    )
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(!canSubmit)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(palette.canvasBackground)
        .onAppear {
            if !initialURLs.isEmpty {
                st.urlsText = initialURLs.joined(separator: "\n")
                if st.hasMagnetInput {
                    st.showMagnetSection = true
                }
            } else {
                st.detectedClipboardURL = controller.prefillURLFromClipboardIfAllowed()
            }
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = effectiveDirectory
        if panel.runModal() == .OK, let url = panel.url {
            st.customDirectory = url
        }
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
