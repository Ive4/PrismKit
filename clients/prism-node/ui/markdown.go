// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"regexp"
	"strings"
	"unicode"

	"gioui.org/font"
	"gioui.org/layout"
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
)

type mdBlock struct {
	kind   mdBlockKind
	level  int
	lang   string
	marker string
	text   string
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
	return blocks
}

func drawMarkdown(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	keyPrefix string,
	raw string,
	textColor color.NRGBA,
	copyBtns map[string]*widget.Clickable,
	onCopyCode func(code string),
) layout.Dimensions {
	blocks := parseMarkdownBlocks(raw)
	if len(blocks) == 0 {
		return layout.Dimensions{}
	}

	children := make([]layout.FlexChild, 0, len(blocks))
	for idx, b := range blocks {
		idx, b := idx, b
		bottomGap := unit.Dp(6)
		if idx == len(blocks)-1 {
			bottomGap = 0
		}
		children = append(children, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: bottomGap}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				switch b.kind {
				case mdHeading:
					size := unit.Sp(13)
					if b.level <= 2 {
						size = unit.Sp(14.5)
					}
					return layout.Inset{Top: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawBodyLabel(gtx, th, cleanInlineMarkdown(b.text), size, font.SemiBold, p.TextPrimary, 1.35, 0)
					})

				case mdDivider:
					return layout.Inset{Top: unit.Dp(4), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawDivider(gtx, p)
					})

				case mdBlockquote:
					return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Start}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							bar := image.Pt(gtx.Dp(3), gtx.Dp(18))
							fillRoundedRect(gtx, bar, 1.5, p.BorderStrong)
							return layout.Inset{Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Dimensions{Size: bar}
							})
						}),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return drawBodyLabel(gtx, th, cleanInlineMarkdown(b.text), 12, font.Normal, p.TextSecondary, 1.45, 0)
						}),
					)

				case mdListItem:
					return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Start}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							mw := gtx.Dp(18)
							if len(b.marker) > 2 {
								mw = gtx.Dp(24)
							}
							gtx.Constraints.Min.X = mw
							return drawMonoLabel(gtx, th, b.marker, 11, font.SemiBold, p.TextTertiary)
						}),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return drawBodyLabel(gtx, th, cleanInlineMarkdown(b.text), 12.2, font.Normal, textColor, 1.45, 0)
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
					langLabel := b.lang
					if langLabel == "" {
						langLabel = "code"
					}
					return drawSurfaceBox(gtx, p.SurfaceCard, p.BorderSubtle, 8, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(6), Top: unit.Dp(4), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawMonoLabel(gtx, th, langLabel, 10, font.Bold, p.TextTertiary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											if cb == nil {
												return layout.Dimensions{}
											}
											return drawIconPillButton(gtx, th, p, cb, iconCopy, "复制", roleQuiet, true)
										}),
									)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawDivider(gtx, p)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.UniformInset(unit.Dp(10)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									lbl := material.Label(th, 11, b.text)
									lbl.Color = p.TextPrimary
									lbl.Font.Typeface = "Go Mono"
									lbl.LineHeightScale = 1.42
									return lbl.Layout(gtx)
								})
							}),
						)
					})

				default:
					return drawBodyLabel(gtx, th, cleanInlineMarkdown(b.text), 12.2, font.Normal, textColor, 1.48, 0)
				}
			})
		}))
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx, children...)
}
