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
)

type distillViewState struct {
	weekly          bool
	list            widget.List
	logList         widget.List
	workerTabsList  widget.List
	diffHList       widget.List
	openFile        string
	logFolded       bool
	push            bool
	pushInitialized bool
	lastRunning     bool
	didInitLoad     bool
	startedAt       time.Time
	committing      bool
	pendingReset    bool
	pendingCommit   *memory.CommitResponse
	pendingCopyText string

	cal distillCalendarViewState

	modeBtns         [2]widget.Clickable
	transportBtns    [2]widget.Clickable
	primaryBtn       widget.Clickable
	stopBtn          widget.Clickable
	runnerDropBtn    widget.Clickable
	modelDropBtn     widget.Clickable
	modelRefreshBtn  widget.Clickable
	thinkingDropBtn  widget.Clickable
	copyPromptBtn    widget.Clickable
	skillChipBtn     widget.Clickable
	schedJumpBtn     widget.Clickable
	bundleSessBtn    widget.Clickable
	bundleInbxBtn    widget.Clickable
	bundleLintBtn    widget.Clickable
	logToggleBtn     widget.Clickable
	workerLogBtns    map[string]*widget.Clickable
	fixGuardrailsBtn       widget.Clickable
	fixGuardrailsActionBtn widget.Clickable
	reverifyBtn            widget.Clickable
	diffFileBtns     map[string]*widget.Clickable
	commitMsgEd      widget.Editor
	pushSwitchBtn    widget.Clickable
	discardBtn       widget.Clickable
	commitBtn        widget.Clickable
	resetBtn         widget.Clickable
	lastCommitted    *memory.CommitResponse
}

func (ds *distillViewState) init() {
	ds.list.Axis = layout.Vertical
	ds.logList.Axis = layout.Vertical
	ds.workerTabsList.Axis = layout.Horizontal
	ds.diffHList.Axis = layout.Horizontal
	ds.diffFileBtns = make(map[string]*widget.Clickable)
	ds.workerLogBtns = make(map[string]*widget.Clickable)
	ds.commitMsgEd.SingleLine = true
	ds.logFolded = true
	ds.cal.init()
}

func effectiveVerifyReport(snap MemorySnapshot) *memory.VerifyReport {
	if snap.VerifyReport != nil {
		return snap.VerifyReport
	}
	if snap.Diff != nil && (snap.Diff.VerifyReport.OK || len(snap.Diff.VerifyReport.Violations) > 0 || len(snap.Diff.ChangedFiles) > 0) {
		v := snap.Diff.VerifyReport
		return &v
	}
	return nil
}

func guardrailRuleLabel(rule string) string {
	switch rule {
	case memory.RuleRawReadOnly:
		return "00-Raw/ 只读"
	case memory.RuleLearningProtected:
		return "Learning/ 保护"
	case memory.RuleReviewedAppendOnly:
		return "已审校仅追加"
	case memory.RuleHotLineLimit:
		return "hot.md 行数"
	case memory.RuleLogAppendOnly:
		return "log.md 仅追加"
	default:
		return rule
	}
}

func (u *uiWidgets) startDistillFromUI(app UIController, weekly bool) {
	kind := memory.TaskDaily
	if weekly {
		kind = memory.TaskWeekly
	}
	u.startDistillTarget(app, memory.DistillStartOptions{Kind: kind}, weekly)
}

func (u *uiWidgets) startDistillTarget(app UIController, opts memory.DistillStartOptions, weekly bool) {
	u.distill.weekly = weekly
	u.distill.lastCommitted = nil
	u.distill.startedAt = time.Now()
	u.setPage(pageDistill)
	u.mem.startDistillWithOptions(app, u.requestInvalidate, opts)
	app.ShowToast("已启动整理 Agent")
}

func (u *uiWidgets) currentPromptOptions(snap MemorySnapshot) memory.DistillStartOptions {
	if u.distill.weekly {
		opts := memory.DistillStartOptions{Kind: memory.TaskWeekly}
		if w := findSelectedWeeklySummary(snap); w != nil && w.WeekKey != "" {
			opts.TargetWeek = w.WeekKey
		}
		return opts
	}
	opts := memory.DistillStartOptions{Kind: memory.TaskDaily}
	if d := findSelectedCalendarDay(snap); d != nil && !d.IsFuture {
		if d.UndistilledSessions > 0 {
			opts.TargetDate = d.DateKey
		} else if d.State == memory.DayStateMissingDaily {
			opts.TargetDate = d.DateKey
			opts.IncludeAlreadyDistilled = true
		}
	}
	return opts
}

func (u *uiWidgets) activeModelDisplayLabel(cfg config.NodeConfig, snap MemorySnapshot) string {
	modelID := cfg.Memory.AgentModel(cfg.Memory.AgentRunnerPreset)
	if modelID == "" {
		return "默认模型"
	}
	if snap.RunnerCatalog != nil {
		for _, m := range snap.RunnerCatalog.Models {
			if m.ID == modelID && strings.TrimSpace(m.Title) != "" {
				return strings.TrimSpace(m.Title)
			}
		}
	}
	return modelID
}

func (u *uiWidgets) activeThinkingDisplayLabel(cfg config.NodeConfig, snap MemorySnapshot) string {
	thinking := cfg.Memory.AgentThinkingLevel(cfg.Memory.AgentRunnerPreset)
	if thinking == "" {
		return "思考: 默认"
	}
	for _, opt := range snap.ActiveThinkingOptions {
		if strings.EqualFold(opt.ID, thinking) && strings.TrimSpace(opt.Title) != "" {
			return "思考: " + strings.TrimSpace(opt.Title)
		}
	}
	return "思考: " + thinking
}

func defaultCommitMessage(weekly bool, snap MemorySnapshot) string {
	if weekly {
		if tw := strings.TrimSpace(snap.Distill.AwaitingCommitTargetWeek); tw != "" {
			return "weekly: distill " + tw
		}
		return "weekly: distill"
	}
	if td := strings.TrimSpace(snap.Distill.AwaitingCommitTargetDate); td != "" {
		return "daily: distill " + td
	}
	return "daily: distill"
}

