// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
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
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

type overviewViewState struct {
	list            widget.List
	syncBtn         widget.Clickable
	distillCTABtn   widget.Clickable
	connectVaultBtn widget.Clickable
	startGWBtn      widget.Clickable
	backlogViewBtn  widget.Clickable
	backlogFillBtn  widget.Clickable
	stageBtns       [5]widget.Clickable
	footActionBtn   widget.Clickable
	attnBtns        map[string]*widget.Clickable
	recentBtns      map[string]*widget.Clickable
	allSessionsBtn  widget.Clickable
	manageDevBtn    widget.Clickable
	distillHistBtn  widget.Clickable
}

func (o *overviewViewState) init() {
	o.list.Axis = layout.Vertical
	o.attnBtns = make(map[string]*widget.Clickable)
	o.recentBtns = make(map[string]*widget.Clickable)
}

func (u *uiWidgets) layoutOverview(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot) layout.Dimensions {
	o := &u.overview
	hubSnap := app.HubStatus()
	paired := app.PairedNodes()
	nodeStates := app.NodeStates()
	vaultReady := snap.Status.VaultExists
	pendingInbox := countPendingInbox(snap.Inbox)
	if snap.Status.PendingInboxCount > pendingInbox {
		pendingInbox = snap.Status.PendingInboxCount
	}
	errs, warns, lowConf := countLintErrorsAndWarnings(snap.Lint)
	warnTotal := warns + lowConf
	onlineCount := 0
	offlineCount := 0
	totalRemote := 0
	for _, n := range paired {
		if n.Enabled {
			totalRemote++
			st := nodeStates[n.NodeID]
			if st.Online {
				onlineCount++
			} else if st.LastCheckedMs > 0 {
				offlineCount++
			}
		}
	}

	// Header action handlers
	if o.syncBtn.Clicked(gtx) {
		u.triggerSyncAll(app)
	}
	if o.distillCTABtn.Clicked(gtx) {
		if !vaultReady {
			u.openVaultOnboarding()
		} else if snap.Distill.Running || (snap.Diff != nil && len(snap.Diff.ChangedFiles) > 0) {
			u.setPage(pageDistill)
		} else {
			u.startDistillFromUI(app, false)
		}
	}
	if o.connectVaultBtn.Clicked(gtx) {
		u.openVaultOnboarding()
	}
	if o.startGWBtn.Clicked(gtx) {
		go func() {
			if err := app.StartGatewayServer(); err != nil {
				app.ShowErrorToast("启动网关失败: " + err.Error())
			} else {
				app.ShowToast("检索网关已启动")
			}
			u.requestInvalidate()
		}()
	}
	if o.footActionBtn.Clicked(gtx) {
		if snap.Distill.Running || (snap.Diff != nil && len(snap.Diff.ChangedFiles) > 0) {
			u.setPage(pageDistill)
		} else {
			u.startDistillFromUI(app, false)
		}
	}
	if o.allSessionsBtn.Clicked(gtx) {
		u.setPage(pageSessions)
	}
	if o.manageDevBtn.Clicked(gtx) {
		u.setPage(pageDevices)
	}
	if o.distillHistBtn.Clicked(gtx) {
		u.setPage(pageDistill)
	}

	stageTargets := [5]navPage{pageSettings, pageSessions, pageInbox, pageKnowledge, pageContext}
	for i := range o.stageBtns {
		if o.stageBtns[i].Clicked(gtx) {
			if i == 0 {
				u.openSettingsSection(setSecSources)
			} else {
				u.setPage(stageTargets[i])
			}
		}
	}

	roleStr := roleShortTitle(cfg.RoleMode)
	hostName := strings.TrimSpace(cfg.NodeName)
	if hostName == "" {
		hostName = app.Identity().NodeName
	}
	subtitle := fmt.Sprintf("%s · 本机 %s · %s模式", formatTodayHeaderDate(time.Now()), hostName, roleStr)

	// Build contextual banners
	var banners []layout.Widget
	if cfg.IsMaster() && !hubSnap.GatewayRunning {
		banners = append(banners, func(gtx layout.Context) layout.Dimensions {
			return drawBannerBox(gtx, th, p, "check", iconAlert,
				"本地检索网关未开启",
				"Agent 调用 prism-sessions / prism-memory 时会回退为直接读库，跨设备实时查询不可用。",
				func(gtx layout.Context) layout.Dimensions {
					return drawPillButton(gtx, th, p, &o.startGWBtn, "启动网关", roleSecondary, true)
				})
		})
	}
	if offlineCount > 0 {
		banners = append(banners, func(gtx layout.Context) layout.Dimensions {
			btn := u.getBtn(o.attnBtns, "banner-devices")
			if btn.Clicked(gtx) {
				u.setPage(pageDevices)
			}
			return drawBannerBox(gtx, th, p, "check", iconAlert,
				fmt.Sprintf("%d 台已配对设备离线", offlineCount),
				"来自离线设备的会话显示为本地缓存，恢复连接后自动增量同步。",
				func(gtx layout.Context) layout.Dimensions {
					return drawPillButton(gtx, th, p, btn, "查看设备", roleQuiet, true)
				})
		})
	}
	if !vaultReady {
		banners = append(banners, func(gtx layout.Context) layout.Dimensions {
			return drawBannerBox(gtx, th, p, "info", iconBook,
				"连接 LLM Wiki Vault 以启用记忆",
				"会话已可检索；连接 Vault 后才能整理、检索知识库，并向 Agent 提供上下文。",
				func(gtx layout.Context) layout.Dimensions {
					return drawPillButton(gtx, th, p, &o.connectVaultBtn, "连接 Vault", rolePrimary, true)
				})
		})
	} else if len(snap.RecentBacklogDays) > 0 && !snap.Distill.Running && !snap.BackfillQueue.IsRunning {
		backlogDays := snap.RecentBacklogDays
		totalPending := 0
		hasLate := false
		for _, d := range backlogDays {
			totalPending += d.UndistilledSessions
			if d.LateSyncedSessions > 0 {
				hasLate = true
			}
		}
		conc := cfg.Memory.BatchConcurrency
		if conc < 1 {
			conc = config.DefaultBatchConcurrency
		}
		workers := conc
		if workers > len(backlogDays) {
			workers = len(backlogDays)
		}
		if o.backlogViewBtn.Clicked(gtx) {
			u.distill.weekly = false
			if backlogDays[0].DateKey != "" {
				u.mem.selectCalendarDateAndMonth(app, u.requestInvalidate, backlogDays[0].DateKey)
			}
			u.setPage(pageDistill)
		}
		if o.backlogFillBtn.Clicked(gtx) {
			keys := make([]string, 0, len(backlogDays))
			for _, d := range backlogDays {
				if d.DateKey != "" {
					keys = append(keys, d.DateKey)
				}
			}
			u.mem.startBackfill(app, u.requestInvalidate, memory.BackfillStartOptions{
				Keys:        keys,
				IsWeekly:    false,
				Concurrency: conc,
				PushAtEnd:   cfg.Memory.AutoPushOnCommit,
			})
			u.setPage(pageDistill)
		}
		title := fmt.Sprintf("有 %d 天历史会话待整理（共 %d 条）", len(backlogDays), totalPending)
		sub := fmt.Sprintf("使用独立 Git Worktree 按天并行整理（默认 %d 线程），避免多天内容混入同一篇日记。", workers)
		if hasLate {
			sub = fmt.Sprintf("包含离线期间或延迟同步的会话，可使用 %d 线程并行补齐。", workers)
		}
		banners = append(banners, func(gtx layout.Context) layout.Dimensions {
			return drawBannerBox(gtx, th, p, "info", iconCalendar, title, sub, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, &o.backlogViewBtn, "查看日历", roleSecondary, true)
					}),
					layout.Rigid(layout.Spacer{Width: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, &o.backlogFillBtn, "批量补齐", rolePrimary, true)
					}),
				)
			})
		})
	}

	// Build sections list for scrollable page body
	var sections []layout.Widget
	for _, b := range banners {
		sections = append(sections, b)
	}
	sections = append(sections, func(gtx layout.Context) layout.Dimensions {
		return u.drawOverviewFlowCard(gtx, th, p, cfg, snap, hubSnap.LocalSessionCount, hubSnap.TotalSessionCount, onlineCount, totalRemote, pendingInbox, errs, warns)
	})
	sections = append(sections, func(gtx layout.Context) layout.Dimensions {
		isWide := gtx.Constraints.Max.X >= gtx.Dp(820)
		leftCol := func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return u.drawOverviewAttentionCard(gtx, th, p, app, cfg, snap, offlineCount, pendingInbox, errs, warnTotal)
				}),
				layout.Rigid(layout.Spacer{Height: 14}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return u.drawOverviewRecentCard(gtx, th, p, app, snap)
				}),
			)
		}
		rightCol := func(gtx layout.Context) layout.Dimensions {
			var kids []layout.FlexChild
			kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return u.drawOverviewDevicesCard(gtx, th, p, app, cfg, snap)
			}))
			if vaultReady {
				kids = append(kids,
					layout.Rigid(layout.Spacer{Height: 14}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.drawOverviewLastRunCard(gtx, th, p, snap)
					}),
					layout.Rigid(layout.Spacer{Height: 14}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.drawOverviewActivityCard(gtx, th, p, snap)
					}),
				)
			}
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
		}
		if !isWide {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(leftCol),
				layout.Rigid(layout.Spacer{Height: 14}.Layout),
				layout.Rigid(rightCol),
			)
		}
		gapPx := gtx.Dp(14)
		rightW := int(float32(gtx.Constraints.Max.X) * 0.36)
		if minRight := gtx.Dp(300); rightW < minRight {
			rightW = minRight
		}
		if maxRight := gtx.Dp(480); rightW > maxRight {
			rightW = maxRight
		}
		return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Start}.Layout(gtx,
			layout.Flexed(1, leftCol),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Dimensions{Size: image.Pt(gapPx, 0)}
			}),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min.X = rightW
				gtx.Constraints.Max.X = rightW
				return rightCol(gtx)
			}),
		)
	})

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawPageHeader(gtx, th, p, "概览", subtitle, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						lbl := "立即同步"
						if app.IsSyncing() {
							lbl = "同步中…"
						}
						return drawIconPillButton(gtx, th, p, &o.syncBtn, iconRefresh, lbl, roleSecondary, false)
					}),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if !vaultReady {
							return drawIconPillButton(gtx, th, p, &o.distillCTABtn, iconBook, "连接 Vault", rolePrimary, false)
						}
						if snap.Distill.Running {
							return drawIconPillButton(gtx, th, p, &o.distillCTABtn, iconSparkles, "整理中…", rolePrimary, false)
						}
						if snap.Diff != nil && len(snap.Diff.ChangedFiles) > 0 {
							return drawIconPillButton(gtx, th, p, &o.distillCTABtn, iconCheckCircle, "审阅并提交", rolePrimary, false)
						}
						return drawIconPillButton(gtx, th, p, &o.distillCTABtn, iconSparkles, "今日整理", rolePrimary, false)
					}),
				)
			})
		}),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return drawScrollList(gtx, th, p, &o.list, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
				bottom := unit.Dp(14)
				if i == len(sections)-1 {
					bottom = unit.Dp(28)
				}
				return layout.Inset{Left: unit.Dp(28), Right: unit.Dp(28), Top: unit.Dp(2), Bottom: bottom}.Layout(gtx, sections[i])
			})
		}),
	)
}

