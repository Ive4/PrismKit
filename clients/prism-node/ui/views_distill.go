// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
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
	weekly     bool
	list       widget.List
	logList    widget.List
	openFile      string
	logFolded     bool
	push          bool
	startedAt     time.Time
	committing    bool
	pendingReset  bool
	pendingCommit *memory.CommitResponse

	modeBtns      [2]widget.Clickable
	primaryBtn    widget.Clickable
	stopBtn       widget.Clickable
	runnerDropBtn widget.Clickable
	copyPromptBtn   widget.Clickable
	skillChipBtn    widget.Clickable
	schedJumpBtn    widget.Clickable
	bundleSessBtn   widget.Clickable
	bundleInbxBtn widget.Clickable
	bundleLintBtn widget.Clickable
	logToggleBtn  widget.Clickable
	diffFileBtns  map[string]*widget.Clickable
	commitMsgEd   widget.Editor
	pushSwitchBtn widget.Clickable
	discardBtn    widget.Clickable
	commitBtn     widget.Clickable
	resetBtn      widget.Clickable
	lastCommitted *memory.CommitResponse
}

func (ds *distillViewState) init() {
	ds.list.Axis = layout.Vertical
	ds.logList.Axis = layout.Vertical
	ds.diffFileBtns = make(map[string]*widget.Clickable)
	ds.commitMsgEd.SingleLine = true
	ds.logFolded = true
}

func (u *uiWidgets) startDistillFromUI(app UIController, weekly bool) {
	u.distill.weekly = weekly
	u.distill.lastCommitted = nil
	u.distill.startedAt = time.Now()
	u.setPage(pageDistill)
	go func() {
		if err := app.MemoryStartDistill(weekly); err != nil {
			app.ShowErrorToast("启动整理失败: " + err.Error())
			return
		}
		app.ShowToast("已启动整理 Agent")
		u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
	}()
}

