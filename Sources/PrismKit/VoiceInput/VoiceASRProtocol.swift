// SPDX-License-Identifier: MIT

import AVFoundation
import Foundation

enum VoiceASRError: Error, LocalizedError, Equatable, Sendable {
    case permissionDenied(String)
    case noMicrophoneInput
    case audioCaptureFailed(String)
    case onDeviceModelNotReady(String)
    case engineUnavailable(String)
    case modelMissing(String)
    case workerFailed(String)
    case invalidAudioFile(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .permissionDenied(let what):
            L("缺少%@权限，请在系统设置中授权。", what)
        case .noMicrophoneInput:
            L("未检测到可用的麦克风输入设备。")
        case .audioCaptureFailed(let detail):
            L("录音启动失败：%@", detail)
        case .onDeviceModelNotReady(let locale):
            L("Apple 本地离线语音包（%@）尚未就绪。为保护隐私，不会自动切到云端识别。", locale)
        case .engineUnavailable(let detail):
            L("语音识别引擎暂不可用：%@", detail)
        case .modelMissing(let detail):
            L("本地语音模型缺失或不完整：%@", detail)
        case .workerFailed(let detail):
            L("本地识别子进程失败：%@", detail)
        case .invalidAudioFile(let name):
            L("无法解析音频文件：%@", name)
        case .cancelled:
            L("已取消语音识别。")
        }
    }

    var canOpenPermissions: Bool {
        switch self {
        case .permissionDenied, .onDeviceModelNotReady:
            return true
        default:
            return false
        }
    }
}

struct VoiceASRPrivacyContext: Equatable, Sendable {
    let frontAppBundleID: String?
    let frontAppName: String?
    let isSecureField: Bool
    let isPrivateApp: Bool

    var requiresStrictLocal: Bool { isSecureField || isPrivateApp }
    var allowsHistoryRecording: Bool { !requiresStrictLocal }
    var allowsAIPolish: Bool { !requiresStrictLocal }

    static func evaluate(
        bundleID: String?,
        appName: String?,
        isSecureField: Bool,
        privateBundleIDs: [String]
    ) -> VoiceASRPrivacyContext {
        let lowerID = bundleID?.lowercased()
        let isPrivate = lowerID.map { id in
            privateBundleIDs.contains { $0.lowercased() == id }
        } ?? false
        return VoiceASRPrivacyContext(
            frontAppBundleID: bundleID,
            frontAppName: appName,
            isSecureField: isSecureField,
            isPrivateApp: isPrivate
        )
    }
}

enum VoiceASRRouter {
    static func resolveEffectiveSource(
        configured: VoiceASRSourceSelection,
        privacy: VoiceASRPrivacyContext
    ) -> VoiceASRSourceSelection {
        guard privacy.requiresStrictLocal else { return configured }
        return configured.isLocal ? configured : .appleBuiltIn
    }
}

protocol VoiceASRSession: AnyObject, Sendable {
    var engineLabel: String { get }
    var supportsPartialResults: Bool { get }
    func start(onPartial: @escaping @Sendable (String) -> Void) async throws
    func setOnDraftUpdate(_ handler: (@Sendable (VoiceLiveDraft) -> Void)?)
    func appendRawBuffer(_ buffer: AVAudioPCMBuffer)
    func appendPCM16k(_ samples: [Float])
    func finish() async throws -> String
    func cancel()
}

extension VoiceASRSession {
    func setOnDraftUpdate(_ handler: (@Sendable (VoiceLiveDraft) -> Void)?) {}
    func appendRawBuffer(_ buffer: AVAudioPCMBuffer) {}
    func appendPCM16k(_ samples: [Float]) {}
}