func (u *uiWidgets) drawOverviewFlowCard(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	cfg config.NodeConfig,
	snap MemorySnapshot,
	localSessions, totalSessions, onlineCount, totalRemote, pendingInbox, errs, warns int,
) layout.Dimensions {
	o := &u.overview
	vr := snap.Status.VaultExists
	enabledTools := len(cfg.EnabledTools)
	if enabledTools == 0 {
		enabledTools = 9
	}
	ctxVal := "—"
	ctxUnit := ""
	ctxSub := "未连接 Vault"
	if vr {
		totalChars := 0
		maxChars := 6000
		if snap.Context != nil {
			totalChars = snap.Context.TotalChars
			if snap.Context.MaxChars > 0 {
				maxChars = snap.Context.MaxChars
			}
		}
		ctxVal = formatCharsCompact(totalChars)
		ctxUnit = "/ " + formatCharsCompact(maxChars) + " 字符"
		ctxSub = fmt.Sprintf("hot.md %d/%d 行", snap.Status.HotLineCount, maxInt(snap.Status.HotMaxLines, 50))
	}

	type stageData struct {
		label string
		icon  vecIcon
		val   string
		unit  string
		sub   string
		on    bool
		attn  bool
	}
	remoteSessions := totalSessions - localSessions
	if remoteSessions < 0 {
		remoteSessions = 0
	}
	stages := [5]stageData{
		{"采集", iconRadar, formatIntCompact(enabledTools), "个工具", fmt.Sprintf("%d/%d 台设备在线", onlineCount+1, totalRemote+1), true, false},
		{"会话", iconChat, formatIntCompact(totalSessions), "条", fmt.Sprintf("本机 %d · 远端 %d", localSessions, remoteSessions), true, false},
		{"收件箱", iconInbox, condStr(vr, formatIntCompact(pendingInbox), "—"), condStr(vr, "条待处理", ""), condStr(vr, "Agent 工作时投递", "未连接 Vault"), vr, vr && pendingInbox > 0},
		{"知识库", iconBook, condStr(vr, formatIntCompact(snap.Status.TotalNotes), "—"), condStr(vr, "个词条", ""), condStr(vr, fmt.Sprintf("体检 %d 错误 · %d 提醒", errs, warns), "未连接 Vault"), vr, false},
		{"上下文", iconLayers, ctxVal, ctxUnit, ctxSub, vr, false},
	}
	links := [4]string{"扫描", "propose", "整理", "context"}

	var row []layout.FlexChild
	for i := 0; i < 5; i++ {
		i := i
		st := stages[i]
		btn := &o.stageBtns[i]
		row = append(row, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				if btn.Hovered() {
					pointer.CursorPointer.Add(gtx.Ops)
				}
				bg := color.NRGBA{}
				if btn.Hovered() {
					bg = p.SurfaceCardHover
				}
				valCol := p.TextPrimary
				lblCol := p.TextTertiary
				subCol := p.TextTertiary
				if st.attn {
					valCol = p.StatusCheckText
				}
				if !st.on {
					valCol = withAlpha(valCol, 0x73)
					lblCol = withAlpha(lblCol, 0x73)
					subCol = withAlpha(subCol, 0x73)
				}
				return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 10, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(10), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawVecIcon(gtx, st.icon, 12.5, lblCol)
									}),
									layout.Rigid(layout.Spacer{Width: 5}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, st.label, 11.5, font.Medium, lblCol)
									}),
								)
							}),
							layout.Rigid(layout.Spacer{Height: 4}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Baseline}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, st.val, 25, font.SemiBold, valCol)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										if st.unit == "" {
											return layout.Dimensions{}
										}
										return layout.Inset{Left: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, st.unit, 11, font.Normal, p.TextSecondary)
										})
									}),
								)
							}),
							layout.Rigid(layout.Spacer{Height: 3}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, st.sub, 10.8, font.Normal, subCol)
							}),
						)
					})
				})
			})
		}))
		if i < 4 {
			linkLbl := links[i]
			dimNext := !stages[i+1].on
			row = append(row, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawFlowArrow(gtx, th, p, linkLbl, dimNext)
			}))
		}
	}

	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(14), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Middle}.Layout(gtx, row...)
				})
			}),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawDivider(gtx, p)
			}),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						if !vr {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconInfo, 13.5, p.TextTertiary) }),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, "会话检索已就绪。连接 Vault 后，PrismKit 会在 Markdown 之上维护索引、收件箱与红线校验。", 11.8, font.Normal, p.TextSecondary)
								}),
							)
						}
						if snap.Distill.Running {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSmallSpinner(gtx, p, 12, false) }),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, fmt.Sprintf("正在整理（%s）· %s", memoryRunnerLabel(snap.Distill.Runner), snap.Distill.Kind), 11.8, font.Normal, p.TextSecondary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawLinkButton(gtx, th, p, &o.footActionBtn, "查看进度 ›")
								}),
							)
						}
						if snap.Diff != nil && len(snap.Diff.ChangedFiles) > 0 {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconCheckCircle, 13.5, p.StatusSafeText) }),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, fmt.Sprintf("整理完成：%d 个文件待审阅。", len(snap.Diff.ChangedFiles)), 11.8, font.Normal, p.TextSecondary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawLinkButton(gtx, th, p, &o.footActionBtn, "去审阅 ›")
								}),
							)
						}
						wm := "尚未整理"
						if snap.Status.LastDailyCursorMs > 0 {
							wm = formatRelativeMs(snap.Status.LastDailyCursorMs)
						}
						rawCount := 0
						if snap.Lint != nil {
							rawCount = len(snap.Lint.UnprocessedRaw)
						}
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconClock, 13.5, p.TextTertiary) }),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								msg := fmt.Sprintf("自上次整理（%s）新增 %d 条会话、%d 条候选记忆、%d 份 Raw 原料。", wm, snap.Status.UndistilledSessionCount, pendingInbox, rawCount)
								return drawSingleLineLabel(gtx, th, msg, 11.8, font.Normal, p.TextSecondary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawLinkButton(gtx, th, p, &o.footActionBtn, "运行今日整理 ›")
							}),
						)
					})
				})
			}),
		)
	})
}

