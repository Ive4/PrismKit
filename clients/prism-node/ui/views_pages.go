// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"strconv"
	"strings"
	"time"

	"gioui.org/font"
	"gioui.org/layout"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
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

// MARK: - Sessions Preview Page

func (u *uiWidgets) layoutSessions(gtx layout.Context, th *material.Theme, p Palette, app *NodeApp) layout.Dimensions {
	if u.sessScanBtn.Clicked(gtx) {
		app.ScanAsync(false)
		app.ShowToast("正在刷新本地会话…")
	}
	if u.searchClearBtn.Clicked(gtx) {
		u.searchEd.SetText("")
	}

	toolChips := []string{"all", "antigravity", "codex", "claude", "t3code", "alma", "cursor", "gemini", "aider"}
	for _, tc := range toolChips {
		if u.getBtn(u.toolChipBtns, tc).Clicked(gtx) {
			u.toolFilter = tc
		}
	}

	daysVals := []int{0, 1, 7, 30}
	daysLabels := []string{"全部", "今日", "7 天", "30 天"}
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

	filtered := app.FilterSessions(u.searchEd.Text(), u.toolFilter, u.daysFilter)
	var active *protocol.CanonicalSession
	for i := range filtered {
		if u.getBtn(u.sessionBtns, filtered[i].GlobalID).Clicked(gtx) {
			u.selectedSessID = filtered[i].GlobalID
		}
		if filtered[i].GlobalID == u.selectedSessID {
			active = &filtered[i]
		}
	}
	if active == nil && len(filtered) > 0 {
		active = &filtered[0]
		u.selectedSessID = active.GlobalID
	}

	if active != nil {
		if u.copyMdBtn.Clicked(gtx) {
			u.copyText(gtx, app, formatSessionMarkdown(*active), "已复制整理版 Markdown")
		}
		if u.copyHandoffBtn.Clicked(gtx) {
			u.copyText(gtx, app, formatHandoffMarkdown(*active, 5), "已复制跨机接力 Prompt")
		}
	}

	return layout.Inset{Left: 24, Right: 24, Top: 20, Bottom: 20}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
			// Header
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "本地会话预览", 20, font.SemiBold, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: 3}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, fmt.Sprintf("匹配 %d 条脱敏会话 · 支持 Markdown 渲染与代码块复制", len(filtered)), 12, font.Normal, p.TextSecondary)
									})
								}),
							)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawIconPillButton(gtx, th, p, &u.sessScanBtn, iconRefresh, "立即刷新", roleSecondary, true)
						}),
					)
				})
			}),
			// Search + Time segmented
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Bottom: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return drawSearchField(gtx, th, p, &u.searchEd, &u.searchClearBtn, "搜索标题、项目或对话正文…")
						}),
						layout.Rigid(layout.Spacer{Width: 10}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSegmentedControl(gtx, th, p, daysBtnsPtr, daysLabels, activeDayIdx)
						}),
					)
				})
			}),
			// Horizontally scrollable tool filter chips
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return u.toolFilterList.Layout(gtx, len(toolChips), func(gtx layout.Context, i int) layout.Dimensions {
						tc := toolChips[i]
						label := tc
						if tc == "all" {
							label = "全部工具"
						}
						role := roleQuiet
						if u.toolFilter == tc {
							role = rolePrimary
						}
						return layout.Inset{Right: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawPillButton(gtx, th, p, u.getBtn(u.toolChipBtns, tc), label, role, true)
						})
					})
				})
			}),
			// Split list & detail
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						lw := gtx.Dp(280)
						gtx.Constraints.Min.X = lw
						gtx.Constraints.Max.X = lw
						return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
							if len(filtered) == 0 {
								return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Vertical, Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Bottom: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawVecIcon(gtx, iconSessions, 24, p.TextTertiary)
											})
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "未找到匹配的本地会话", 12, font.Normal, p.TextTertiary)
										}),
									)
								})
							}
							return layout.UniformInset(8).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return material.List(th, &u.sessionList).Layout(gtx, len(filtered), func(gtx layout.Context, i int) layout.Dimensions {
									s := filtered[i]
									btn := u.getBtn(u.sessionBtns, s.GlobalID)
									selected := active != nil && active.GlobalID == s.GlobalID
									return layout.Inset{Bottom: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											bg := color.NRGBA{}
											border := color.NRGBA{}
											if selected {
												bg = p.FillSecondary
												border = p.BorderSubtle
											} else if btn.Hovered() {
												bg = p.SurfaceCardHover
											}
											return drawSurfaceBox(gtx, bg, border, 9, func(gtx layout.Context) layout.Dimensions {
												return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Middle}.Layout(gtx,
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														if !selected {
															return layout.Dimensions{Size: image.Pt(gtx.Dp(3), 0)}
														}
														bar := image.Pt(gtx.Dp(3), gtx.Dp(34))
														return layout.Inset{Left: 3}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															fillRoundedRect(gtx, bar, 1.5, p.ActionPrimary)
															return layout.Dimensions{Size: bar}
														})
													}),
													layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
														return layout.Inset{Left: 8, Right: 10, Top: 9, Bottom: 9}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															toolLabel := s.Tool
															if s.ViaOrchestrator != "" && s.ViaOrchestrator != s.Tool {
																toolLabel = s.ViaOrchestrator + " → " + s.Tool
															}
															return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
																layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																	return drawBodyLabel(gtx, th, s.Title, 12.5, font.SemiBold, p.TextPrimary, 1.3, 2)
																}),
																layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																	return layout.Inset{Top: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
																			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																				return drawBadgePill(gtx, th, toolLabel, p.StatusInfoFill, p.StatusInfoText)
																			}),
																			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
																				return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																					return drawBodyLabel(gtx, th, s.ProjectName, 11, font.Normal, p.TextTertiary, 1.2, 1)
																				})
																			}),
																			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																				return drawMonoLabel(gtx, th, formatRelativeMs(s.UpdatedAtMs), 10, font.Normal, p.TextTertiary)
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
									})
								})
							})
						})
					}),
					layout.Rigid(layout.Spacer{Width: 12}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
							if active == nil {
								return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "选择左侧会话查看对话内容", 12.5, font.Normal, p.TextTertiary)
								})
							}
							s := *active
							return layout.UniformInset(16).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
									// Detail Header
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Alignment: layout.Start}.Layout(gtx,
											layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
												return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawBodyLabel(gtx, th, s.Title, 15.5, font.SemiBold, p.TextPrimary, 1.3, 2)
													}),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														meta := fmt.Sprintf("%s · %d 轮", s.Tool, len(s.Turns))
														if s.ProjectPath != "" {
															meta = s.ProjectPath + " · " + meta
														}
														return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawMonoLabel(gtx, th, meta, 10.5, font.Normal, p.TextSecondary)
														})
													}),
												)
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Left: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawSegmentedControl(gtx, th, p, renderBtnsPtr, renderLabels, activeRenderIdx)
												})
											}),
										)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Right: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawIconPillButton(gtx, th, p, &u.copyMdBtn, iconCopy, "复制 Markdown", rolePrimary, true)
													})
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawPillButton(gtx, th, p, &u.copyHandoffBtn, "接力 Prompt", roleSecondary, true)
												}),
											)
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: 12, Bottom: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawDivider(gtx, p)
										})
									}),
									// Turn Stream
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return material.List(th, &u.detailList).Layout(gtx, len(s.Turns), func(gtx layout.Context, i int) layout.Dimensions {
											t := s.Turns[i]
											prefix := fmt.Sprintf("%s:%d", s.GlobalID, t.TurnIndex)
											return layout.Inset{Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												var parts []layout.FlexChild
												parts = append(parts, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Bottom: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return drawBadgePillMono(gtx, th, fmt.Sprintf("#%d", t.TurnIndex), p.FillSecondary, p.TextSecondary, true)
															}),
															layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
																return layout.Dimensions{}
															}),
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																if t.TimestampMs <= 0 {
																	return layout.Dimensions{}
																}
																return drawMonoLabel(gtx, th, time.UnixMilli(t.TimestampMs).Format("01-02 15:04"), 10, font.Normal, p.TextTertiary)
															}),
														)
													})
												}))
												if strings.TrimSpace(t.UserText) != "" {
													parts = append(parts, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return layout.Inset{Bottom: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawSurfaceBox(gtx, p.FillSecondary, color.NRGBA{}, 10, func(gtx layout.Context) layout.Dimensions {
																return layout.UniformInset(12).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
																		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																			return layout.Inset{Bottom: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																				return drawLabel(gtx, th, "用户", 10.5, font.SemiBold, p.TextSecondary)
																			})
																		}),
																		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																			if u.renderMarkdown {
																				return drawMarkdown(gtx, th, p, prefix+":u", t.UserText, p.TextPrimary, u.codeCopyBtns, func(code string) {
																					u.copyText(gtx, app, code, "已复制代码块")
																				})
																			}
																			return drawBodyLabel(gtx, th, t.UserText, 12.2, font.Normal, p.TextPrimary, 1.48, 0)
																		}),
																	)
																})
															})
														})
													}))
												}
												if strings.TrimSpace(t.AssistantText) != "" {
													parts = append(parts, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawSurfaceBox(gtx, p.SurfaceBase, p.BorderSubtle, 10, func(gtx layout.Context) layout.Dimensions {
															return layout.UniformInset(12).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return layout.Inset{Bottom: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																			return drawLabel(gtx, th, "助手", 10.5, font.SemiBold, p.StatusInfoText)
																		})
																	}),
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		if u.renderMarkdown {
																			return drawMarkdown(gtx, th, p, prefix+":a", t.AssistantText, p.TextPrimary, u.codeCopyBtns, func(code string) {
																				u.copyText(gtx, app, code, "已复制代码块")
																			})
																		}
																		return drawBodyLabel(gtx, th, t.AssistantText, 12.2, font.Normal, p.TextSecondary, 1.48, 0)
																	}),
																)
															})
														})
													}))
												}
												return layout.Flex{Axis: layout.Vertical}.Layout(gtx, parts...)
											})
										})
									}),
								)
							})
						})
					}),
				)
			}),
		)
	})
}

