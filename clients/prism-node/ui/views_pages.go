// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"path/filepath"
	"strconv"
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
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

func (u *uiWidgets) getBtn(m map[string]*widget.Clickable, key string) *widget.Clickable {
	b, ok := m[key]
	if !ok {
		b = &widget.Clickable{}
		m[key] = b
	}
	return b
}

func formatGroupedFP(fp string) string {
	fp = strings.TrimSpace(fp)
	if len(fp) <= 12 {
		return fp
	}
	var parts []string
	for i := 0; i < len(fp); i += 4 {
		end := i + 4
		if end > len(fp) {
			end = len(fp)
		}
		parts = append(parts, fp[i:end])
	}
	return strings.Join(parts, " ")
}

func editorSubmitted(gtx layout.Context, ed *widget.Editor) bool {
	submitted := false
	for {
		ev, ok := ed.Update(gtx)
		if !ok {
			break
		}
		if _, isSubmit := ev.(widget.SubmitEvent); isSubmit {
			submitted = true
		}
	}
	return submitted
}

func sessionToolLabel(s protocol.CanonicalSession) (string, bool) {
	if s.ViaOrchestrator != "" && !strings.EqualFold(s.ViaOrchestrator, s.Tool) {
		return s.ViaOrchestrator + " → " + s.Tool, true
	}
	if name, ok := toolDisplayNames[s.Tool]; ok {
		return name, false
	}
	return s.Tool, false
}

func (u *uiWidgets) ensureAsyncQuery(app UIController, key string, filter store.QueryFilter) (items []protocol.CanonicalSession, snippets map[string]string, total int, loading bool, qErr string) {
	u.asyncMu.Lock()
	sameKey := u.queryKey == key
	if !sameKey {
		u.queryKey = key
		u.queryLoading = true
		u.queryErr = ""
		u.queryItems = nil
		u.queryTotal = 0
		u.querySnippets = make(map[string]string)
		u.asyncMu.Unlock()

		go func(expectedKey string, f store.QueryFilter) {
			res, err := app.QuerySessions(f)
			u.asyncMu.Lock()
			if u.queryKey == expectedKey {
				u.queryLoading = false
				if err != nil {
					u.queryErr = err.Error()
					u.queryItems = nil
					u.queryTotal = 0
					u.querySnippets = make(map[string]string)
				} else {
					u.queryErr = ""
					u.queryItems = res.Items
					u.queryTotal = res.TotalMatched
					snips := make(map[string]string, len(res.Items))
					for _, it := range res.Items {
						if it.Snippet != "" {
							snips[it.Session.GlobalID] = it.Snippet
						}
					}
					u.querySnippets = snips
				}
			}
			u.asyncMu.Unlock()
			u.requestInvalidate()
		}(key, filter)

		u.asyncMu.Lock()
	}
	out := make([]protocol.CanonicalSession, len(u.queryItems))
	for i, it := range u.queryItems {
		out[i] = it.Session
	}
	snips := make(map[string]string, len(u.querySnippets))
	for k, v := range u.querySnippets {
		snips[k] = v
	}
	total = u.queryTotal
	loading = u.queryLoading
	qErr = u.queryErr
	u.asyncMu.Unlock()
	return out, snips, total, loading, qErr
}

// MARK: - Sessions Workbench Page (Mac AISessionWorkbenchView parity)

