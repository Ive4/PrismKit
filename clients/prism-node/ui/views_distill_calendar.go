// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"sort"
	"strconv"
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

type distillCalendarViewState struct {
	prevMonthBtn     widget.Clickable
	nextMonthBtn     widget.Clickable
	todayBtn         widget.Clickable
	batchBtn         widget.Clickable
	batchStopBtn     widget.Clickable
	concurrencyBtn   widget.Clickable
	dayBtns          map[string]*widget.Clickable
	dayNoteBtn       widget.Clickable
	dayDistillBtn    widget.Clickable
	daySessBtns      map[string]*widget.Clickable
	dayExpandBtn     widget.Clickable
	sessionsExpanded bool

	// Weekly review list controls
	showEmptyWeeks    bool
	toggleEmptyBtn    widget.Clickable
	weeklyBatchBtn    widget.Clickable
	weeklyStopBtn     widget.Clickable
	weeklyConcurBtn   widget.Clickable
	weekRowBtns       map[string]*widget.Clickable
	weekNoteBtns      map[string]*widget.Clickable
	weekDistillBtns   map[string]*widget.Clickable

	// Backfill queue banner controls
	bfStopBtn   widget.Clickable
	bfResumeBtn widget.Clickable
	bfClearBtn  widget.Clickable
	bfChipBtns  map[string]*widget.Clickable
	bfChipsList widget.List
}

func (cs *distillCalendarViewState) init() {
	cs.dayBtns = make(map[string]*widget.Clickable)
	cs.daySessBtns = make(map[string]*widget.Clickable)
	cs.weekRowBtns = make(map[string]*widget.Clickable)
	cs.weekNoteBtns = make(map[string]*widget.Clickable)
	cs.weekDistillBtns = make(map[string]*widget.Clickable)
	cs.bfChipBtns = make(map[string]*widget.Clickable)
	cs.bfChipsList.Axis = layout.Horizontal
}

func todayDateKeyLocal() string {
	return time.Now().Local().Format("2006-01-02")
}

func currentISOWeekKeyLocal() string {
	y, w := time.Now().Local().ISOWeek()
	return fmt.Sprintf("%04d-W%02d", y, w)
}

func shortMonthDayCN(dateKey string) string {
	parts := strings.Split(dateKey, "-")
	if len(parts) != 3 {
		return dateKey
	}
	m, errM := strconv.Atoi(parts[1])
	d, errD := strconv.Atoi(parts[2])
	if errM != nil || errD != nil {
		return dateKey
	}
	return fmt.Sprintf("%d月%d日", m, d)
}

func shortDateSuffix(dateKey string) string {
	if len(dateKey) >= 5 {
		return dateKey[len(dateKey)-5:]
	}
	return dateKey
}

func dayNumberLabel(dateKey string) string {
	parts := strings.Split(dateKey, "-")
	if len(parts) == 3 {
		if n, err := strconv.Atoi(parts[2]); err == nil {
			return strconv.Itoa(n)
		}
	}
	return dateKey
}

func effectiveCalendarYM(snap MemorySnapshot) (int, int) {
	if snap.CalendarMonth.Year > 0 && snap.CalendarMonth.Month >= 1 && snap.CalendarMonth.Month <= 12 {
		return snap.CalendarMonth.Year, snap.CalendarMonth.Month
	}
	if snap.CalendarYear > 0 && snap.CalendarMonthNum >= 1 && snap.CalendarMonthNum <= 12 {
		return snap.CalendarYear, snap.CalendarMonthNum
	}
	now := time.Now().Local()
	return now.Year(), int(now.Month())
}

func activeCalendarDateKey(snap MemorySnapshot) string {
	if strings.TrimSpace(snap.SelectedCalendarDate) != "" {
		return strings.TrimSpace(snap.SelectedCalendarDate)
	}
	return todayDateKeyLocal()
}

func findSelectedCalendarDay(snap MemorySnapshot) *memory.CalendarDaySummary {
	days := snap.CalendarMonth.Days
	if len(days) == 0 {
		return nil
	}
	target := activeCalendarDateKey(snap)
	for i := range days {
		if days[i].DateKey == target {
			return &days[i]
		}
	}
	for i := range days {
		if days[i].IsToday {
			return &days[i]
		}
	}
	return nil
}

func findSelectedWeeklySummary(snap MemorySnapshot) *memory.WeeklySummary {
	weeks := snap.WeeklySummaries
	if len(weeks) == 0 {
		return nil
	}
	target := strings.TrimSpace(snap.SelectedWeekKey)
	if target == "" {
		target = currentISOWeekKeyLocal()
	}
	for i := range weeks {
		if weeks[i].WeekKey == target {
			return &weeks[i]
		}
	}
	for i := range weeks {
		if weeks[i].IsCurrentWeek {
			return &weeks[i]
		}
	}
	return nil
}

func drawConcurrencyPill(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, concurrency int, disabled bool) layout.Dimensions {
	if concurrency < 1 {
		concurrency = config.DefaultBatchConcurrency
	}
	label := fmt.Sprintf("%d线程", concurrency)
	if disabled {
		return drawDisabledIconPillButton(gtx, th, p, iconBolt, label, roleSecondary, true)
	}
	return drawDropdownTrigger(gtx, th, p, btn, iconBolt, label)
}

func drawDisabledPillButton(gtx layout.Context, th *material.Theme, p Palette, text string, role buttonRole, small bool) layout.Dimensions {
	return drawDisabledIconPillButton(gtx, th, p, iconNone, text, role, small)
}

