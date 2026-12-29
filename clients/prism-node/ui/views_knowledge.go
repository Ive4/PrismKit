// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"gioui.org/font"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
)

type knowledgeViewState struct {
	mode      string // "browse" | "health"
	layer     string
	folder    string
	smart     string // "" | "unreviewed" | "low_confidence" | "from_session" | "updated_7d"
	selected  string // relPath
	openLint  map[string]bool

	modeBtns      [2]widget.Clickable
	reindexBtn    widget.Clickable
	relintBtn     widget.Clickable
	searchEd      widget.Editor
	searchClear   widget.Clickable
	layerBtns     [5]widget.Clickable
	folderBtns    map[string]*widget.Clickable
	smartDropBtn  widget.Clickable
	list          widget.List
	readerList    widget.List
	healthList    widget.List
	noteBtns      map[string]*widget.Clickable
	openAppBtn    widget.Clickable
	revealBtn     widget.Clickable
	linkBtns      map[string]*widget.Clickable
	srcBtns       map[string]*widget.Clickable
	lintGroupBtns map[string]*widget.Clickable
	lintJumpBtns  map[string]*widget.Clickable
	mdCache       *markdownCache
	codeCopyBtns  map[string]*widget.Clickable
	codeLists     map[string]*widget.List
	reindexing    bool
}

func (kb *knowledgeViewState) init() {
	kb.mode = "browse"
	kb.layer = memory.LayerWiki
	kb.openLint = map[string]bool{"broken": true}
	kb.folderBtns = make(map[string]*widget.Clickable)
	kb.noteBtns = make(map[string]*widget.Clickable)
	kb.linkBtns = make(map[string]*widget.Clickable)
	kb.srcBtns = make(map[string]*widget.Clickable)
	kb.lintGroupBtns = make(map[string]*widget.Clickable)
	kb.lintJumpBtns = make(map[string]*widget.Clickable)
	kb.codeCopyBtns = make(map[string]*widget.Clickable)
	kb.codeLists = make(map[string]*widget.List)
	kb.mdCache = newMarkdownCache()
	kb.list.Axis = layout.Vertical
	kb.readerList.Axis = layout.Vertical
	kb.healthList.Axis = layout.Vertical
	kb.searchEd.SingleLine = true
	kb.searchEd.Submit = true
}

func (u *uiWidgets) layoutKnowledge(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot) layout.Dimensions {
	if !snap.Status.VaultExists {
		return u.layoutVaultOnboardingPage(gtx, th, p, app, cfg, snap, "知识库")
	}
	kb := &u.kb
	errs, warns, lowConf := countLintErrorsAndWarnings(snap.Lint)
	totalIssues := errs + warns

	if kb.modeBtns[0].Clicked(gtx) {
		kb.mode = "browse"
	}
	if kb.modeBtns[1].Clicked(gtx) {
		kb.mode = "health"
	}
	if kb.reindexBtn.Clicked(gtx) || kb.relintBtn.Clicked(gtx) {
		u.asyncMu.Lock()
		busy := kb.reindexing
		if !busy {
			kb.reindexing = true
		}
		u.asyncMu.Unlock()
		if !busy {
			go func() {
				defer func() {
					u.asyncMu.Lock()
					kb.reindexing = false
					u.asyncMu.Unlock()
					u.requestInvalidate()
				}()
				res, err := app.MemoryReindex()
				if err != nil {
					app.ShowErrorToast("刷新索引失败: " + err.Error())
				} else if res != nil {
					app.ShowToast(fmt.Sprintf("索引已刷新 · %d 个词条", res.Total))
				}
				u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
			}()
		}
	}
	if kb.searchClear.Clicked(gtx) {
		kb.searchEd.SetText("")
	}
	if kb.smartDropBtn.Clicked(gtx) {
		u.openDropdown(dropdownKBSmart)
	}

	sub := fmt.Sprintf("%s · %d 个词条", abbreviateHomePath(snap.Status.VaultPath), snap.Status.TotalNotes)
	if snap.Status.Branch != "" {
		sub = fmt.Sprintf("%s · %s · %d 个词条", abbreviateHomePath(snap.Status.VaultPath), snap.Status.Branch, snap.Status.TotalNotes)
	}
	modeIdx := 0
	if kb.mode == "health" {
		modeIdx = 1
	}
	modeBtnPtrs := []*widget.Clickable{&kb.modeBtns[0], &kb.modeBtns[1]}
	healthLbl := "体检"
	if totalIssues > 0 {
		healthLbl = fmt.Sprintf("体检 %d", totalIssues)
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawPageHeader(gtx, th, p, "知识库", sub, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawCapsuleSegmented(gtx, th, p, modeBtnPtrs, []string{"浏览", healthLbl}, modeIdx, 28)
					}),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						lbl := "刷新索引"
						u.asyncMu.Lock()
						reidx := kb.reindexing
						u.asyncMu.Unlock()
						if reidx {
							lbl = "索引中…"
						}
						return drawIconPillButton(gtx, th, p, &kb.reindexBtn, iconRefresh, lbl, roleSecondary, false)
					}),
				)
			})
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			if kb.mode == "health" {
				return u.layoutKnowledgeHealth(gtx, th, p, app, snap, errs, warns, lowConf)
			}
			return u.layoutKnowledgeBrowse(gtx, th, p, app, snap)
		}),
	)
}