func (u *uiWidgets) layoutDistill(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot) layout.Dimensions {
	if !snap.Status.VaultExists {
		return u.layoutVaultOnboardingPage(gtx, th, p, app, cfg, snap, "整理")
	}
	ds := &u.distill

	// One-time initialization on entering Distill page.
	if !ds.pushInitialized {
		ds.push = cfg.Memory.AutoPushOnCommit
		ds.pushInitialized = true
	}
	if !ds.didInitLoad {
		ds.didInitLoad = true
		if len(snap.CalendarMonth.Days) == 0 && len(snap.WeeklySummaries) == 0 {
			u.mem.refreshCalendarAndBacklog(app, u.requestInvalidate)
		}
		if snap.RunnerCatalog == nil && !snap.IsLoadingRunnerCatalog {
			u.mem.refreshRunnerCatalog(app, u.requestInvalidate, false)
		}
	}

	u.asyncMu.Lock()
	if ds.pendingReset {
		ds.pendingReset = false
		ds.openFile = ""
	}
	if ds.pendingCommit != nil {
		ds.lastCommitted = ds.pendingCommit
		ds.pendingCommit = nil
		ds.openFile = ""
		ds.commitMsgEd.SetText("")
	}
	pendingCopy := ds.pendingCopyText
	ds.pendingCopyText = ""
	isCommitting := ds.committing
	u.asyncMu.Unlock()
	if pendingCopy != "" {
		u.copyText(gtx, app, pendingCopy, "已复制整理指令，可粘贴到任意 Agent 中运行")
	}

	running := snap.Distill.Running
	bfRunning := snap.BackfillQueue.IsRunning
	hasReview := !running && snap.Diff != nil && len(snap.Diff.ChangedFiles) > 0
	committed := !running && !hasReview && ds.lastCommitted != nil
	verify := effectiveVerifyReport(snap)
	verifyPassed := verify != nil && verify.Passed

	// Auto-expand terminal log when a run fails.
	if ds.lastRunning && !running {
		failed := (snap.Distill.LastRunSucceeded != nil && !*snap.Distill.LastRunSucceeded) ||
			(snap.Distill.LastExitCode != nil && *snap.Distill.LastExitCode != 0) ||
			(snap.Distill.HasResult && !snap.Distill.Succeeded)
		if failed {
			ds.logFolded = false
		}
		u.mem.refreshDiff(app, u.requestInvalidate)
	}
	ds.lastRunning = running

	selectedDay := findSelectedCalendarDay(snap)
	selectedWeek := findSelectedWeeklySummary(snap)

	if ds.modeBtns[0].Clicked(gtx) && !running {
		ds.weekly = false
	}
	if ds.modeBtns[1].Clicked(gtx) && !running {
		ds.weekly = true
	}

	activeTransportIdx := 0
	if cfg.Memory.NormalizedTransport() == config.MemoryTransportACP {
		activeTransportIdx = 1
	}
	if ds.transportBtns[0].Clicked(gtx) && !running && activeTransportIdx != 0 {
		_ = app.UpdateConfig(func(c *config.NodeConfig) {
			c.Memory.AgentRunnerTransport = config.MemoryTransportCLI
		})
		app.ShowToast("已切换接入协议：CLI")
		u.mem.refreshRunnerCatalog(app, u.requestInvalidate, false)
	}
	if ds.transportBtns[1].Clicked(gtx) && !running && activeTransportIdx != 1 {
		_ = app.UpdateConfig(func(c *config.NodeConfig) {
			c.Memory.AgentRunnerTransport = config.MemoryTransportACP
		})
		app.ShowToast("已切换接入协议：ACP")
		u.mem.refreshRunnerCatalog(app, u.requestInvalidate, false)
	}

	if ds.runnerDropBtn.Clicked(gtx) && !running {
		u.openDropdown(dropdownDistillRunner)
	}
	if ds.modelDropBtn.Clicked(gtx) && !running {
		u.openDropdown(dropdownMemoryModel)
	}
	if ds.modelRefreshBtn.Clicked(gtx) && !running {
		u.mem.refreshRunnerCatalog(app, u.requestInvalidate, true)
		app.ShowToast("正在刷新可用模型列表…")
	}
	if ds.thinkingDropBtn.Clicked(gtx) && !running {
		u.openDropdown(dropdownMemoryThinking)
	}
	if ds.copyPromptBtn.Clicked(gtx) {
		opts := u.currentPromptOptions(snap)
		go func() {
			prompt, err := app.MemoryCopyablePromptForTarget(opts)
			if err != nil {
				app.ShowErrorToast("获取整理指令失败: " + err.Error())
				return
			}
			if strings.TrimSpace(prompt) == "" {
				app.ShowErrorToast("未能生成整理指令")
				return
			}
			u.asyncMu.Lock()
			ds.pendingCopyText = prompt
			u.asyncMu.Unlock()
			u.requestInvalidate()
		}()
	}
	if ds.skillChipBtn.Clicked(gtx) || ds.schedJumpBtn.Clicked(gtx) {
		u.openSettingsSection(setSecRunner)
	}
	if ds.stopBtn.Clicked(gtx) {
		go func() {
			app.MemoryStopDistill()
			app.ShowToast("已停止外部 Agent，Vault 未提交改动已保留")
			u.requestInvalidate()
		}()
	}
	if (ds.fixGuardrailsBtn.Clicked(gtx) || ds.fixGuardrailsActionBtn.Clicked(gtx)) && !running {
		ds.lastCommitted = nil
		ds.startedAt = time.Now()
		u.mem.startFixGuardrails(app, u.requestInvalidate)
		app.ShowToast("已启动 AI 一键修复红线")
	}
	if ds.reverifyBtn.Clicked(gtx) {
		u.mem.refreshDiff(app, u.requestInvalidate)
		app.ShowToast("正在重新校验红线…")
	}
	if ds.bundleSessBtn.Clicked(gtx) {
		u.sessions.distillFilter = memory.DistillPending
		u.setPage(pageSessions)
	}
	if ds.bundleInbxBtn.Clicked(gtx) {
		u.setPage(pageInbox)
	}
	if ds.bundleLintBtn.Clicked(gtx) {
		u.kb.mode = "health"
		u.setPage(pageKnowledge)
	}
	if ds.logToggleBtn.Clicked(gtx) {
		ds.logFolded = !ds.logFolded
	}
	if ds.pushSwitchBtn.Clicked(gtx) {
		ds.push = !ds.push
	}
	if ds.discardBtn.Clicked(gtx) {
		go func() {
			if err := app.MemoryDiscardChanges(); err != nil {
				app.ShowErrorToast("放弃改动失败: " + err.Error())
				return
			}
			u.asyncMu.Lock()
			ds.pendingReset = true
			u.asyncMu.Unlock()
			app.ShowToast("已放弃 Vault 中的未提交改动")
			u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
		}()
	}
	if ds.commitBtn.Clicked(gtx) && verifyPassed && !isCommitting {
		u.commitDistillAsync(app, snap)
	}
	if ds.resetBtn.Clicked(gtx) {
		ds.lastCommitted = nil
		u.setPage(pageOverview)
	}

	// Determine primary CTA state and action
	type ctaMode int
	const (
		ctaStopBackfill ctaMode = iota
		ctaStopRun
		ctaCommit
		ctaCommitted
		ctaWeeklyTarget
		ctaDayTarget
		ctaDayMissing
		ctaBatchBacklog
		ctaGeneric
	)
	var activeCTA ctaMode
	ctaLabel := "运行今日整理"
	ctaIcon := iconPlay
	ctaRole := rolePrimary
	ctaDisabled := false

	switch {
	case bfRunning:
		activeCTA, ctaLabel, ctaIcon, ctaRole = ctaStopBackfill, "停止补齐", iconStop, roleSecondary
	case running:
		activeCTA, ctaLabel, ctaIcon, ctaRole = ctaStopRun, "停止", iconStop, roleSecondary
	case hasReview:
		activeCTA, ctaLabel, ctaIcon, ctaRole = ctaCommit, "提交并推进水位线", iconNone, rolePrimary
		ctaDisabled = !verifyPassed || isCommitting
	case committed:
		activeCTA, ctaLabel, ctaIcon, ctaRole = ctaCommitted, "今日已整理", iconCheck, roleSecondary
		ctaDisabled = true
	case ds.weekly && selectedWeek != nil:
		activeCTA = ctaWeeklyTarget
		if selectedWeek.HasWeeklyNote {
			ctaLabel = fmt.Sprintf("更新 %s 周复盘", selectedWeek.WeekKey)
		} else {
			ctaLabel = fmt.Sprintf("生成 %s 周复盘", selectedWeek.WeekKey)
		}
		ctaDisabled = selectedWeek.DailyNoteCount == 0 && selectedWeek.TotalSessions == 0
	case !ds.weekly && selectedDay != nil && selectedDay.UndistilledSessions > 0 && !selectedDay.IsFuture:
		activeCTA = ctaDayTarget
		if selectedDay.IsToday {
			ctaLabel = "运行今日整理"
		} else if selectedDay.HasDailyNote {
			ctaLabel = "增量补录 " + shortMonthDayCN(selectedDay.DateKey)
		} else {
			ctaLabel = "整理 " + shortMonthDayCN(selectedDay.DateKey)
		}
	case !ds.weekly && selectedDay != nil && selectedDay.State == memory.DayStateMissingDaily && !selectedDay.IsFuture:
		activeCTA, ctaIcon = ctaDayMissing, iconDoc
		ctaLabel = fmt.Sprintf("补写 %s Daily", shortMonthDayCN(selectedDay.DateKey))
	case !ds.weekly && snap.Status.UndistilledSessionCount > 0 && len(snap.RecentBacklogDays) > 1:
		activeCTA, ctaIcon = ctaBatchBacklog, iconWand
		workers := cfg.Memory.BatchConcurrency
		if workers < 1 {
			workers = config.DefaultBatchConcurrency
		}
		if workers > len(snap.RecentBacklogDays) {
			workers = len(snap.RecentBacklogDays)
		}
		if workers > 1 {
			ctaLabel = fmt.Sprintf("批量整理 (%d天 · %d线程)", len(snap.RecentBacklogDays), workers)
		} else {
			ctaLabel = fmt.Sprintf("逐日补齐 (%d天)", len(snap.RecentBacklogDays))
		}
	default:
		activeCTA = ctaGeneric
		if ds.weekly {
			ctaLabel = "运行每周升维"
		} else if snap.Status.UndistilledSessionCount > 0 {
			ctaLabel = "运行全部待整理"
		} else {
			ctaLabel = "运行今日整理"
		}
	}

	if ds.primaryBtn.Clicked(gtx) && !ctaDisabled {
		switch activeCTA {
		case ctaStopBackfill:
			u.mem.cancelBackfill(app, u.requestInvalidate)
		case ctaStopRun:
			go func() {
				app.MemoryStopDistill()
				app.ShowToast("已停止外部 Agent")
				u.requestInvalidate()
			}()
		case ctaCommit:
			u.commitDistillAsync(app, snap)
		case ctaWeeklyTarget:
			if selectedWeek != nil {
				u.startDistillTarget(app, memory.DistillStartOptions{
					Kind:       memory.TaskWeekly,
					TargetWeek: selectedWeek.WeekKey,
				}, true)
			}
		case ctaDayTarget:
			if selectedDay != nil {
				u.startDistillTarget(app, memory.DistillStartOptions{
					Kind:       memory.TaskDaily,
					TargetDate: selectedDay.DateKey,
				}, false)
			}
		case ctaDayMissing:
			if selectedDay != nil {
				u.startDistillTarget(app, memory.DistillStartOptions{
					Kind:                    memory.TaskDaily,
					TargetDate:              selectedDay.DateKey,
					IncludeAlreadyDistilled: true,
				}, false)
			}
		case ctaBatchBacklog:
			keys := make([]string, 0, len(snap.RecentBacklogDays))
			for _, d := range snap.RecentBacklogDays {
				if d.DateKey != "" {
					keys = append(keys, d.DateKey)
				}
			}
			conc := cfg.Memory.BatchConcurrency
			if conc < 1 {
				conc = config.DefaultBatchConcurrency
			}
			u.mem.startBackfill(app, u.requestInvalidate, memory.BackfillStartOptions{
				Keys:        keys,
				IsWeekly:    false,
				Concurrency: conc,
				PushAtEnd:   ds.push,
			})
		case ctaGeneric:
			u.startDistillFromUI(app, ds.weekly)
		}
	}

	stepState := func(n int) string {
		if committed {
			return "done"
		}
		if hasReview {
			if n <= 3 {
				return "done"
			}
			return "active"
		}
		if running {
			if n == 1 {
				return "done"
			}
			if n == 2 {
				return "active"
			}
			return "wait"
		}
		if n == 1 {
			return "ready"
		}
		return "wait"
	}

	pendingInbox := countPendingInbox(snap.Inbox)
	errs, warns, _ := countLintErrorsAndWarnings(snap.Lint)
	rawCount := 0
	if snap.Lint != nil {
		rawCount = len(snap.Lint.UnprocessedRaw)
	}
	wmText := "尚未整理"
	if snap.Status.LastDailyCursorMs > 0 {
		wmText = formatFullMs(snap.Status.LastDailyCursorMs)
	}

	var sections []layout.Widget
	// Watermark + Runner card
	sections = append(sections, func(gtx layout.Context) layout.Dimensions {
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(18), Right: unit.Dp(18), Top: unit.Dp(16), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						trackCol := withAlpha(p.StatusInfoText, 0x99)
						trackLabel := fmt.Sprintf("%d 条会话待整理", snap.Status.UndistilledSessionCount)
						if ds.weekly {
							trackLabel = "近 7 天"
						}
						if committed {
							trackCol = p.StatusSafeText
							trackLabel = ""
						}
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, "水位线", 10.8, font.Normal, p.TextTertiary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, wmText, 13, font.SemiBold, p.TextPrimary)
									}),
								)
							}),
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(14), Right: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Stack{Alignment: layout.Center}.Layout(gtx,
										layout.Expanded(func(gtx layout.Context) layout.Dimensions {
											return drawMeterTrack(gtx, p, 1, 3, trackCol)
										}),
										layout.Stacked(func(gtx layout.Context) layout.Dimensions {
											if trackLabel == "" {
												return layout.Dimensions{}
											}
											return drawSurfaceBoxStroke(gtx, p.SurfaceCard, color.NRGBA{}, 0, 999, func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(8), Top: unit.Dp(1), Bottom: unit.Dp(1)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineLabel(gtx, th, trackLabel, 10.8, font.Medium, p.StatusInfoText)
												})
											})
										}),
									)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical, Alignment: layout.End}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, "现在", 10.8, font.Normal, p.TextTertiary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, time.Now().Format("15:04"), 13, font.SemiBold, p.TextPrimary)
									}),
								)
							}),
						)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(18), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							transBtns := []*widget.Clickable{&ds.transportBtns[0], &ds.transportBtns[1]}
							modelLbl := u.activeModelDisplayLabel(cfg, snap)
							thinkingLbl := u.activeThinkingDisplayLabel(cfg, snap)
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, "执行器", 11.2, font.Medium, p.TextSecondary)
										}),
										layout.Rigid(layout.Spacer{Width: 8}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											if running {
												return drawDisabledIconPillButton(gtx, th, p, iconTerminal, memoryRunnerLabel(cfg.Memory.AgentRunnerPreset), roleSecondary, true)
											}
											return drawDropdownTrigger(gtx, th, p, &ds.runnerDropBtn, iconTerminal, memoryRunnerLabel(cfg.Memory.AgentRunnerPreset))
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawCapsuleSegmented(gtx, th, p, transBtns, []string{"CLI", "ACP"}, activeTransportIdx, 26)
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											if running {
												return drawDisabledIconPillButton(gtx, th, p, iconCpu, modelLbl, roleSecondary, true)
											}
											return drawDropdownTrigger(gtx, th, p, &ds.modelDropBtn, iconCpu, modelLbl)
										}),
										layout.Rigid(layout.Spacer{Width: 4}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											if snap.IsLoadingRunnerCatalog {
												return layout.Inset{Left: unit.Dp(4), Right: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawSmallSpinner(gtx, p, 12, false)
												})
											}
											return drawTinyIconBtn(gtx, p, &ds.modelRefreshBtn, iconRefresh, p.TextSecondary)
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											if running {
												return drawDisabledIconPillButton(gtx, th, p, iconSparkles, thinkingLbl, roleSecondary, true)
											}
											return drawDropdownTrigger(gtx, th, p, &ds.thinkingDropBtn, iconSparkles, thinkingLbl)
										}),
										layout.Flexed(1, drawFlexSpacer),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawIconPillButton(gtx, th, p, &ds.copyPromptBtn, iconCopy, "复制指令手动运行", roleQuiet, true)
										}),
									)
								}),
								layout.Rigid(layout.Spacer{Height: 7}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									var row2 []layout.FlexChild
									row2 = append(row2,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawVecIcon(gtx, iconTerminal, 11, p.TextTertiary)
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineMono(gtx, th, memoryRunnerCommandPreview(cfg.Memory), 10.8, font.Normal, p.TextTertiary)
										}),
									)
									if snap.WikiSkill.ActiveSkill != nil {
										lbl := "Skill: " + snap.WikiSkill.ActiveSkill.Name
										if snap.WikiSkill.ActiveSkill.IsCustom {
											lbl += " (自定义)"
										}
										row2 = append(row2,
											layout.Rigid(layout.Spacer{Width: 8}.Layout),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawPillButton(gtx, th, p, &ds.skillChipBtn, lbl, roleQuiet, true)
											}),
										)
									}
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx, row2...)
								}),
							)
						})
					})
				}),
			)
		})
	})

	// Backfill queue banner
	if backfillQueueVisible(snap.BackfillQueue) {
		sections = append(sections, func(gtx layout.Context) layout.Dimensions {
			return u.drawBackfillQueueBanner(gtx, th, p, app, snap, hasReview)
		})
	}

	// Calendar card (Daily) or 12-week review list card (Weekly)
	if ds.weekly {
		sections = append(sections, func(gtx layout.Context) layout.Dimensions {
			return u.drawWeeklyListCard(gtx, th, p, app, cfg, snap, hasReview)
		})
	} else {
		sections = append(sections, func(gtx layout.Context) layout.Dimensions {
			return u.drawDistillCalendarCard(gtx, th, p, app, cfg, snap, hasReview)
		})
	}

	// Helper to render one numbered pipeline step
	renderStep := func(n int, title, sub string, body layout.Widget, badgeTxt string, badgeBg, badgeFg color.NRGBA) layout.Widget {
		st := stepState(n)
		return func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Start}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Top: unit.Dp(12), Right: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						sz := image.Pt(gtx.Dp(24), gtx.Dp(24))
						switch st {
						case "done":
							fillRoundedRect(gtx, sz, 12, p.StatusSafeText)
							gtx.Constraints.Min = sz
							gtx.Constraints.Max = sz
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawVecIcon(gtx, iconCheck, 12, p.SurfaceCard)
							})
						case "active":
							fillRoundedRect(gtx, sz, 12, p.SurfaceCard)
							strokeRoundedRect(gtx, sz, 12, p.ActionPrimary, 1.5)
							gtx.Constraints.Min = sz
							gtx.Constraints.Max = sz
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								if n == 2 && running {
									return drawSmallSpinner(gtx, p, 12, false)
								}
								return drawSingleLineMono(gtx, th, formatIntCompact(n), 11, font.SemiBold, p.TextPrimary)
							})
						default:
							fillRoundedRect(gtx, sz, 12, p.SurfaceCard)
							strokeRoundedRect(gtx, sz, 12, p.BorderStrong, 1.0)
							gtx.Constraints.Min = sz
							gtx.Constraints.Max = sz
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineMono(gtx, th, formatIntCompact(n), 11, font.SemiBold, p.TextTertiary)
							})
						}
					})
				}),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					var kids []layout.FlexChild
					kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawCardHead(gtx, th, p, title, sub, func(gtx layout.Context) layout.Dimensions {
							if badgeTxt == "" {
								return layout.Dimensions{}
							}
							return drawBadgePill(gtx, th, p, badgeTxt, badgeBg, badgeFg)
						})
					}))
					if body != nil {
						kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Bottom: unit.Dp(14)}.Layout(gtx, body)
						}))
					}
					return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
					})
				}),
			)
		}
	}

	badgeForStep := func(n int) (string, color.NRGBA, color.NRGBA) {
		switch stepState(n) {
		case "done":
			return "完成", p.StatusSafeFill, p.StatusSafeText
		case "active":
			return "进行中", p.StatusInfoFill, p.StatusInfoText
		case "ready":
			return "就绪", p.StatusNeutralFill, p.StatusNeutralText
		default:
			return "", color.NRGBA{}, color.NRGBA{}
		}
	}

	// Step 1: Bundle
	s1b, s1bg, s1fg := badgeForStep(1)
	bSub := "prism-memory prepare-daily · 确定性、0 Token"
	if ds.weekly {
		bSub = "prism-memory prepare-weekly · 确定性、0 Token"
	}
	sections = append(sections, renderStep(1, "准备原料包", bSub, func(gtx layout.Context) layout.Dimensions {
		if stepState(1) == "done" {
			txt := fmt.Sprintf("%d 条会话 · %d 条收件箱 · %d 份 Raw · 体检 %d 错误 / %d 提醒", snap.Status.UndistilledSessionCount, pendingInbox, rawCount, errs, warns)
			if ds.weekly {
				txt = "近 7 天 Daily 笔记 · 灵感种子 · log.md 最近记录"
			}
			return drawSingleLineLabel(gtx, th, txt, 12, font.Normal, p.TextSecondary)
		}
		bRow := func(btn *widget.Clickable, ic vecIcon, mainTxt, subTxt string) layout.FlexChild {
			return layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				inner := func(gtx layout.Context) layout.Dimensions {
					bg := p.SurfaceBase
					if btn != nil && btn.Hovered() {
						pointer.CursorPointer.Add(gtx.Ops)
						bg = p.SurfaceCardHover
					}
					return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							kids := []layout.FlexChild{
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, ic, 13.5, p.TextTertiary) }),
								layout.Rigid(layout.Spacer{Width: 10}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, mainTxt, 12.2, font.Medium, p.TextPrimary)
								}),
								layout.Rigid(layout.Spacer{Width: 10}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, subTxt, 11.2, font.Normal, p.TextTertiary)
								}),
							}
							if btn != nil {
								kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconChevronRight, 12.5, p.TextTertiary) }))
							}
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx, kids...)
						})
					})
				}
				if btn == nil {
					return inner(gtx)
				}
				return btn.Layout(gtx, inner)
			})
		}
		var rows []layout.FlexChild
		if ds.weekly && selectedWeek != nil {
			trail := fmt.Sprintf("无 Daily，按 %d 条会话兜底", selectedWeek.TotalSessions)
			if selectedWeek.DailyNoteCount > 0 {
				trail = fmt.Sprintf("%d 篇 Daily 笔记", selectedWeek.DailyNoteCount)
			}
			rows = append(rows,
				bRow(nil, iconCalendar, fmt.Sprintf("%s（%s ~ %s）", selectedWeek.WeekKey, selectedWeek.StartDateKey, selectedWeek.EndDateKey), trail),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				bRow(nil, iconSparkles, "灵感种子", "从 Daily 的「想法」收集"),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				bRow(nil, iconDoc, "log.md 最近 40 行", "用于周回顾"),
			)
		} else if !ds.weekly && selectedDay != nil && !selectedDay.IsToday && selectedDay.UndistilledSessions > 0 {
			modeHint := fmt.Sprintf("新建 %s.md", selectedDay.DateKey)
			if selectedDay.HasDailyNote {
				modeHint = fmt.Sprintf("增量合并到 %s.md", selectedDay.DateKey)
			}
			rows = append(rows,
				bRow(&ds.bundleSessBtn, iconCalendar, fmt.Sprintf("%s · %d 条未整理会话", selectedDay.DateKey, selectedDay.UndistilledSessions), modeHint),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				bRow(&ds.bundleInbxBtn, iconInbox, fmt.Sprintf("%d 条候选记忆", pendingInbox), "待处理收件箱条目"),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				bRow(nil, iconArchive, fmt.Sprintf("%d 份 00-Raw 原料", rawCount), "只读摄入"),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				bRow(&ds.bundleLintBtn, iconPulse, fmt.Sprintf("体检 %d 错误 · %d 提醒", errs, warns), "随原料包交给 Agent 修复"),
			)
		} else {
			rows = append(rows,
				bRow(&ds.bundleSessBtn, iconChat, fmt.Sprintf("%d 条未整理会话", snap.Status.UndistilledSessionCount), "点击筛选未整理会话"),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				bRow(&ds.bundleInbxBtn, iconInbox, fmt.Sprintf("%d 条候选记忆", pendingInbox), "待处理收件箱条目"),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				bRow(nil, iconArchive, fmt.Sprintf("%d 份 00-Raw 原料", rawCount), "只读摄入"),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				bRow(&ds.bundleLintBtn, iconPulse, fmt.Sprintf("体检 %d 错误 · %d 提醒", errs, warns), "随原料包交给 Agent 修复"),
			)
		}
		return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
		})
	}, s1b, s1bg, s1fg))

	// Step 2: Agent execution with dark terminal log + worker log tabs
	s2b, s2bg, s2fg := badgeForStep(2)
	workerKeys := collectWorkerLogKeys(snap.BackfillQueue)
	selectedWorkerKey := ""
	if len(workerKeys) > 0 {
		selectedWorkerKey = snap.BackfillQueue.SelectedLogDate
		found := false
		for _, k := range workerKeys {
			if k == selectedWorkerKey {
				found = true
				break
			}
		}
		if !found {
			selectedWorkerKey = workerKeys[0]
		}
	}
	termBox := func(gtx layout.Context) layout.Dimensions {
		logText := strings.TrimSpace(snap.Distill.Log)
		if selectedWorkerKey != "" && len(snap.BackfillQueue.WorkerLogs) > 0 {
			if wl, ok := snap.BackfillQueue.WorkerLogs[selectedWorkerKey]; ok && strings.TrimSpace(wl) != "" {
				logText = strings.TrimSpace(wl)
			}
		}
		if logText == "" && snap.Distill.LastRun != nil {
			logText = fmt.Sprintf("上次运行: %s · exit %d", memoryRunnerLabel(snap.Distill.LastRun.Runner), snap.Distill.LastRun.ExitCode)
		}
		if logText == "" && running {
			logText = "正在准备原料包并启动外部 Agent…"
		}
		lines := strings.Split(logText, "\n")
		elapsed := ""
		if running && !ds.startedAt.IsZero() {
			elapsed = formatClockDuration(time.Since(ds.startedAt))
		}
		return drawSurfaceBoxStroke(gtx, p.TermBg, p.TermBorder, 0.75, 10, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(6), Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconTerminal, 12, p.TermMuted) }),
							layout.Rigid(layout.Spacer{Width: 6}.Layout),
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								if len(workerKeys) == 0 {
									return drawSingleLineMono(gtx, th, memoryRunnerCommandPreview(cfg.Memory), 10.8, font.Normal, p.TermMuted)
								}
								return ds.workerTabsList.Layout(gtx, len(workerKeys), func(gtx layout.Context, i int) layout.Dimensions {
									key := workerKeys[i]
									isSel := key == selectedWorkerKey
									shortKey := key
									if !snap.BackfillQueue.IsWeekly {
										shortKey = shortDateSuffix(key)
									}
									btn := u.getBtn(ds.workerLogBtns, key)
									if btn.Clicked(gtx) {
										u.mem.selectBackfillLogDate(app, u.requestInvalidate, key)
									}
									bg := color.NRGBA{}
									fg := p.TermMuted
									if isSel {
										bg = rgb(0x3A3835)
										fg = rgb(0xFFFFFF)
									}
									return layout.Inset{Right: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											if btn.Hovered() {
												pointer.CursorPointer.Add(gtx.Ops)
											}
											return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 10, func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Left: unit.Dp(7), Right: unit.Dp(7), Top: unit.Dp(2), Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineMono(gtx, th, shortKey, 10.5, font.Medium, fg)
												})
											})
										})
									})
								})
							}),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineMono(gtx, th, elapsed, 10.8, font.Normal, p.TermMuted)
							}),
						)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					sz := image.Pt(gtx.Constraints.Max.X, 1)
					fillRoundedRect(gtx, sz, 0, p.TermBorder)
					return layout.Dimensions{Size: sz}
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					gtx.Constraints.Max.Y = gtx.Dp(220)
					return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(8), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawScrollList(gtx, th, p, &ds.logList, len(lines), func(gtx layout.Context, i int) layout.Dimensions {
							l := lines[i]
							col := p.TermText
							if strings.HasPrefix(strings.TrimSpace(l), "›") {
								col = p.TermCmd
							} else if strings.Contains(l, "✓") || strings.Contains(l, "PASS") {
								col = p.TermOK
							}
							return drawMonoLabel(gtx, th, l, 11, font.Normal, col)
						})
					})
				}),
			)
		})
	}
	summaryLogLine := func() string {
		if snap.Distill.LastRunSucceeded != nil && *snap.Distill.LastRunSucceeded {
			return "完成 · exit 0 · 查看日志"
		}
		if snap.Distill.LastExitCode != nil && *snap.Distill.LastExitCode != 0 {
			return fmt.Sprintf("失败 · 退出码 %d · 查看日志", *snap.Distill.LastExitCode)
		}
		if snap.Distill.HasResult && !snap.Distill.Succeeded {
			if snap.Distill.ExitCode != 0 {
				return fmt.Sprintf("失败 · 退出码 %d · 查看日志", snap.Distill.ExitCode)
			}
			return "未通过校验 · 查看日志"
		}
		if ds.logFolded {
			return "展开执行日志"
		}
		return "收起执行日志"
	}
	sections = append(sections, renderStep(2, "Agent 编译", fmt.Sprintf("%s 在 Vault 内编辑笔记 · 零内置 API 费用", cfg.Memory.RunnerDisplayLabel()), func(gtx layout.Context) layout.Dimensions {
		st := stepState(2)
		if st == "wait" && len(workerKeys) == 0 {
			return drawSingleLineLabel(gtx, th, "Agent 先读 Vault 的 AGENTS.md，按需下钻 prism-sessions outline / excerpt，只在 Vault 内写入。", 11.8, font.Normal, p.TextTertiary)
		}
		if st == "active" {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(termBox),
				layout.Rigid(layout.Spacer{Height: 8}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, "可以离开此页，完成后会自动更新", 11.5, font.Normal, p.TextTertiary)
						}),
						layout.Flexed(1, drawFlexSpacer),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawIconPillButton(gtx, th, p, &ds.stopBtn, iconStop, "停止", roleQuietDestructive, true)
						}),
					)
				}),
			)
		}
		chev := iconChevronRight
		if !ds.logFolded {
			chev = iconChevronDown
		}
		var kids []layout.FlexChild
		kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return ds.logToggleBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				if ds.logToggleBtn.Hovered() {
					pointer.CursorPointer.Add(gtx.Ops)
				}
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, chev, 11.5, p.TextTertiary) }),
					layout.Rigid(layout.Spacer{Width: 5}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, summaryLogLine(), 11.8, font.Medium, p.TextSecondary)
					}),
				)
			})
		}))
		if !ds.logFolded || len(workerKeys) > 0 && bfRunning {
			kids = append(kids, layout.Rigid(layout.Spacer{Height: 8}.Layout), layout.Rigid(termBox))
		}
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
	}, s2b, s2bg, s2fg))

	// Step 3: 5-rule Guardrail Verification + violations box
	violationsByRule := make(map[string]string)
	if verify != nil {
		for _, v := range verify.Violations {
			violationsByRule[v.Rule] = v.Message
		}
	}
	isChecked := hasReview || committed || verify != nil
	s3Badge, s3bg, s3fg := "", color.NRGBA{}, color.NRGBA{}
	if isChecked {
		passedCount := 5 - len(violationsByRule)
		if passedCount < 0 {
			passedCount = 0
		}
		if verifyPassed || len(violationsByRule) == 0 {
			s3Badge, s3bg, s3fg = fmt.Sprintf("%d/5 通过", passedCount), p.StatusSafeFill, p.StatusSafeText
		} else {
			s3Badge, s3bg, s3fg = fmt.Sprintf("%d/5 通过", passedCount), p.StatusDangerFill, p.StatusDangerText
		}
	}
	hotCount := snap.Status.HotLineCount
	if verify != nil && verify.HotLineCount > 0 {
		hotCount = verify.HotLineCount
	}
	hotMax := maxInt(snap.Status.HotMaxLines, cfg.Memory.HotMaxLines)
	if hotMax <= 0 {
		hotMax = 50
	}
	guardrails := [5][3]string{
		{memory.RuleRawReadOnly, "00-Raw/ 只读", "无改/删/重命名"},
		{memory.RuleLearningProtected, "Learning/ 保护", "无删除或重命名"},
		{memory.RuleReviewedAppendOnly, "已审校仅追加", "仅追加无删改"},
		{memory.RuleHotLineLimit, "hot.md 行数", fmt.Sprintf("%d / %d 行", hotCount, hotMax)},
		{memory.RuleLogAppendOnly, "log.md 仅追加", "仅追加无删改"},
	}
	sections = append(sections, renderStep(3, "红线校验", "prism-memory verify-vault · 任一失败则禁止提交", func(gtx layout.Context) layout.Dimensions {
		var rows []layout.FlexChild
		for i := 0; i < len(guardrails); i += 3 {
			i := i
			var cols []layout.FlexChild
			for j := 0; j < 3; j++ {
				if j > 0 {
					cols = append(cols, layout.Rigid(layout.Spacer{Width: 6}.Layout))
				}
				if i+j >= len(guardrails) {
					cols = append(cols, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{} }))
					continue
				}
				g := guardrails[i+j]
				vMsg, failed := violationsByRule[g[0]]
				ic := iconShield
				icCol := p.TextTertiary
				sub := "等待校验"
				border := p.BorderSubtle
				if isChecked {
					if failed {
						ic = iconXCircle
						icCol = p.StatusDangerText
						sub = vMsg
						border = withAlpha(p.StatusDangerText, 0x66)
					} else {
						ic = iconCheckCircle
						icCol = p.StatusSafeText
						sub = g[2]
					}
				}
				cols = append(cols, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return drawSurfaceBoxStroke(gtx, p.SurfaceBase, border, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Start}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: unit.Dp(1)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawVecIcon(gtx, ic, 13.5, icCol)
									})
								}),
								layout.Rigid(layout.Spacer{Width: 7}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, g[1], 11.8, font.Medium, p.TextPrimary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											subC := p.TextTertiary
											if isChecked && failed {
												subC = p.StatusDangerText
											}
											return drawSingleLineLabel(gtx, th, sub, 10.6, font.Normal, subC)
										}),
									)
								}),
							)
						})
					})
				}))
			}
			gap := unit.Dp(6)
			if i+3 >= len(guardrails) {
				gap = 0
			}
			rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Bottom: gap}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Horizontal}.Layout(gtx, cols...)
				})
			}))
		}

		// Guardrail violations box when verify failed
		if verify != nil && !verify.Passed {
			var vKids []layout.FlexChild
			for idx, v := range verify.Violations {
				v := v
				if idx > 0 {
					vKids = append(vKids, layout.Rigid(layout.Spacer{Height: 6}.Layout))
				}
				vKids = append(vKids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Start}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawBadgePill(gtx, th, p, guardrailRuleLabel(v.Rule), p.StatusDangerFill, p.StatusDangerText)
						}),
						layout.Rigid(layout.Spacer{Width: 8}.Layout),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							var tk []layout.FlexChild
							if strings.TrimSpace(v.Path) != "" {
								tk = append(tk, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, v.Path, 11.2, font.Medium, p.TextPrimary)
								}))
							}
							tk = append(tk, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, v.Message, 11.2, font.Normal, p.TextSecondary, 1.35, 3)
							}))
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx, tk...)
						}),
					)
				}))
			}
			if len(vKids) > 0 {
				vKids = append(vKids, layout.Rigid(layout.Spacer{Height: 8}.Layout))
			}
			vKids = append(vKids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					sz := image.Pt(gtx.Constraints.Max.X, 1)
					fillRoundedRect(gtx, sz, 0, withAlpha(p.StatusDangerText, 0x38))
					return layout.Dimensions{Size: sz}
				}),
				layout.Rigid(layout.Spacer{Height: 8}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if running {
								return drawDisabledIconPillButton(gtx, th, p, iconSparkles, "AI 一键修复红线", rolePrimary, true)
							}
							return drawIconPillButton(gtx, th, p, &ds.fixGuardrailsBtn, iconSparkles, "AI 一键修复红线", rolePrimary, true)
						}),
						layout.Rigid(layout.Spacer{Width: 8}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawPillButton(gtx, th, p, &ds.reverifyBtn, "重新校验", roleSecondary, true)
						}),
						layout.Flexed(1, drawFlexSpacer),
					)
				}),
			)
			rows = append(rows,
				layout.Rigid(layout.Spacer{Height: 8}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawSurfaceBoxStroke(gtx, withAlpha(p.StatusDangerFill, 0x80), withAlpha(p.StatusDangerText, 0x58), 0.5, 10, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx, vKids...)
						})
					})
				}),
			)
		}
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
	}, s3Badge, s3bg, s3fg))

	// Step 4: Diff Review & Commit
	s4b, s4bg, s4fg := badgeForStep(4)
	var step4Body layout.Widget
	if committed && ds.lastCommitted != nil {
		pushNote := "未推送（可在设置中开启自动推送）"
		if ds.push {
			pushNote = "已推送到远端"
		}
		step4Body = func(gtx layout.Context) layout.Dimensions {
			return drawAssistBox(gtx, th, p, "safe", iconCheckCircle,
				fmt.Sprintf("已提交 %s · 水位线已推进", ds.lastCommitted.CommitHash),
				fmt.Sprintf("归档 %d 条收件箱条目 · %s", ds.lastCommitted.AppliedInbox, pushNote),
				func(gtx layout.Context) layout.Dimensions {
					return drawPillButton(gtx, th, p, &ds.resetBtn, "完成", roleQuiet, true)
				})
		}
	} else if hasReview && snap.Diff != nil {
		diff := snap.Diff
		totalAdd, totalDel := 0, 0
		for _, f := range diff.Files {
			totalAdd += f.Additions
			totalDel += f.Deletions
		}
		vaultBranch := strings.TrimSpace(diff.Branch)
		if vaultBranch == "" {
			vaultBranch = "main"
		}
		step4Body = func(gtx layout.Context) layout.Dimensions {
			var fileRows []layout.FlexChild
			for i, f := range diff.Files {
				f := f
				if i > 0 {
					fileRows = append(fileRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }))
				}
				fbtn := u.getBtn(ds.diffFileBtns, f.Path)
				if fbtn.Clicked(gtx) {
					if ds.openFile == f.Path {
						ds.openFile = ""
					} else {
						ds.openFile = f.Path
					}
				}
				isOpen := ds.openFile == f.Path
				chev := iconChevronRight
				if isOpen {
					chev = iconChevronDown
				}
				fileRows = append(fileRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return fbtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						bg := p.SurfaceCard
						if fbtn.Hovered() {
							pointer.CursorPointer.Add(gtx.Ops)
							bg = p.SurfaceCardHover
						}
						return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(7), Bottom: unit.Dp(7)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								kids := []layout.FlexChild{
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, chev, 11, p.TextTertiary) }),
									layout.Rigid(layout.Spacer{Width: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, f.Path, 11.4, font.Normal, p.TextPrimary)
									}),
								}
								if f.IsNew {
									kids = append(kids, layout.Rigid(layout.Spacer{Width: 6}.Layout), layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawBadgePill(gtx, th, p, "新建", p.StatusInfoFill, p.StatusInfoText)
									}))
								}
								kids = append(kids,
									layout.Flexed(1, drawFlexSpacer),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, fmt.Sprintf("+%d", f.Additions), 11, font.Medium, p.StatusSafeText)
									}),
									layout.Rigid(layout.Spacer{Width: 8}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, fmt.Sprintf("−%d", f.Deletions), 11, font.Medium, p.StatusDangerText)
									}),
								)
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx, kids...)
							})
						})
					})
				}))
				if isOpen {
					rawLines := splitLinesDiff(f.Diff)
					lines := rawLines
					if len(lines) == 0 {
						lines = []string{"@@ " + f.Path + " @@", "（无文本差异预览）"}
					}
					if len(lines) > 200 {
						lines = append(lines[:200], fmt.Sprintf("…（已截断，共 %d 行）", len(rawLines)))
					}
					fileRows = append(fileRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
							return ds.diffHList.Layout(gtx, 1, func(gtx layout.Context, _ int) layout.Dimensions {
								var dkids []layout.FlexChild
								for _, dl := range lines {
									dl := dl
									bg, fg := color.NRGBA{}, p.TextSecondary
									if strings.HasPrefix(dl, "+") && !strings.HasPrefix(dl, "+++") {
										bg, fg = withAlpha(p.StatusSafeFill, 0x99), p.StatusSafeText
									} else if strings.HasPrefix(dl, "-") && !strings.HasPrefix(dl, "---") {
										bg, fg = withAlpha(p.StatusDangerFill, 0x99), p.StatusDangerText
									} else if strings.HasPrefix(dl, "@@") {
										fg = p.StatusInfoText
									}
									dkids = append(dkids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(1), Bottom: unit.Dp(1)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawSingleLineMono(gtx, th, condStr(dl == "", " ", dl), 10.8, font.Normal, fg)
											})
										})
									}))
								}
								return layout.Inset{Top: unit.Dp(4), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx, dkids...)
								})
							})
						})
					}))
				}
			}
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawSurfaceBoxStroke(gtx, p.SurfaceCard, p.BorderSubtle, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx, fileRows...)
					})
				}),
				layout.Rigid(layout.Spacer{Height: 10}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					defMsg := defaultCommitMessage(ds.weekly, snap)
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return drawTextInput(gtx, th, p, &ds.commitMsgEd, "提交说明（默认 "+defMsg+"）")
						}),
						layout.Rigid(layout.Spacer{Width: 12}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &ds.pushSwitchBtn, ds.push)
						}),
						layout.Rigid(layout.Spacer{Width: 6}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, "提交后推送到 "+vaultBranch, 11.8, font.Normal, p.TextSecondary)
						}),
					)
				}),
				layout.Rigid(layout.Spacer{Height: 10}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					var actions []layout.FlexChild
					actions = append(actions,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawPillButton(gtx, th, p, &ds.discardBtn, "放弃全部改动", roleQuietDestructive, true)
						}),
						layout.Flexed(1, drawFlexSpacer),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineMono(gtx, th, fmt.Sprintf("+%d −%d · %d 个文件", totalAdd, totalDel, len(diff.Files)), 11, font.Normal, p.TextTertiary)
						}),
						layout.Rigid(layout.Spacer{Width: 10}.Layout),
					)
					if !verifyPassed && verify != nil && !verify.Passed {
						actions = append(actions,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								if running {
									return drawDisabledIconPillButton(gtx, th, p, iconSparkles, "AI 一键修复红线", rolePrimary, false)
								}
								return drawIconPillButton(gtx, th, p, &ds.fixGuardrailsActionBtn, iconSparkles, "AI 一键修复红线", rolePrimary, false)
							}),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
						)
					}
					actions = append(actions, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						lbl := "提交并推进水位线"
						if !verifyPassed {
							lbl = "红线未通过（禁止提交）"
						}
						if isCommitting {
							lbl = "提交中…"
						}
						if !verifyPassed || isCommitting {
							return drawDisabledPillButton(gtx, th, p, lbl, rolePrimary, false)
						}
						return drawPillButton(gtx, th, p, &ds.commitBtn, lbl, rolePrimary, false)
					}))
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx, actions...)
				}),
			)
		}
	}
	sections = append(sections, renderStep(4, "审阅并提交", "Git 提交后推进水位线，收件箱条目标记归档", step4Body, s4b, s4bg, s4fg))

	// Run History Card
	sections = append(sections, func(gtx layout.Context) layout.Dimensions {
		var kids []layout.FlexChild
		kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			sub := "手动整理（可在设置中开启定时）"
			if cfg.Memory.ScheduledDistillEnabled {
				sub = memoryScheduleSummary(cfg.Memory)
			}
			return drawCardHead(gtx, th, p, "整理记录", sub, func(gtx layout.Context) layout.Dimensions {
				return drawPillButton(gtx, th, p, &ds.schedJumpBtn, "定时设置 ›", roleQuiet, true)
			})
		}))
		if len(snap.Runs) == 0 {
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(14), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, "暂无历史整理记录", 12, font.Normal, p.TextTertiary)
					})
				}),
			)
		}
		for _, r := range snap.Runs {
			r := r
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						ic := iconCheckCircle
						icCol := p.StatusSafeText
						if !r.Succeeded {
							ic = iconXCircle
							icCol = p.StatusDangerText
						}
						kindStr := memory.AgentTaskKind(r.Kind).DisplayTitle()
						if strings.TrimSpace(kindStr) == "" {
							kindStr = "每日"
						}
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, ic, 13.5, icCol) }),
							layout.Rigid(layout.Spacer{Width: 10}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								gtx.Constraints.Min.X = gtx.Dp(76)
								return drawSingleLineMono(gtx, th, formatRelativeMs(r.StartedAtMs), 11.2, font.Medium, p.TextPrimary)
							}),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBadgePill(gtx, th, p, kindStr, p.StatusNeutralFill, p.StatusNeutralText)
							}),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, fmt.Sprintf("%s · %s", memoryRunnerLabel(r.Runner), formatDurationSec(r.DurationSec)), 11.2, font.Normal, p.TextTertiary)
							}),
							layout.Flexed(1, drawFlexSpacer),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								if !r.Succeeded {
									return drawSingleLineLabel(gtx, th, condStr(r.ErrorSummary != "", r.ErrorSummary, "运行失败"), 11, font.Normal, p.StatusDangerText)
								}
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, fmt.Sprintf("%d 个文件 · 归档 %d", r.ChangedFileCount, r.AppliedInboxCount), 11, font.Normal, p.TextTertiary)
									}),
									layout.Rigid(layout.Spacer{Width: 10}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, r.CommitHash, 11, font.Normal, p.TextTertiary)
									}),
								)
							}),
						)
					})
				}),
			)
		}
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
		})
	})

	modeIdx := 0
	if ds.weekly {
		modeIdx = 1
	}
	modeBtnPtrs := []*widget.Clickable{&ds.modeBtns[0], &ds.modeBtns[1]}
	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawPageHeader(gtx, th, p, "整理", "把会话和收件箱编译进知识库 · 支持 CLI 与 ACP 协议，零内置 API 费用", func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawCapsuleSegmented(gtx, th, p, modeBtnPtrs, []string{"每日", "每周"}, modeIdx, 28)
					}),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if ctaDisabled {
							return drawDisabledIconPillButton(gtx, th, p, ctaIcon, ctaLabel, ctaRole, false)
						}
						return drawIconPillButton(gtx, th, p, &ds.primaryBtn, ctaIcon, ctaLabel, ctaRole, false)
					}),
				)
			})
		}),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return drawScrollList(gtx, th, p, &ds.list, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
				bottom := unit.Dp(12)
				if i == len(sections)-1 {
					bottom = unit.Dp(28)
				}
				return layout.Inset{Left: unit.Dp(28), Right: unit.Dp(28), Bottom: bottom}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawCenteredMaxWidth(gtx, 860, sections[i])
				})
			})
		}),
	)
}