func (u *uiWidgets) layoutDistill(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot) layout.Dimensions {
	if !snap.Status.VaultExists {
		return u.layoutVaultOnboardingPage(gtx, th, p, app, cfg, snap, "整理")
	}
	ds := &u.distill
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
	isCommitting := ds.committing
	u.asyncMu.Unlock()

	running := snap.Distill.Running
	hasReview := !running && snap.Diff != nil && len(snap.Diff.ChangedFiles) > 0
	committed := !running && !hasReview && ds.lastCommitted != nil

	if ds.modeBtns[0].Clicked(gtx) && !running {
		ds.weekly = false
	}
	if ds.modeBtns[1].Clicked(gtx) && !running {
		ds.weekly = true
	}
	if ds.runnerDropBtn.Clicked(gtx) {
		u.openDropdown(dropdownDistillRunner)
	}
	if ds.copyPromptBtn.Clicked(gtx) {
		prompt := memory.BuildCopyablePrompt(ds.weekly, cfg.Memory.VaultPath, snap.WikiSkill.ActiveSkill)
		if prompt == "" {
			prompt = "请运行 prism-memory prepare-daily --json 并按 AGENTS.md 完成今日整理。"
		}
		u.copyText(gtx, app, prompt, "已复制整理指令，可粘贴到任意 Agent 中运行")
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
	if ds.primaryBtn.Clicked(gtx) {
		if running {
			go func() {
				app.MemoryStopDistill()
				app.ShowToast("已停止外部 Agent")
				u.requestInvalidate()
			}()
		} else if hasReview {
			u.commitDistillAsync(app, cfg)
		} else {
			u.startDistillFromUI(app, ds.weekly)
		}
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
	if ds.commitBtn.Clicked(gtx) {
		u.commitDistillAsync(app, cfg)
	}
	if ds.resetBtn.Clicked(gtx) {
		ds.lastCommitted = nil
		u.setPage(pageOverview)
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
						return layout.Inset{Left: unit.Dp(18), Right: unit.Dp(16), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, "执行器", 11.2, font.Medium, p.TextSecondary)
								}),
								layout.Rigid(layout.Spacer{Width: 10}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawDropdownTrigger(gtx, th, p, &ds.runnerDropBtn, iconTerminal, memoryRunnerLabel(cfg.Memory.AgentRunnerPreset))
								}),
								layout.Rigid(layout.Spacer{Width: 10}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, memoryRunnerCommandPreview(cfg.Memory), 11, font.Normal, p.TextTertiary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									if snap.WikiSkill.ActiveSkill == nil {
										return layout.Dimensions{}
									}
									lbl := "Skill: " + snap.WikiSkill.ActiveSkill.Name
									if snap.WikiSkill.ActiveSkill.IsCustom {
										lbl += " (自定义)"
									}
									return layout.Inset{Left: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &ds.skillChipBtn, lbl, roleQuiet, true)
									})
								}),
								layout.Rigid(layout.Spacer{Width: 10}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawIconPillButton(gtx, th, p, &ds.copyPromptBtn, iconCopy, "复制指令手动运行", roleQuiet, true)
								}),
							)
						})
					})
				}),
			)
		})
	})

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
		return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				bRow(&ds.bundleSessBtn, iconChat, fmt.Sprintf("%d 条未整理会话", snap.Status.UndistilledSessionCount), "点击筛选未整理会话"),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				bRow(&ds.bundleInbxBtn, iconInbox, fmt.Sprintf("%d 条候选记忆", pendingInbox), "待处理收件箱条目"),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				bRow(nil, iconArchive, fmt.Sprintf("%d 份 00-Raw 原料", rawCount), "只读摄入"),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				bRow(&ds.bundleLintBtn, iconPulse, fmt.Sprintf("体检 %d 错误 · %d 提醒", errs, warns), "随原料包交给 Agent 修复"),
			)
		})
	}, s1b, s1bg, s1fg))

	// Step 2: Agent execution with dark terminal log
	s2b, s2bg, s2fg := badgeForStep(2)
	termBox := func(gtx layout.Context) layout.Dimensions {
		logText := strings.TrimSpace(snap.Distill.Log)
		if logText == "" && snap.Distill.LastRun != nil {
			logText = fmt.Sprintf("上次运行: %s · exit %d", memoryRunnerLabel(snap.Distill.LastRun.Runner), snap.Distill.LastRun.ExitCode)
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
								return drawSingleLineMono(gtx, th, memoryRunnerCommandPreview(cfg.Memory), 10.8, font.Normal, p.TermMuted)
							}),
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
					gtx.Constraints.Max.Y = gtx.Dp(210)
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
	sections = append(sections, renderStep(2, "Agent 编译", fmt.Sprintf("%s 在 Vault 内编辑笔记 · 零内置 API 费用", memoryRunnerLabel(cfg.Memory.AgentRunnerPreset)), func(gtx layout.Context) layout.Dimensions {
		st := stepState(2)
		if st == "wait" {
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
		// Done -> foldable log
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
						return drawSingleLineLabel(gtx, th, condStr(ds.logFolded, "展开执行日志", "收起执行日志"), 11.8, font.Medium, p.TextSecondary)
					}),
				)
			})
		}))
		if !ds.logFolded {
			kids = append(kids, layout.Rigid(layout.Spacer{Height: 8}.Layout), layout.Rigid(termBox))
		}
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
	}, s2b, s2bg, s2fg))

	// Step 3: 5-rule Guardrail Verification
	verifyPassed := snap.Diff != nil && snap.Diff.VerifyReport.Passed
	violationsByRule := make(map[string]string)
	if snap.Diff != nil {
		for _, v := range snap.Diff.VerifyReport.Violations {
			violationsByRule[v.Rule] = v.Message
		}
	}
	s3Badge, s3bg, s3fg := "", color.NRGBA{}, color.NRGBA{}
	if hasReview || committed {
		if len(violationsByRule) == 0 {
			s3Badge, s3bg, s3fg = "5/5 通过", p.StatusSafeFill, p.StatusSafeText
		} else {
			s3Badge, s3bg, s3fg = fmt.Sprintf("%d 项违规", len(violationsByRule)), p.StatusDangerFill, p.StatusDangerText
		}
	}
	guardrails := [5][3]string{
		{memory.RuleRawReadOnly, "00-Raw/ 严格只读", "禁止修改、删除或重命名"},
		{memory.RuleLearningProtected, "Learning/ 资产保护", "禁止删除或重命名"},
		{memory.RuleReviewedAppendOnly, "reviewed: true 仅追加", "已审校笔记只能追加内容"},
		{memory.RuleHotLineLimit, fmt.Sprintf("hot.md ≤ %d 行", maxInt(snap.Status.HotMaxLines, 50)), fmt.Sprintf("当前 %d 行", snap.Status.HotLineCount)},
		{memory.RuleLogAppendOnly, "log.md 仅追加", "禁止改写历史记录"},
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
				if hasReview || committed {
					if failed {
						ic = iconXCircle
						icCol = p.StatusDangerText
						sub = vMsg
					} else {
						ic = iconCheckCircle
						icCol = p.StatusSafeText
						sub = g[2]
					}
				}
				cols = append(cols, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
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
											return drawSingleLineLabel(gtx, th, sub, 10.6, font.Normal, p.TextTertiary)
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
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
	}, s3Badge, s3bg, s3fg))

	// Step 4: Diff Review & Commit
	s4b, s4bg, s4fg := badgeForStep(4)
	var step4Body layout.Widget
	if committed && ds.lastCommitted != nil {
		step4Body = func(gtx layout.Context) layout.Dimensions {
			return drawAssistBox(gtx, th, p, "safe", iconCheckCircle,
				fmt.Sprintf("已提交 %s · 水位线已推进", ds.lastCommitted.CommitHash),
				fmt.Sprintf("归档 %d 条收件箱条目", ds.lastCommitted.AppliedInbox),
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
					lines := splitLinesDiff(f.Diff)
					if len(lines) == 0 {
						lines = []string{"@@ " + f.Path + " @@", "（无文本差异预览）"}
					}
					if len(lines) > 40 {
						lines = append(lines[:40], fmt.Sprintf("…（已截断，共 %d 行）", len(lines)))
					}
					var dkids []layout.FlexChild
					for _, dl := range lines {
						dl := dl
						bg, fg := p.SurfaceBase, p.TextSecondary
						if strings.HasPrefix(dl, "+") && !strings.HasPrefix(dl, "+++") {
							bg, fg = p.StatusSafeFill, p.StatusSafeText
						} else if strings.HasPrefix(dl, "-") && !strings.HasPrefix(dl, "---") {
							bg, fg = p.StatusDangerFill, p.StatusDangerText
						} else if strings.HasPrefix(dl, "@@") {
							fg = p.StatusInfoText
						}
						dkids = append(dkids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(1), Bottom: unit.Dp(1)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawMonoLabel(gtx, th, dl, 10.8, font.Normal, fg)
								})
							})
						}))
					}
					fileRows = append(fileRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(4), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx, dkids...)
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
					defMsg := "daily: distill " + time.Now().Format("2006-01-02")
					if ds.weekly {
						defMsg = "weekly: synthesize " + time.Now().Format("2006-01-02")
					}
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
							return drawSingleLineLabel(gtx, th, "提交后推送", 11.8, font.Normal, p.TextSecondary)
						}),
					)
				}),
				layout.Rigid(layout.Spacer{Height: 10}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawPillButton(gtx, th, p, &ds.discardBtn, "放弃全部改动", roleQuietDestructive, true)
						}),
						layout.Flexed(1, drawFlexSpacer),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineMono(gtx, th, fmt.Sprintf("+%d −%d · %d 个文件", totalAdd, totalDel, len(diff.Files)), 11, font.Normal, p.TextTertiary)
						}),
						layout.Rigid(layout.Spacer{Width: 12}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							lbl := "提交并推进水位线"
							if !verifyPassed {
								lbl = "红线未通过（禁止提交）"
							}
							if isCommitting {
								lbl = "提交中…"
							}
							return drawPillButton(gtx, th, p, &ds.commitBtn, lbl, rolePrimary, false)
						}),
					)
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
						kindStr := "每日"
						if r.Kind == "weekly" {
							kindStr = "每周"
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
			return drawPageHeader(gtx, th, p, "整理", "把会话和收件箱编译进知识库 · 复用本机已登录 CLI，零内置 API 费用", func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawCapsuleSegmented(gtx, th, p, modeBtnPtrs, []string{"每日", "每周"}, modeIdx, 28)
					}),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if running {
							return drawIconPillButton(gtx, th, p, &ds.primaryBtn, iconStop, "停止", roleSecondary, false)
						}
						if hasReview {
							return drawPillButton(gtx, th, p, &ds.primaryBtn, "提交并推进水位线", rolePrimary, false)
						}
						lbl := "运行今日整理"
						if ds.weekly {
							lbl = "运行每周升维"
						}
						return drawIconPillButton(gtx, th, p, &ds.primaryBtn, iconPlay, lbl, rolePrimary, false)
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

func (u *uiWidgets) commitDistillAsync(app UIController, cfg config.NodeConfig) {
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
		if ds.weekly {
			msg = "weekly: synthesize " + time.Now().Format("2006-01-02")
		} else {
			msg = "daily: distill " + time.Now().Format("2006-01-02")
		}
	}
	push := ds.push || cfg.Memory.AutoPushOnCommit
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
