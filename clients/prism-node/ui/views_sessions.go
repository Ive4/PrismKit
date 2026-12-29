// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"

	"gioui.org/font"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/text"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

type sessionsViewState struct {
	searchEd          widget.Editor
	searchClearBtn    widget.Clickable
	projectTriggerBtn widget.Clickable
	nodeFilter        string
	toolFilter        string
	projectFilter     string
	daysFilter        int

	renderDefaultsInit     bool
	lastDefaultRenderMD    bool
	lastDefaultExpandTools bool
	renderMarkdown         bool
	renderModeBtns         [2]widget.Clickable

	sessionList     widget.List
	detailList      widget.List
	filesList       widget.List
	sessionBtns     map[string]*widget.Clickable
	codeCopyBtns    map[string]*widget.Clickable
	codeScrollLists map[string]*widget.List
	toolExpandBtns  map[string]*widget.Clickable
	toolExpanded    map[string]bool
	showAllFilesBtn widget.Clickable
	showAllFiles    bool
	selectedSessID  string

	copyMdBtn      widget.Clickable
	copyHandoffBtn widget.Clickable
	openProjDirBtn widget.Clickable

	filterCache SessionFilterCache
	mdCache     *markdownCache

	// Search debounce (150ms for typing, immediate on submit/clear)
	lastRawSearch   string
	debouncedSearch string
	debounceTimer   *time.Timer

	// Async FTS5 / live_query_only query state
	queryMu       sync.Mutex
	queryKey      string
	queryItems    []store.QueryItem
	queryTotal    int
	queryLoading  bool
	queryErr      string
	querySnippets map[string]string
}

func (s *sessionsViewState) init() {
	s.nodeFilter = "all"
	s.toolFilter = "all"
	s.projectFilter = "all"
	s.renderMarkdown = true
	s.sessionBtns = make(map[string]*widget.Clickable)
	s.codeCopyBtns = make(map[string]*widget.Clickable)
	s.codeScrollLists = make(map[string]*widget.List)
	s.toolExpandBtns = make(map[string]*widget.Clickable)
	s.toolExpanded = make(map[string]bool)
	s.querySnippets = make(map[string]string)
	s.mdCache = newMarkdownCache()
	s.sessionList.Axis = layout.Vertical
	s.detailList.Axis = layout.Vertical
	s.filesList.Axis = layout.Horizontal
	s.searchEd.SingleLine = true
	s.searchEd.Submit = true
}

func (u *uiWidgets) ensureAsyncQuery(app UIController, key string, filter store.QueryFilter) (items []protocol.CanonicalSession, snippets map[string]string, total int, loading bool, qErr string) {
	s := &u.sessions
	s.queryMu.Lock()
	sameKey := s.queryKey == key
	if !sameKey {
		s.queryKey = key
		s.queryLoading = true
		s.queryErr = ""
		s.queryItems = nil
		s.queryTotal = 0
		s.querySnippets = make(map[string]string)
		s.queryMu.Unlock()

		go func(expectedKey string, f store.QueryFilter) {
			res, err := app.QuerySessions(f)
			s.queryMu.Lock()
			if s.queryKey == expectedKey {
				s.queryLoading = false
				if err != nil {
					s.queryErr = err.Error()
					s.queryItems = nil
					s.queryTotal = 0
					s.querySnippets = make(map[string]string)
				} else {
					s.queryErr = ""
					s.queryItems = res.Items
					s.queryTotal = res.TotalMatched
					snips := make(map[string]string, len(res.Items))
					for _, it := range res.Items {
						if it.Snippet != "" {
							snips[it.Session.GlobalID] = it.Snippet
						}
					}
					s.querySnippets = snips
				}
			}
			s.queryMu.Unlock()
			u.requestInvalidate()
		}(key, filter)

		s.queryMu.Lock()
	}
	out := make([]protocol.CanonicalSession, len(s.queryItems))
	for i, it := range s.queryItems {
		out[i] = it.Session
	}
	snips := make(map[string]string, len(s.querySnippets))
	for k, v := range s.querySnippets {
		snips[k] = v
	}
	total = s.queryTotal
	loading = s.queryLoading
	qErr = s.queryErr
	s.queryMu.Unlock()
	return out, snips, total, loading, qErr
}

