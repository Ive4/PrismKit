// SPDX-License-Identifier: MIT
package main

import (
	"container/list"
	"fmt"
	"image"
	"image/color"
	"regexp"
	"strings"
	"unicode"

	"gioui.org/font"
	"gioui.org/layout"
	"gioui.org/op/clip"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"
)

type mdBlockKind int

const (
	mdParagraph mdBlockKind = iota
	mdHeading
	mdCodeBlock
	mdBlockquote
	mdListItem
	mdDivider
	mdTable
)

const mdCodeChunkLines = 40

type mdBlock struct {
	kind      mdBlockKind
	level     int
	lang      string
	marker    string
	text      string
	cleanText string
	isBold    bool
	headers   []string
	rows      [][]string
	chunks    []string // non-empty for mdCodeBlock when split (> mdCodeChunkLines lines) or populated
}

func (b mdBlock) codeChunks() []string {
	if len(b.chunks) > 0 {
		return b.chunks
	}
	return []string{b.text}
}

func chunkCodeLines(lines []string, maxLines int) []string {
	if len(lines) == 0 {
		return []string{""}
	}
	if maxLines <= 0 || len(lines) <= maxLines {
		return []string{strings.Join(lines, "\n")}
	}
	chunks := make([]string, 0, (len(lines)+maxLines-1)/maxLines)
	for start := 0; start < len(lines); start += maxLines {
		end := start + maxLines
		if end > len(lines) {
			end = len(lines)
		}
		chunks = append(chunks, strings.Join(lines[start:end], "\n"))
	}
	return chunks
}

type mdCacheKey struct {
	sessionID string
	turnIndex int
	role      string
}

type mdCacheEntry struct {
	key        mdCacheKey
	contentFP  uint64
	contentLen int
	blocks     []mdBlock
	elem       *list.Element
}

type markdownCache struct {
	maxEntries int
	entries    map[mdCacheKey]*mdCacheEntry
	lru        *list.List // front = most recently used, back = least recently used
	hits       int
	misses     int
}

func newMarkdownCache() *markdownCache {
	return &markdownCache{
		maxEntries: 512,
		entries:    make(map[mdCacheKey]*mdCacheEntry),
		lru:        list.New(),
	}
}

// fastContentFingerprint computes an O(1), zero-allocation FNV-1a fingerprint
// over string length plus head, quarter, mid, and tail byte windows.
func fastContentFingerprint(raw string) uint64 {
	const (
		offset64 uint64 = 14695981039346656037
		prime64  uint64 = 1099511628211
	)
	n := len(raw)
	h := offset64
	mixByte := func(b byte) {
		h ^= uint64(b)
		h *= prime64
	}
	// Mix length first so different lengths always diverge.
	for i := 0; i < 8; i++ {
		mixByte(byte(uint64(n) >> (8 * i)))
	}
	if n <= 128 {
		for i := 0; i < n; i++ {
			mixByte(raw[i])
		}
		return h
	}
	mixSlice := func(start, count int) {
		end := start + count
		if start < 0 {
			start = 0
		}
		if end > n {
			end = n
		}
		for i := start; i < end; i++ {
			mixByte(raw[i])
		}
	}
	mixSlice(0, 32)
	mixSlice(n/4, 16)
	mixSlice(n/2-16, 32)
	mixSlice(3*n/4, 16)
	mixSlice(n-32, 32)
	return h
}