func (u *uiWidgets) drawOverviewAttentionCard(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	app UIController,
	cfg config.NodeConfig,
	snap MemorySnapshot,
	offlineCount, pendingInbox, errs, warnTotal int,
) layout.Dimensions {
	o := &u.overview
	hubSnap := app.HubStatus()
	type attnRow struct {
		key    string
		ic     vecIcon
		icBg   color.NRGBA
		icFg   color.NRGBA
		title  string
		sub    string
		btnLbl string
		role   buttonRole
		onAct  func()
	}
	var rows []attnRow
	if cfg.IsMaster() && !hubSnap.GatewayRunning {
		rows = append(rows, attnRow{
			key: "gw", ic: iconPlug, icBg: p.FillSecondary, icFg: p.TextSecondary,
			title: "本地检索网关未开启", sub: "CLI 与 Skill 回退为直接读库",
			btnLbl: "启动", role: roleSecondary,
			onAct: func() { go func() { _ = app.StartGatewayServer(); u.requestInvalidate() }() },
		})
	}
	if offlineCount > 0 {
		rows = append(rows, attnRow{
			key: "offline", ic: iconServer, icBg: p.StatusCheckFill, icFg: p.StatusCheckText,
			title: fmt.Sprintf("%d 台设备离线", offlineCount), sub: "离线设备的会话使用本地缓存",
			btnLbl: "查看", role: roleQuiet,
			onAct: func() { u.setPage(pageDevices) },
		})
	}
	if snap.Status.VaultExists {
		if verify := effectiveVerifyReport(snap); verify != nil && !verify.Passed {
			sub := "点击用 AI 一键修复"
			if len(verify.Violations) > 0 && strings.TrimSpace(verify.Violations[0].Path) != "" {
				sub = strings.TrimSpace(verify.Violations[0].Path)
			}
			rows = append(rows, attnRow{
				key: "verify_failed", ic: iconShield, icBg: p.StatusDangerFill, icFg: p.StatusDangerText,
				title: fmt.Sprintf("红线校验未通过（%d 项违规）", len(verify.Violations)), sub: sub,
				btnLbl: "去修复", role: rolePrimary,
				onAct: func() { u.setPage(pageDistill) },
			})
		}
		if snap.Diff != nil && len(snap.Diff.ChangedFiles) > 0 {
			rows = append(rows, attnRow{
				key: "review", ic: iconSparkles, icBg: p.StatusInfoFill, icFg: p.StatusInfoText,
				title: fmt.Sprintf("整理完成，%d 个文件待审阅", len(snap.Diff.ChangedFiles)), sub: "审阅 Diff 并提交后推进水位线",
				btnLbl: "审阅", role: rolePrimary,
				onAct: func() { u.setPage(pageDistill) },
			})
		}
		if pendingInbox > 0 {
			rows = append(rows, attnRow{
				key: "inbox", ic: iconInbox, icBg: p.StatusCheckFill, icFg: p.StatusCheckText,
				title: fmt.Sprintf("%d 条候选记忆待处理", pendingInbox), sub: "整理前可编辑、合并或忽略",
				btnLbl: "处理", role: roleSecondary,
				onAct: func() { u.setPage(pageInbox) },
			})
		}
		if snap.Status.UndistilledSessionCount > 0 && !snap.Distill.Running && (snap.Diff == nil || len(snap.Diff.ChangedFiles) == 0) {
			rows = append(rows, attnRow{
				key: "undistilled", ic: iconChat, icBg: p.StatusInfoFill, icFg: p.StatusInfoText,
				title: fmt.Sprintf("%d 条会话尚未整理", snap.Status.UndistilledSessionCount),
				sub:   fmt.Sprintf("使用 %s 编译", cfg.Memory.RunnerDisplayLabel()),
				btnLbl: "整理", role: roleSecondary,
				onAct: func() { u.startDistillFromUI(app, false) },
			})
		}
		if errs > 0 {
			rows = append(rows, attnRow{
				key: "broken", ic: iconLink, icBg: p.StatusDangerFill, icFg: p.StatusDangerText,
				title: fmt.Sprintf("%d 项体检错误", errs), sub: "点击进入知识库体检修复",
				btnLbl: "查看", role: roleQuiet,
				onAct: func() { u.kb.mode = "health"; u.setPage(pageKnowledge) },
			})
		} else if warnTotal > 0 {
			rows = append(rows, attnRow{
				key: "lint_warn", ic: iconPulse, icBg: p.StatusCheckFill, icFg: p.StatusCheckText,
				title: fmt.Sprintf("%d 项体检提醒待处理", warnTotal), sub: "支持 AI 一键摄入、补链与规范修复",
				btnLbl: "去处理", role: roleQuiet,
				onAct: func() { u.kb.mode = "health"; u.setPage(pageKnowledge) },
			})
		}
	} else {
		rows = append(rows, attnRow{
			key: "vault", ic: iconBook, icBg: p.StatusInfoFill, icFg: p.StatusInfoText,
			title: "尚未连接 LLM Wiki Vault", sub: "连接本地 Markdown 目录以启用记忆闭环",
			btnLbl: "连接", role: rolePrimary,
			onAct: func() { u.openVaultOnboarding() },
		})
	}
	if len(rows) == 0 {
		rows = append(rows, attnRow{
			key: "allgood", ic: iconCheckCircle, icBg: p.StatusSafeFill, icFg: p.StatusSafeText,
			title: "一切就绪", sub: "网关、设备、收件箱和知识库均无待处理项",
		})
	}

	var kids []layout.FlexChild
	kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
		return drawCardHead(gtx, th, p, "需要处理", fmt.Sprintf("%d 项", len(rows)), nil)
	}))
	for _, r := range rows {
		r := r
		btn := u.getBtn(o.attnBtns, r.key)
		if btn.Clicked(gtx) && r.onAct != nil {
			r.onAct()
		}
		kids = append(kids,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							sz := image.Pt(gtx.Dp(28), gtx.Dp(28))
							fillRoundedRect(gtx, sz, 8, r.icBg)
							gtx.Constraints.Min = sz
							gtx.Constraints.Max = sz
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawVecIcon(gtx, r.ic, 14, r.icFg)
							})
						}),
						layout.Rigid(layout.Spacer{Width: 12}.Layout),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, r.title, 12.8, font.Medium, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, r.sub, 11.2, font.Normal, p.TextTertiary)
								}),
							)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if r.btnLbl == "" {
								return layout.Dimensions{}
							}
							return layout.Inset{Left: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawPillButton(gtx, th, p, btn, r.btnLbl, r.role, true)
							})
						}),
					)
				})
			}),
		)
	}
	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
	})
}

