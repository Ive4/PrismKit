// SPDX-License-Identifier: MIT

import AppKit
import ApplicationServices
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// 剪贴板历史：记录、弹出面板、选中后粘贴（C1–C5）。只在主线程上使用。
@MainActor
final class ClipboardController {
    private static let quickPasteKeys = [
        KeyCode.one, KeyCode.two, KeyCode.three, KeyCode.four, KeyCode.five,
        KeyCode.six, KeyCode.seven, KeyCode.eight, KeyCode.nine,
    ]
    private static let panelWidthKey = "clipboard.panelListWidth"
    private static let panelHeightKey = "clipboard.panelHeight"
    private static let idleTearDownDelay: TimeInterval = 60

    let store: ClipboardStore
    let sync: ClipboardSyncService
    private let pasteboard: NSPasteboard
    private let watcher: ClipboardWatcher
    private let configStore: ConfigStore
    private lazy var model = makeModel()
    private var _panel: ClipboardPanel?
    private var modelLoaded = false
    private var panelLoaded: Bool { _panel != nil }
    private var keyMonitor: Any?
    private var resizeObserver: NSObjectProtocol?
    private var activeAppObserver: NSObjectProtocol?
    private var lastExternalPID: pid_t?
    private var pasteTarget: ClipboardPasteTarget?
    private var pendingPaste: UUID?
    private var tiffProvider: LazyTIFFProvider?
    private var tiffProviderChangeCount: Int?
    private var fileAction: Task<Void, Never>?
    private var imageUtilityTask: Task<Void, Never>?
    private var previewOffset: CGFloat?
    private var lastPreviewWasOpen = false
    private var imageEditorPanel: NSPanel?
    private lazy var hoverPreview = ClipboardHoverPreview()
    private var lightboxLoaded = false
    private lazy var lightbox: ClipboardImageLightbox = {
        lightboxLoaded = true
        return ClipboardImageLightbox()
    }()
    private var fileToastLoaded = false
    private lazy var fileToast: SyncFileToastController = makeFileToast()
    private var idleTearDownWork: DispatchWorkItem?
    private(set) var isRecordingPaused = false
    /// 从本程序的文件搜索框里打开时，选中的条目交给它
    private var host: Host?

    /// store 不给时用默认目录。不写成默认参数：默认参数不在主线程上下文里求值，不能调用 ClipboardStore()
    init(
        configStore: ConfigStore,
        store: ClipboardStore? = nil,
        pasteboard: NSPasteboard = .general,
        sync: ClipboardSyncService? = nil
    ) {
        let store = store ?? ClipboardStore()
        self.configStore = configStore
        self.store = store
        self.pasteboard = pasteboard
        self.sync = sync ?? ClipboardSyncService(enableDiscovery: !SelfTest.isRequested)
        watcher = ClipboardWatcher(store: store, pasteboard: pasteboard, config: { configStore.config.clipboard })
        watcher.onLocalCapture = { [weak self] capture in
            self?.sync.broadcastLocalCapture(capture)
        }
        self.store.onSnippetTriggersChanged = { [weak self] entries in
            self?.publishSnippetRegistry(entries: entries)
        }
        self.sync.onRemoteClipboard = { [weak self] event in
            self?.handleRemoteEvent(event)
        }
    }

    deinit {
        idleTearDownWork?.cancel()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        if let activeAppObserver { NSWorkspace.shared.notificationCenter.removeObserver(activeAppObserver) }
        fileAction?.cancel()
        imageUtilityTask?.cancel()
    }

    /// 切换前台应用前立刻补采一次，避免快速 ⌘C 后立刻 ⌘Tab 把来源应用记成新应用。
    func recordBeforeAppSwitch(from bundleID: String?) {
        watcher.recordPendingChange(sourceApp: bundleID)
    }

    /// 检测到复制/剪切快捷键后短延迟补采一次，保证低频轮询下不漏记快速连续复制。
    func noteCopyShortcut() {
        watcher.scheduleQuickCheck()
    }

    /// 按配置开始或停止记录与跨设备共享。
    func applyConfig() {
        let cfg = configStore.config.clipboard
        store.setImageRecognition(enabled: cfg.enabled && cfg.recordImages)
        publishSnippetRegistry(entries: store.snippetTriggerEntries)
        if !cfg.hoverPreviewEnabled {
            hoverPreview.cancel()
        }
        if !cfg.phoneShareEnabled {
            PhoneSharePresenter.stopAll()
        }
        if modelLoaded {
            syncModelPreferences(from: cfg)
        }
        updateRecording()
        if cfg.enabled {
            store.trim(maxItems: cfg.maxItems, maxDays: cfg.maxDays)
            sync.apply(config: cfg.sync)
        } else {
            hide()
            var disabled = cfg.sync
            disabled.enabled = false
            sync.apply(config: disabled)
        }
    }

    private func syncModelPreferences(from cfg: ClipboardConfig, on target: ClipboardPanelModel? = nil) {
        let m = target ?? model
        m.pastePlainByDefault = cfg.pastePlainByDefault
        m.clickToPaste = cfg.clickToPaste
        m.keepPlaceOnPaste = cfg.keepPlaceOnPaste
        m.keepDuplicates = cfg.keepDuplicates
        m.enableSnippetVariables = cfg.enableSnippetVariables
        m.batchSeparator = cfg.batchSeparator
        m.defaultOpenFilter = cfg.defaultOpenFilter
        let cap = configStore.config.capture
        m.phoneShareEnabled = cfg.phoneShareEnabled
        m.enableCutout = cap.enabled && cap.enableCutout
        m.enableBarcodeScan = cap.enabled && cap.enableBarcodeScan
        m.enableScreenPins = cap.enabled && cap.enableScreenPins
    }

    func toggleSyncPause() {
        sync.togglePause()
    }

    func handleWillSleep() {
        sync.handleWillSleep()
        if !isVisible { tearDownPanel() }
    }

    func handleDidWake() {
        sync.handleDidWake()
    }

    func stopSync() {
        if fileToastLoaded { fileToast.hide() }
        sync.stop()
    }

    private static var directPlainPasteID: UUID?