func (u *uiWidgets) updateDebouncedSearch(gtx layout.Context) string {
	s := &u.sessions
	submitted := uiEditorSubmitted(gtx, &s.searchEd)
	if s.searchClearBtn.Clicked(gtx) {
		s.searchEd.SetText("")
		submitted = true
	}
	raw := strings.TrimSpace(s.searchEd.Text())
	if raw == "" || submitted {
		if s.debounceTimer != nil {
			s.debounceTimer.Stop()
			s.debounceTimer = nil
		}
		s.queryMu.Lock()
		s.lastRawSearch = raw
		s.debouncedSearch = raw
		s.queryMu.Unlock()
		return raw
	}
	s.queryMu.Lock()
	if raw != s.lastRawSearch {
		s.lastRawSearch = raw
		if s.debounceTimer != nil {
			s.debounceTimer.Stop()
		}
		target := raw
		s.debounceTimer = time.AfterFunc(150*time.Millisecond, func() {
			s.queryMu.Lock()
			if s.lastRawSearch == target {
				s.debouncedSearch = target
			}
			s.queryMu.Unlock()
			u.requestInvalidate()
		})
	}
	current := s.debouncedSearch
	s.queryMu.Unlock()
	return current
}

func (u *uiWidgets) layoutSessions(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	cfg := app.Config()
	id := app.Identity()
	s := &u.sessions

	queryText := u.updateDebouncedSearch(gtx)
	if s.projectTriggerBtn.Clicked(gtx) {
		u.openDropdown(dropdownProject)
	}

	useAsyncFTS := queryText != "" || cfg.SyncMode == config.SyncLiveQueryOnly
	var (
		filtered     []protocol.CanonicalSession
		snippets     map[string]string
		totalMatched int
		queryLoading bool
		queryErr     string
	)

	// Build normalized enabled tools set for filtering.
	enabledSet := make(map[string]bool, len(cfg.EnabledTools))
	enabledSorted := make([]string, 0, len(cfg.EnabledTools))
	for _, t := range cfg.EnabledTools {
		k := strings.ToLower(strings.TrimSpace(t))
		if k == "" || enabledSet[k] {
			continue
		}
		enabledSet[k] = true
		enabledSorted = append(enabledSorted, k)
	}
	sort.Strings(enabledSorted)

	if useAsyncFTS {
		ver := app.SessionsVersion()
		var sinceMs int64
		if s.daysFilter > 0 {
			sinceMs = time.Now().UnixMilli() - int64(s.daysFilter)*86_400_000
		}
		nodeID := ""
		switch s.nodeFilter {
		case "", "all":
			nodeID = ""
		case "local":
			nodeID = id.NodeID
		default:
			nodeID = s.nodeFilter
		}
		var tools []string
		if s.toolFilter != "" && !strings.EqualFold(s.toolFilter, "all") {
			tools = []string{strings.ToLower(s.toolFilter)}
		}
		proj := ""
		if s.projectFilter != "" && !strings.EqualFold(s.projectFilter, "all") {
			proj = s.projectFilter
		}
		dayBucket := int64(0)
		if s.daysFilter > 0 {
			dayBucket = time.Now().Unix() / 300
		}
		key := fmt.Sprintf("v=%d|mode=%s|q=%s|n=%s|t=%s|en=%s|p=%s|d=%d|b=%d",
			ver, cfg.SyncMode, queryText, nodeID, s.toolFilter, strings.Join(enabledSorted, ","), proj, s.daysFilter, dayBucket)
		filter := store.QueryFilter{
			Query:   queryText,
			NodeID:  nodeID,
			Tools:   tools,
			Project: proj,
			SinceMs: sinceMs,
			Limit:   200,
		}
		var rawItems []protocol.CanonicalSession
		rawItems, snippets, totalMatched, queryLoading, queryErr = u.ensureAsyncQuery(app, key, filter)
		// Hide disabled tools client-side to match Mac workbench behavior, while keeping custom sources visible.
		filtered = make([]protocol.CanonicalSession, 0, len(rawItems))
		for _, it := range rawItems {
			tl := strings.ToLower(it.Tool)
			ol := strings.ToLower(it.ViaOrchestrator)
			if tl == protocol.ToolCustom || enabledSet[tl] || (ol != "" && enabledSet[ol]) {
				filtered = append(filtered, it)
			}
		}
		totalMatched = len(filtered)
	} else {
		ver := app.SessionsVersion()
		filtered = s.filterCache.FilterFull(
			ver,
			app.SessionSummaries,
			s.nodeFilter,
			id.NodeID,
			"",
			s.toolFilter,
			cfg.EnabledTools,
			s.projectFilter,
			s.daysFilter,
			time.Now(),
		)
		totalMatched = len(filtered)
	}

	// Ensure selection tracks visible list cleanly.
	var selectedSummary *protocol.CanonicalSession
	for i := range filtered {
		if filtered[i].GlobalID == s.selectedSessID {
			selectedSummary = &filtered[i]
			break
		}
	}
	if selectedSummary == nil && len(filtered) > 0 {
		s.selectedSessID = filtered[0].GlobalID
		s.showAllFiles = false
		clear(s.toolExpanded)
		selectedSummary = &filtered[0]
	} else if selectedSummary == nil {
		s.selectedSessID = ""
	}

	return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
		// Middle column: 320dp fixed width
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return u.layoutSessionListColumn(gtx, th, p, cfg, filtered, snippets, totalMatched, queryText, queryLoading, queryErr)
		}),
		// 1px vertical divider
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			sz := image.Pt(1, gtx.Constraints.Max.Y)
			fillRoundedRect(gtx, sz, 0, p.BorderSubtle)
			return layout.Dimensions{Size: sz}
		}),
		// Right detail pane: fills remaining space
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return u.layoutSessionDetailPane(gtx, th, p, app, cfg, selectedSummary)
		}),
	)
}

