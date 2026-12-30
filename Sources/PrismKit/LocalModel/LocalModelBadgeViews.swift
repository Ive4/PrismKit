// SPDX-License-Identifier: MIT

import SwiftUI

// MARK: - Wrapping Flow Layout

struct LocalModelFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedWidth = proposal.width
        let maxWidth = proposedWidth ?? .greatestFiniteMagnitude
        let subProposal = ProposedViewSize(width: proposedWidth, height: nil)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let raw = subview.sizeThatFits(subProposal)
            let itemWidth = proposedWidth.map { min(raw.width, $0) } ?? raw.width
            if x > 0 && x + itemWidth > maxWidth + 0.5 {
                usedWidth = max(usedWidth, x - horizontalSpacing)
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            x += itemWidth + horizontalSpacing
            usedWidth = max(usedWidth, x - horizontalSpacing)
            rowHeight = max(rowHeight, raw.height)
        }
        let finalWidth = proposedWidth.map { min(usedWidth, $0) } ?? usedWidth
        return CGSize(width: finalWidth, height: subviews.isEmpty ? 0 : y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = max(0, bounds.width)
        let subProposal = ProposedViewSize(width: maxWidth, height: nil)
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let raw = subview.sizeThatFits(subProposal)
            let placedSize = CGSize(width: min(raw.width, maxWidth), height: raw.height)
            if x > bounds.minX && x + placedSize.width > bounds.maxX + 0.5 {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(placedSize))
            x += placedSize.width + horizontalSpacing
            rowHeight = max(rowHeight, placedSize.height)
        }
    }
}

// MARK: - Capability Badge

struct LocalModelCapabilityBadge: View {
    let capability: LocalModelCapability
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let (fg, bg): (Color, Color) = {
            switch capability {
            case .text:
                return (PrismColors.statusNeutralText, .secondary)
            case .vision:
                return (PrismColors.statusInfoText, .blue)
            case .audio:
                return (PrismColors.statusCheckText, .orange)
            case .reasoning:
                return (PrismContrastColor.purple(colorScheme), .purple)
            case .tools:
                return (PrismColors.statusSafeText, .green)
            case .code:
                return (PrismContrastColor.indigo(colorScheme), .indigo)
            case .embedding:
                return (PrismContrastColor.cyan(colorScheme), .cyan)
            case .imageGeneration:
                return (PrismColors.statusDangerText, .red)
            }
        }()
        PrismBadgePill(text: capability.title, symbol: capability.symbol, textColor: fg, bgTint: bg)
            .help(capability.beginnerDescription)
    }
}

// MARK: - Dense vs MoE Badge

struct LocalModelDensityBadge: View {
    let density: LocalModelDensity
    var activeParameterSize: String? = nil
    var expertCount: Int? = nil
    var activeExpertCount: Int? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let label = density.badgeText(
            activeParameterSize: activeParameterSize,
            expertCount: expertCount,
            activeExpertCount: activeExpertCount
        ) {
            let (symbol, fg, bg): (String, Color, Color) = {
                switch density {
                case .dense:
                    return ("square.grid.2x2.fill", PrismColors.statusNeutralText, .secondary)
                case .moe:
                    return ("sparkles", PrismContrastColor.indigo(colorScheme), .indigo)
                case .unknown:
                    return ("questionmark.circle", PrismColors.statusNeutralText, .secondary)
                }
            }()
            PrismBadgePill(text: label, symbol: symbol, textColor: fg, bgTint: bg, monospacedDigits: density == .moe)
                .help(density.beginnerDescription)
        }
    }
}

// MARK: - Model Trait Badge (Instruct / Base / Distill / Uncensored)

struct LocalModelTraitBadge: View {
    let trait: LocalModelTrait

    var body: some View {
        let (fg, bg): (Color, Color) = {
            switch trait {
            case .instruct:
                return (PrismColors.statusInfoText, .blue)
            case .base:
                return (PrismColors.statusCheckText, .orange)
            case .distill:
                return (PrismColors.statusNeutralText, .secondary)
            case .uncensored:
                return (PrismColors.statusNeutralText, .secondary)
            }
        }()
        PrismBadgePill(text: trait.title, symbol: trait.isWarning ? "exclamationmark.triangle.fill" : trait.symbol, textColor: fg, bgTint: bg)
            .help(trait.beginnerDescription)
    }
}

// MARK: - Combined Capability & Trait Strip

struct LocalModelCapabilityStrip: View {
    enum Style {
        case compactRow
        case detailFlow
    }

    let capabilities: [LocalModelCapability]
    var density: LocalModelDensity = .unknown
    var activeParameterSize: String? = nil
    var expertCount: Int? = nil
    var activeExpertCount: Int? = nil
    var traits: [LocalModelTrait] = []
    var style: Style = .compactRow
    var showInstructBadge: Bool = false

