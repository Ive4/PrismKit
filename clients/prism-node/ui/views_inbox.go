// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"strings"

	"gioui.org/font"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/op/clip"
	"gioui.org/op/paint"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

type inboxViewState struct {
	filter             string // "pending" | "applied" | "discarded" | "all"
	selectedID         string
	isDraft            bool
	draftKind          string
	loadedID           string
	isSaving           bool
	pendingCreatedID   string
	pendingReloadClear bool

	filterBtns [4]widget.Clickable
	newBtn     widget.Clickable
	list       widget.List
	editorList widget.List
	rowBtns    map[string]*widget.Clickable
	kindBtns   [6]widget.Clickable

	titleEd   widget.Editor
	contentEd widget.Editor
	whyEd     widget.Editor
	projectEd widget.Editor
	targetEd  widget.Editor

	saveBtn    widget.Clickable
	archiveBtn widget.Clickable
	ignoreBtn  widget.Clickable
	deleteBtn  widget.Clickable
	reopenBtn  widget.Clickable
	cancelBtn  widget.Clickable
	addBtn     widget.Clickable
	openSimBtn widget.Clickable
	openSrcBtn widget.Clickable

	// Onboarding state (shared by Inbox/Knowledge/Distill/Context when Vault unconfigured)
	onboardPathEd         widget.Editor
	onboardPickBtns       map[string]*widget.Clickable
	onboardRoleBtns       [2]widget.Clickable
	onboardPickedDir      string
	onboardBrowseBtn      widget.Clickable
	onboardBrowsing       bool
	onboardHasPickedAsync bool
	onboardPickedAsync    string
	onboardConnectBtn     widget.Clickable
	onboardRole           string
}

func (ib *inboxViewState) init() {
	ib.filter = memory.InboxPending
	ib.draftKind = memory.ProposalFact
	ib.list.Axis = layout.Vertical
	ib.editorList.Axis = layout.Vertical
	ib.rowBtns = make(map[string]*widget.Clickable)
	ib.onboardPickBtns = make(map[string]*widget.Clickable)
	ib.onboardRole = config.MemoryRolePrimary
	ib.titleEd.SingleLine = true
	ib.whyEd.SingleLine = true
	ib.projectEd.SingleLine = true
	ib.targetEd.SingleLine = true
	ib.onboardPathEd.SingleLine = true
}

func (ib *inboxViewState) startNewDraft(defaultProject string) {
	ib.isDraft = true
	ib.loadedID = ""
	ib.draftKind = memory.ProposalFact
	ib.titleEd.SetText("")
	ib.contentEd.SetText("")
	ib.whyEd.SetText("")
	ib.projectEd.SetText(defaultProject)
	ib.targetEd.SetText("")
}

func (ib *inboxViewState) syncItemToEditors(it memory.InboxItem) {
	if ib.loadedID == it.ID && !ib.isDraft {
		return
	}
	ib.loadedID = it.ID
	ib.draftKind = it.Kind
	if ib.draftKind == "" {
		ib.draftKind = memory.ProposalFact
	}
	ib.titleEd.SetText(it.Title)
	ib.contentEd.SetText(it.Content)
	ib.whyEd.SetText(it.Why)
	ib.projectEd.SetText(it.Project)
	ib.targetEd.SetText(it.TargetPath)
}

func (u *uiWidgets) defaultInboxProject(app UIController) string {
	if p := strings.TrimSpace(u.context.project); p != "" {
		return p
	}
	for _, proj := range app.DistinctProjects("") {
		if t := strings.TrimSpace(proj); t != "" {
			return t
		}
	}
	return ""
}

func inferredToolFromSessionID(globalID string) string {
	parts := strings.Split(globalID, ":")
	if len(parts) >= 2 && strings.TrimSpace(parts[1]) != "" {
		return strings.TrimSpace(parts[1])
	}
	return ""
}