func (u *uiWidgets) layoutSessionListColumn(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	cfg config.NodeConfig,
	filtered []protocol.CanonicalSession,
	snippets map[string]string,
	totalMatched int,
	queryText string,
	queryLoading bool,
	queryErr string,
) layout.Dimensions {
	s := &u.sessions
	w := gtx.Dp(320)
	gtx.Constraints.Min.X = w
	gtx.Constraints.Max.X = w
	fillRoundedRect(gtx, image.Pt(w, gtx.Constraints.Max.Y), 0, p.SurfaceCard)

	projLabel := s.projectFilter
	if projLabel == "" || strings.EqualFold(projLabel, "all") {
		projLabel = "全部项目"
	}
	shortcutHint := "Ctrl+F"
	if runtime.GOOS == "darwin" {
		shortcutHint = "⌘F"
	}

	resultText := fmt.Sprintf("%d 条结果", totalMatched)
	if queryLoading {
		resultText = "检索中…"
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		// Top filter block (12dp horiz, 12dp top, 8dp bottom)
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(12), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					// Search bar with subtle shortcut hint when empty
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Stack{Alignment: layout.E}.Layout(gtx,
							layout.Expanded(func(gtx layout.Context) layout.Dimensions {
								return drawSearchField(gtx, th, p, &s.searchEd, &s.searchClearBtn, "搜索会话、项目或代码片段…")
							}),
							layout.Stacked(func(gtx layout.Context) layout.Dimensions {
								if s.searchEd.Text() != "" {
									return layout.Dimensions{}
								}
								return layout.Inset{Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawSurfaceBoxStroke(gtx, p.SurfaceCard, p.BorderSubtle, 0.5, 4, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(5), Right: unit.Dp(5), Top: unit.Dp(1.5), Bottom: unit.Dp(1.5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineMono(gtx, th, shortcutHint, 10, font.Medium, p.TextTertiary)
										})
									})
								})
							}),
						)
					}),
					layout.Rigid(layout.Spacer{Height: 8}.Layout),
					// Project dropdown row + result count
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								maxTrigW := gtx.Dp(205)
								if gtx.Constraints.Max.X > maxTrigW {
									gtx.Constraints.Max.X = maxTrigW
								}
								return drawDropdownTrigger(gtx, th, p, &s.projectTriggerBtn, iconFolder, projLabel)
							}),
							layout.Flexed(1, drawFlexSpacer),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, resultText, 11, font.Medium, p.TextTertiary)
							}),
						)
					}),
				)
			})
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawDivider(gtx, p)
		}),
		// Session list or empty state
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			if queryErr != "" {
				return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(20), Right: unit.Dp(20)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawBodyLabel(gtx, th, "检索失败: "+queryErr, 12, font.Normal, p.StatusDangerText, 1.4, 4)
					})
				})
			}
			if len(filtered) == 0 {
				title := "暂无可展示的 AI 会话"
				sub := "点击左下角「立即同步」扫描本机与已关联节点"
				if queryText != "" {
					title = "未找到匹配的会话"
					sub = "尝试调整关键词、时间范围或设备筛选"
				} else if queryLoading {
					title = "正在查询会话索引…"
					sub = "请稍候"
				} else if cfg.SyncMode == config.SyncLiveQueryOnly {
					sub = "实时查询模式下请确认已关联设备在线"
				}
				return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(24), Right: unit.Dp(24)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical, Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawVecIcon(gtx, iconChat, 28, p.TextTertiary)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, title, 13, font.Medium, p.TextSecondary)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								lbl := material.Label(th, 11, sub)
								lbl.Font.Typeface = uiTypeface
								lbl.Color = p.TextTertiary
								lbl.LineHeightScale = 1.38
								lbl.Alignment = text.Middle
								return lbl.Layout(gtx)
							}),
						)
					})
				})
			}

			return layout.UniformInset(unit.Dp(8)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawScrollList(gtx, th, p, &s.sessionList, len(filtered), func(gtx layout.Context, i int) layout.Dimensions {
					sess := filtered[i]
					btn := u.getBtn(s.sessionBtns, sess.GlobalID)
					if btn.Clicked(gtx) {
						if s.selectedSessID != sess.GlobalID {
							s.selectedSessID = sess.GlobalID
							s.showAllFiles = false
							clear(s.toolExpanded)
						}
					}
					selected := sess.GlobalID == s.selectedSessID
					snip := ""
					if queryText != "" && snippets != nil {
						snip = snippets[sess.GlobalID]
					}
					return layout.Inset{Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return u.drawSessionCard(gtx, th, p, btn, sess, selected, snip)
					})
				})
			})
		}),
	)
}