func (c *markdownCache) getOrParse(sessionID string, turnIndex int, role, raw string) []mdBlock {
	if c == nil {
		return parseMarkdownBlocks(raw)
	}
	if c.entries == nil {
		c.entries = make(map[mdCacheKey]*mdCacheEntry)
	}
	if c.lru == nil {
		c.lru = list.New()
	}
	if c.maxEntries <= 0 {
		c.maxEntries = 512
	}
	key := mdCacheKey{sessionID: sessionID, turnIndex: turnIndex, role: role}
	fp := fastContentFingerprint(raw)
	if ent, ok := c.entries[key]; ok && ent.contentLen == len(raw) && ent.contentFP == fp {
		c.lru.MoveToFront(ent.elem)
		c.hits++
		return ent.blocks
	}
	c.misses++
	blocks := parseMarkdownBlocks(raw)
	if ent, ok := c.entries[key]; ok {
		ent.contentLen = len(raw)
		ent.contentFP = fp
		ent.blocks = blocks
		c.lru.MoveToFront(ent.elem)
		return blocks
	}
	ent := &mdCacheEntry{
		key:        key,
		contentFP:  fp,
		contentLen: len(raw),
		blocks:     blocks,
	}
	ent.elem = c.lru.PushFront(ent)
	c.entries[key] = ent
	for c.lru.Len() > c.maxEntries {
		back := c.lru.Back()
		if back == nil {
			break
		}
		c.lru.Remove(back)
		if old, ok := back.Value.(*mdCacheEntry); ok {
			delete(c.entries, old.key)
		}
	}
	return blocks
}

var (
	reMDLink     = regexp.MustCompile(`\[([^\]]+)\]\(([^)]+)\)`)
	reMDBold     = regexp.MustCompile(`\*\*([^*]+)\*\*|__([^_]+)__`)
	reMDItalic   = regexp.MustCompile(`\*([^*\n]+)\*`)
	reMDInlineCd = regexp.MustCompile("`([^`\n]+)`")
	reMDOrdered  = regexp.MustCompile(`^(\d+[.)])\s+(.*)$`)
)

func cleanInlineMarkdown(s string) string {
	s = reMDLink.ReplaceAllString(s, "$1 ($2)")
	s = reMDBold.ReplaceAllStringFunc(s, func(m string) string {
		if strings.HasPrefix(m, "**") && strings.HasSuffix(m, "**") {
			return m[2 : len(m)-2]
		}
		if strings.HasPrefix(m, "__") && strings.HasSuffix(m, "__") {
			return m[2 : len(m)-2]
		}
		return m
	})
	s = reMDInlineCd.ReplaceAllString(s, "$1")
	s = reMDItalic.ReplaceAllString(s, "$1")
	return s
}

// cleanProseMarkdown preserves inline code backticks so technical identifiers
// stay legible inside Chinese prose while cleaning bold/italic/link markers.
func cleanProseMarkdown(s string) string {
	s = reMDLink.ReplaceAllString(s, "$1 ($2)")
	s = reMDBold.ReplaceAllStringFunc(s, func(m string) string {
		if strings.HasPrefix(m, "**") && strings.HasSuffix(m, "**") {
			return m[2 : len(m)-2]
		}
		if strings.HasPrefix(m, "__") && strings.HasSuffix(m, "__") {
			return m[2 : len(m)-2]
		}
		return m
	})
	s = reMDItalic.ReplaceAllString(s, "$1")
	return s
}

func isPureBoldLine(s string) bool {
	t := strings.TrimSpace(s)
	if len(t) < 5 {
		return false
	}
	if strings.HasPrefix(t, "**") && strings.HasSuffix(t, "**") && strings.Count(t, "**") == 2 {
		return true
	}
	if strings.HasPrefix(t, "__") && strings.HasSuffix(t, "__") && strings.Count(t, "__") == 2 {
		return true
	}
	return false
}

func isDividerLine(line string) bool {
	if len(line) < 3 {
		return false
	}
	var ch rune
	count := 0
	for _, r := range line {
		if unicode.IsSpace(r) {
			continue
		}
		if r != '-' && r != '*' && r != '_' {
			return false
		}
		if ch == 0 {
			ch = r
		} else if ch != r {
			return false
		}
		count++
	}
	return count >= 3
}

func splitTableRow(line string) []string {
	t := strings.TrimSpace(line)
	if !strings.Contains(t, "|") {
		return nil
	}
	t = strings.TrimPrefix(t, "|")
	t = strings.TrimSuffix(t, "|")
	parts := strings.Split(t, "|")
	cells := make([]string, len(parts))
	for i, part := range parts {
		cells[i] = strings.TrimSpace(part)
	}
	return cells
}