func (u *uiWidgets) layoutSessions(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	cfg := app.Config()
	id := app.Identity()
	isMaster := cfg.IsMaster()
	pairedNodes := app.PairedNodes()
	countsByNode := app.CountsByNode()
	syncing := app.IsSyncing()

	if !isMaster && u.nodeFilter != "all" {
		u.nodeFilter = "all"
	}

	if u.sessSyncBtn.Clicked(gtx) {
		if isMaster {
			go func() {
				app.ShowToast("正在同步本地与远端节点会话…")
				n, err := app.SyncAllNodes(false, false)
				if err != nil {
					app.ShowToast("同步完成（含异常）: " + err.Error())
				} else {
					app.ShowToast(fmt.Sprintf("同步完成，更新 %d 条会话", n))
				}
				u.requestInvalidate()
			}()
		} else {
			app.ScanAsync(false)
			app.ShowToast("正在刷新本地会话…")
		}
	}
	if u.searchClearBtn.Clicked(gtx) {
		u.searchEd.SetText("")
	}

	// Build node filter chips (visible when Master or Multi-Master).
	type nodeChip struct {
		id    string
		label string
		count int
	}
	var nodeChips []nodeChip
	if isMaster {
		totalCnt := app.SessionCount()
		localCnt := countsByNode[id.NodeID]
		nodeChips = append(nodeChips,
			nodeChip{id: "all", label: "全部节点", count: totalCnt},
			nodeChip{id: "local", label: "本机", count: localCnt},
		)
		validNodeFilter := u.nodeFilter == "all" || u.nodeFilter == "local"
		for _, pn := range pairedNodes {
			cnt := countsByNode[pn.NodeID]
			if cnt == 0 {
				cnt = pn.CachedSessionCount
			}
			nodeChips = append(nodeChips, nodeChip{id: pn.NodeID, label: pn.NodeName, count: cnt})
			if u.nodeFilter == pn.NodeID {
				validNodeFilter = true
			}
		}
		if !validNodeFilter {
			u.nodeFilter = "all"
		}
		for _, nc := range nodeChips {
			if u.getBtn(u.nodeChipBtns, nc.id).Clicked(gtx) {
				u.nodeFilter = nc.id
			}
		}
	}

	toolChips := []string{"all", "antigravity", "codex", "claude", "t3code", "alma", "cursor", "windsurf", "gemini", "opencode", "aider"}
	for _, tc := range toolChips {
		if u.getBtn(u.toolChipBtns, tc).Clicked(gtx) {
			u.toolFilter = tc
		}
	}

	daysVals := []int{0, 1, 7, 30}
	daysLabels := []string{"全部", "24h", "7 天", "30 天"}
	daysBtnsPtr := []*widget.Clickable{&u.daysBtns[0], &u.daysBtns[1], &u.daysBtns[2], &u.daysBtns[3]}
	activeDayIdx := 0
	for i, d := range daysVals {
		if u.daysBtns[i].Clicked(gtx) {
			u.daysFilter = d
		}
		if u.daysFilter == d {
			activeDayIdx = i
		}
	}

	renderLabels := []string{"Markdown", "原文"}
	renderBtnsPtr := []*widget.Clickable{&u.renderModeBtns[0], &u.renderModeBtns[1]}
	if u.renderModeBtns[0].Clicked(gtx) {
		u.renderMarkdown = true
	}
	if u.renderModeBtns[1].Clicked(gtx) {
		u.renderMarkdown = false
	}
	activeRenderIdx := 0
	if !u.renderMarkdown {
		activeRenderIdx = 1
	}

	queryText := strings.TrimSpace(u.searchEd.Text())
	useBackendQuery := queryText != "" || (isMaster && cfg.SyncMode == config.SyncLiveQueryOnly)

	var filtered []protocol.CanonicalSession
	var snippets map[string]string
	var queryLoading bool
	var queryErr string
	var summaryCount int
	if useBackendQuery {
		var sinceMs int64
		if u.daysFilter > 0 {
			sinceMs = time.Now().UnixMilli() - int64(u.daysFilter)*86_400_000
		}
		var tools []string
		if u.toolFilter != "" && u.toolFilter != "all" {
			tools = []string{u.toolFilter}
		}
		nodeArg := ""
		if isMaster && u.nodeFilter != "all" {
			nodeArg = u.nodeFilter
		}
		dayBucket := int64(0)
		if u.daysFilter > 0 {
			dayBucket = time.Now().Unix() / 300
		}
		qKey := fmt.Sprintf("v=%d|m=%s|n=%s|t=%s|d=%d|b=%d|q=%s",
			app.SessionsVersion(), cfg.SyncMode, nodeArg, u.toolFilter, u.daysFilter, dayBucket, queryText)
		filtered, snippets, _, queryLoading, queryErr = u.ensureAsyncQuery(app, qKey, store.QueryFilter{
			Query:   queryText,
			NodeID:  nodeArg,
			Tools:   tools,
			SinceMs: sinceMs,
			Limit:   200,
		})
	} else {
		sumVer, sumList := app.SessionSummariesWithVersion()
		summaryCount = len(sumList)
		filtered = u.filterCache.FilterWithNode(
			sumVer,
			func() []protocol.CanonicalSession { return sumList },
			u.nodeFilter,
			id.NodeID,
			"",
			u.toolFilter,
			u.daysFilter,
			time.Now(),
		)
	}

	var activeSummary *protocol.CanonicalSession
	for i := range filtered {
		if filtered[i].GlobalID == u.selectedSessID {
			activeSummary = &filtered[i]
			break
		}
	}
	if activeSummary == nil && len(filtered) > 0 {
		activeSummary = &filtered[0]
		if u.selectedSessID != activeSummary.GlobalID {
			u.selectedSessID = activeSummary.GlobalID
			u.detailList.Position = layout.Position{}
			clear(u.codeCopyBtns)
			clear(u.codeScrollLists)
			clear(u.toolExpandBtns)
			clear(u.toolExpanded)
		}
	}

	var activeDetail *protocol.CanonicalSession
	if activeSummary != nil {
		if det, ok := app.LoadSessionDetail(activeSummary.GlobalID); ok {
			activeDetail = det
		}
	}

	if activeDetail != nil {
		if u.copyMdBtn.Clicked(gtx) {
			u.copyText(gtx, app, formatSessionMarkdown(*activeDetail), "已复制整理版 Markdown")
		}
		if u.exportMdBtn.Clicked(gtx) {
			detCopy := *activeDetail
			go func() {
				outPath, err := app.ExportSessionMarkdown(&detCopy)
				if err != nil {
					app.ShowToast("导出失败: " + err.Error())
					return
				}
				app.ShowToast("已导出至 " + filepath.Base(outPath))
			}()
		}
		if u.copyHandoffBtn.Clicked(gtx) {
			u.copyText(gtx, app, formatHandoffMarkdown(*activeDetail, 5), "已复制跨机接力 Prompt")
		}
	}
	if activeSummary != nil {
		if u.copyOutlineCmdBtn.Clicked(gtx) {
			cmd := fmt.Sprintf("prism-sessions outline %q", activeSummary.GlobalID)
			u.copyText(gtx, app, cmd, "已复制 CLI 大纲命令")
		}
		if activeSummary.ProjectPath != "" && activeSummary.NodeID == id.NodeID {
			if u.openProjDirBtn.Clicked(gtx) {
				if err := openOSPath(activeSummary.ProjectPath); err != nil {
					app.ShowToast("无法打开目录: " + err.Error())
				}
			}
		}
	}

	pageTitle := "会话工作台"
	if !isMaster {
		pageTitle = "本地会话"
	}
	syncBtnText := "立即刷新"
	if isMaster {
		syncBtnText = "立即同步"
		if syncing {
			syncBtnText = "同步中…"
		}
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		// Edge-to-edge Top Filter Bar
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: 20, Right: 20, Top: 16, Bottom: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				var headerRows []layout.FlexChild
				headerRows = append(headerRows,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, pageTitle, 20, font.SemiBold, p.TextPrimary, 1.25, 1)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									cntTxt := fmt.Sprintf("%d 条", len(filtered))
									if queryLoading {
										cntTxt = "检索中…"
									}
									return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, 999, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: 8, Right: 8, Top: 2, Bottom: 2}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, cntTxt, 11, font.Medium, p.TextSecondary)
										})
									})
								})
							}),
							layout.Flexed(1, drawFlexSpacer),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawIconPillButton(gtx, th, p, &u.sessSyncBtn, iconRefresh, syncBtnText, roleSecondary, true)
							}),
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSearchField(gtx, th, p, &u.searchEd, &u.searchClearBtn, "中英文全文搜索标题、对话正文、项目或工具…")
								}),
								layout.Rigid(layout.Spacer{Width: 10}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSegmentedControl(gtx, th, p, daysBtnsPtr, daysLabels, activeDayIdx)
								}),
							)
						})
					}),
				)

				// Multi-node filter pills (Master & Multi-Master)
				if isMaster && len(nodeChips) > 0 {
					headerRows = append(headerRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return u.nodeFilterList.Layout(gtx, len(nodeChips), func(gtx layout.Context, i int) layout.Dimensions {
								nc := nodeChips[i]
								activeChip := u.nodeFilter == nc.id
								btn := u.getBtn(u.nodeChipBtns, nc.id)
								lbl := fmt.Sprintf("%s (%d)", nc.label, nc.count)
								return layout.Inset{Right: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										if btn.Hovered() {
											pointer.CursorPointer.Add(gtx.Ops)
										}
										bg, fg, border := p.StatusInfoFill, p.StatusInfoText, withAlpha(p.StatusInfoText, 0x38)
										borderDp := float32(0.5)
										if activeChip {
											bg, fg, borderDp = p.ActionPrimary, p.OnActionPrimary, 0
										} else if nc.id == "all" {
											bg, fg, border = p.FillSecondary, p.TextSecondary, p.BorderSubtle
											if btn.Hovered() {
												bg, fg = p.FillSecondaryHov, p.TextPrimary
											}
										}
										return drawSurfaceBoxStroke(gtx, bg, border, borderDp, 12, func(gtx layout.Context) layout.Dimensions {
											hPx := gtx.Dp(24)
											gtx.Constraints.Min.Y = hPx
											return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Left: 10, Right: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawLabel(gtx, th, lbl, 11.5, font.Medium, fg)
												})
											})
										})
									})
								})
							})
						})
					}))
				}

				// Tool filter pills
				headerRows = append(headerRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Top: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return u.toolFilterList.Layout(gtx, len(toolChips), func(gtx layout.Context, i int) layout.Dimensions {
							tc := toolChips[i]
							label := tc
							if tc == "all" {
								label = "全部工具"
							} else if dn, ok := toolDisplayNames[tc]; ok {
								label = dn
							}
							activeChip := u.toolFilter == tc
							btn := u.getBtn(u.toolChipBtns, tc)
							return layout.Inset{Right: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									if btn.Hovered() {
										pointer.CursorPointer.Add(gtx.Ops)
									}
									bg, fg, border := p.FillSecondary, p.TextSecondary, p.BorderSubtle
									borderDp := float32(0.5)
									if activeChip {
										bg, fg, borderDp = p.ActionPrimary, p.OnActionPrimary, 0
									} else if btn.Hovered() {
										bg, fg = p.FillSecondaryHov, p.TextPrimary
									}
									return drawSurfaceBoxStroke(gtx, bg, border, borderDp, 12, func(gtx layout.Context) layout.Dimensions {
										hPx := gtx.Dp(24)
										gtx.Constraints.Min.Y = hPx
										return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Left: 10, Right: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawLabel(gtx, th, label, 11.5, font.Medium, fg)
											})
										})
									})
								})
							})
						})
					})
				}))

				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, headerRows...)
			})
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
		// Edge-to-edge Workbench Split Body
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
				// Left Session List (308dp, SurfaceCard)
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					lw := gtx.Dp(308)
					gtx.Constraints.Min.X = lw
					gtx.Constraints.Max.X = lw
					fillRoundedRect(gtx, image.Pt(lw, gtx.Constraints.Max.Y), 0, p.SurfaceCard)
					if len(filtered) == 0 {
						emptyMsg := "未找到匹配的会话记录"
						switch {
						case queryLoading:
							emptyMsg = "正在全文检索…"
						case queryErr != "":
							emptyMsg = "检索失败: " + queryErr
						case !useBackendQuery && app.IsScanning() && summaryCount == 0:
							emptyMsg = "正在扫描本地会话…"
						case !useBackendQuery && app.SessionCount() > 0 && summaryCount == 0:
							emptyMsg = "正在加载会话列表…"
						}
						return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical, Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Bottom: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawVecIcon(gtx, iconSessions, 24, p.TextTertiary)
									})
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, emptyMsg, 12, font.Normal, p.TextTertiary)
								}),
							)
						})
					}
					return layout.UniformInset(8).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawScrollList(gtx, th, p, &u.sessionList, len(filtered), func(gtx layout.Context, i int) layout.Dimensions {
							s := filtered[i]
							btn := u.getBtn(u.sessionBtns, s.GlobalID)
							if btn.Clicked(gtx) && u.selectedSessID != s.GlobalID {
								u.selectedSessID = s.GlobalID
								u.detailList.Position = layout.Position{}
								clear(u.codeCopyBtns)
								clear(u.codeScrollLists)
								clear(u.toolExpandBtns)
								clear(u.toolExpanded)
								gtx.Execute(op.InvalidateCmd{})
							}
							selected := activeSummary != nil && activeSummary.GlobalID == s.GlobalID
							turnCount := s.TurnCount
							if turnCount == 0 {
								turnCount = len(s.Turns)
							}
							toolLabel, isOrch := sessionToolLabel(s)
							badgeBg, badgeFg := p.StatusNeutralFill, p.StatusNeutralText
							if isOrch {
								badgeBg, badgeFg = p.StatusInfoFill, p.StatusInfoText
							}
							nodeBadge := ""
							if isMaster {
								if s.NodeID == id.NodeID {
									nodeBadge = "本机"
								} else if s.NodeName != "" {
									nodeBadge = s.NodeName
								}
							}
							snip := ""
							if snippets != nil {
								snip = snippets[s.GlobalID]
							}
							return layout.Inset{Bottom: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									if btn.Hovered() {
										pointer.CursorPointer.Add(gtx.Ops)
									}
									bg := color.NRGBA{}
									border := color.NRGBA{}
									borderDp := float32(0)
									if selected {
										bg = p.FillSecondary
										border = p.BorderStrong
										borderDp = 0.75
									} else if btn.Hovered() {
										bg = p.SurfaceCardHover
									}
									return drawSurfaceBoxStroke(gtx, bg, border, borderDp, 8, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: 10, Right: 10, Top: 9, Bottom: 9}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											var cardRows []layout.FlexChild
											// Line 1: Title + relative time
											cardRows = append(cardRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Flex{Alignment: layout.Start}.Layout(gtx,
													layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
														return drawBodyLabel(gtx, th, s.Title, 13, font.Medium, p.TextPrimary, 1.28, 2)
													}),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return layout.Inset{Left: 8, Top: 1}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawLabel(gtx, th, formatRelativeMs(s.UpdatedAtMs), 10.5, font.Normal, p.TextTertiary)
														})
													}),
												)
											}))
											// Line 2: Tool / orchestrator badge + optional Node badge
											cardRows = append(cardRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Top: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													var badges []layout.FlexChild
													badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawBadgePill(gtx, th, p, toolLabel, badgeBg, badgeFg)
													}))
													if nodeBadge != "" {
														nbBg, nbFg := p.StatusSafeFill, p.StatusSafeText
														if s.NodeID == id.NodeID {
															nbBg, nbFg = p.FillSecondary, p.TextSecondary
														}
														badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return layout.Inset{Left: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawBadgePill(gtx, th, p, nodeBadge, nbBg, nbFg)
															})
														}))
													}
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx, badges...)
												})
											}))
											// Optional FTS5 search snippet
											if queryText != "" && snip != "" {
												cardRows = append(cardRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawSingleLineLabel(gtx, th, snip, 11, font.Normal, p.TextSecondary)
													})
												}))
											}
											// Line 3: Project + branch + turn count
											cardRows = append(cardRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Top: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
														layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
															var metaParts []layout.FlexChild
															if s.ProjectName != "" {
																metaParts = append(metaParts,
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return layout.Inset{Right: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																			return drawVecIcon(gtx, iconFolder, 10, p.TextTertiary)
																		})
																	}),
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return drawSingleLineLabel(gtx, th, s.ProjectName, 11, font.Normal, p.TextSecondary)
																	}),
																)
															}
															if s.GitBranch != "" {
																if len(metaParts) > 0 {
																	metaParts = append(metaParts, layout.Rigid(layout.Spacer{Width: 7}.Layout))
																}
																metaParts = append(metaParts,
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return layout.Inset{Right: 3}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																			return drawVecIcon(gtx, iconBranch, 10, p.TextTertiary)
																		})
																	}),
																	layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
																		return drawSingleLineMono(gtx, th, s.GitBranch, 10.5, font.Normal, p.TextTertiary)
																	}),
																)
															}
															if len(metaParts) == 0 {
																return drawFlexSpacer(gtx)
															}
															if s.GitBranch == "" {
																metaParts = append(metaParts, layout.Flexed(1, drawFlexSpacer))
															}
															return layout.Flex{Alignment: layout.Middle}.Layout(gtx, metaParts...)
														}),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawLabel(gtx, th, fmt.Sprintf("%d 轮", turnCount), 10.5, font.Medium, p.TextTertiary)
															})
														}),
													)
												})
											}))
											return layout.Flex{Axis: layout.Vertical}.Layout(gtx, cardRows...)
										})
									})
								})
							})
						})
					})
				}),
				// Vertical pane separator
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					sz := image.Pt(1, gtx.Constraints.Max.Y)
					fillRoundedRect(gtx, sz, 0, p.BorderSubtle)
					return layout.Dimensions{Size: sz}
				}),
				// Right Detail Pane
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					if activeSummary == nil {
						return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawLabel(gtx, th, "选择左侧会话查看对话内容", 12.5, font.Normal, p.TextTertiary)
						})
					}
					s := *activeSummary
					if activeDetail != nil {
						s = *activeDetail
					}
					turnCount := s.TurnCount
					if turnCount == 0 {
						turnCount = len(s.Turns)
					}
					toolLabel, isOrch := sessionToolLabel(s)
					badgeBg, badgeFg := p.StatusNeutralFill, p.StatusNeutralText
					if isOrch {
						badgeBg, badgeFg = p.StatusInfoFill, p.StatusInfoText
					}
					nodeDisplay := s.NodeName
					if nodeDisplay == "" {
						nodeDisplay = "本机"
					}
					if s.Platform != "" {
						nodeDisplay += " · " + platformDisplayLabel(s.Platform)
					}

					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						// Pinned Detail Header
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Background{}.Layout(gtx,
								func(gtx layout.Context) layout.Dimensions {
									sz := gtx.Constraints.Min
									fillRoundedRect(gtx, sz, 0, p.SurfaceCard)
									return layout.Dimensions{Size: sz}
								},
								func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: 20, Right: 20, Top: 16, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawBodyLabel(gtx, th, s.Title, 17.5, font.SemiBold, p.TextPrimary, 1.28, 2)
											}),
											// Metadata Badge Row (Node/Platform + Tool/Orchestrator + Branch + Turns)
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Top: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													var badges []layout.FlexChild
													badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawBadgePill(gtx, th, p, toolLabel, badgeBg, badgeFg)
													}))
													nbBg, nbFg := p.StatusInfoFill, p.StatusInfoText
													if s.NodeID == id.NodeID {
														nbBg, nbFg = p.StatusNeutralFill, p.StatusNeutralText
													}
													badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawBadgePillIcon(gtx, th, p, iconDevices, nodeDisplay, nbBg, nbFg, false)
														})
													}))
													if s.GitBranch != "" {
														badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawBadgePillIcon(gtx, th, p, iconBranch, s.GitBranch, p.StatusSafeFill, p.StatusSafeText, true)
															})
														}))
													}
													badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return layout.Inset{Left: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawLabel(gtx, th, fmt.Sprintf("%d 轮对话 · %s", turnCount, formatRelativeMs(s.UpdatedAtMs)), 11, font.Normal, p.TextTertiary)
														})
													}))
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx, badges...)
												})
											}),
											// Path & Models Row
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												if s.ProjectPath == "" && len(s.Models) == 0 {
													return layout.Dimensions{}
												}
												return layout.Inset{Top: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
														layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
															if s.ProjectPath == "" {
																return drawFlexSpacer(gtx)
															}
															return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
																layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																	return layout.Inset{Right: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																		return drawVecIcon(gtx, iconFolder, 11, p.TextTertiary)
																	})
																}),
																layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
																	return drawSingleLineMono(gtx, th, s.ProjectPath, 11, font.Normal, p.TextSecondary)
																}),
															)
														}),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															if len(s.Models) == 0 {
																return layout.Dimensions{}
															}
															return layout.Inset{Left: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawSingleLineMono(gtx, th, strings.Join(s.Models, ", "), 10.5, font.Normal, p.TextTertiary)
															})
														}),
													)
												})
											}),
											// Touched Files Summary Row
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												if len(s.TouchedFiles) == 0 {
													return layout.Dimensions{}
												}
												limit := len(s.TouchedFiles)
												if limit > 4 {
													limit = 4
												}
												names := make([]string, limit)
												for i := 0; i < limit; i++ {
													names[i] = filepath.Base(s.TouchedFiles[i])
												}
												summary := fmt.Sprintf("涉及文件 (%d): %s", len(s.TouchedFiles), strings.Join(names, ", "))
												if len(s.TouchedFiles) > limit {
													summary += " …"
												}
												return layout.Inset{Top: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineMono(gtx, th, summary, 10.5, font.Normal, p.TextTertiary)
												})
											}),
											// Action Row
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Top: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													var actions []layout.FlexChild
													actions = append(actions,
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return drawIconPillButton(gtx, th, p, &u.copyMdBtn, iconCopy, "复制 MD", rolePrimary, true)
														}),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawIconPillButton(gtx, th, p, &u.exportMdBtn, iconDownload, "导出 MD", roleSecondary, true)
															})
														}),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawPillButton(gtx, th, p, &u.copyHandoffBtn, "接力 Prompt", roleSecondary, true)
															})
														}),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawIconPillButton(gtx, th, p, &u.copyOutlineCmdBtn, iconTerminal, "CLI 大纲", roleSoft, true)
															})
														}),
													)
													if s.ProjectPath != "" && s.NodeID == id.NodeID {
														actions = append(actions, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawIconPillButton(gtx, th, p, &u.openProjDirBtn, iconFolder, "目录", roleQuiet, true)
															})
														}))
													}
													actions = append(actions,
														layout.Flexed(1, drawFlexSpacer),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return drawSegmentedControlH(gtx, th, p, renderBtnsPtr, renderLabels, activeRenderIdx, 26)
														}),
													)
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx, actions...)
												})
											}),
										)
									})
								},
							)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						// Turn Stream
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							if activeDetail == nil {
								return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "正在加载会话正文…", 12, font.Normal, p.TextTertiary)
								})
							}
							if len(s.Turns) == 0 {
								return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "该会话暂无可显示的对话轮次", 12, font.Normal, p.TextTertiary)
								})
							}
							return drawScrollList(gtx, th, p, &u.detailList, len(s.Turns), func(gtx layout.Context, i int) layout.Dimensions {
								t := s.Turns[i]
								topPad := unit.Dp(0)
								if i == 0 {
									topPad = unit.Dp(14)
								}
								bottomPad := unit.Dp(12)
								if i == len(s.Turns)-1 {
									bottomPad = unit.Dp(20)
								}
								toolKey := fmt.Sprintf("%s:%d", s.GlobalID, t.TurnIndex)
								return layout.Inset{Left: 20, Right: 20, Top: topPad, Bottom: bottomPad}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
										return layout.UniformInset(14).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											var parts []layout.FlexChild
											parts = append(parts, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Bottom: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return drawLabel(gtx, th, fmt.Sprintf("第 %d 轮", t.TurnIndex), 11, font.SemiBold, p.TextSecondary)
														}),
														layout.Flexed(1, drawFlexSpacer),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															if t.TimestampMs <= 0 {
																return layout.Dimensions{}
															}
															return drawLabel(gtx, th, time.UnixMilli(t.TimestampMs).Format("01-02 15:04"), 10.5, font.Normal, p.TextTertiary)
														}),
													)
												})
											}))

											hasUser := strings.TrimSpace(t.UserText) != ""
											hasAssistant := strings.TrimSpace(t.AssistantText) != ""

											if hasUser {
												userBottom := unit.Dp(0)
												if hasAssistant {
													userBottom = unit.Dp(10)
												}
												parts = append(parts, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Bottom: userBottom}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawSurfaceBoxStroke(gtx, p.FillSecondary, color.NRGBA{}, 0, 8, func(gtx layout.Context) layout.Dimensions {
															return layout.UniformInset(11).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return layout.Inset{Bottom: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																			return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
																				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																					return layout.Inset{Right: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																						return drawVecIcon(gtx, iconUser, 11, p.TextSecondary)
																					})
																				}),
																				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																					return drawLabel(gtx, th, "用户", 11, font.SemiBold, p.TextSecondary)
																				}),
																			)
																		})
																	}),
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		if u.renderMarkdown {
																			return drawMarkdown(gtx, th, p, u.mdCache, u.codeScrollLists, s.GlobalID, t.TurnIndex, "u", t.UserText, p.TextPrimary, u.codeCopyBtns, func(code string) {
																				u.copyText(gtx, app, code, "已复制代码块")
																			})
																		}
																		return drawBodyLabel(gtx, th, t.UserText, 13, font.Normal, p.TextPrimary, 1.48, 0)
																	}),
																)
															})
														})
													})
												}))
											}

											if hasAssistant {
												parts = append(parts, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Left: 2, Right: 2}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return layout.Inset{Bottom: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																	return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
																		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																			return layout.Inset{Right: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																				return drawVecIcon(gtx, iconSparkles, 11, p.StatusInfoText)
																			})
																		}),
																		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																			return drawLabel(gtx, th, "助手", 11, font.SemiBold, p.StatusInfoText)
																		}),
																	)
																})
															}),
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																if u.renderMarkdown {
																	return drawMarkdown(gtx, th, p, u.mdCache, u.codeScrollLists, s.GlobalID, t.TurnIndex, "a", t.AssistantText, p.TextPrimary, u.codeCopyBtns, func(code string) {
																		u.copyText(gtx, app, code, "已复制代码块")
																	})
																}
																return drawBodyLabel(gtx, th, t.AssistantText, 13, font.Normal, p.TextPrimary, 1.48, 0)
															}),
														)
													})
												}))
											}

											if len(t.ToolSummary) > 0 {
												expBtn := u.getBtn(u.toolExpandBtns, toolKey)
												if expBtn.Clicked(gtx) {
													u.toolExpanded[toolKey] = !u.toolExpanded[toolKey]
												}
												expanded := u.toolExpanded[toolKey]
												chev := iconChevronRight
												if expanded {
													chev = iconChevronDown
												}
												parts = append(parts, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Top: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														var tcChildren []layout.FlexChild
														tcChildren = append(tcChildren, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															gtx.Constraints.Min.X = 0
															return expBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																if expBtn.Hovered() {
																	pointer.CursorPointer.Add(gtx.Ops)
																}
																bg := p.FillSecondary
																if expBtn.Hovered() {
																	bg = p.FillSecondaryHov
																}
																return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 999, func(gtx layout.Context) layout.Dimensions {
																	return layout.Inset{Left: 8, Right: 10, Top: 4, Bottom: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
																			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																				return layout.Inset{Right: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																					return drawVecIcon(gtx, chev, 9, p.TextSecondary)
																				})
																			}),
																			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																				return layout.Inset{Right: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																					return drawVecIcon(gtx, iconWrench, 10.5, p.TextSecondary)
																				})
																			}),
																			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																				return drawLabel(gtx, th, fmt.Sprintf("工具调用摘要（%d 项）", len(t.ToolSummary)), 11, font.Medium, p.TextSecondary)
																			}),
																		)
																	})
																})
															})
														}))
														if expanded {
															for ri, item := range t.ToolSummary {
																item := item
																topGap := unit.Dp(3)
																if ri == 0 {
																	topGap = unit.Dp(6)
																}
																tcChildren = append(tcChildren, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																	return layout.Inset{Top: topGap}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																		return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 6, func(gtx layout.Context) layout.Dimensions {
																			return layout.Inset{Left: 8, Right: 8, Top: 4, Bottom: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																				return drawMonoLabel(gtx, th, item, 10.5, font.Normal, p.TextSecondary)
																			})
																		})
																	})
																}))
															}
														}
														return layout.Flex{Axis: layout.Vertical}.Layout(gtx, tcChildren...)
													})
												}))
											}

											return layout.Flex{Axis: layout.Vertical}.Layout(gtx, parts...)
										})
									})
								})
							})
						}),
					)
				}),
			)
		}),
	)
}