func (u *uiWidgets) drawSessionCard(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	btn *widget.Clickable,
	sess protocol.CanonicalSession,
	selected bool,
	snippet string,
) layout.Dimensions {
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

		title := strings.TrimSpace(sess.Title)
		if title == "" {
			title = "未命名会话"
		}
		nodeName := strings.TrimSpace(sess.NodeName)
		if nodeName == "" {
			nodeName = "本机"
		}
		toolLabel, isOrch := uiSessionToolLabel(sess)
		toolBg, toolFg := p.StatusNeutralFill, p.StatusNeutralText
		if isOrch {
			toolBg, toolFg = p.StatusInfoFill, p.StatusInfoText
		}

		return drawSurfaceBoxStroke(gtx, bg, border, borderDp, 8, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				rows := []layout.FlexChild{
					// Line 1: Title (13sp medium, max 2 lines) + relative time (10.5sp TextTertiary)
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Start}.Layout(gtx,
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, title, 13, font.Medium, p.TextPrimary, 1.3, 2)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(6), Top: unit.Dp(1)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, formatRelativeMs(sess.UpdatedAtMs), 10.5, font.Normal, p.TextTertiary)
								})
							}),
						)
					}),
					layout.Rigid(layout.Spacer{Height: 6}.Layout),
					// Line 2: tool composite badge + node badge
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBadgePillIcon(gtx, th, p, toolVecIcon(sess.Tool), toolLabel, toolBg, toolFg, false)
							}),
							layout.Rigid(layout.Spacer{Width: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBadgePillIcon(gtx, th, p, platformVecIcon(sess.Platform), nodeName, p.StatusNeutralFill, p.StatusNeutralText, false)
							}),
						)
					}),
				}
				// Optional search snippet
				if snippet != "" {
					rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawBodyLabel(gtx, th, snippet, 11, font.Normal, p.TextSecondary, 1.35, 2)
						})
					}))
				}
				// Line 3: Folder + projectName, Branch + gitBranch (mono), Spacer, "%d 轮"
				rows = append(rows,
					layout.Rigid(layout.Spacer{Height: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								if sess.ProjectName == "" {
									return layout.Dimensions{}
								}
								return layout.Inset{Right: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Right: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawVecIcon(gtx, iconFolder, 10.5, p.TextSecondary)
											})
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, sess.ProjectName, 11, font.Normal, p.TextSecondary)
										}),
									)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								if sess.GitBranch == "" {
									return layout.Dimensions{}
								}
								return layout.Inset{Right: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Right: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawVecIcon(gtx, iconBranch, 10, p.TextTertiary)
											})
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineMono(gtx, th, sess.GitBranch, 10, font.Normal, p.TextTertiary)
										}),
									)
								})
							}),
							layout.Flexed(1, drawFlexSpacer),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, fmt.Sprintf("%d 轮", sess.TurnCount), 10.5, font.Medium, p.TextTertiary)
							}),
						)
					}),
				)
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
			})
		})
	})
}