func isTableSeparatorRow(line string) bool {
	cells := splitTableRow(line)
	if len(cells) == 0 {
		return false
	}
	for _, c := range cells {
		c = strings.TrimSpace(c)
		if len(c) < 3 {
			return false
		}
		dashes := 0
		for _, r := range c {
			switch r {
			case '-':
				dashes++
			case ':', ' ':
			default:
				return false
			}
		}
		if dashes < 2 {
			return false
		}
	}
	return true
}

func parseMarkdownBlocks(raw string) []mdBlock {
	raw = strings.ReplaceAll(raw, "\r\n", "\n")
	raw = strings.ReplaceAll(raw, "\r", "\n")
	lines := strings.Split(raw, "\n")

	var blocks []mdBlock
	var para []string
	flushPara := func() {
		if len(para) == 0 {
			return
		}
		joined := strings.TrimSpace(strings.Join(para, "\n"))
		para = para[:0]
		if joined != "" {
			blocks = append(blocks, mdBlock{kind: mdParagraph, text: joined})
		}
	}

	i := 0
	for i < len(lines) {
		line := lines[i]
		trimmed := strings.TrimSpace(line)

		// Fenced code blocks (``` or ~~~)
		if strings.HasPrefix(trimmed, "```") || strings.HasPrefix(trimmed, "~~~") {
			flushPara()
			fence := trimmed[:3]
			lang := strings.TrimSpace(trimmed[3:])
			if sp := strings.IndexAny(lang, " \t"); sp > 0 {
				lang = lang[:sp]
			}
			i++
			var codeLines []string
			for i < len(lines) {
				if strings.HasPrefix(strings.TrimSpace(lines[i]), fence) {
					i++
					break
				}
				codeLines = append(codeLines, lines[i])
				i++
			}
			blocks = append(blocks, mdBlock{
				kind:   mdCodeBlock,
				lang:   lang,
				text:   strings.Join(codeLines, "\n"),
				chunks: chunkCodeLines(codeLines, mdCodeChunkLines),
			})
			continue
		}

		if trimmed == "" {
			flushPara()
			i++
			continue
		}

		// GFM Table
		if strings.Contains(trimmed, "|") && i+1 < len(lines) && isTableSeparatorRow(lines[i+1]) {
			flushPara()
			headers := splitTableRow(trimmed)
			for j := range headers {
				headers[j] = cleanProseMarkdown(headers[j])
			}
			i += 2
			var rows [][]string
			for i < len(lines) {
				rt := strings.TrimSpace(lines[i])
				if rt == "" || !strings.Contains(rt, "|") {
					break
				}
				cells := splitTableRow(rt)
				for len(cells) < len(headers) {
					cells = append(cells, "")
				}
				if len(cells) > len(headers) {
					cells = cells[:len(headers)]
				}
				for j := range cells {
					cells[j] = cleanProseMarkdown(cells[j])
				}
				rows = append(rows, cells)
				i++
			}
			blocks = append(blocks, mdBlock{
				kind:    mdTable,
				headers: headers,
				rows:    rows,
			})
			continue
		}

		if isDividerLine(trimmed) {
			flushPara()
			blocks = append(blocks, mdBlock{kind: mdDivider})
			i++
			continue
		}

		// Headings (# .. ######)
		if strings.HasPrefix(trimmed, "#") {
			level := 0
			for level < len(trimmed) && level < 6 && trimmed[level] == '#' {
				level++
			}
			if level > 0 && level < len(trimmed) && trimmed[level] == ' ' {
				flushPara()
				blocks = append(blocks, mdBlock{
					kind:  mdHeading,
					level: level,
					text:  strings.TrimSpace(trimmed[level+1:]),
				})
				i++
				continue
			}
		}

		// Blockquote
		if strings.HasPrefix(trimmed, ">") {
			flushPara()
			var qLines []string
			for i < len(lines) {
				t := strings.TrimSpace(lines[i])
				if !strings.HasPrefix(t, ">") {
					break
				}
				qLines = append(qLines, strings.TrimSpace(strings.TrimPrefix(t, ">")))
				i++
			}
			blocks = append(blocks, mdBlock{kind: mdBlockquote, text: strings.Join(qLines, "\n")})
			continue
		}

		// Bullet list
		if strings.HasPrefix(trimmed, "- ") || strings.HasPrefix(trimmed, "* ") || strings.HasPrefix(trimmed, "+ ") {
			flushPara()
			blocks = append(blocks, mdBlock{
				kind:   mdListItem,
				marker: "•",
				text:   strings.TrimSpace(trimmed[2:]),
			})
			i++
			continue
		}

		// Numbered list
		if m := reMDOrdered.FindStringSubmatch(trimmed); m != nil {
			flushPara()
			blocks = append(blocks, mdBlock{
				kind:   mdListItem,
				marker: m[1],
				text:   strings.TrimSpace(m[2]),
			})
			i++
			continue
		}

		para = append(para, line)
		i++
	}
	flushPara()
	for idx := range blocks {
		switch blocks[idx].kind {
		case mdCodeBlock, mdDivider, mdTable:
			blocks[idx].cleanText = blocks[idx].text
		case mdHeading:
			blocks[idx].cleanText = cleanProseMarkdown(blocks[idx].text)
			blocks[idx].isBold = true
		default:
			blocks[idx].isBold = isPureBoldLine(blocks[idx].text)
			blocks[idx].cleanText = cleanProseMarkdown(blocks[idx].text)
		}
	}
	return blocks
}

