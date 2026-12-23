// SPDX-License-Identifier: MIT

import AppKit
import ApplicationServices
import AVFoundation
import Speech

/// 系统权限：
/// - 辅助功能：改写按键、模拟粘贴、查询光标位置
/// - 输入监控：识别是哪把键盘在输入
/// - 读取剪贴板：见 PasteboardAccess
enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var inputMonitoring: Bool { CGPreflightListenEventAccess() }
    static var allGranted: Bool { accessibility && inputMonitoring }

    /// 弹出系统的授权提示，同时把本程序加进“辅助功能”列表。
    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// 把本程序加进“输入监控”列表，系统会弹出提示。
    static func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openInputMonitoringSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }

    static func openScreenCaptureSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    static func openPasteboardSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")
    }

    static func openFullDiskAccessSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    static var microphoneGranted: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    static var microphoneStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static func requestMicrophone() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized: return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    static func openMicrophoneSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    static var speechRecognitionStatus: SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    static var speechRecognitionGranted: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    static func requestSpeechRecognition() async -> SFSpeechRecognizerAuthorizationStatus {
        let status = SFSpeechRecognizer.authorizationStatus()
        guard status == .notDetermined else { return status }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { updated in
                continuation.resume(returning: updated)
            }
        }
    }

    static func openSpeechRecognitionSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
    }

    /// 无弹窗探测是否具备“完全磁盘访问权限”（检查受 TCC 保护的 ~/Library/Safari 或 ~/Library/Mail）。
    static var hasFullDiskAccess: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fm = FileManager.default
        for relative in ["Library/Safari", "Library/Mail"] {
            let dir = home.appendingPathComponent(relative, isDirectory: true)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            do {
                _ = try fm.contentsOfDirectory(atPath: dir.path)
                return true
            } catch {
                return false
            }
        }
        return true
    }

    fileprivate static func open(_ string: String) {
        if let url = URL(string: string) {
            NSWorkspace.shared.open(url)
        }
    }
}

/// 读取剪贴板的权限。
///
/// 从 macOS 15.4 起系统可以限制程序自动读取剪贴板：第一次读取时弹出询问，之后用户在
/// “系统设置 → 隐私与安全性 → 粘贴”里为每个程序选择“询问 / 始终允许 / 始终拒绝”。
/// 剪贴板历史要在后台记录每次复制，必须是“始终允许”，否则每次复制都会弹窗。
enum PasteboardAccess {
    enum Status: Equatable {
        case allowed
        /// 还没设置成“始终允许”
        case needsSetup
        case denied
    }

    private static let requestedKey = "pasteboardAccessRequested"

    static var status: Status {
        guard #available(macOS 15.4, *) else { return .allowed }
        switch NSPasteboard.general.accessBehavior {
        case .alwaysAllow:
            return .allowed
        case .alwaysDeny:
            return .denied
        case .ask:
            return .needsSetup
        case .default:
            // 从没弹过询问。旧系统上读取不会弹窗；新系统上要等用户点过“去授权”，避免一启动就弹窗。
            // 点过之后还是 default，说明这个系统读取时不会询问，可以直接读。
            if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26 { return .allowed }
            return UserDefaults.standard.bool(forKey: requestedKey) ? .allowed : .needsSetup
        @unknown default:
            return .allowed
        }
    }

    /// 读一次剪贴板，让系统弹出询问并把本程序列进“系统设置”，再打开那一页。
    static func request() {
        UserDefaults.standard.set(true, forKey: requestedKey)
        _ = NSPasteboard.general.string(forType: .string)
        Permissions.openPasteboardSettings()
    }
}