// MARK: - Right Detail Pane

func (u *uiWidgets) layoutSessionDetailPane(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	app UIController,
	cfg config.NodeConfig,
	selectedSummary *protocol.CanonicalSession,
) layout.Dimensions {
	s := &u.sessions
	if selectedSummary == nil {
		return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(32), Right: unit.Dp(32)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical, Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawVecIcon(gtx, iconSessions, 32, p.TextTertiary)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, "选择一条会话查看完整对话与摘要", 13, font.Medium, p.TextSecondary)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, "支持一键导出整理版 Markdown 或跨机接力 Prompt", 12, font.Normal, p.TextTertiary)
					}),
				)
			})
		})
	}

	detail := selectedSummary
	if full, ok := app.LoadSessionDetail(selectedSummary.GlobalID); ok && full != nil {
		detail = full
	}

	// Handle detail header actions.
	if s.copyMdBtn.Clicked(gtx) {
		md := formatSessionMarkdownWithConfig(*detail, cfg)
		u.copyText(gtx, app, md, "已复制整理版 Markdown")
	}
	if s.copyHandoffBtn.Clicked(gtx) {
		handoff := formatHandoffMarkdownWithConfig(*detail, cfg)
		u.copyText(gtx, app, handoff, "已复制跨机接力 Prompt")
	}
	if s.openProjDirBtn.Clicked(gtx) {
		projPath := strings.TrimSpace(detail.ProjectPath)
		if projPath == "" {
			app.ShowErrorToast("项目路径在本机不存在")
		} else if err := revealOSPath(projPath); err != nil {
			app.ShowErrorToast("项目路径在本机不存在")
		}
	}
	if s.renderModeBtns[0].Clicked(gtx) {
		s.renderMarkdown = true
	}
	if s.renderModeBtns[1].Clicked(gtx) {
		s.renderMarkdown = false
	}
	if s.showAllFilesBtn.Clicked(gtx) {
		s.showAllFiles = true
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		// Pinned Detail Header (SurfaceCard, bottom divider)
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return u.layoutSessionDetailHeader(gtx, th, p, cfg, *detail)
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawDivider(gtx, p)
		}),
		// Scrollable Turn Timeline (SurfaceBase)
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			if len(detail.Turns) == 0 {
				return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical, Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawVecIcon(gtx, iconChat, 24, p.TextTertiary)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, "正在加载对话详情或该会话无文本回合", 12, font.Normal, p.TextSecondary)
						}),
					)
				})
			}

			return layout.Inset{Left: unit.Dp(20), Right: unit.Dp(20)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawScrollList(gtx, th, p, &s.detailList, len(detail.Turns), func(gtx layout.Context, i int) layout.Dimensions {
					topPad := unit.Dp(0)
					bottomPad := unit.Dp(12)
					if i == 0 {
						topPad = unit.Dp(16)
					}
					if i == len(detail.Turns)-1 {
						bottomPad = unit.Dp(20)
					}
					turn := detail.Turns[i]
					return layout.Inset{Top: topPad, Bottom: bottomPad}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return u.drawTurnCard(gtx, th, p, app, cfg, detail.GlobalID, turn)
					})
				})
			})
		}),
	)
}

