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
	"gioui.org/op"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

type knowledgeViewState struct {
	mode     string // "browse" | "health"
	layer    string
	folder   string
	smart    string // "" | "unreviewed" | "low_confidence" | "from_session" | "updated_7d"
	selected string // relPath
	openLint map[string]bool

	// Server-side debounced search tracking
	lastSearchQuery string
	lastSearchLayer string
	searchPending   bool
	searchDueAt     time.Time

	// Inline AI health-fix terminal card state
	fixLogExpanded bool
	lastFixRunning bool

	modeBtns      [2]widget.Clickable
	reindexBtn    widget.Clickable
	relintBtn     widget.Clickable
	fixAllBtn     widget.Clickable
	fixErrBtn     widget.Clickable
	fixStopBtn    widget.Clickable
	fixGoDistill  widget.Clickable
	fixToggleBtn  widget.Clickable
	searchEd      widget.Editor
	searchClear   widget.Clickable
	layerBtns     [5]widget.Clickable
	folderList    widget.List
	folderBtns    map[string]*widget.Clickable
	smartDropBtn  widget.Clickable
	list          widget.List
	readerList    widget.List
	healthList    widget.List
	fixLogList    widget.List
	noteBtns      map[string]*widget.Clickable
	openAppBtn    widget.Clickable
	revealBtn     widget.Clickable
	linkBtns      map[string]*widget.Clickable
	brokenFixBtns map[string]*widget.Clickable
	srcBtns       map[string]*widget.Clickable
	lintGroupBtns map[string]*widget.Clickable
	lintFixGrpBtn map[string]*widget.Clickable
	lintFixRowBtn map[string]*widget.Clickable
	lintJumpBtns  map[string]*widget.Clickable
	mdCache       *markdownCache
	codeCopyBtns  map[string]*widget.Clickable
	codeLists     map[string]*widget.List
	reindexing    bool
}

func (kb *knowledgeViewState) init() {
	kb.mode = "browse"
	kb.layer = memory.LayerWiki
	kb.openLint = map[string]bool{"broken_link": true, "hot_over_limit": true}
	kb.fixLogExpanded = true
	kb.folderBtns = make(map[string]*widget.Clickable)
	kb.noteBtns = make(map[string]*widget.Clickable)
	kb.linkBtns = make(map[string]*widget.Clickable)
	kb.brokenFixBtns = make(map[string]*widget.Clickable)
	kb.srcBtns = make(map[string]*widget.Clickable)
	kb.lintGroupBtns = make(map[string]*widget.Clickable)
	kb.lintFixGrpBtn = make(map[string]*widget.Clickable)
	kb.lintFixRowBtn = make(map[string]*widget.Clickable)
	kb.lintJumpBtns = make(map[string]*widget.Clickable)
	kb.codeCopyBtns = make(map[string]*widget.Clickable)
	kb.codeLists = make(map[string]*widget.List)
	kb.mdCache = newMarkdownCache()
	kb.folderList.Axis = layout.Horizontal
	kb.list.Axis = layout.Vertical
	kb.readerList.Axis = layout.Vertical
	kb.healthList.Axis = layout.Vertical
	kb.fixLogList.Axis = layout.Vertical
	kb.searchEd.SingleLine = true
	kb.searchEd.Submit = true
}

