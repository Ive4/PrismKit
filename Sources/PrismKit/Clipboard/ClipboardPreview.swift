// SPDX-License-Identifier: MIT

import AppKit
import QuickLookUI
import SwiftUI

struct ClipboardPreview: View {
    @ObservedObject var model: ClipboardPanelModel
    let item: ClipboardItem
    let showsFeedback: Bool
    @StateObject private var state = PreviewState()
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ClipboardPalette { ClipboardPalette(colorScheme) }

    private var isEditingThisText: Bool {
        model.editingTextItemID == item.id
    }

    private var canEditImage: Bool {
        item.kind == .image || (item.isImageFilesOnly && item.fileCount == 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            content
                .id("\(item.id.uuidString)-\(isEditingThisText)-\(item.isMasked)")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if showsFeedback, let feedback = model.copyFeedback {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(feedback)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let url = model.feedbackActionURL {
                        Button {
                            NSWorkspace.shared.open(url)
                            model.clearFeedback()
                        } label: {
                            Text(L("打开链接"))
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 7)
                                .frame(height: 20)
                        }
                        .buttonStyle(.clipboardActionChip())
                    }
                }
            }
            contextualActions
            actions
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.sidebarFill)
        .task(id: item.id) {
            state.animationPaused = false
            state.fileSnippet = nil
            guard item.kind == .files else {
                state.fileUnavailable = false
                return
            }
            if item.isPendingRemoteFiles {
                state.fileUnavailable = false
                return
            }
            let available = await ClipboardController.filesAvailable(item.fileURLs ?? [])
            guard !Task.isCancelled else { return }
            state.fileUnavailable = !available
            if available {
                let snippet = await Task.detached(priority: .utility) {
                    ClipboardHoverPayload.readTextFileSnippet(for: item)
                }.value
                if !Task.isCancelled { state.fileSnippet = snippet }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(isEditingThisText ? L("修改文字") : L("预览"))
                    .font(.system(size: 13.5, weight: .semibold))
                HStack(spacing: 6) {
                    if let device = item.sourceDeviceName, !device.isEmpty {
                        Text(L("来自 %@", device))
                    } else if let source = item.sourceApp {
                        Text(AppInfo.name(source))
                    }
                    if let group = model.store.group(for: item.groupID) {
                        ClipboardBadgePill(text: group.name, tint: .accentColor)
                    }
                    if model.isSnippetTemplate(item) {
                        ClipboardBadgePill(text: L("模板"), tint: .accentColor)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !isEditingThisText, item.kind == .text, !item.isMasked {
                Button { model.beginEditText(item) } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.clipboardTool())
                .help(L("修改文字（⌘E）"))
                .accessibilityLabel(L("修改文字"))
            } else if !isEditingThisText, canEditImage, !item.isMasked {
                Button { model.onEditImage(item) } label: {
                    Image(systemName: "pencil.tip.crop.circle")
                        .font(.system(size: 12.5, weight: .medium))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.clipboardTool())
                .help(L("编辑标注（⌘E）"))
                .accessibilityLabel(L("编辑标注…"))
            }
            Button {
                if isEditingThisText { model.cancelEditText() } else { model.cancel() }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.clipboardTool())
            .help(isEditingThisText ? L("取消") : L("关闭预览"))
            .accessibilityLabel(isEditingThisText ? L("取消") : L("关闭预览"))
        }
    }

    private func wellContainer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return content()
            .padding(10)
            .background(shape.fill(palette.previewWellFill))
            .overlay(shape.strokeBorder(palette.previewWellBorder, lineWidth: 0.5).allowsHitTesting(false))
    }

    @ViewBuilder
    private var content: some View {
        if item.isMasked {
            wellContainer {
                VStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(palette.subSurfaceFill)
                            .frame(width: 48, height: 48)
                        Image(systemName: "eye.slash")
                            .font(.system(size: 20, weight: .light))
                            .foregroundStyle(.secondary)
                    }
                    Text("••••••••")
                        .font(.system(size: 15, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(L("此条目已遮住内容，粘贴不受影响"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        model.store.toggleMasked(item.id)
                    } label: {
                        Text(L("显示内容"))
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                    }
                    .buttonStyle(.clipboardActionChip(cornerRadius: 6))
                }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if isEditingThisText {
            wellContainer {
                VStack(alignment: .leading, spacing: 6) {
                    ClipboardEditableText(text: $model.textDraft)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    ClipboardDivider()
                    Text(L("保存后将去除原有富文本格式，保留当前分组和备注"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            switch item.kind {
            case .image:
                imageContent
            case .text:
                if let color = item.colorInfo {
                    colorContent(color)
                } else {
                    wellContainer {
                        VStack(alignment: .leading, spacing: 6) {
                            excerpt(model.store.fullText(for: item) ?? item.text ?? "")
                            if item.hasFormattedExtras {
                                ClipboardDivider()
                                Text(model.pastePlainByDefault
                                     ? L("带格式，Shift+Enter 保留格式粘贴")
                                     : L("带格式，Shift+Enter 粘贴为纯文本"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            case .files:
                fileContent
            }
        }
    }

    private func colorContent(_ color: ClipboardColorInfo) -> some View {
        wellContainer {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ClipboardColorSwatch(color: color, cornerRadius: 8, checkerSize: 7)
                        .frame(height: 68)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(palette.divider, lineWidth: 0.5)
                        }
                    VStack(spacing: 4) {
                        ForEach(color.notations) { notation in
                            Button {
                                model.onCopyRawText(notation.value)
                            } label: {
                                HoverReader { hovering in
                                    HStack(spacing: 8) {
                                        Text(notation.label)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 44, alignment: .leading)
                                        Text(notation.value)
                                            .font(.system(size: 12.5, design: .monospaced))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Image(systemName: "doc.on.doc")
                                            .font(.system(size: 11))
                                            .foregroundStyle(hovering ? .primary : .secondary)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(
                                        hovering ? palette.rowHoverFill : palette.subSurfaceFill,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                                }
                            }
                            .buttonStyle(.plain)
                            .help(L("点击复制 %@", notation.value))
                        }
                    }
                    ClipboardDivider()
                    Text(item.text ?? "")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var imageContent: some View {
        wellContainer {
            GeometryReader { geometry in
                let hasText = item.imageText.map { !$0.isEmpty } ?? false
                let url = model.store.imageURL(for: item)
                VStack(alignment: .leading, spacing: 8) {
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if item.isAnimatedImage, let url {
                                AnimatedGIFPreviewView(url: url, paused: state.animationPaused)
                            } else {
                                ClipboardImageView(url: url, cache: model.previews)
                            }
                        }
                        .aspectRatio(CGFloat(max(item.imageWidth ?? 1, 1)) / CGFloat(max(item.imageHeight ?? 1, 1)), contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: min(240, geometry.size.height * (hasText && !state.ocrCollapsed ? 0.48 : 0.78)))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture { model.onOpenLightbox(item) }

                        Button { model.onOpenLightbox(item) } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 24, height: 24)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(palette.divider, lineWidth: 0.5)
                                }
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                        .help(L("看大图（空格）"))
                        .accessibilityLabel(L("看大图"))
                    }

                    HStack(spacing: 6) {
                        if let width = item.imageWidth, let height = item.imageHeight {
                            ClipboardBadgePill(
                                text: item.isAnimatedImage
                                    ? L("动图 %@×%@", "\(width)", "\(height)")
                                    : L("图片 %@×%@", "\(width)", "\(height)")
                            )
                        }
                        if item.isAnimatedImage {
                            Button {
                                state.animationPaused.toggle()
                            } label: {
                                Label(state.animationPaused ? L("播放动图") : L("暂停动图"),
                                      systemImage: state.animationPaused ? "play.fill" : "pause.fill")
                                    .font(.system(size: 11, weight: .medium))
                                    .padding(.horizontal, 7)
                                    .frame(height: 22)
                            }
                            .buttonStyle(.clipboardActionChip())
                        }
                        Spacer(minLength: 0)
                    }

                    if let text = item.imageText, !text.isEmpty {
                        ClipboardDivider()
                        HStack(spacing: 6) {
                            Button {
                                state.ocrCollapsed.toggle()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: state.ocrCollapsed ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text(L("图中文字")).font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            Spacer(minLength: 0)
                            Button {
                                model.copyImageText(item)
                            } label: {
                                Text(L("复制文字"))
                                    .font(.system(size: 11, weight: .medium))
                                    .padding(.horizontal, 7)
                                    .frame(height: 22)
                            }
                            .buttonStyle(.clipboardActionChip())
                        }
                        if !state.ocrCollapsed {
                            excerpt(text)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var fileContent: some View {
        let urls = item.fileURLs ?? []
        if !item.isPendingRemoteFiles, !state.fileUnavailable, urls.count == 1, let singleURL = urls.first {
            wellContainer {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(singleURL.lastPathComponent)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if item.isImageFilesOnly {
                            Button { model.onOpenLightbox(item) } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.clipboardTool())
                            .help(L("看大图（空格）"))
                        }
                        Button { model.onOpenExternal(item) } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 11, weight: .medium))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.clipboardTool())
                        .help(L("在访达中显示"))
                    }
                    if let snippet = state.fileSnippet {
                        ClipboardDivider()
                        excerpt(snippet)
                    } else {
                        ClipboardQuickLookView(url: singleURL)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
        } else {
            wellContainer {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if let remote = item.remoteFiles, item.isPendingRemoteFiles {
                            Label(
                                L("来自 %@ · %@，粘贴或复制时自动接收", remote.originDeviceName, SyncPathSanitizer.formatBytes(remote.totalBytes)),
                                systemImage: "icloud.and.arrow.down"
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        } else if state.fileUnavailable {
                            Label(L("部分文件已移动、删除或暂不可用"), systemImage: "exclamationmark.triangle")
                                .font(.system(size: 12))
                                .foregroundStyle(.orange)
                        }
                        ForEach(Array(item.fileNames.enumerated()), id: \.offset) { _, name in
                            Text(name)
                                .font(.system(size: 12.5))
                                .strikethrough(state.fileUnavailable)
                                .foregroundStyle(state.fileUnavailable ? .secondary : .primary)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private func excerpt(_ text: String) -> some View {
        let end = text.index(text.startIndex, offsetBy: 12_000, limitedBy: text.endIndex) ?? text.endIndex
        VStack(alignment: .leading, spacing: 4) {
            ClipboardPreviewText(text: String(text[..<end])) { selection in
                model.selectPreviewText(selection, for: item.id)
            }
            if end < text.endIndex {
                Text(L("预览仅显示开头，仍可粘贴完整内容"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private struct ContextualPill: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let action: () -> Void
    }

    private var contextualPills: [ContextualPill] {
        var list: [ContextualPill] = []
        switch item.kind {
        case .text:
            let text = model.store.fullText(for: item) ?? item.text ?? ""
            let available = ClipboardTransforms.availableActions(for: text)
            if available.contains(.mergePDFLineBreaks) {
                list.append(ContextualPill(id: "merge-lines", title: L("合并断行"), symbol: "text.alignleft") {
                    model.onTransformText(item, .mergePDFLineBreaks, false)
                })
            }
            if ClipboardTransforms.isValidJSON(text) {
                if available.contains(.formatJSON) {
                    list.append(ContextualPill(id: "format-json", title: L("格式化 JSON"), symbol: "curlybraces") {
                        model.onTransformText(item, .formatJSON, false)
                    })
                } else if available.contains(.minifyJSON) {
                    list.append(ContextualPill(id: "minify-json", title: L("压缩 JSON"), symbol: "curlybraces") {
                        model.onTransformText(item, .minifyJSON, false)
                    })
                }
            }
            if !text.isEmpty {
                list.append(ContextualPill(id: "phone-share", title: L("扫码传手机"), symbol: "qrcode") {
                    model.onPhoneShare(item)
                })
            }
        case .image:
            list.append(ContextualPill(id: "barcode", title: L("识别二维码"), symbol: "qrcode.viewfinder") {
                model.onRecognizeBarcode(item)
            })
            list.append(ContextualPill(id: "phone-share", title: L("扫码传手机"), symbol: "qrcode") {
                model.onPhoneShare(item)
            })
        case .files:
            if !item.isPendingRemoteFiles, item.fileCount == 1, let singleURL = item.fileURLs?.first {
                if item.isImageFilesOnly {
                    list.append(ContextualPill(id: "barcode", title: L("识别二维码"), symbol: "qrcode.viewfinder") {
                        model.onRecognizeBarcode(item)
                    })
                }
                if !singleURL.hasDirectoryPath {
                    list.append(ContextualPill(id: "phone-share", title: L("扫码传手机"), symbol: "qrcode") {
                        model.onPhoneShare(item)
                    })
                }
            }
        }
        return list
    }

    @ViewBuilder
    private var contextualActions: some View {
        if !isEditingThisText && !item.isMasked {
            let pills = contextualPills
            if !pills.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pills) { pill in
                            Button(action: pill.action) {
                                Label(pill.title, systemImage: pill.symbol)
                                    .font(.system(size: 11, weight: .medium))
                                    .padding(.horizontal, 8)
                                    .frame(height: 24)
                            }
                            .buttonStyle(.clipboardActionChip())
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if isEditingThisText {
            HStack(spacing: 8) {
                Button { model.cancelEditText() } label: {
                    Text(L("取消"))
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                }
                .buttonStyle(.clipboardActionChip(cornerRadius: 7))
                Spacer(minLength: 0)
                Button { model.saveEditedText() } label: {
                    Label(L("保存修改"), systemImage: "checkmark")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                }
                .buttonStyle(.clipboardPrimary(cornerRadius: 7))
            }
        } else {
            HStack(spacing: 7) {
                Button { model.onCopy(item) } label: {
                    Label(item.isPendingRemoteFiles ? L("接收并复制") : L("复制"), systemImage: "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                }
                .buttonStyle(.clipboardActionChip(cornerRadius: 7))
                if item.kind == .files && (item.isPendingRemoteFiles || item.sourceDeviceID != nil) {
                    Button { model.onSaveToDownloads(item) } label: {
                        Label(L("存到下载"), systemImage: "arrow.down.circle")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                    }
                    .buttonStyle(.clipboardActionChip(cornerRadius: 7))
                } else if item.isWebLink {
                    Button { model.onOpenExternal(item) } label: {
                        Label(L("打开链接"), systemImage: "safari")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                    }
                    .buttonStyle(.clipboardActionChip(cornerRadius: 7))
                }
                Spacer(minLength: 0)
                Button { model.pastePreview(item) } label: {
                    Label(
                        model.hasPreviewSelection ? L("粘贴选中文字")
                            : item.isPendingRemoteFiles ? L("接收并粘贴")
                            : (model.pastePlainByDefault && item.kind == .text) ? L("纯文本粘贴")
                            : L("粘贴"),
                        systemImage: "return"
                    )
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                }
                .buttonStyle(.clipboardPrimary(cornerRadius: 7))
            }
        }
    }

    private final class PreviewState: ObservableObject {
        @Published var fileUnavailable = false
        @Published var fileSnippet: String?
        @Published var animationPaused = false
        @Published var ocrCollapsed = false
    }
}

final class ClipboardPreviewTextView: NSTextView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var selectedText: String? {
        let selection = selectedRange()
        guard selection.length > 0, let range = Range(selection, in: string) else { return nil }
        return String(string[range])
    }
}

private struct ClipboardPreviewText: NSViewRepresentable {
    let text: String
    let onSelection: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = ClipboardPreviewTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 0, height: 2)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.delegate = context.coordinator
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onSelection = onSelection
        guard let view = scroll.documentView as? ClipboardPreviewTextView, view.string != text else { return }
        context.coordinator.isUpdating = true
        view.string = text
        view.font = .systemFont(ofSize: NSFont.systemFontSize)
        view.textColor = .labelColor
        view.setSelectedRange(NSRange(location: 0, length: 0))
        context.coordinator.isUpdating = false
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onSelection: (String?) -> Void
        var isUpdating = false

        init(onSelection: @escaping (String?) -> Void) { self.onSelection = onSelection }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isUpdating else { return }
            let view = notification.object as? ClipboardPreviewTextView
            onSelection(view?.selectedText)
        }
    }
}

/// 预览侧栏内就地编辑文字所用的多行编辑器。
final class ClipboardEditableTextView: NSTextView {}

private struct ClipboardEditableText: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = ClipboardEditableTextView()
        view.isEditable = true
        view.isSelectable = true
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.drawsBackground = false
        view.font = .systemFont(ofSize: NSFont.systemFontSize)
        view.textColor = .labelColor
        view.insertionPointColor = .controlAccentColor
        view.textContainerInset = NSSize(width: 2, height: 4)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.string = text
        view.delegate = context.coordinator
        scroll.documentView = view
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ClipboardEditableTextView else { return }
        if !context.coordinator.isSyncing && view.string != text {
            view.string = text
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var isSyncing = false

        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            isSyncing = true
            text.wrappedValue = view.string
            isSyncing = false
        }
    }
}

private struct AnimatedGIFPreviewView: NSViewRepresentable {
    let url: URL
    let paused: Bool

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignCenter
        view.animates = !paused
        view.image = NSImage(contentsOf: url)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if context.coordinator.lastURL != url {
            context.coordinator.lastURL = url
            view.image = NSImage(contentsOf: url)
        }
        view.animates = !paused
    }

    func makeCoordinator() -> Coordinator { Coordinator(lastURL: url) }

    final class Coordinator {
        var lastURL: URL
        init(lastURL: URL) { self.lastURL = lastURL }
    }
}

private struct ClipboardQuickLookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.shouldCloseWithWindow = false
        view.autostarts = false
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) != url as NSURL {
            view.previewItem = url as NSURL
        }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }
}