// MARK: - Authorized Masters Page

func (u *uiWidgets) layoutMasters(gtx layout.Context, th *material.Theme, p Palette, app *NodeApp) layout.Dimensions {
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

	return layout.Inset{Left: 24, Right: 24, Top: 20, Bottom: 20}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Bottom: 20}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "已授权主机", 20, font.SemiBold, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "仅列表内的 Mac 主控端可通过 Ed25519 签名读取本机会话", 12.5, font.Normal, p.TextSecondary)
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
									return drawSurfaceBox(gtx, p.FillSecondary, p.BorderSubtle, 12, func(gtx layout.Context) layout.Dimensions {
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
										return drawLabel(gtx, th, "在 Mac 端开启「服务发现」并完成一次配对码验证后，主控端会显示在此处", 12, font.Normal, p.TextSecondary)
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
							return layout.Inset{Left: 16, Right: 16, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, fmt.Sprintf("授权列表（%d 台）", len(masters)), 12.5, font.SemiBold, p.TextSecondary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawBadgePillMono(gtx, th, "authorized_masters.json · 0600", p.StatusSafeFill, p.StatusSafeText, true)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return material.List(th, &u.mastersList).Layout(gtx, len(masters), func(gtx layout.Context, i int) layout.Dimensions {
								m := masters[i]
								ts := time.UnixMilli(m.PairedAtMs).Format("2006-01-02 15:04")
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: 16, Right: 16, Top: 14, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Right: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawSurfaceBox(gtx, p.FillSecondary, p.BorderSubtle, 10, func(gtx layout.Context) layout.Dimensions {
															return layout.UniformInset(10).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawVecIcon(gtx, iconShield, 16, p.TextPrimary)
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
																		return drawLabel(gtx, th, m.MasterName, 13.5, font.SemiBold, p.TextPrimary)
																	})
																}),
																layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																	return drawBadgePillMono(gtx, th, "Ed25519", p.StatusSafeFill, p.StatusSafeText, true)
																}),
															)
														}),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawMonoLabel(gtx, th, fmt.Sprintf("%s  ·  %s", formatGroupedFP(m.Fingerprint), ts), 10.5, font.Normal, p.TextSecondary)
															})
														}),
													)
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Right: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawIconPillButton(gtx, th, p, u.getBtn(u.copyFPBtns, m.MasterID), iconCopy, "复制指纹", roleQuiet, true)
													})
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawPillButton(gtx, th, p, u.getBtn(u.revokeBtns, m.MasterID), "吊销权限", roleSecondary, true)
												}),
											)
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										if i == len(masters)-1 {
											return layout.Dimensions{}
										}
										return drawDivider(gtx, p)
									}),
								)
							})
						}),
					)
				})
			}),
		)
	})
}