// MARK: - Authorized Masters Page

func (u *uiWidgets) layoutMasters(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	masters := app.Masters()
	if u.revokeAllBtn.Clicked(gtx) {
		_ = app.RevokeAllMasters()
		app.ShowToast("已吊销全部授权主机")
	}
	if u.emptyPairBtn.Clicked(gtx) {
		u.page = pageOverview
		if c, _, err := app.GeneratePairingTicket(); err == nil {
			app.ShowToast("已生成配对码 " + c)
		}
	}
	for _, m := range masters {
		if u.getBtn(u.revokeBtns, m.MasterID).Clicked(gtx) {
			_ = app.RevokeMaster(m.MasterID)
			app.ShowToast("已吊销主机 " + m.MasterName)
		}
		if u.getBtn(u.copyFPBtns, m.MasterID).Clicked(gtx) {
			u.copyText(gtx, app, m.Fingerprint, "已复制公钥指纹")
		}
	}

	return layout.Inset{Left: 24, Right: 24, Top: 22, Bottom: 24}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return drawCenteredMaxWidth(gtx, 780, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Bottom: 20}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawBodyLabel(gtx, th, "已授权主机", 20, font.SemiBold, p.TextPrimary, 1.25, 1)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "仅列表内的主控端可通过 Ed25519 签名拉取本机会话", 12, font.Normal, p.TextSecondary)
										})
									}),
								)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								if len(masters) == 0 {
									return layout.Dimensions{}
								}
								return drawPillButton(gtx, th, p, &u.revokeAllBtn, "吊销全部", roleDestructive, true)
							}),
						)
					})
				}),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
						if len(masters) == 0 {
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical, Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, 12, func(gtx layout.Context) layout.Dimensions {
											return layout.UniformInset(14).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawVecIcon(gtx, iconShield, 22, p.TextTertiary)
											})
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: 12, Bottom: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "暂无已授权主机", 14, font.SemiBold, p.TextPrimary)
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "在其他主控端开启「服务发现」并完成配对码验证后，授权主控会显示在此处", 12, font.Normal, p.TextSecondary)
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawIconPillButton(gtx, th, p, &u.emptyPairBtn, iconKey, "前往生成配对码", rolePrimary, false)
									}),
								)
							})
						}
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: 16, Right: 16, Top: 11, Bottom: 11}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, fmt.Sprintf("授权列表（%d 台）", len(masters)), 13, font.SemiBold, p.TextPrimary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawBadgePillMono(gtx, th, p, "authorized_masters.json · 0600", p.StatusSafeFill, p.StatusSafeText, true)
										}),
									)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return drawScrollList(gtx, th, p, &u.mastersList, len(masters), func(gtx layout.Context, i int) layout.Dimensions {
									m := masters[i]
									ts := time.UnixMilli(m.PairedAtMs).Format("2006-01-02 15:04")
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Left: 16, Right: 16, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														boxSz := gtx.Dp(34)
														return layout.Inset{Right: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															gtx.Constraints.Min = image.Pt(boxSz, boxSz)
															gtx.Constraints.Max = image.Pt(boxSz, boxSz)
															return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
																return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																	return drawVecIcon(gtx, iconShield, 15, p.TextPrimary)
																})
															})
														})
													}),
													layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
														return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																			return drawSingleLineLabel(gtx, th, m.MasterName, 13, font.SemiBold, p.TextPrimary)
																		})
																	}),
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return drawBadgePill(gtx, th, p, "Ed25519", p.StatusSafeFill, p.StatusSafeText)
																	}),
																)
															}),
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																	return drawSingleLineMono(gtx, th, fmt.Sprintf("%s  ·  %s", formatGroupedFP(m.Fingerprint), ts), 10.5, font.Normal, p.TextSecondary)
																})
															}),
														)
													}),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return layout.Inset{Left: 8, Right: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawIconPillButton(gtx, th, p, u.getBtn(u.copyFPBtns, m.MasterID), iconCopy, "复制指纹", roleQuiet, true)
														})
													}),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawPillButton(gtx, th, p, u.getBtn(u.revokeBtns, m.MasterID), "吊销权限", roleQuietDestructive, true)
													}),
												)
											})
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											if i == len(masters)-1 {
												return layout.Dimensions{}
											}
											return drawInsetDivider(gtx, p, 16)
										}),
									)
								})
							}),
						)
					})
				}),
			)
		})
	})
}