func (u *uiWidgets) layoutKnowledgeBrowse(gtx layout.Context, th *material.Theme, p Palette, app UIController, snap MemorySnapshot) layout.Dimensions {
	kb := &u.kb
	layers := []string{memory.LayerWiki, memory.LayerMemory, memory.LayerLearning, memory.LayerRaw, memory.LayerTemplates}
	for i, l := range layers {
		if kb.layerBtns[i].Clicked(gtx) {
			kb.layer = l
			kb.folder = ""
			kb.smart = ""
			kb.searchEd.SetText("")
		}
	}

	// Count Wiki subfolders
	subfolders := make(map[string]int)
	for _, n := range snap.Notes {
		if n.Layer == memory.LayerWiki {
			if sf := extractWikiSubfolder(n.Path); sf != "" {
				subfolders[sf]++
			}
		}
	}
	var sfList []string
	for k := range subfolders {
		sfList = append(sfList, k)
	}
	sort.Strings(sfList)

	q := strings.ToLower(strings.TrimSpace(kb.searchEd.Text()))
	cutoff7d := time.Now().Add(-7 * 24 * time.Hour).Format("2006-01-02")
	var filtered []memory.NoteRecord
	for _, n := range snap.Notes {
		if q != "" {
			if !strings.Contains(strings.ToLower(n.Title+" "+n.Path+" "+n.Snippet), q) {
				continue
			}
			filtered = append(filtered, n)
			continue
		}
		if kb.smart != "" {
			switch kb.smart {
			case "unreviewed":
				if n.Reviewed || n.Layer == memory.LayerRaw {
					continue
				}
			case "low_confidence":
				if !strings.EqualFold(n.Confidence, "low") {
					continue
				}
			case "from_session":
				if len(n.Sources) == 0 {
					continue
				}
			case "updated_7d":
				if n.Updated < cutoff7d {
					continue
				}
			}
			filtered = append(filtered, n)
			continue
		}
		if n.Layer != kb.layer {
			continue
		}
		if kb.folder != "" && extractWikiSubfolder(n.Path) != kb.folder {
			continue
		}
		filtered = append(filtered, n)
	}

	if kb.selected == "" && len(filtered) > 0 {
		kb.selected = filtered[0].Path
	}
	var activeSummary *memory.NoteRecord
	for i := range snap.Notes {
		if snap.Notes[i].Path == kb.selected {
			activeSummary = &snap.Notes[i]
			break
		}
	}

	smartLabel := "筛选"
	switch kb.smart {
	case "unreviewed":
		smartLabel = "未审校"
	case "low_confidence":
		smartLabel = "低置信度"
	case "from_session":
		smartLabel = "来自会话"
	case "updated_7d":
		smartLabel = "本周更新"
	}

	return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
		// Left column (350dp)
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			w := gtx.Dp(350)
			gtx.Constraints.Min.X = w
			gtx.Constraints.Max.X = w
			fillRoundedRect(gtx, image.Pt(w, gtx.Constraints.Max.Y), 0, p.SurfaceCard)
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(14), Right: unit.Dp(14), Top: unit.Dp(14), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						var kids []layout.FlexChild
						kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSearchField(gtx, th, p, &kb.searchEd, &kb.searchClear, "搜索知识库（中英文）")
						}))
						kids = append(kids, layout.Rigid(layout.Spacer{Height: 8}.Layout))
						// Layer chips row
						kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							var lkids []layout.FlexChild
							for i, l := range layers {
								if i > 0 {
									lkids = append(lkids, layout.Rigid(layout.Spacer{Width: 4}.Layout))
								}
								l := l
								i := i
								cnt := snap.Status.CountsByLayer[l]
								active := kb.smart == "" && q == "" && kb.layer == l
								lkids = append(lkids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawFilterChip(gtx, th, p, &kb.layerBtns[i], iconNone, memoryLayerLabel(l), formatIntCompact(cnt), active, false)
								}))
							}
							return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Middle}.Layout(gtx, lkids...)
						}))
						kids = append(kids, layout.Rigid(layout.Spacer{Height: 6}.Layout))
						// Subfolder + Smart filter row
						kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							var fkids []layout.FlexChild
							if kb.smart == "" && q == "" && kb.layer == memory.LayerWiki && len(sfList) > 0 {
								for _, sf := range sfList {
									if len(fkids) > 6 {
										break
									}
									sf := sf
									btn := u.getBtn(kb.folderBtns, sf)
									if btn.Clicked(gtx) {
										if kb.folder == sf {
											kb.folder = ""
										} else {
											kb.folder = sf
										}
									}
									fkids = append(fkids,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSubChip(gtx, th, p, btn, sf, kb.folder == sf)
										}),
										layout.Rigid(layout.Spacer{Width: 4}.Layout),
									)
								}
							}
							fkids = append(fkids,
								layout.Flexed(1, drawFlexSpacer),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawFilterChip(gtx, th, p, &kb.smartDropBtn, iconFilter, smartLabel, "", kb.smart != "", true)
								}),
							)
							return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Middle}.Layout(gtx, fkids...)
						}))
						// Count line
						countLine := fmt.Sprintf("%s · %d 个词条", memoryLayerDir(kb.layer), len(filtered))
						if q != "" {
							countLine = fmt.Sprintf("全库搜索 · %d 条匹配", len(filtered))
						} else if kb.smart != "" {
							countLine = fmt.Sprintf("%s · %d 条", smartLabel, len(filtered))
						} else if g := memoryLayerGuard(kb.layer); g != "" {
							countLine += " · " + g
						}
						kids = append(kids,
							layout.Rigid(layout.Spacer{Height: 6}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, countLine, 10.8, font.Normal, p.TextTertiary)
							}),
						)
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					if len(filtered) == 0 {
						return drawEmptyState(gtx, th, p, iconSearch, "未找到匹配词条", "支持中英文，CJK 按二元组检索", nil)
					}
					return layout.UniformInset(unit.Dp(8)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawScrollList(gtx, th, p, &kb.list, len(filtered), func(gtx layout.Context, i int) layout.Dimensions {
							n := filtered[i]
							btn := u.getBtn(kb.noteBtns, n.Path)
							if btn.Clicked(gtx) {
								kb.selected = n.Path
							}
							selected := kb.selected == n.Path
							return layout.Inset{Bottom: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									bg := color.NRGBA{}
									if selected {
										bg = p.FillSecondary
									} else if btn.Hovered() {
										bg = p.SurfaceCardHover
									}
									if btn.Hovered() {
										pointer.CursorPointer.Add(gtx.Ops)
									}
									wt := font.Medium
									if selected {
										wt = font.SemiBold
									}
									return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 8, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													kids := []layout.FlexChild{
														layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
															return drawSingleLineLabel(gtx, th, n.Title, 12.6, wt, p.TextPrimary)
														}),
													}
													if n.Reviewed {
														kids = append(kids, layout.Rigid(layout.Spacer{Width: 4}.Layout), layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return drawVecIcon(gtx, iconCheckCircle, 12.5, p.StatusSafeText)
														}))
													}
													if strings.EqualFold(n.Confidence, "low") {
														kids = append(kids, layout.Rigid(layout.Spacer{Width: 4}.Layout), layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return drawBadgePill(gtx, th, p, "低置信", p.StatusCheckFill, p.StatusCheckText)
														}))
													}
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx, kids...)
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineMono(gtx, th, n.Path, 10.2, font.Normal, p.TextTertiary)
												}),
												layout.Rigid(layout.Spacer{Height: 2}.Layout),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawBodyLabel(gtx, th, n.Snippet, 11.2, font.Normal, p.TextSecondary, 1.35, 2)
												}),
												layout.Rigid(layout.Spacer{Height: 3}.Layout),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													meta := fmt.Sprintf("反链 %d", n.IncomingLinkCount)
													if n.Updated != "" {
														meta = n.Updated + " 更新 · " + meta
													}
													if len(n.Sources) > 0 {
														meta += fmt.Sprintf(" · 会话 %d", len(n.Sources))
													}
													return drawSingleLineLabel(gtx, th, meta, 10.5, font.Normal, p.TextTertiary)
												}),
											)
										})
									})
								})
							})
						})
					})
				}),
			)
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			sz := image.Pt(1, gtx.Constraints.Max.Y)
			fillRoundedRect(gtx, sz, 0, p.BorderSubtle)
			return layout.Dimensions{Size: sz}
		}),
		// Right reader pane
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			if kb.selected == "" {
				return drawEmptyState(gtx, th, p, iconDoc, "选择左侧词条", "查看正文、双向链接与来源会话", nil)
			}
			note, links, loading := u.mem.loadNote(app, u.requestInvalidate, kb.selected, false)
			display := note
			if display == nil {
				display = activeSummary
			}
			if display == nil {
				if loading {
					return drawEmptyState(gtx, th, p, iconDoc, "正在加载词条…", kb.selected, nil)
				}
				return drawEmptyState(gtx, th, p, iconDoc, "无法读取词条", kb.selected, nil)
			}
			if kb.openAppBtn.Clicked(gtx) {
				if err := openNoteInObsidianOrOS(snap.Status.VaultPath, display.Path); err != nil {
					app.ShowErrorToast("打开失败: " + err.Error())
				}
			}
			if kb.revealBtn.Clicked(gtx) {
				full := filepath.Join(snap.Status.VaultPath, filepath.FromSlash(display.Path))
				if err := revealOSPath(full); err != nil {
					app.ShowErrorToast("无法定位文件: " + err.Error())
				}
			}

			var sections []layout.Widget
			sections = append(sections, func(gtx layout.Context) layout.Dimensions {
				return drawSingleLineMono(gtx, th, strings.ReplaceAll(display.Path, "/", " / "), 11, font.Normal, p.TextTertiary)
			})
			sections = append(sections, func(gtx layout.Context) layout.Dimensions {
				return drawBodyLabel(gtx, th, display.Title, 22, font.SemiBold, p.TextPrimary, 1.25, 2)
			})
			// Metadata pills & open actions
			sections = append(sections, func(gtx layout.Context) layout.Dimensions {
				var pills []layout.FlexChild
				pills = append(pills, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawBadgePill(gtx, th, p, memoryLayerLabel(display.Layer), p.StatusNeutralFill, p.StatusNeutralText)
				}))
				if display.NoteType != "" {
					pills = append(pills, layout.Rigid(layout.Spacer{Width: 5}.Layout), layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawBadgePill(gtx, th, p, display.NoteType, p.StatusNeutralFill, p.StatusNeutralText)
					}))
				}
				if display.Confidence != "" {
					bg, fg := p.StatusInfoFill, p.StatusInfoText
					if strings.EqualFold(display.Confidence, "low") {
						bg, fg = p.StatusCheckFill, p.StatusCheckText
					}
					pills = append(pills, layout.Rigid(layout.Spacer{Width: 5}.Layout), layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawBadgePill(gtx, th, p, "置信度 "+display.Confidence, bg, fg)
					}))
				}
				if display.Reviewed {
					pills = append(pills, layout.Rigid(layout.Spacer{Width: 5}.Layout), layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawBadgePillIcon(gtx, th, p, iconCheckCircle, "已审校 · 仅追加", p.StatusSafeFill, p.StatusSafeText, false)
					}))
				}
				if g := memoryLayerGuard(display.Layer); g != "" {
					pills = append(pills, layout.Rigid(layout.Spacer{Width: 5}.Layout), layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawBadgePillIcon(gtx, th, p, iconLock, g, p.StatusCheckFill, p.StatusCheckText, false)
					}))
				}
				pills = append(pills,
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, fmt.Sprintf("%d 行", display.LineCount), 11, font.Normal, p.TextTertiary)
					}),
					layout.Flexed(1, drawFlexSpacer),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconPillButton(gtx, th, p, &kb.openAppBtn, iconExternal, "打开文件", roleSecondary, true)
					}),
					layout.Rigid(layout.Spacer{Width: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawTinyIconBtn(gtx, p, &kb.revealBtn, iconFolder, p.TextSecondary)
					}),
				)
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx, pills...)
			})
			// Outgoing / Broken / Incoming / Sources links card
			if links != nil || len(display.Sources) > 0 {
				sections = append(sections, func(gtx layout.Context) layout.Dimensions {
					var lrows []layout.FlexChild
					if links != nil && (len(links.Outgoing) > 0 || len(links.Broken) > 0) {
						var chips []layout.FlexChild
						chips = append(chips, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							gtx.Constraints.Min.X = gtx.Dp(58)
							return drawSingleLineLabel(gtx, th, fmt.Sprintf("出链 %d", len(links.Outgoing)+len(links.Broken)), 11, font.Normal, p.TextTertiary)
						}))
						limit := 0
						for _, lk := range links.Outgoing {
							if limit >= 4 {
								break
							}
							limit++
							lk := lk
							btn := u.getBtn(kb.linkBtns, "out:"+lk.ResolvedPath+":"+lk.Target)
							if btn.Clicked(gtx) && lk.ResolvedPath != "" {
								kb.selected = lk.ResolvedPath
							}
							chips = append(chips, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawLinkChip(gtx, th, p, btn, iconNone, lk.Target, false)
							}), layout.Rigid(layout.Spacer{Width: 5}.Layout))
						}
						for _, lk := range links.Broken {
							if limit >= 6 {
								break
							}
							limit++
							chips = append(chips, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawLinkChip(gtx, th, p, nil, iconNone, lk.Target, true)
							}), layout.Rigid(layout.Spacer{Width: 5}.Layout))
						}
						lrows = append(lrows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx, chips...)
						}))
					}
					if links != nil && len(links.Incoming) > 0 {
						var chips []layout.FlexChild
						chips = append(chips, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							gtx.Constraints.Min.X = gtx.Dp(58)
							return drawSingleLineLabel(gtx, th, fmt.Sprintf("反链 %d", len(links.Incoming)), 11, font.Normal, p.TextTertiary)
						}))
						for i, lk := range links.Incoming {
							if i >= 4 {
								break
							}
							lk := lk
							btn := u.getBtn(kb.linkBtns, "in:"+lk.ResolvedPath+":"+lk.Target)
							if btn.Clicked(gtx) && lk.ResolvedPath != "" {
								kb.selected = lk.ResolvedPath
							}
							chips = append(chips, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawLinkChip(gtx, th, p, btn, iconNone, lk.Target, false)
							}), layout.Rigid(layout.Spacer{Width: 5}.Layout))
						}
						lrows = append(lrows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx, chips...)
							})
						}))
					}
					if len(display.Sources) > 0 {
						var chips []layout.FlexChild
						chips = append(chips, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							gtx.Constraints.Min.X = gtx.Dp(58)
							return drawSingleLineLabel(gtx, th, "来源会话", 11, font.Normal, p.TextTertiary)
						}))
						for i, src := range display.Sources {
							if i >= 3 {
								break
							}
							src := src
							btn := u.getBtn(kb.srcBtns, src)
							if btn.Clicked(gtx) {
								u.openSessionByID(src)
							}
							chips = append(chips, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawLinkChip(gtx, th, p, btn, iconChat, src, false)
							}), layout.Rigid(layout.Spacer{Width: 5}.Layout))
						}
						lrows = append(lrows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx, chips...)
							})
						}))
					}
					if len(lrows) == 0 {
						return layout.Dimensions{}
					}
					return drawCard(gtx, p, 12, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(14), Right: unit.Dp(14), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx, lrows...)
						})
					})
				})
			}
			// Rendered Markdown body
			sections = append(sections, func(gtx layout.Context) layout.Dimensions {
				body := display.Body
				if body == "" {
					body = display.Snippet
				}
				return drawMarkdown(gtx, th, p, kb.mdCache, kb.codeLists, "kb:"+display.Path, 0, "note", body, p.TextPrimary, kb.codeCopyBtns, func(code string) {
					u.copyText(gtx, app, code, "已复制代码块")
				})
			})

			return drawScrollList(gtx, th, p, &kb.readerList, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
				top := unit.Dp(0)
				if i == 0 {
					top = unit.Dp(22)
				}
				bottom := unit.Dp(10)
				if i == len(sections)-1 {
					bottom = unit.Dp(36)
				}
				return layout.Inset{Left: unit.Dp(30), Right: unit.Dp(30), Top: top, Bottom: bottom}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					maxW := gtx.Dp(820)
					if gtx.Constraints.Max.X > maxW {
						gtx.Constraints.Max.X = maxW
					}
					return sections[i](gtx)
				})
			})
		}),
	)
}