func (u *uiWidgets) layoutKnowledge(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot) layout.Dimensions {
	if !snap.Status.VaultExists {
		return u.layoutVaultOnboardingPage(gtx, th, p, app, cfg, snap, "知识库")
	}
	kb := &u.kb
	errs, warns, lowConf := countLintErrorsAndWarnings(snap.Lint)
	totalIssues := errs + warns + lowConf

	// Auto-expand fix terminal when a health-fix run finishes unsuccessfully.
	if kb.lastFixRunning && !snap.Distill.Running && snap.Distill.LastAgentTask.IsHealthFixTask() {
		succeeded := snap.Distill.Succeeded
		if snap.Distill.LastRunSucceeded != nil {
			succeeded = *snap.Distill.LastRunSucceeded
		}
		if !succeeded {
			kb.fixLogExpanded = true
		}
	}
	kb.lastFixRunning = snap.Distill.Running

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
		effLayer := kb.layer
		if kb.smart != "" {
			effLayer = "all"
		}
		kb.lastSearchQuery = ""
		kb.lastSearchLayer = effLayer
		kb.searchPending = false
		u.mem.searchNotesAsync(app, u.requestInvalidate, "", effLayer)
	}
	if kb.smartDropBtn.Clicked(gtx) {
		u.openDropdown(dropdownKBSmart)
	}

	indexedStr := "尚未索引"
	if snap.Status.LastIndexedAtMs > 0 {
		indexedStr = "索引于 " + formatShortTime(snap.Status.LastIndexedAtMs)
	}
	branch := "main"
	if snap.Diff != nil && snap.Diff.Branch != "" {
		branch = snap.Diff.Branch
	} else if snap.Status.Branch != "" {
		branch = snap.Status.Branch
	}
	sub := fmt.Sprintf("%s · %s · %d 个词条 · %s", abbreviateHomePath(snap.Status.VaultPath), branch, snap.Status.TotalNotes, indexedStr)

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
				return u.layoutKnowledgeHealth(gtx, th, p, app, cfg, snap, errs, warns, lowConf, totalIssues)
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
			kb.lastSearchQuery = ""
			kb.lastSearchLayer = l
			kb.searchPending = false
			u.mem.searchNotesAsync(app, u.requestInvalidate, "", l)
		}
	}

	rawQuery := strings.TrimSpace(kb.searchEd.Text())
	effLayer := kb.layer
	if rawQuery != "" || kb.smart != "" {
		effLayer = "all"
	}
	submitted := uiEditorSubmitted(gtx, &kb.searchEd)
	if submitted {
		kb.lastSearchQuery = rawQuery
		kb.lastSearchLayer = effLayer
		kb.searchPending = false
		u.mem.searchNotesAsync(app, u.requestInvalidate, rawQuery, effLayer)
	} else if rawQuery != kb.lastSearchQuery || effLayer != kb.lastSearchLayer {
		kb.lastSearchQuery = rawQuery
		kb.lastSearchLayer = effLayer
		kb.searchPending = true
		kb.searchDueAt = gtx.Now.Add(180 * time.Millisecond)
		gtx.Execute(op.InvalidateCmd{At: kb.searchDueAt})
	} else if kb.searchPending {
		if !gtx.Now.Before(kb.searchDueAt) {
			kb.searchPending = false
			u.mem.searchNotesAsync(app, u.requestInvalidate, rawQuery, effLayer)
		} else {
			gtx.Execute(op.InvalidateCmd{At: kb.searchDueAt})
		}
	}

	// Count Wiki subfolders from server results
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

	// Build session lookup index for source chips
	sessByID := make(map[string]protocol.CanonicalSession)
	for _, s := range app.SessionSummaries() {
		if s.GlobalID != "" {
			sessByID[s.GlobalID] = s
		}
		if s.RawSessionID != "" {
			sessByID[s.RawSessionID] = s
		}
	}

	cutoff7d := time.Now().Add(-7 * 24 * time.Hour).Format("2006-01-02")
	cutoff7dMs := time.Now().Add(-7 * 24 * time.Hour).UnixMilli()
	var filtered []memory.NoteRecord
	for _, n := range snap.Notes {
		if rawQuery != "" {
			// Server-side search already filtered snap.Notes for rawQuery.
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
				if n.MtimeMs > 0 {
					if n.MtimeMs < cutoff7dMs {
						continue
					}
				} else if n.Updated < cutoff7d {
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
								active := kb.smart == "" && rawQuery == "" && kb.layer == l
								lkids = append(lkids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawFilterChip(gtx, th, p, &kb.layerBtns[i], iconNone, memoryLayerLabel(l), formatIntCompact(cnt), active, false)
								}))
							}
							return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Middle}.Layout(gtx, lkids...)
						}))
						kids = append(kids, layout.Rigid(layout.Spacer{Height: 6}.Layout))
						// Scrollable subfolder chips + Smart filter row
						kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							showFolders := kb.smart == "" && rawQuery == "" && kb.layer == memory.LayerWiki && len(sfList) > 0
							return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Middle}.Layout(gtx,
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									if !showFolders {
										return layout.Dimensions{}
									}
									return kb.folderList.Layout(gtx, len(sfList), func(gtx layout.Context, idx int) layout.Dimensions {
										sf := sfList[idx]
										btn := u.getBtn(kb.folderBtns, sf)
										if btn.Clicked(gtx) {
											if kb.folder == sf {
												kb.folder = ""
											} else {
												kb.folder = sf
											}
										}
										right := unit.Dp(4)
										if idx == len(sfList)-1 {
											right = unit.Dp(6)
										}
										return layout.Inset{Right: right}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											lbl := fmt.Sprintf("%s %d", sf, subfolders[sf])
											return drawSubChip(gtx, th, p, btn, lbl, kb.folder == sf)
										})
									})
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawFilterChip(gtx, th, p, &kb.smartDropBtn, iconFilter, smartLabel, "", kb.smart != "", true)
								}),
							)
						}))
						// Count line
						countLine := fmt.Sprintf("%s · %d 个词条", memoryLayerDir(kb.layer), len(filtered))
						if snap.IsSearchingNotes {
							countLine = "正在检索知识库…"
						} else if rawQuery != "" {
							total := snap.NoteSearchTotal
							if total < len(filtered) {
								total = len(filtered)
							}
							countLine = fmt.Sprintf("全库搜索 · %d 条匹配", total)
						} else if kb.smart != "" {
							countLine = fmt.Sprintf("%s · %d 条", smartLabel, len(filtered))
						} else if g := memoryLayerGuard(kb.layer); g != "" {
							countLine += " · " + g
						}
						if kb.folder != "" && rawQuery == "" && kb.smart == "" {
							countLine = fmt.Sprintf("%s/%s · %d 个词条", memoryLayerLabel(kb.layer), kb.folder, len(filtered))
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
						title := "未找到匹配词条"
						sub := "支持中英文，CJK 按二元组检索"
						if snap.IsSearchingNotes {
							title = "搜索中…"
						}
						return drawEmptyState(gtx, th, p, iconSearch, title, sub, nil)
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
			// Outgoing / Broken / Incoming / Sources links card with wrapping chips
			hasLinks := (links != nil && (len(links.Outgoing) > 0 || len(links.Incoming) > 0 || len(links.Broken) > 0)) || len(display.Sources) > 0
			if hasLinks {
				sections = append(sections, func(gtx layout.Context) layout.Dimensions {
					var lrows []layout.FlexChild
					if links != nil && (len(links.Outgoing) > 0 || len(links.Broken) > 0) {
						seenOut := make(map[string]bool)
						var chipWidgets []layout.Widget
						for _, lk := range links.Outgoing {
							lk := lk
							seenOut[lk.RawTarget] = true
							chipLbl := lk.Alias
							if chipLbl == "" {
								chipLbl = strings.TrimSuffix(filepath.Base(lk.Target), filepath.Ext(lk.Target))
							}
							if !lk.Exists {
								btn := u.getBtn(kb.brokenFixBtns, "brk:"+display.Path+":"+lk.RawTarget)
								if btn.Clicked(gtx) && !snap.Distill.Running {
									issue := memory.LintIssue{
										ID:       fmt.Sprintf("%s|%s|%s", memory.LintFixBrokenLink, display.Path, lk.RawTarget),
										Category: string(memory.LintFixBrokenLink),
										Severity: "error",
										Path:     display.Path,
										Message:  "失效链接：" + lk.Target,
										Detail:   lk.RawTarget,
									}
									kb.mode = "health"
									u.mem.startFixBrokenLinks(app, u.requestInvalidate, []memory.LintIssue{issue})
								}
								chipWidgets = append(chipWidgets, func(gtx layout.Context) layout.Dimensions {
									return drawClickableBrokenLinkChip(gtx, th, p, btn, chipLbl, !snap.Distill.Running)
								})
							} else {
								btn := u.getBtn(kb.linkBtns, "out:"+lk.ResolvedPath+":"+lk.Target)
								if btn.Clicked(gtx) && lk.ResolvedPath != "" {
									kb.selected = lk.ResolvedPath
								}
								chipWidgets = append(chipWidgets, func(gtx layout.Context) layout.Dimensions {
									return drawLinkChip(gtx, th, p, btn, iconNone, chipLbl, false)
								})
							}
						}
						for _, lk := range links.Broken {
							if seenOut[lk.RawTarget] {
								continue
							}
							lk := lk
							chipLbl := lk.Alias
							if chipLbl == "" {
								chipLbl = strings.TrimSuffix(filepath.Base(lk.Target), filepath.Ext(lk.Target))
							}
							btn := u.getBtn(kb.brokenFixBtns, "brk:"+display.Path+":"+lk.RawTarget)
							if btn.Clicked(gtx) && !snap.Distill.Running {
								issue := memory.LintIssue{
									ID:       fmt.Sprintf("%s|%s|%s", memory.LintFixBrokenLink, display.Path, lk.RawTarget),
									Category: string(memory.LintFixBrokenLink),
									Severity: "error",
									Path:     display.Path,
									Message:  "失效链接：" + lk.Target,
									Detail:   lk.RawTarget,
								}
								kb.mode = "health"
								u.mem.startFixBrokenLinks(app, u.requestInvalidate, []memory.LintIssue{issue})
							}
							chipWidgets = append(chipWidgets, func(gtx layout.Context) layout.Dimensions {
								return drawClickableBrokenLinkChip(gtx, th, p, btn, chipLbl, !snap.Distill.Running)
							})
						}
						outCount := len(links.Outgoing)
						lrows = append(lrows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Start}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									gtx.Constraints.Min.X = gtx.Dp(62)
									return layout.Inset{Top: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, fmt.Sprintf("出链 %d", outCount), 11, font.Normal, p.TextTertiary)
									})
								}),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawFlowWrap(gtx, 5, 5, chipWidgets)
								}),
							)
						}))
					}
					if links != nil && len(links.Incoming) > 0 {
						var chipWidgets []layout.Widget
						for _, lk := range links.Incoming {
							lk := lk
							chipLbl := lk.Alias
							if chipLbl == "" {
								chipLbl = strings.TrimSuffix(filepath.Base(lk.Target), filepath.Ext(lk.Target))
							}
							btn := u.getBtn(kb.linkBtns, "in:"+lk.ResolvedPath+":"+lk.Target)
							if btn.Clicked(gtx) && lk.ResolvedPath != "" {
								kb.selected = lk.ResolvedPath
							}
							chipWidgets = append(chipWidgets, func(gtx layout.Context) layout.Dimensions {
								return drawLinkChip(gtx, th, p, btn, iconNone, chipLbl, false)
							})
						}
						lrows = append(lrows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Start}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.X = gtx.Dp(62)
										return layout.Inset{Top: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, fmt.Sprintf("反链 %d", len(links.Incoming)), 11, font.Normal, p.TextTertiary)
										})
									}),
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawFlowWrap(gtx, 5, 5, chipWidgets)
									}),
								)
							})
						}))
					}
					if len(display.Sources) > 0 {
						var chipWidgets []layout.Widget
						for _, src := range display.Sources {
							src := src
							s, found := sessByID[src]
							chipLbl := src
							chipIcon := iconChat
							targetID := src
							if found {
								if strings.TrimSpace(s.Title) != "" {
									chipLbl = s.Title
								}
								chipIcon = toolVecIcon(s.Tool)
								if s.GlobalID != "" {
									targetID = s.GlobalID
								}
							}
							btn := u.getBtn(kb.srcBtns, src)
							if btn.Clicked(gtx) {
								u.openSessionByID(targetID)
							}
							chipWidgets = append(chipWidgets, func(gtx layout.Context) layout.Dimensions {
								return drawLinkChip(gtx, th, p, btn, chipIcon, chipLbl, false)
							})
						}
						lrows = append(lrows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Start}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.X = gtx.Dp(62)
										return layout.Inset{Top: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, "来源会话", 11, font.Normal, p.TextTertiary)
										})
									}),
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawFlowWrap(gtx, 5, 5, chipWidgets)
									}),
								)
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