func (u *uiWidgets) drawOverviewRecentCard(gtx layout.Context, th *material.Theme, p Palette, app UIController, snap MemorySnapshot) layout.Dimensions {
	o := &u.overview
	sums := app.SessionSummaries()
	sorted := make([]protocol.CanonicalSession, len(sums))
	copy(sorted, sums)
	sort.Slice(sorted, func(i, j int) bool {
		return sorted[i].UpdatedAtMs > sorted[j].UpdatedAtMs
	})
	if len(sorted) > 5 {
		sorted = sorted[:5]
	}
	var kids []layout.FlexChild
	kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
		return drawCardHead(gtx, th, p, "最近会话", "", func(gtx layout.Context) layout.Dimensions {
			return drawLinkButton(gtx, th, p, &o.allSessionsBtn, fmt.Sprintf("全部 %d 条 ›", len(sums)))
		})
	}))
	if len(sorted) == 0 {
		kids = append(kids,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawEmptyState(gtx, th, p, iconChat, "暂无会话", "同步或扫描后将在此显示", nil)
			}),
		)
	}
	for _, s := range sorted {
		s := s
		btn := u.getBtn(o.recentBtns, s.GlobalID)
		if btn.Clicked(gtx) {
			u.openSessionByID(s.GlobalID)
		}
		link := snap.SessionLinks[s.GlobalID]
		kids = append(kids,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					bg := color.NRGBA{}
					if btn.Hovered() {
						pointer.CursorPointer.Add(gtx.Ops)
						bg = p.SurfaceCardHover
					}
					return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawToolMark(gtx, th, p, s.Tool, 20)
								}),
								layout.Rigid(layout.Spacer{Width: 10}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, condStr(strings.TrimSpace(s.Title) != "", s.Title, "未命名会话"), 12.6, font.Medium, p.TextPrimary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, fmt.Sprintf("%s · %s", condStr(s.NodeName != "", s.NodeName, "本机"), condStr(s.ProjectName != "", s.ProjectName, "—")), 11, font.Normal, p.TextTertiary)
										}),
									)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									if !snap.Status.VaultExists || link.Status == "" {
										return layout.Dimensions{}
									}
									return layout.Inset{Left: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawDistillStateDot(gtx, th, p, link.Status, len(link.InboxIDs))
									})
								}),
								layout.Rigid(layout.Spacer{Width: 10}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, formatShortTime(s.UpdatedAtMs), 10.8, font.Normal, p.TextTertiary)
								}),
							)
						})
					})
				})
			}),
		)
	}
	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
	})
}

