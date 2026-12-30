// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"strings"
	"time"

	"gioui.org/font"
	"gioui.org/io/key"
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

type paletteItem struct {
	Group string
	Icon  vecIcon
	Label string
	Hint  string
	Run   func()
}

type overlaysState struct {
	// Command Palette (Ctrl/⌘K)
	paletteOpen      bool
	paletteScrimBtn  widget.Clickable
	paletteEd        widget.Editor
	paletteList      widget.List
	paletteIdx       int
	paletteBtns      []*widget.Clickable
	paletteNeedFocus bool
	paletteLastQuery string
	palettePending   bool
	paletteDueAt     time.Time
	paletteSearchSeq uint64
	paletteUnified   *memory.UnifiedSearchResult
	paletteUnifiedQ  string

	// Distill-to-Memory Sheet
	distillOpen         bool
	distillScrimBtn     widget.Clickable
	distillCloseBtn     widget.Clickable
	distillCancelBtn    widget.Clickable
	distillSubmitBtn    widget.Clickable
	distillKind         string
	distillKindBtns     [6]widget.Clickable
	distillTitleEd      widget.Editor
	distillContentEd    widget.Editor
	distillWhyEd        widget.Editor
	distillTargetEd     widget.Editor
	distillSessionID    string
	distillSessionTitle string
	distillProject      string
	distillTurnIdx      int
	distillSubmitting   bool
	distillPendingClose bool

	// 6-Digit Pairing Sheet
	pairOpen         bool
	pairScrimBtn     widget.Clickable
	pairCloseBtn     widget.Clickable
	pairCancelBtn    widget.Clickable
	pairSubmitBtn    widget.Clickable
	pairHostEd       widget.Editor
	pairCodeEd       widget.Editor
	pairTarget       *protocol.DiscoveredNode
	pairErr          string
	pairBusy         bool
	pairPendingClose bool
	pairPendingErr   string
}

func (ov *overlaysState) init() {
	ov.paletteEd.SingleLine = true
	ov.paletteEd.Submit = true
	ov.paletteList.Axis = layout.Vertical
	ov.distillKind = memory.ProposalFact
	ov.distillTitleEd.SingleLine = true
	ov.distillWhyEd.SingleLine = true
	ov.distillTargetEd.SingleLine = true
	ov.pairHostEd.SingleLine = true
	ov.pairCodeEd.SingleLine = true
}

func (u *uiWidgets) openCommandPalette() {
	u.dismissStatusPopover()
	u.closeDropdown()
	u.overlays.paletteOpen = true
	u.overlays.paletteIdx = 0
	u.overlays.paletteEd.SetText("")
	u.overlays.paletteLastQuery = ""
	u.overlays.palettePending = false
	u.overlays.paletteNeedFocus = true
}

func (u *uiWidgets) triggerPaletteUnifiedSearch(app UIController, q string) {
	ov := &u.overlays
	trimmed := strings.TrimSpace(q)
	if trimmed == "" {
		u.asyncMu.Lock()
		ov.paletteSearchSeq++
		ov.paletteUnified = nil
		ov.paletteUnifiedQ = ""
		u.asyncMu.Unlock()
		return
	}
	u.asyncMu.Lock()
	ov.paletteSearchSeq++
	seq := ov.paletteSearchSeq
	u.asyncMu.Unlock()
	go func(query string, mySeq uint64) {
		res, err := app.MemorySearchUnified(query, 8)
		if err != nil {
			return
		}
		u.asyncMu.Lock()
		if ov.paletteSearchSeq == mySeq {
			r := res
			ov.paletteUnified = &r
			ov.paletteUnifiedQ = query
		}
		u.asyncMu.Unlock()
		u.requestInvalidate()
	}(trimmed, seq)
}