// MARK: - Full Settings Page

func (u *uiWidgets) settingsRow(gtx layout.Context, th *material.Theme, p Palette, title, sub string, control layout.Widget) layout.Dimensions {
	minH := gtx.Dp(48)
	gtx.Constraints.Min.Y = 0
	dims := layout.Inset{Left: 16, Right: 16, Top: 10, Bottom: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawLabel(gtx, th, title, 13, font.Medium, p.TextPrimary)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if sub == "" {
							return layout.Dimensions{}
						}
						return layout.Inset{Top: 2}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawBodyLabel(gtx, th, sub, 11.5, font.Normal, p.TextSecondary, 1.35, 0)
						})
					}),
				)
			}),
			layout.Rigid(layout.Spacer{Width: 16}.Layout),
			layout.Rigid(control),
		)
	})
	if dims.Size.Y < minH {
		dims.Size.Y = minH
	}
	return dims
}

func (u *uiWidgets) layoutSettings(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	cfg := app.Config()
	snap := app.HubStatus()
	autoStartOn := snap.AutoStart
	isMaster := cfg.IsMaster()

	nameSubmit := editorSubmitted(gtx, &u.nodeNameEd)
	portSubmit := editorSubmitted(gtx, &u.portEd)
	gwPortSubmit := editorSubmitted(gtx, &u.gwPortEd)
	hostSubmit := editorSubmitted(gtx, &u.hostOverrideEd)
	customDirSubmit := editorSubmitted(gtx, &u.newCustomDirEd)
	exclPathSubmit := editorSubmitted(gtx, &u.newExclPathEd)

	// Role & Master settings events
	roles := []string{config.RoleNode, config.RoleMaster, config.RoleMultiMaster}
	roleLabels := []string{"Node", "Master", "多 Master"}
	settingsRoleBtnsPtr := []*widget.Clickable{&u.settingsRoleBtns[0], &u.settingsRoleBtns[1], &u.settingsRoleBtns[2]}
	for i, r := range roles {
		if u.settingsRoleBtns[i].Clicked(gtx) && cfg.RoleMode != r {
			r := r
			if err := app.SetRoleMode(r); err != nil {
				app.ShowToast("切换角色失败: " + err.Error())
			} else {
				lbl, _, _ := roleBadgeInfo(r, p)
				app.ShowToast("已切换至 " + lbl + " 模式")
			}
		}
	}

	syncModes := []string{config.SyncIncrementalMirror, config.SyncLiveQueryOnly}
	syncModeLabels := []string{"增量镜像", "仅实时查询"}
	syncModeBtnsPtr := []*widget.Clickable{&u.syncModeBtns[0], &u.syncModeBtns[1]}
	activeSyncIdx := 0
	if cfg.SyncMode == config.SyncLiveQueryOnly {
		activeSyncIdx = 1
	}
	for i, sm := range syncModes {
		if u.syncModeBtns[i].Clicked(gtx) && cfg.SyncMode != sm {
			sm := sm
			if err := app.SetSyncMode(sm); err != nil {
				app.ShowToast("切换同步模式失败: " + err.Error())
			} else {
				app.ShowToast("已切换同步模式为 " + syncModeLabels[i])
			}
		}
	}

	if u.relaySwitchBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.RelayRemoteSessions = !c.RelayRemoteSessions })
		app.ShowToast("已更新多 Master 会话中继策略")
	}

	autoSyncVals := []int{0, 5, 15, 30, 60}
	autoSyncLabels := []string{"关闭", "5m", "15m", "30m", "60m"}
	autoSyncBtnsPtr := []*widget.Clickable{
		&u.autoSyncBtns[0], &u.autoSyncBtns[1], &u.autoSyncBtns[2], &u.autoSyncBtns[3], &u.autoSyncBtns[4],
	}
	activeAutoSyncIdx := 2
	for i, mins := range autoSyncVals {
		if u.autoSyncBtns[i].Clicked(gtx) && cfg.AutoSyncIntervalMinutes != mins {
			mins := mins
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.AutoSyncIntervalMinutes = mins })
			if mins == 0 {
				app.ShowToast("已关闭后台定时同步")
			} else {
				app.ShowToast(fmt.Sprintf("自动同步间隔已设为 %d 分钟", mins))
			}
		}
		if cfg.AutoSyncIntervalMinutes == mins {
			activeAutoSyncIdx = i
		}
	}

	if u.gwEnabledBtn.Clicked(gtx) {
		if err := app.UpdateConfig(func(c *config.NodeConfig) { c.GatewayEnabled = !c.GatewayEnabled }); err != nil {
			app.ShowToast("网关配置失败: " + err.Error())
		} else {
			app.ShowToast("已更新本机网关开关")
		}
	}
	if u.saveGWPortBtn.Clicked(gtx) || gwPortSubmit {
		if n, err := strconv.Atoi(strings.TrimSpace(u.gwPortEd.Text())); err == nil && n >= 1024 && n <= 65535 {
			if err := app.UpdateConfig(func(c *config.NodeConfig) { c.GatewayPort = n }); err != nil {
				app.ShowToast("网关端口应用失败: " + err.Error())
			} else {
				app.ShowToast(fmt.Sprintf("本机网关端口已更新为 %d", n))
			}
		} else {
			app.ShowToast("端口范围需在 1024–65535 之间")
		}
	}
	if u.settingsCLISkillBtn.Clicked(gtx) {
		u.triggerInstallCLISkill(app)
	}

	// Existing settings events
	if u.saveNameBtn.Clicked(gtx) || nameSubmit {
		val := strings.TrimSpace(u.nodeNameEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.NodeName = val })
		app.ShowToast("已保存节点名称")
	}
	if u.savePortBtn.Clicked(gtx) || portSubmit {
		if n, err := strconv.Atoi(strings.TrimSpace(u.portEd.Text())); err == nil && n >= 1024 && n <= 65535 {
			if err := app.UpdateConfig(func(c *config.NodeConfig) { c.Port = n }); err == nil {
				app.ShowToast(fmt.Sprintf("监听端口已更新为 %d", n))
			}
		} else {
			app.ShowToast("端口范围需在 1024–65535 之间")
		}
	}
	if u.refreshIfacesBtn.Clicked(gtx) {
		app.RefreshNetworkInterfaces()
		app.ShowToast("已刷新本机网卡列表")
	}
	if u.copyFlClashPortBtn.Clicked(gtx) && snap.FlClashInbound != nil && snap.FlClashInbound.Port > 0 {
		u.copyText(gtx, app, strconv.Itoa(snap.FlClashInbound.Port), fmt.Sprintf("已复制端口 %d", snap.FlClashInbound.Port))
	}
	if u.recheckFlClashBtn.Clicked(gtx) {
		app.RefreshNetworkInterfaces()
		freshSnap := app.HubStatus()
		if freshSnap.FlClashInbound != nil && freshSnap.FlClashInbound.Detected {
			if freshSnap.FlClashInbound.TCPAllowed {
				app.ShowToast(fmt.Sprintf("检测通过：FlClash 已放行 TCP %d", freshSnap.FlClashInbound.Port))
			} else {
				app.ShowToast(fmt.Sprintf("FlClash 仍未放行 TCP %d，请确认已在 FlClash 中保存", freshSnap.FlClashInbound.Port))
			}
		} else {
			app.ShowToast("已刷新网卡与入站状态")
		}
	}
	ifaces := app.NetworkInterfaces()
	if u.getBtn(u.ifaceBtns, "auto").Clicked(gtx) && cfg.BindInterface != "" {
		if err := app.UpdateConfig(func(c *config.NodeConfig) { c.BindInterface = "" }); err != nil {
			app.ShowToast("切换网卡失败: " + err.Error())
		} else {
			app.ShowToast("已切换为自动监听全部网卡 (0.0.0.0)")
		}
	}
	for _, info := range ifaces {
		info := info
		if u.getBtn(u.ifaceBtns, "iface:"+info.Name).Clicked(gtx) && !strings.EqualFold(cfg.BindInterface, info.Name) {
			if err := app.UpdateConfig(func(c *config.NodeConfig) { c.BindInterface = info.Name }); err != nil {
				app.ShowToast("绑定网卡失败: " + err.Error())
			} else if info.IPv4 != "" && !info.IsLinkLocal {
				app.ShowToast(fmt.Sprintf("已绑定网卡 %s (%s)", info.Name, info.IPv4))
			} else {
				app.ShowToast("已绑定网卡 " + info.Name)
			}
		}
	}
	if u.saveHostBtn.Clicked(gtx) || hostSubmit {
		val := strings.TrimSpace(u.hostOverrideEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.HostOverride = val })
		app.ShowToast("已保存配对地址覆盖")
	}
	if u.autoStartBtn.Clicked(gtx) {
		if err := app.ToggleAutoStart(!autoStartOn); err != nil {
			app.ShowToast("自启配置失败: " + err.Error())
		} else if !autoStartOn {
			app.ShowToast("已开启开机自启动")
		} else {
			app.ShowToast("已关闭开机自启动")
		}
	}
	if u.autoServeBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.AutoStartServer = !c.AutoStartServer })
		app.ShowToast("已保存启动服务设置")
	}
	if u.minimizeTrayBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.MinimizeToTray = !c.MinimizeToTray })
		app.ShowToast("已保存托盘行为设置")
	}
	if u.allowLANBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.AllowLAN = !c.AllowLAN })
		app.ShowToast("已实时更新局域网访问策略")
	}
	if u.dedupBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.DedupEnabled = !c.DedupEnabled })
		app.ScanAsync(true)
		app.ShowToast("已更新去重设置并重新扫描")
	}
	if u.redactBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.RedactSecrets = !c.RedactSecrets })
		app.ScanAsync(true)
		app.ShowToast("已更新脱敏设置并重新扫描")
	}
	themes := []string{"system", "light", "dark"}
	activeThemeIdx := 0
	for i, tm := range themes {
		if u.themeBtns[i].Clicked(gtx) {
			tm := tm
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Theme = tm })
		}
		if cfg.Theme == tm {
			activeThemeIdx = i
		}
	}
	ttls := []int{180, 300, 600}
	activeTTLIdx := 1
	for i, sec := range ttls {
		if u.ttlBtns[i].Clicked(gtx) {
			sec := sec
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.PairTTLSeconds = sec })
			app.ShowToast("已更新配对有效期")
		}
		if cfg.PairTTLSeconds == sec {
			activeTTLIdx = i
		}
	}
	if u.openDataDirBtn.Clicked(gtx) {
		_ = app.OpenDataDir()
	}
	if u.rebuildCacheBtn.Clicked(gtx) {
		app.ScanAsync(true)
		app.ShowToast("已清空扫描缓存并重建索引")
	}
	if u.addCustomDirBtn.Clicked(gtx) || customDirSubmit {
		dir := strings.TrimSpace(u.newCustomDirEd.Text())
		if dir != "" {
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.CustomDirs = append(c.CustomDirs, dir) })
			u.newCustomDirEd.SetText("")
			app.ScanAsync(true)
			app.ShowToast("已添加自定义目录")
		}
	}
	for _, d := range cfg.CustomDirs {
		if u.getBtn(u.rmCustomBtns, d).Clicked(gtx) {
			target := d
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				var keep []string
				for _, x := range c.CustomDirs {
					if x != target {
						keep = append(keep, x)
					}
				}
				c.CustomDirs = keep
			})
			app.ScanAsync(true)
		}
	}
	if u.addExclPathBtn.Clicked(gtx) || exclPathSubmit {
		dir := strings.TrimSpace(u.newExclPathEd.Text())
		if dir != "" {
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.ExcludedPaths = append(c.ExcludedPaths, dir) })
			u.newExclPathEd.SetText("")
			app.ScanAsync(true)
			app.ShowToast("已添加排除路径")
		}
	}
	for _, d := range cfg.ExcludedPaths {
		if u.getBtn(u.rmExclBtns, d).Clicked(gtx) {
			target := d
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				var keep []string
				for _, x := range c.ExcludedPaths {
					if x != target {
						keep = append(keep, x)
					}
				}
				c.ExcludedPaths = keep
			})
			app.ScanAsync(true)
		}
	}

	toolStats := app.ToolStats()
	for _, ts := range toolStats {
		if u.getBtn(u.toolCheckBtns, ts.ID).Clicked(gtx) {
			tid := ts.ID
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				var out []string
				found := false
				for _, existing := range c.EnabledTools {
					if existing == tid {
						found = true
						continue
					}
					out = append(out, existing)
				}
				if !found {
					out = append(out, tid)
				}
				c.EnabledTools = out
			})
			app.ScanAsync(true)
		}
	}

	themeBtnsPtr := []*widget.Clickable{&u.themeBtns[0], &u.themeBtns[1], &u.themeBtns[2]}
	ttlBtnsPtr := []*widget.Clickable{&u.ttlBtns[0], &u.ttlBtns[1], &u.ttlBtns[2]}

	sections := []layout.Widget{
		// Header
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 20}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, "设置", 20, font.SemiBold, p.TextPrimary, 1.25, 1)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "所有配置自动保存至 config.json（0600 权限），支持热生效", 12, font.Normal, p.TextSecondary)
								})
							}),
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconPillButton(gtx, th, p, &u.openDataDirBtn, iconFolder, "打开数据目录", roleSecondary, true)
					}),
				)
			})
		},
		// Card 1: Role, Sync, Gateway & CLI/Skill
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					var rows []layout.FlexChild
					rows = append(rows,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 11, Bottom: 11}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "角色模式与主控网关", 13, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawMonoLabel(gtx, th, "hub.sqlite · FTS5", 10.5, font.Normal, p.TextTertiary)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "节点角色模式", "切换被动节点、纯主控或多 Master 双向互通", func(gtx layout.Context) layout.Dimensions {
								return drawSegmentedControl(gtx, th, p, settingsRoleBtnsPtr, roleLabels, roleIndex(cfg.RoleMode))
							})
						}),
					)

					if isMaster {
						rows = append(rows,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return u.settingsRow(gtx, th, p, "远端同步模式", "增量镜像写入本地 SQLite 支持离线全文检索；实时查询按需拉取", func(gtx layout.Context) layout.Dimensions {
									return drawSegmentedControl(gtx, th, p, syncModeBtnsPtr, syncModeLabels, activeSyncIdx)
								})
							}),
						)
						if cfg.RoleMode == config.RoleMultiMaster {
							rows = append(rows,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return u.settingsRow(gtx, th, p, "转发已镜像远端会话（多 Master 中继）", "向其他 Master 转发本机已同步的第三方节点会话，内置来源防环路", func(gtx layout.Context) layout.Dimensions {
										return drawSwitch(gtx, p, &u.relaySwitchBtn, cfg.RelayRemoteSessions)
									})
								}),
							)
						}
						rows = append(rows,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return u.settingsRow(gtx, th, p, "后台自动同步间隔", "定时增量拉取已启用的远端节点会话", func(gtx layout.Context) layout.Dimensions {
									return drawSegmentedControl(gtx, th, p, autoSyncBtnsPtr, autoSyncLabels, activeAutoSyncIdx)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return u.settingsRow(gtx, th, p, "启用本机 HTTP 网关 (127.0.0.1)", "供 prism-sessions CLI 与 AI Agent Skill 零冷启动检索", func(gtx layout.Context) layout.Dimensions {
									return drawSwitch(gtx, p, &u.gwEnabledBtn, cfg.GatewayEnabled)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return u.settingsRow(gtx, th, p, "本机网关端口", "仅监听 127.0.0.1 回环，默认 11436", func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											gtx.Constraints.Min.X = gtx.Dp(88)
											gtx.Constraints.Max.X = gtx.Dp(88)
											return drawMonoTextInput(gtx, th, p, &u.gwPortEd, "11436")
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &u.saveGWPortBtn, "应用", roleSecondary, true)
										}),
									)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								cliState := "未安装"
								if snap.CLIInstalled && snap.SkillInstalled {
									cliState = "CLI 与 Skill 已安装"
								} else if snap.CLIInstalled {
									cliState = "CLI 已安装 · Skill 未安装"
								} else if snap.SkillInstalled {
									cliState = "Skill 已安装 · CLI 未安装"
								}
								btnTxt := "安装 / 重装"
								if u.isInstallingCLI() {
									btnTxt = "安装中…"
								}
								return u.settingsRow(gtx, th, p, "prism-sessions CLI 与 ai-session-digest Skill", "当前状态: "+cliState, func(gtx layout.Context) layout.Dimensions {
									return drawIconPillButton(gtx, th, p, &u.settingsCLISkillBtn, iconDownload, btnTxt, roleSecondary, true)
								})
							}),
						)
					}

					return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
				})
			})
		},
		// Card 2: General & Tray
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 11, Bottom: 11}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "通用与托盘行为", 13, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawMonoLabel(gtx, th, "config.json · 0600", 10.5, font.Normal, p.TextTertiary)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "节点显示名称", "在各设备工作台与服务发现列表中展示", func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.X = gtx.Dp(176)
										gtx.Constraints.Max.X = gtx.Dp(176)
										return drawTextInput(gtx, th, p, &u.nodeNameEd, "WORKSTATION-PC")
									}),
									layout.Rigid(layout.Spacer{Width: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &u.saveNameBtn, "保存", roleSecondary, true)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "开机自启动", "注册登录时自动以托盘模式启动（--minimized）", func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &u.autoStartBtn, autoStartOn)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "启动时自动开启节点服务", "在 Node / 多 Master 模式下启动时自动监听端口与发现信标", func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &u.autoServeBtn, cfg.AutoStartServer)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "关闭窗口时最小化到托盘", "关闭窗口后立即释放窗口资源，保持后台同步运行", func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &u.minimizeTrayBtn, cfg.MinimizeToTray)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "外观主题", "Warm Graphite 浅色 / 深色 / 跟随系统", func(gtx layout.Context) layout.Dimensions {
								return drawSegmentedControl(gtx, th, p, themeBtnsPtr, []string{"跟随系统", "浅色", "深色"}, activeThemeIdx)
							})
						}),
					)
				})
			})
		},
		// Card 3: Network & Security
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 11, Bottom: 11}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "节点网络与配对安全", 13, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawMonoLabel(gtx, th, "UDP :37226 信标", 10.5, font.Normal, p.TextTertiary)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "节点监听端口 (Worker)", "默认 37225（应用后自动重启监听）", func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.X = gtx.Dp(88)
										gtx.Constraints.Max.X = gtx.Dp(88)
										return drawMonoTextInput(gtx, th, p, &u.portEd, "37225")
									}),
									layout.Rigid(layout.Spacer{Width: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &u.savePortBtn, "应用", roleSecondary, true)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.bindInterfaceSection(gtx, th, p, cfg, ifaces, snap.FlClashInbound)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "允许局域网 (RFC1918) 访问", "关闭时仅放行本机回环与 Tailscale 网段", func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &u.allowLANBtn, cfg.AllowLAN)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "配对地址覆盖（可选）", "留空自动检测 Tailscale 100.64.x.x", func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.X = gtx.Dp(176)
										gtx.Constraints.Max.X = gtx.Dp(176)
										return drawMonoTextInput(gtx, th, p, &u.hostOverrideEd, "100.x.y.z")
									}),
									layout.Rigid(layout.Spacer{Width: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &u.saveHostBtn, "保存", roleSecondary, true)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "配对码有效期", "单次有效，连续错 5 次自动作废", func(gtx layout.Context) layout.Dimensions {
								return drawSegmentedControl(gtx, th, p, ttlBtnsPtr, []string{"3 分钟", "5 分钟", "10 分钟"}, activeTTLIdx)
							})
						}),
					)
				})
			})
		},
		// Card 4: Ingestion & Privacy
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 16, Right: 12, Top: 10, Bottom: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "采集与隐私脱敏", 13, font.SemiBold, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawIconPillButton(gtx, th, p, &u.rebuildCacheBtn, iconRefresh, "清空缓存并重建", roleQuiet, true)
								}),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.settingsRow(gtx, th, p, "编排器会话自动去重", "自动合并 T3 Code / Alma 与底层 Codex / Claude", func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &u.dedupBtn, cfg.DedupEnabled)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.settingsRow(gtx, th, p, "自动脱敏 API Key 与私钥", "遮蔽 sk-、ghp_、AIza、Bearer Token 与 PEM 私钥", func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &u.redactBtn, cfg.RedactSecrets)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 16, Right: 16, Top: 13, Bottom: 13}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							var rows []layout.FlexChild
							rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Bottom: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "已启用的 AI 编程工具", 12, font.Medium, p.TextSecondary)
								})
							}))
							cols := 3
							for i := 0; i < len(toolStats); i += cols {
								end := i + cols
								if end > len(toolStats) {
									end = len(toolStats)
								}
								chunk := toolStats[i:end]
								bottomPad := unit.Dp(8)
								if end >= len(toolStats) {
									bottomPad = 0
								}
								rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									var cells []layout.FlexChild
									for j := 0; j < cols; j++ {
										if j > 0 {
											cells = append(cells, layout.Rigid(layout.Spacer{Width: 8}.Layout))
										}
										if j < len(chunk) {
											ts := chunk[j]
											cntText := ""
											if ts.Count > 0 {
												cntText = strconv.Itoa(ts.Count)
											}
											cells = append(cells, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
												return drawCheckboxTile(gtx, th, p, u.getBtn(u.toolCheckBtns, ts.ID), ts.Name, cntText, ts.Enabled)
											}))
										} else {
											cells = append(cells, layout.Flexed(1, drawFlexSpacer))
										}
									}
									return layout.Inset{Bottom: bottomPad}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Axis: layout.Horizontal}.Layout(gtx, cells...)
									})
								}))
							}
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.pathListSection(gtx, th, p, "自定义日志目录（Aider 等）", &u.newCustomDirEd, "输入绝对目录路径…", &u.addCustomDirBtn, cfg.CustomDirs, u.rmCustomBtns)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawInsetDivider(gtx, p, 16) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.pathListSection(gtx, th, p, "排除路径前缀", &u.newExclPathEd, "例如 D:\\Private", &u.addExclPathBtn, cfg.ExcludedPaths, u.rmExclBtns)
					}),
				)
			})
		},
	}

	return drawScrollList(gtx, th, p, &u.settingsList, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
		return layout.Inset{Left: 24, Right: 24, Top: func() unit.Dp {
			if i == 0 {
				return 22
			}
			return 0
		}(), Bottom: func() unit.Dp {
			if i == len(sections)-1 {
				return 28
			}
			return 0
		}()}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return drawCenteredMaxWidth(gtx, 760, sections[i])
		})
	})
}

