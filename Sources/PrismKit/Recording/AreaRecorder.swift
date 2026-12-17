// SPDX-License-Identifier: MIT

import AppKit
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import ImageIO
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

struct AreaRecordingRegion {
    let display: CGDirectDisplayID
    let screen: CGRect
    let area: CGRect
    let source: CGRect
    let width: Int
    let height: Int

    init(display: CGDirectDisplayID, screen: CGRect, photo: CaptureImage, selection: CGRect) {
        self.display = display
        self.screen = screen
        let pixel = photo.pixelRect(selection)
        let sx = screen.width / CGFloat(max(1, photo.image.width))
        let sy = screen.height / CGFloat(max(1, photo.image.height))
        source = CGRect(x: pixel.minX * sx, y: pixel.minY * sy, width: pixel.width * sx, height: pixel.height * sy)
        area = CGRect(x: screen.minX + source.minX, y: screen.maxY - source.maxY, width: source.width, height: source.height)
        width = max(2, Int(pixel.width))
        height = max(2, Int(pixel.height))
    }

    init(display: CGDirectDisplayID, screen: CGRect, area: CGRect, source: CGRect, width: Int, height: Int) {
        self.display = display
        self.screen = screen
        self.area = area
        self.source = source
        self.width = max(2, width)
        self.height = max(2, height)
    }

    static func fullscreen(for screen: NSScreen) -> AreaRecordingRegion? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        let display = CGDirectDisplayID(number.uint32Value)
        let frame = screen.frame
        guard display != 0, frame.width > 0, frame.height > 0 else { return nil }
        let scale = max(1, screen.backingScaleFactor)
        let pixelWidth = max(2, Int((frame.width * scale).rounded()))
        let pixelHeight = max(2, Int((frame.height * scale).rounded()))
        return AreaRecordingRegion(
            display: display,
            screen: frame,
            area: frame,
            source: CGRect(origin: .zero, size: frame.size),
            width: pixelWidth,
            height: pixelHeight
        )
    }
}

final class RecordingControlPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AreaRecorder: NSObject, ObservableObject {
    enum RecordingFormat: String, CaseIterable, Identifiable {
        case mp4
        case gif

        var id: String { rawValue }

        var title: String {
            switch self {
            case .mp4: "MP4"
            case .gif: "GIF"
            }
        }

        var fileExtension: String { rawValue }

        var contentType: UTType {
            switch self {
            case .mp4: .mpeg4Movie
            case .gif: .gif
            }
        }
    }

    enum Phase: Equatable {
        case idle
        case ready
        case recording
        case finalizing
    }

    static let shared = AreaRecorder()
    nonisolated static let gifFPS: Double = 12
    nonisolated static let gifMaxDuration: TimeInterval = 60
    nonisolated static let gifMaxDimension = 1440
    nonisolated static let mp4MaxDimension = 3840

    @Published var format: RecordingFormat = .mp4
    @Published var showsCursor: Bool = true
    var mp4FPS: Int = 30
    var gifFPSValue: Double = 12
    var gifMaxDurationValue: TimeInterval = 60
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsedSeconds: Int = 0
    @Published private(set) var errorMessage: String?

    var isRecording: Bool { phase == .recording || phase == .finalizing }

    private var region: AreaRecordingRegion?
    private var defaultSaveDirectory: @MainActor () -> URL? = { nil }
    private var outlinePanel: NSPanel?
    private var controlPanel: RecordingControlPanel?
    private var borderView: NSView?
    private var stream: SCStream?
    private var streamOutput: RecorderStreamOutput?
    private var timer: Timer?
    private var startedAt: Date?
    private var noticePanel: NSPanel?
    private var savePanel: NSSavePanel?
    private var previousApp: NSRunningApplication?
    private var sessionToken: UUID?

    private override init() {
        super.init()
    }

    // MARK: - 尺寸与 GIF 编码辅助

    nonisolated static func mp4PixelSize(width: Int, height: Int, maxSide: Int = mp4MaxDimension) -> (width: Int, height: Int) {
        scaledEvenSize(width: width, height: height, maxSide: maxSide)
    }

