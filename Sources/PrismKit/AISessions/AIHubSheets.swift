// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// MARK: - Distill-to-Memory Sheet

@MainActor
private final class AIHubDistillSheetUIState: ObservableObject {
    @Published var kind: AIMemoryProposalKind = .fact
    @Published var title: String = ""
    @Published var content: String = ""
    @Published var why: String = ""
    @Published var targetPath: String = ""
    @Published var isSubmitting: Bool = false
    @Published var initialized: Bool = false
}

struct AIHubDistillToMemorySheet: View {
    let target: AIHubDistillSheetTarget
    @Binding var isPresented: Bool
    let onSubmit: @MainActor (
        _ kind: AIMemoryProposalKind,
        _ title: String,
        _ content: String,
        _ why: String,
        _ project: String,
        _ targetPath: String,
        _ sessionGlobalID: String
    ) async -> Bool

    @StateObject private var ui = AIHubDistillSheetUIState()
    @FocusState private var titleFocused: Bool

    private var suggestedTargets: [String] {
        let proj = target.session.projectName.isEmpty ? "Project" : target.session.projectName
        return [
            "",
            "20-Memory/decisions.md",
            "10-Wiki/Projects/\(proj).md",
            "20-Memory/hot.md",
        ]
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return ZStack {
            PrismColors.scrim
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: PrismSpacing.small) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("提炼到记忆"))
                            .font(PrismTypography.sectionTitle)
                            .foregroundStyle(PrismColors.textPrimary)
                        Text(L("投递到收件箱，下次整理时由 Agent 编译进知识库"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textSecondary)
                    }
                    Spacer()
                    Button {
                        isPresented = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.prism(.quiet, size: .small, width: .square))
                    .help(L("关闭"))
                    .accessibilityLabel(L("关闭"))
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 12)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("类型"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(PrismColors.textSecondary)

                            FlowChipWrap(spacing: 5) {
                                ForEach(AIMemoryProposalKind.allCases) { kind in
                                    AIHubChipButton(
                                        title: kind.title,
                                        isSelected: ui.kind == kind
                                    ) {
                                        ui.kind = kind
                                    }
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text(L("标题"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(PrismColors.textSecondary)
                            TextField(L("一句话概括值得记住的事实或决策"), text: $ui.title)
                                .textFieldStyle(.plain)
                                .font(PrismTypography.body)
                                .foregroundStyle(PrismColors.textPrimary)
                                .focused($titleFocused)
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                        .fill(PrismColors.surfaceBase)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                        .strokeBorder(titleFocused ? PrismColors.actionPrimary : PrismColors.borderStrong, lineWidth: 1)
                                )
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text(L("内容"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(PrismColors.textSecondary)
                            TextEditor(text: $ui.content)
                                .font(PrismTypography.body)
                                .foregroundStyle(PrismColors.textPrimary)
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .frame(minHeight: 88, maxHeight: 140)
                                .background(
                                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                        .fill(PrismColors.surfaceBase)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                        .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                                )
                        }

                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(L("原因（可选）"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(PrismColors.textSecondary)
                                TextField(L("为什么值得记住"), text: $ui.why)
                                    .textFieldStyle(.plain)
                                    .font(PrismTypography.body)
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .padding(.horizontal, 10)
                                    .frame(height: 30)
                                    .background(
                                        RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                            .fill(PrismColors.surfaceBase)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                            .strokeBorder(PrismColors.borderStrong, lineWidth: 1)
                                    )
                            }
                            .frame(maxWidth: .infinity)

                            VStack(alignment: .leading, spacing: 5) {
                                Text(L("建议目标"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(PrismColors.textSecondary)
                                Picker("", selection: $ui.targetPath) {
                                    Text(L("自动（由整理 Agent 决定）")).tag("")
                                    ForEach(suggestedTargets.filter { !$0.isEmpty }, id: \.self) { path in
                                        Text(path).tag(path)
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: .infinity)
                            }
                            .frame(maxWidth: .infinity)
                        }

                        // Source session card
                        HStack(spacing: 10) {
                            AIHubToolMark(tool: target.session.tool, size: .small)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(target.session.title.isEmpty ? L("未命名会话") : target.session.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .lineLimit(1)
                                Text(sourceMetaSubtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(PrismColors.textTertiary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            PrismBadgePill(
                                text: L("来源"),
                                textColor: PrismColors.statusNeutralText,
                                bgTint: .secondary
                            )
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(PrismColors.surfaceBase)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                .allowsHitTesting(false)
                        )
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                }

                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                HStack(spacing: 8) {
                    HStack(spacing: 3) {
                        AIHubKeycap(label: "⌘")
                        AIHubKeycap(label: "↵")
                        Text(L("加入"))
                            .font(.system(size: 11))
                            .foregroundStyle(PrismColors.textTertiary)
                    }
                    Spacer()
                    Button(L("取消")) {
                        isPresented = false
                    }
                    .buttonStyle(.prism(.quiet, size: .regular))
                    .keyboardShortcut(.cancelAction)

                    Button {
                        submit()
                    } label: {
                        HStack(spacing: 5) {
                            if ui.isSubmitting {
                                ProgressView().controlSize(.mini)
                            }
                            Text(L("加入收件箱"))
                        }
                    }
                    .buttonStyle(.prism(.primary, size: .regular))
                    .disabled(ui.isSubmitting || ui.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(PrismColors.surfaceBase)
            }
            .frame(width: 560)
            .frame(maxHeight: 560)
            .background(shape.fill(PrismColors.surfaceCard))
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .shadow(color: Color.black.opacity(0.14), radius: 20, y: 8)
        }
        .onAppear {
            guard !ui.initialized else { return }
            ui.initialized = true
            if let turn = target.turn {
                let lower = turn.userText.lowercased()
                let isRule = lower.contains("约定") || lower.contains("规则") || lower.contains("decision")
                ui.kind = isRule ? .decision : .fact
                ui.title = String(turn.userText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
                ui.content = cleanMarkdownSnippet(turn.assistantText)
            } else {
                ui.kind = .fact
                ui.title = target.session.title
                let firstSnippet = target.session.turns.last.map { cleanMarkdownSnippet($0.assistantText) } ?? ""
                ui.content = firstSnippet
            }
            titleFocused = true
        }
    }

    private var sourceMetaSubtitle: String {
        var parts: [String] = []
        if let turn = target.turn {
            parts.append(L("第 %ld 轮", turn.turnIndex))
        }
        parts.append(target.session.nodeName.isEmpty ? L("本机") : target.session.nodeName)
        if !target.session.projectName.isEmpty {
            parts.append(target.session.projectName)
        }
        parts.append(AIHubFormatter.shortDateString(fromMs: target.session.updatedAtMs))
        return parts.joined(separator: " · ")
    }

    private func cleanMarkdownSnippet(_ raw: String) -> String {
        raw.replacingOccurrences(of: "```[\\s\\S]*?```", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[`*#]", with: "", options: .regularExpression)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .prefix(600)
            .description
    }

    private func submit() {
        let title = ui.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !ui.isSubmitting else { return }
        ui.isSubmitting = true
        let kind = ui.kind
        let content = ui.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let why = ui.why.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = target.session.projectName
        let targetPath = ui.targetPath
        let sessionID = target.session.globalID
        Task { @MainActor in
            let ok = await onSubmit(kind, title, content, why, project, targetPath, sessionID)
            ui.isSubmitting = false
            if ok {
                isPresented = false
            }
        }
    }
}

// MARK: - 6-Digit Pairing Sheet

@MainActor
private final class AIHubPairSheetUIState: ObservableObject {
    @Published var hostOrURI: String = ""
    @Published var digits: [String] = Array(repeating: "", count: 6)
    @Published var isPairing: Bool = false
    @Published var errorMessage: String? = nil

    var fullCode: String {
        digits.joined()
    }
}

struct AIHubPairDeviceSheet: View {
    @ObservedObject var controller: AISessionController
    let preselectedNode: DiscoveredSessionNode?
    @Binding var isPresented: Bool

    @StateObject private var ui = AIHubPairSheetUIState()
    @FocusState private var focusedDigit: Int?
    @FocusState private var hostFocused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.lg, style: .continuous)
        return ZStack {
            PrismColors.scrim
                .ignoresSafeArea()
                .onTapGesture {
                    if !ui.isPairing {
                        isPresented = false
                    }
                }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: PrismSpacing.small) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("配对新设备"))
                            .font(PrismTypography.sectionTitle)
                            .foregroundStyle(PrismColors.textPrimary)
                        Text(L("在对方设备的 PrismKit 或 prism-node 中打开「允许配对」，输入其显示的 6 位码"))
                            .font(PrismTypography.callout)
                            .foregroundStyle(PrismColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button {
                        isPresented = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.prism(.quiet, size: .small, width: .square))
                    .accessibilityLabel(L("关闭"))
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 12)

                VStack(alignment: .leading, spacing: 14) {
                    if let node = preselectedNode {
                        HStack(spacing: 10) {
                            AIHubOSIconBox(symbol: AIHubFormatter.platformSymbol(node.platform), size: .small)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(node.nodeName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(PrismColors.textPrimary)
                                Text(verbatim: "\(node.hostPort) · \(node.source.displayLabel)")
                                    .font(PrismTypography.monospaced(11))
                                    .foregroundStyle(PrismColors.textTertiary)
                            }
                            Spacer()
                            PrismBadgePill(
                                text: L("等待配对"),
                                textColor: PrismColors.statusCheckText,
                                bgTint: .orange
                            )
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(PrismColors.surfaceBase))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                                .allowsHitTesting(false)
                        )
                    } else {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(L("地址或配对链接"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(PrismColors.textSecondary)
                            HStack(spacing: 8) {
                                TextField("100.82.14.7:37225 / prism-node://pair?…", text: $ui.hostOrURI)
                                    .textFieldStyle(.plain)
                                    .font(PrismTypography.monospaced(12))
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .focused($hostFocused)
                                    .padding(.horizontal, 10)
                                    .frame(height: 32)
                                    .background(
                                        RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                            .fill(PrismColors.surfaceBase)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
                                            .strokeBorder(hostFocused ? PrismColors.actionPrimary : PrismColors.borderStrong, lineWidth: 1)
                                    )
                                Button(L("粘贴")) {
                                    if let str = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                                        ui.hostOrURI = str
                                        ui.errorMessage = nil
                                    }
                                }
                                .buttonStyle(.prism(.secondary, size: .small))
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("配对码"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(PrismColors.textSecondary)

                        HStack(spacing: 8) {
                            ForEach(0..<6, id: \.self) { index in
                                TextField("", text: Binding(
                                    get: { ui.digits[index] },
                                    set: { raw in
                                        let filtered = raw.filter(\.isNumber)
                                        if filtered.count > 1 {
                                            // Paste of multi-digit code
                                            let chars = Array(filtered.prefix(6 - index))
                                            for (offset, ch) in chars.enumerated() {
                                                ui.digits[index + offset] = String(ch)
                                            }
                                            focusedDigit = min(5, index + chars.count)
                                        } else {
                                            ui.digits[index] = String(filtered.prefix(1))
                                            if !ui.digits[index].isEmpty && index < 5 {
                                                focusedDigit = index + 1
                                            } else if ui.digits[index].isEmpty && index > 0 {
                                                focusedDigit = index - 1
                                            }
                                        }
                                        ui.errorMessage = nil
                                    }
                                ))
                                .textFieldStyle(.plain)
                                .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(PrismColors.textPrimary)
                                .multilineTextAlignment(.center)
                                .focused($focusedDigit, equals: index)
                                .frame(width: 44, height: 50)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(PrismColors.surfaceBase)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(focusedDigit == index ? PrismColors.actionPrimary : PrismColors.borderStrong, lineWidth: focusedDigit == index ? 1.5 : 1)
                                )
                            }
                        }
                    }

                    AIHubAssistCard(
                        tone: .info,
                        symbol: "shield",
                        title: L("首次连接请核对指纹"),
                        subtitle: L("配对码 5 分钟内有效，连续输错 5 次失效；之后的每个请求都带 Ed25519 签名与防重放校验。")
                    )

                    if let error = ui.errorMessage {
                        AIHubBanner(
                            tone: .danger,
                            symbol: "exclamationmark.triangle",
                            title: L("配对失败"),
                            subtitle: error
                        )
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 16)

                Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                HStack {
                    Spacer()
                    Button(L("取消")) {
                        isPresented = false
                    }
                    .buttonStyle(.prism(.quiet, size: .regular))
                    .keyboardShortcut(.cancelAction)

                    Button {
                        submit()
                    } label: {
                        HStack(spacing: 5) {
                            if ui.isPairing {
                                ProgressView().controlSize(.mini)
                            }
                            Text(L("配对"))
                        }
                    }
                    .buttonStyle(.prism(.primary, size: .regular))
                    .disabled(ui.isPairing || !canSubmit)
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(PrismColors.surfaceBase)
            }
            .frame(width: 500)
            .background(shape.fill(PrismColors.surfaceCard))
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .shadow(color: Color.black.opacity(0.14), radius: 20, y: 8)
        }
        .onAppear {
            if let node = preselectedNode {
                ui.hostOrURI = node.hostPort
                focusedDigit = 0
            } else {
                hostFocused = true
            }
        }
    }

    private var canSubmit: Bool {
        if let _ = preselectedNode {
            return ui.fullCode.count == 6
        }
        let host = ui.hostOrURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return false }
        return host.hasPrefix("prism-node://") || ui.fullCode.count == 6
    }

    private func submit() {
        let code = ui.fullCode
        ui.isPairing = true
        ui.errorMessage = nil
        Task { @MainActor in
            do {
                if let node = preselectedNode {
                    _ = try await controller.pairDiscoveredNode(node, code: code)
                } else {
                    let host = ui.hostOrURI.trimmingCharacters(in: .whitespacesAndNewlines)
                    _ = try await controller.pairNode(uriOrHostPort: host, code: code.count == 6 ? code : nil)
                }
                isPresented = false
            } catch {
                ui.errorMessage = error.localizedDescription
            }
            ui.isPairing = false
        }
    }
}