func drawRadioIndicator(gtx layout.Context, p Palette, selected bool) layout.Dimensions {
	d := gtx.Dp(16)
	sz := image.Pt(d, d)
	if selected {
		dotD := unit.Dp(6)
		return layout.Stack{Alignment: layout.Center}.Layout(gtx,
			layout.Stacked(func(gtx layout.Context) layout.Dimensions {
				fillRoundedRect(gtx, sz, 8, p.ActionPrimary)
				return layout.Dimensions{Size: sz}
			}),
			layout.Stacked(func(gtx layout.Context) layout.Dimensions {
				return drawDot(gtx, dotD, p.OnActionPrimary)
			}),
		)
	}
	fillRoundedRect(gtx, sz, 8, p.SurfaceCard)
	strokeRoundedRect(gtx, sz, 8, p.BorderStrong, 1.0)
	return layout.Dimensions{Size: sz}
}

func (u *uiWidgets) bindInterfaceOptionRow(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, selected bool, title, badgeText string, badgeBg, badgeFg color.NRGBA, badgeMono bool, rightText string, rightMono bool) layout.Dimensions {
	minH := gtx.Dp(40)
	gtx.Constraints.Min.Y = 0
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		bg := p.SurfaceBase
		border := p.BorderSubtle
		titleWt := font.Medium
		rightCol := p.TextTertiary
		if selected {
			bg = p.FillSecondary
			border = p.BorderStrong
			titleWt = font.SemiBold
			rightCol = p.TextPrimary
		} else if btn.Hovered() {
			bg = p.SurfaceCardHover
		}
		return drawSurfaceBoxStroke(gtx, bg, border, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
			gtx.Constraints.Min.Y = minH
			return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min = image.Point{}
				return layout.Inset{Left: 12, Right: 12, Top: 8, Bottom: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Right: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawRadioIndicator(gtx, p, selected)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, title, 12.5, titleWt, p.TextPrimary)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if badgeText == "" {
								return layout.Dimensions{}
							}
							return layout.Inset{Left: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawBadgePillMono(gtx, th, p, badgeText, badgeBg, badgeFg, badgeMono)
							})
						}),
						layout.Flexed(1, drawFlexSpacer),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if rightText == "" {
								return layout.Dimensions{}
							}
							return layout.Inset{Left: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								if rightMono {
									return drawSingleLineMono(gtx, th, rightText, 11, font.Normal, rightCol)
								}
								return drawSingleLineLabel(gtx, th, rightText, 11, font.Normal, p.TextTertiary)
							})
						}),
					)
				})
			})
		})
	})
}

