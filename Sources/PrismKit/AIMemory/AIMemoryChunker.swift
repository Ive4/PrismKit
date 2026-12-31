// SPDX-License-Identifier: MIT

import Foundation

enum AIMemoryChunker {
    static let maxChars = 1000
    static let noOverlapLineChars = 800

    private struct TaggedLine {
        let lineNumber: Int
        let text: String
        let blockGroup: Int
    }

    private struct RawSection {
        var headingPath: String
        var startsWithHeading: Bool
        var headingLevel: Int
        var nextHeadingLevel: Int?
        var lines: [TaggedLine]
    }

    private struct LineUnit {
        let lines: [TaggedLine]
        let scalarCount: Int
    }

    /// Normalizes `\r\n` and `\r` to `\n`, splits into lines, and removes a single trailing
    /// empty element caused by a terminating newline (matching `AIMemoryVaultEngine.exactLineCount`).
    static func normalizedLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if normalized.hasSuffix("\n") && lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    /// Detects YAML frontmatter lines (`---` on line 1 through closing `---` or `...` line).
    /// Returns the 1-based line number of the closing delimiter (0 if no valid frontmatter).
    static func frontmatterLineCount(in lines: [String]) -> Int {
        guard lines.first == "---" else { return 0 }
        for idx in 1..<lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                return idx + 1
            }
        }
        return 0
    }

    /// Deterministically chunks a Markdown note by heading hierarchy with fenced-code-block protection,
    /// scalar-counted size limits (`maxChars = 1000`), and 1-line overlap on split sections.
    ///
    /// - Parameters:
    ///   - relPath: Normalized vault-relative note path.
    ///   - rawOrBody: Either full raw Markdown (pass `frontmatterOffset < 0`) or stripped body (`frontmatterOffset >= 0`).
    ///   - frontmatterOffset: Precomputed frontmatter line count, or `< 0` to auto-detect from `rawOrBody`.
    static func chunkMarkdownNote(
        relPath: String,
        rawOrBody: String,
        frontmatterOffset: Int = -1
    ) -> [AIMemoryNoteChunk] {
        let normPath = AIMemoryVaultEngine.normalizeRelativePath(relPath)
        let allLines = normalizedLines(rawOrBody)
        let fmOffset: Int
        let bodyLines: [String]
        let totalLines: Int

        if frontmatterOffset < 0 {
            fmOffset = frontmatterLineCount(in: allLines)
            bodyLines = fmOffset > 0 ? Array(allLines[fmOffset...]) : allLines
            totalLines = allLines.count
        } else {
            fmOffset = frontmatterOffset
            bodyLines = allLines
            totalLines = fmOffset + bodyLines.count
        }

        // Parse sections while respecting fenced code blocks.
        var headingStack = ["", "", "", ""]
        func currentHeadingPath() -> String {
            headingStack.filter { !$0.isEmpty }.joined(separator: " > ")
        }

        var sections: [RawSection] = []
        var active = RawSection(headingPath: "", startsWithHeading: false, headingLevel: 0, nextHeadingLevel: nil, lines: [])

        var inFence = false
        var fenceChar: Character = "`"
        var fenceLength = 0
        var nextFenceGroupID = 1
        var currentFenceGroupID = 0

        for (idx, line) in bodyLines.enumerated() {
            let lineNo = fmOffset + idx + 1

            if inFence {
                active.lines.append(TaggedLine(lineNumber: lineNo, text: line, blockGroup: currentFenceGroupID))
                if isClosingFence(line, char: fenceChar, minLength: fenceLength) {
                    inFence = false
                    currentFenceGroupID = 0
                }
                continue
            }

            if let opening = detectFenceMarker(line) {
                inFence = true
                fenceChar = opening.char
                fenceLength = opening.length
                currentFenceGroupID = nextFenceGroupID
                nextFenceGroupID += 1
                active.lines.append(TaggedLine(lineNumber: lineNo, text: line, blockGroup: currentFenceGroupID))
                continue
            }

            if let heading = parseATXHeading(line) {
                if !active.lines.isEmpty {
                    active.nextHeadingLevel = heading.level
                    sections.append(active)
                }
                headingStack[heading.level - 1] = heading.text
                if heading.level < 4 {
                    for clearIdx in heading.level..<4 {
                        headingStack[clearIdx] = ""
                    }
                }
                active = RawSection(
                    headingPath: currentHeadingPath(),
                    startsWithHeading: true,
                    headingLevel: heading.level,
                    nextHeadingLevel: nil,
                    lines: [TaggedLine(lineNumber: lineNo, text: line, blockGroup: 0)]
                )
                continue
            }

            active.lines.append(TaggedLine(lineNumber: lineNo, text: line, blockGroup: 0))
        }

        if !active.lines.isEmpty {
            sections.append(active)
        }

        var chunks: [AIMemoryNoteChunk] = []

        for section in sections {
            guard let firstNonEmpty = section.lines.firstIndex(where: isNonEmptyLine),
                  let lastNonEmpty = section.lines.lastIndex(where: isNonEmptyLine) else {
                continue
            }
            let trimmed = Array(section.lines[firstNonEmpty...lastNonEmpty])

            // Skip heading-only parent sections immediately followed by a deeper child heading.
            if section.startsWithHeading,
               section.headingLevel > 0,
               let nextLevel = section.nextHeadingLevel,
               nextLevel > section.headingLevel,
               trimmed.count == 1 {
                continue
            }

            let sectionParts = splitSectionLines(trimmed, headingPath: section.headingPath)
            chunks.append(contentsOf: sectionParts)
        }

        if chunks.isEmpty {
            let line = max(1, totalLines)
            return [
                AIMemoryNoteChunk(
                    chunkID: "\(normPath)#0",
                    path: normPath,
                    ordinal: 0,
                    headingPath: "",
                    startLine: line,
                    endLine: line,
                    charCount: 0,
                    content: ""
                )
            ]
        }

        for idx in chunks.indices {
            chunks[idx].ordinal = idx
            chunks[idx].chunkID = "\(normPath)#\(idx)"
            chunks[idx].path = normPath
        }
        return chunks
    }

    private static func splitSectionLines(_ lines: [TaggedLine], headingPath: String) -> [AIMemoryNoteChunk] {
        let joined = lines.map(\.text).joined(separator: "\n")
        let fullCount = joined.unicodeScalars.count
        if fullCount <= maxChars {
            return [
                AIMemoryNoteChunk(
                    chunkID: "",
                    path: "",
                    ordinal: 0,
                    headingPath: headingPath,
                    startLine: lines.first!.lineNumber,
                    endLine: lines.last!.lineNumber,
                    charCount: fullCount,
                    content: joined
                )
            ]
        }

        // Group lines so fenced code blocks stay atomic unless a single code block exceeds maxChars.
        var units: [LineUnit] = []
        var i = 0
        while i < lines.count {
            let groupID = lines[i].blockGroup
            if groupID == 0 {
                units.append(LineUnit(lines: [lines[i]], scalarCount: lines[i].text.unicodeScalars.count))
                i += 1
                continue
            }

            var j = i + 1
            while j < lines.count && lines[j].blockGroup == groupID {
                j += 1
            }
            let blockLines = Array(lines[i..<j])
            let blockScalarCount = scalarCountJoinedByNewline(blockLines)
            if blockScalarCount <= maxChars {
                units.append(LineUnit(lines: blockLines, scalarCount: blockScalarCount))
            } else {
                for bLine in blockLines {
                    units.append(LineUnit(lines: [bLine], scalarCount: bLine.text.unicodeScalars.count))
                }
            }
            i = j
        }

        var result: [AIMemoryNoteChunk] = []
        var unitIndex = 0
        var pendingOverlap: TaggedLine? = nil

        while unitIndex < units.count {
            var chunkLines: [TaggedLine] = []
            var chunkScalarCount = 0

            if let overlap = pendingOverlap {
                let overlapLen = overlap.text.unicodeScalars.count
                let firstUnitLen = units[unitIndex].scalarCount
                if overlapLen < noOverlapLineChars && overlapLen + 1 + firstUnitLen <= maxChars {
                    chunkLines.append(overlap)
                    chunkScalarCount = overlapLen
                }
            }
            pendingOverlap = nil

            while unitIndex < units.count {
                let unit = units[unitIndex]
                let added = chunkLines.isEmpty ? unit.scalarCount : (1 + unit.scalarCount)
                if !chunkLines.isEmpty && chunkScalarCount + added > maxChars {
                    break
                }
                chunkLines.append(contentsOf: unit.lines)
                chunkScalarCount += added
                unitIndex += 1
                if chunkScalarCount >= maxChars {
                    break
                }
            }

            if let firstNonEmpty = chunkLines.firstIndex(where: isNonEmptyLine),
               let lastNonEmpty = chunkLines.lastIndex(where: isNonEmptyLine) {
                let slice = Array(chunkLines[firstNonEmpty...lastNonEmpty])
                let content = slice.map(\.text).joined(separator: "\n")
                result.append(
                    AIMemoryNoteChunk(
                        chunkID: "",
                        path: "",
                        ordinal: 0,
                        headingPath: headingPath,
                        startLine: slice.first!.lineNumber,
                        endLine: slice.last!.lineNumber,
                        charCount: content.unicodeScalars.count,
                        content: content
                    )
                )

                if unitIndex < units.count {
                    let lastLine = slice.last!
                    if lastLine.blockGroup == 0 && lastLine.text.unicodeScalars.count < noOverlapLineChars {
                        pendingOverlap = lastLine
                    }
                }
            }
        }

        return result
    }

    private static func scalarCountJoinedByNewline(_ lines: [TaggedLine]) -> Int {
        guard !lines.isEmpty else { return 0 }
        var total = lines.count - 1
        for line in lines {
            total += line.text.unicodeScalars.count
        }
        return total
    }

    private static func isNonEmptyLine(_ line: TaggedLine) -> Bool {
        !line.text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func detectFenceMarker(_ line: String) -> (char: Character, length: Int)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        var count = 0
        for ch in trimmed {
            if ch == first {
                count += 1
            } else {
                break
            }
        }
        guard count >= 3 else { return nil }
        return (first, count)
    }

    private static func isClosingFence(_ line: String, char: Character, minLength: Int) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var count = 0
        for ch in trimmed {
            if ch == char {
                count += 1
            } else {
                return false
            }
        }
        return count >= minLength
    }

    private static func parseATXHeading(_ line: String) -> (level: Int, text: String)? {
        guard line.hasPrefix("#") else { return nil }
        var chars = line[...]
        var level = 0
        while chars.first == "#" {
            level += 1
            chars = chars.dropFirst()
        }
        guard (1...4).contains(level) else { return nil }
        guard let sep = chars.first, sep == " " || sep == "\t" else { return nil }

        var title = String(chars).trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }

        // Strip optional closing `#` sequence preceded by whitespace.
        if title.hasSuffix("#") {
            let trimmedRight = title.dropLast(0)
            var idx = trimmedRight.endIndex
            while idx > trimmedRight.startIndex {
                let prev = trimmedRight.index(before: idx)
                if trimmedRight[prev] == "#" {
                    idx = prev
                } else {
                    break
                }
            }
            if idx == trimmedRight.startIndex {
                return nil
            }
            let beforeHashes = trimmedRight[..<idx]
            if let lastBefore = beforeHashes.last, lastBefore == " " || lastBefore == "\t" {
                title = String(beforeHashes).trimmingCharacters(in: .whitespaces)
            }
        }

        guard !title.isEmpty else { return nil }
        return (level, title)
    }
}