func (u *uiWidgets) openDistillSheet(sess protocol.CanonicalSession, turn *protocol.CanonicalTurn) {
	u.dismissStatusPopover()
	u.closeDropdown()
	ov := &u.overlays
	ov.distillOpen = true
	ov.distillSessionID = sess.GlobalID
	ov.distillSessionTitle = sess.Title
	ov.distillProject = strings.TrimSpace(sess.ProjectName)
	ov.distillKind = memory.ProposalFact
	title := sess.Title
	content := ""
	ov.distillTurnIdx = 0
	if turn != nil {
		ov.distillTurnIdx = turn.TurnIndex
		if strings.Contains(turn.UserText, "约定") || strings.Contains(turn.UserText, "规则") || strings.Contains(turn.UserText, "决策") {
			ov.distillKind = memory.ProposalDecision
		}
		if strings.TrimSpace(turn.UserText) != "" {
			r := []rune(strings.TrimSpace(turn.UserText))
			if len(r) > 36 {
				title = string(r[:36]) + "…"
			} else {
				title = string(r)
			}
		}
		content = stripMarkdownSummary(turn.AssistantText)
	} else if len(sess.Turns) > 0 {
		content = stripMarkdownSummary(sess.Turns[len(sess.Turns)-1].AssistantText)
	}
	if len([]rune(content)) > 600 {
		content = string([]rune(content)[:600])
	}
	ov.distillTitleEd.SetText(title)
	ov.distillContentEd.SetText(content)
	ov.distillWhyEd.SetText("")
	if sess.ProjectName != "" {
		ov.distillTargetEd.SetText("10-Wiki/Projects/" + sess.ProjectName + ".md")
	} else {
		ov.distillTargetEd.SetText("")
	}
}

func (u *uiWidgets) openPairingSheet(target *protocol.DiscoveredNode) {
	u.dismissStatusPopover()
	u.closeDropdown()
	ov := &u.overlays
	ov.pairOpen = true
	ov.pairTarget = target
	ov.pairErr = ""
	ov.pairHostEd.SetText("")
	ov.pairCodeEd.SetText("")
	if target != nil {
		ov.pairHostEd.SetText(target.HostPort)
	}
}

func (u *uiWidgets) buildPaletteItems(app UIController, snap MemorySnapshot, q string) []paletteItem {
	ov := &u.overlays
	trimmed := strings.TrimSpace(q)
	k := strings.ToLower(trimmed)
	match := func(s string) bool {
		return k == "" || strings.Contains(strings.ToLower(s), k)
	}
	var cmds, sessItems, noteItems, inboxItems []paletteItem
	allCmds := []paletteItem{
		{"命令", iconSparkles, "运行今日整理", "整理", func() { u.startDistillFromUI(app, false) }},
		{"命令", iconRefresh, "立即同步全部设备", shortcutModLabel("R"), func() { u.triggerSyncAll(app) }},
		{"命令", iconPlus, "新建记忆条目", "收件箱", func() { u.setPage(pageInbox); u.inbox.startNewDraft(u.defaultInboxProject(app)) }},
		{"命令", iconDevices, "配对新设备", "设备", func() { u.setPage(pageDevices); u.openPairingSheet(nil) }},
		{"命令", iconLayers, "打开上下文预览", shortcutModLabel("6"), func() { u.setPage(pageContext) }},
		{"命令", iconSettings, "打开设置", shortcutModLabel(","), func() { u.setPage(pageSettings) }},
	}
	for _, c := range allCmds {
		if match(c.Label + " " + c.Hint) {
			cmds = append(cmds, c)
		}
	}

	u.asyncMu.Lock()
	unified := ov.paletteUnified
	unifiedQ := ov.paletteUnifiedQ
	u.asyncMu.Unlock()
	useUnified := k != "" && unified != nil && unifiedQ == trimmed

	if useUnified {
		for _, s := range unified.Sessions {
			id := s.GlobalID
			sessItems = append(sessItems, paletteItem{
				Group: "会话",
				Icon:  toolVecIcon(s.Tool),
				Label: condStr(strings.TrimSpace(s.Title) != "", s.Title, "未命名会话"),
				Hint:  fmt.Sprintf("%s · %s", s.Tool, formatRelativeMs(s.UpdatedAtMs)),
				Run:   func() { u.openSessionByID(id) },
			})
		}
		for _, n := range unified.Notes {
			np := n.Path
			noteItems = append(noteItems, paletteItem{
				Group: "知识库",
				Icon:  iconDoc,
				Label: n.Title,
				Hint:  n.Path,
				Run:   func() { u.openNoteByPath(np) },
			})
		}
		for _, it := range unified.InboxItems {
			id := it.ID
			st := it.Status
			inboxItems = append(inboxItems, paletteItem{
				Group: "收件箱",
				Icon:  iconInbox,
				Label: it.Title,
				Hint:  memoryKindLabel(it.Kind),
				Run:   func() { u.openInboxByID(id, st) },
			})
		}
	} else {
		sums := app.SessionSummaries()
		maxSess := 4
		if k != "" {
			maxSess = 6
		}
		for _, s := range sums {
			if len(sessItems) >= maxSess {
				break
			}
			if match(s.Title + " " + s.ProjectName + " " + s.Tool) {
				id := s.GlobalID
				sessItems = append(sessItems, paletteItem{
					Group: "会话",
					Icon:  toolVecIcon(s.Tool),
					Label: condStr(strings.TrimSpace(s.Title) != "", s.Title, "未命名会话"),
					Hint:  fmt.Sprintf("%s · %s", s.Tool, formatRelativeMs(s.UpdatedAtMs)),
					Run:   func() { u.openSessionByID(id) },
				})
			}
		}
		if snap.Status.VaultExists {
			maxNotes := 3
			if k != "" {
				maxNotes = 6
			}
			for _, n := range snap.Notes {
				if len(noteItems) >= maxNotes {
					break
				}
				if match(n.Title + " " + n.Path + " " + n.Snippet) {
					np := n.Path
					noteItems = append(noteItems, paletteItem{
						Group: "知识库",
						Icon:  iconDoc,
						Label: n.Title,
						Hint:  n.Path,
						Run:   func() { u.openNoteByPath(np) },
					})
				}
			}
			if k != "" {
				for _, it := range snap.Inbox {
					if len(inboxItems) >= 4 {
						break
					}
					if match(it.Title + " " + it.Content) {
						id := it.ID
						st := it.Status
						inboxItems = append(inboxItems, paletteItem{
							Group: "收件箱",
							Icon:  iconInbox,
							Label: it.Title,
							Hint:  memoryKindLabel(it.Kind),
							Run:   func() { u.openInboxByID(id, st) },
						})
					}
				}
			}
		}
	}

	if k == "" {
		if len(cmds) > 3 {
			cmds = cmds[:3]
		}
		var out []paletteItem
		out = append(out, cmds...)
		out = append(out, sessItems...)
		out = append(out, noteItems...)
		return out
	}
	var out []paletteItem
	out = append(out, sessItems...)
	out = append(out, noteItems...)
	out = append(out, inboxItems...)
	out = append(out, cmds...)
	return out
}