func drawDisabledIconPillButton(gtx layout.Context, th *material.Theme, p Palette, icon vecIcon, text string, role buttonRole, small bool) layout.Dimensions {
	bg, fg, border := p.FillSecondary, withAlpha(p.TextTertiary, 0xB8), p.BorderSubtle
	borderDp := float32(0.5)
	switch role {
	case rolePrimary:
		bg, fg, border, borderDp = p.FillSecondary, withAlpha(p.TextSecondary, 0xB8), p.BorderSubtle, 0.5
	case roleQuiet, roleQuietDestructive:
		bg, fg, borderDp = color.NRGBA{}, withAlpha(p.TextTertiary, 0x99), 0
	case roleDestructive:
		bg, fg, borderDp = withAlpha(p.ActionDestructive, 0x55), withAlpha(rgb(0xFFFFFF), 0xC8), 0
	}
	hDp := unit.Dp(32)
	padH := unit.Dp(15)
	fontSize := unit.Sp(12.5)
	iconSize := unit.Dp(13.5)
	if small {
		hDp = unit.Dp(26)
		padH = unit.Dp(11)
		fontSize = unit.Sp(11.5)
		iconSize = unit.Dp(12.5)
	}
	gtx.Constraints.Min = image.Point{}
	hPx := gtx.Dp(hDp)
	return drawSurfaceBoxStroke(gtx, bg, border, borderDp, hDp/2, func(gtx layout.Context) layout.Dimensions {
		gtx.Constraints.Min.Y = hPx
		gtx.Constraints.Max.Y = hPx
		return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: padH, Right: padH}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				var kids []layout.FlexChild
				if icon != iconNone {
					kids = append(kids,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawVecIcon(gtx, icon, iconSize, fg)
						}),
						layout.Rigid(layout.Spacer{Width: 5}.Layout),
					)
				}
				kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawSingleLineLabel(gtx, th, text, fontSize, font.Medium, fg)
				}))
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx, kids...)
			})
		})
	})
}

func drawTinyNavBtn(gtx layout.Context, p Palette, btn *widget.Clickable, icon vecIcon) layout.Dimensions {
	szPx := gtx.Dp(24)
	sz := image.Pt(szPx, szPx)
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
			fillRoundedRect(gtx, sz, 12, p.FillSecondaryHov)
		}
		gtx.Constraints.Min = sz
		gtx.Constraints.Max = sz
		return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return drawVecIcon(gtx, icon, 12, p.TextSecondary)
		})
	})
}

func drawStateDot(gtx layout.Context, dDp unit.Dp, col color.NRGBA, hollow bool) layout.Dimensions {
	d := gtx.Dp(dDp)
	sz := image.Pt(d, d)
	if hollow {
		strokeRoundedRect(gtx, sz, dDp/2, col, 1.3)
	} else {
		fillRoundedRect(gtx, sz, dDp/2, col)
	}
	return layout.Dimensions{Size: sz}
}

