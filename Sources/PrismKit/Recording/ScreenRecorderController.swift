// SPDX-License-Identifier: MIT

import AppKit

/// 独立录屏与 GIF 模块入口，负责全屏/选区录制调度、屏幕录制权限提示与配置响应。
@MainActor
final class ScreenRecorderController {
    var recordingConfig: () -> RecordingConfig
    var onStartAreaSelection: (() -> Void)?
    var releaseMenuInput: @MainActor () async -> Bool

    private let recorder: AreaRecorder
    private let mouseLocation: @MainActor () -> CGPoint
    private let screensProvider: @MainActor () -> [NSScreen]
    private let hasScreenCaptureAccess: @MainActor () -> Bool
    private let requestScreenCaptureAccess: @MainActor () -> Void
    private var pendingToken: UUID?

    init(
        recorder: AreaRecorder = .shared,
        recordingConfig: @escaping () -> RecordingConfig = { RecordingConfig() },
        onStartAreaSelection: (() -> Void)? = nil,
        releaseMenuInput: @escaping @MainActor () async -> Bool = { false },
        mouseLocation: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
        screensProvider: @escaping @MainActor () -> [NSScreen] = { NSScreen.screens },
        hasScreenCaptureAccess: @escaping @MainActor () -> Bool = { CGPreflightScreenCaptureAccess() },
        requestScreenCaptureAccess: @escaping @MainActor () -> Void = { Permissions.openScreenCaptureSettings() }
    ) {
        self.recorder = recorder
        self.recordingConfig = recordingConfig
        self.onStartAreaSelection = onStartAreaSelection
        self.releaseMenuInput = releaseMenuInput
        self.mouseLocation = mouseLocation
        self.screensProvider = screensProvider
        self.hasScreenCaptureAccess = hasScreenCaptureAccess
        self.requestScreenCaptureAccess = requestScreenCaptureAccess
    }

    func present(region: AreaRecordingRegion) {
        let config = recordingConfig()
        guard config.enabled else { return }
        recorder.present(region: region, config: config)
    }

    func startAreaRecording(fromMenu: Bool = false) {
        guard prepareStart() else { return }
        runAfterMenuRelease(fromMenu: fromMenu) { [weak self] in
            guard let self, self.recordingConfig().enabled else { return }
            self.onStartAreaSelection?()
        }
    }

    func startFullscreenRecording(fromMenu: Bool = false) {
        guard prepareStart() else { return }
        runAfterMenuRelease(fromMenu: fromMenu) { [weak self] in
            guard let self else { return }
            let config = self.recordingConfig()
            guard config.enabled else { return }
            guard self.hasScreenCaptureAccess() else {
                self.showScreenCapturePermissionAlert()
                return
            }
            guard let screen = self.targetScreen(),
                  let region = AreaRecordingRegion.fullscreen(for: screen) else { return }
            self.recorder.present(region: region, config: config)
        }
    }

    func applyConfig(_ config: RecordingConfig) {
        if !config.enabled {
            cancelIfNeeded()
        }
    }

    func cancelIfNeeded() {
        pendingToken = nil
        recorder.cancelIfRecording()
    }

    /// 已有录制在进行时直接停止保存；准备态先收起旧浮窗再进入新录制。
    private func prepareStart() -> Bool {
        guard recordingConfig().enabled else { return false }
        if recorder.phase == .recording {
            pendingToken = nil
            recorder.stopRecording()
            return false
        }
        guard recorder.phase != .finalizing else { return false }
        if recorder.phase == .ready {
            recorder.cancelIfRecording()
        }
        return true
    }

    private func runAfterMenuRelease(fromMenu: Bool, action: @escaping @MainActor () -> Void) {
        pendingToken = nil
        guard fromMenu else {
            action()
            return
        }
        let token = UUID()
        pendingToken = token
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.releaseMenuInput()
            guard self.pendingToken == token else { return }
            self.pendingToken = nil
            action()
        }
    }

    private func targetScreen() -> NSScreen? {
        let mouse = mouseLocation()
        let screens = screensProvider()
        return screens.first { $0.frame.contains(mouse) }
            ?? screens.first {
                mouse.x >= $0.frame.minX && mouse.x <= $0.frame.maxX
                    && mouse.y >= $0.frame.minY && mouse.y <= $0.frame.maxY
            }
            ?? NSScreen.main
            ?? screens.first
    }

    private func showScreenCapturePermissionAlert() {
        let alert = NSAlert()
        alert.messageText = L("允许 PrismKit 截取屏幕")
        alert.informativeText = L("在系统设置的屏幕录制权限中允许 PrismKit，然后重试。如果系统要求重新打开应用，请按提示操作。")
        alert.addButton(withTitle: L("打开系统设置"))
        alert.addButton(withTitle: L("取消"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            requestScreenCaptureAccess()
        }
    }
}