func (u *uiWidgets) layoutCommandPalette(gtx layout.Context, th *material.Theme, p Palette, app UIController, snap MemorySnapshot) layout.Dimensions {
	ov := &u.overlays
	if ov.paletteScrimBtn.Clicked(gtx) {
		ov.paletteOpen = false
		return layout.Dimensions{}
	}
	if ov.paletteNeedFocus {
		ov.paletteNeedFocus = false
		gtx.Execute(key.FocusCmd{Tag: &ov.paletteEd})
	}

	rawQuery := strings.TrimSpace(ov.paletteEd.Text())
	if rawQuery != ov.paletteLastQuery {
		ov.paletteLastQuery = rawQuery
		if rawQuery == "" {
			ov.palettePending = false
			u.triggerPaletteUnifiedSearch(app, "")
		} else {
			ov.palettePending = true
			ov.paletteDueAt = gtx.Now.Add(140 * time.Millisecond)
			gtx.Execute(op.InvalidateCmd{At: ov.paletteDueAt})
		}
	} else if ov.palettePending {
		if !gtx.Now.Before(ov.paletteDueAt) {
			ov.palettePending = false
			u.triggerPaletteUnifiedSearch(app, rawQuery)
		} else {
			gtx.Execute(op.InvalidateCmd{At: ov.paletteDueAt})
		}
	}

	items := u.buildPaletteItems(app, snap, ov.paletteEd.Text())
	if ov.paletteIdx >= len(items) {
		ov.paletteIdx = maxInt(0, len(items)-1)
	}
	for {
		ev, ok := gtx.Event(
			key.Filter{Name: key.NameDownArrow},
			key.Filter{Name: key.NameUpArrow},
			key.Filter{Name: key.NameReturn},
			key.Filter{Name: key.NameEnter},
		)
		if !ok {
			break
		}
		if ke, ok := ev.(key.Event); ok && ke.State == key.Press {
			switch ke.Name {
			case key.NameDownArrow:
				if len(items) > 0 {
					ov.paletteIdx = (ov.paletteIdx + 1) % len(items)
				}
			case key.NameUpArrow:
				if len(items) > 0 {
					ov.paletteIdx = (ov.paletteIdx - 1 + len(items)) % len(items)
				}
			case key.NameReturn, key.NameEnter:
				if ov.paletteIdx >= 0 && ov.paletteIdx < len(items) {
					run := items[ov.paletteIdx].Run
					ov.paletteOpen = false
					run()
					return layout.Dimensions{}
				}
			}
		}
	}
	if uiEditorSubmitted(gtx, &ov.paletteEd) {
		if ov.paletteIdx >= 0 && ov.paletteIdx < len(items) {
			run := items[ov.paletteIdx].Run
			ov.paletteOpen = false
			run()
			return layout.Dimensions{}
		}
	}
	for len(ov.paletteBtns) < len(items) {
		ov.paletteBtns = append(ov.paletteBtns, &widget.Clickable{})
	}
	for i, it := range items {
		if ov.paletteBtns[i].Clicked(gtx) {
			run := it.Run
			ov.paletteOpen = false
			run()
			return layout.Dimensions{}
		}
	}

	return layout.Stack{Alignment: layout.N}.Layout(gtx,
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			return ov.paletteScrimBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawFullWidthOverlayScrim(gtx, p, true)
			})
		}),
		layout.Stacked(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Top: unit.Dp(64), Left: unit.Dp(20), Right: unit.Dp(20)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				wPx := gtx.Dp(620)
				if gtx.Constraints.Max.X > wPx {
					gtx.Constraints.Max.X = wPx
				}
				gtx.Constraints.Min.X = gtx.Constraints.Max.X
				return drawSurfaceBoxStroke(gtx, p.SurfaceRaised, p.BorderStrong, 1.0, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						// Search input header
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(14), Right: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								hPx := gtx.Dp(50)
								gtx.Constraints.Min.Y = hPx
								gtx.Constraints.Max.Y = hPx
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawVecIcon(gtx, iconSearch, 16, p.TextTertiary)
									}),
									layout.Rigid(layout.Spacer{Width: 10}.Layout),
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										e := material.Editor(th, &ov.paletteEd, "搜索会话、知识库词条、收件箱，或输入命令…")
										e.Font.Typeface = uiTypeface
										e.Color = p.TextPrimary
										e.HintColor = p.TextTertiary
										e.SelectionColor = p.SelectionColor
										e.TextSize = 14.5
										return e.Layout(gtx)
									}),
									layout.Rigid(layout.Spacer{Width: 8}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawKeycap(gtx, th, p, "esc")
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						// Results list
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if len(items) == 0 {
								return drawEmptyState(gtx, th, p, iconSearch, "没有匹配结果", "尝试换个关键词", nil)
							}
							gtx.Constraints.Max.Y = gtx.Dp(360)
							return layout.UniformInset(unit.Dp(6)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawScrollList(gtx, th, p, &ov.paletteList, len(items), func(gtx layout.Context, i int) layout.Dimensions {
									it := items[i]
									btn := ov.paletteBtns[i]
									selected := i == ov.paletteIdx
									showGroup := i == 0 || items[i-1].Group != it.Group
									var kids []layout.FlexChild
									if showGroup {
										kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Left: unit.Dp(10), Top: unit.Dp(6), Bottom: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawSingleLineLabel(gtx, th, it.Group, 10.8, font.Medium, p.TextTertiary)
											})
										}))
									}
									kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											bg := color.NRGBA{}
											if selected || btn.Hovered() {
												bg = p.FillSecondary
											}
											if btn.Hovered() {
												pointer.CursorPointer.Add(gtx.Ops)
											}
											hPx := gtx.Dp(34)
											return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 8, func(gtx layout.Context) layout.Dimensions {
												gtx.Constraints.Min.Y = hPx
												return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return drawVecIcon(gtx, it.Icon, 14.5, p.TextSecondary)
														}),
														layout.Rigid(layout.Spacer{Width: 10}.Layout),
														layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
															return drawSingleLineLabel(gtx, th, it.Label, 12.8, font.Medium, p.TextPrimary)
														}),
														layout.Rigid(layout.Spacer{Width: 10}.Layout),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return drawSingleLineLabel(gtx, th, it.Hint, 10.8, font.Normal, p.TextTertiary)
														}),
													)
												})
											})
										})
									}))
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
								})
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						// Footer hints
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(14), Right: unit.Dp(14), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawKeycap(gtx, th, p, "↑") }),
										layout.Rigid(layout.Spacer{Width: 2}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawKeycap(gtx, th, p, "↓") }),
										layout.Rigid(layout.Spacer{Width: 4}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, "选择", 11, font.Normal, p.TextTertiary)
										}),
										layout.Rigid(layout.Spacer{Width: 12}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawKeycap(gtx, th, p, "↵") }),
										layout.Rigid(layout.Spacer{Width: 4}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, "打开", 11, font.Normal, p.TextTertiary)
										}),
										layout.Flexed(1, drawFlexSpacer),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, "会话与知识库共用一个索引入口", 10.8, font.Normal, p.TextTertiary)
										}),
									)
								})
							})
						}),
					)
				})
			})
		}),
	)
}