func (u *uiWidgets) layoutSessionDetailHeader(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	cfg config.NodeConfig,
	sess protocol.CanonicalSession,
) layout.Dimensions {
	s := &u.sessions
	gtx.Constraints.Min.X = gtx.Constraints.Max.X
	return drawSurfaceBoxStroke(gtx, p.SurfaceCard, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(20), Right: unit.Dp(20), Top: unit.Dp(20), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			title := strings.TrimSpace(sess.Title)
			if title == "" {
				title = "未命名会话"
			}
			nodeName := strings.TrimSpace(sess.NodeName)
			if nodeName == "" {
				nodeName = "本机"
			}
			toolLabel, isOrch := uiSessionToolLabel(sess)
			toolBg, toolFg := p.StatusNeutralFill, p.StatusNeutralText
			if isOrch {
				toolBg, toolFg = p.StatusInfoFill, p.StatusInfoText
			}

			handoffLabel := fmt.Sprintf("复制跨机接力（近 %d 轮）", cfg.HandoffDefaultTurns)
			if cfg.HandoffDefaultTurns <= 0 {
				handoffLabel = "复制跨机接力（全部回合）"
			}
			revealLabel := "打开项目目录"
			if runtime.GOOS == "darwin" {
				revealLabel = "在访达显示项目"
			}
			activeRenderIdx := 0
			if !s.renderMarkdown {
				activeRenderIdx = 1
			}

			rows := []layout.FlexChild{
				// Title (20sp semibold, max 2 lines)
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawBodyLabel(gtx, th, title, 20, font.SemiBold, p.TextPrimary, 1.25, 2)
				}),
				layout.Rigid(layout.Spacer{Height: 6}.Layout),
				// Metadata badges + turns/updated timestamp
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawBadgePillIcon(gtx, th, p, toolVecIcon(sess.Tool), toolLabel, toolBg, toolFg, false)
						}),
						layout.Rigid(layout.Spacer{Width: 6}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawBadgePillIcon(gtx, th, p, platformVecIcon(sess.Platform), nodeName, p.StatusNeutralFill, p.StatusNeutralText, false)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if sess.GitBranch == "" {
								return layout.Dimensions{}
							}
							return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawBadgePillIcon(gtx, th, p, iconBranch, sess.GitBranch, p.StatusSafeFill, p.StatusSafeText, true)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, fmt.Sprintf("%d 轮对话 · 更新于 %s", sess.TurnCount, formatFullMs(sess.UpdatedAtMs)), 11, font.Normal, p.TextTertiary)
							})
						}),
					)
				}),
			}

			// Project path (mono) + models (mono)
			if sess.ProjectPath != "" || len(sess.Models) > 0 {
				rows = append(rows,
					layout.Rigid(layout.Spacer{Height: 10}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								if sess.ProjectPath == "" {
									return layout.Dimensions{}
								}
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Right: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawVecIcon(gtx, iconFolder, 11, p.TextTertiary)
										})
									}),
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, sess.ProjectPath, 11, font.Normal, p.TextSecondary)
									}),
								)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								if len(sess.Models) == 0 {
									return layout.Dimensions{}
								}
								return layout.Inset{Left: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, strings.Join(sess.Models, ", "), 10.5, font.Normal, p.TextTertiary)
								})
							}),
						)
					}),
				)
			}

			// Touched files chips row
			if len(sess.TouchedFiles) > 0 {
				rows = append(rows,
					layout.Rigid(layout.Spacer{Height: 10}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.drawTouchedFilesRow(gtx, th, p, sess.TouchedFiles)
					}),
				)
			}

			// Action bar (wraps cleanly to 2 rows below 590dp so nothing clips at 940-1120dp window width)
			rows = append(rows,
				layout.Rigid(layout.Spacer{Height: 12}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					btns := []*widget.Clickable{&s.renderModeBtns[0], &s.renderModeBtns[1]}
					if gtx.Constraints.Max.X >= gtx.Dp(590) {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawIconPillButton(gtx, th, p, &s.copyMdBtn, iconCopy, "复制整理 Markdown", rolePrimary, true)
							}),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawIconPillButton(gtx, th, p, &s.copyHandoffBtn, iconSwap, handoffLabel, roleSecondary, true)
							}),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawIconPillButton(gtx, th, p, &s.openProjDirBtn, iconFolder, revealLabel, roleSecondary, true)
							}),
							layout.Flexed(1, drawFlexSpacer),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawCapsuleSegmented(gtx, th, p, btns, []string{"Markdown", "原文"}, activeRenderIdx, 26)
							}),
						)
					}
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawIconPillButton(gtx, th, p, &s.copyMdBtn, iconCopy, "复制整理 Markdown", rolePrimary, true)
								}),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawIconPillButton(gtx, th, p, &s.copyHandoffBtn, iconSwap, handoffLabel, roleSecondary, true)
								}),
							)
						}),
						layout.Rigid(layout.Spacer{Height: 8}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawIconPillButton(gtx, th, p, &s.openProjDirBtn, iconFolder, revealLabel, roleSecondary, true)
								}),
								layout.Flexed(1, drawFlexSpacer),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawCapsuleSegmented(gtx, th, p, btns, []string{"Markdown", "原文"}, activeRenderIdx, 26)
								}),
							)
						}),
					)
				}),
			)

			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
		})
	})
}