func formatFlClashPortList(ports []int) string {
	if len(ports) == 0 {
		return "无"
	}
	parts := make([]string, len(ports))
	for i, port := range ports {
		parts[i] = strconv.Itoa(port)
	}
	return strings.Join(parts, ", ")
}

func (u *uiWidgets) bindInterfaceSection(gtx layout.Context, th *material.Theme, p Palette, cfg config.NodeConfig, ifaces []protocol.NetworkInterfaceInfo, flClash *protocol.FlClashInboundStatus) layout.Dimensions {
	foundConfigured := cfg.BindInterface == ""
	var selectedInfo *protocol.NetworkInterfaceInfo
	for i := range ifaces {
		if strings.EqualFold(ifaces[i].Name, cfg.BindInterface) {
			foundConfigured = true
			selectedInfo = &ifaces[i]
			break
		}
	}
	showLANHint := cfg.BindInterface != "" && !cfg.AllowLAN && selectedInfo != nil && !selectedInfo.IsLinkLocal && protocol.IsLANIPv4(selectedInfo.IPv4)
	showFlClashHint := flClash != nil && flClash.Detected

	return layout.Inset{Left: 16, Right: 16, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		var rows []layout.FlexChild
		rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "绑定网卡", 13, font.Medium, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: 2}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBodyLabel(gtx, th, "指定监听与配对使用的网卡（支持在多张 Tailscale / 局域网网卡间手动选择）", 11.5, font.Normal, p.TextSecondary, 1.35, 0)
								})
							}),
						)
					}),
					layout.Rigid(layout.Spacer{Width: 12}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconPillButton(gtx, th, p, &u.refreshIfacesBtn, iconRefresh, "刷新网卡", roleQuiet, true)
					}),
				)
			})
		}))

		rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return u.bindInterfaceOptionRow(gtx, th, p, u.getBtn(u.ifaceBtns, "auto"), cfg.BindInterface == "", "自动（全部网卡）", "0.0.0.0", p.StatusNeutralFill, p.StatusNeutralText, true, "优先 Tailscale", false)
			})
		}))

		for idx, info := range ifaces {
			info := info
			badgeText, badgeBg, badgeFg := "其他", p.StatusNeutralFill, p.StatusNeutralText
			switch {
			case info.IsTailscale && info.IsUp && !info.IsLinkLocal:
				badgeText, badgeBg, badgeFg = "Tailscale", p.StatusSafeFill, p.StatusSafeText
			case info.IsTailscale:
				badgeText, badgeBg, badgeFg = "Tailscale · 未连接", p.StatusCheckFill, p.StatusCheckText
			case info.Kind == "lan":
				badgeText, badgeBg, badgeFg = "局域网", p.StatusInfoFill, p.StatusInfoText
			case info.Kind == "vpn":
				badgeText, badgeBg, badgeFg = "VPN", p.StatusNeutralFill, p.StatusNeutralText
			}
			bottomGap := unit.Dp(6)
			if idx == len(ifaces)-1 && foundConfigured && !showLANHint && !showFlClashHint {
				bottomGap = 0
			}
			rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Bottom: bottomGap}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return u.bindInterfaceOptionRow(gtx, th, p, u.getBtn(u.ifaceBtns, "iface:"+info.Name), strings.EqualFold(cfg.BindInterface, info.Name), info.TitleLabel(), badgeText, badgeBg, badgeFg, false, info.IPv4, true)
				})
			}))
		}

		if !foundConfigured {
			bottomGap := unit.Dp(0)
			if showLANHint || showFlClashHint {
				bottomGap = 8
			}
			rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Bottom: bottomGap}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return u.bindInterfaceOptionRow(gtx, th, p, u.getBtn(u.ifaceBtns, "iface:"+cfg.BindInterface), true, cfg.BindInterface, "当前离线", p.StatusCheckFill, p.StatusCheckText, false, "未检测到", false)
				})
			}))
		}

		if showLANHint {
			rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Top: 2}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawSurfaceBoxStroke(gtx, p.StatusCheckFill, withAlpha(p.StatusCheckText, 0x38), 0.5, 8, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 10, Right: 10, Top: 7, Bottom: 7}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawBodyLabel(gtx, th, "当前绑定了局域网网卡，如需同网段设备连接请开启下方「允许局域网 (RFC1918) 访问」。", 11, font.Medium, p.StatusCheckText, 1.35, 0)
						})
					})
				})
			}))
		}

		if showFlClashHint {
			topGap := unit.Dp(2)
			if showLANHint {
				topGap = 6
			}
			tailnet := strings.TrimSpace(flClash.TailnetID)
			if tailnet == "" {
				tailnet = "default"
			}
			if !flClash.TCPAllowed {
				var msg string
				if flClash.ParseErr != "" {
					msg = fmt.Sprintf("检测到当前 Tailscale 由 FlClash 用户态内核提供，但无法解析 accepted.json，请确认账号「%s」的入站端口 → TCP 已包含 %d。", tailnet, flClash.Port)
				} else {
					msg = fmt.Sprintf("当前 Tailscale 由 FlClash 用户态内核提供，账号「%s」尚未放行 TCP 端口 %d（当前已放行：%s）。请在 FlClash → Tailscale → %s → 入站端口 → TCP 中填入 %d 并保存。", tailnet, flClash.Port, formatFlClashPortList(flClash.AllowedTCP), tailnet, flClash.Port)
				}
				rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Top: topGap}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSurfaceBoxStroke(gtx, p.StatusCheckFill, withAlpha(p.StatusCheckText, 0x38), 0.5, 8, func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 10, Right: 10, Top: 8, Bottom: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawBodyLabel(gtx, th, msg, 11, font.Medium, p.StatusCheckText, 1.35, 0)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawIconPillButton(gtx, th, p, &u.copyFlClashPortBtn, iconCopy, fmt.Sprintf("复制端口 %d", flClash.Port), roleSecondary, true)
												}),
												layout.Rigid(layout.Spacer{Width: 8}.Layout),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawIconPillButton(gtx, th, p, &u.recheckFlClashBtn, iconRefresh, "重新检测", roleQuiet, true)
												}),
											)
										})
									}),
								)
							})
						})
					})
				}))
			} else {
				msg := fmt.Sprintf("FlClash 入站已放行：账号「%s」的 TCP 入站端口已包含 %d，其他 Tailscale 设备可直接访问本机节点。", tailnet, flClash.Port)
				rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Top: topGap}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSurfaceBoxStroke(gtx, p.StatusSafeFill, withAlpha(p.StatusSafeText, 0x38), 0.5, 8, func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 10, Right: 10, Top: 7, Bottom: 7}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, msg, 11, font.Medium, p.StatusSafeText, 1.35, 0)
							})
						})
					})
				}))
			}
		}

		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
	})
}

