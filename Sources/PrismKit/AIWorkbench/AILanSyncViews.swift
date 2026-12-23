// SPDX-License-Identifier: MIT

import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

private enum AILanSyncPairingRole: String, CaseIterable, Identifiable, Sendable {
    case host
    case join

    var id: Self { self }

    var title: String {
        switch self {
        case .host: L("展示配对码（被连接方）")
        case .join: L("输入配对码（发起方）")
        }
    }
}

@MainActor
private final class AILanSyncPairingUIState: ObservableObject {
    @Published var role: AILanSyncPairingRole = .host
    @Published var showQR = false
    @Published var inviteInput = ""
    @Published var manualEndpoint = ""
    @Published var pinInput = ""
    @Published var qrSecretInput = ""
    @Published var selectedPreset = "memory_only"
    @Published var validationError: String?
}

@MainActor
private final class AILanSyncDevicesUIState: ObservableObject {
    @Published var pendingRevokePeer: AISyncPeer?
    @Published var pendingAutoMergePeer: AISyncPeer?
    @Published var showPairingSheet = false
    @Published var showAuditSheet = false
    @Published var showConfirmPanicLock = false
}

@MainActor
private final class AILanSyncAuditUIState: ObservableObject {
    @Published var showConfirmPanicLock = false
}