func (u *uiWidgets) layoutVaultOnboardingPage(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot, pageTitle string) layout.Dimensions {
	ib := &u.inbox

	u.asyncMu.Lock()
	if ib.onboardHasPickedAsync {
		ib.onboardHasPickedAsync = false
		picked := ib.onboardPickedAsync
		ib.onboardPickedAsync = ""
		if picked != "" {
			ib.onboardPickedDir = picked
			ib.onboardPathEd.SetText(picked)
		}
	}
	browsing := ib.onboardBrowsing
	u.asyncMu.Unlock()

	// Build candidate list from DetectedVaultInfos (fallback to DetectedVaults)
	infos := snap.DetectedVaultInfos
	if len(infos) == 0 && len(snap.DetectedVaults) > 0 {
		for _, vp := range snap.DetectedVaults {
			infos = append(infos, DetectedVaultInfo{Path: vp})
		}
	}

	if ib.onboardPickedDir == "" {
		if len(infos) > 0 {
			ib.onboardPickedDir = infos[0].Path
			ib.onboardPathEd.SetText(infos[0].Path)
		} else if cfg.Memory.VaultPath != "" {
			ib.onboardPickedDir = cfg.Memory.VaultPath
			ib.onboardPathEd.SetText(cfg.Memory.VaultPath)
		}
	}
	if ib.onboardRoleBtns[0].Clicked(gtx) {
		ib.onboardRole = config.MemoryRolePrimary
	}
	if ib.onboardRoleBtns[1].Clicked(gtx) {
		ib.onboardRole = config.MemoryRoleSecondary
	}
	for _, info := range infos {
		cand := info.Path
		if u.getBtn(ib.onboardPickBtns, cand).Clicked(gtx) {
			ib.onboardPickedDir = cand
			ib.onboardPathEd.SetText(cand)
		}
	}
	if ib.onboardBrowseBtn.Clicked(gtx) && !browsing {
		initDir := strings.TrimSpace(ib.onboardPathEd.Text())
		u.asyncMu.Lock()
		ib.onboardBrowsing = true
		u.asyncMu.Unlock()
		go func() {
			chosen, ok := pickDirectoryDialog("选择 Vault", initDir)
			u.asyncMu.Lock()
			ib.onboardBrowsing = false
			if ok && chosen != "" {
				ib.onboardPickedAsync = chosen
				ib.onboardHasPickedAsync = true
			}
			u.asyncMu.Unlock()
			u.requestInvalidate()
		}()
	}
	if ib.onboardConnectBtn.Clicked(gtx) {
		target := strings.TrimSpace(ib.onboardPathEd.Text())
		if target == "" {
			app.ShowErrorToast("请输入或选择一个 Vault 目录路径")
		} else {
			role := ib.onboardRole
			go func() {
				err := app.UpdateConfig(func(c *config.NodeConfig) {
					c.Memory.Enabled = true
					c.Memory.VaultPath = target
					c.Memory.DeviceRole = role
				})
				if err != nil {
					app.ShowErrorToast("连接 Vault 失败: " + err.Error())
					return
				}
				_, _ = app.MemoryReindex()
				app.ShowToast("已连接 Vault 并刷新索引")
				u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
			}()
		}
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawPageHeader(gtx, th, p, pageTitle, "需要先连接 LLM Wiki Vault", nil)
		}),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				maxW := gtx.Dp(540)
				if gtx.Constraints.Max.X > maxW {
					gtx.Constraints.Max.X = maxW
				}
				gtx.Constraints.Min.X = gtx.Constraints.Max.X
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(26), Right: unit.Dp(26), Top: unit.Dp(26), Bottom: unit.Dp(22)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						var kids []layout.FlexChild
						kids = append(kids,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								sz := image.Pt(gtx.Dp(46), gtx.Dp(46))
								fillRoundedRect(gtx, sz, 12, p.FillSecondary)
								gtx.Constraints.Min = sz
								gtx.Constraints.Max = sz
								return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawVecIcon(gtx, iconBook, 22, p.TextSecondary)
								})
							}),
							layout.Rigid(layout.Spacer{Height: 12}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "连接你的 LLM Wiki Vault", 17, font.SemiBold, p.TextPrimary)
							}),
							layout.Rigid(layout.Spacer{Height: 4}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, "PrismKit 在 Vault 之上维护全文索引、收件箱、水位线和红线校验。Markdown 文件仍是唯一事实来源。", 12.2, font.Normal, p.TextSecondary, 1.45, 0)
							}),
							layout.Rigid(layout.Spacer{Height: 14}.Layout),
						)
						if len(infos) > 0 {
							kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
									var prows []layout.FlexChild
									for i, info := range infos {
										info := info
										sel := ib.onboardPickedDir == info.Path
										btn := u.getBtn(ib.onboardPickBtns, info.Path)
										if i > 0 {
											prows = append(prows, layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }))
										}
										agentsText := "未检测到 AGENTS.md"
										if info.HasAgentsMD {
											agentsText = "检测到 AGENTS.md"
										}
										gitText := "普通目录"
										if info.HasGit {
											gitText = "Git 仓库"
										}
										candSub := agentsText + " · " + gitText
										prows = append(prows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												bg := p.SurfaceBase
												if sel {
													bg = p.SurfaceCard
												} else if btn.Hovered() {
													bg = p.SurfaceCardHover
												}
												if btn.Hovered() {
													pointer.CursorPointer.Add(gtx.Ops)
												}
												return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														rk := []layout.FlexChild{
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return drawRadioDot(gtx, p, sel)
															}),
															layout.Rigid(layout.Spacer{Width: 10}.Layout),
															layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
																return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return drawSingleLineMono(gtx, th, abbreviateHomePath(info.Path), 11.6, font.Medium, p.TextPrimary)
																	}),
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return drawSingleLineLabel(gtx, th, candSub, 10.6, font.Normal, p.TextTertiary)
																	}),
																)
															}),
														}
														if info.HasAgentsMD {
															rk = append(rk,
																layout.Rigid(layout.Spacer{Width: 6}.Layout),
																layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																	return drawBadgePill(gtx, th, p, "AGENTS.md", p.StatusInfoFill, p.StatusInfoText)
																}),
															)
														}
														if info.HasGit {
															rk = append(rk,
																layout.Rigid(layout.Spacer{Width: 4}.Layout),
																layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																	return drawBadgePill(gtx, th, p, "Git", p.StatusNeutralFill, p.StatusNeutralText)
																}),
															)
														}
														if i == 0 {
															rk = append(rk,
																layout.Rigid(layout.Spacer{Width: 4}.Layout),
																layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																	return drawBadgePill(gtx, th, p, "推荐", p.StatusSafeFill, p.StatusSafeText)
																}),
															)
														}
														return layout.Flex{Alignment: layout.Middle}.Layout(gtx, rk...)
													})
												})
											})
										}))
									}
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx, prows...)
								})
							}), layout.Rigid(layout.Spacer{Height: 12}.Layout))
						}
						kids = append(kids,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "Vault 目录路径", 11.5, font.Medium, p.TextSecondary)
							}),
							layout.Rigid(layout.Spacer{Height: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawMonoTextInput(gtx, th, p, &ib.onboardPathEd, "/path/to/your/LLM-Wiki-Vault")
									}),
									layout.Rigid(layout.Spacer{Width: 8}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &ib.onboardBrowseBtn, condStr(browsing, "选择中…", "选择文件夹…"), roleSecondary, false)
									}),
								)
							}),
							layout.Rigid(layout.Spacer{Height: 12}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								activeIdx := 0
								if ib.onboardRole == config.MemoryRoleSecondary {
									activeIdx = 1
								}
								btns := []*widget.Clickable{&ib.onboardRoleBtns[0], &ib.onboardRoleBtns[1]}
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, "本机身份", 11.5, font.Medium, p.TextSecondary)
									}),
									layout.Rigid(layout.Spacer{Width: 12}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawCapsuleSegmented(gtx, th, p, btns, []string{"主力机 · 每日与每周", "辅助机 · 仅每日"}, activeIdx, 26)
									}),
								)
							}),
							layout.Rigid(layout.Spacer{Height: 14}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconLock, 12.5, p.TextTertiary) }),
									layout.Rigid(layout.Spacer{Width: 7}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, "00-Raw/ 只读、Learning/ 受保护，整理后自动校验 5 条红线", 11.5, font.Normal, p.TextSecondary)
									}),
								)
							}),
							layout.Rigid(layout.Spacer{Height: 6}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconTerminal, 12.5, p.TextTertiary) }),
									layout.Rigid(layout.Spacer{Width: 7}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, "复用本机已登录的 Claude Code / Codex / Antigravity (agy)，零内置费用", 11.5, font.Normal, p.TextSecondary)
									}),
								)
							}),
							layout.Rigid(layout.Spacer{Height: 18}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, drawFlexSpacer),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &ib.onboardConnectBtn, "使用此 Vault", rolePrimary, false)
									}),
								)
							}),
						)
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
					})
				})
			})
		}),
	)
}