func (u *uiWidgets) drawOverviewDevicesCard(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot) layout.Dimensions {
	o := &u.overview
	id := app.Identity()
	hubSnap := app.HubStatus()
	paired := app.PairedNodes()
	states := app.NodeStates()
	counts := app.CountsByNode()
	_ = snap

	var kids []layout.FlexChild
	kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
		return drawCardHead(gtx, th, p, "设备", "", func(gtx layout.Context) layout.Dimensions {
			return drawLinkButton(gtx, th, p, &o.manageDevBtn, "管理 ›")
		})
	}))
	// Self row
	selfName := condStr(strings.TrimSpace(cfg.NodeName) != "", cfg.NodeName, id.NodeName)
	kids = append(kids,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						sz := image.Pt(gtx.Dp(26), gtx.Dp(26))
						fillRoundedRect(gtx, sz, 6, p.FillSecondary)
						gtx.Constraints.Min = sz
						gtx.Constraints.Max = sz
						return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawVecIcon(gtx, platformVecIcon(id.Platform), 13.5, p.TextSecondary)
						})
					}),
					layout.Rigid(layout.Spacer{Width: 10}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, selfName+"  本机", 12.6, font.Medium, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, fmt.Sprintf("%d 条会话 · 本机", hubSnap.LocalSessionCount), 11, font.Normal, p.TextTertiary)
							}),
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawHaloDot(gtx, 7, 13, p.StatusSafeText, p.StatusSafeFill)
					}),
				)
			})
		}),
	)
	for _, n := range paired {
		n := n
		st := states[n.NodeID]
		cnt := counts[n.NodeID]
		if cnt == 0 {
			cnt = n.CachedSessionCount
		}
		dotC, haloC := p.StatusCheckText, p.StatusCheckFill
		sub := "离线 · 使用缓存"
		if st.Online {
			dotC, haloC = p.StatusSafeText, p.StatusSafeFill
			sub = fmt.Sprintf("%d 条会话 · %s同步", cnt, formatRelativeMs(n.LastSyncedAtMs))
		} else if n.Enabled && st.LastCheckedMs == 0 {
			dotC, haloC = p.StatusNeutralText, p.StatusNeutralFill
			sub = "检测中…"
		} else if !n.Enabled {
			dotC, haloC = p.StatusNeutralText, p.StatusNeutralFill
			sub = "已暂停"
		}
		kids = append(kids,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							sz := image.Pt(gtx.Dp(26), gtx.Dp(26))
							fillRoundedRect(gtx, sz, 6, p.FillSecondary)
							gtx.Constraints.Min = sz
							gtx.Constraints.Max = sz
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawVecIcon(gtx, platformVecIcon(n.Platform), 13.5, p.TextSecondary)
							})
						}),
						layout.Rigid(layout.Spacer{Width: 10}.Layout),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, n.NodeName, 12.6, font.Medium, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, sub, 11, font.Normal, p.TextTertiary)
								}),
							)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawHaloDot(gtx, 7, 13, dotC, haloC)
						}),
					)
				})
			}),
		)
	}
	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
	})
}