private func makeQRCodeImage(from string: String) -> NSImage? {
    let context = CIContext()
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(string.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    let scaled = output.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
    guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
}

// MARK: - Pairing Sheet (6-digit PIN + QR + SPAKE2 SAS Verification)

struct AILanSyncPairingSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool

    @StateObject private var ui = AILanSyncPairingUIState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(AIContrastColor.primaryLinkText(colorScheme))
                Text(L("配对新设备"))
                    .font(.headline)
                Spacer()
                Button {
                    Task { await controller.cancelSyncPairing() }
                    isPresented = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(HoverIconStyle(size: .row))
                .accessibilityLabel(L("关闭"))
            }

            if controller.syncPairingPhase == "awaiting_confirmation",
               let sas = controller.syncPairingSASCode {
                sasConfirmationStep(sas: sas, palette: palette)
            } else {
                Picker("", selection: $ui.role) {
                    ForEach(AILanSyncPairingRole.allCases) { r in
                        Text(r.title).tag(r)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                if ui.role == .host {
                    hostStep(palette: palette)
                } else {
                    joinStep(palette: palette)
                }
            }

            if let err = ui.validationError ?? controller.syncPairingError {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
        .frame(width: 500)
        .background(palette.canvasBackground)
        .task {
            ui.validationError = nil
            controller.syncPairingError = nil
            await controller.refreshLanSync()
            await controller.hostSyncPairing()
        }
    }

    private func hostStep(palette: SettingsPalette) -> some View {
        VStack(spacing: 12) {
            if let host = controller.syncActivePairingHost {
                if ui.showQR, let qr = makeQRCodeImage(from: host.qrPayload) {
                    Image(nsImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 164, height: 164)
                        .padding(8)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    Text(verbatim: "\(host.pin.prefix(3)) \(host.pin.suffix(3))")
                        .font(.system(size: 36, weight: .bold, design: .monospaced))
                        .tracking(4)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 24)
                        .background(RoundedRectangle(cornerRadius: 12).fill(palette.nestedCardFill))
                }

                if let ep = host.suggestedEndpoint, !ep.isEmpty {
                    Text(L("本机地址：%@", ep))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Text(L("零信任隐身配对 · 零广播 · 强制 128 位令牌 · 监听端口 %ld · 2 分钟有效", host.listenPort))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)

                HStack(spacing: 8) {
                    Button(L("复制安全邀请码")) {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(host.qrPayload, forType: .string)
                        controller.showToast(L("已复制安全配对邀请码"), symbol: "doc.on.doc", tint: .green)
                    }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)

                    Button(ui.showQR ? L("切换 6 位数字码") : L("切换二维码")) {
                        ui.showQR.toggle()
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)

                    Button(L("重新生成配对码")) {
                        Task { await controller.hostSyncPairing() }
                    }
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            } else if controller.isStartingSyncPairingHost {
                ProgressView()
                    .controlSize(.small)
                Text(L("正在开启临时加密配对窗口…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Button(L("重试开启配对窗口")) {
                    Task { await controller.hostSyncPairing() }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func joinStep(palette: SettingsPalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("零信任模式已永久关闭局域网广播，请粘贴对方安全邀请码（自动填地址与令牌）或手动输入私网 IP:Port。"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                TextField(L("粘贴安全邀请码（prism-ai-pair://v2?...）自动填入"), text: $ui.inviteInput)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: ui.inviteInput) { _, newValue in
                        if let parsed = AILanSyncValidator.parsePairingInvite(newValue) {
                            ui.pinInput = parsed.pin
                            ui.qrSecretInput = parsed.qrSecret
                            if let ep = parsed.endpoint, !ep.isEmpty {
                                ui.manualEndpoint = ep
                                ui.validationError = nil
                            } else if let port = parsed.port, ui.manualEndpoint.isEmpty {
                                ui.validationError = L("已解析配对码与 128 位秘密，请补全对方私网 IP（端口 %ld）", port)
                            }
                        }
                    }
                Button(L("粘贴")) {
                    if let str = NSPasteboard.general.string(forType: .string) {
                        ui.inviteInput = str
                    }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }

            TextField(L("私网地址（如 192.168.1.42:9443 或 100.64.x.x:9443）"), text: $ui.manualEndpoint)
                .textFieldStyle(.roundedBorder)
                .onChange(of: ui.manualEndpoint) { _, _ in
                    ui.validationError = nil
                }

            TextField(L("输入 6 位一次性配对码"), text: $ui.pinInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))

            TextField(L("128 位安全邀请秘密（必填）"), text: $ui.qrSecretInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5, design: .monospaced))

            HStack {
                Spacer()

                Button(L("发起配对")) {
                    let ep = ui.manualEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
                    let pin = ui.pinInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    let qr = ui.qrSecretInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !AILanSyncValidator.isPrivateOrTunnelEndpoint(ep) {
                        ui.validationError = L("局域网同步不支持公网直连，请改用同一局域网或私有隧道地址（RFC1918 / 100.64.x.x / fd00::）。")
                        return
                    }
                    if pin.count != 6 || !pin.allSatisfy(\.isNumber) {
                        ui.validationError = L("请输入 6 位数字配对码。")
                        return
                    }
                    if qr.isEmpty {
                        ui.validationError = L("高强度配对必须粘贴完整安全邀请码或填入 128 位邀请秘密。")
                        return
                    }
                    ui.validationError = nil
                    Task {
                        await controller.joinSyncPairing(
                            endpoint: ep,
                            pin: pin,
                            qrSecret: qr
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
    }

    private func sasConfirmationStep(sas: String, palette: SettingsPalette) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("即将与「%@」建立端到端加密信任", controller.syncPairingPeerName ?? L("未知设备")))
                .font(.system(size: 13, weight: .semibold))

            VStack(spacing: 6) {
                Text(L("请核对两端是否显示相同安全指纹"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text(verbatim: sas)
                    .font(.system(size: 30, weight: .bold, design: .monospaced))
                    .tracking(3)
                if !controller.syncPairingSASWords.isEmpty {
                    Text(controller.syncPairingSASWords.joined(separator: " · "))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text(L("确认另一台屏幕显示完全一致，防止被局域网陌生设备冒充"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(palette.nestedCardFill))

            VStack(alignment: .leading, spacing: 6) {
                Text(L("选择初始同步策略（配对后可随时按域调整）"))
                    .font(.system(size: 12, weight: .semibold))
                ForEach([
                    ("memory_only", L("仅同步记忆，会话暂停（默认推荐）")),
                    ("bidirectional", L("主力双机双向共享（记忆 ↔ · 会话 ↔）")),
                    ("send_only_backup", L("单向备份：仅发给对方（记忆 → · 会话 →）")),
                ], id: \.0) { pair in
                    Button {
                        ui.selectedPreset = pair.0
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: ui.selectedPreset == pair.0 ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(ui.selectedPreset == pair.0 ? Color.accentColor : Color.secondary)
                            Text(pair.1)
                                .font(.system(size: 12))
                                .foregroundStyle(.primary)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Button(L("指纹不一致，取消")) {
                    Task {
                        if let sid = controller.syncActivePairingJoin?.sessionID ?? controller.syncActivePairingHost?.sessionID {
                            _ = await controller.confirmSyncPairing(
                                sessionID: sid,
                                sasConfirmed: false,
                                preset: ui.selectedPreset
                            )
                        } else {
                            await controller.cancelSyncPairing()
                        }
                        isPresented = false
                    }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)

                Spacer()

                Button(L("两边一致，确认信任")) {
                    Task {
                        if let sid = controller.syncActivePairingJoin?.sessionID ?? controller.syncActivePairingHost?.sessionID {
                            let ok = await controller.confirmSyncPairing(
                                sessionID: sid,
                                sasConfirmed: true,
                                preset: ui.selectedPreset
                            )
                            if ok { isPresented = false }
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
        }
    }
}

// MARK: - Devices & Per-Domain Direction Sheet

struct AILanSyncDevicesSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool

    @StateObject private var ui = AILanSyncDevicesUIState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.left.arrow.right.circle.fill")
                    .foregroundStyle(AIContrastColor.primaryLinkText(colorScheme))
                Text(L("局域网同步设备与策略"))
                    .font(.headline)
                Spacer()
                Button(L("紧急冻结")) {
                    ui.showConfirmPanicLock = true
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                Button(L("审计记录")) {
                    ui.showAuditSheet = true
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                Button(L("配对新设备…")) {
                    ui.showPairingSheet = true
                }
                .buttonStyle(.borderedProminent)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                Button(L("关闭")) {
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if controller.syncStatus?.enabled == false {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(AIContrastColor.warningText(colorScheme))
                            Text(L("AI 局域网同步尚未开启（与跨设备剪贴板共享独立）"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(AIContrastColor.warningText(colorScheme))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button(L("立即开启")) {
                                Task { await controller.updateSyncSettings(["enabled": true]) }
                            }
                            .buttonStyle(.borderedProminent)
                            .nativeButtonHover()
                            .controlSize(.regular)
                            .frame(minHeight: 28)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.08)))
                    }

                    if controller.syncPeers.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "laptopcomputer.and.iphone")
                                .font(.system(size: 26))
                                .foregroundStyle(.secondary)
                            Text(L("尚未配对任何局域网设备。点击右上角「配对新设备…」即可开始零信任当面核验配对。"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(32)
                        .frame(maxWidth: .infinity)
                    } else {
                        ForEach(controller.syncPeers) { peer in
                            peerCard(peer, palette: palette)
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 680, height: 500)
        .background(palette.canvasBackground)
        .task { await controller.refreshLanSync() }
        .sheet(isPresented: $ui.showPairingSheet) {
            AILanSyncPairingSheet(controller: controller, isPresented: $ui.showPairingSheet)
        }
        .sheet(isPresented: $ui.showAuditSheet) {
            AILanSyncAuditSheet(controller: controller, isPresented: $ui.showAuditSheet)
        }
        .sheet(isPresented: $ui.showConfirmPanicLock) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("确认紧急冻结局域网同步？")).font(.headline)
                Text(L("将立即停用同步、取消配对窗口、强断全部活跃加密连接、关闭监听端口并注销局域网广播。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L("取消")) { ui.showConfirmPanicLock = false }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    Button(L("立即冻结")) {
                        ui.showConfirmPanicLock = false
                        Task { await controller.panicLockLanSync() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(20)
            .frame(width: 440)
        }
        .sheet(item: $ui.pendingRevokePeer) { peer in
            VStack(alignment: .leading, spacing: 12) {
                Text(L("解除配对并吊销信任：%@", peer.deviceName))
                    .font(.headline)
                Text(L("确定后将立即切断加密连接、删除对方公钥并加入吊销黑名单（重连返 ERR_PEER_REVOKED）。已同步到本机的历史记忆与会话会被完整保留。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L("取消")) { ui.pendingRevokePeer = nil }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    Button(L("确认吊销")) {
                        let pid = peer.peerID
                        ui.pendingRevokePeer = nil
                        Task { await controller.revokeSyncPeer(id: pid) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(20)
            .frame(width: 460)
        }
        .sheet(item: $ui.pendingAutoMergePeer) { peer in
            VStack(alignment: .leading, spacing: 12) {
                Text(L("切换为高信任「直接合并」？"))
                    .font(.headline)
                Text(L("仅建议用于您完全掌控的主力双机。即使启用直接合并，疑似提示词注入仍会被硬护栏降级到待审收件箱；且每次直接合并支持 30 天内按批次一键回滚。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L("保持进收件箱")) { ui.pendingAutoMergePeer = nil }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    Button(L("确认切换")) {
                        let pid = peer.peerID
                        ui.pendingAutoMergePeer = nil
                        Task { await controller.updateSyncPeerPolicy(peerID: pid, inboundMemoryMode: "auto_merge") }
                    }
                    .buttonStyle(.borderedProminent)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(20)
            .frame(width: 460)
        }
    }

    private func peerCard(_ peer: AISyncPeer, palette: SettingsPalette) -> some View {
        let (dotColor, statusLabel): (Color, String) = {
            switch peer.status {
            case "online": (.green, L("在线"))
            case "paused_manual": (.secondary, L("已手动暂停"))
            case "revoked_by_remote": (.red, L("已被对方解除信任"))
            default: (.secondary.opacity(0.6), L("离线"))
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Text(peer.deviceName)
                    .font(.system(size: 13.5, weight: .semibold))
                Text("(\(peer.os))")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text(statusLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(peer.status == "revoked_by_remote" ? AIContrastColor.dangerText(colorScheme) : .secondary)
                Spacer()
                Text("↓ \(peer.itemsReceived) · \(CleanerByteFormatter.format(peer.bytesReceived))  ↑ \(peer.itemsSent) · \(CleanerByteFormatter.format(peer.bytesSent))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(L("记忆（memory）"))
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { AISyncDirection(rawValue: peer.memoryDirection) ?? .bidirectional },
                            set: { val in
                                Task { await controller.updateSyncPeerPolicy(peerID: peer.peerID, memoryDirection: val.rawValue) }
                            }
                        )) {
                            ForEach(AISyncDirection.allCases) { d in Text(d.title).tag(d) }
                        }
                        .labelsHidden()
                        .controlSize(.regular)
                        .frame(minWidth: 96, minHeight: 28)
                        .fixedSize()
                    }
                    if let hint = peer.memoryEffective.restrictionHint {
                        Text(hint)
                            .font(.system(size: 10.5))
                            .foregroundStyle(AIContrastColor.warningText(colorScheme))
                    }
                    Picker(L("入站"), selection: Binding(
                        get: { AISyncInboundMemoryMode(rawValue: peer.inboundMemoryMode) ?? .staging },
                        set: { val in
                            if val == .autoMerge && peer.inboundMemoryMode != "auto_merge" {
                                ui.pendingAutoMergePeer = peer
                            } else {
                                Task { await controller.updateSyncPeerPolicy(peerID: peer.peerID, inboundMemoryMode: val.rawValue) }
                            }
                        }
                    )) {
                        ForEach(AISyncInboundMemoryMode.allCases) { m in Text(m.title).tag(m) }
                    }
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(L("会话（sessions）"))
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { AISyncDirection(rawValue: peer.sessionsDirection) ?? .bidirectional },
                            set: { val in
                                Task { await controller.updateSyncPeerPolicy(peerID: peer.peerID, sessionsDirection: val.rawValue) }
                            }
                        )) {
                            ForEach(AISyncDirection.allCases) { d in Text(d.title).tag(d) }
                        }
                        .labelsHidden()
                        .controlSize(.regular)
                        .frame(minWidth: 96, minHeight: 28)
                        .fixedSize()
                    }
                    if let hint = peer.sessionsEffective.restrictionHint {
                        Text(hint)
                            .font(.system(size: 10.5))
                            .foregroundStyle(AIContrastColor.warningText(colorScheme))
                    }
                    Text(L("只读追加，不改写本机原工具会话文件"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))
            }

            Text(L("预留插槽：Skill 库（规划中） · MCP 脱敏骨架（规划中）"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button(L("立即同步")) {
                    Task { await controller.syncPeerNow(id: peer.peerID) }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(peer.pausedManual || peer.revokedByRemote || controller.isSyncingLan)

                Button(peer.pausedManual ? L("恢复") : L("暂停")) {
                    Task { await controller.setSyncPeerPaused(id: peer.peerID, paused: !peer.pausedManual) }
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .disabled(peer.revokedByRemote)

                Spacer()

                Button(L("解除配对并吊销信任")) {
                    ui.pendingRevokePeer = peer
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .foregroundStyle(AIContrastColor.dangerText(colorScheme))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(palette.cardFill))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(palette.divider, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
    }
}

// MARK: - 30-Day Zero-Plaintext Audit, Strict Held Items & Batch Rollback

struct AILanSyncAuditSheet: View {
    @ObservedObject var controller: AIWorkbenchController
    @Binding var isPresented: Bool
    @StateObject private var ui = AILanSyncAuditUIState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = SettingsPalette(colorScheme)
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(AIContrastColor.successText(colorScheme))
                Text(L("同步与脱敏审计记录（零明文 · 最近 30 天）"))
                    .font(.headline)
                Spacer()
                Button(L("紧急冻结")) {
                    ui.showConfirmPanicLock = true
                }
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
                .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                Button(L("关闭")) {
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)
                .nativeButtonHover()
                .controlSize(.regular)
                .frame(minHeight: 28)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Rectangle().fill(palette.divider).frame(height: 0.5)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    if !controller.syncHeldItems.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("严格模式挂起项（%ld）", controller.syncHeldItems.count))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(AIContrastColor.warningText(colorScheme))
                            ForEach(controller.syncHeldItems) { item in
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(item.ruleCategories.joined(separator: ", "))
                                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                                        Spacer()
                                        Text(item.domainID)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(item.previewRedacted)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    HStack(spacing: 8) {
                                        Spacer()
                                        Button(L("永久跳过（仅本机）")) {
                                            Task { await controller.resolveSyncHeldItem(id: item.id, action: "skip_forever") }
                                        }
                                        .nativeButtonHover()
                                        .controlSize(.regular)
                                        .frame(minHeight: 28)
                                        Button(L("脱敏后发送")) {
                                            Task { await controller.resolveSyncHeldItem(id: item.id, action: "send_redacted") }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .nativeButtonHover()
                                        .controlSize(.regular)
                                        .frame(minHeight: 28)
                                    }
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 8).fill(palette.nestedCardFill))
                            }
                        }
                    }

                    Text(L("审计事件流水"))
                        .font(.system(size: 12.5, weight: .semibold))

                    if controller.syncAuditEntries.isEmpty {
                        Text(L("近 30 天暂无局域网同步审计记录。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(controller.syncAuditEntries) { entry in
                            let isAlert = AILanSyncValidator.isSecurityAlertEvent(entry.eventKind)
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        if isAlert {
                                            Image(systemName: "exclamationmark.shield.fill")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(AIContrastColor.dangerText(colorScheme))
                                        }
                                        Text(entry.eventKind)
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(isAlert ? AIContrastColor.dangerText(colorScheme) : .primary)
                                        if let peer = entry.peerName {
                                            Text(peer)
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                        }
                                        if !entry.ruleCategories.isEmpty {
                                            Text(entry.ruleCategories.joined(separator: ", "))
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(AIContrastColor.warningText(colorScheme))
                                        }
                                    }
                                    Text("\(entry.createdAt) · \(entry.summarySafe)")
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if entry.rolledBackAt != nil {
                                    Text(L("已撤销"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                } else if entry.rollbackable, let bid = entry.batchID {
                                    Button(L("撤销此批次")) {
                                        Task { await controller.rollbackLanSyncBatch(bid) }
                                    }
                                    .nativeButtonHover()
                                    .controlSize(.regular)
                                    .frame(minHeight: 28)
                                }
                            }
                            .padding(.vertical, 4)
                            .padding(.horizontal, isAlert ? 6 : 0)
                            .background(
                                isAlert
                                    ? RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(colorScheme == .dark ? 0.14 : 0.06))
                                    : nil
                            )
                            Rectangle().fill(palette.divider).frame(height: 0.5)
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 660, height: 480)
        .background(palette.canvasBackground)
        .task { await controller.refreshLanSync() }
        .sheet(isPresented: $ui.showConfirmPanicLock) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("确认紧急冻结局域网同步？")).font(.headline)
                Text(L("将立即停用同步、取消配对窗口、强断全部活跃加密连接、关闭监听端口并注销局域网广播。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L("取消")) { ui.showConfirmPanicLock = false }
                        .nativeButtonHover()
                        .controlSize(.regular)
                        .frame(minHeight: 28)
                    Button(L("立即冻结")) {
                        ui.showConfirmPanicLock = false
                        Task { await controller.panicLockLanSync() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .nativeButtonHover()
                    .controlSize(.regular)
                    .frame(minHeight: 28)
                }
            }
            .padding(20)
            .frame(width: 440)
        }
    }
}