func (u *uiWidgets) layoutInbox(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot) layout.Dimensions {
	if !snap.Status.VaultExists {
		return u.layoutVaultOnboardingPage(gtx, th, p, app, cfg, snap, "收件箱")
	}
	ib := &u.inbox
	u.asyncMu.Lock()
	if ib.pendingCreatedID != "" {
		ib.isDraft = false
		ib.filter = memory.InboxPending
		ib.selectedID = ib.pendingCreatedID
		ib.pendingCreatedID = ""
		ib.loadedID = ""
	}
	if ib.pendingReloadClear {
		ib.pendingReloadClear = false
		ib.loadedID = ""
	}
	isSaving := ib.isSaving
	u.asyncMu.Unlock()

	// Build session cache lookup for source metadata resolution
	sessByID := make(map[string]protocol.CanonicalSession)
	for _, s := range app.SessionSummaries() {
		if s.GlobalID != "" {
			sessByID[s.GlobalID] = s
		}
		if s.RawSessionID != "" {
			sessByID[s.RawSessionID] = s
		}
	}

	filters := []string{memory.InboxPending, memory.InboxApplied, memory.InboxDiscarded, "all"}
	cnts := [3]int{}
	for _, it := range snap.Inbox {
		switch it.Status {
		case memory.InboxPending:
			cnts[0]++
		case memory.InboxApplied:
			cnts[1]++
		case memory.InboxDiscarded:
			cnts[2]++
		}
	}
	filterLabels := []string{
		fmt.Sprintf("待处理 %d", cnts[0]),
		fmt.Sprintf("已归档 %d", cnts[1]),
		fmt.Sprintf("已忽略 %d", cnts[2]),
		"全部",
	}
	activeIdx := 0
	for i, f := range filters {
		if ib.filterBtns[i].Clicked(gtx) {
			ib.filter = f
			ib.isDraft = false
			ib.loadedID = ""
		}
		if ib.filter == f {
			activeIdx = i
		}
	}
	if ib.newBtn.Clicked(gtx) {
		ib.startNewDraft(u.defaultInboxProject(app))
	}

	var visible []memory.InboxItem
	for _, it := range snap.Inbox {
		if ib.filter == "all" || it.Status == ib.filter {
			visible = append(visible, it)
		}
	}
	var selectedItem *memory.InboxItem
	if !ib.isDraft {
		for i := range visible {
			if visible[i].ID == ib.selectedID {
				selectedItem = &visible[i]
				break
			}
		}
		if selectedItem == nil && len(visible) > 0 {
			ib.selectedID = visible[0].ID
			selectedItem = &visible[0]
		}
		if selectedItem != nil {
			ib.syncItemToEditors(*selectedItem)
		}
	}

	// Kind chips clicks
	for i, k := range memoryKindsOrder {
		if ib.kindBtns[i].Clicked(gtx) {
			ib.draftKind = k
		}
	}

	// Editor action buttons
	if ib.cancelBtn.Clicked(gtx) {
		ib.isDraft = false
		ib.loadedID = ""
	}
	if ib.addBtn.Clicked(gtx) && !isSaving {
		title := strings.TrimSpace(ib.titleEd.Text())
		if title == "" {
			app.ShowErrorToast("请填写标题")
		} else {
			u.asyncMu.Lock()
			ib.isSaving = true
			u.asyncMu.Unlock()
			req := memory.ProposeRequest{
				Kind:       ib.draftKind,
				Title:      title,
				Content:    strings.TrimSpace(ib.contentEd.Text()),
				Why:        strings.TrimSpace(ib.whyEd.Text()),
				Project:    strings.TrimSpace(ib.projectEd.Text()),
				TargetPath: strings.TrimSpace(ib.targetEd.Text()),
			}
			go func() {
				defer func() {
					u.asyncMu.Lock()
					ib.isSaving = false
					u.asyncMu.Unlock()
					u.requestInvalidate()
				}()
				created, err := app.MemoryPropose(req)
				if err != nil {
					app.ShowErrorToast("加入收件箱失败: " + err.Error())
					return
				}
				if created != nil {
					u.asyncMu.Lock()
					ib.pendingCreatedID = created.ID
					u.asyncMu.Unlock()
				}
				app.ShowToast("已加入收件箱")
				u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
			}()
		}
	}
	if selectedItem != nil {
		cur := *selectedItem
		if ib.saveBtn.Clicked(gtx) && !isSaving {
			k, t, ct, w, pr, tp := ib.draftKind, strings.TrimSpace(ib.titleEd.Text()), strings.TrimSpace(ib.contentEd.Text()), strings.TrimSpace(ib.whyEd.Text()), strings.TrimSpace(ib.projectEd.Text()), strings.TrimSpace(ib.targetEd.Text())
			if t == "" {
				app.ShowErrorToast("标题不能为空")
			} else {
				u.asyncMu.Lock()
				ib.isSaving = true
				u.asyncMu.Unlock()
				go func() {
					defer func() {
						u.asyncMu.Lock()
						ib.isSaving = false
						u.asyncMu.Unlock()
						u.requestInvalidate()
					}()
					_, err := app.MemoryUpdateInbox(memory.InboxUpdateRequest{
						ID:         cur.ID,
						Kind:       &k,
						Title:      &t,
						Content:    &ct,
						Why:        &w,
						Project:    &pr,
						TargetPath: &tp,
					})
					if err != nil {
						app.ShowErrorToast("保存失败: " + err.Error())
						return
					}
					app.ShowToast("已保存修改")
					u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
				}()
			}
		}
		if ib.ignoreBtn.Clicked(gtx) && !isSaving {
			u.updateInboxStatusAsync(app, cur.ID, memory.InboxDiscarded, "已忽略 · 不会进入整理")
		}
		if ib.archiveBtn.Clicked(gtx) && !isSaving {
			u.updateInboxStatusAsync(app, cur.ID, memory.InboxApplied, "已标记为归档")
		}
		if ib.reopenBtn.Clicked(gtx) && !isSaving {
			u.updateInboxStatusAsync(app, cur.ID, memory.InboxPending, "已恢复为待处理")
		}
		if ib.deleteBtn.Clicked(gtx) && !isSaving {
			u.deleteInboxItemAsync(app, cur.ID)
		}
		if ib.openSimBtn.Clicked(gtx) && cur.SimilarNotePath != "" {
			u.openNoteByPath(cur.SimilarNotePath)
		}
		if ib.openSrcBtn.Clicked(gtx) && cur.SessionGlobalID != "" {
			u.openSessionByID(cur.SessionGlobalID)
		}
	}

	filterBtnPtrs := []*widget.Clickable{&ib.filterBtns[0], &ib.filterBtns[1], &ib.filterBtns[2], &ib.filterBtns[3]}
	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawPageHeader(gtx, th, p, "收件箱", "Agent 工作时通过 prism-memory propose 暂存的候选记忆 · 待处理条目在下次整理时编译入库", func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawCapsuleSegmented(gtx, th, p, filterBtnPtrs, filterLabels, activeIdx, 28)
					}),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconPillButton(gtx, th, p, &ib.newBtn, iconPlus, "新建", roleSecondary, false)
					}),
				)
			})
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
				// Left list column (340dp)
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					w := gtx.Dp(340)
					gtx.Constraints.Min.X = w
					gtx.Constraints.Max.X = w
					fillRoundedRect(gtx, image.Pt(w, gtx.Constraints.Max.Y), 0, p.SurfaceCard)
					if len(visible) == 0 {
						title := "没有条目"
						sub := ""
						if ib.filter == memory.InboxPending {
							title = "收件箱已清空"
							sub = "Agent 调用 prism-memory propose 时会出现在这里"
						}
						return drawEmptyState(gtx, th, p, iconInbox, title, sub, nil)
					}
					return layout.UniformInset(unit.Dp(8)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawScrollList(gtx, th, p, &ib.list, len(visible), func(gtx layout.Context, i int) layout.Dimensions {
							it := visible[i]
							btn := u.getBtn(ib.rowBtns, it.ID)
							if btn.Clicked(gtx) {
								ib.isDraft = false
								ib.selectedID = it.ID
								ib.loadedID = ""
							}
							selected := !ib.isDraft && ib.selectedID == it.ID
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
									discarded := it.Status == memory.InboxDiscarded
									titleCol := p.TextPrimary
									if discarded {
										titleCol = p.TextTertiary
									} else if it.Status == memory.InboxApplied {
										titleCol = p.TextSecondary
									}
									titleWt := font.Medium
									if selected {
										titleWt = font.SemiBold
									}
									srcToolIcon := iconEdit
									if it.SessionGlobalID != "" {
										if srcSess, ok := sessByID[it.SessionGlobalID]; ok && srcSess.Tool != "" {
											srcToolIcon = toolVecIcon(srcSess.Tool)
										} else if tool := inferredToolFromSessionID(it.SessionGlobalID); tool != "" {
											srcToolIcon = toolVecIcon(tool)
										} else {
											srcToolIcon = iconChat
										}
									}
									return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 8, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													kids := []layout.FlexChild{
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return drawBadgePill(gtx, th, p, memoryKindLabel(it.Kind), p.StatusNeutralFill, p.StatusNeutralText)
														}),
													}
													if it.SimilarNotePath != "" {
														kids = append(kids,
															layout.Rigid(layout.Spacer{Width: 4}.Layout),
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return drawBadgePill(gtx, th, p, "可合并", p.StatusInfoFill, p.StatusInfoText)
															}),
														)
													}
													kids = append(kids,
														layout.Flexed(1, drawFlexSpacer),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return drawSingleLineLabel(gtx, th, formatRelativeMs(it.CreatedAtMs), 10.5, font.Normal, p.TextTertiary)
														}),
													)
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx, kids...)
												}),
												layout.Rigid(layout.Spacer{Height: 4}.Layout),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													if !discarded {
														return drawSingleLineLabel(gtx, th, it.Title, 12.6, titleWt, titleCol)
													}
													return layout.Stack{Alignment: layout.W}.Layout(gtx,
														layout.Stacked(func(gtx layout.Context) layout.Dimensions {
															return drawSingleLineLabel(gtx, th, it.Title, 12.6, titleWt, titleCol)
														}),
														layout.Expanded(func(gtx layout.Context) layout.Dimensions {
															sz := gtx.Constraints.Min
															y := sz.Y / 2
															paint.FillShape(gtx.Ops, p.TextTertiary, clip.Rect{
																Min: image.Pt(0, y),
																Max: image.Pt(sz.X, y+1),
															}.Op())
															return layout.Dimensions{Size: sz}
														}),
													)
												}),
												layout.Rigid(layout.Spacer{Height: 2}.Layout),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawBodyLabel(gtx, th, it.Content, 11.2, font.Normal, p.TextSecondary, 1.35, 2)
												}),
												layout.Rigid(layout.Spacer{Height: 4}.Layout),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													meta := condStr(it.Project != "", it.Project, "通用")
													if it.TargetPath != "" {
														parts := strings.Split(it.TargetPath, "/")
														meta += "  → " + parts[len(parts)-1]
													}
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return drawVecIcon(gtx, srcToolIcon, 11, p.TextTertiary)
														}),
														layout.Rigid(layout.Spacer{Width: 5}.Layout),
														layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
															return drawSingleLineMono(gtx, th, meta, 10.2, font.Normal, p.TextTertiary)
														}),
													)
												}),
											)
										})
									})
								})
							})
						})
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					sz := image.Pt(1, gtx.Constraints.Max.Y)
					fillRoundedRect(gtx, sz, 0, p.BorderSubtle)
					return layout.Dimensions{Size: sz}
				}),
				// Right detail editor
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					if !ib.isDraft && selectedItem == nil {
						return drawEmptyState(gtx, th, p, iconInbox, "选择一条候选记忆", "编辑、合并或忽略；待处理条目会在下次整理时交给 Agent", nil)
					}
					var rows []layout.Widget
					// Eyebrow + status badge
					rows = append(rows, func(gtx layout.Context) layout.Dimensions {
						eyebrow := "新建候选记忆"
						stLabel, stBg, stFg := "", color.NRGBA{}, color.NRGBA{}
						if !ib.isDraft && selectedItem != nil {
							eyebrow = fmt.Sprintf("创建于 %s", formatFullMs(selectedItem.CreatedAtMs))
							switch selectedItem.Status {
							case memory.InboxPending:
								stLabel, stBg, stFg = "待处理", p.StatusCheckFill, p.StatusCheckText
							case memory.InboxApplied:
								stLabel, stBg, stFg = "已归档", p.StatusSafeFill, p.StatusSafeText
							default:
								stLabel, stBg, stFg = "已忽略", p.StatusNeutralFill, p.StatusNeutralText
							}
						}
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, eyebrow, 11.5, font.Normal, p.TextTertiary)
							}),
							layout.Flexed(1, drawFlexSpacer),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								if stLabel == "" {
									return layout.Dimensions{}
								}
								return drawBadgePill(gtx, th, p, stLabel, stBg, stFg)
							}),
						)
					})
					// Title editor
					rows = append(rows, func(gtx layout.Context) layout.Dimensions {
						return drawTextInput(gtx, th, p, &ib.titleEd, "一句话标题，例如：SQLite FTS5 中文 bigram 约定")
					})
					// Kind chips
					rows = append(rows, func(gtx layout.Context) layout.Dimensions {
						var kids []layout.FlexChild
						for i, k := range memoryKindsOrder {
							if i > 0 {
								kids = append(kids, layout.Rigid(layout.Spacer{Width: 5}.Layout))
							}
							k := k
							i := i
							kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawFilterChip(gtx, th, p, &ib.kindBtns[i], iconNone, memoryKindLabel(k), "", ib.draftKind == k, false)
							}))
						}
						return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Middle}.Layout(gtx, kids...)
					})
					// Content editor
					rows = append(rows, func(gtx layout.Context) layout.Dimensions {
						return drawMultiLineEditor(gtx, th, p, &ib.contentEd, "正文内容…", 132, 13)
					})
					// 3-column metadata fields
					rows = append(rows, func(gtx layout.Context) layout.Dimensions {
						fieldBox := func(label string, ed *widget.Editor, hint string) layout.FlexChild {
							return layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, label, 11.2, font.Medium, p.TextSecondary)
									}),
									layout.Rigid(layout.Spacer{Height: 4}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawTextInput(gtx, th, p, ed, hint)
									}),
								)
							})
						}
						return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
							fieldBox("原因 / 出处", &ib.whyEd, "为什么值得记住"),
							layout.Rigid(layout.Spacer{Width: 10}.Layout),
							fieldBox("项目", &ib.projectEd, "项目名（可选）"),
							layout.Rigid(layout.Spacer{Width: 10}.Layout),
							fieldBox("建议目标路径", &ib.targetEd, "自动（由整理 Agent 决定）"),
						)
					})
					// Similar note assist card
					if !ib.isDraft && selectedItem != nil && selectedItem.SimilarNotePath != "" {
						simTitle := selectedItem.SimilarNoteTitle
						if simTitle == "" {
							simTitle = selectedItem.SimilarNotePath
						}
						rows = append(rows, func(gtx layout.Context) layout.Dimensions {
							return drawAssistBox(gtx, th, p, "info", iconLink,
								"知识库中已有相似词条",
								fmt.Sprintf("整理时建议合并到「%s」，而不是新建词条。", simTitle),
								func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &ib.openSimBtn, "打开词条", roleQuiet, true)
								})
						})
					}
					// Source session link card with resolved metadata
					if !ib.isDraft && selectedItem != nil && selectedItem.SessionGlobalID != "" {
						srcID := selectedItem.SessionGlobalID
						srcSess, hasSess := sessByID[srcID]
						srcTitle := srcID
						srcSub := "来源会话 · 点击跳转到会话详情"
						srcIcon := iconChat
						if hasSess {
							if strings.TrimSpace(srcSess.Title) != "" {
								srcTitle = srcSess.Title
							}
							if srcSess.Tool != "" {
								srcIcon = toolVecIcon(srcSess.Tool)
							}
							nodeLbl := strings.TrimSpace(srcSess.NodeName)
							if nodeLbl == "" {
								nodeLbl = "本机"
							}
							srcSub = fmt.Sprintf("来源会话 · %s · %s", nodeLbl, formatRelativeMs(srcSess.UpdatedAtMs))
						} else if tool := inferredToolFromSessionID(srcID); tool != "" {
							srcIcon = toolVecIcon(tool)
						}
						rows = append(rows, func(gtx layout.Context) layout.Dimensions {
							return ib.openSrcBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								bg := p.SurfaceCard
								if ib.openSrcBtn.Hovered() {
									pointer.CursorPointer.Add(gtx.Ops)
									bg = p.SurfaceCardHover
								}
								return drawSurfaceBoxStroke(gtx, bg, p.BorderSubtle, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, srcIcon, 14, p.TextSecondary) }),
											layout.Rigid(layout.Spacer{Width: 10}.Layout),
											layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
												return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawSingleLineLabel(gtx, th, srcTitle, 12.2, font.Medium, p.TextPrimary)
													}),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawSingleLineLabel(gtx, th, srcSub, 11, font.Normal, p.TextTertiary)
													}),
												)
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconChevronRight, 13, p.TextTertiary) }),
										)
									})
								})
							})
						})
					}
					// Applied assist banner
					if !ib.isDraft && selectedItem != nil && selectedItem.Status == memory.InboxApplied {
						tgt := selectedItem.TargetPath
						if tgt == "" {
							tgt = "Wiki / Daily"
						}
						rows = append(rows, func(gtx layout.Context) layout.Dimensions {
							return drawAssistBox(gtx, th, p, "safe", iconCheckCircle, "已标记归档 / 编译入库", "目标："+tgt, nil)
						})
					}
					// Footer action bar
					rows = append(rows, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
							layout.Rigid(layout.Spacer{Height: 12}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								var left, right []layout.FlexChild
								if !ib.isDraft && selectedItem != nil {
									left = append(left, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawIconPillButton(gtx, th, p, &ib.deleteBtn, iconTrash, condStr(isSaving, "处理中…", "删除"), roleQuietDestructive, false)
									}))
								}
								if ib.isDraft {
									right = append(right,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &ib.cancelBtn, "取消", roleQuiet, false)
										}),
										layout.Rigid(layout.Spacer{Width: 8}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &ib.addBtn, condStr(isSaving, "保存中…", "加入收件箱"), rolePrimary, false)
										}),
									)
								} else if selectedItem != nil && selectedItem.Status == memory.InboxPending {
									right = append(right,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &ib.ignoreBtn, "忽略", roleQuiet, false)
										}),
										layout.Rigid(layout.Spacer{Width: 8}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &ib.archiveBtn, "标记已归档", roleSecondary, false)
										}),
										layout.Rigid(layout.Spacer{Width: 8}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &ib.saveBtn, condStr(isSaving, "保存中…", "保存修改"), rolePrimary, false)
										}),
									)
								} else {
									right = append(right,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &ib.reopenBtn, "恢复为待处理", roleSecondary, false)
										}),
									)
								}
								var bar []layout.FlexChild
								bar = append(bar, left...)
								bar = append(bar, layout.Flexed(1, drawFlexSpacer))
								bar = append(bar, right...)
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx, bar...)
							}),
						)
					})

					return drawScrollList(gtx, th, p, &ib.editorList, len(rows), func(gtx layout.Context, i int) layout.Dimensions {
						top := unit.Dp(0)
						if i == 0 {
							top = unit.Dp(20)
						}
						bottom := unit.Dp(12)
						if i == len(rows)-1 {
							bottom = unit.Dp(28)
						}
						return layout.Inset{Left: unit.Dp(28), Right: unit.Dp(28), Top: top, Bottom: bottom}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							maxW := gtx.Dp(760)
							if gtx.Constraints.Max.X > maxW {
								gtx.Constraints.Max.X = maxW
							}
							return rows[i](gtx)
						})
					})
				}),
			)
		}),
	)
}