func (u *uiWidgets) drawTouchedFilesRow(gtx layout.Context, th *material.Theme, p Palette, files []string) layout.Dimensions {
	s := &u.sessions
	limit := 6
	if s.showAllFiles || len(files) < limit {
		limit = len(files)
	}
	visible := files[:limit]
	hidden := len(files) - len(visible)

	count := 1 + len(visible)
	if hidden > 0 {
		count++
	}
	return s.filesList.Layout(gtx, count, func(gtx layout.Context, idx int) layout.Dimensions {
		if idx == 0 {
			return layout.Inset{Right: unit.Dp(6), Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawSingleLineLabel(gtx, th, "涉及文件", 11, font.SemiBold, p.TextTertiary)
			})
		}
		if idx <= len(visible) {
			raw := visible[idx-1]
			base := filepath.Base(raw)
			if base == "" || base == "." || base == "/" {
				base = raw
			}
			return layout.Inset{Right: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min = image.Point{}
				return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, 6, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(7), Right: unit.Dp(7), Top: unit.Dp(2), Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineMono(gtx, th, base, 10.5, font.Normal, p.TextSecondary)
					})
				})
			})
		}
		return s.showAllFilesBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			if s.showAllFilesBtn.Hovered() {
				pointer.CursorPointer.Add(gtx.Ops)
			}
			return layout.Inset{Left: unit.Dp(3), Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawSingleLineLabel(gtx, th, fmt.Sprintf("展开其余 %d 个", hidden), 11, font.Medium, p.StatusInfoText)
			})
		})
	})
}