// MARK: - Full Settings Page

func (u *uiWidgets) settingsRow(gtx layout.Context, th *material.Theme, p Palette, title, sub string, control layout.Widget) layout.Dimensions {
	return layout.Inset{Left: 16, Right: 16, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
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
							return drawLabel(gtx, th, sub, 11.5, font.Normal, p.TextSecondary)
						})
					}),
				)
			}),
			layout.Rigid(layout.Spacer{Width: 16}.Layout),
			layout.Rigid(control),
		)
	})
}

func (u *uiWidgets) layoutSettings(gtx layout.Context, th *material.Theme, p Palette, app *NodeApp) layout.Dimensions {
	cfg := app.Config()
	_, _, _, _, autoStartOn, _ := app.StatusSnapshot()

	if u.saveNameBtn.Clicked(gtx) {
		val := strings.TrimSpace(u.nodeNameEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.NodeName = val })
		app.ShowToast("已保存节点名称")
	}
	if u.savePortBtn.Clicked(gtx) {
		if n, err := strconv.Atoi(strings.TrimSpace(u.portEd.Text())); err == nil && n >= 1024 && n <= 65535 {
			if err := app.UpdateConfig(func(c *config.NodeConfig) { c.Port = n }); err == nil {
				app.ShowToast(fmt.Sprintf("监听端口已更新为 %d", n))
			}
		} else {
			app.ShowToast("端口范围需在 1024–65535 之间")
		}
	}
	if u.saveHostBtn.Clicked(gtx) {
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
	if u.addCustomDirBtn.Clicked(gtx) {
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
	if u.addExclPathBtn.Clicked(gtx) {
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
								return drawLabel(gtx, th, "常规设置", 20, font.SemiBold, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "所有配置自动保存至 config.json（0600 权限），无需使用命令行", 12.5, font.Normal, p.TextSecondary)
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
		// Card 1: General
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "通用与托盘行为", 13, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawMonoLabel(gtx, th, "config.json · 0600", 10, font.Normal, p.TextTertiary)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "节点显示名称", "在 Mac 端 PrismKit 侧栏与服务发现列表中展示", func(gtx layout.Context) layout.Dimensions {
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
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "开机自启动", "注册登录时自动以托盘模式启动（--minimized）", func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &u.autoStartBtn, autoStartOn)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "启动时自动开启同步服务", "打开客户端即监听节点端口与局域网发现信标", func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &u.autoServeBtn, cfg.AutoStartServer)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "关闭窗口时最小化到托盘", "保持后台只读同步服务运行", func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &u.minimizeTrayBtn, cfg.MinimizeToTray)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "外观主题", "Warm Graphite 浅色 / 深色 / 跟随系统", func(gtx layout.Context) layout.Dimensions {
								return drawSegmentedControl(gtx, th, p, themeBtnsPtr, []string{"跟随系统", "浅色", "深色"}, activeThemeIdx)
							})
						}),
					)
				})
			})
		},
		// Card 2: Network & Security
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "网络与配对安全", 13, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawMonoLabel(gtx, th, "UDP :37226 信标", 10, font.Normal, p.TextTertiary)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "监听端口", "默认 37225（应用后自动重启监听）", func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.X = gtx.Dp(88)
										gtx.Constraints.Max.X = gtx.Dp(88)
										return drawTextInput(gtx, th, p, &u.portEd, "37225")
									}),
									layout.Rigid(layout.Spacer{Width: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &u.savePortBtn, "应用", roleSecondary, true)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "允许局域网 (RFC1918) 访问", "关闭时仅放行本机回环与 Tailscale 网段", func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &u.allowLANBtn, cfg.AllowLAN)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "配对地址覆盖（可选）", "留空自动检测 Tailscale 100.64.x.x", func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.X = gtx.Dp(176)
										gtx.Constraints.Max.X = gtx.Dp(176)
										return drawTextInput(gtx, th, p, &u.hostOverrideEd, "100.x.y.z")
									}),
									layout.Rigid(layout.Spacer{Width: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &u.saveHostBtn, "保存", roleSecondary, true)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.settingsRow(gtx, th, p, "配对码有效期", "单次有效，连续错 5 次自动作废", func(gtx layout.Context) layout.Dimensions {
								return drawSegmentedControl(gtx, th, p, ttlBtnsPtr, []string{"3 分钟", "5 分钟", "10 分钟"}, activeTTLIdx)
							})
						}),
					)
				})
			})
		},
		// Card 3: Ingestion & Privacy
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
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.settingsRow(gtx, th, p, "自动脱敏 API Key 与私钥", "遮蔽 sk-、ghp_、AIza、Bearer Token 与 PEM 私钥", func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &u.redactBtn, cfg.RedactSecrets)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					// Tool Checkbox Grid (replaces heavy black pill wall)
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 16, Right: 16, Top: 14, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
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
											cells = append(cells, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{} }))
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
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.pathListSection(gtx, th, p, "自定义日志目录（Aider 等）", &u.newCustomDirEd, "输入绝对目录路径…", &u.addCustomDirBtn, cfg.CustomDirs, u.rmCustomBtns)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.pathListSection(gtx, th, p, "排除路径前缀", &u.newExclPathEd, "例如 D:\\Private", &u.addExclPathBtn, cfg.ExcludedPaths, u.rmExclBtns)
					}),
				)
			})
		},
	}

	return layout.Inset{Left: 24, Right: 24, Top: 20, Bottom: 24}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return material.List(th, &u.settingsList).Layout(gtx, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
			return sections[i](gtx)
		})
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
		for _, item := range items {
			item := item
			rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Bottom: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawSurfaceBox(gtx, p.FillSecondary, p.BorderSubtle, 8, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 10, Right: 6, Top: 4, Bottom: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawMonoLabel(gtx, th, item, 11, font.Normal, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, u.getBtn(rmBtns, item), "移除", roleQuiet, true)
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