func (u *uiWidgets) drawOverviewLastRunCard(gtx layout.Context, th *material.Theme, p Palette, snap MemorySnapshot) layout.Dimensions {
	o := &u.overview
	var kids []layout.FlexChild
	kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
		return drawCardHead(gtx, th, p, "上次整理", "", func(gtx layout.Context) layout.Dimensions {
			return drawLinkButton(gtx, th, p, &o.distillHistBtn, "记录 ›")
		})
	}))
	kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }))
	if len(snap.Runs) == 0 {
		kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(14), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawSingleLineLabel(gtx, th, "暂无整理记录", 12, font.Normal, p.TextTertiary)
			})
		}))
	} else {
		r := snap.Runs[0]
		kindStr := "每日"
		if r.Kind == "weekly" {
			kindStr = "每周"
		}
		kvRow := func(k, v string, mono bool) layout.FlexChild {
			return layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Bottom: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							gtx.Constraints.Min.X = gtx.Dp(58)
							return drawSingleLineLabel(gtx, th, k, 11.8, font.Normal, p.TextTertiary)
						}),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							if mono {
								return drawSingleLineMono(gtx, th, v, 11.5, font.Normal, p.TextPrimary)
							}
							return drawSingleLineLabel(gtx, th, v, 11.8, font.Normal, p.TextPrimary)
						}),
					)
				})
			})
		}
		commitStr := r.CommitHash
		if commitStr == "" {
			commitStr = "—"
		}
		kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					kvRow("时间", fmt.Sprintf("%s · %s", formatRelativeMs(r.StartedAtMs), kindStr), false),
					kvRow("执行器", fmt.Sprintf("%s · %s", memoryRunnerLabel(r.Runner), formatDurationSec(r.DurationSec)), false),
					kvRow("写入", fmt.Sprintf("%d 个文件 · 归档 %d 条收件箱", r.ChangedFileCount, r.AppliedInboxCount), false),
					kvRow("提交", commitStr, true),
				)
			})
		}))
	}
	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
	})
}