    private var visibleTraits: [LocalModelTrait] {
        traits.filter { trait in
            if trait == .instruct && !showInstructBadge && style == .compactRow {
                return false
            }
            return true
        }
    }

    var body: some View {
        switch style {
        case .compactRow:
            HStack(spacing: 4) {
                ForEach(capabilities) { cap in
                    LocalModelCapabilityBadge(capability: cap)
                }
                ForEach(visibleTraits) { trait in
                    LocalModelTraitBadge(trait: trait)
                }
            }
        case .detailFlow:
            LocalModelFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                ForEach(capabilities) { cap in
                    LocalModelCapabilityBadge(capability: cap)
                }
                LocalModelDensityBadge(
                    density: density,
                    activeParameterSize: activeParameterSize,
                    expertCount: expertCount,
                    activeExpertCount: activeExpertCount
                )
                ForEach(traits) { trait in
                    LocalModelTraitBadge(trait: trait)
                }
            }
        }
    }
}

// MARK: - Beginner Legend & Selection Guide Popover

@MainActor
private final class LocalModelGuidePopoverState: ObservableObject {
    @Published var isPresented = false
}

struct LocalModelGuidePopoverButton: View {
    @StateObject private var state = LocalModelGuidePopoverState()

    var body: some View {
        PrismIconButton(
            symbol: "questionmark.circle",
            size: .row,
            helpText: L("模型标签与选型指南")
        ) {
            state.isPresented.toggle()
        }
        .popover(isPresented: $state.isPresented, arrowEdge: .bottom) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L("模型标签与选型指南"))
                        .font(PrismTypography.sectionTitle)
                        .foregroundStyle(PrismColors.textPrimary)

                    // 1. Capabilities
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("1. 能力标签"))
                            .font(PrismTypography.metadataEmphasis)
                            .foregroundStyle(PrismColors.textSecondary)

                        ForEach(LocalModelCapability.allCases) { cap in
                            HStack(alignment: .top, spacing: 8) {
                                LocalModelCapabilityBadge(capability: cap)
                                    .frame(width: 66, alignment: .leading)
                                Text(cap.beginnerDescription)
                                    .font(PrismTypography.metadata)
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                    // 2. Dense vs MoE
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("2. 稠密 vs 非稠密（MoE 稀疏）"))
                            .font(PrismTypography.metadataEmphasis)
                            .foregroundStyle(PrismColors.textSecondary)

                        HStack(alignment: .top, spacing: 8) {
                            LocalModelDensityBadge(density: .dense)
                                .frame(width: 82, alignment: .leading)
                            Text(L("每次推理激活全部参数。结构简单稳定，内存与速度成正比。"))
                                .font(PrismTypography.metadata)
                                .foregroundStyle(PrismColors.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(alignment: .top, spacing: 8) {
                            LocalModelDensityBadge(density: .moe, activeParameterSize: "A3B")
                                .frame(width: 82, alignment: .leading)
                            Text(L("如 30B-A3B：总参数 30B（内存仍按 30B 算），但每次只激活 3B 专家，出字速度更快。"))
                                .font(PrismTypography.metadata)
                                .foregroundStyle(PrismColors.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                    // 3. Variant traits
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("3. 常见版本后缀"))
                            .font(PrismTypography.metadataEmphasis)
                            .foregroundStyle(PrismColors.textSecondary)

                        ForEach([LocalModelTrait.instruct, .base, .distill]) { trait in
                            HStack(alignment: .top, spacing: 8) {
                                LocalModelTraitBadge(trait: trait)
                                    .frame(width: 68, alignment: .leading)
                                Text(trait.beginnerDescription)
                                    .font(PrismTypography.metadata)
                                    .foregroundStyle(PrismColors.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    Rectangle().fill(PrismColors.borderSubtle).frame(height: 0.5)

                    // 4. Quantization & Format
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("4. 量化与格式推荐"))
                            .font(PrismTypography.metadataEmphasis)
                            .foregroundStyle(PrismColors.textSecondary)

                        bulletLine("Q4_K_M / 4-bit", L("体积、速度与质量最均衡（新手首选）"))
                        bulletLine("Q6_K / Q8_0 / 8-bit", L("高保真低损耗，适合内存充裕的机型"))
                        bulletLine("Q2_K / Q3_K", L("极限压缩，精度下降明显，仅作兜底"))
                        bulletLine("MLX vs GGUF", L("Apple Silicon 优先 MLX；跨平台与老模型选 GGUF（llama.cpp）"))
                    }
                }
                .padding(16)
            }
            .frame(width: 410, height: 470)
        }
    }

    private func bulletLine(_ key: String, _ desc: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(PrismColors.textPrimary)
                .frame(width: 118, alignment: .leading)
            Text(desc)
                .font(PrismTypography.metadata)
                .foregroundStyle(PrismColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