func (u *uiWidgets) drawDistillCalendarCard(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	app UIController,
	cfg config.NodeConfig,
	snap MemorySnapshot,
	hasUncommitted bool,
) layout.Dimensions {
	cs := &u.distill.cal
	year, month := effectiveCalendarYM(snap)
	cm := snap.CalendarMonth
	days := cm.Days
	backfillable := cm.BackfillableDayKeys()
	if len(backfillable) == 0 && len(snap.RecentBacklogDays) > 0 {
		for _, d := range snap.RecentBacklogDays {
			if d.DateKey != "" {
				backfillable = append(backfillable, d.DateKey)
			}
		}
		sort.Strings(backfillable)
	}
	now := time.Now().Local()
	isViewingCurrentMonth := now.Year() == year && int(now.Month()) == month
	activeKey := activeCalendarDateKey(snap)
	todayKey := todayDateKeyLocal()
	selectedDay := findSelectedCalendarDay(snap)

	running := snap.Distill.Running
	bfRunning := snap.BackfillQueue.IsRunning
	disableBatch := running || bfRunning || hasUncommitted

	if cs.prevMonthBtn.Clicked(gtx) {
		u.mem.shiftCalendarMonth(app, u.requestInvalidate, -1)
	}
	if cs.nextMonthBtn.Clicked(gtx) {
		u.mem.shiftCalendarMonth(app, u.requestInvalidate, 1)
	}
	if cs.todayBtn.Clicked(gtx) {
		u.mem.jumpCalendarToToday(app, u.requestInvalidate)
	}
	if cs.concurrencyBtn.Clicked(gtx) && !disableBatch {
		u.openDropdown(dropdownMemoryConcurrency)
	}
	if cs.batchStopBtn.Clicked(gtx) {
		u.mem.cancelBackfill(app, u.requestInvalidate)
	}
	if cs.batchBtn.Clicked(gtx) && !disableBatch && len(backfillable) > 0 {
		conc := cfg.Memory.BatchConcurrency
		if conc < 1 {
			conc = config.DefaultBatchConcurrency
		}
		u.mem.startBackfill(app, u.requestInvalidate, memory.BackfillStartOptions{
			Keys:        backfillable,
			IsWeekly:    false,
			Concurrency: conc,
			PushAtEnd:   u.distill.push,
		})
	}

	// Header subtitle matching Swift monthSubtitle
	totalInMonth := cm.TotalSessionsInMonth
	pendingCnt := len(cm.PendingDayKeys)
	missingCnt := len(cm.MissingDailyDayKeys)
	var subtitle string
	subCol := p.TextSecondary
	switch {
	case totalInMonth == 0:
		subtitle = "本月暂无有效会话"
	case pendingCnt == 0 && missingCnt == 0:
		subtitle = fmt.Sprintf("本月 %d 条会话 · 已全部整理", totalInMonth)
		subCol = p.StatusSafeText
	case pendingCnt == 0:
		subtitle = fmt.Sprintf("本月 %d 条会话 · %d 天缺每日复盘", totalInMonth, missingCnt)
	case missingCnt == 0:
		subtitle = fmt.Sprintf("本月 %d 条会话 · %d 天待整理", totalInMonth, pendingCnt)
	default:
		subtitle = fmt.Sprintf("本月 %d 条会话 · %d 待整理 · %d 缺复盘", totalInMonth, pendingCnt, missingCnt)
	}

	// Leading blank slots (Monday = 0 .. Sunday = 6)
	firstDay := time.Date(year, time.Month(month), 1, 0, 0, 0, 0, time.Local)
	leadingBlanks := (int(firstDay.Weekday()) + 6) % 7
	weekdays := [7]string{"一", "二", "三", "四", "五", "六", "日"}

	stateDotColor := func(st memory.DayDistillState) (color.NRGBA, bool) {
		switch st {
		case memory.DayStateDistilled:
			return p.StatusSafeText, false
		case memory.DayStatePartial:
			return p.StatusCheckText, false
		case memory.DayStateMissingDaily:
			return p.StatusCheckText, true
		case memory.DayStatePending:
			return p.StatusInfoText, false
		default:
			return color.NRGBA{}, false
		}
	}

	header := func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			var kids []layout.FlexChild
			// Month selector capsule
			kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawSurfaceBoxStroke(gtx, p.FillSecondary, color.NRGBA{}, 0, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(4), Right: unit.Dp(4), Top: unit.Dp(2), Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawTinyNavBtn(gtx, p, &cs.prevMonthBtn, iconChevronLeft)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								gtx.Constraints.Min.X = gtx.Dp(92)
								return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, fmt.Sprintf("%d 年 %d 月", year, month), 12.6, font.SemiBold, p.TextPrimary)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawTinyNavBtn(gtx, p, &cs.nextMonthBtn, iconChevronRight)
							}),
						)
					})
				})
			}))
			if !isViewingCurrentMonth || activeKey != todayKey {
				kids = append(kids,
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, &cs.todayBtn, "今天", roleQuiet, true)
					}),
				)
			}
			kids = append(kids,
				layout.Rigid(layout.Spacer{Width: 10}.Layout),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return drawSingleLineLabel(gtx, th, subtitle, 11.6, font.Normal, subCol)
				}),
			)
			if bfRunning && !snap.BackfillQueue.IsWeekly {
				q := snap.BackfillQueue
				txt := fmt.Sprintf("补齐中 %d/%d", q.FinishedCount(), q.TotalCount())
				if q.Concurrency > 1 {
					txt = fmt.Sprintf("并行补齐 %d/%d（%d线程）", q.FinishedCount(), q.TotalCount(), q.Concurrency)
				}
				kids = append(kids,
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSmallSpinner(gtx, p, 11, false)
					}),
					layout.Rigid(layout.Spacer{Width: 5}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineMono(gtx, th, txt, 11.2, font.Medium, p.StatusInfoText)
					}),
					layout.Rigid(layout.Spacer{Width: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, &cs.batchStopBtn, "停止", roleQuiet, true)
					}),
				)
			} else if len(backfillable) > 0 {
				if len(backfillable) > 1 {
					kids = append(kids,
						layout.Rigid(layout.Spacer{Width: 8}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawConcurrencyPill(gtx, th, p, &cs.concurrencyBtn, cfg.Memory.BatchConcurrency, disableBatch)
						}),
					)
				}
				conc := cfg.Memory.BatchConcurrency
				if conc < 1 {
					conc = config.DefaultBatchConcurrency
				}
				workers := conc
				if workers > len(backfillable) {
					workers = len(backfillable)
				}
				lbl := fmt.Sprintf("逐日补齐 (%d天)", len(backfillable))
				if len(backfillable) > 1 && workers > 1 {
					lbl = fmt.Sprintf("一键批量补齐 (%d天 · %d线程)", len(backfillable), workers)
				}
				kids = append(kids,
					layout.Rigid(layout.Spacer{Width: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if disableBatch {
							return drawDisabledIconPillButton(gtx, th, p, iconWand, lbl, roleSecondary, true)
						}
						return drawIconPillButton(gtx, th, p, &cs.batchBtn, iconWand, lbl, roleSecondary, true)
					}),
				)
			}
			return layout.Flex{Alignment: layout.Middle}.Layout(gtx, kids...)
		})
	}

	gridBody := func(gtx layout.Context) layout.Dimensions {
		var rows []layout.FlexChild
		// Weekday labels row
		var wdCols []layout.FlexChild
		for i, wd := range weekdays {
			if i > 0 {
				wdCols = append(wdCols, layout.Rigid(layout.Spacer{Width: 5}.Layout))
			}
			wd := wd
			wdCols = append(wdCols, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Top: unit.Dp(2), Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, wd, 10.8, font.Medium, p.TextTertiary)
					})
				})
			}))
		}
		rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Horizontal}.Layout(gtx, wdCols...)
		}))

		// Build slots slice (leading blanks + days)
		totalSlots := leadingBlanks + len(days)
		if totalSlots == 0 {
			rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Top: unit.Dp(18), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, "正在加载日历数据…", 11.8, font.Normal, p.TextTertiary)
					})
				})
			}))
		} else {
			numRows := (totalSlots + 6) / 7
			cellH := gtx.Dp(50)
			for r := 0; r < numRows; r++ {
				r := r
				rows = append(rows, layout.Rigid(layout.Spacer{Height: 5}.Layout))
				rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					var cols []layout.FlexChild
					for c := 0; c < 7; c++ {
						if c > 0 {
							cols = append(cols, layout.Rigid(layout.Spacer{Width: 5}.Layout))
						}
						idx := r*7 + c - leadingBlanks
						if idx < 0 || idx >= len(days) {
							cols = append(cols, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return layout.Dimensions{Size: image.Pt(gtx.Constraints.Max.X, cellH)}
							}))
							continue
						}
						day := days[idx]
						isSelected := day.DateKey == activeKey
						isBatchActive := snap.BackfillQueue.IsDateActive(day.DateKey)
						isBatchFailed := !snap.BackfillQueue.IsRunning && snap.BackfillQueue.IsDateFailed(day.DateKey)

						btn := u.getBtn(cs.dayBtns, day.DateKey)
						if btn.Clicked(gtx) && !day.IsFuture {
							cs.sessionsExpanded = false
							u.mem.selectCalendarDate(app, u.requestInvalidate, day.DateKey)
						}

						bg := p.SurfaceBase
						switch day.State {
						case memory.DayStateDistilled:
							bg = withAlpha(p.StatusSafeFill, 0x70)
						case memory.DayStatePartial:
							bg = withAlpha(p.StatusCheckFill, 0x85)
						case memory.DayStateMissingDaily:
							bg = withAlpha(p.StatusCheckFill, 0x55)
						case memory.DayStatePending:
							bg = withAlpha(p.StatusInfoFill, 0x65)
						}
						if isSelected {
							bg = withAlpha(p.StatusInfoFill, 0xA8)
						}
						if isBatchFailed {
							bg = withAlpha(p.StatusDangerFill, 0xA8)
						}
						if isBatchActive {
							bg = p.StatusInfoFill
						}

						border := p.BorderSubtle
						borderW := float32(0.5)
						if isSelected {
							border = p.ActionPrimary
							borderW = 1.5
						}
						if isBatchFailed {
							border = p.StatusDangerText
							borderW = 1.2
						}
						if isBatchActive {
							border = p.StatusInfoText
							borderW = 1.5
						}

						cols = append(cols, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							cellContent := func(gtx layout.Context) layout.Dimensions {
								drawBG := bg
								if !day.IsFuture && btn.Hovered() && !isSelected {
									pointer.CursorPointer.Add(gtx.Ops)
									drawBG = p.SurfaceCardHover
								} else if !day.IsFuture && btn.Hovered() {
									pointer.CursorPointer.Add(gtx.Ops)
								}
								numFg := p.TextPrimary
								if day.IsToday {
									numFg = p.OnActionPrimary
								} else if day.IsFuture {
									numFg = withAlpha(p.TextTertiary, 0x80)
								}
								numWt := font.Medium
								if day.IsToday || isSelected {
									numWt = font.SemiBold
								}
								return drawSurfaceBoxStroke(gtx, drawBG, border, borderW, 8, func(gtx layout.Context) layout.Dimensions {
									gtx.Constraints.Min.Y = cellH
									gtx.Constraints.Max.Y = cellH
									return layout.Inset{Left: unit.Dp(7), Right: unit.Dp(7), Top: unit.Dp(5), Bottom: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Axis: layout.Vertical, Spacing: layout.SpaceBetween}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														numStr := dayNumberLabel(day.DateKey)
														if day.IsToday {
															return drawSurfaceBoxStroke(gtx, p.ActionPrimary, color.NRGBA{}, 0, 8, func(gtx layout.Context) layout.Dimensions {
																return layout.Inset{Left: unit.Dp(5), Right: unit.Dp(5), Top: unit.Dp(1), Bottom: unit.Dp(1)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																	return drawSingleLineMono(gtx, th, numStr, 10.6, numWt, numFg)
																})
															})
														}
														return drawSingleLineMono(gtx, th, numStr, 11, numWt, numFg)
													}),
													layout.Flexed(1, drawFlexSpacer),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														if isBatchActive {
															return drawSmallSpinner(gtx, p, 9, false)
														}
														if isBatchFailed {
															return drawStateDot(gtx, 6, p.StatusDangerText, false)
														}
														dotC, hollow := stateDotColor(day.State)
														if dotC.A == 0 {
															return layout.Dimensions{}
														}
														return drawStateDot(gtx, 6, dotC, hollow)
													}),
												)
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												if day.TotalSessions > 0 {
													if day.State == memory.DayStatePartial {
														return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return drawSingleLineMono(gtx, th, strconv.Itoa(day.TotalSessions), 10.2, font.SemiBold, p.TextSecondary)
															}),
															layout.Rigid(layout.Spacer{Width: 2}.Layout),
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return drawSingleLineMono(gtx, th, fmt.Sprintf("+%d", day.UndistilledSessions), 10.2, font.SemiBold, p.StatusCheckText)
															}),
														)
													}
													tc := p.TextSecondary
													if day.State == memory.DayStateDistilled {
														tc = p.StatusSafeText
													} else if day.State == memory.DayStateMissingDaily {
														tc = p.StatusCheckText
													}
													return drawSingleLineMono(gtx, th, fmt.Sprintf("%d 条", day.TotalSessions), 10.2, font.Medium, tc)
												}
												if day.HasDailyNote {
													return drawSingleLineLabel(gtx, th, "日记", 10, font.Normal, p.TextTertiary)
												}
												return layout.Dimensions{}
											}),
										)
									})
								})
							}
							if day.IsFuture {
								return cellContent(gtx)
							}
							return btn.Layout(gtx, cellContent)
						}))
					}
					return layout.Flex{Axis: layout.Horizontal}.Layout(gtx, cols...)
				}))
			}
		}

		// Legend row
		legendItem := func(col color.NRGBA, hollow bool, label string) layout.FlexChild {
			return layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawStateDot(gtx, 6, col, hollow)
						}),
						layout.Rigid(layout.Spacer{Width: 4}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, label, 10.5, font.Normal, p.TextTertiary)
						}),
					)
				})
			})
		}
		rows = append(rows,
			layout.Rigid(layout.Spacer{Height: 10}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					legendItem(p.StatusSafeText, false, "已整理"),
					legendItem(p.StatusCheckText, false, "部分·迟到待补"),
					legendItem(p.StatusCheckText, true, "缺复盘"),
					legendItem(p.StatusInfoText, false, "待整理"),
					legendItem(p.BorderStrong, true, "无会话"),
					layout.Flexed(1, drawFlexSpacer),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, "点击日期查看并定向整理", 10.5, font.Normal, p.TextTertiary)
					}),
				)
			}),
		)

		return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
		})
	}

	var cardKids []layout.FlexChild
	cardKids = append(cardKids,
		layout.Rigid(header),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
		layout.Rigid(gridBody),
	)
	if selectedDay != nil {
		cardKids = append(cardKids,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return u.drawSelectedDayDetailStrip(gtx, th, p, app, snap, *selectedDay, hasUncommitted)
			}),
		)
	}
	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, cardKids...)
	})
}