func (u *uiWidgets) drawOverviewActivityCard(gtx layout.Context, th *material.Theme, p Palette, snap MemorySnapshot) layout.Dimensions {
	var kids []layout.FlexChild
	kids = append(kids,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawCardHead(gtx, th, p, "记忆动态", "log.md", nil)
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
	)
	if len(snap.Activity) == 0 {
		kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(14), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawSingleLineLabel(gtx, th, "暂无动态记录", 12, font.Normal, p.TextTertiary)
			})
		}))
	} else {
		items := snap.Activity
		if len(items) > 6 {
			items = items[:6]
		}
		kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				var rows []layout.FlexChild
				for i, a := range items {
					a := a
					gap := unit.Dp(6)
					if i == len(items)-1 {
						gap = 0
					}
					rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Bottom: gap}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Start}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: unit.Dp(3), Right: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										d := gtx.Dp(7)
										sz := image.Pt(d, d)
										fillRoundedRect(gtx, sz, 3.5, p.SurfaceCard)
										strokeRoundedRect(gtx, sz, 3.5, p.TextTertiary, 1.4)
										return layout.Dimensions{Size: sz}
									})
								}),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawBodyLabel(gtx, th, a.Summary, 11.8, font.Normal, p.TextSecondary, 1.35, 2)
								}),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, a.Timestamp, 10.5, font.Normal, p.TextTertiary)
								}),
							)
						})
					}))
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
			})
		}))
	}
	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
	})
}

func roleShortTitle(role string) string {
	switch config.NormalizeRoleMode(role) {
	case config.RoleMaster:
		return "主控"
	case config.RoleMultiMaster:
		return "多主"
	default:
		return "节点"
	}
}

func condStr(cond bool, a, b string) string {
	if cond {
		return a
	}
	return b
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}
