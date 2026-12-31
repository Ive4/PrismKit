// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI

enum AISessionMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case codeBlock(language: String?, code: String)
    case blockquote(text: String)
    case bulletList(items: [String])
    case numberedList(items: [NumberedItem])
    case table(headers: [String], rows: [[String]])
    case divider
    case paragraph(text: String)

    struct NumberedItem: Equatable, Sendable {
        var marker: String
        var text: String
    }
}

enum AISessionRenderedMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, attributed: AttributedString)
    case codeBlock(language: String?, code: String)
    case blockquote(attributed: AttributedString)
    case bulletList(items: [AttributedString])
    case numberedList(items: [NumberedItem])
    case table(headers: [AttributedString], rows: [[AttributedString]])
    case divider
    case paragraph(attributed: AttributedString)

    struct NumberedItem: Equatable, Sendable {
        var marker: String
        var attributed: AttributedString
    }
}

enum AISessionMarkdownParser {
    static func parse(_ raw: String) -> [AISessionMarkdownBlock] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var blocks: [AISessionMarkdownBlock] = []
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphBuffer.removeAll()
            if !joined.isEmpty {
                blocks.append(.paragraph(text: joined))
            }
        }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code blocks (``` or ~~~)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                let fence = String(trimmed.prefix(3))
                let info = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                let lang = info.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init)
                i += 1
                var codeLines: [String] = []
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(language: (lang?.isEmpty == false) ? lang : nil, code: codeLines.joined(separator: "\n")))
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            if isDivider(trimmed) {
                flushParagraph()
                blocks.append(.divider)
                i += 1
                continue
            }

            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(heading)
                i += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoteLines: [String] = []
                while i < lines.count {
                    let qt = lines[i].trimmingCharacters(in: .whitespaces)
                    guard qt.hasPrefix(">") else { break }
                    var content = qt.dropFirst()
                    if content.hasPrefix(" ") { content = content.dropFirst() }
                    quoteLines.append(String(content))
                    i += 1
                }
                blocks.append(.blockquote(text: quoteLines.joined(separator: "\n")))
                continue
            }

            // GFM Table: header row + separator row (| --- | --- |)
            if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flushParagraph()
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rt = lines[i].trimmingCharacters(in: .whitespaces)
                    guard rt.contains("|"), !rt.isEmpty else { break }
                    rows.append(splitTableRow(rt))
                    i += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            if let bulletText = parseBulletItem(trimmed) {
                flushParagraph()
                var items = [bulletText]
                i += 1
                while i < lines.count {
                    let bt = lines[i].trimmingCharacters(in: .whitespaces)
                    guard let next = parseBulletItem(bt) else { break }
                    items.append(next)
                    i += 1
                }
                blocks.append(.bulletList(items: items))
                continue
            }

            if let ordered = parseNumberedItem(trimmed) {
                flushParagraph()
                var items = [ordered]
                i += 1
                while i < lines.count {
                    let ot = lines[i].trimmingCharacters(in: .whitespaces)
                    guard let next = parseNumberedItem(ot) else { break }
                    items.append(next)
                    i += 1
                }
                blocks.append(.numberedList(items: items))
                continue
            }

            paragraphBuffer.append(line)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    static func renderBlocks(_ raw: String) -> [AISessionRenderedMarkdownBlock] {
        parse(raw).map { block in
            switch block {
            case .heading(let level, let text):
                return .heading(level: level, attributed: inlineAttributedString(text))
            case .codeBlock(let language, let code):
                return .codeBlock(language: language, code: code)
            case .blockquote(let text):
                return .blockquote(attributed: inlineAttributedString(text))
            case .bulletList(let items):
                return .bulletList(items: items.map(inlineAttributedString))
            case .numberedList(let items):
                return .numberedList(items: items.map {
                    .init(marker: $0.marker, attributed: inlineAttributedString($0.text))
                })
            case .table(let headers, let rows):
                return .table(
                    headers: headers.map(inlineAttributedString),
                    rows: rows.map { $0.map(inlineAttributedString) }
                )
            case .divider:
                return .divider
            case .paragraph(let text):
                return .paragraph(attributed: inlineAttributedString(text))
            }
        }
    }

    static func inlineAttributedString(_ text: String) -> AttributedString {
        guard needsMarkdownInlineParsing(text) else {
            return AttributedString(text)
        }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        if let attr = try? AttributedString(markdown: text, options: options) {
            return attr
        }
        return AttributedString(text)
    }

    private static func needsMarkdownInlineParsing(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 42, // *
                 95, // _
                 96, // `
                 91, // [
                 126, // ~
                 92, // \
                 60, // <
                 38, // &
                 58: // :
                return true
            default:
                continue
            }
        }
        return false
    }

    private static func isDivider(_ trimmed: String) -> Bool {
        let chars = trimmed.filter { !$0.isWhitespace }
        guard chars.count >= 3, let first = chars.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return chars.allSatisfy { $0 == first }
    }

    private static func parseHeading(_ trimmed: String) -> AISessionMarkdownBlock? {
        guard trimmed.hasPrefix("#") else { return nil }
        var level = 0
        for ch in trimmed {
            if ch == "#" && level < 6 { level += 1 } else { break }
        }
        let rest = trimmed.dropFirst(level)
        guard level > 0, rest.hasPrefix(" ") else { return nil }
        return .heading(level: level, text: rest.trimmingCharacters(in: .whitespaces))
    }

    private static func parseBulletItem(_ trimmed: String) -> String? {
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            return String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func parseNumberedItem(_ trimmed: String) -> AISessionMarkdownBlock.NumberedItem? {
        var idx = trimmed.startIndex
        var digitCount = 0
        while idx < trimmed.endIndex {
            let scalar = trimmed[idx].unicodeScalars.first
            guard let scalar, trimmed[idx].unicodeScalars.count == 1, scalar.value >= 48, scalar.value <= 57 else {
                break
            }
            digitCount += 1
            idx = trimmed.index(after: idx)
        }
        guard digitCount > 0, idx < trimmed.endIndex else { return nil }
        let punct = trimmed[idx]
        guard punct == "." || punct == ")" else { return nil }
        let afterPunct = trimmed.index(after: idx)
        guard afterPunct < trimmed.endIndex, trimmed[afterPunct].isWhitespace else { return nil }
        var bodyStart = afterPunct
        while bodyStart < trimmed.endIndex, trimmed[bodyStart].isWhitespace {
            bodyStart = trimmed.index(after: bodyStart)
        }
        let marker = String(trimmed[..<afterPunct])
        let body = trimmed[bodyStart...].trimmingCharacters(in: .whitespaces)
        return AISessionMarkdownBlock.NumberedItem(marker: marker, text: body)
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") && trimmed.contains("-") else { return false }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let cleaned = cell.trimmingCharacters(in: .whitespaces)
            guard !cleaned.isEmpty else { return false }
            return cleaned.allSatisfy { $0 == "-" || $0 == ":" } && cleaned.contains("-")
        }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
    }
}