func (u *uiWidgets) layoutKnowledgeHealth(gtx layout.Context, th *material.Theme, p Palette, app UIController, snap MemorySnapshot, errs, warns, lowConf int) layout.Dimensions {
	kb := &u.kb
	lint := snap.Lint
	type lintEntry struct {
		path string
		msg  string
	}
	type lintGroup struct {
		key   string
		title string
		sev   string
		items []lintEntry
		extra string
	}
	var groups []lintGroup
	if lint != nil {
		var broken, fm []lintEntry
		for _, it := range lint.BrokenLinks {
			broken = append(broken, lintEntry{it.Path, it.Message})
		}
		for _, it := range lint.MissingFrontmatter {
			fm = append(fm, lintEntry{it.Path, it.Message})
		}
		rawItems := make([]lintEntry, 0, len(lint.UnprocessedRaw))
		for _, r := range lint.UnprocessedRaw {
			rawItems = append(rawItems, lintEntry{r, ""})
		}
		orphanItems := make([]lintEntry, 0, len(lint.OrphanNotes))
		for _, o := range lint.OrphanNotes {
			orphanItems = append(orphanItems, lintEntry{o, "无反链"})
		}
		unidxItems := make([]lintEntry, 0, len(lint.UnindexedWiki))
		for _, u := range lint.UnindexedWiki {
			unidxItems = append(unidxItems, lintEntry{u, ""})
		}
		lcItems := make([]lintEntry, 0, len(lint.LowConfidence))
		for _, lc := range lint.LowConfidence {
			lcItems = append(lcItems, lintEntry{lc, "confidence: low"})
		}
		var hotItems []lintEntry
		if lint.HotLineCount > lint.HotMaxLines && lint.HotMaxLines > 0 {
			hotItems = append(hotItems, lintEntry{"20-Memory/hot.md", fmt.Sprintf("超出上限 %d 行", lint.HotMaxLines)})
		}
		groups = []lintGroup{
			{"broken", "失效双向链接", "danger", broken, ""},
			{"raw", "未摄入 00-Raw/", "check", rawItems, ""},
			{"orphan", "孤立 Wiki 词条", "check", orphanItems, ""},
			{"unindexed", "未收录到 index.md", "check", unidxItems, ""},
			{"fm", "Frontmatter 不完整", "check", fm, ""},
			{"lowconf", "低置信度待复核", "info", lcItems, ""},
			{"hot", "hot.md 行数", "safe", hotItems, fmt.Sprintf("%d / %d 行", lint.HotLineCount, maxInt(lint.HotMaxLines, 50))},
		}
	}

	var sections []layout.Widget
	sections = append(sections, func(gtx layout.Context) layout.Dimensions {
		statBox := func(num int, lbl string, bg, fg color.NRGBA) layout.FlexChild {
			return layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 10, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(6), Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Baseline}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, formatIntCompact(num), 20, font.SemiBold, fg)
							}),
							layout.Rigid(layout.Spacer{Width: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, lbl, 11.2, font.Normal, p.TextSecondary)
							}),
						)
					})
				})
			})
		}
		checked := "尚未体检"
		if lint != nil && lint.CheckedAtMs > 0 {
			checked = "上次体检 " + formatRelativeMs(lint.CheckedAtMs)
		}
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(14), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					statBox(errs, "错误", p.StatusDangerFill, p.StatusDangerText),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					statBox(warns, "提醒", p.StatusCheckFill, p.StatusCheckText),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					statBox(lowConf, "待复核", p.StatusInfoFill, p.StatusInfoText),
					layout.Rigid(layout.Spacer{Width: 14}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, checked, 12, font.Medium, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "确定性规则 · 0 Token · prism-memory lint", 11, font.Normal, p.TextTertiary)
							}),
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, &kb.relintBtn, "重新体检", roleSecondary, true)
					}),
				)
			})
		})
	})

	sections = append(sections, func(gtx layout.Context) layout.Dimensions {
		var kids []layout.FlexChild
		for gi, g := range groups {
			g := g
			if gi > 0 {
				kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }))
			}
			headBtn := u.getBtn(kb.lintGroupBtns, g.key)
			if headBtn.Clicked(gtx) && len(g.items) > 0 {
				kb.openLint[g.key] = !kb.openLint[g.key]
			}
			isOpen := kb.openLint[g.key] && len(g.items) > 0
			badgeTxt := fmt.Sprintf("%d", len(g.items))
			bg, fg := p.StatusSafeFill, p.StatusSafeText
			if len(g.items) == 0 {
				badgeTxt = "通过"
			} else {
				switch g.sev {
				case "danger":
					bg, fg = p.StatusDangerFill, p.StatusDangerText
				case "check":
					bg, fg = p.StatusCheckFill, p.StatusCheckText
				case "info":
					bg, fg = p.StatusInfoFill, p.StatusInfoText
				}
			}
			kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return headBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					rowBg := color.NRGBA{}
					if len(g.items) > 0 && headBtn.Hovered() {
						pointer.CursorPointer.Add(gtx.Ops)
						rowBg = p.SurfaceCardHover
					}
					return drawSurfaceBoxStroke(gtx, rowBg, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(11), Bottom: unit.Dp(11)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							ic := iconCheckCircle
							icCol := p.StatusSafeText
							if len(g.items) > 0 {
								icCol = p.TextTertiary
								if isOpen {
									ic = iconChevronDown
								} else {
									ic = iconChevronRight
								}
							}
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawVecIcon(gtx, ic, 13, icCol)
								}),
								layout.Rigid(layout.Spacer{Width: 10}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, g.title, 12.8, font.Medium, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									if g.extra == "" {
										return layout.Dimensions{}
									}
									return layout.Inset{Left: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, g.extra, 11, font.Normal, p.TextTertiary)
									})
								}),
								layout.Flexed(1, drawFlexSpacer),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, badgeTxt, bg, fg)
								}),
							)
						})
					})
				})
			}))
			if isOpen {
				for idx, it := range g.items {
					it := it
					jbtn := u.getBtn(kb.lintJumpBtns, fmt.Sprintf("%s:%d:%s", g.key, idx, it.path))
					if jbtn.Clicked(gtx) {
						u.openNoteByPath(it.path)
					}
					kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(38), Right: unit.Dp(16), Top: unit.Dp(3), Bottom: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, it.path, 11.2, font.Normal, p.TextPrimary)
								}),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, it.msg, 11, font.Normal, p.TextTertiary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawLinkButton(gtx, th, p, jbtn, "打开")
								}),
							)
						})
					}))
				}
				kids = append(kids, layout.Rigid(layout.Spacer{Height: 6}.Layout))
			}
		}
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
		})
	})

	_ = app
	return drawScrollList(gtx, th, p, &kb.healthList, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
		top := unit.Dp(0)
		if i == 0 {
			top = unit.Dp(16)
		}
		bottom := unit.Dp(14)
		if i == len(sections)-1 {
			bottom = unit.Dp(28)
		}
		return layout.Inset{Left: unit.Dp(28), Right: unit.Dp(28), Top: top, Bottom: bottom}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return drawCenteredMaxWidth(gtx, 860, sections[i])
		})
	})
}