func computeMarkdownTableColumnWeights(headers []string, rows [][]string) []float32 {
	if len(headers) == 0 {
		return nil
	}
	cellWidth := func(s string) int {
		w := 0
		for _, r := range s {
			if r > 0x7f {
				w += 2
			} else {
				w++
			}
		}
		return w
	}
	weights := make([]float32, len(headers))
	for ci, h := range headers {
		maxW := cellWidth(h)
		for _, row := range rows {
			if ci < len(row) {
				if cw := cellWidth(row[ci]); cw > maxW {
					maxW = cw
				}
			}
		}
		if maxW < 6 {
			maxW = 6
		}
		if maxW > 36 {
			maxW = 36
		}
		weights[ci] = float32(maxW)
	}
	return weights
}

func drawMarkdownSimpleBlock(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	b mdBlock,
	textColor color.NRGBA,
) layout.Dimensions {
	switch b.kind {
	case mdHeading:
		size := unit.Sp(13.5)
		wt := font.SemiBold
		if b.level == 1 {
			size = unit.Sp(15.5)
			wt = font.Bold
		} else if b.level == 2 {
			size = unit.Sp(14.5)
		}
		return layout.Inset{Top: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return drawBodyLabel(gtx, th, b.cleanText, size, wt, p.TextPrimary, 1.36, 0)
		})

	case mdDivider:
		return layout.Inset{Top: unit.Dp(4), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return drawDivider(gtx, p)
		})

	case mdBlockquote:
		return layout.Background{}.Layout(gtx,
			func(gtx layout.Context) layout.Dimensions {
				barW := gtx.Dp(3)
				h := gtx.Constraints.Min.Y
				fillRoundedRect(gtx, image.Pt(barW, h), 1.5, p.BorderStrong)
				return layout.Dimensions{Size: image.Pt(gtx.Constraints.Min.X, h)}
			},
			func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(12), Top: unit.Dp(1), Bottom: unit.Dp(1)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawBodyLabel(gtx, th, b.cleanText, 12.5, font.Normal, p.TextSecondary, 1.46, 0)
				})
			},
		)

	case mdListItem:
		isBullet := b.marker == "•"
		return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Start}.Layout(gtx,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				mw := gtx.Dp(16)
				if !isBullet {
					mw = gtx.Dp(22)
				}
				gtx.Constraints.Min.X = mw
				gtx.Constraints.Max.X = mw
				if isBullet {
					return layout.Inset{Right: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawBodyLabel(gtx, th, "•", 13, font.SemiBold, p.TextTertiary, 1.46, 0)
					})
				}
				return layout.E.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Right: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawBodyLabel(gtx, th, b.marker, 13, font.SemiBold, p.TextTertiary, 1.46, 0)
					})
				})
			}),
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				wt := font.Normal
				if b.isBold {
					wt = font.SemiBold
				}
				return drawBodyLabel(gtx, th, b.cleanText, 13, wt, textColor, 1.46, 0)
			}),
		)

	case mdTable:
		if len(b.headers) == 0 {
			return layout.Dimensions{}
		}
		colWeights := computeMarkdownTableColumnWeights(b.headers, b.rows)
		return layout.Stack{}.Layout(gtx,
			layout.Stacked(func(gtx layout.Context) layout.Dimensions {
				var tableRows []layout.FlexChild
				// Header row with clipped top corners
				tableRows = append(tableRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Background{}.Layout(gtx,
						func(gtx layout.Context) layout.Dimensions {
							rect := image.Rectangle{Max: gtx.Constraints.Min}
							r := gtx.Dp(8)
							defer clip.RRect{Rect: rect, NW: r, NE: r}.Push(gtx.Ops).Pop()
							fillRoundedRect(gtx, rect.Max, 0, p.FillSecondary)
							return layout.Dimensions{Size: rect.Max}
						},
						func(gtx layout.Context) layout.Dimensions {
							cols := make([]layout.FlexChild, len(b.headers))
							for ci, h := range b.headers {
								h := h
								wt := colWeights[ci]
								cols[ci] = layout.Flexed(wt, func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: 10, Right: 10, Top: 6, Bottom: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawBodyLabel(gtx, th, h, 11.5, font.SemiBold, p.TextPrimary, 1.36, 0)
									})
								})
							}
							return layout.Flex{Axis: layout.Horizontal}.Layout(gtx, cols...)
						},
					)
				}))
				// Body rows
				for ri, row := range b.rows {
					ri, row := ri, row
					isLast := ri == len(b.rows)-1
					tableRows = append(tableRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawDivider(gtx, p)
					}))
					rowBg := p.SurfaceCard
					if ri%2 == 0 {
						rowBg = p.SurfaceBase
					}
					tableRows = append(tableRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Background{}.Layout(gtx,
							func(gtx layout.Context) layout.Dimensions {
								rect := image.Rectangle{Max: gtx.Constraints.Min}
								if isLast {
									r := gtx.Dp(8)
									defer clip.RRect{Rect: rect, SW: r, SE: r}.Push(gtx.Ops).Pop()
								}
								fillRoundedRect(gtx, rect.Max, 0, rowBg)
								return layout.Dimensions{Size: rect.Max}
							},
							func(gtx layout.Context) layout.Dimensions {
								cols := make([]layout.FlexChild, len(b.headers))
								for ci := range b.headers {
									cell := ""
									if ci < len(row) {
										cell = row[ci]
									}
									wt := colWeights[ci]
									cols[ci] = layout.Flexed(wt, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: 10, Right: 10, Top: 6, Bottom: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawBodyLabel(gtx, th, cell, 12, font.Normal, p.TextSecondary, 1.42, 0)
										})
									})
								}
								return layout.Flex{Axis: layout.Horizontal}.Layout(gtx, cols...)
							},
						)
					}))
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, tableRows...)
			}),
			layout.Expanded(func(gtx layout.Context) layout.Dimensions {
				sz := gtx.Constraints.Min
				strokeRoundedRect(gtx, sz, 8, p.BorderSubtle, 0.5)
				return layout.Dimensions{Size: sz}
			}),
		)

	default:
		wt := font.Normal
		if b.isBold {
			wt = font.SemiBold
		}
		return drawBodyLabel(gtx, th, b.cleanText, 13, wt, textColor, 1.48, 0)
	}
}