    nonisolated static func gifPixelSize(width: Int, height: Int, maxSide: Int = gifMaxDimension) -> (width: Int, height: Int) {
        scaledEvenSize(width: width, height: height, maxSide: maxSide)
    }

    nonisolated private static func scaledEvenSize(width: Int, height: Int, maxSide: Int) -> (width: Int, height: Int) {
        let safeW = max(2, width)
        let safeH = max(2, height)
        let longest = max(safeW, safeH)
        let scale = longest > maxSide ? CGFloat(maxSide) / CGFloat(longest) : 1.0
        var outW = max(2, Int((CGFloat(safeW) * scale).rounded()))
        var outH = max(2, Int((CGFloat(safeH) * scale).rounded()))
        if outW % 2 != 0 { outW = max(2, outW - 1) }
        if outH % 2 != 0 { outH = max(2, outH - 1) }
        return (outW, outH)
    }

    nonisolated static func encodeGIF(frames: [CGImage], fps: Double = gifFPS) -> Data? {
        guard !frames.isEmpty else { return nil }
        let delay = 1.0 / max(1, fps)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.gif.identifier as CFString, frames.count, nil
        ) else {
            return nil
        }
        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay,
                kCGImagePropertyGIFUnclampedDelayTime: delay,
            ]
        ]
        for frame in frames {
            autoreleasepool {
                CGImageDestinationAddImage(destination, frame, frameProperties as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func hudFrame(for size: CGSize, selectionAppKit area: CGRect, visibleScreen visible: CGRect) -> CGRect {
        let gap: CGFloat = 10
        let x = max(visible.minX + 6, min(area.maxX - size.width, visible.maxX - size.width - 6))
        let belowY = area.minY - size.height - gap
        let aboveY = area.maxY + gap
        let y: CGFloat
        if belowY >= visible.minY + 6 {
            y = belowY
        } else if aboveY + size.height <= visible.maxY - 6 {
            y = aboveY
        } else if area.minX - size.width - gap >= visible.minX + 6 {
            return CGRect(
                x: area.minX - size.width - gap,
                y: max(visible.minY + 6, min(area.maxY - size.height, visible.maxY - size.height - 6)),
                width: size.width,
                height: size.height
            ).integral
        } else if area.maxX + gap + size.width <= visible.maxX - 6 {
            return CGRect(
                x: area.maxX + gap,
                y: max(visible.minY + 6, min(area.maxY - size.height, visible.maxY - size.height - 6)),
                width: size.width,
                height: size.height
            ).integral
        } else {
            y = max(visible.minY + 6, visible.minY + 14)
        }
        return CGRect(origin: CGPoint(x: x, y: y), size: size).integral
    }

    // MARK: - 会话流程

    func present(region: AreaRecordingRegion, config: RecordingConfig) {
        cancelIfRecording()
        format = config.defaultFormat == .gif ? .gif : .mp4
        showsCursor = config.showsCursor
        mp4FPS = min(max(config.mp4FPS, 15), 60)
        gifFPSValue = min(max(Double(config.gifFPS), 5), 24)
        gifMaxDurationValue = min(max(TimeInterval(config.gifMaxDuration), 5), 300)
        let trimmedPath = config.saveDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        presentPrepared(region: region) {
            trimmedPath.isEmpty ? nil : URL(fileURLWithPath: trimmedPath, isDirectory: true)
        }
    }

    func present(region: AreaRecordingRegion, defaultSaveDirectory: @escaping @MainActor () -> URL? = { nil }) {
        cancelIfRecording()
        presentPrepared(region: region, defaultSaveDirectory: defaultSaveDirectory)
    }

    private func presentPrepared(region: AreaRecordingRegion, defaultSaveDirectory: @escaping @MainActor () -> URL?) {
        self.region = region
        self.defaultSaveDirectory = defaultSaveDirectory
        errorMessage = nil
        elapsedSeconds = 0
        phase = .ready
        sessionToken = UUID()

        let outline = makeOverlayPanel(ignoresMouse: true)
        let border = NSView(frame: .zero)
        border.wantsLayer = true
        border.layer?.borderWidth = 2
        border.layer?.borderColor = NSColor.systemBlue.cgColor
        border.layer?.cornerRadius = 2
        outline.contentView = border
        outline.setFrame(region.area.insetBy(dx: -2, dy: -2), display: true)
        outlinePanel = outline
        borderView = border

        let control = RecordingControlPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        control.level = .screenSaver
        control.isReleasedWhenClosed = false
        control.hidesOnDeactivate = false
        control.animationBehavior = .none
        control.isOpaque = false
        control.backgroundColor = .clear
        control.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let visible = NSScreen.screens.first(where: { $0.frame == region.screen })?.visibleFrame ?? region.screen
        let host = NSHostingView(
            rootView: AreaRecorderHUD(
                recorder: self,
                pixelWidth: region.width,
                pixelHeight: region.height,
                onStart: { [weak self] in self?.startRecording() },
                onStop: { [weak self] in self?.stopRecording() },
                onCancel: { [weak self] in self?.cancelIfRecording() },
                onLayoutChange: { [weak self] in self?.repositionControlPanel() }
            )
            .fixedSize()
        )
        control.contentView = host
        controlPanel = control
        placeControlPanel(size: host.fittingSize, region: region, visible: visible)

        outline.orderFrontRegardless()
        control.orderFrontRegardless()
    }

    private func repositionControlPanel() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let region = self.region, let controlPanel = self.controlPanel,
                  let content = controlPanel.contentView else { return }
            content.layoutSubtreeIfNeeded()
            let visible = NSScreen.screens.first(where: { $0.frame == region.screen })?.visibleFrame ?? region.screen
            self.placeControlPanel(size: content.fittingSize, region: region, visible: visible)
        }
    }

    private func placeControlPanel(size: CGSize, region: AreaRecordingRegion, visible: CGRect) {
        guard size.width > 0, size.height > 0, let controlPanel else { return }
        let frame = Self.hudFrame(for: size, selectionAppKit: region.area, visibleScreen: visible)
        if controlPanel.frame != frame {
            controlPanel.setFrame(frame, display: true)
        }
    }

    private func makeOverlayPanel(ignoresMouse: Bool) -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = ignoresMouse
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }

    func startRecording() {
        guard phase == .ready, let region, let token = sessionToken else { return }
        phase = .recording
        errorMessage = nil
        elapsedSeconds = 0
        startedAt = Date()
        borderView?.layer?.borderColor = NSColor.systemRed.cgColor
        repositionControlPanel()

        let activeFormat = format
        let activeShowsCursor = showsCursor
        let activeMP4FPS = min(max(mp4FPS, 15), 60)
        let activeGifFPS = min(max(gifFPSValue, 5), 24)
        let activeGifMaxDuration = min(max(gifMaxDurationValue, 5), 300)
        let excludedWindowIDs = Set([
            outlinePanel.map { CGWindowID($0.windowNumber) },
            controlPanel.map { CGWindowID($0.windowNumber) },
        ].compactMap { $0 }.filter { $0 > 0 })

        Task { [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard self.sessionToken == token, self.phase == .recording else { return }
                guard let display = content.displays.first(where: { $0.displayID == region.display }) else {
                    throw RecordingError.displayUnavailable
                }
                let excludedSCWindows = content.windows.filter { excludedWindowIDs.contains($0.windowID) }
                let filter = SCContentFilter(display: display, excludingWindows: excludedSCWindows)
                if #available(macOS 14.2, *) { filter.includeMenuBar = true }

                let targetSize = activeFormat == .gif
                    ? Self.gifPixelSize(width: region.width, height: region.height)
                    : Self.mp4PixelSize(width: region.width, height: region.height)

                let targetFPS = activeFormat == .gif ? activeGifFPS : Double(activeMP4FPS)
                let config = SCStreamConfiguration()
                config.sourceRect = region.source
                config.width = targetSize.width
                config.height = targetSize.height
                config.showsCursor = activeShowsCursor
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.queueDepth = 4
                config.minimumFrameInterval = CMTime(
                    value: 1,
                    timescale: CMTimeScale(max(1, Int(targetFPS.rounded())))
                )

                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("PrismKit-Recording-\(UUID().uuidString).\(activeFormat.fileExtension)")
                let output = try RecorderStreamOutput(
                    format: activeFormat,
                    width: targetSize.width,
                    height: targetSize.height,
                    mp4FPS: activeMP4FPS,
                    gifFPS: activeGifFPS,
                    gifMaxDuration: activeGifMaxDuration,
                    outputURL: tempURL,
                    onLimitReached: { [weak self] in
                        DispatchQueue.main.async {
                            guard let self, self.sessionToken == token, self.phase == .recording else { return }
                            self.stopRecording()
                        }
                    },
                    onFailure: { [weak self] message in
                        DispatchQueue.main.async {
                            guard let self, self.sessionToken == token else { return }
                            self.errorMessage = message
                            self.cancelIfRecording()
                            self.showToast(message)
                        }
                    }
                )

                let stream = SCStream(filter: filter, configuration: config, delegate: output)
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
                try await stream.startCapture()
                guard self.sessionToken == token, self.phase == .recording else {
                    try? stream.removeStreamOutput(output, type: .screen)
                    try? await stream.stopCapture()
                    output.discard()
                    return
                }
                self.stream = stream
                self.streamOutput = output
                self.startTimer(format: activeFormat, gifMaxDuration: activeGifMaxDuration, token: token)
            } catch {
                guard self.sessionToken == token else { return }
                let nsError = error as NSError
                let denied = nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.Code.userDeclined.rawValue
                self.cancelIfRecording()
                if denied || !CGPreflightScreenCaptureAccess() {
                    self.showToast(L("请在系统设置中授予屏幕录制权限"))
                } else {
                    self.showToast(L("无法开始录屏：%@", error.localizedDescription))
                }
            }
        }
    }

    private func startTimer(format: RecordingFormat, gifMaxDuration: TimeInterval, token: UUID) {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.sessionToken == token, self.phase == .recording, let startedAt = self.startedAt else { return }
                let elapsed = Date().timeIntervalSince(startedAt)
                let whole = Int(elapsed)
                if whole != self.elapsedSeconds {
                    self.elapsedSeconds = whole
                }
                if format == .gif, elapsed >= gifMaxDuration {
                    self.stopRecording()
                }
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .default)
        self.timer = timer
    }

    func stopRecording() {
        guard phase == .recording, let token = sessionToken else { return }
        phase = .finalizing
        timer?.invalidate()
        timer = nil
        repositionControlPanel()

        let activeStream = stream
        let activeOutput = streamOutput
        let activeFormat = format
        stream = nil
        streamOutput = nil

        Task {
            if let activeStream, let activeOutput {
                try? activeStream.removeStreamOutput(activeOutput, type: .screen)
                try? await activeStream.stopCapture()
            }
            let resultURL = await activeOutput?.finalize()
            guard self.sessionToken == token else {
                if let resultURL { try? FileManager.default.removeItem(at: resultURL) }
                return
            }
            self.teardownPanels()
            self.phase = .idle
            self.region = nil
            self.sessionToken = nil

            guard let resultURL else {
                self.showToast(L("未采集到录制画面"))
                return
            }
            self.deliverRecording(at: resultURL, format: activeFormat)
        }
    }

    func cancelIfRecording() {
        guard phase != .idle || outlinePanel != nil || controlPanel != nil else { return }
        sessionToken = nil
        timer?.invalidate()
        timer = nil
        startedAt = nil
        elapsedSeconds = 0
        phase = .idle
        region = nil

        let activeStream = stream
        let activeOutput = streamOutput
        stream = nil
        streamOutput = nil
        if let activeStream, let activeOutput {
            try? activeStream.removeStreamOutput(activeOutput, type: .screen)
            Task { try? await activeStream.stopCapture() }
        }
        activeOutput?.discard()

        savePanel?.cancel(nil)
        savePanel = nil
        teardownPanels()
    }

    private func teardownPanels() {
        outlinePanel?.orderOut(nil)
        outlinePanel = nil
        borderView = nil
        controlPanel?.orderOut(nil)
        controlPanel = nil
    }

    private func deliverRecording(at tempURL: URL, format: RecordingFormat) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let baseName = L("录屏 %@", formatter.string(from: Date()))

        if let dir = defaultSaveDirectory() {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue {
                let target = Self.uniqueFileURL(in: dir, baseName: baseName, ext: format.fileExtension)
                persistRecording(from: tempURL, to: target)
                return
            }
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(baseName).\(format.fileExtension)"
        if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            panel.directoryURL = downloads
        }
        savePanel = panel
        previousApp = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        panel.begin { [weak self] response in
            guard let self else { return }
            self.savePanel = nil
            let prev = self.previousApp
            self.previousApp = nil
            if response == .OK, let destination = panel.url {
                self.persistRecording(from: tempURL, to: destination)
            } else {
                try? FileManager.default.removeItem(at: tempURL)
            }
            if NSApp.isActive, let prev, prev != .current {
                prev.activate(options: [])
            }
        }
    }

    private func persistRecording(from tempURL: URL, to destination: URL) {
        Task {
            let error: Error? = await Task.detached(priority: .userInitiated) {
                do {
                    let fm = FileManager.default
                    if fm.fileExists(atPath: destination.path) {
                        try fm.removeItem(at: destination)
                    }
                    try fm.moveItem(at: tempURL, to: destination)
                    return nil
                } catch {
                    try? FileManager.default.removeItem(at: tempURL)
                    return error
                }
            }.value
            if let error {
                self.showToast(L("保存录屏失败：%@", error.localizedDescription))
                return
            }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([destination as NSURL])
            self.showToast(L("已保存录屏并复制文件 · %@", destination.lastPathComponent))
        }
    }

    private static func uniqueFileURL(in directory: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        let first = directory.appendingPathComponent("\(baseName).\(ext)")
        if !fm.fileExists(atPath: first.path) { return first }
        for index in 2...999 {
            let candidate = directory.appendingPathComponent("\(baseName) (\(index)).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return directory.appendingPathComponent("\(baseName)-\(UUID().uuidString.prefix(6)).\(ext)")
    }

    private func showToast(_ message: String) {
        noticePanel?.orderOut(nil)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13.5, weight: .medium)
        label.sizeToFit()
        let size = CGSize(width: min(540, label.frame.width + 28), height: label.frame.height + 18)
        let frame = CGRect(
            x: screen.visibleFrame.midX - size.width / 2,
            y: screen.visibleFrame.maxY - size.height - 20,
            width: size.width,
            height: size.height
        ).integral
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let card = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        card.material = .popover
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 9
        label.frame = CGRect(x: 14, y: 9, width: size.width - 28, height: size.height - 18)
        card.addSubview(label)
        panel.contentView = card
        noticePanel = panel
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self, weak panel] in
            if self?.noticePanel === panel {
                panel?.orderOut(nil)
                self?.noticePanel = nil
            }
        }
    }

    private enum RecordingError: LocalizedError {
        case displayUnavailable

        var errorDescription: String? { L("显示器已更改，请重新选择区域。") }
    }
}