func matchingLintIssue(lint *memory.LintReport, cat memory.LintFixCategory, path, severity, fallbackMsg string) memory.LintIssue {
	if lint != nil {
		for _, it := range lint.Issues {
			if it.Category == string(cat) && it.Path == path {
				return it
			}
		}
	}
	return memory.LintIssue{
		ID:       string(cat) + "|" + path,
		Category: string(cat),
		Severity: severity,
		Path:     path,
		Message:  fallbackMsg,
	}
}

func (u *uiWidgets) layoutKnowledgeHealth(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot, errs, warns, lowConf, totalIssues int) layout.Dimensions {
	kb := &u.kb
	lint := snap.Lint
	isRunning := snap.Distill.Running

	type lintEntry struct {
		path  string
		msg   string
		issue memory.LintIssue
	}
	type lintGroup struct {
		key         string
		title       string
		sev         string
		items       []lintEntry
		extra       string
		fixCat      memory.LintFixCategory
		groupAction string
		rowAction   string
		isBroken    bool
		isGuardrail bool
	}

	var groups []lintGroup
	if lint != nil {
		var broken, fm []lintEntry
		for _, it := range lint.BrokenLinks {
			broken = append(broken, lintEntry{it.Path, it.Message, it})
		}
		for _, it := range lint.MissingFrontmatter {
			msg := it.Detail
			if msg == "" {
				msg = it.Message
			}
			fm = append(fm, lintEntry{it.Path, msg, it})
		}
		rawItems := make([]lintEntry, 0, len(lint.UnprocessedRaw))
		for _, r := range lint.UnprocessedRaw {
			it := matchingLintIssue(lint, memory.LintFixUnprocessedRaw, r, "warning", "待整理")
			rawItems = append(rawItems, lintEntry{r, "待整理", it})
		}
		orphanItems := make([]lintEntry, 0, len(lint.OrphanNotes))
		for _, o := range lint.OrphanNotes {
			it := matchingLintIssue(lint, memory.LintFixOrphanNote, o, "warning", "无反向链接")
			orphanItems = append(orphanItems, lintEntry{o, "无反链", it})
		}
		unidxItems := make([]lintEntry, 0, len(lint.UnindexedWiki))
		for _, uw := range lint.UnindexedWiki {
			it := matchingLintIssue(lint, memory.LintFixUnindexedWiki, uw, "warning", "缺少索引链接")
			unidxItems = append(unidxItems, lintEntry{uw, "缺少索引链接", it})
		}
		lcItems := make([]lintEntry, 0, len(lint.LowConfidence))
		for _, lc := range lint.LowConfidence {
			it := matchingLintIssue(lint, memory.LintFixLowConfidence, lc, "info", "confidence: low")
			lcItems = append(lcItems, lintEntry{lc, "confidence: low", it})
		}
		hotMax := maxInt(lint.HotMaxLines, 50)
		var hotItems []lintEntry
		hotSev := "safe"
		if lint.HotLineCount > lint.HotMaxLines && lint.HotMaxLines > 0 {
			hotSev = "danger"
			excess := lint.HotLineCount - lint.HotMaxLines
			hotItems = append(hotItems, lintEntry{
				path:  "20-Memory/hot.md",
				msg:   fmt.Sprintf("超出上限 %d 行", excess),
				issue: matchingLintIssue(lint, memory.LintFixHotOverLimit, "20-Memory/hot.md", "error", fmt.Sprintf("超出上限 %d 行", excess)),
			})
		}
		groups = []lintGroup{
			{key: "broken_link", title: "失效双向链接", sev: "danger", items: broken, fixCat: memory.LintFixBrokenLink, groupAction: "AI 修复此类", rowAction: "AI 修复", isBroken: true},
			{key: "hot_over_limit", title: "hot.md 行数规范", sev: hotSev, items: hotItems, extra: fmt.Sprintf("%d / %d 行", lint.HotLineCount, hotMax), fixCat: memory.LintFixHotOverLimit, groupAction: "AI 一键精简", isGuardrail: true},
			{key: "unprocessed_raw", title: "未摄入 00-Raw/", sev: "check", items: rawItems, fixCat: memory.LintFixUnprocessedRaw, groupAction: "AI 修复此类", rowAction: "AI 摄入"},
			{key: "unindexed_wiki", title: "未收录到 index.md", sev: "check", items: unidxItems, fixCat: memory.LintFixUnindexedWiki, groupAction: "AI 修复此类", rowAction: "AI 收录"},
			{key: "orphan_notes", title: "孤立 Wiki 词条", sev: "check", items: orphanItems, fixCat: memory.LintFixOrphanNote, groupAction: "AI 修复此类", rowAction: "AI 补链"},
			{key: "missing_fm", title: "Frontmatter 不完整", sev: "check", items: fm, fixCat: memory.LintFixMissingFrontmatter, groupAction: "AI 修复此类", rowAction: "AI 补全"},
			{key: "low_confidence", title: "低置信度待复核", sev: "info", items: lcItems, fixCat: memory.LintFixLowConfidence, groupAction: "AI 修复此类", rowAction: "AI 复核"},
		}
	}

	// Top card button clicks
	if kb.fixAllBtn.Clicked(gtx) && !isRunning {
		u.mem.startFixAllHealthIssues(app, u.requestInvalidate)
	}
	if kb.fixErrBtn.Clicked(gtx) && !isRunning {
		u.mem.startFixHealthErrors(app, u.requestInvalidate)
	}
	if kb.fixStopBtn.Clicked(gtx) && isRunning {
		app.MemoryStopDistill()
	}
	if kb.fixGoDistill.Clicked(gtx) {
		u.setPage(pageDistill)
	}
	if kb.fixToggleBtn.Clicked(gtx) {
		kb.fixLogExpanded = !kb.fixLogExpanded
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
		errBg, errFg := p.FillSecondary, p.TextPrimary
		if errs > 0 {
			errBg, errFg = p.StatusDangerFill, p.StatusDangerText
		}
		warnBg, warnFg := p.FillSecondary, p.TextPrimary
		if warns > 0 {
			warnBg, warnFg = p.StatusCheckFill, p.StatusCheckText
		}
		infoBg, infoFg := p.FillSecondary, p.TextPrimary
		if lowConf > 0 {
			infoBg, infoFg = p.StatusInfoFill, p.StatusInfoText
		}
		checked := "上次体检 —"
		if lint != nil && lint.CheckedAtMs > 0 {
			checked = "上次体检 " + formatShortTime(lint.CheckedAtMs)
		}
		meta := "确定性规则 · 0 Token · prism-memory lint · " + cfg.Memory.RunnerDisplayLabel()
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(14), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				kids := []layout.FlexChild{
					statBox(errs, "错误", errBg, errFg),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					statBox(warns, "提醒", warnBg, warnFg),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					statBox(lowConf, "待复核", infoBg, infoFg),
					layout.Rigid(layout.Spacer{Width: 14}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, checked, 12, font.Medium, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, meta, 11, font.Normal, p.TextTertiary)
							}),
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, &kb.relintBtn, "重新体检", roleSecondary, true)
					}),
				}
				if errs > 0 && errs < totalIssues {
					kids = append(kids,
						layout.Rigid(layout.Spacer{Width: 6}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawIconPillButton(gtx, th, p, &kb.fixErrBtn, iconSparkles, condStr(isRunning, "修复中…", "仅修错误"), roleSecondary, true)
						}),
					)
				}
				if totalIssues > 0 {
					kids = append(kids,
						layout.Rigid(layout.Spacer{Width: 6}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawIconPillButton(gtx, th, p, &kb.fixAllBtn, iconSparkles, condStr(isRunning, "修复中…", "AI 一键处理"), rolePrimary, true)
						}),
					)
				}
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx, kids...)
			})
		})
	})

	// Inline AI health-fix status card
	showRunningFix := isRunning && snap.Distill.ActiveAgentTask.IsHealthFixTask()
	showFinishedFix := !isRunning && snap.Distill.LastAgentTask.IsHealthFixTask() && strings.TrimSpace(snap.Distill.Log) != ""
	if showRunningFix || showFinishedFix {
		sections = append(sections, func(gtx layout.Context) layout.Dimensions {
			return u.drawInlineFixStatusCard(gtx, th, p, cfg, snap, showRunningFix)
		})
	}

	sections = append(sections, func(gtx layout.Context) layout.Dimensions {
		if lint == nil {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.UniformInset(unit.Dp(18)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawSingleLineLabel(gtx, th, "尚未生成体检结果", 12, font.Normal, p.TextTertiary)
				})
			})
		}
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
			grpFixBtn := u.getBtn(kb.lintFixGrpBtn, g.key)
			if grpFixBtn.Clicked(gtx) && len(g.items) > 0 && !isRunning {
				if g.isBroken {
					u.mem.startFixBrokenLinks(app, u.requestInvalidate, nil)
				} else if g.isGuardrail {
					u.mem.startFixGuardrails(app, u.requestInvalidate)
				} else {
					u.mem.startFixLintIssues(app, u.requestInvalidate, g.fixCat, nil)
				}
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
				return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					rowKids := []layout.FlexChild{
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return headBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								if len(g.items) > 0 && headBtn.Hovered() {
									pointer.CursorPointer.Add(gtx.Ops)
								}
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
								)
							})
						}),
					}
					if len(g.items) > 0 && g.groupAction != "" {
						rowKids = append(rowKids,
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawIconPillButton(gtx, th, p, grpFixBtn, iconSparkles, g.groupAction, roleSecondary, true)
							}),
						)
					}
					rowKids = append(rowKids,
						layout.Rigid(layout.Spacer{Width: 8}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawBadgePill(gtx, th, p, badgeTxt, bg, fg)
						}),
					)
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx, rowKids...)
				})
			}))
			if isOpen {
				maxShow := len(g.items)
				if maxShow > 40 {
					maxShow = 40
				}
				for idx := 0; idx < maxShow; idx++ {
					it := g.items[idx]
					rowFixBtn := u.getBtn(kb.lintFixRowBtn, fmt.Sprintf("%s:%d:%s", g.key, idx, it.path))
					if rowFixBtn.Clicked(gtx) && !isRunning {
						if g.isBroken {
							u.mem.startFixBrokenLinks(app, u.requestInvalidate, []memory.LintIssue{it.issue})
						} else {
							u.mem.startFixLintIssues(app, u.requestInvalidate, g.fixCat, []memory.LintIssue{it.issue})
						}
					}
					jbtn := u.getBtn(kb.lintJumpBtns, fmt.Sprintf("%s:%d:%s", g.key, idx, it.path))
					if jbtn.Clicked(gtx) {
						u.openNoteByPath(it.path)
					}
					kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(38), Right: unit.Dp(16), Top: unit.Dp(3), Bottom: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							rk := []layout.FlexChild{
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, it.path, 11.2, font.Normal, p.TextPrimary)
								}),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, it.msg, 11, font.Normal, p.TextTertiary)
								}),
							}
							if g.rowAction != "" {
								rk = append(rk,
									layout.Rigid(layout.Spacer{Width: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawIconPillButton(gtx, th, p, rowFixBtn, iconSparkles, g.rowAction, roleQuiet, true)
									}),
								)
							}
							rk = append(rk,
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawLinkButton(gtx, th, p, jbtn, "打开")
								}),
							)
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx, rk...)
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

