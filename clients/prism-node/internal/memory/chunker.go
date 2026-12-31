// SPDX-License-Identifier: MIT
package memory

import (
	"fmt"
	"strings"
	"unicode"
)

const (
	defaultChunkMaxChars     = 1000
	defaultChunkOverlapLimit = 800
)

// SplitFrontmatterLines normalizes line endings (\r\n/\r -> \n) and splits a YAML
// frontmatter block from the remaining body lines, returning the exact number of
// lines consumed by the frontmatter block (so body line 1 maps to fmLines + 1).
func SplitFrontmatterLines(rawText string) (body string, fmLines int) {
	text := strings.ReplaceAll(rawText, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	if !strings.HasPrefix(text, "---\n") && text != "---" {
		return text, 0
	}
	lines := strings.Split(text, "\n")
	if len(lines) == 0 || lines[0] != "---" {
		return text, 0
	}
	closingIdx := -1
	for i := 1; i < len(lines); i++ {
		tr := strings.TrimSpace(lines[i])
		if tr == "---" || tr == "..." {
			closingIdx = i
			break
		}
	}
	if closingIdx < 0 {
		return text, 0
	}
	fmLines = closingIdx + 1
	if fmLines >= len(lines) {
		return "", fmLines
	}
	return strings.Join(lines[fmLines:], "\n"), fmLines
}

type indexedLine struct {
	num         int // 1-based original file line number
	text        string
	inCodeBlock bool
	isFenceEnd  bool
}

type chunkAtomicUnit struct {
	lines       []indexedLine
	isCodeBlock bool
}

// ChunkMarkdownNote splits a Markdown note into heading-aware, code-fence-safe
// chunks with exact 1-based original file line numbers.
//
// If frontmatterOffset < 0, rawOrBody is inspected for a leading YAML frontmatter
// block to derive the offset automatically; otherwise frontmatterOffset is added
// to every body line number.
func ChunkMarkdownNote(relPath, rawOrBody string, frontmatterOffset int) []NoteChunk {
	normPath := NormalizeRelativePath(relPath)
	var body string
	offset := frontmatterOffset
	if offset < 0 {
		body, offset = SplitFrontmatterLines(rawOrBody)
	} else {
		body = strings.ReplaceAll(rawOrBody, "\r\n", "\n")
		body = strings.ReplaceAll(body, "\r", "\n")
	}

	bodyLineCount := ExactLineCount(body)
	totalLines := offset + bodyLineCount
	if totalLines < 1 {
		totalLines = 1
	}

	if strings.TrimSpace(body) == "" {
		return []NoteChunk{{
			ChunkID:     fmt.Sprintf("%s#0", normPath),
			Path:        normPath,
			Ordinal:     0,
			HeadingPath: "",
			StartLine:   totalLines,
			EndLine:     totalLines,
			Content:     "",
			CharCount:   0,
		}}
	}

	rawLines := strings.Split(body, "\n")
	if strings.HasSuffix(body, "\n") && len(rawLines) > 0 && rawLines[len(rawLines)-1] == "" {
		rawLines = rawLines[:len(rawLines)-1]
	}

	type section struct {
		headingPath string
		hasHeading  bool
		level       int
		lines       []indexedLine
	}

	var stack [4]string
	currentHeadingPath := func() string {
		var parts []string
		for _, h := range stack {
			if h != "" {
				parts = append(parts, h)
			}
		}
		return strings.Join(parts, " > ")
	}

	var sections []section
	var curSec *section

	inFence := false
	var fenceChar byte
	fenceLen := 0

	flushSection := func(nextLevel int) {
		if curSec == nil {
			return
		}
		trimmed := trimBlankIndexedLines(curSec.lines)
		if len(trimmed) == 0 {
			curSec = nil
			return
		}
		// Skip heading-only section only when immediately followed by a deeper subheading.
		if curSec.hasHeading && nextLevel > curSec.level && len(trimmed) == 1 {
			curSec = nil
			return
		}
		curSec.lines = trimmed
		sections = append(sections, *curSec)
		curSec = nil
	}

	for i, line := range rawLines {
		lineNum := offset + i + 1
		tr := strings.TrimSpace(line)

		if inFence {
			isEnd := isClosingFence(tr, fenceChar, fenceLen)
			if curSec == nil {
				curSec = &section{headingPath: currentHeadingPath()}
			}
			curSec.lines = append(curSec.lines, indexedLine{
				num:         lineNum,
				text:        line,
				inCodeBlock: true,
				isFenceEnd:  isEnd,
			})
			if isEnd {
				inFence = false
				fenceChar = 0
				fenceLen = 0
			}
			continue
		}

		if ch, n, ok := parseOpeningFence(tr); ok {
			inFence = true
			fenceChar = ch
			fenceLen = n
			if curSec == nil {
				curSec = &section{headingPath: currentHeadingPath()}
			}
			curSec.lines = append(curSec.lines, indexedLine{
				num:         lineNum,
				text:        line,
				inCodeBlock: true,
			})
			continue
		}

		if level, heading, ok := parseATXHeading(line); ok {
			flushSection(level)
			stack[level-1] = heading
			for k := level; k < len(stack); k++ {
				stack[k] = ""
			}
			curSec = &section{
				headingPath: currentHeadingPath(),
				hasHeading:  true,
				level:       level,
				lines: []indexedLine{{
					num:  lineNum,
					text: line,
				}},
			}
			continue
		}

		if curSec == nil {
			curSec = &section{headingPath: currentHeadingPath()}
		}
		curSec.lines = append(curSec.lines, indexedLine{
			num:  lineNum,
			text: line,
		})
	}
	flushSection(0)

	var chunks []NoteChunk
	for _, sec := range sections {
		subChunks := splitSectionIntoChunks(sec.lines, defaultChunkMaxChars, defaultChunkOverlapLimit)
		for _, sc := range subChunks {
			content := joinIndexedLines(sc)
			ordinal := len(chunks)
			chunks = append(chunks, NoteChunk{
				ChunkID:     fmt.Sprintf("%s#%d", normPath, ordinal),
				Path:        normPath,
				Ordinal:     ordinal,
				HeadingPath: sec.headingPath,
				StartLine:   sc[0].num,
				EndLine:     sc[len(sc)-1].num,
				Content:     content,
				CharCount:   len([]rune(content)),
			})
		}
	}

	if len(chunks) == 0 {
		return []NoteChunk{{
			ChunkID:     fmt.Sprintf("%s#0", normPath),
			Path:        normPath,
			Ordinal:     0,
			HeadingPath: "",
			StartLine:   totalLines,
			EndLine:     totalLines,
			Content:     "",
			CharCount:   0,
		}}
	}
	return chunks
}

func parseOpeningFence(trimmed string) (char byte, count int, ok bool) {
	if len(trimmed) < 3 {
		return 0, 0, false
	}
	ch := trimmed[0]
	if ch != '`' && ch != '~' {
		return 0, 0, false
	}
	n := 0
	for n < len(trimmed) && trimmed[n] == ch {
		n++
	}
	if n < 3 {
		return 0, 0, false
	}
	return ch, n, true
}

func isClosingFence(trimmed string, fenceChar byte, minLen int) bool {
	if len(trimmed) < minLen {
		return false
	}
	n := 0
	for n < len(trimmed) && trimmed[n] == fenceChar {
		n++
	}
	if n < minLen {
		return false
	}
	return n == len(trimmed)
}

func parseATXHeading(line string) (level int, title string, ok bool) {
	n := 0
	for n < len(line) && line[n] == '#' {
		n++
	}
	if n < 1 || n > 4 || n >= len(line) {
		return 0, "", false
	}
	if line[n] != ' ' && line[n] != '\t' {
		return 0, "", false
	}
	rest := strings.TrimSpace(line[n:])
	if rest == "" {
		return 0, "", false
	}
	// Strip optional closing ATX hashes preceded by whitespace.
	end := len(rest)
	for end > 0 && rest[end-1] == '#' {
		end--
	}
	if end < len(rest) {
		if end == 0 {
			return 0, "", false
		}
		trimmedBefore := []rune(rest[:end])
		if unicode.IsSpace(trimmedBefore[len(trimmedBefore)-1]) {
			rest = strings.TrimSpace(rest[:end])
		}
	}
	if rest == "" {
		return 0, "", false
	}
	return n, rest, true
}

func trimBlankIndexedLines(lines []indexedLine) []indexedLine {
	start := 0
	for start < len(lines) && strings.TrimSpace(lines[start].text) == "" {
		start++
	}
	end := len(lines)
	for end > start && strings.TrimSpace(lines[end-1].text) == "" {
		end--
	}
	return lines[start:end]
}

func joinIndexedLines(lines []indexedLine) string {
	if len(lines) == 0 {
		return ""
	}
	parts := make([]string, len(lines))
	for i, l := range lines {
		parts[i] = l.text
	}
	return strings.Join(parts, "\n")
}

func linesRuneCount(lines []indexedLine) int {
	if len(lines) == 0 {
		return 0
	}
	total := len(lines) - 1 // newlines between lines
	for _, l := range lines {
		total += len([]rune(l.text))
	}
	return total
}

func groupLinesIntoUnits(lines []indexedLine, maxChars int) []chunkAtomicUnit {
	var units []chunkAtomicUnit
	for i := 0; i < len(lines); {
		if lines[i].inCodeBlock {
			j := i
			for j < len(lines) && lines[j].inCodeBlock {
				j++
				if lines[j-1].isFenceEnd {
					break
				}
			}
			block := lines[i:j]
			if linesRuneCount(block) > maxChars {
				// Oversized code block (> maxChars): expand into per-line units so
				// preceding short lines (e.g. the heading) pack with the fence start.
				for k := i; k < j; k++ {
					units = append(units, chunkAtomicUnit{
						lines:       lines[k : k+1],
						isCodeBlock: true,
					})
				}
			} else {
				units = append(units, chunkAtomicUnit{
					lines:       block,
					isCodeBlock: true,
				})
			}
			i = j
			continue
		}
		units = append(units, chunkAtomicUnit{
			lines:       lines[i : i+1],
			isCodeBlock: false,
		})
		i++
	}
	return units
}

func splitSectionIntoChunks(lines []indexedLine, maxChars, overlapLimit int) [][]indexedLine {
	trimmed := trimBlankIndexedLines(lines)
	if len(trimmed) == 0 {
		return nil
	}
	if linesRuneCount(trimmed) <= maxChars {
		return [][]indexedLine{trimmed}
	}

	units := groupLinesIntoUnits(trimmed, maxChars)
	var out [][]indexedLine
	var cur []indexedLine
	curRunes := 0

	flushCur := func() *indexedLine {
		seg := trimBlankIndexedLines(cur)
		cur = nil
		curRunes = 0
		if len(seg) == 0 {
			return nil
		}
		out = append(out, seg)
		last := seg[len(seg)-1]
		if !last.inCodeBlock && len([]rune(last.text)) < overlapLimit {
			return &last
		}
		return nil
	}

	for _, unit := range units {
		unitRunes := linesRuneCount(unit.lines)

		if len(cur) > 0 && curRunes+1+unitRunes <= maxChars {
			cur = append(cur, unit.lines...)
			curRunes += 1 + unitRunes
			continue
		}

		var overlap *indexedLine
		if len(cur) > 0 {
			overlap = flushCur()
		}

		if unitRunes <= maxChars {
			if overlap != nil {
				overlapRunes := len([]rune(overlap.text))
				if overlapRunes+1+unitRunes <= maxChars && overlap.num != unit.lines[0].num {
					cur = append(cur, *overlap)
					curRunes = overlapRunes + 1 + unitRunes
					cur = append(cur, unit.lines...)
					continue
				}
			}
			cur = append(cur, unit.lines...)
			curRunes = unitRunes
			continue
		}

		// Oversized single unit (e.g. code block > maxChars): split by line.
		for _, ln := range unit.lines {
			lnRunes := len([]rune(ln.text))
			if len(cur) == 0 {
				cur = append(cur, ln)
				curRunes = lnRunes
				continue
			}
			if curRunes+1+lnRunes <= maxChars {
				cur = append(cur, ln)
				curRunes += 1 + lnRunes
				continue
			}
			prevOverlap := flushCur()
			if prevOverlap != nil {
				ovRunes := len([]rune(prevOverlap.text))
				if ovRunes+1+lnRunes <= maxChars && prevOverlap.num != ln.num {
					cur = append(cur, *prevOverlap, ln)
					curRunes = ovRunes + 1 + lnRunes
					continue
				}
			}
			cur = append(cur, ln)
			curRunes = lnRunes
		}
	}

	if len(cur) > 0 {
		flushCur()
	}
	return out
}
