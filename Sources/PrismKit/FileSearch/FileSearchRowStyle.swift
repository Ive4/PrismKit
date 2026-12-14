// SPDX-License-Identifier: MIT

import SwiftUI

/// 文件、系统功能和固定项目使用同一套行高与选中样式。
struct FileSearchRowStyle: ViewModifier {
    let expanded: Bool
    let selected: Bool
    let hovering: Bool
    @Environment(\.colorScheme) private var colorScheme

    static let inset: CGFloat = 10
    static let spacing: CGFloat = 10

    static func iconSize(expanded: Bool) -> CGFloat { expanded ? 22 : 30 }

    func body(content: Content) -> some View {
        let palette = FileSearchPalette(colorScheme)
        let shape = RoundedRectangle(cornerRadius: expanded ? 6 : 8, style: .continuous)
        let fill: Color = selected ? palette.rowSelectedFill : (hovering ? palette.rowHoverFill : .clear)
        content
            .padding(.horizontal, Self.inset)
            .frame(height: expanded ? FileSearchView.expandedRowHeight : FileSearchView.rowHeight)
            .background(fill, in: shape)
            .overlay(alignment: .leading) {
                if selected {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 3, height: expanded ? 15 : 18)
                        .padding(.leading, 2)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
    }
}