func (u *uiWidgets) drawInlineFixStatusCard(gtx layout.Context, th *material.Theme, p Palette, cfg config.NodeConfig, snap MemorySnapshot, isRunning bool) layout.Dimensions {
	kb := &u.kb
	d := snap.Distill
	taskKind := d.LastAgentTask
	if isRunning {
		taskKind = d.ActiveAgentTask
	}
	succeeded := d.Succeeded
	if d.LastRunSucceeded != nil {
		succeeded = *d.LastRunSucceeded
	}
	exitCode := d.ExitCode
	if d.LastExitCode != nil {
		exitCode = *d.LastExitCode
	}
	hasChanges := (snap.Diff != nil && len(snap.Diff.ChangedFiles) > 0) || snap.Status.GitDirtyCount > 0

	termHeaderBg := color.NRGBA{R: 0x1C, G: 0x1B, B: 0x1A, A: 0xFF}
	termBodyBg := color.NRGBA{R: 0x17, G: 0x16, B: 0x15, A: 0xFF}
	termBorder := color.NRGBA{R: 0x2E, G: 0x2D, B: 0x2B, A: 0xFF}
	termDim := color.NRGBA{R: 0x8F, G: 0x8B, B: 0x85, A: 0xFF}
	termText := color.NRGBA{R: 0xD9, G: 0xD6, B: 0xD0, A: 0xFF}

	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			var kids []layout.FlexChild
			kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				if isRunning {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawVecIcon(gtx, iconSparkles, 13.5, p.StatusInfoText)
						}),
						layout.Rigid(layout.Spacer{Width: 6}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, "AI 正在修复…", 13, font.SemiBold, p.TextPrimary)
						}),
						layout.Rigid(layout.Spacer{Width: 6}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if taskKind == "" {
								return layout.Dimensions{}
							}
							return drawBadgePill(gtx, th, p, taskKind.DisplayTitle(), p.StatusInfoFill, p.StatusInfoText)
						}),
						layout.Rigid(layout.Spacer{Width: 8}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, cfg.Memory.RunnerDisplayLabel(), 11.2, font.Normal, p.TextTertiary)
						}),
						layout.Flexed(1, drawFlexSpacer),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawIconPillButton(gtx, th, p, &kb.fixStopBtn, iconStop, "停止", roleQuietDestructive, true)
						}),
					)
				}
				statusTxt := "未完成"
				stBg, stFg := p.StatusDangerFill, p.StatusDangerText
				if succeeded {
					statusTxt = "完成"
					stBg, stFg = p.StatusSafeFill, p.StatusSafeText
				} else if exitCode != 0 {
					statusTxt = fmt.Sprintf("失败 · exit %d", exitCode)
				}
				row := []layout.FlexChild{
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return kb.fixToggleBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							if kb.fixToggleBtn.Hovered() {
								pointer.CursorPointer.Add(gtx.Ops)
							}
							ic := iconChevronRight
							if kb.fixLogExpanded {
								ic = iconChevronDown
							}
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawVecIcon(gtx, ic, 12, p.TextTertiary)
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									if taskKind == "" {
										return layout.Dimensions{}
									}
									return drawBadgePill(gtx, th, p, taskKind.DisplayTitle(), p.StatusNeutralFill, p.StatusNeutralText)
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, statusTxt, stBg, stFg)
								}),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, cfg.Memory.RunnerDisplayLabel(), 11.2, font.Normal, p.TextTertiary)
								}),
							)
						})
					}),
					layout.Flexed(1, drawFlexSpacer),
				}
				if hasChanges {
					row = append(row, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconPillButton(gtx, th, p, &kb.fixGoDistill, iconChevronRight, "去审阅并提交", rolePrimary, true)
					}))
				}
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx, row...)
			}))

			if isRunning || kb.fixLogExpanded {
				logText := strings.TrimSpace(d.Log)
				if logText == "" {
					logText = "正在启动修复 Agent…"
				}
				logLines := strings.Split(logText, "\n")
				cmdLine := memoryRunnerCommandPreview(cfg.Memory)
				kids = append(kids,
					layout.Rigid(layout.Spacer{Height: 10}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSurfaceBoxStroke(gtx, termBodyBg, termBorder, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSurfaceBoxStroke(gtx, termHeaderBg, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(6), Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawVecIcon(gtx, iconTerminal, 11, termDim)
												}),
												layout.Rigid(layout.Spacer{Width: 6}.Layout),
												layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineMono(gtx, th, cmdLine, 10.5, font.Normal, termDim)
												}),
											)
										})
									})
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									sz := image.Pt(gtx.Constraints.Max.X, 1)
									fillRoundedRect(gtx, sz, 0, termBorder)
									return layout.Dimensions{Size: sz}
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									gtx.Constraints.Max.Y = gtx.Dp(180)
									return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawScrollList(gtx, th, p, &kb.fixLogList, len(logLines), func(gtx layout.Context, i int) layout.Dimensions {
											return drawBodyLabel(gtx, th, logLines[i], 11, font.Normal, termText, 1.35, 0)
										})
									})
								}),
							)
						})
					}),
				)
			}
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
		})
	})
}

