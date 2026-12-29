// SPDX-License-Identifier: MIT

import SwiftUI

struct SystemFeatureRow: View {
    let feature: SystemFeature
    let selected: Bool
    let expanded: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HoverReader { hovering in
                let iconSize = FileSearchRowStyle.iconSize(expanded: expanded)
                HStack(spacing: FileSearchRowStyle.spacing) {
                    IconBadge(
                        symbol: feature.symbol,
                        tint: .accentColor,
                        size: iconSize,
                        customIcon: feature.destination == .action(.openAISessionsWorkbench)
                            ? AnyView(AIHubBrandIconView(variant: .mono, size: iconSize * 0.65, fallbackSymbol: feature.symbol))
                            : nil
                    )
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(feature.localizedTitle)
                            .font(.system(size: expanded ? 13 : 13.5, weight: selected ? .medium : .regular))
                        Text(feature.category)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: feature.isAction ? "play.fill" : "arrow.up.forward")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .opacity(selected || hovering ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .modifier(FileSearchRowStyle(expanded: expanded, selected: selected, hovering: hovering))
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
