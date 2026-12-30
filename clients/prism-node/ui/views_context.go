// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"strings"

	"gioui.org/font"
	"gioui.org/layout"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
)

type contextViewState struct {
	leftList     widget.List
	previewList  widget.List
	stackedList  widget.List
	project      string
	autoSelected bool
	projBtn      widget.Clickable
	copyMdBtn    widget.Clickable
	openHotBtn   widget.Clickable
	hotFixBtn    widget.Clickable
	mdCache      *markdownCache
	copyBtns     map[string]*widget.Clickable
	codeLists    map[string]*widget.List
}

func (c *contextViewState) init() {
	c.leftList.Axis = layout.Vertical
	c.previewList.Axis = layout.Vertical
	c.stackedList.Axis = layout.Vertical
	c.mdCache = newMarkdownCache()
	c.copyBtns = make(map[string]*widget.Clickable)
	c.codeLists = make(map[string]*widget.List)
}

func chartPaletteOrder(p Palette) []color.NRGBA {
	return []color.NRGBA{p.ChartBlue, p.ChartSky, p.ChartAmber, p.ChartGreen, p.ChartPurple, p.ChartNeutral}
}

func (u *uiWidgets) layoutContext(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot) layout.Dimensions {
	if !snap.Status.VaultExists {
		return u.layoutVaultOnboardingPage(gtx, th, p, app, cfg, snap, "上下文")
	}
	c := &u.context
	// Auto-select first available project once on initial load when unset.
	if !c.autoSelected {
		c.autoSelected = true
		if strings.TrimSpace(c.project) == "" {
			if projs := app.DistinctProjects(""); len(projs) > 0 {
				first := strings.TrimSpace(projs[0])
				if first != "" {
					c.project = first
					u.mem.triggerRefresh(app, u.requestInvalidate, c.project, true)
				}
			}
		}
	}

	if c.projBtn.Clicked(gtx) {
		u.openDropdown(dropdownCtxProject)
	}
	if c.openHotBtn.Clicked(gtx) {
		u.openNoteByPath("20-Memory/hot.md")
	}
	if c.hotFixBtn.Clicked(gtx) && !snap.Distill.Running {
		u.mem.startFixLintIssues(app, u.requestInvalidate, memory.LintFixHotOverLimit, nil)
	}
	ctxResp := snap.Context
	if c.copyMdBtn.Clicked(gtx) {
		if ctxResp != nil && ctxResp.Markdown != "" {
			u.copyText(gtx, app, ctxResp.Markdown, fmt.Sprintf("已复制上下文 Markdown · %s 字符", formatCommaInt(ctxResp.TotalChars)))
		} else {
			app.ShowErrorToast("当前无可用上下文")
		}
	}

	projLabel := strings.TrimSpace(c.project)
	if projLabel == "" {
		projLabel = "不指定项目"
	}

	budget := 6000
	totalChars := 0
	hotLines := snap.Status.HotLineCount
	hotMax := maxInt(snap.Status.HotMaxLines, 50)
	if ctxResp != nil {
		if ctxResp.MaxChars > 0 {
			budget = ctxResp.MaxChars
		}
		totalChars = ctxResp.TotalChars
		if ctxResp.HotLineCount > 0 {
			hotLines = ctxResp.HotLineCount
		}
		if ctxResp.HotMaxLines > 0 {
			hotMax = ctxResp.HotMaxLines
		}
	}
	chartColors := chartPaletteOrder(p)

	budgetCard := func(gtx layout.Context) layout.Dimensions {
		var segs []stackedBarSegment
		var breakdown []layout.FlexChild
		if ctxResp != nil {
			for i, sec := range ctxResp.Sections {
				col := chartColors[i%len(chartColors)]
				segs = append(segs, stackedBarSegment{Value: float32(sec.CharCount), Color: col})
				sec := sec
				breakdown = append(breakdown,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									sz := image.Pt(gtx.Dp(9), gtx.Dp(9))
									fillRoundedRect(gtx, sz, 3, col)
									return layout.Dimensions{Size: sz}
								}),
								layout.Rigid(layout.Spacer{Width: 10}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											kids := []layout.FlexChild{
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineLabel(gtx, th, sec.Title, 12.2, font.Medium, p.TextPrimary)
												}),
											}
											if sec.Truncated {
												kids = append(kids,
													layout.Rigid(layout.Spacer{Width: 6}.Layout),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawBadgePill(gtx, th, p, "已截断", p.StatusCheckFill, p.StatusCheckText)
													}),
												)
											}
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx, kids...)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineMono(gtx, th, sec.Path, 10.2, font.Normal, p.TextTertiary)
										}),
									)
								}),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, formatCommaInt(sec.CharCount), 11, font.Normal, p.TextTertiary)
								}),
							)
						})
					}),
				)
			}
		}
		kids := []layout.FlexChild{
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawCardHead(gtx, th, p, "字符预算", fmt.Sprintf("--max-chars %d", budget), nil)
			}),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(14), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Baseline}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, formatCommaInt(totalChars), 26, font.SemiBold, p.TextPrimary)
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, fmt.Sprintf("/ %s 字符", formatCommaInt(budget)), 12, font.Normal, p.TextTertiary)
								}),
							)
						}),
						layout.Rigid(layout.Spacer{Height: 10}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawStackedBar(gtx, p, float32(budget), segs, 10)
						}),
					)
				})
			}),
		}
		kids = append(kids, breakdown...)
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
		})
	}

	hotMeterCard := func(gtx layout.Context) layout.Dimensions {
		frac := float32(hotLines) / float32(maxInt(hotMax, 1))
		over := hotLines > hotMax
		fillC := p.TextPrimary
		textC := p.TextPrimary
		if over {
			fillC = p.StatusDangerText
			textC = p.StatusDangerText
		}
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawCardHead(gtx, th, p, "hot.md", "", func(gtx layout.Context) layout.Dimensions {
						var tk []layout.FlexChild
						if over {
							tk = append(tk,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawIconPillButton(gtx, th, p, &c.hotFixBtn, iconSparkles, condStr(snap.Distill.Running, "精简中…", "AI 一键精简"), rolePrimary, true)
								}),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
							)
						}
						tk = append(tk, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawLinkButton(gtx, th, p, &c.openHotBtn, "打开 ›")
						}))
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx, tk...)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, fmt.Sprintf("%d / %d 行", hotLines, hotMax), 12, font.Medium, textC)
									}),
									layout.Flexed(1, drawFlexSpacer),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, "上限可在设置中调整", 11, font.Normal, p.TextTertiary)
									}),
								)
							}),
							layout.Rigid(layout.Spacer{Height: 7}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawMeterTrack(gtx, p, frac, 6, fillC)
							}),
							layout.Rigid(layout.Spacer{Height: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, "已完成的事项应移出到 Wiki 或 decisions.md；整理时 Agent 会自动精简，超出上限则红线校验失败。", 11.2, font.Normal, p.TextTertiary, 1.4, 0)
							}),
						)
					})
				}),
			)
		})
	}

	consumersCard := func(gtx layout.Context) layout.Dimensions {
		ts := snap.ToolStatus
		wikiTitle := "Wiki 整理 Skill（项目级）"
		wikiSub := "未同步 · 整理时回退至 Vault AGENTS.md"
		wikiBadge := "未同步"
		wikiBg, wikiFg := p.StatusCheckFill, p.StatusCheckText
		if snap.WikiSkill.ActiveSkill != nil {
			wikiTitle = snap.WikiSkill.ActiveSkill.Name
			wikiSub = snap.WikiSkill.ActiveSkill.RelativePath
			wikiBg, wikiFg = p.StatusSafeFill, p.StatusSafeText
			if snap.WikiSkill.ActiveSkill.IsCustom {
				wikiBadge = "自定义"
			} else {
				wikiBadge = "已同步"
			}
		}
		cliBadge := "未安装"
		cliBg, cliFg := p.StatusCheckFill, p.StatusCheckText
		if ts.MemoryCLIInstalled {
			cliBadge = "已安装"
			cliBg, cliFg = p.StatusSafeFill, p.StatusSafeText
		}
		consumerRow := func(ic vecIcon, title, sub, badge string, bg, fg color.NRGBA) layout.FlexChild {
			return layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							sz := image.Pt(gtx.Dp(26), gtx.Dp(26))
							fillRoundedRect(gtx, sz, 6, p.FillSecondary)
							gtx.Constraints.Min = sz
							gtx.Constraints.Max = sz
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawVecIcon(gtx, ic, 13, p.TextSecondary)
							})
						}),
						layout.Rigid(layout.Spacer{Width: 10}.Layout),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, title, 12.2, font.Medium, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, sub, 10.8, font.Normal, p.TextTertiary)
								}),
							)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawBadgePill(gtx, th, p, badge, bg, fg)
						}),
					)
				})
			})
		}
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawCardHead(gtx, th, p, "读取方", "", nil)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				consumerRow(iconSparkles, wikiTitle, wikiSub, wikiBadge, wikiBg, wikiFg),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				consumerRow(iconTerminal, "prism-memory context", condStr(ts.MemoryCLIPath != "", abbreviateHomePath(ts.MemoryCLIPath), "前往「接入」页安装"), cliBadge, cliBg, cliFg),
			)
		})
	}

	previewSection := func(gtx layout.Context, i int) layout.Dimensions {
		sec := ctxResp.Sections[i]
		col := chartColors[i%len(chartColors)]
		var items []layout.FlexChild
		if i > 0 {
			items = append(items, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawDashedHorizDivider(gtx, p)
			}))
		}
		items = append(items, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								sz := image.Pt(gtx.Dp(9), gtx.Dp(9))
								fillRoundedRect(gtx, sz, 3, col)
								return layout.Dimensions{Size: sz}
							}),
							layout.Rigid(layout.Spacer{Width: 7}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, sec.Title, 11.2, font.SemiBold, p.TextTertiary)
							}),
							layout.Flexed(1, drawFlexSpacer),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineMono(gtx, th, sec.Path, 10, font.Normal, p.TextTertiary)
							}),
						)
					}),
					layout.Rigid(layout.Spacer{Height: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawMarkdown(gtx, th, p, c.mdCache, c.codeLists, "ctx:"+sec.Path, i, "ctx", sec.Content, p.TextPrimary, c.copyBtns, func(code string) {
							u.copyText(gtx, app, code, "已复制代码块")
						})
					}),
				)
			})
		}))
		return layout.Inset{Left: unit.Dp(20), Right: unit.Dp(20)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, items...)
		})
	}

	leftColumn := func(gtx layout.Context) layout.Dimensions {
		cards := []layout.Widget{budgetCard, hotMeterCard, consumersCard}
		return drawScrollList(gtx, th, p, &c.leftList, len(cards), func(gtx layout.Context, i int) layout.Dimensions {
			return layout.Inset{Bottom: unit.Dp(14)}.Layout(gtx, cards[i])
		})
	}

	rightPreview := func(gtx layout.Context) layout.Dimensions {
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawCardHead(gtx, th, p, "Agent 将读到", "按顺序拼接 · Markdown", nil)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					if ctxResp == nil || len(ctxResp.Sections) == 0 {
						return drawEmptyState(gtx, th, p, iconLayers, "暂无上下文切片", "确认 Vault 中存在 20-Memory/profile.md 或 hot.md", nil)
					}
					return drawScrollList(gtx, th, p, &c.previewList, len(ctxResp.Sections), previewSection)
				}),
			)
		})
	}

	stackedPreviewCard := func(gtx layout.Context) layout.Dimensions {
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			var kids []layout.FlexChild
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawCardHead(gtx, th, p, "Agent 将读到", "按顺序拼接 · Markdown", nil)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			)
			if ctxResp == nil || len(ctxResp.Sections) == 0 {
				kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawEmptyState(gtx, th, p, iconLayers, "暂无上下文切片", "确认 Vault 中存在 20-Memory/profile.md 或 hot.md", nil)
				}))
			} else {
				for i := range ctxResp.Sections {
					i := i
					kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return previewSection(gtx, i)
					}))
				}
			}
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
		})
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawPageHeader(gtx, th, p, "上下文", "Agent 调用 prism-memory context 时读到的 L0 记忆 · 也是 ai-memory-wiki Skill 的第一步", func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawDropdownTrigger(gtx, th, p, &c.projBtn, iconFolder, "项目："+projLabel)
					}),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconPillButton(gtx, th, p, &c.copyMdBtn, iconCopy, "复制 Markdown", roleSecondary, false)
					}),
				)
			})
		}),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			stacked := gtx.Constraints.Max.X < gtx.Dp(816)
			if stacked {
				blocks := []layout.Widget{budgetCard, hotMeterCard, consumersCard, stackedPreviewCard}
				return layout.Inset{Left: unit.Dp(28), Right: unit.Dp(28), Bottom: unit.Dp(18)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawScrollList(gtx, th, p, &c.stackedList, len(blocks), func(gtx layout.Context, i int) layout.Dimensions {
						return layout.Inset{Bottom: unit.Dp(14)}.Layout(gtx, blocks[i])
					})
				})
			}
			return layout.Inset{Left: unit.Dp(28), Right: unit.Dp(28), Bottom: unit.Dp(18)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				leftW := int(float32(gtx.Constraints.Max.X-gtx.Dp(14)) * 0.30)
				if leftW < gtx.Dp(320) {
					leftW = gtx.Dp(320)
				}
				if leftW > gtx.Dp(420) {
					leftW = gtx.Dp(420)
				}
				return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						gtx.Constraints.Min.X = leftW
						gtx.Constraints.Max.X = leftW
						return leftColumn(gtx)
					}),
					layout.Rigid(layout.Spacer{Width: 14}.Layout),
					layout.Flexed(1, rightPreview),
				)
			})
		}),
	)
}