func (u *uiWidgets) drawTurnCard(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	app UIController,
	cfg config.NodeConfig,
	sessionID string,
	turn protocol.CanonicalTurn,
) layout.Dimensions {
	s := &u.sessions
	toolKey := fmt.Sprintf("%s:%d", sessionID, turn.TurnIndex)
	toolBtn := u.getBtn(s.toolExpandBtns, toolKey)
	if toolBtn.Clicked(gtx) {
		s.toolExpanded[toolKey] = !s.toolExpanded[toolKey]
	}
	toggled := s.toolExpanded[toolKey]
	isToolsExpanded := toggled
	if cfg.DefaultExpandToolSummary {
		isToolsExpanded = !toggled
	}

	userText := strings.TrimSpace(turn.UserText)
	assistantText := strings.TrimSpace(turn.AssistantText)

	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.UniformInset(unit.Dp(12)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			rows := []layout.FlexChild{
				// Header: "第 %d 轮" + full timestamp
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, fmt.Sprintf("第 %d 轮", turn.TurnIndex), 11, font.SemiBold, p.TextSecondary)
						}),
						layout.Flexed(1, drawFlexSpacer),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if turn.TimestampMs <= 0 {
								return layout.Dimensions{}
							}
							return drawSingleLineLabel(gtx, th, formatFullMs(turn.TimestampMs), 10.5, font.Normal, p.TextTertiary)
						}),
					)
				}),
			}

			// User block (FillSecondary, 8dp radius, 10dp padding)
			if userText != "" {
				rows = append(rows,
					layout.Rigid(layout.Spacer{Height: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						gtx.Constraints.Min.X = gtx.Constraints.Max.X
						return drawSurfaceBoxStroke(gtx, p.FillSecondary, color.NRGBA{}, 0, 8, func(gtx layout.Context) layout.Dimensions {
							return layout.UniformInset(unit.Dp(10)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Right: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawVecIcon(gtx, iconUser, 12, p.TextSecondary)
												})
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawSingleLineLabel(gtx, th, "用户", 11, font.Medium, p.TextSecondary)
											}),
										)
									}),
									layout.Rigid(layout.Spacer{Height: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										if s.renderMarkdown {
											return drawMarkdown(gtx, th, p, s.mdCache, s.codeScrollLists, sessionID, turn.TurnIndex, "user", turn.UserText, p.TextPrimary, s.codeCopyBtns, func(code string) {
												u.copyText(gtx, app, code, "已复制代码块")
											})
										}
										return drawBodyLabel(gtx, th, turn.UserText, 13, font.Normal, p.TextPrimary, 1.48, 0)
									}),
								)
							})
						})
					}),
				)
			}

			// Assistant block
			if assistantText != "" {
				rows = append(rows,
					layout.Rigid(layout.Spacer{Height: 10}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(2), Right: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Right: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawVecIcon(gtx, iconSparkles, 12, p.StatusInfoText)
											})
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, "助手", 11, font.Medium, p.StatusInfoText)
										}),
									)
								}),
								layout.Rigid(layout.Spacer{Height: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									if s.renderMarkdown {
										return drawMarkdown(gtx, th, p, s.mdCache, s.codeScrollLists, sessionID, turn.TurnIndex, "assistant", turn.AssistantText, p.TextPrimary, s.codeCopyBtns, func(code string) {
											u.copyText(gtx, app, code, "已复制代码块")
										})
									}
									return drawBodyLabel(gtx, th, turn.AssistantText, 13, font.Normal, p.TextPrimary, 1.48, 0)
								}),
							)
						})
					}),
				)
			}

			// Collapsible Tool Summary capsule
			if len(turn.ToolSummary) > 0 {
				chevron := iconChevronRight
				if isToolsExpanded {
					chevron = iconChevronDown
				}
				rows = append(rows,
					layout.Rigid(layout.Spacer{Height: 10}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return toolBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							if toolBtn.Hovered() {
								pointer.CursorPointer.Add(gtx.Ops)
							}
							bg := p.FillSecondary
							if toolBtn.Hovered() {
								bg = p.FillSecondaryHov
							}
							gtx.Constraints.Min = image.Point{}
							return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 999, func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(10), Top: unit.Dp(3.5), Bottom: unit.Dp(3.5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Right: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawVecIcon(gtx, chevron, 10, p.TextSecondary)
											})
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Right: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawVecIcon(gtx, iconWrench, 10.5, p.TextSecondary)
											})
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, fmt.Sprintf("工具调用摘要（%d 项）", len(turn.ToolSummary)), 11, font.Medium, p.TextSecondary)
										}),
									)
								})
							})
						})
					}),
				)
				if isToolsExpanded {
					itemRows := make([]layout.FlexChild, 0, len(turn.ToolSummary))
					for idx, summary := range turn.ToolSummary {
						summary := summary
						gap := unit.Dp(3)
						if idx == len(turn.ToolSummary)-1 {
							gap = 0
						}
						itemRows = append(itemRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Bottom: gap}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								gtx.Constraints.Min.X = gtx.Constraints.Max.X
								return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 6, func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(8), Top: unit.Dp(4), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawMonoLabel(gtx, th, summary, 10.5, font.Normal, p.TextSecondary)
									})
								})
							})
						}))
					}
					rows = append(rows,
						layout.Rigid(layout.Spacer{Height: 6}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx, itemRows...)
						}),
					)
				}
			}

			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
		})
	})
}