func (u *uiWidgets) drawSelectedDayDetailStrip(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	app UIController,
	snap MemorySnapshot,
	day memory.CalendarDaySummary,
	hasUncommitted bool,
) layout.Dimensions {
	cs := &u.distill.cal
	entries := snap.SelectedDayEntries
	shown := entries
	if !cs.sessionsExpanded && len(shown) > 5 {
		shown = shown[:5]
	}

	// Device breakdown text
	type devKV struct {
		name  string
		count int
	}
	devs := make([]devKV, 0, len(day.DeviceBreakdown))
	for k, v := range day.DeviceBreakdown {
		if v > 0 {
			devs = append(devs, devKV{name: k, count: v})
		}
	}
	sort.Slice(devs, func(i, j int) bool {
		if devs[i].count != devs[j].count {
			return devs[i].count > devs[j].count
		}
		return devs[i].name < devs[j].name
	})
	devParts := make([]string, 0, len(devs))
	for _, kv := range devs {
		devParts = append(devParts, fmt.Sprintf("%s %d", kv.name, kv.count))
	}
	devText := strings.Join(devParts, " · ")

	disableAction := snap.Distill.Running || snap.BackfillQueue.IsRunning || hasUncommitted
	if cs.dayNoteBtn.Clicked(gtx) && day.DailyNotePath != "" {
		u.openNoteByPath(day.DailyNotePath)
	}
	if cs.dayDistillBtn.Clicked(gtx) && !disableAction && !day.IsFuture {
		if day.UndistilledSessions > 0 {
			u.startDistillTarget(app, memory.DistillStartOptions{
				Kind:       memory.TaskDaily,
				TargetDate: day.DateKey,
			}, false)
		} else if day.State == memory.DayStateMissingDaily {
			u.startDistillTarget(app, memory.DistillStartOptions{
				Kind:                    memory.TaskDaily,
				TargetDate:              day.DateKey,
				IncludeAlreadyDistilled: true,
			}, false)
		} else if day.TotalSessions > 0 {
			u.startDistillTarget(app, memory.DistillStartOptions{
				Kind:                    memory.TaskDaily,
				TargetDate:              day.DateKey,
				IncludeAlreadyDistilled: true,
			}, false)
		}
	}
	if cs.dayExpandBtn.Clicked(gtx) {
		cs.sessionsExpanded = !cs.sessionsExpanded
	}

	// Status badge
	badgeText, badgeBg, badgeFg := "无会话", p.StatusNeutralFill, p.StatusNeutralText
	switch day.State {
	case memory.DayStateDistilled:
		badgeText, badgeBg, badgeFg = "已整理", p.StatusSafeFill, p.StatusSafeText
	case memory.DayStatePartial:
		if day.LateSyncedSessions > 0 {
			badgeText = fmt.Sprintf("含 %d 条迟到同步", day.LateSyncedSessions)
		} else {
			badgeText = fmt.Sprintf("待补 %d 条", day.UndistilledSessions)
		}
		badgeBg, badgeFg = p.StatusCheckFill, p.StatusCheckText
	case memory.DayStateMissingDaily:
		badgeText, badgeBg, badgeFg = "缺每日复盘", p.StatusCheckFill, p.StatusCheckText
	case memory.DayStatePending:
		badgeText, badgeBg, badgeFg = fmt.Sprintf("%d 条待整理", day.UndistilledSessions), p.StatusInfoFill, p.StatusInfoText
	}

	var rows []layout.FlexChild
	// Top row
	rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
		var kids []layout.FlexChild
		kids = append(kids,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawSingleLineMono(gtx, th, day.DateKey, 12.6, font.SemiBold, p.TextPrimary)
			}),
			layout.Rigid(layout.Spacer{Width: 8}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawBadgePill(gtx, th, p, badgeText, badgeBg, badgeFg)
			}),
		)
		if devText != "" {
			kids = append(kids,
				layout.Rigid(layout.Spacer{Width: 8}.Layout),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return drawSingleLineLabel(gtx, th, devText, 11.2, font.Normal, p.TextTertiary)
				}),
			)
		} else {
			kids = append(kids, layout.Flexed(1, drawFlexSpacer))
		}
		if day.DailyNotePath != "" {
			kids = append(kids,
				layout.Rigid(layout.Spacer{Width: 8}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawPillButton(gtx, th, p, &cs.dayNoteBtn, "打开 Daily ›", roleQuiet, true)
				}),
			)
		}
		if !day.IsFuture {
			var actionLabel string
			var actionIcon vecIcon = iconSparkles
			switch {
			case day.UndistilledSessions > 0 && day.HasDailyNote:
				actionLabel = fmt.Sprintf("增量补充（%d 条）", day.UndistilledSessions)
			case day.UndistilledSessions > 0:
				actionLabel = fmt.Sprintf("蒸馏该日（%d 条）", day.UndistilledSessions)
			case day.State == memory.DayStateMissingDaily:
				actionLabel = fmt.Sprintf("补齐缺失日报（%d 条）", day.TotalSessions)
				actionIcon = iconDoc
			case day.TotalSessions > 0:
				actionLabel = fmt.Sprintf("重新蒸馏（%d 条）", day.TotalSessions)
				actionIcon = iconRefresh
			}
			if actionLabel != "" {
				kids = append(kids,
					layout.Rigid(layout.Spacer{Width: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if disableAction {
							return drawDisabledIconPillButton(gtx, th, p, actionIcon, actionLabel, roleSecondary, true)
						}
						return drawIconPillButton(gtx, th, p, &cs.dayDistillBtn, actionIcon, actionLabel, roleSecondary, true)
					}),
				)
			}
		}
		return layout.Flex{Alignment: layout.Middle}.Layout(gtx, kids...)
	}))

	// Sessions list
	if len(entries) == 0 {
		msg := "当天无有效会话记录（可能为休眠/关机日）。"
		if day.HasDailyNote {
			msg = "当天无有效会话记录，但已存在 Daily 笔记。"
		}
		rows = append(rows,
			layout.Rigid(layout.Spacer{Height: 8}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawSingleLineLabel(gtx, th, msg, 11.6, font.Normal, p.TextTertiary)
			}),
		)
	} else {
		var sessKids []layout.FlexChild
		for i, item := range shown {
			item := item
			if i > 0 {
				sessKids = append(sessKids, layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }))
			}
			btn := u.getBtn(cs.daySessBtns, item.Entry.GlobalID)
			if btn.Clicked(gtx) {
				u.openSessionByID(item.Entry.GlobalID)
			}
			title := strings.TrimSpace(item.Entry.Title)
			if title == "" {
				title = "未命名会话"
			}
			bTxt, bBg, bFg := "待整理", p.StatusInfoFill, p.StatusInfoText
			if item.Distilled {
				bTxt, bBg, bFg = "已整理", p.StatusSafeFill, p.StatusSafeText
			}
			sessKids = append(sessKids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					bg := p.SurfaceBase
					if btn.Hovered() {
						pointer.CursorPointer.Add(gtx.Ops)
						bg = p.SurfaceCardHover
					}
					return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(6), Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							var rk []layout.FlexChild
							rk = append(rk,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawToolMark(gtx, th, p, item.Entry.Tool, 18)
								}),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, title, 11.8, font.Medium, p.TextPrimary)
								}),
							)
							if item.Entry.NodeName != "" {
								rk = append(rk,
									layout.Rigid(layout.Spacer{Width: 8}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, item.Entry.NodeName, 10.8, font.Normal, p.TextTertiary)
									}),
								)
							}
							rk = append(rk,
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, bTxt, bBg, bFg)
								}),
							)
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx, rk...)
						})
					})
				})
			}))
		}
		rows = append(rows,
			layout.Rigid(layout.Spacer{Height: 8}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx, sessKids...)
				})
			}),
		)
		if len(entries) > 5 {
			expLbl := fmt.Sprintf("展开全部 %d 条会话", len(entries))
			if cs.sessionsExpanded {
				expLbl = "收起会话列表"
			}
			rows = append(rows,
				layout.Rigid(layout.Spacer{Height: 6}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return cs.dayExpandBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						if cs.dayExpandBtn.Hovered() {
							pointer.CursorPointer.Add(gtx.Ops)
						}
						return drawSingleLineLabel(gtx, th, expLbl, 11.2, font.Medium, p.TextSecondary)
					})
				}),
			)
		}
	}

	return drawSurfaceBoxStroke(gtx, withAlpha(p.SurfaceBase, 0xA8), color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
		})
	})
}