func collectWorkerLogKeys(q memory.BackfillQueueState) []string {
	seen := make(map[string]bool)
	var keys []string
	add := func(k string) {
		if k != "" && !seen[k] {
			seen[k] = true
			keys = append(keys, k)
		}
	}
	if q.IsRunning && q.Concurrency > 1 {
		for _, k := range q.ActiveDates {
			add(k)
		}
		for k := range q.FailedDates {
			add(k)
		}
	}
	for k := range q.WorkerLogs {
		add(k)
	}
	sort.Strings(keys)
	return keys
}

func (u *uiWidgets) commitDistillAsync(app UIController, snap MemorySnapshot) {
	ds := &u.distill
	u.asyncMu.Lock()
	if ds.committing {
		u.asyncMu.Unlock()
		return
	}
	ds.committing = true
	u.asyncMu.Unlock()
	msg := strings.TrimSpace(ds.commitMsgEd.Text())
	if msg == "" {
		msg = defaultCommitMessage(ds.weekly, snap)
	}
	push := ds.push
	weekly := ds.weekly
	go func() {
		defer func() {
			u.asyncMu.Lock()
			ds.committing = false
			u.asyncMu.Unlock()
			u.requestInvalidate()
		}()
		resp, err := app.MemoryCommit(memory.CommitRequest{
			Message:          msg,
			Push:             push,
			MarkInboxApplied: true,
			Weekly:           weekly,
		})
		if err != nil {
			app.ShowErrorToast("提交失败: " + err.Error())
			return
		}
		if resp != nil && !resp.OK {
			app.ShowErrorToast("提交失败: " + resp.Error)
			return
		}
		u.asyncMu.Lock()
		ds.pendingCommit = resp
		u.asyncMu.Unlock()
		app.ShowToast("已提交并推进水位线")
		u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
	}()
}
