// SPDX-License-Identifier: MIT

import SwiftUI

/// 文件搜索框顶部的内联翻译结果行（输入 `fy <文本>` / `翻译 <文本>` 时显示）。
struct QuickTranslationRow: View {
    let state: QuickTranslationRowState
    let selected: Bool
    let expanded: Bool
    let onPrimary: () -> Void
    let onOpenPanel: () -> Void

    var body: some View {
        Button(action: onPrimary) {
            HoverReader { hovering in
                let iconSize = FileSearchRowStyle.iconSize(expanded: expanded)
                HStack(spacing: FileSearchRowStyle.spacing) {
                    IconBadge(symbol: "character.book.closed.fill", tint: .blue, size: iconSize)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            switch state.phase {
                            case .prompt:
                                Text(L("输入要翻译的内容，例如 fy hello"))
                                    .font(.system(size: expanded ? 13.5 : 14, weight: .medium))
                                    .foregroundStyle(.secondary)
                            case .loading:
                                Text(L("正在翻译…"))
                                    .font(.system(size: expanded ? 13.5 : 14, weight: .medium))
                                    .foregroundStyle(.secondary)
                                ProgressView()
                                    .controlSize(.mini)
                            case .ready(let result):
                                Text(result.translatedText.replacingOccurrences(of: "\n", with: " "))
                                    .font(.system(size: expanded ? 13.5 : 14, weight: .semibold))
                            case .failed(let message):
                                Text(message)
                                    .font(.system(size: expanded ? 13 : 13.5, weight: .medium))
                                    .foregroundStyle(.orange)
                            }
                        }

                        Text(subtitleText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)

                    Spacer(minLength: 6)

                    if case .ready(let result) = state.phase {
                        Text(result.languageSummary)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )
                    }

                    Button(action: onOpenPanel) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("在翻译窗口中打开"))
                    .opacity(selected || hovering ? 1 : 0.55)

                    if case .ready = state.phase {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .opacity(selected || hovering ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                }
                .modifier(FileSearchRowStyle(expanded: expanded, selected: selected, hovering: hovering))
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var subtitleText: String {
        switch state.phase {
        case .prompt:
            if let target = state.targetOverride {
                return L("目标语种：%@ · 按 Enter 打开翻译窗口", target.title)
            }
            return L("支持 fy->ja、fy:en 指定语种 · 按 Enter 打开翻译窗口")
        case .loading:
            return L("原文：%@", state.sourceText)
        case .ready(let result):
            var parts = [result.sourceText.replacingOccurrences(of: "\n", with: " ")]
            if let phonetic = result.pronunciation, !phonetic.isEmpty {
                parts.append("[\(phonetic)]")
            }
            parts.append(result.providerName)
            return parts.joined(separator: " · ")
        case .failed:
            return L("原文：%@ · 按 Enter 在翻译窗口中重试", state.sourceText)
        }
    }
}