func (u *uiWidgets) layoutDistillSheet(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	ov := &u.overlays
	u.asyncMu.Lock()
	if ov.distillPendingClose {
		ov.distillPendingClose = false
		ov.distillOpen = false
		u.asyncMu.Unlock()
		return layout.Dimensions{}
	}
	submitting := ov.distillSubmitting
	u.asyncMu.Unlock()
	if ov.distillScrimBtn.Clicked(gtx) || ov.distillCloseBtn.Clicked(gtx) || ov.distillCancelBtn.Clicked(gtx) {
		ov.distillOpen = false
		return layout.Dimensions{}
	}
	for i, k := range memoryKindsOrder {
		if ov.distillKindBtns[i].Clicked(gtx) {
			ov.distillKind = k
		}
	}
	if ov.distillSubmitBtn.Clicked(gtx) && !submitting {
		title := strings.TrimSpace(ov.distillTitleEd.Text())
		if title == "" {
			app.ShowErrorToast("请填写标题")
		} else {
			u.asyncMu.Lock()
			ov.distillSubmitting = true
			u.asyncMu.Unlock()
			req := memory.ProposeRequest{
				Kind:            ov.distillKind,
				Title:           title,
				Content:         strings.TrimSpace(ov.distillContentEd.Text()),
				Why:             strings.TrimSpace(ov.distillWhyEd.Text()),
				Project:         ov.distillProject,
				TargetPath:      strings.TrimSpace(ov.distillTargetEd.Text()),
				SessionGlobalID: ov.distillSessionID,
			}
			go func() {
				defer func() {
					u.asyncMu.Lock()
					ov.distillSubmitting = false
					u.asyncMu.Unlock()
					u.requestInvalidate()
				}()
				_, err := app.MemoryPropose(req)
				if err != nil {
					app.ShowErrorToast("投递失败: " + err.Error())
					return
				}
				u.asyncMu.Lock()
				ov.distillPendingClose = true
				u.asyncMu.Unlock()
				app.ShowToast("已加入收件箱 · 下次整理时编译入库")
				u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
			}()
		}
	}

	return layout.Stack{Alignment: layout.Center}.Layout(gtx,
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			return ov.distillScrimBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawFullWidthOverlayScrim(gtx, p, false)
			})
		}),
		layout.Stacked(func(gtx layout.Context) layout.Dimensions {
			wPx := gtx.Dp(560)
			if gtx.Constraints.Max.X > wPx+32 {
				gtx.Constraints.Max.X = wPx
			}
			gtx.Constraints.Min.X = gtx.Constraints.Max.X
			return drawSurfaceBoxStroke(gtx, p.SurfaceCard, p.BorderSubtle, 1.0, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(20), Right: unit.Dp(16), Top: unit.Dp(18), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Start}.Layout(gtx,
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, "提炼到记忆", 15.5, font.SemiBold, p.TextPrimary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, "投递到收件箱，下次整理时由 Agent 编译进知识库", 11.8, font.Normal, p.TextSecondary)
										}),
									)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawTinyIconBtn(gtx, p, &ov.distillCloseBtn, iconClose, p.TextSecondary)
								}),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(20), Right: unit.Dp(20), Bottom: unit.Dp(16)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							var kbtns []layout.FlexChild
							for i, k := range memoryKindsOrder {
								if i > 0 {
									kbtns = append(kbtns, layout.Rigid(layout.Spacer{Width: 5}.Layout))
								}
								i, k := i, k
								kbtns = append(kbtns, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawFilterChip(gtx, th, p, &ov.distillKindBtns[i], iconNone, memoryKindLabel(k), "", ov.distillKind == k, false)
								}))
							}
							srcSub := ov.distillSessionID
							if ov.distillProject != "" {
								srcSub = ov.distillProject + " · " + srcSub
							}
							if ov.distillTurnIdx > 0 {
								srcSub = fmt.Sprintf("第 %d 轮 · %s", ov.distillTurnIdx, srcSub)
							}
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineLabel(gtx, th, "类型", 11.2, font.Medium, p.TextSecondary) }),
								layout.Rigid(layout.Spacer{Height: 5}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return layout.Flex{Alignment: layout.Middle}.Layout(gtx, kbtns...) }),
								layout.Rigid(layout.Spacer{Height: 12}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineLabel(gtx, th, "标题", 11.2, font.Medium, p.TextSecondary) }),
								layout.Rigid(layout.Spacer{Height: 4}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawTextInput(gtx, th, p, &ov.distillTitleEd, "一句话标题") }),
								layout.Rigid(layout.Spacer{Height: 12}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineLabel(gtx, th, "内容", 11.2, font.Medium, p.TextSecondary) }),
								layout.Rigid(layout.Spacer{Height: 4}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawMultiLineEditor(gtx, th, p, &ov.distillContentEd, "正文内容", 96, 12.5) }),
								layout.Rigid(layout.Spacer{Height: 12}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineLabel(gtx, th, "原因（可选）", 11.2, font.Medium, p.TextSecondary) }),
												layout.Rigid(layout.Spacer{Height: 4}.Layout),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawTextInput(gtx, th, p, &ov.distillWhyEd, "为什么值得记住") }),
											)
										}),
										layout.Rigid(layout.Spacer{Width: 12}.Layout),
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineLabel(gtx, th, "建议目标路径", 11.2, font.Medium, p.TextSecondary) }),
												layout.Rigid(layout.Spacer{Height: 4}.Layout),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawTextInput(gtx, th, p, &ov.distillTargetEd, "自动（由 Agent 决定）") }),
											)
										}),
									)
								}),
								layout.Rigid(layout.Spacer{Height: 12}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconChat, 13.5, p.TextSecondary) }),
												layout.Rigid(layout.Spacer{Width: 8}.Layout),
												layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
													return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
														layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineLabel(gtx, th, ov.distillSessionTitle, 12, font.Medium, p.TextPrimary) }),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineMono(gtx, th, srcSub, 10.5, font.Normal, p.TextTertiary) }),
													)
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawBadgePill(gtx, th, p, "来源", p.StatusNeutralFill, p.StatusNeutralText) }),
											)
										})
									})
								}),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(20), Right: unit.Dp(20), Top: unit.Dp(11), Bottom: unit.Dp(11)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, drawFlexSpacer),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawPillButton(gtx, th, p, &ov.distillCancelBtn, "取消", roleQuiet, false) }),
									layout.Rigid(layout.Spacer{Width: 8}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &ov.distillSubmitBtn, condStr(submitting, "提交中…", "加入收件箱"), rolePrimary, false)
									}),
								)
							})
						})
					}),
				)
			})
		}),
	)
}