// drawClickableBrokenLinkChip renders a danger-styled wikilink chip that triggers AI repair on click.
func drawClickableBrokenLinkChip(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, label string, enabled bool) layout.Dimensions {
	gtx.Constraints.Min = image.Point{}
	hPx := gtx.Dp(22)
	bg := p.StatusDangerFill
	fg := p.StatusDangerText
	border := color.NRGBA{}
	render := func(gtx layout.Context) layout.Dimensions {
		if enabled && btn != nil && btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
			border = p.StatusDangerText
		}
		return drawSurfaceBoxStroke(gtx, bg, border, 0.5, 11, func(gtx layout.Context) layout.Dimensions {
			gtx.Constraints.Min.Y = hPx
			return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Right: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawVecIcon(gtx, iconAlert, 10.5, fg)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, label, 11, font.Medium, fg)
					}),
				)
			})
		})
	}
	if !enabled || btn == nil {
		return render(gtx)
	}
	return btn.Layout(gtx, render)
}

// drawFlowWrap lays out widgets horizontally and wraps onto new lines when exceeding max width.
func drawFlowWrap(gtx layout.Context, hGapDp, vGapDp unit.Dp, items []layout.Widget) layout.Dimensions {
	if len(items) == 0 {
		return layout.Dimensions{}
	}
	maxW := gtx.Constraints.Max.X
	hGap := gtx.Dp(hGapDp)
	vGap := gtx.Dp(vGapDp)
	childGtx := gtx
	childGtx.Constraints.Min = image.Point{}

	type placed struct {
		call op.CallOp
		pos  image.Point
		size image.Point
	}
	var nodes []placed
	x, y, lineH, maxLineW := 0, 0, 0, 0
	for _, w := range items {
		macro := op.Record(gtx.Ops)
		dims := w(childGtx)
		call := macro.Stop()
		if x > 0 && x+dims.Size.X > maxW {
			if x-hGap > maxLineW {
				maxLineW = x - hGap
			}
			x = 0
			y += lineH + vGap
			lineH = 0
		}
		nodes = append(nodes, placed{call: call, pos: image.Pt(x, y), size: dims.Size})
		x += dims.Size.X + hGap
		if dims.Size.Y > lineH {
			lineH = dims.Size.Y
		}
	}
	if x > 0 && x-hGap > maxLineW {
		maxLineW = x - hGap
	}
	totalH := y + lineH
	for _, n := range nodes {
		t := op.Offset(n.pos).Push(gtx.Ops)
		n.call.Add(gtx.Ops)
		t.Pop()
	}
	w := maxLineW
	if w < gtx.Constraints.Min.X {
		w = gtx.Constraints.Min.X
	}
	if totalH < gtx.Constraints.Min.Y {
		totalH = gtx.Constraints.Min.Y
	}
	return layout.Dimensions{Size: image.Pt(w, totalH)}
}