    /// 去除指定剪贴板中的富文本样式，仅保留纯文本内容。
    @discardableResult
    static func stripToPlainText(on pasteboard: NSPasteboard) -> Bool {
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
            return false
        }
        let pbItem = NSPasteboardItem()
        pbItem.setString(text, forType: .string)
        pasteboard.clearContents()
        return pasteboard.writeObjects([pbItem])
    }

    /// 未开启剪贴板历史时直接执行纯文本粘贴，避免提前初始化存储与跨设备同步。
    static func pastePlainTextDirectly(pasteboard: NSPasteboard = .general, sendPasteKey: Bool = true) {
        let target = pasteboard.name == .general
            ? NSWorkspace.shared.frontmostApplication.map { ClipboardPasteTarget(pid: $0.processIdentifier) }
            : nil
        guard stripToPlainText(on: pasteboard) else {
            if pasteboard.name == .general { NSSound.beep() }
            return
        }
        let count = pasteboard.changeCount
        guard sendPasteKey, pasteboard.name == .general, let target, Permissions.accessibility else { return }
        let request = UUID()
        directPlainPasteID = request
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            Synthetic.afterModifiersReleased {
                guard directPlainPasteID == request else { return }
                directPlainPasteID = nil
                guard pasteboard.changeCount == count, target.isCurrent,
                      pasteboard.changeCount == count else { return }
                Synthetic.tap(KeyStroke(KeyCode.v, .maskCommand))
            }
        }
    }

    /// 全局“粘贴为纯文本”快捷键：直接去除当前系统剪贴板的格式并粘贴到前台应用（关闭剪贴板历史时同样可用）。
    func pastePlainTextNow() {
        guard pasteboard.name == .general else { return }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
            NSSound.beep()
            return
        }
        let target = NSWorkspace.shared.frontmostApplication.map { ClipboardPasteTarget(pid: $0.processIdentifier) }
        let pbItem = NSPasteboardItem()
        pbItem.setString(text, forType: .string)
        guard replacePasteboard(with: [pbItem]) else {
            NSSound.beep()
            return
        }
        let count = pasteboard.changeCount
        guard let target, Permissions.accessibility else { return }
        let request = UUID()
        pendingPaste = request
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            Synthetic.afterModifiersReleased {
                guard let self, self.pendingPaste == request else { return }
                self.pendingPaste = nil
                guard self.pasteboard.changeCount == count, target.isCurrent,
                      self.pasteboard.changeCount == count else { return }
                Synthetic.tap(KeyStroke(KeyCode.v, .maskCommand))
            }
        }
    }

    private func makeFileToast() -> SyncFileToastController {
        fileToastLoaded = true
        let toast = SyncFileToastController()
        toast.onReceiveAndCopy = { [weak self] info, onProgress in
            guard let self else { return }
            let urls = try await self.pullWithProgress(info: info, onProgress: onProgress)
            if !urls.isEmpty {
                _ = self.replacePasteboard(with: urls.map { $0 as NSURL })
            }
        }
        toast.onReceiveAndSaveToDownloads = { [weak self] info, onProgress in
            guard let self else { return }
            let urls = try await self.pullWithProgress(info: info, onProgress: onProgress)
            let saved = try await Task.detached(priority: .userInitiated) {
                try SyncCacheManager.copyToDownloads(urls)
            }.value
            if !saved.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(saved)
            }
        }
        toast.onCancelTransfer = { [weak self] id in
            self?.sync.cancelTransfer(id)
        }
        return toast
    }

    private func pullWithProgress(info: RemoteFileInfo, onProgress: @escaping (Int) -> Void) async throws -> [URL] {
        let watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let self, !Task.isCancelled else { break }
                if let prog = self.sync.activeTransfers[info.transferID] {
                    onProgress(prog.percent)
                }
            }
        }
        defer { watch.cancel() }
        return try await sync.pullRemoteFiles(info: info)
    }

    /// 在面板右键或预览里将远端文件（或本地文件）保存到“下载”文件夹并在访达中显示。
    private func saveToDownloads(_ item: ClipboardItem) {
        guard item.kind == .files else { return }
        fileAction?.cancel()
        fileAction = nil
        if item.isPendingRemoteFiles, let remote = item.remoteFiles {
            model.showFeedback(L("正在从 %@ 接收文件…", remote.originDeviceName), autoDismiss: false)
            fileAction = Task { [weak self] in
                guard let self else { return }
                do {
                    let urls = try await self.pullWithProgress(info: remote) { [weak self] percent in
                        self?.model.showFeedback(
                            L("正在从 %@ 接收文件… %ld%%", remote.originDeviceName, percent),
                            autoDismiss: false
                        )
                    }
                    guard !Task.isCancelled else { return }
                    let saved = try await Task.detached(priority: .userInitiated) {
                        try SyncCacheManager.copyToDownloads(urls)
                    }.value
                    guard !Task.isCancelled else { return }
                    self.fileAction = nil
                    self.hide()
                    if !saved.isEmpty {
                        NSWorkspace.shared.activateFileViewerSelecting(saved)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.fileAction = nil
                    self.model.showFeedback(error.localizedDescription)
                }
            }
            return
        }
        guard let urls = item.fileURLs, !urls.isEmpty else { return }
        fileAction = Task { [weak self] in
            guard let self else { return }
            do {
                let saved = try await Task.detached(priority: .userInitiated) {
                    try SyncCacheManager.copyToDownloads(urls)
                }.value
                guard !Task.isCancelled else { return }
                self.fileAction = nil
                self.hide()
                if !saved.isEmpty {
                    NSWorkspace.shared.activateFileViewerSelecting(saved)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.fileAction = nil
                self.model.showFeedback(error.localizedDescription)
            }
        }
    }

    /// 将选中条目保存为文件（可选合并保存为一个文本文件）。
    private func saveAsFiles(_ items: [ClipboardItem], merged: Bool) {
        guard !items.isEmpty else { return }
        let separator = configStore.config.clipboard.batchSeparator.value
        let planned = ClipboardFileExport.plan(items: items, store: store, merged: merged, separator: separator)
        guard !planned.isEmpty else {
            model.showFeedback(L("没有可保存的内容"))
            return
        }
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = false
        openPanel.canChooseDirectories = true
        openPanel.canCreateDirectories = true
        openPanel.allowsMultipleSelection = false
        openPanel.prompt = L("保存到这里")
        openPanel.message = merged ? L("选择合并保存文件的文件夹") : L("选择保存文件的文件夹")
        let wasPinned = model.isWindowPinned
        if !wasPinned { hide() }
        NSApp.activate()
        guard openPanel.runModal() == .OK, let folder = openPanel.url else { return }
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                ClipboardFileExport.write(planned, to: folder)
            }.value
            if !result.savedURLs.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(result.savedURLs)
            }
            if let self, self.isVisible {
                if !result.savedURLs.isEmpty {
                    self.model.showFeedback(L("已保存 %ld 个文件", result.savedURLs.count))
                } else {
                    self.model.showFeedback(L("保存文件失败"))
                }
            }
        }
    }

    /// 打开链接 / 在访达中显示文件 / 用预览打开图片。
    private func openExternal(_ item: ClipboardItem) {
        switch item.kind {
        case .text:
            guard item.isWebLink,
                  let raw = item.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: raw) else { return }
            if !model.isWindowPinned { hide() }
            NSWorkspace.shared.open(url)
        case .files:
            guard !item.isPendingRemoteFiles, let urls = item.fileURLs, !urls.isEmpty else { return }
            let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !existing.isEmpty else {
                model.showFeedback(L("部分文件已移动、删除或暂不可用"))
                return
            }
            if !model.isWindowPinned { hide() }
            NSWorkspace.shared.activateFileViewerSelecting(existing)
        case .image:
            guard let url = store.imageURL(for: item), FileManager.default.fileExists(atPath: url.path) else { return }
            if !model.isWindowPinned { hide() }
            NSWorkspace.shared.open(url)
        }
    }

    /// 打开剪贴板图片（或单张图片文件）进行二次标注编辑，完成后写入剪贴板并记录到历史。
    private func editImage(_ item: ClipboardItem) {
        let imageURL: URL?
        if item.kind == .image {
            imageURL = store.imageURL(for: item)
        } else if item.isImageFilesOnly, item.fileCount == 1 {
            imageURL = item.fileURLs?.first
        } else {
            imageURL = nil
        }
        guard let url = imageURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            NSSound.beep()
            return
        }
        let scale = (_panel?.screen ?? NSScreen.main)?.backingScaleFactor ?? 2
        let natural = CGSize(width: max(1, CGFloat(cg.width) / scale), height: max(1, CGFloat(cg.height) / scale))
        let photo = CaptureImage(image: cg, size: natural)
        let screen = _panel?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let width = min(visible.width - 80, max(540, min(natural.width + 40, visible.width * 0.82)))
        let height = min(visible.height - 80, max(360, min(natural.height + 140, visible.height * 0.82)))
        let rect = CGRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height).integral

        if !model.isWindowPinned { hide() }
        imageEditorPanel?.close()
        let editorPanel = NSPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        editorPanel.title = L("编辑图片标注")
        editorPanel.level = .floating
        editorPanel.hidesOnDeactivate = false
        editorPanel.isReleasedWhenClosed = false
        editorPanel.minSize = CGSize(width: 440, height: 300)
        let editor = LongCaptureEditor(
            photo: photo,
            annotations: CaptureAnnotations(),
            frame: CGRect(origin: .zero, size: rect.size),
            position: 0,
            onDone: { [weak self, weak editorPanel] annotations in
                guard let self else { return }
                let finalImage = annotations.marks.isEmpty ? cg : (photo.render(photo.bounds, marks: annotations.marks) ?? cg)
                if let png = CaptureImage.pngData(finalImage) {
                    let pbItem = NSPasteboardItem()
                    pbItem.setData(png, forType: .png)
                    let provider = LazyTIFFProvider(png: png)
                    pbItem.setDataProvider(provider, forTypes: [.tiff])
                    _ = self.replacePasteboard(with: [pbItem], tiffProvider: provider)
                    let cfg = self.configStore.config.clipboard
                    if cfg.enabled && cfg.recordImages {
                        let capture = ClipboardCapture(
                            kind: .image,
                            png: png,
                            imageSize: CGSize(width: finalImage.width, height: finalImage.height),
                            fingerprint: ClipboardStore.fingerprint([Data("image".utf8), png]),
                            sourceApp: Bundle.main.bundleIdentifier
                        )
                        self.store.add(capture, maxItems: cfg.maxItems, maxDays: cfg.maxDays, keepDuplicates: cfg.keepDuplicates)
                    }
                }
                editorPanel?.close()
                self.imageEditorPanel = nil
            },
            onBack: { [weak self, weak editorPanel] in
                editorPanel?.close()
                self?.imageEditorPanel = nil
            }
        )
        editor.autoresizingMask = [.width, .height]
        editorPanel.contentView = editor
        imageEditorPanel = editorPanel
        NSApp.activate()
        editorPanel.makeKeyAndOrderFront(nil)
    }

    /// 把文字条目渲染成清晰的悬浮便签图片并贴到屏幕。
    private func floatText(_ item: ClipboardItem) {
        let cap = configStore.config.capture
        guard cap.enabled, cap.enableScreenPins else { return }
        guard item.kind == .text, !item.isMasked, let text = store.fullText(for: item), !text.isEmpty else {
            NSSound.beep()
            return
        }
        guard let picture = Self.renderTextCard(text, appearance: _panel?.effectiveAppearance ?? NSApp.effectiveAppearance) else {
            NSSound.beep()
            return
        }
        if !model.isWindowPinned { hide() }
        ScreenPins.shared.show(picture)
    }

    private static func renderTextCard(_ rawText: String, appearance: NSAppearance) -> PinPicture? {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let clipped = String(rawText.prefix(2400))
        let font = NSFont.systemFont(ofSize: 14)
        let textColor: NSColor = isDark ? .white : NSColor(white: 0.1, alpha: 1)
        let bgColor: NSColor = isDark ? NSColor(calibratedWhite: 0.14, alpha: 0.96) : NSColor(calibratedWhite: 0.99, alpha: 0.98)
        let borderColor: NSColor = isDark ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.12)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph,
        ]
        let attributed = NSAttributedString(string: clipped, attributes: attrs)
        let padding: CGFloat = 18
        let maxTextW: CGFloat = 420
        let maxTextH: CGFloat = 520
        let bounds = attributed.boundingRect(
            with: NSSize(width: maxTextW, height: maxTextH),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let width = min(max(ceil(bounds.width) + padding * 2, 160), maxTextW + padding * 2)
        let height = min(max(ceil(bounds.height) + padding * 2, 64), maxTextH + padding * 2)
        let scale: CGFloat = 2
        let pxW = Int(width * scale)
        let pxH = Int(height * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pxW, pixelsHigh: pxH,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        bgColor.setFill()
        path.fill()
        borderColor.setStroke()
        path.lineWidth = 1
        path.stroke()
        attributed.draw(in: NSRect(x: padding, y: padding, width: width - padding * 2, height: height - padding * 2))
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = rep.cgImage, let png = CaptureImage.pngData(cg) else { return nil }
        return PinPicture(cgImage: cg, png: png)
    }

    private func floatImage(_ item: ClipboardItem) {
        let cap = configStore.config.capture
        guard cap.enabled, cap.enableScreenPins else { return }
        if item.kind == .image {
            guard let url = store.imageURL(for: item),
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                NSSound.beep()
                return
            }
            let ext = url.pathExtension.lowercased()
            let png = (ext == "png") ? data : ClipboardImage.firstFramePNG(from: data)
            guard let png, let picture = PinPicture(png: png) else {
                NSSound.beep()
                return
            }
            if !model.isWindowPinned { hide() }
            ScreenPins.shared.show(picture)
            return
        }
        if item.isImageFilesOnly, let urls = item.fileURLs {
            var shown = 0
            for url in urls.prefix(6) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateImageAtIndex(source, 0, nil),
                      let png = CaptureImage.pngData(cg),
                      let picture = PinPicture(cgImage: cg, png: png) else { continue }
                if shown == 0 && !model.isWindowPinned { hide() }
                ScreenPins.shared.show(picture)
                shown += 1
            }
            if shown == 0 { NSSound.beep() }
        }
    }

    private func openLightbox(for item: ClipboardItem) {
        guard let panel = _panel, panel.isVisible else { return }
        if item.kind == .image, let url = store.imageURL(for: item) {
            let dims = (item.imageWidth != nil && item.imageHeight != nil)
                ? "\(item.imageWidth!)×\(item.imageHeight!)"
                : ""
            let title = dims.isEmpty ? L("图片") : L("图片 %@", dims)
            lightbox.show(url: url, title: title, beside: panel)
        } else if item.isImageFilesOnly, let url = item.fileURLs?.first, FileManager.default.fileExists(atPath: url.path) {
            lightbox.show(url: url, title: url.lastPathComponent, beside: panel)
        }
    }

    private func syncLightbox(with item: ClipboardItem?) {
        guard lightboxLoaded, lightbox.isVisible, let panel = _panel, panel.isVisible else { return }
        guard let item, !item.isMasked else {
            if lightboxLoaded { lightbox.close() }
            return
        }
        if item.kind == .image, let url = store.imageURL(for: item) {
            let dims = (item.imageWidth != nil && item.imageHeight != nil)
                ? "\(item.imageWidth!)×\(item.imageHeight!)"
                : ""
            let title = dims.isEmpty ? L("图片") : L("图片 %@", dims)
            lightbox.update(url: url, title: title, beside: panel)
        } else if item.isImageFilesOnly, let url = item.fileURLs?.first, FileManager.default.fileExists(atPath: url.path) {
            lightbox.update(url: url, title: url.lastPathComponent, beside: panel)
        } else {
            if lightboxLoaded { lightbox.close() }
        }
    }

    /// 将敏感文本（如群组邀请码）写入本机剪贴板，不记入剪贴板历史，也不向其他设备广播。
    func copySensitiveTextLocally(_ text: String) {
        let pbItem = NSPasteboardItem()
        pbItem.setString(text, forType: .string)
        pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pbItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        _ = replacePasteboard(with: [pbItem])
    }

    private func handleRemoteEvent(_ event: RemoteClipboardEvent) {
        let cfg = configStore.config.clipboard
        guard cfg.enabled else { return }
        switch event {
        case .text(let text, let fingerprint, let deviceID, let deviceName, let platform, let shouldWrite):
            let capture = ClipboardCapture(
                kind: .text,
                text: text,
                fingerprint: fingerprint,
                sourceDeviceID: deviceID,
                sourceDeviceName: deviceName,
                sourcePlatform: platform
            )
            store.add(capture, maxItems: cfg.maxItems, maxDays: cfg.maxDays, keepDuplicates: cfg.keepDuplicates)
            if shouldWrite {
                let pbItem = NSPasteboardItem()
                pbItem.setString(text, forType: .string)
                _ = replacePasteboard(with: [pbItem])
            }

        case .image(let png, let width, let height, let fingerprint, let deviceID, let deviceName, let platform, let shouldWrite):
            let capture = ClipboardCapture(
                kind: .image,
                png: png,
                imageSize: CGSize(width: width, height: height),
                fingerprint: fingerprint,
                sourceDeviceID: deviceID,
                sourceDeviceName: deviceName,
                sourcePlatform: platform
            )
            store.add(capture, maxItems: cfg.maxItems, maxDays: cfg.maxDays, keepDuplicates: cfg.keepDuplicates)
            if shouldWrite {
                let pbItem = NSPasteboardItem()
                pbItem.setData(png, forType: .png)
                let provider = LazyTIFFProvider(png: png)
                pbItem.setDataProvider(provider, forTypes: [.tiff])
                _ = replacePasteboard(with: [pbItem], tiffProvider: provider)
            }

        case .filesManifest(let info, let fingerprint, let platform):
            let capture = ClipboardCapture(
                kind: .files,
                fingerprint: fingerprint,
                sourceDeviceID: info.originDeviceID,
                sourceDeviceName: info.originDeviceName,
                sourcePlatform: platform,
                remoteFiles: info
            )
            store.add(capture, maxItems: cfg.maxItems, maxDays: cfg.maxDays, keepDuplicates: cfg.keepDuplicates)
            if !SelfTest.isRequested && sync.shouldNotifyIncomingFiles(for: info) {
                fileToast.show(info: info, platform: platform)
            }

        case .filesReady(let transferID, let localURLs, _, let shouldWrite):
            store.completeRemoteFiles(transferID: transferID, localURLs: localURLs)
            if shouldWrite, !localURLs.isEmpty {
                _ = replacePasteboard(with: localURLs.map { $0 as NSURL })
            }
        }
    }

    func toggleRecordingPause() {
        guard configStore.config.clipboard.enabled else { return }
        setRecordingPaused(!isRecordingPaused)
    }

    func setRecordingPaused(_ paused: Bool) {
        guard configStore.config.clipboard.enabled else { return }
        guard isRecordingPaused != paused else { return }
        isRecordingPaused = paused
        if modelLoaded { model.recordingPaused = paused }
        updateRecording()
    }

    private func updateRecording() {
        if configStore.config.clipboard.enabled && !isRecordingPaused { watcher.start() }
        else { watcher.stop() }
    }

    var isVisible: Bool { _panel?.isVisible == true }
    /// 自测用
    var query: String { model.query }
    var confirmingClear: Bool { model.confirmingClear }
    /// 自测用：“全部清除”按钮上的一点，屏幕坐标（左上角为原点）
    var clearButtonPoint: CGPoint {
        guard let frame = _panel?.frame else { return .zero }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let halfHeader = ClipboardPanelView.searchBarHeight / 2
        let y = model.opensAbove ? frame.minY + halfHeader : frame.maxY - halfHeader
        return CGPoint(x: frame.maxX - 16 - 20, y: primaryHeight - y)
    }
    /// 面板里当前显示的条目（自测用）。
    var visibleResults: [ClipboardItem] { model.results }

    /// 从文件搜索框里打开（Win+V）时：面板靠着搜索框，选中的文字直接填进搜索框，Esc 回到搜索框。
    struct Host {
        /// 面板所贴靠的搜索栏（AppKit 坐标）
        let anchor: NSRect
        /// 选中的文字（非文字条目是 nil）
        let insert: (String?) -> Void
        /// 按 Esc 或再按 Win+V 关掉
        let back: () -> Void
        /// 点了别的地方，面板自己关掉
        let resigned: () -> Void
    }

    private func savedPanelSize() -> NSSize {
        guard !SelfTest.isRequested else { return ClipboardPanel.size }
        let defaults = UserDefaults.standard
        let w = defaults.double(forKey: Self.panelWidthKey)
        let h = defaults.double(forKey: Self.panelHeightKey)
        let width = w >= 340 && w <= 640 ? CGFloat(w) : ClipboardPanel.size.width
        let height = h >= 280 && h <= 780 ? CGFloat(h) : ClipboardPanel.size.height
        return NSSize(width: width, height: height)
    }

    private func persistPanelSize(_ size: NSSize) {
        guard !SelfTest.isRequested else { return }
        let listWidth = model.isPreviewOpen ? max(340, size.width - ClipboardPanel.previewWidth) : size.width
        let clampedW = min(max(listWidth, 340), 640)
        let clampedH = min(max(size.height, 280), 780)
        UserDefaults.standard.set(Double(clampedW), forKey: Self.panelWidthKey)
        UserDefaults.standard.set(Double(clampedH), forKey: Self.panelHeightKey)
    }

    func show(in host: Host? = nil, at pointer: CGPoint = NSEvent.mouseLocation) {
        let cfg = configStore.config.clipboard
        guard cfg.enabled else { return }
        cancelIdleTearDown()
        pendingPaste = nil
        // 已经开着：放到前面就行，保留正在输入的查询
        if let panel = _panel, panel.isVisible {
            panel.allowKey = true
            panel.makeKeyAndOrderFront(nil)
            return
        }
        let frontApp = NSWorkspace.shared.frontmostApplication
        if let pid = frontApp?.processIdentifier, pid != ProcessInfo.processInfo.processIdentifier {
            lastExternalPID = pid
        }
        let target = host == nil
            ? frontApp.map { ClipboardPasteTarget(pid: $0.processIdentifier) }
            : nil
        pasteTarget = target
        let placement = placement(at: pointer, beside: host?.anchor, pasteTarget: target)
        watcher.recordPendingChange()
        syncModelPreferences(from: cfg)
        model.setActive(true)
        let shouldPin = host == nil && cfg.openPinned
        let shouldRestorePreview = cfg.restorePreview && lastPreviewWasOpen
        model.prepareForShow(
            opensAbove: placement.opensAbove,
            restorePreview: shouldRestorePreview,
            wasPreviewOpen: lastPreviewWasOpen,
            openPinned: shouldPin,
            initialTabKey: cfg.defaultOpenFilter
        )
        model.showsQuickPasteNumbers = NSEvent.modifierFlags.contains(.option)
        self.host = host
        previewOffset = nil
        let panel = ensurePanel()
        panel.allowKey = true
        panel.setFrame(placement.frame, display: false)
        FrontAppTracker.shared.clipboardPanelActive.set(true)
        panel.makeKeyAndOrderFront(nil)
        if model.isPreviewOpen {
            resizeForPreview(true)
        }
        installKeyMonitor()
    }

    /// Esc、再按一次 Win+V：关掉；从搜索框打开的回到搜索框
    func close() {
        if modelLoaded { model.isWindowPinned = false }
        let host = self.host
        self.host = nil
        hide()
        host?.back()
    }

    /// 关掉。从搜索框打开的，告诉它面板没了（点了别处、在设置里关掉了剪贴板历史），它自己决定接着用还是一起关
    func hide() {
        fileAction?.cancel()
        fileAction = nil
        imageUtilityTask?.cancel()
        imageUtilityTask = nil
        let host = self.host
        self.host = nil
        pasteTarget = nil
        removeKeyMonitor()
        FrontAppTracker.shared.clipboardPanelActive.set(false)
        if lightboxLoaded { lightbox.close() }
        if modelLoaded {
            lastPreviewWasOpen = model.isPreviewOpen
            model.rememberCurrentTab()
            model.isWindowPinned = false
            model.hoveredID = nil
            hoverPreview.cancel()
        }
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
            self.resizeObserver = nil
        }
        if let activeAppObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activeAppObserver)
            self.activeAppObserver = nil
        }
        if let panel = _panel {
            pendingPaste = nil
            if modelLoaded { model.cancelTextCopy() }
            panel.onBecomeKey = nil
            panel.onResignKey = nil
            panel.allowKey = true
            panel.endEditing(for: nil)
            panel.orderOut(nil)
            if modelLoaded { model.setPreviewOpen(false) }
            scheduleIdleTearDown()
        }
        if modelLoaded {
            model.clearTransientState()
        }
        store.releaseTransientCaches()
        if let count = tiffProviderChangeCount, pasteboard.changeCount != count {
            tiffProvider = nil
            tiffProviderChangeCount = nil
        }
        AppInfo.clearIconCache()
        host?.resigned()
    }

    private func cancelIdleTearDown() {
        idleTearDownWork?.cancel()
        idleTearDownWork = nil
    }

    private func scheduleIdleTearDown() {
        cancelIdleTearDown()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isVisible else { return }
            self.tearDownPanel()
        }
        idleTearDownWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleTearDownDelay, execute: work)
    }

    private func tearDownPanel() {
        cancelIdleTearDown()
        guard let panel = _panel else { return }
        panel.onBecomeKey = nil
        panel.onResignKey = nil
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
        _panel = nil
        MemoryReclaimer.scheduleRelief()
    }

    /// 系统内存压力触发时清理闲置剪贴板缓存。
    func releaseIdleMemory() {
        guard !isVisible else { return }
        tearDownPanel()
        if lightboxLoaded { lightbox.close() }
        if modelLoaded {
            model.thumbnails.removeAll()
            model.previews.removeAll()
        }
        store.releaseTransientCaches()
        store.clearUndoStack()
        if let count = tiffProviderChangeCount, pasteboard.changeCount != count {
            tiffProvider = nil
            tiffProviderChangeCount = nil
        }
    }

    /// 把选中的条目放进剪贴板，再模拟 ⌘V 粘贴到原来的应用里。
    func paste(_ item: ClipboardItem) {
        paste(item, usedIDs: [item.id])
    }

    private func pasteLiteral(_ item: ClipboardItem) {
        var targetItem = item
        if configStore.config.clipboard.pastePlainByDefault, targetItem.kind == .text {
            targetItem.extraFiles = [:]
        }
        paste(targetItem, usedIDs: [item.id], expandSnippets: false)
    }

    private func publishSnippetRegistry(entries: [SnippetTriggerEntry]) {
        let cfg = configStore.config.clipboard
        SnippetTriggerRegistry.shared.set(SnippetTriggerSnapshot(
            enabled: cfg.enabled && cfg.enableGlobalSnippetExpansion,
            entries: entries
        ))
    }

    func expandSnippet(itemID: UUID, triggerLength: Int) {
        let cfg = configStore.config.clipboard
        guard cfg.enabled,
              cfg.enableGlobalSnippetExpansion,
              pasteboard.name == .general,
              Permissions.accessibility,
              triggerLength > 0 else { return }
        guard !FocusInspector().isSecureTextFieldFocused() else { return }
        guard let item = store.items.first(where: { $0.id == itemID }),
              item.kind == .text,
              !item.isMasked,
              item.isProtected,
              let trigger = item.snippetTrigger,
              !trigger.isEmpty,
              let rawText = store.fullText(for: item) else { return }

        let expanded: String
        if cfg.enableSnippetVariables && ClipboardSnippetExpander.containsPlaceholders(rawText) {
            let currentClipboard = pasteboard.string(forType: .string)
            let safeClipboard = (currentClipboard == rawText) ? nil : currentClipboard
            expanded = ClipboardSnippetExpander.expand(rawText, clipboard: safeClipboard)
        } else {
            expanded = rawText
        }

        let previousSnapshot = Self.snapshotPasteboard(pasteboard)
        let pbItem = NSPasteboardItem()
        guard pbItem.setString(expanded, forType: .string) else { return }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self else { return }
            Synthetic.afterModifiersReleased(timeout: 0.25) { [weak self] in
                guard let self else { return }
                for _ in 0..<triggerLength {
                    Synthetic.tap(KeyStroke(KeyCode.backspace))
                }
                guard self.replacePasteboard(with: [pbItem]) else { return }
                let writtenChangeCount = self.pasteboard.changeCount
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [weak self] in
                    guard let self, self.pasteboard.changeCount == writtenChangeCount else { return }
                    Synthetic.tap(KeyStroke(KeyCode.v, .maskCommand))
                    self.store.markUsed([itemID], keepPlace: true)
                    EnhancementHUD.shared.show(
                        symbol: "text.badge.checkmark",
                        text: L("已展开 %@", trigger),
                        duration: 0.9
                    )
                    if !previousSnapshot.isEmpty {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in
                            guard let self, self.pasteboard.changeCount == writtenChangeCount else { return }
                            Self.restorePasteboard(self.pasteboard, from: previousSnapshot)
                            self.watcher.noteOwnWrite()
                        }
                    }
                }
            }
        }
    }

    private static func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return [] }
        let maxSnapshotBytes = 8 * 1024 * 1024
        var totalBytes = 0
        var result: [[(NSPasteboard.PasteboardType, Data)]] = []
        for item in items {
            var pairs: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                if let data = item.data(forType: type) {
                    totalBytes += data.count
                    if totalBytes > maxSnapshotBytes {
                        return []
                    }
                    pairs.append((type, data))
                }
            }
            if !pairs.isEmpty {
                result.append(pairs)
            }
        }
        return result
    }

    private static func restorePasteboard(_ pasteboard: NSPasteboard, from snapshot: [[(NSPasteboard.PasteboardType, Data)]]) {
        guard !snapshot.isEmpty else { return }
        let items: [NSPasteboardItem] = snapshot.map { pairs in
            let item = NSPasteboardItem()
            for (type, data) in pairs {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
    }

    private func paste(_ item: ClipboardItem, usedIDs: [UUID], expandSnippets: Bool = true) {
        var effectiveItem = item
        if expandSnippets,
           item.kind == .text,
           !item.isMasked,
           item.isProtected,
           configStore.config.clipboard.enableSnippetVariables,
           let rawText = store.fullText(for: item),
           ClipboardSnippetExpander.containsPlaceholders(rawText) {
            let currentClipboard = pasteboard.string(forType: .string)
            let safeClipboard = (currentClipboard == rawText) ? nil : currentClipboard
            let expanded = ClipboardSnippetExpander.expand(rawText, clipboard: safeClipboard)
            if expanded != rawText {
                effectiveItem.text = expanded
                effectiveItem.textFile = nil
                effectiveItem.textByteCount = nil
                effectiveItem.extraFiles = [:]
            }
        }

        if let host {
            guard effectiveItem.kind == .text, let text = store.fullText(for: effectiveItem) else {
                model.showFeedback(L("文件搜索框只能粘贴文字"))
                return
            }
            self.host = nil
            hide()
            store.markUsed(usedIDs, keepPlace: configStore.config.clipboard.keepPlaceOnPaste)
            host.insert(text)
            return
        }
        prepareWrite(effectiveItem) { [weak self] in self?.pasteWrittenItems(usedIDs) }
    }

    private func pasteWrittenItems(_ usedIDs: [UUID]) {
        let keepPlace = configStore.config.clipboard.keepPlaceOnPaste
        let count = pasteboard.changeCount
        let pinned = modelLoaded && model.isWindowPinned

        if pinned {
            // 钉住窗口连续粘贴：不关闭面板，短暂将焦点交还目标应用后发送 ⌘V。
            store.markUsed(usedIDs, keepPlace: keepPlace)
            guard pasteboard.name == .general, Permissions.accessibility else { return }
            let targetPID: pid_t? = {
                if let front = NSWorkspace.shared.frontmostApplication,
                   front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    return front.processIdentifier
                }
                if let saved = pasteTarget?.pid, saved != ProcessInfo.processInfo.processIdentifier {
                    return saved
                }
                return lastExternalPID
            }()
            guard let pid = targetPID,
                  let targetApp = NSRunningApplication(processIdentifier: pid) else { return }
            let request = UUID()
            pendingPaste = request
            hoverPreview.cancel()
            if lightboxLoaded { lightbox.close() }
            FrontAppTracker.shared.clipboardPanelActive.set(false)
            if let panel = _panel {
                panel.allowKey = false
                panel.endEditing(for: nil)
                if panel.isKeyWindow {
                    // 非激活面板成为 key 后，orderOut 会让窗口服务立刻把键盘焦点交回前台应用，再以非 key 浮在最前。
                    panel.orderOut(nil)
                    panel.orderFront(nil)
                }
            }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                targetApp.activate()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                Synthetic.afterModifiersReleased {
                    guard let self, self.pendingPaste == request else { return }
                    self.pendingPaste = nil
                    defer { self._panel?.allowKey = true }
                    guard self.pasteboard.changeCount == count,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                          self.pasteboard.changeCount == count else { return }
                    Synthetic.tap(KeyStroke(KeyCode.v, .maskCommand))
                }
            }
            return
        }

        let target = pasteTarget
        hide()
        store.markUsed(usedIDs, keepPlace: keepPlace)
        guard pasteboard.name == .general, let target, Permissions.accessibility else { return }
        let request = UUID()
        pendingPaste = request
        // 等面板消失、原来的窗口重新接收键盘输入，并且用户松开修饰键之后再粘贴。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            Synthetic.afterModifiersReleased {
                guard let self, self.pendingPaste == request else { return }
                self.pendingPaste = nil
                guard self.pasteboard.changeCount == count, target.isCurrent,
                      self.pasteboard.changeCount == count else { return }
                Synthetic.tap(KeyStroke(KeyCode.v, .maskCommand))
            }
        }
    }

    private func copy(_ item: ClipboardItem) {
        prepareWrite(item) { [weak self] in self?.model.showFeedback(L("已复制")) }
    }

    private func copyRawText(_ text: String) {
        let pbItem = NSPasteboardItem()
        pbItem.setString(text, forType: .string)
        if replacePasteboard(with: [pbItem]) {
            model.showFeedback(L("已复制 %@", String(text.prefix(24))))
        } else {
            model.showFeedback(L("未能写入剪贴板"))
        }
    }

    /// 文件引用可能指向慢速磁盘、断开的卷或尚未拉取的远端设备。等待时保留面板和现有剪贴板。
    private func prepareWrite(_ item: ClipboardItem, completed: @escaping () -> Void) {
        fileAction?.cancel()
        fileAction = nil
        guard item.kind == .files else {
            if write(item) { completed() }
            else { model.showFeedback(L("未能写入剪贴板")) }
            return
        }
        if item.isPendingRemoteFiles, let remote = item.remoteFiles {
            let progressMessage = L("正在从 %@ 接收文件…", remote.originDeviceName)
            model.showFeedback(progressMessage, autoDismiss: false)
            fileAction = Task { [weak self] in
                guard let self else { return }
                let progressWatch = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 150_000_000)
                        guard let self, !Task.isCancelled else { break }
                        if let prog = self.sync.activeTransfers[remote.transferID] {
                            self.model.showFeedback(
                                L("正在从 %@ 接收文件… %ld%%", remote.originDeviceName, prog.percent),
                                autoDismiss: false
                            )
                        }
                    }
                }
                defer { progressWatch.cancel() }
                do {
                    let urls = try await self.sync.pullRemoteFiles(info: remote)
                    guard !Task.isCancelled else { return }
                    self.fileAction = nil
                    self.store.completeRemoteFiles(transferID: remote.transferID, localURLs: urls)
                    if !urls.isEmpty, self.replacePasteboard(with: urls.map { $0 as NSURL }) {
                        self.model.clearFeedback()
                        completed()
                    } else {
                        self.model.showFeedback(L("未能写入剪贴板"))
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.fileAction = nil
                    self.model.showFeedback(error.localizedDescription)
                }
            }
            return
        }
        let urls = item.fileURLs ?? []
        let changeCount = pasteboard.changeCount
        let checkingMessage = L("正在检查文件…")
        model.showFeedback(checkingMessage, autoDismiss: false)
        fileAction = Task { [weak self] in
            let available = await Self.filesAvailable(urls)
            guard let self, !Task.isCancelled else { return }
            fileAction = nil
            guard store.items.contains(where: { $0.id == item.id }) else {
                model.clearFeedbackIf(checkingMessage)
                return
            }
            guard available else { model.showFeedback(L("部分文件已移动、删除或暂不可用")); return }
            guard pasteboard.changeCount == changeCount else {
                model.showFeedback(L("剪贴板已更改，请重试"))
                return
            }
            if replacePasteboard(with: urls.map { $0 as NSURL }) {
                model.clearFeedbackIf(checkingMessage)
                completed()
            } else {
                model.showFeedback(L("未能写入剪贴板"))
            }
        }
    }

    static func filesAvailable(_ urls: [URL]) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            guard !urls.isEmpty else { return false }
            let fm = FileManager.default
            for url in urls {
                if Task.isCancelled { return false }
                guard url.isFileURL, fm.fileExists(atPath: url.path) else { return false }
            }
            return true
        }.value
    }

    /// 写进剪贴板。图片文件丢失等原因写不了时返回 false，这时不能再粘贴，否则会贴出剪贴板里原有的东西。
    private func write(_ item: ClipboardItem) -> Bool {
        let pbItem = NSPasteboardItem()
        var pendingProvider: LazyTIFFProvider?
        switch item.kind {
        case .text:
            pbItem.setString(store.fullText(for: item) ?? "", forType: .string)
            for (type, data) in store.extraData(for: item) {
                pbItem.setData(data, forType: NSPasteboard.PasteboardType(type))
            }
        case .image:
            guard let url = store.imageURL(for: item), let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                Log.clipboard.error("找不到图片文件，无法写入剪贴板")
                return false
            }
            let ext = url.pathExtension.lowercased()
            if ext == "gif" {
                pbItem.setData(data, forType: ClipboardWatcher.gifPasteboardType)
                if let png = ClipboardImage.firstFramePNG(from: data) {
                    pbItem.setData(png, forType: .png)
                    let provider = LazyTIFFProvider(png: png)
                    pendingProvider = provider
                    pbItem.setDataProvider(provider, forTypes: [.tiff])
                }
            } else if ext == "tiff" {
                pbItem.setData(data, forType: .tiff)
                if let png = ClipboardImage.png(fromTIFF: data) { pbItem.setData(png, forType: .png) }
            } else {
                pbItem.setData(data, forType: .png)
                // 按需生成 TIFF，避免粘贴高分辨率 PNG 时在主线程同步展开数十 MB 位图。
                let provider = LazyTIFFProvider(png: data)
                pendingProvider = provider
                pbItem.setDataProvider(provider, forTypes: [.tiff])
            }
        case .files:
            return false
        }
        return replacePasteboard(with: [pbItem], tiffProvider: pendingProvider)
    }

    private func replacePasteboard(with objects: [NSPasteboardWriting], tiffProvider newProvider: LazyTIFFProvider? = nil) -> Bool {
        tiffProvider = newProvider
        tiffProviderChangeCount = nil
        pasteboard.clearContents()
        guard pasteboard.writeObjects(objects) else {
            tiffProvider = nil
            return false
        }
        tiffProviderChangeCount = newProvider == nil ? nil : pasteboard.changeCount
        watcher.noteOwnWrite()
        return true
    }

    // MARK: - 面板

    private func makeModel() -> ClipboardPanelModel {
        modelLoaded = true
        let model = ClipboardPanelModel(store: store, pasteboard: pasteboard, sync: sync)
        model.recordingPaused = isRecordingPaused
        syncModelPreferences(from: configStore.config.clipboard, on: model)
        model.setActive(false)
        model.onPaste = { [weak self] item in self?.paste(item) }
        model.onPasteLiteral = { [weak self] item in self?.pasteLiteral(item) }
        model.onPasteBatch = { [weak self] items in self?.pasteBatch(items) }
        model.onPasteFilesBatch = { [weak self] items in self?.pasteFilesBatch(items) }
        model.onCopy = { [weak self] item in self?.copy(item) }
        model.onCopyRawText = { [weak self] text in self?.copyRawText(text) }
        model.onTransformText = { [weak self] item, kind, shouldPaste in
            self?.applyTransform(item, kind: kind, pasteAfter: shouldPaste)
        }
        model.onReplaceWithTransform = { [weak self] item, kind in
            self?.replaceWithTransform(item, kind: kind)
        }
        model.onPhoneShare = { [weak self] item in self?.shareToPhone(item) }
        model.onRecognizeBarcode = { [weak self] item in self?.recognizeBarcode(item) }
        model.onCutoutImage = { [weak self] item in self?.cutoutImage(item) }
        model.onCopyCompressedJPEG = { [weak self] item in self?.copyCompressedJPEG(item) }
        model.onCopyLogical1x = { [weak self] item in self?.copyLogical1xImage(item) }
        model.onSaveToDownloads = { [weak self] item in self?.saveToDownloads(item) }
        model.onSaveFiles = { [weak self] items, merged in self?.saveAsFiles(items, merged: merged) }
        model.onOpenExternal = { [weak self] item in self?.openExternal(item) }
        model.onEditImage = { [weak self] item in self?.editImage(item) }
        model.onOpenLightbox = { [weak self] item in self?.openLightbox(for: item) }
        model.onSelectionChanged = { [weak self] item in self?.syncLightbox(with: item) }
        model.onWindowPinChanged = { [weak self] pinned in
            guard let self else { return }
            if pinned {
                self.hoverPreview.cancel()
            }
        }
        model.onBatchSeparatorChanged = { [weak self] sep in
            self?.configStore.config.clipboard.batchSeparator = sep
        }
        model.onDefaultOpenFilterChanged = { [weak self] key in
            self?.configStore.config.clipboard.defaultOpenFilter = key
        }
        model.onSendToDevice = { [weak self] item, targetDeviceID in
            guard let self else { return }
            var sendItem = item
            if sendItem.kind == .text, sendItem.textFile != nil, let full = self.store.fullText(for: sendItem) {
                sendItem.text = full
                sendItem.textFile = nil
                sendItem.textByteCount = nil
            }
            self.sync.sendHistoryItem(sendItem, store: self.store, targetDeviceID: targetDeviceID)
            if let targetDeviceID,
               let peer = self.sync.connectedPeers.first(where: { $0.deviceID == targetDeviceID }) {
                self.model.showFeedback(L("已发送到 %@", peer.deviceName))
            } else {
                self.model.showFeedback(L("已发送到所有在线设备"))
            }
        }
        model.onCopiedToPasteboard = { [weak self] in self?.watcher.noteOwnWrite() }
        model.onPreviewChange = { [weak self] open in self?.resizeForPreview(open) }
        model.onHoverChange = { [weak self] id in self?.updateHoverPreview(id) }
        store.onRemoveFiles = { [weak model] urls in
            for url in urls {
                model?.thumbnails.remove(url)
                model?.previews.remove(url)
            }
        }
        model.onFloat = { [weak self] item in self?.floatImage(item) }
        model.onFloatText = { [weak self] item in self?.floatText(item) }
        model.onClose = { [weak self] in self?.close() }
        return model
    }

    // MARK: - 智能转换、二维码识别、压缩与扫码传手机

    private func applyTransform(_ item: ClipboardItem, kind: ClipboardTransformKind, pasteAfter: Bool) {
        guard item.kind == .text, !item.isMasked, let text = store.fullText(for: item),
              let result = ClipboardTransforms.apply(kind, to: text) else {
            model.showFeedback(L("无法执行此转换"))
            return
        }
        if pasteAfter {
            var transformed = item
            transformed.text = result
            transformed.textFile = nil
            transformed.textByteCount = nil
            transformed.extraFiles = [:]
            paste(transformed, usedIDs: [item.id], expandSnippets: false)
        } else {
            let pbItem = NSPasteboardItem()
            pbItem.setString(result, forType: .string)
            if replacePasteboard(with: [pbItem]) {
                model.showFeedback(L("已复制：%@", kind.title))
            } else {
                model.showFeedback(L("未能写入剪贴板"))
            }
        }
    }

    private func replaceWithTransform(_ item: ClipboardItem, kind: ClipboardTransformKind) {
        guard item.kind == .text, !item.isMasked, let text = store.fullText(for: item),
              let result = ClipboardTransforms.apply(kind, to: text) else {
            model.showFeedback(L("无法执行此转换"))
            return
        }
        let outcome = store.updateText(
            result,
            for: item.id,
            allowDuplicate: configStore.config.clipboard.keepDuplicates
        )
        switch outcome {
        case .updated:
            model.showFeedback(L("已替换为：%@", kind.title))
        case .unchanged:
            model.showFeedback(L("内容未变化"))
        case .duplicate:
            model.showFeedback(L("历史里已有完全相同的文字"))
        case .empty, .unsupported:
            model.showFeedback(L("无法修改此条目"))
        }
    }

    private func resolveImageURL(for item: ClipboardItem) -> URL? {
        if item.kind == .image {
            return store.imageURL(for: item)
        }
        if item.isImageFilesOnly, item.fileCount == 1 {
            return item.fileURLs?.first
        }
        return nil
    }

    private func shareToPhone(_ item: ClipboardItem) {
        guard configStore.config.clipboard.phoneShareEnabled else { return }
        guard !item.isMasked else {
            NSSound.beep()
            return
        }
        if item.kind == .text {
            guard let text = store.fullText(for: item), !text.isEmpty else {
                NSSound.beep()
                return
            }
            if !model.isWindowPinned { hide() }
            PhoneSharePresenter.show(text: text)
            return
        }
        if item.kind == .image {
            guard let url = store.imageURL(for: item) else {
                NSSound.beep()
                return
            }
            imageUtilityTask?.cancel()
            imageUtilityTask = Task { [weak self] in
                let loaded = await Task.detached(priority: .userInitiated) { () -> (Data, String)? in
                    guard let raw = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                    let ext = url.pathExtension.lowercased()
                    if ext == "tiff" {
                        guard let png = ClipboardImage.png(fromTIFF: raw) else { return nil }
                        return (png, "image.png")
                    }
                    let name = ext.isEmpty ? "image.png" : "image.\(ext)"
                    return (raw, name)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.imageUtilityTask = nil
                guard let (data, filename) = loaded else {
                    NSSound.beep()
                    return
                }
                if !self.model.isWindowPinned { self.hide() }
                PhoneSharePresenter.show(imageData: data, filename: filename)
            }
            return
        }
        if item.kind == .files, !item.isPendingRemoteFiles,
           let urls = item.fileURLs, urls.count == 1, let url = urls.first {
            if !model.isWindowPinned { hide() }
            PhoneSharePresenter.show(fileURL: url)
        }
    }

    private func recognizeBarcode(_ item: ClipboardItem) {
        guard let url = resolveImageURL(for: item) else {
            NSSound.beep()
            return
        }
        imageUtilityTask?.cancel()
        model.showFeedback(L("正在识别二维码…"), autoDismiss: false)
        imageUtilityTask = Task { [weak self] in
            let barcodes = await Task.detached(priority: .userInitiated) { () -> [CapturedBarcode] in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    return []
                }
                return CaptureBarcode.recognize(in: cg, isCancelled: { Task.isCancelled })
            }.value
            guard let self, !Task.isCancelled else { return }
            self.imageUtilityTask = nil
            guard let first = barcodes.first else {
                self.model.showFeedback(L("未识别到二维码或条形码"))
                return
            }
            let payload = barcodes.count == 1 ? first.payload : barcodes.map(\.payload).joined(separator: "\n")
            let pbItem = NSPasteboardItem()
            pbItem.setString(payload, forType: .string)
            guard self.replacePasteboard(with: [pbItem]) else {
                self.model.showFeedback(L("未能写入剪贴板"))
                return
            }
            let preview = String(first.payload.prefix(28))
            if first.isWebURL, let linkURL = URL(string: first.payload) {
                self.model.showFeedback(L("已复制二维码链接：%@", preview), actionURL: linkURL)
            } else {
                self.model.showFeedback(L("已复制二维码内容：%@", preview))
            }
        }
    }

    private func copyCompressedJPEG(_ item: ClipboardItem) {
        guard let url = resolveImageURL(for: item) else {
            NSSound.beep()
            return
        }
        imageUtilityTask?.cancel()
        model.showFeedback(L("正在压缩图片…"), autoDismiss: false)
        imageUtilityTask = Task { [weak self] in
            let jpeg = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let raw = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                return ClipboardTransforms.compressedJPEGData(from: raw, quality: 0.82, maxScale1x: 1.0)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.imageUtilityTask = nil
            guard let jpeg else {
                self.model.showFeedback(L("压缩图片失败"))
                return
            }
            let pbItem = NSPasteboardItem()
            pbItem.setData(jpeg, forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier))
            let provider = LazyTIFFProvider(png: jpeg)
            pbItem.setDataProvider(provider, forTypes: [.tiff])
            if self.replacePasteboard(with: [pbItem], tiffProvider: provider) {
                let kb = max(1, jpeg.count / 1024)
                self.model.showFeedback(L("已复制轻量 JPG（%ld KB）", kb))
            } else {
                self.model.showFeedback(L("未能写入剪贴板"))
            }
        }
    }

    private func copyLogical1xImage(_ item: ClipboardItem) {
        guard let url = resolveImageURL(for: item) else {
            NSSound.beep()
            return
        }
        let scale = (_panel?.screen ?? NSScreen.main)?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 2.0
        imageUtilityTask?.cancel()
        imageUtilityTask = Task { [weak self] in
            let png1x = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let raw = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                return ClipboardTransforms.downscaledPNG1x(from: raw, scale: scale)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.imageUtilityTask = nil
            guard let png1x else {
                self.model.showFeedback(L("按 1x 复制图片失败"))
                return
            }
            let pbItem = NSPasteboardItem()
            pbItem.setData(png1x, forType: .png)
            let provider = LazyTIFFProvider(png: png1x)
            pbItem.setDataProvider(provider, forTypes: [.tiff])
            if self.replacePasteboard(with: [pbItem], tiffProvider: provider) {
                self.model.showFeedback(L("已按 1x 尺寸复制图片"))
            } else {
                self.model.showFeedback(L("未能写入剪贴板"))
            }
        }
    }

    private func cutoutImage(_ item: ClipboardItem) {
        guard let url = resolveImageURL(for: item) else {
            NSSound.beep()
            return
        }
        imageUtilityTask?.cancel()
        model.showFeedback(L("正在抠图…"), autoDismiss: false)
        imageUtilityTask = Task { [weak self] in
            let cutoutPNG = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    return nil
                }
                return CaptureCutout.removeBackgroundPNG(from: cg, isCancelled: { Task.isCancelled })
            }.value
            guard let self, !Task.isCancelled else { return }
            self.imageUtilityTask = nil
            guard let cutoutPNG else {
                self.model.showFeedback(L("未检测到可抠出的前景主体"))
                return
            }
            let pbItem = NSPasteboardItem()
            pbItem.setData(cutoutPNG, forType: .png)
            let provider = LazyTIFFProvider(png: cutoutPNG)
            pbItem.setDataProvider(provider, forTypes: [.tiff])
            if self.replacePasteboard(with: [pbItem], tiffProvider: provider) {
                self.model.showFeedback(L("已抠图并复制透明 PNG"))
            } else {
                self.model.showFeedback(L("未能写入剪贴板"))
            }
        }
    }

    func pasteBatch(_ items: [ClipboardItem]) {
        guard var combined = items.first else { return }
        let sep = configStore.config.clipboard.batchSeparator.value
        let parts: [String] = items.compactMap { item in
            if item.kind == .text { return store.fullText(for: item) }
            if item.kind == .files, let urls = item.fileURLs, !urls.isEmpty {
                return urls.map(\.path).joined(separator: sep)
            }
            return nil
        }
        guard !parts.isEmpty else { return }
        var remaining = ClipboardWatcher.maxTextBytes - max(0, parts.count - 1) * sep.utf8.count
        for part in parts {
            remaining -= part.utf8.count
            if remaining < 0 {
                model.showFeedback(L("合并内容太长，请减少选择的条目"))
                return
            }
        }
        combined.kind = .text
        combined.text = parts.joined(separator: sep)
        combined.textFile = nil
        combined.textByteCount = nil
        combined.extraFiles = [:]
        paste(combined, usedIDs: items.map(\.id))
    }

    private func pasteFilesBatch(_ items: [ClipboardItem]) {
        let urls = items.flatMap { $0.fileURLs ?? [] }
        guard !urls.isEmpty else { return }
        fileAction?.cancel()
        fileAction = nil
        let usedIDs = items.map(\.id)
        let changeCount = pasteboard.changeCount
        let checkingMessage = L("正在检查文件…")
        model.showFeedback(checkingMessage, autoDismiss: false)
        fileAction = Task { [weak self] in
            let available = await Self.filesAvailable(urls)
            guard let self, !Task.isCancelled else { return }
            self.fileAction = nil
            guard available else { self.model.showFeedback(L("部分文件已移动、删除或暂不可用")); return }
            guard self.pasteboard.changeCount == changeCount else {
                self.model.showFeedback(L("剪贴板已更改，请重试"))
                return
            }
            if self.replacePasteboard(with: urls.map { $0 as NSURL }) {
                self.model.clearFeedbackIf(checkingMessage)
                self.pasteWrittenItems(usedIDs)
            } else {
                self.model.showFeedback(L("未能写入剪贴板"))
            }
        }
    }

    private func ensurePanel() -> ClipboardPanel {
        let panel: ClipboardPanel
        if let existing = _panel {
            panel = existing
        } else {
            let created = ClipboardPanel()
            _panel = created
            let host = NSHostingView(rootView: ClipboardPanelView(model: model))
            // 面板带隐藏的标题栏（为了圆角和阴影），不给它让位置，否则搜索框上面会空出一条
            host.safeAreaRegions = []
            host.sizingOptions = []
            created.contentView = host
            panel = created
        }
        panel.onBecomeKey = { [weak self] in
            guard let self, let panel = self._panel, panel.isVisible else { return }
            FrontAppTracker.shared.clipboardPanelActive.set(true)
        }
        panel.onResignKey = { [weak self] in
            guard let self else { return }
            FrontAppTracker.shared.clipboardPanelActive.set(false)
            if self.modelLoaded && self.model.isWindowPinned {
                self.hoverPreview.cancel()
                return
            }
            self.hide()
        }
        if resizeObserver == nil {
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didEndLiveResizeNotification,
                object: panel,
                queue: .main
            ) { [weak self, weak panel] _ in
                MainActor.assumeIsolated {
                    guard let self, let panel, panel.isVisible else { return }
                    self.persistPanelSize(panel.frame.size)
                }
            }
        }
        if activeAppObserver == nil {
            activeAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                    self?.lastExternalPID = app.processIdentifier
                }
            }
        }
        return panel
    }

    /// 面板快捷键在搜索框之前处理，组字时由输入法优先处理。
    private func installKeyMonitor() {
        removeKeyMonitor()
        let events: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            guard let self, let panel = self._panel else { return event }
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.type == .flagsChanged, panel.isKeyWindow {
                let want = mods.contains(.option)
                if self.model.showsQuickPasteNumbers != want {
                    self.model.showsQuickPasteNumbers = want
                }
            }
            // 允许在悬停预览浮窗中滚动或划词不立刻销毁悬停卡片。
            if event.window !== panel {
                if event.type == .keyDown, event.keyCode == KeyCode.escape, self.lightboxLoaded, self.lightbox.isVisible {
                    self.lightbox.close()
                    return nil
                }
                return event
            }
            if event.type != .flagsChanged && !self.hoverPreview.isPointerInside {
                self.hoverPreview.cancel()
            }
            guard event.type == .keyDown else { return event }
            let key = CGKeyCode(event.keyCode)
            if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return event }

            // 悬停预览划词后直接 ⌘C 复制或 Enter 粘贴选中片段。
            if let hoverExcerpt = self.hoverPreview.selectedText, !hoverExcerpt.isEmpty {
                if mods == .command && key == KeyCode.c {
                    if !event.isARepeat {
                        self.copyRawText(hoverExcerpt)
                        self.hoverPreview.cancel()
                    }
                    return nil
                }
                if mods.isEmpty && (key == KeyCode.returnKey || key == KeyCode.keypadEnter) {
                    if !event.isARepeat {
                        self.hoverPreview.cancel()
                        self.model.pasteTextSnippet(hoverExcerpt)
                    }
                    return nil
                }
            }

            if self.lightboxLoaded, self.lightbox.isVisible, key == KeyCode.escape, mods.isEmpty {
                self.lightbox.close()
                return nil
            }
            if self.model.isEditingText {
                if key == KeyCode.escape && mods.isEmpty {
                    self.model.cancelEditText()
                    return nil
                }
                if (key == KeyCode.returnKey || key == KeyCode.keypadEnter) && (mods == .command || mods == .control) {
                    if !event.isARepeat {
                        self.model.saveEditedText(allowDuplicate: self.configStore.config.clipboard.keepDuplicates)
                    }
                    return nil
                }
                return event
            }
            if self.model.isEditingNote {
                if key == KeyCode.escape, mods.isEmpty {
                    self.model.cancelNote()
                    return nil
                }
                return event
            }
            if self.model.isEditingTrigger {
                if key == KeyCode.escape, mods.isEmpty {
                    self.model.cancelTrigger()
                    return nil
                }
                return event
            }
            if self.model.isEditingGroup {
                if key == KeyCode.escape, mods.isEmpty {
                    self.model.cancelGroupEditor()
                    return nil
                }
                return event
            }

            if mods == .option, let index = Self.quickPasteKeys.firstIndex(of: key) {
                if !event.isARepeat { self.model.pasteVisibleRow(index + 1) }
                return nil
            }
            if mods.isEmpty, key == KeyCode.returnKey || key == KeyCode.keypadEnter,
               panel.firstResponder is ClipboardPreviewTextView, let item = self.model.selectedItem {
                if !event.isARepeat { self.model.pastePreview(item) }
                return nil
            }
            if key == KeyCode.escape, mods.isEmpty {
                self.model.cancel()
                return nil
            }
            if key == KeyCode.y, mods == .command {
                if !event.isARepeat {
                    if self.model.isPreviewOpen { self.model.cancel() }
                    else { self.model.setPreviewOpen(true) }
                }
                return nil
            }
            if key == KeyCode.t, mods == .command || mods == .control {
                if !event.isARepeat { self.model.toggleWindowPin() }
                return nil
            }
            if key == KeyCode.g, mods == .command || mods == .control {
                if !event.isARepeat { self.model.beginFindGroup() }
                return nil
            }
            if key == KeyCode.z, mods == .command, self.model.query.isEmpty, self.store.canUndo {
                if !event.isARepeat { self.model.undoDelete() }
                return nil
            }
            if key == KeyCode.a, mods == .command, self.model.query.isEmpty {
                if !event.isARepeat { self.model.selectAllVisible() }
                return nil
            }
            if key == KeyCode.e, mods == .command || mods == .control, let item = self.model.selectedItem {
                if !event.isARepeat {
                    if item.kind == .text && !item.isMasked {
                        self.model.beginEditText(item)
                    } else if item.kind == .image || (item.isImageFilesOnly && item.fileCount == 1) {
                        self.editImage(item)
                    }
                }
                return nil
            }
            if key == KeyCode.s, mods == .command || mods == .control {
                let targets = self.model.activeItemsForAction
                if !targets.isEmpty, !event.isARepeat {
                    self.saveAsFiles(targets, merged: false)
                }
                return nil
            }
            if (key == KeyCode.upArrow || key == KeyCode.downArrow), mods == .shift {
                let delta = key == KeyCode.upArrow ? -1 : 1
                self.model.extendSelection(delta)
                return nil
            }
            if (key == KeyCode.upArrow || key == KeyCode.downArrow), mods == .command,
               self.model.canReorderCurrentList(), let item = self.model.selectedItem {
                if !event.isARepeat {
                    let visualDelta = key == KeyCode.upArrow ? -1 : 1
                    let logicalDelta = self.model.opensAbove ? -visualDelta : visualDelta
                    self.model.moveItemInCurrentList(item, delta: logicalDelta)
                }
                return nil
            }
            if key == KeyCode.space, mods.isEmpty, self.model.isPreviewOpen, self.model.query.isEmpty,
               let item = self.model.selectedItem,
               (item.kind == .image || item.isImageFilesOnly), !item.isMasked {
                if !event.isARepeat { self.openLightbox(for: item) }
                return nil
            }
            if key == KeyCode.c, mods == [.command, .shift] || mods == [.control, .shift],
               let item = self.model.selectedItem {
                if !event.isARepeat { self.model.onCopy(item) }
                return nil
            }
            if (key == KeyCode.returnKey || key == KeyCode.keypadEnter), mods == .shift,
               let item = self.model.selectedItem, item.kind == .text {
                if !event.isARepeat { self.model.pasteAlternate(item) }
                return nil
            }
            if key == KeyCode.f3, mods.isEmpty, let item = self.model.selectedItem,
               self.model.enableScreenPins {
                if !event.isARepeat {
                    if item.kind == .image || item.isImageFilesOnly {
                        self.floatImage(item)
                    } else if item.kind == .text && !item.isMasked {
                        self.floatText(item)
                    }
                }
                return nil
            }
            if key == KeyCode.p, mods == .command || mods == .control {
                if !event.isARepeat { self.model.togglePinSelected() }
                return nil
            }
            if self.model.handleDeleteShortcut(key, modifiers: mods, isRepeat: event.isARepeat) {
                return nil
            }
            return event
        }
    }

    private func updateHoverPreview(_ id: UUID?) {
        guard configStore.config.clipboard.hoverPreviewEnabled else {
            hoverPreview.cancel()
            return
        }
        guard let panel = _panel, panel.isVisible, !model.isPreviewOpen, !model.isModalInputActive else {
            hoverPreview.cancel()
            return
        }
        guard let id else {
            hoverPreview.scheduleDismissIfOutside(owner: panel)
            return
        }
        hoverPreview.schedule(owner: panel) { [weak self] in
            guard let self, self.model.hoveredID == id, !self.model.isPreviewOpen,
                  let item = self.model.results.first(where: { $0.id == id }) else { return nil }
            let snippet = ClipboardHoverPayload.readTextFileSnippet(for: item)
            return ClipboardHoverPayload(
                item: item,
                imageURL: self.store.imageURL(for: item),
                cache: self.model.previews,
                fileTextSnippet: snippet,
                fullText: item.kind == .text ? self.store.fullText(for: item) : nil
            )
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// 展开预览时优先留住列表的位置。右侧空间不够时向左移动，收起时回到展开前的位置。
    private func resizeForPreview(_ open: Bool) {
        guard let panel = _panel, panel.isVisible, let screen = panel.screen else { return }
        let inset = ClipboardPanelPlacement.screenInset
        let area = screen.visibleFrame.insetBy(dx: inset, dy: inset)
        var frame = panel.frame
        let baseWidth = savedPanelSize().width
        let targetExpandedWidth = baseWidth + ClipboardPanel.previewWidth
        if open {
            guard area.width >= ClipboardPanel.expandedWidth else { return }
            frame.size.width = min(targetExpandedWidth, area.width)
            frame = WindowPlacement.fittedFrame(frame, in: area, centered: false)
            previewOffset = panel.frame.minX - frame.minX
        } else {
            if lightboxLoaded { lightbox.close() }
            guard let offset = previewOffset else { return }
            previewOffset = nil
            frame.origin.x += offset
            frame.size.width = min(baseWidth, area.width)
            frame = WindowPlacement.fittedFrame(frame, in: area, centered: false)
        }
        panel.setFrame(frame, display: true)
    }

    /// 优先贴着本程序的搜索框或正在输入的文字光标，其次跟随鼠标。
    private func placement(at pointer: CGPoint, beside given: NSRect?, pasteTarget: ClipboardPasteTarget?) -> ClipboardPanelPlacement {
        let size = savedPanelSize()
        if let given, let hostScreen = WindowPlacement.screen(containing: CGPoint(x: given.midX, y: given.midY)) {
            return .init(anchor: given, gap: 4, visibleFrame: hostScreen.visibleFrame, panelSize: size)
        }
        let caret: NSRect?
        if let element = pasteTarget?.focusedTextElement {
            caret = CaretLocator.caretRect(in: element)
        } else {
            caret = CaretLocator.caretRect()
        }
        if let caret,
           let screen = WindowPlacement.screen(containing: CGPoint(x: caret.minX, y: caret.midY)),
           caret.height <= screen.visibleFrame.height / 4 {
            return .init(anchor: caret, gap: 12, visibleFrame: screen.visibleFrame, panelSize: size)
        }
        let visible = WindowPlacement.pointerScreen(at: pointer)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return .init(anchor: NSRect(origin: pointer, size: .zero), gap: 4, visibleFrame: visible, panelSize: size)
    }
}

/// 通过辅助功能接口查询文字光标在屏幕上的位置。
enum CaretLocator {
    /// 返回 AppKit 坐标（原点在主屏幕左下角）。
    static func caretRect() -> NSRect? {
        guard Permissions.accessibility,
              let element = FocusInspector().focusedElement(), FocusInspector.focusKind(of: element) == .text
        else { return nil }
        return caretRect(in: element)
    }

    /// 对已确认为文本输入焦点的元素查询光标位置，避免呼出剪贴板时重复 AX 查询。
    static func caretRect(in element: AXUIElement) -> NSRect? {
        AXUIElementSetMessagingTimeout(element, 0.08)
        guard let primary = NSScreen.screens.first,
              let selected: CFRange = element.axValue(kAXSelectedTextRangeAttribute, type: .cfRange),
              selected.location >= 0, selected.length >= 0, selected.location < Int.max - selected.length
        else { return nil }

        // 选中文本时贴着选区末端。部分应用只返回有长度的文字范围。
        let end = selected.location + selected.length
        let rect: CGRect
        let x: CGFloat
        if let insertion = bounds(of: CFRange(location: end, length: 0), in: element) {
            rect = insertion
            x = insertion.minX
        } else if let next = bounds(of: CFRange(location: end, length: 1), in: element) {
            rect = next
            x = next.minX
        } else if end > 0, let previous = bounds(of: CFRange(location: end - 1, length: 1), in: element) {
            rect = previous
            x = previous.maxX
        } else {
            return nil
        }

        // 辅助功能接口的坐标原点在主屏幕左上角，y 向下。
        return NSRect(x: x, y: primary.frame.maxY - rect.maxY, width: 0, height: rect.height)
    }

    private static func bounds(of range: CFRange, in element: AXUIElement) -> CGRect? {
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var boundsValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &boundsValue
        ) == .success,
            let boundsValue, CFGetTypeID(boundsValue) == AXValueGetTypeID()
        else { return nil }

        var rect = CGRect.zero
        guard AXValueGetValue(boundsValue as! AXValue, .cgRect, &rect),
              rect.minX.isFinite, rect.maxX.isFinite, rect.minY.isFinite, rect.maxY.isFinite, rect.height > 0
        else { return nil }
        return rect
    }
}

/// 仅在目标应用显式请求 TIFF 格式时才从 PNG 展开位图。
private final class LazyTIFFProvider: NSObject, NSPasteboardItemDataProvider {
    private var png: Data?

    init(png: Data) { self.png = png }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff, let png, let tiff = NSImage(data: png)?.tiffRepresentation else { return }
        item.setData(tiff, forType: .tiff)
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) { png = nil }
}