func (u *uiWidgets) drawWeeklyListCard(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	app UIController,
	cfg config.NodeConfig,
	snap MemorySnapshot,
	hasUncommitted bool,
) layout.Dimensions {
	cs := &u.distill.cal
	allWeeks := snap.WeeklySummaries
	activeWeek := strings.TrimSpace(snap.SelectedWeekKey)
	if activeWeek == "" {
		activeWeek = currentISOWeekKeyLocal()
	}

	var visible []memory.WeeklySummary
	var backfillable []string
	emptyCount, completedCount := 0, 0
	for _, w := range allWeeks {
		if w.State == memory.WeekStateCompleted {
			completedCount++
		}
		if w.State == memory.WeekStateEmpty && !w.IsCurrentWeek {
			emptyCount++
		}
		if !w.HasWeeklyNote && (w.DailyNoteCount > 0 || w.TotalSessions > 0) {
			backfillable = append(backfillable, w.WeekKey)
		}
		if cs.showEmptyWeeks || w.State != memory.WeekStateEmpty || w.IsCurrentWeek {
			visible = append(visible, w)
		}
	}
	sort.Strings(backfillable)

	running := snap.Distill.Running
	bfRunning := snap.BackfillQueue.IsRunning
	disableBatch := running || bfRunning || hasUncommitted

	if cs.toggleEmptyBtn.Clicked(gtx) {
		cs.showEmptyWeeks = !cs.showEmptyWeeks
	}
	if cs.weeklyConcurBtn.Clicked(gtx) && !disableBatch {
		u.openDropdown(dropdownMemoryConcurrency)
	}
	if cs.weeklyStopBtn.Clicked(gtx) {
		u.mem.cancelBackfill(app, u.requestInvalidate)
	}
	if cs.weeklyBatchBtn.Clicked(gtx) && !disableBatch && len(backfillable) > 0 {
		conc := cfg.Memory.BatchConcurrency
		if conc < 1 {
			conc = config.DefaultBatchConcurrency
		}
		u.mem.startBackfill(app, u.requestInvalidate, memory.BackfillStartOptions{
			Keys:        backfillable,
			IsWeekly:    true,
			Concurrency: conc,
			PushAtEnd:   u.distill.push,
		})
	}

	var sub string
	subCol := p.TextSecondary
	switch {
	case len(allWeeks) == 0:
		sub = "近 12 周暂无数据"
	case len(backfillable) == 0 && completedCount > 0:
		sub = fmt.Sprintf("近 12 周 · 已生成 %d 周（全部覆盖）", completedCount)
		subCol = p.StatusSafeText
	case len(backfillable) == 0:
		sub = "近 12 周暂无待生成周报"
	default:
		sub = fmt.Sprintf("近 12 周 · 已生成 %d 周 · %d 周待补", completedCount, len(backfillable))
	}

	var cardKids []layout.FlexChild
	cardKids = append(cardKids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			var kids []layout.FlexChild
			kids = append(kids,
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, "周复盘清单", 13, font.SemiBold, p.TextPrimary)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, sub, 11.4, font.Normal, subCol)
						}),
					)
				}),
			)
			if emptyCount > 0 {
				lbl := fmt.Sprintf("显示空周 (%d)", emptyCount)
				if cs.showEmptyWeeks {
					lbl = "隐藏空周"
				}
				kids = append(kids,
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, &cs.toggleEmptyBtn, lbl, roleQuiet, true)
					}),
				)
			}
			if bfRunning && snap.BackfillQueue.IsWeekly {
				q := snap.BackfillQueue
				txt := fmt.Sprintf("补齐中 %d/%d", q.FinishedCount(), q.TotalCount())
				if q.Concurrency > 1 {
					txt = fmt.Sprintf("并行补齐 %d/%d（%d线程）", q.FinishedCount(), q.TotalCount(), q.Concurrency)
				}
				kids = append(kids,
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSmallSpinner(gtx, p, 11, false) }),
					layout.Rigid(layout.Spacer{Width: 5}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineMono(gtx, th, txt, 11.2, font.Medium, p.StatusInfoText)
					}),
					layout.Rigid(layout.Spacer{Width: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, &cs.weeklyStopBtn, "停止", roleQuiet, true)
					}),
				)
			} else if len(backfillable) > 0 {
				if len(backfillable) > 1 {
					kids = append(kids,
						layout.Rigid(layout.Spacer{Width: 8}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawConcurrencyPill(gtx, th, p, &cs.weeklyConcurBtn, cfg.Memory.BatchConcurrency, disableBatch)
						}),
					)
				}
				conc := cfg.Memory.BatchConcurrency
				if conc < 1 {
					conc = config.DefaultBatchConcurrency
				}
				workers := conc
				if workers > len(backfillable) {
					workers = len(backfillable)
				}
				lbl := fmt.Sprintf("逐周补齐 (%d周)", len(backfillable))
				if len(backfillable) > 1 && workers > 1 {
					lbl = fmt.Sprintf("批量补齐 (%d周 · %d线程)", len(backfillable), workers)
				}
				kids = append(kids,
					layout.Rigid(layout.Spacer{Width: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if disableBatch {
							return drawDisabledIconPillButton(gtx, th, p, iconWand, lbl, roleSecondary, true)
						}
						return drawIconPillButton(gtx, th, p, &cs.weeklyBatchBtn, iconWand, lbl, roleSecondary, true)
					}),
				)
			}
			return layout.Flex{Alignment: layout.Middle}.Layout(gtx, kids...)
		})
	}))

	cardKids = append(cardKids, layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }))

	if len(visible) == 0 {
		cardKids = append(cardKids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(14), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawSingleLineLabel(gtx, th, "近 12 周暂无会话或 Daily 笔记", 11.8, font.Normal, p.TextTertiary)
			})
		}))
	}

	for i, w := range visible {
		w := w
		if i > 0 {
			cardKids = append(cardKids, layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }))
		}
		rowBtn := u.getBtn(cs.weekRowBtns, w.WeekKey)
		if rowBtn.Clicked(gtx) {
			u.mem.selectWeekKey(w.WeekKey)
			u.requestInvalidate()
		}
		noteBtn := u.getBtn(cs.weekNoteBtns, w.WeekKey)
		if noteBtn.Clicked(gtx) && w.WeeklyNotePath != "" {
			u.openNoteByPath(w.WeeklyNotePath)
		}
		distillBtn := u.getBtn(cs.weekDistillBtns, w.WeekKey)
		if distillBtn.Clicked(gtx) && !disableBatch && (w.DailyNoteCount > 0 || w.TotalSessions > 0) {
			u.mem.selectWeekKey(w.WeekKey)
			u.startDistillTarget(app, memory.DistillStartOptions{
				Kind:       memory.TaskWeekly,
				TargetWeek: w.WeekKey,
			}, true)
		}

		isSel := w.WeekKey == activeWeek
		isBatchActive := snap.BackfillQueue.IsWeekly && snap.BackfillQueue.IsDateActive(w.WeekKey)

		dotCol := p.BorderStrong
		hollow := false
		stateTxt, stateBg, stateFg := "空", p.StatusNeutralFill, p.StatusNeutralText
		switch w.State {
		case memory.WeekStateCompleted:
			dotCol = p.StatusSafeText
			stateTxt, stateBg, stateFg = "已完成", p.StatusSafeFill, p.StatusSafeText
		case memory.WeekStateReady:
			dotCol = p.StatusInfoText
			stateTxt, stateBg, stateFg = "待生成", p.StatusInfoFill, p.StatusInfoText
		case memory.WeekStateSessionsOnly:
			dotCol = p.StatusCheckText
			stateTxt, stateBg, stateFg = "按会话兜底", p.StatusCheckFill, p.StatusCheckText
		case memory.WeekStateEmpty:
			hollow = true
		}

		shortRange := fmt.Sprintf("%s ~ %s", shortDateSuffix(w.StartDateKey), shortDateSuffix(w.EndDateKey))
		cardKids = append(cardKids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return rowBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				bg := p.SurfaceCard
				if rowBtn.Hovered() {
					pointer.CursorPointer.Add(gtx.Ops)
					bg = p.SurfaceCardHover
				}
				if isSel {
					bg = withAlpha(p.StatusInfoFill, 0x80)
				}
				if isBatchActive {
					bg = p.StatusInfoFill
				}
				return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						var rk []layout.FlexChild
						rk = append(rk,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								if isBatchActive {
									return drawSmallSpinner(gtx, p, 9, false)
								}
								return drawStateDot(gtx, 8, dotCol, hollow)
							}),
							layout.Rigid(layout.Spacer{Width: 10}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								gtx.Constraints.Min.X = gtx.Dp(68)
								return drawSingleLineMono(gtx, th, w.WeekKey, 12, font.SemiBold, p.TextPrimary)
							}),
						)
						if w.IsCurrentWeek {
							rk = append(rk,
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, "本周", p.StatusInfoFill, p.StatusInfoText)
								}),
							)
						}
						rk = append(rk,
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								gtx.Constraints.Min.X = gtx.Dp(94)
								return drawSingleLineMono(gtx, th, shortRange, 11, font.Normal, p.TextTertiary)
							}),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								col := p.TextTertiary
								if w.DailyNoteCount > 0 {
									col = p.TextSecondary
								}
								return drawSingleLineLabel(gtx, th, fmt.Sprintf("%d 篇 Daily", w.DailyNoteCount), 11.2, font.Normal, col)
							}),
							layout.Rigid(layout.Spacer{Width: 10}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								col := p.TextTertiary
								if w.TotalSessions > 0 {
									col = p.TextSecondary
								}
								return drawSingleLineLabel(gtx, th, fmt.Sprintf("%d 条会话", w.TotalSessions), 11.2, font.Normal, col)
							}),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBadgePill(gtx, th, p, stateTxt, stateBg, stateFg)
							}),
							layout.Flexed(1, drawFlexSpacer),
						)
						if w.WeeklyNotePath != "" {
							rk = append(rk, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawPillButton(gtx, th, p, noteBtn, "打开周报 ›", roleQuiet, true)
							}))
						} else if w.DailyNoteCount > 0 || w.TotalSessions > 0 {
							rk = append(rk, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								if disableBatch {
									return drawDisabledPillButton(gtx, th, p, "生成周报", roleSecondary, true)
								}
								return drawPillButton(gtx, th, p, distillBtn, "生成周报", roleSecondary, true)
							}))
						} else {
							rk = append(rk, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "无数据", 11, font.Normal, p.TextTertiary)
							}))
						}
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx, rk...)
					})
				})
			})
		}))
	}

	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, cardKids...)
	})
}