func (u *uiWidgets) updateInboxStatusAsync(app UIController, id, status, toast string) {
	u.asyncMu.Lock()
	if u.inbox.isSaving {
		u.asyncMu.Unlock()
		return
	}
	u.inbox.isSaving = true
	u.asyncMu.Unlock()
	go func() {
		defer func() {
			u.asyncMu.Lock()
			u.inbox.isSaving = false
			u.asyncMu.Unlock()
			u.requestInvalidate()
		}()
		if err := app.MemoryUpdateInboxStatus(id, status); err != nil {
			app.ShowErrorToast("更新失败: " + err.Error())
			return
		}
		app.ShowToast(toast)
		u.asyncMu.Lock()
		u.inbox.pendingReloadClear = true
		u.asyncMu.Unlock()
		u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
	}()
}

func (u *uiWidgets) deleteInboxItemAsync(app UIController, id string) {
	u.asyncMu.Lock()
	if u.inbox.isSaving {
		u.asyncMu.Unlock()
		return
	}
	u.inbox.isSaving = true
	u.asyncMu.Unlock()
	go func() {
		defer func() {
			u.asyncMu.Lock()
			u.inbox.isSaving = false
			u.asyncMu.Unlock()
			u.requestInvalidate()
		}()
		if !app.MemoryDeleteInboxItem(id) {
			app.ShowErrorToast("删除条目失败")
			return
		}
		app.ShowToast("已删除收件箱条目")
		u.asyncMu.Lock()
		if u.inbox.selectedID == id {
			u.inbox.selectedID = ""
		}
		u.inbox.pendingReloadClear = true
		u.asyncMu.Unlock()
		u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
	}()
}