/// Stateless Warm Graphite Markdown renderer for AI session turns (zero `@State`).
struct AISessionMarkdownView: View {
    let markdown: String
    var renderedBlocks: [AISessionRenderedMarkdownBlock]? = nil
    var onCopyCode: ((String) -> Void)? = nil

    private var resolvedBlocks: [AISessionRenderedMarkdownBlock] {
        if let renderedBlocks {
            return renderedBlocks
        }
        return AISessionMarkdownParser.renderBlocks(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(resolvedBlocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: AISessionRenderedMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let attributed):
            Text(attributed)
                .font(headingFont(level))
                .foregroundStyle(PrismColors.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(.top, level <= 2 ? 4 : 2)

        case .codeBlock(let language, let code):
            codeBlockView(language: language, code: code)

        case .blockquote(let attributed):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(PrismColors.borderStrong)
                    .frame(width: 3)
                Text(attributed)
                    .font(PrismTypography.callout)
                    .foregroundStyle(PrismColors.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)

        case .bulletList(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .font(PrismTypography.body.weight(.semibold))
                            .foregroundStyle(PrismColors.textTertiary)
                            .frame(width: 12, alignment: .center)
                        Text(item)
                            .font(PrismTypography.body)
                            .foregroundStyle(PrismColors.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .numberedList(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 6) {
                        Text(verbatim: item.marker)
                            .font(PrismTypography.numbers(11.5, weight: .semibold))
                            .foregroundStyle(PrismColors.textTertiary)
                            .frame(minWidth: 18, alignment: .trailing)
                        Text(item.attributed)
                            .font(PrismTypography.body)
                            .foregroundStyle(PrismColors.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .table(let headers, let rows):
            tableView(headers: headers, rows: rows)

        case .divider:
            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)
                .padding(.vertical, 4)

        case .paragraph(let attributed):
            Text(attributed)
                .font(PrismTypography.body)
                .foregroundStyle(PrismColors.textPrimary)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }

    private func codeBlockView(language: String?, code: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: language ?? "code")
                    .font(PrismTypography.monospaced(10.5, weight: .semibold))
                    .foregroundStyle(PrismColors.textTertiary)
                Spacer()
                if let onCopyCode {
                    Button {
                        onCopyCode(code)
                    } label: {
                        Label(L("复制代码"), systemImage: "doc.on.doc")
                            .font(PrismTypography.metadata)
                    }
                    .buttonStyle(.prism(.quiet, size: .small))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(PrismColors.fillSecondary)

            Rectangle()
                .fill(PrismColors.borderSubtle)
                .frame(height: 0.5)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: code)
                    .font(PrismTypography.monospaced(11.5))
                    .foregroundStyle(PrismColors.textPrimary)
                    .textSelection(.enabled)
                    .lineSpacing(2)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PrismColors.surfaceBase))
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }

    private func tableView(headers: [AttributedString], rows: [[AttributedString]]) -> some View {
        let shape = RoundedRectangle(cornerRadius: PrismRadius.md, style: .continuous)
        let colCount = max(headers.count, rows.map(\.count).max() ?? 0)
        return ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<colCount, id: \.self) { col in
                        let cell = col < headers.count ? headers[col] : AttributedString()
                        MarkdownTableCellClamp(minWidth: 72, maxWidth: 320) {
                            Text(cell)
                                .font(PrismTypography.metadataEmphasis)
                                .foregroundStyle(PrismColors.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                        }
                    }
                }
                .background(PrismColors.fillSecondary)

                ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                    Rectangle()
                        .fill(PrismColors.borderSubtle)
                        .frame(height: 0.5)
                        .gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(0..<colCount, id: \.self) { col in
                            let cell = col < row.count ? row[col] : AttributedString()
                            MarkdownTableCellClamp(minWidth: 72, maxWidth: 320) {
                                Text(cell)
                                    .font(PrismTypography.callout)
                                    .foregroundStyle(PrismColors.textSecondary)
                                    .textSelection(.enabled)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                            }
                        }
                    }
                    .background(rIdx.isMultiple(of: 2) ? PrismColors.surfaceBase : PrismColors.surfaceCard)
                }
            }
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(PrismColors.borderSubtle, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return PrismTypography.sectionTitle.weight(.bold)
        case 2: return PrismTypography.sectionTitle
        default: return PrismTypography.headline
        }
    }
}

private struct MarkdownTableCellClamp: Layout {
    var minWidth: CGFloat
    var maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let sub = subviews.first else { return .zero }
        let cap = min(proposal.width ?? maxWidth, maxWidth)
        let size = sub.sizeThatFits(ProposedViewSize(width: cap, height: nil))
        return CGSize(width: max(minWidth, min(size.width, cap)), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let sub = subviews.first else { return }
        sub.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}