// MARK: - 浮窗控制条

private struct AreaRecorderHUD: View {
    @ObservedObject var recorder: AreaRecorder
    let pixelWidth: Int
    let pixelHeight: Int
    let onStart: () -> Void
    let onStop: () -> Void
    let onCancel: () -> Void
    let onLayoutChange: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if recorder.phase == .ready {
                Text("\(pixelWidth) × \(pixelHeight)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Picker("", selection: $recorder.format) {
                    ForEach(AreaRecorder.RecordingFormat.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 112)

                cursorToggleButton

                CaptureActionButton(title: L("取消"), action: onCancel)
                CaptureActionButton(title: L("开始录制"), symbol: "record.circle", primary: true, action: onStart)
            } else if recorder.phase == .recording {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                Text(formattedElapsed)
                    .font(.headline.monospacedDigit())
                Text(recorder.format.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))

                CaptureActionButton(title: L("取消"), action: onCancel)
                CaptureActionButton(title: L("停止并保存"), symbol: "stop.fill", primary: true, action: onStop)
            } else {
                ProgressView()
                    .controlSize(.small)
                Text(L("正在保存录屏…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .environment(\.controlActiveState, .key)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16))
        }
        .onChange(of: recorder.phase) { onLayoutChange() }
        .onChange(of: recorder.format) { onLayoutChange() }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.size) { onLayoutChange() }
            }
        )
    }

    private var cursorToggleButton: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button {
            recorder.showsCursor.toggle()
        } label: {
            HoverReader { hovering in
                Image(systemName: recorder.showsCursor ? "cursorarrow.motionlines" : "cursorarrow.slash")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(recorder.showsCursor ? Color.accentColor : Color.secondary)
                    .frame(width: 30, height: 30)
                    .background(
                        shape.fill(
                            recorder.showsCursor
                                ? Color.accentColor.opacity(hovering ? 0.22 : 0.14)
                                : Color.primary.opacity(hovering ? 0.14 : 0.08)
                        )
                    )
                    .overlay(
                        shape.strokeBorder(
                            recorder.showsCursor ? Color.accentColor.opacity(0.35) : Color.clear,
                            lineWidth: 0.75
                        )
                    )
                    .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
        .help(recorder.showsCursor ? L("录制鼠标指针：已开启") : L("录制鼠标指针：已关闭"))
        .accessibilityLabel(L("录制鼠标指针"))
        .accessibilityValue(recorder.showsCursor ? L("已开启") : L("已关闭"))
    }

    private var formattedElapsed: String {
        let mins = recorder.elapsedSeconds / 60
        let secs = recorder.elapsedSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

// MARK: - 串行队列采帧与编码

private final class RecorderStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "PrismKit.AreaRecorder.Output", qos: .userInitiated)
    private let format: AreaRecorder.RecordingFormat
    private let width: Int
    private let height: Int
    private let mp4FPS: Int
    private let gifFPS: Double
    private let gifMaxDuration: TimeInterval
    private let outputURL: URL
    private let onLimitReached: @Sendable () -> Void
    private let onFailure: @Sendable (String) -> Void

    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var startPTS: CMTime?
    private var lastPTS: CMTime?

    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var gifFrameData: [Data] = []
    private var lastGifFrameUptime: TimeInterval = 0
    private var firstGifUptime: TimeInterval = 0
    private var finished = false

    init(
        format: AreaRecorder.RecordingFormat,
        width: Int,
        height: Int,
        mp4FPS: Int,
        gifFPS: Double,
        gifMaxDuration: TimeInterval,
        outputURL: URL,
        onLimitReached: @escaping @Sendable () -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) throws {
        self.format = format
        self.width = width
        self.height = height
        self.mp4FPS = min(max(mp4FPS, 15), 60)
        self.gifFPS = min(max(gifFPS, 5), 24)
        self.gifMaxDuration = min(max(gifMaxDuration, 5), 300)
        self.outputURL = outputURL
        self.onLimitReached = onLimitReached
        self.onFailure = onFailure
        super.init()

        if format == .mp4 {
            let assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            let bitrate = max(1_500_000, min(12_000_000, width * height * 4))
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoExpectedSourceFrameRateKey: self.mp4FPS,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                ],
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
            let pixelAdaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: attrs
            )
            guard assetWriter.canAdd(input) else {
                throw CocoaError(.fileWriteUnknown)
            }
            assetWriter.add(input)
            self.writer = assetWriter
            self.writerInput = input
            self.adaptor = pixelAdaptor
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        dispatchPrecondition(condition: .onQueue(queue))
        autoreleasepool {
            guard !finished, type == .screen, sampleBuffer.isValid,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let rawStatus = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: rawStatus),
                  status == .complete || status == .started else {
                return
            }

            switch format {
            case .mp4:
                appendMP4(pixelBuffer: pixelBuffer, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            case .gif:
                appendGIF(pixelBuffer: pixelBuffer)
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [weak self] in
            guard let self, !self.finished else { return }
            self.onFailure(L("录屏已中断：%@", error.localizedDescription))
        }
    }

    private func appendMP4(pixelBuffer: CVPixelBuffer, pts: CMTime) {
        guard let writer, let writerInput, let adaptor, pts.isValid else { return }
        if startPTS == nil {
            guard writer.startWriting() else {
                onFailure(L("无法写入 MP4 视频"))
                return
            }
            writer.startSession(atSourceTime: .zero)
            startPTS = pts
        }
        guard let startPTS else { return }
        var relative = CMTimeSubtract(pts, startPTS)
        if relative < .zero { relative = .zero }
        if let lastPTS, relative <= lastPTS {
            relative = CMTimeAdd(lastPTS, CMTime(value: 1, timescale: 600))
        }
        guard writer.status == .writing, writerInput.isReadyForMoreMediaData else { return }
        if adaptor.append(pixelBuffer, withPresentationTime: relative) {
            lastPTS = relative
        }
    }

    private func appendGIF(pixelBuffer: CVPixelBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        let interval = 1.0 / max(1, gifFPS)
        if firstGifUptime == 0 {
            firstGifUptime = now
        } else if now - firstGifUptime >= gifMaxDuration {
            onLimitReached()
            return
        }
        if lastGifFrameUptime > 0, now - lastGifFrameUptime < interval * 0.85 {
            return
        }
        let maxFrames = max(1, Int((gifMaxDuration * gifFPS).rounded()))
        guard gifFrameData.count < maxFrames else {
            onLimitReached()
            return
        }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cg = ciContext.createCGImage(ciImage, from: ciImage.extent),
              let encoded = encodeIntermediateFrame(cg) else {
            return
        }
        lastGifFrameUptime = now
        gifFrameData.append(encoded)
        if gifFrameData.count >= maxFrames {
            onLimitReached()
        }
    }

    private func encodeIntermediateFrame(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    func finalize() async -> URL? {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                self.finished = true
                switch self.format {
                case .mp4:
                    guard let writer = self.writer, let input = self.writerInput, self.startPTS != nil else {
                        try? FileManager.default.removeItem(at: self.outputURL)
                        continuation.resume(returning: nil)
                        return
                    }
                    input.markAsFinished()
                    writer.finishWriting {
                        if writer.status == .completed {
                            continuation.resume(returning: self.outputURL)
                        } else {
                            try? FileManager.default.removeItem(at: self.outputURL)
                            continuation.resume(returning: nil)
                        }
                    }
                case .gif:
                    let encodedFrames = self.gifFrameData
                    self.gifFrameData.removeAll(keepingCapacity: false)
                    guard !encodedFrames.isEmpty else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let delay = 1.0 / max(1, self.gifFPS)
                    let gifData = NSMutableData()
                    guard let dest = CGImageDestinationCreateWithData(
                        gifData, UTType.gif.identifier as CFString, encodedFrames.count, nil
                    ) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    CGImageDestinationSetProperties(
                        dest,
                        [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
                    )
                    let frameProps: [CFString: Any] = [
                        kCGImagePropertyGIFDictionary: [
                            kCGImagePropertyGIFDelayTime: delay,
                            kCGImagePropertyGIFUnclampedDelayTime: delay,
                        ]
                    ]
                    for raw in encodedFrames {
                        autoreleasepool {
                            if let src = CGImageSourceCreateWithData(raw as CFData, nil),
                               let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                                CGImageDestinationAddImage(dest, cg, frameProps as CFDictionary)
                            }
                        }
                    }
                    guard CGImageDestinationFinalize(dest) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    do {
                        try (gifData as Data).write(to: self.outputURL, options: .atomic)
                        continuation.resume(returning: self.outputURL)
                    } catch {
                        try? FileManager.default.removeItem(at: self.outputURL)
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }

    func discard() {
        queue.async { [weak self] in
            guard let self else { return }
            self.finished = true
            self.gifFrameData.removeAll(keepingCapacity: false)
            if self.writer?.status == .writing {
                self.writer?.cancelWriting()
            }
            try? FileManager.default.removeItem(at: self.outputURL)
        }
    }
}
