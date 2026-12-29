// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"hash/fnv"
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
}

type mdCacheKey struct {
	sessionID string
	turnIndex int
	role      string
}

type mdCacheEntry struct {
	contentHash uint64
	contentLen  int
	blocks      []mdBlock
}

type markdownCache struct {
	activeSession string
	maxEntries    int
	entries       map[mdCacheKey]mdCacheEntry
	hits          int
	misses        int
}

func newMarkdownCache() *markdownCache {
	return &markdownCache{
		maxEntries: 512,
		entries:    make(map[mdCacheKey]mdCacheEntry),
	}
}

func hashContentFNV64(raw string) uint64 {
	h := fnv.New64a()
	_, _ = h.Write([]byte(raw))
	return h.Sum64()
}

func (c *markdownCache) getOrParse(sessionID string, turnIndex int, role, raw string) []mdBlock {
	if c == nil {
		return parseMarkdownBlocks(raw)
	}
	if sessionID != c.activeSession {
		clear(c.entries)
		c.activeSession = sessionID
	} else if c.maxEntries > 0 && len(c.entries) >= c.maxEntries {
		clear(c.entries)
	}
	key := mdCacheKey{sessionID: sessionID, turnIndex: turnIndex, role: role}
	sum := hashContentFNV64(raw)
	if ent, ok := c.entries[key]; ok && ent.contentLen == len(raw) && ent.contentHash == sum {
		c.hits++
		return ent.blocks
	}
	c.misses++
	blocks := parseMarkdownBlocks(raw)
	c.entries[key] = mdCacheEntry{
		contentHash: sum,
		contentLen:  len(raw),
		blocks:      blocks,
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
				kind: mdCodeBlock,
				lang: lang,
				text: strings.Join(codeLines, "\n"),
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
						return drawBodyLabel(gtx, th, b.cleanText, size, wt, p.TextPrimary, 1.32, 0)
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
									return drawLabel(gtx, th, "•", 13, font.SemiBold, p.TextTertiary)
								})
							}
							return layout.E.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Right: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, b.marker, 12, font.SemiBold, p.TextTertiary)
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
											cols[ci] = layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Left: 10, Right: 10, Top: 6, Bottom: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawBodyLabel(gtx, th, h, 11.5, font.SemiBold, p.TextPrimary, 1.3, 0)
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
												cols[ci] = layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Left: 10, Right: 10, Top: 6, Bottom: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawBodyLabel(gtx, th, cell, 12, font.Normal, p.TextSecondary, 1.35, 0)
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

				case mdCodeBlock:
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
												renderCode := func(gtx layout.Context) layout.Dimensions {
													lbl := material.Label(th, 11.5, b.text)
													lbl.Color = p.TextPrimary
													lbl.Font.Typeface = monoTypeface
													lbl.LineHeightScale = 1.44
													return lbl.Layout(gtx)
												}
												if hList == nil {
													return renderCode(gtx)
												}
												return hList.Layout(gtx, 1, func(gtx layout.Context, _ int) layout.Dimensions {
													return renderCode(gtx)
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

				default:
					wt := font.Normal
					if b.isBold {
						wt = font.SemiBold
					}
					return drawBodyLabel(gtx, th, b.cleanText, 13, wt, textColor, 1.48, 0)
				}
			})
		}))
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx, children...)
}