func drawMarkdownCodeText(gtx layout.Context, th *material.Theme, p Palette, chunk string) layout.Dimensions {
	gtx.Constraints.Min.Y = 0
	lbl := material.Label(th, 11.5, chunk)
	lbl.Color = p.TextPrimary
	lbl.Font.Typeface = monoTypeface
	lbl.LineHeightScale = 1.44
	return lbl.Layout(gtx)
}

func drawMarkdown(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	cache *markdownCache,
	codeScrollLists map[string]*widget.List,
	sessionID string,
	turnIndex int,
	role string,
	raw string,
	textColor color.NRGBA,
	copyBtns map[string]*widget.Clickable,
	onCopyCode func(code string),
) layout.Dimensions {
	blocks := cache.getOrParse(sessionID, turnIndex, role, raw)
	if len(blocks) == 0 {
		return layout.Dimensions{}
	}
	keyPrefix := fmt.Sprintf("%s:%d:%s", sessionID, turnIndex, role)

	children := make([]layout.FlexChild, 0, len(blocks))
	for idx, b := range blocks {
		idx, b := idx, b
		bottomGap := unit.Dp(8)
		if idx == len(blocks)-1 {
			bottomGap = 0
		} else if b.kind == mdListItem && blocks[idx+1].kind == mdListItem {
			bottomGap = unit.Dp(4)
		}
		children = append(children, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: bottomGap}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				if b.kind != mdCodeBlock {
					return drawMarkdownSimpleBlock(gtx, th, p, b, textColor)
				}
				btnKey := fmt.Sprintf("%s:code:%d", keyPrefix, idx)
				cb, ok := copyBtns[btnKey]
				if !ok && copyBtns != nil {
					cb = &widget.Clickable{}
					copyBtns[btnKey] = cb
				}
				if cb != nil && cb.Clicked(gtx) && onCopyCode != nil {
					onCopyCode(b.text)
				}
				var hList *widget.List
				if codeScrollLists != nil {
					hList = codeScrollLists[btnKey]
					if hList == nil {
						hList = &widget.List{}
						hList.Axis = layout.Horizontal
						codeScrollLists[btnKey] = hList
					}
				}
				langLabel := b.lang
				if langLabel == "" {
					langLabel = "code"
				}
				chunks := b.codeChunks()
				return layout.Stack{}.Layout(gtx,
					layout.Stacked(func(gtx layout.Context) layout.Dimensions {
						return layout.Background{}.Layout(gtx,
							func(gtx layout.Context) layout.Dimensions {
								sz := gtx.Constraints.Min
								fillRoundedRect(gtx, sz, 8, p.SurfaceBase)
								return layout.Dimensions{Size: sz}
							},
							func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Background{}.Layout(gtx,
											func(gtx layout.Context) layout.Dimensions {
												rect := image.Rectangle{Max: gtx.Constraints.Min}
												r := gtx.Dp(8)
												defer clip.RRect{Rect: rect, NW: r, NE: r}.Push(gtx.Ops).Pop()
												fillRoundedRect(gtx, rect.Max, 0, p.FillSecondary)
												return layout.Dimensions{Size: rect.Max}
											},
											func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(6), Top: unit.Dp(4), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
														layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
															return drawSingleLineMono(gtx, th, langLabel, 10.5, font.SemiBold, p.TextTertiary)
														}),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															if cb == nil {
																return layout.Dimensions{}
															}
															return drawIconPillButtonH(gtx, th, p, cb, iconCopy, "复制", roleQuiet, true, 22)
														}),
													)
												})
											},
										)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawDivider(gtx, p)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.UniformInset(unit.Dp(10)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											renderChunks := func(gtx layout.Context) layout.Dimensions {
												if len(chunks) == 1 {
													return drawMarkdownCodeText(gtx, th, p, chunks[0])
												}
												cRows := make([]layout.FlexChild, len(chunks))
												for ci, ch := range chunks {
													ch := ch
													cRows[ci] = layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawMarkdownCodeText(gtx, th, p, ch)
													})
												}
												return layout.Flex{Axis: layout.Vertical}.Layout(gtx, cRows...)
											}
											if hList == nil {
												return renderChunks(gtx)
											}
											return hList.Layout(gtx, 1, func(gtx layout.Context, _ int) layout.Dimensions {
												return renderChunks(gtx)
											})
										})
									}),
								)
							},
						)
					}),
					layout.Expanded(func(gtx layout.Context) layout.Dimensions {
						sz := gtx.Constraints.Min
						strokeRoundedRect(gtx, sz, 8, p.BorderSubtle, 0.5)
						return layout.Dimensions{Size: sz}
					}),
				)
			})
		}))
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx, children...)
}