func backfillQueueVisible(q memory.BackfillQueueState) bool {
	return q.IsRunning || q.FinishedCount() > 0 || q.FailedCount() > 0
}

func (u *uiWidgets) drawBackfillQueueBanner(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	app UIController,
	snap MemorySnapshot,
	hasUncommitted bool,
) layout.Dimensions {
	q := snap.BackfillQueue
	if !backfillQueueVisible(q) {
		return layout.Dimensions{}
	}
	cs := &u.distill.cal

	if cs.bfStopBtn.Clicked(gtx) {
		u.mem.cancelBackfill(app, u.requestInvalidate)
	}
	if cs.bfClearBtn.Clicked(gtx) {
		u.mem.clearBackfill(app, u.requestInvalidate)
	}
	if cs.bfResumeBtn.Clicked(gtx) && !snap.Distill.Running && !hasUncommitted {
		u.mem.resumeBackfill(app, u.requestInvalidate)
	}

	doneSet := make(map[string]bool, len(q.CompletedDates))
	for _, d := range q.CompletedDates {
		doneSet[d] = true
	}
	skippedSet := make(map[string]bool, len(q.SkippedDates))
	for _, d := range q.SkippedDates {
		skippedSet[d] = true
	}

	chipsRow := func(gtx layout.Context) layout.Dimensions {
		if len(q.Dates) == 0 {
			return layout.Dimensions{}
		}
		return cs.bfChipsList.Layout(gtx, len(q.Dates), func(gtx layout.Context, i int) layout.Dimensions {
			key := q.Dates[i]
			isDone := doneSet[key]
			isSkipped := skippedSet[key]
			isFailed := q.IsDateFailed(key)
			isActive := q.IsDateActive(key)
			isSelLog := q.SelectedLogDate == key
			lbl := key
			if !q.IsWeekly {
				lbl = shortDateSuffix(key)
			}
			btn := u.getBtn(cs.bfChipBtns, key)
			if btn.Clicked(gtx) {
				u.mem.selectBackfillLogDate(app, u.requestInvalidate, key)
			}
			bg, fg := p.FillSecondary, p.TextSecondary
			border := color.NRGBA{}
			borderW := float32(0)
			switch {
			case isActive:
				bg, fg = p.StatusInfoFill, p.StatusInfoText
			case isFailed:
				bg, fg = p.StatusDangerFill, p.StatusDangerText
			case isDone:
				bg, fg = p.StatusSafeFill, p.StatusSafeText
			}
			if isSelLog {
				border = withAlpha(p.ActionPrimary, 0x99)
				borderW = 1.0
			}
			return layout.Inset{Right: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					if btn.Hovered() {
						pointer.CursorPointer.Add(gtx.Ops)
					}
					return drawSurfaceBoxStroke(gtx, bg, border, borderW, 11, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(8), Top: unit.Dp(3), Bottom: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									switch {
									case isActive:
										return drawSmallSpinner(gtx, p, 9, false)
									case isFailed:
										return drawVecIcon(gtx, iconXCircle, 10.5, p.StatusDangerText)
									case isDone:
										return drawVecIcon(gtx, iconCheckCircle, 10.5, p.StatusSafeText)
									case isSkipped:
										return drawVecIcon(gtx, iconArrowRight, 10.5, p.TextTertiary)
									default:
										return drawStateDot(gtx, 6, p.TextTertiary, true)
									}
								}),
								layout.Rigid(layout.Spacer{Width: 4}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									wt := font.Normal
									if isActive || isFailed || isSelLog {
										wt = font.SemiBold
									}
									return drawSingleLineMono(gtx, th, lbl, 10.6, wt, fg)
								}),
							)
						})
					})
				})
			})
		})
	}

	total := q.TotalCount()
	if total < 1 {
		total = 1
	}
	finished := q.FinishedCount()
	failedCnt := q.FailedCount()
	skippedCnt := len(q.SkippedDates)
	activeCnt := len(q.ActiveDates)
	if activeCnt == 0 && q.CurrentDate != "" {
		activeCnt = 1
	}

	var rows []layout.FlexChild
	if q.IsRunning {
		title := fmt.Sprintf("正在逐日补齐 · %d/%d（%s）", finished, total, q.CurrentKey())
		if q.IsWeekly {
			title = fmt.Sprintf("正在逐周补齐 · %d/%d（%s）", finished, total, q.CurrentKey())
		}
		if q.Concurrency > 1 {
			if q.IsWeekly {
				title = fmt.Sprintf("正在并行补齐周复盘（%d 线程）· 已完成 %d/%d · 进行中 %d", q.Concurrency, finished, total, activeCnt)
			} else {
				title = fmt.Sprintf("正在并行补齐（%d 线程）· 已完成 %d/%d · 进行中 %d", q.Concurrency, finished, total, activeCnt)
			}
		}
		frac := float32(finished) / float32(total)
		rows = append(rows,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSmallSpinner(gtx, p, 12, false) }),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, title, 12.2, font.SemiBold, p.TextPrimary)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconPillButton(gtx, th, p, &cs.bfStopBtn, iconStop, "停止", roleQuietDestructive, true)
					}),
				)
			}),
			layout.Rigid(layout.Spacer{Height: 8}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawProgressBar(gtx, p, frac, 5, p.StatusInfoText)
			}),
		)
	} else {
		ic := iconCheckCircle
		icCol := p.StatusSafeText
		title := fmt.Sprintf("批量补齐已完成 %d/%d", len(q.CompletedDates), q.TotalCount())
		if skippedCnt > 0 {
			title += fmt.Sprintf("（跳过 %d）", skippedCnt)
		}
		if failedCnt > 0 {
			ic = iconAlert
			icCol = p.StatusDangerText
			if failedCnt > 1 {
				title = fmt.Sprintf("批量补齐已完成 %d/%d · %d 项失败", len(q.CompletedDates), q.TotalCount(), failedCnt)
			} else if q.IsWeekly {
				title = fmt.Sprintf("逐周补齐已暂停于 %s", q.FailedDate)
			} else {
				title = fmt.Sprintf("逐日补齐已暂停于 %s", q.FailedDate)
			}
			if skippedCnt > 0 {
				title += fmt.Sprintf(" · 跳过 %d", skippedCnt)
			}
		}
		rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			var kids []layout.FlexChild
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Top: unit.Dp(1)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawVecIcon(gtx, ic, 14.5, icCol)
					})
				}),
				layout.Rigid(layout.Spacer{Width: 10}.Layout),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					var tk []layout.FlexChild
					tk = append(tk, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, title, 12.2, font.SemiBold, p.TextPrimary)
					}))
					if strings.TrimSpace(q.FailureReason) != "" {
						tk = append(tk,
							layout.Rigid(layout.Spacer{Height: 2}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, q.FailureReason, 11.2, font.Normal, p.TextSecondary, 1.42, 3)
							}),
						)
					}
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx, tk...)
				}),
				layout.Rigid(layout.Spacer{Width: 8}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawPillButton(gtx, th, p, &cs.bfClearBtn, "清除记录", roleQuiet, true)
				}),
			)
			if failedCnt > 0 {
				resumeLbl := "从失败处继续"
				if failedCnt > 1 {
					resumeLbl = fmt.Sprintf("从失败处继续 (%d)", failedCnt)
				}
				kids = append(kids,
					layout.Rigid(layout.Spacer{Width: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if snap.Distill.Running || hasUncommitted {
							return drawDisabledIconPillButton(gtx, th, p, iconPlay, resumeLbl, rolePrimary, true)
						}
						return drawIconPillButton(gtx, th, p, &cs.bfResumeBtn, iconPlay, resumeLbl, rolePrimary, true)
					}),
				)
			}
			return layout.Flex{Alignment: layout.Start}.Layout(gtx, kids...)
		}))
	}

	if len(q.Dates) > 0 {
		rows = append(rows,
			layout.Rigid(layout.Spacer{Height: 8}.Layout),
			layout.Rigid(chipsRow),
		)
	}

	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
		})
	})
}