func (u *uiWidgets) pathListSection(gtx layout.Context, th *material.Theme, p Palette, title string, ed *widget.Editor, hint string, addBtn *widget.Clickable, items []string, rmBtns map[string]*widget.Clickable) layout.Dimensions {
	return layout.Inset{Left: 16, Right: 16, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		var rows []layout.FlexChild
		rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return drawLabel(gtx, th, title, 12, font.Medium, p.TextSecondary)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						gtx.Constraints.Min.X = gtx.Dp(188)
						gtx.Constraints.Max.X = gtx.Dp(188)
						return drawTextInput(gtx, th, p, ed, hint)
					}),
					layout.Rigid(layout.Spacer{Width: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, addBtn, "添加", roleSecondary, true)
					}),
				)
			})
		}))
		if len(items) == 0 {
			rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: 2, Top: 2}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawLabel(gtx, th, "尚未添加路径", 11.5, font.Normal, p.TextTertiary)
				})
			}))
		}
		for _, item := range items {
			item := item
			rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Bottom: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 10, Right: 6, Top: 4, Bottom: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, item, 11, font.Normal, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawIconPillButtonH(gtx, th, p, u.getBtn(rmBtns, item), iconNone, "移除", roleQuietDestructive, true, 24)
								}),
							)
						})
					})
				})
			}))
		}
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
	})
}