func (u *uiWidgets) layoutPairingSheet(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	ov := &u.overlays
	u.asyncMu.Lock()
	if ov.pairPendingClose {
		ov.pairPendingClose = false
		ov.pairOpen = false
		ov.pairPendingErr = ""
		u.asyncMu.Unlock()
		return layout.Dimensions{}
	}
	if ov.pairPendingErr != "" {
		ov.pairErr = ov.pairPendingErr
		ov.pairPendingErr = ""
	}
	pairBusy := ov.pairBusy
	u.asyncMu.Unlock()
	if ov.pairScrimBtn.Clicked(gtx) || ov.pairCloseBtn.Clicked(gtx) || ov.pairCancelBtn.Clicked(gtx) {
		ov.pairOpen = false
		return layout.Dimensions{}
	}
	codeClean, _ := syncDigitsEditor(&ov.pairCodeEd, 6)
	if ov.pairSubmitBtn.Clicked(gtx) && !pairBusy {
		if len(codeClean) < 6 {
			ov.pairErr = "请输入完整的 6 位数字配对码"
		} else {
			u.asyncMu.Lock()
			ov.pairBusy = true
			ov.pairPendingErr = ""
			u.asyncMu.Unlock()
			ov.pairErr = ""
			target := ov.pairTarget
			host := strings.TrimSpace(ov.pairHostEd.Text())
			go func() {
				defer func() {
					u.asyncMu.Lock()
					ov.pairBusy = false
					u.asyncMu.Unlock()
					u.requestInvalidate()
				}()
				var err error
				var name string
				if target != nil {
					var pn *config.PairedNode
					pn, err = app.PairDiscoveredNode(*target, codeClean)
					if pn != nil {
						name = pn.NodeName
					}
				} else {
					var pn *config.PairedNode
					pn, err = app.PairByURI(host, codeClean)
					if pn != nil {
						name = pn.NodeName
					}
				}
				if err != nil {
					u.asyncMu.Lock()
					ov.pairPendingErr = err.Error()
					u.asyncMu.Unlock()
					return
				}
				u.asyncMu.Lock()
				ov.pairPendingClose = true
				u.asyncMu.Unlock()
				app.ShowToast(fmt.Sprintf("已与 %s 配对 · 开始首次同步", name))
			}()
		}
	}

	return layout.Stack{Alignment: layout.Center}.Layout(gtx,
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			return ov.pairScrimBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawFullWidthOverlayScrim(gtx, p, false)
			})
		}),
		layout.Stacked(func(gtx layout.Context) layout.Dimensions {
			wPx := gtx.Dp(500)
			if gtx.Constraints.Max.X > wPx+32 {
				gtx.Constraints.Max.X = wPx
			}
			gtx.Constraints.Min.X = gtx.Constraints.Max.X
			return drawSurfaceBoxStroke(gtx, p.SurfaceCard, p.BorderSubtle, 1.0, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(20), Right: unit.Dp(16), Top: unit.Dp(18), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Start}.Layout(gtx,
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineLabel(gtx, th, "配对新设备", 15.5, font.SemiBold, p.TextPrimary) }),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawBodyLabel(gtx, th, "在对方设备的 PrismKit 或 prism-node 中打开「允许配对」，输入其显示的 6 位码", 11.8, font.Normal, p.TextSecondary, 1.38, 0) }),
									)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawTinyIconBtn(gtx, p, &ov.pairCloseBtn, iconClose, p.TextSecondary) }),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(20), Right: unit.Dp(20), Bottom: unit.Dp(16)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							var kids []layout.FlexChild
							if ov.pairTarget != nil {
								kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, platformVecIcon(ov.pairTarget.Platform), 15, p.TextSecondary) }),
												layout.Rigid(layout.Spacer{Width: 10}.Layout),
												layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
													return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
														layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineLabel(gtx, th, ov.pairTarget.NodeName, 12.6, font.Medium, p.TextPrimary) }),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineMono(gtx, th, ov.pairTarget.HostPort, 10.8, font.Normal, p.TextTertiary) }),
													)
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawBadgePill(gtx, th, p, "等待配对", p.StatusCheckFill, p.StatusCheckText) }),
											)
										})
									})
								}))
							} else {
								kids = append(kids,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineLabel(gtx, th, "地址或配对链接", 11.2, font.Medium, p.TextSecondary) }),
									layout.Rigid(layout.Spacer{Height: 4}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawMonoTextInput(gtx, th, p, &ov.pairHostEd, "100.82.14.7:37225 或 prism-node://pair?…") }),
								)
							}
							kids = append(kids,
								layout.Rigid(layout.Spacer{Height: 12}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineLabel(gtx, th, "6 位配对码", 11.2, font.Medium, p.TextSecondary) }),
								layout.Rigid(layout.Spacer{Height: 5}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawMonoTextInput(gtx, th, p, &ov.pairCodeEd, "000000") }),
							)
							if ov.pairErr != "" {
								kids = append(kids, layout.Rigid(layout.Spacer{Height: 10}.Layout), layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawAssistBox(gtx, th, p, "danger", iconAlert, "配对失败", ov.pairErr, nil)
								}))
							}
							kids = append(kids, layout.Rigid(layout.Spacer{Height: 12}.Layout), layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawAssistBox(gtx, th, p, "info", iconShield, "首次连接请核对指纹", "配对码 5 分钟内有效，连续输错 5 次失效；之后的每个请求都带 Ed25519 签名与防重放校验。", nil)
							}))
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(20), Right: unit.Dp(20), Top: unit.Dp(11), Bottom: unit.Dp(11)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, drawFlexSpacer),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawPillButton(gtx, th, p, &ov.pairCancelBtn, "取消", roleQuiet, false) }),
									layout.Rigid(layout.Spacer{Width: 8}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &ov.pairSubmitBtn, condStr(pairBusy, "配对中…", "配对"), rolePrimary, false)
									}),
								)
							})
						})
					}),
				)
			})
		}),
	)
}

var _ = image.Pt
