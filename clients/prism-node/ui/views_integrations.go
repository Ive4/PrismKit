// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"strings"

	"gioui.org/font"
	"gioui.org/layout"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
)

type integrationsViewState struct {
	list           widget.List
	copyGWBtn      widget.Clickable
	startGWBtn     widget.Clickable
	stopGWBtn      widget.Clickable
	restartGWBtn   widget.Clickable
	reinstallBtn   widget.Clickable
	updateSkillBtn widget.Clickable
	syncWikiBtn    widget.Clickable
	cfgWikiBtn     widget.Clickable
	cmdCopyBtns    map[string]*widget.Clickable
}

func (iv *integrationsViewState) init() {
	iv.list.Axis = layout.Vertical
	iv.cmdCopyBtns = make(map[string]*widget.Clickable)
}

func (u *uiWidgets) layoutIntegrations(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot) layout.Dimensions {
	iv := &u.integrations
	hubSnap := app.HubStatus()
	gwOn := hubSnap.GatewayRunning
	gwPort := hubSnap.GatewayPort
	if gwPort <= 0 {
		gwPort = cfg.GatewayPort
	}
	gwURL := fmt.Sprintf("http://127.0.0.1:%d", gwPort)

	if iv.copyGWBtn.Clicked(gtx) {
		u.copyText(gtx, app, gwURL, "已复制网关地址")
	}
	if iv.startGWBtn.Clicked(gtx) {
		go func() {
			if err := app.StartGatewayServer(); err != nil {
				app.ShowErrorToast("启动网关失败: " + err.Error())
			} else {
				app.ShowToast("检索网关已启动 · " + gwURL)
			}
			u.requestInvalidate()
		}()
	}
	if iv.stopGWBtn.Clicked(gtx) {
		go func() {
			app.StopGatewayServer()
			app.ShowToast("检索网关已停止")
			u.requestInvalidate()
		}()
	}
	if iv.restartGWBtn.Clicked(gtx) {
		go func() {
			app.StopGatewayServer()
			if err := app.StartGatewayServer(); err != nil {
				app.ShowErrorToast("重启网关失败: " + err.Error())
			} else {
				app.ShowToast("网关已重启")
			}
			u.requestInvalidate()
		}()
	}
	if iv.reinstallBtn.Clicked(gtx) || iv.updateSkillBtn.Clicked(gtx) {
		go func() {
			app.ShowToast("正在安装 / 更新 CLI 与 Agent Skills…")
			if err := app.MemoryInstallAllTools(); err != nil {
				app.ShowErrorToast("安装失败: " + err.Error())
			} else {
				app.ShowToast("已更新 CLI 与 Agent Skills")
			}
			u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
		}()
	}

	ts := snap.ToolStatus
	cards := []layout.Widget{}
	if !gwOn {
		cards = append(cards, func(gtx layout.Context) layout.Dimensions {
			return drawBannerBox(gtx, th, p, "check", iconAlert,
				"本地检索网关未开启",
				"Agent 调用 prism-sessions / prism-memory 时会回退为直接读库，跨设备实时查询不可用。",
				func(gtx layout.Context) layout.Dimensions {
					return drawPillButton(gtx, th, p, &iv.startGWBtn, "启动网关", roleSecondary, true)
				})
		})
	}

	// Card 1: Loopback Gateway
	cards = append(cards, func(gtx layout.Context) layout.Dimensions {
		statusBadge := func(gtx layout.Context) layout.Dimensions {
			if gwOn {
				return drawBadgePill(gtx, th, p, "运行中", p.StatusSafeFill, p.StatusSafeText)
			}
			return drawBadgePill(gtx, th, p, "未开启", p.StatusNeutralFill, p.StatusNeutralText)
		}
		fact := func(txt string) layout.FlexChild {
			return layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Right: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconCheck, 11.5, p.StatusSafeText) }),
						layout.Rigid(layout.Spacer{Width: 4}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, txt, 11.2, font.Normal, p.TextSecondary)
						}),
					)
				})
			})
		}
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawCardHead(gtx, th, p, "本地检索网关", "", statusBadge)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(14), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, 999, func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(6), Top: unit.Dp(3), Bottom: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawSingleLineMono(gtx, th, gwURL, 12, font.Medium, p.TextPrimary)
													}),
													layout.Rigid(layout.Spacer{Width: 4}.Layout),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawTinyIconBtn(gtx, p, &iv.copyGWBtn, iconCopy, p.TextSecondary)
													}),
												)
											})
										})
									}),
									layout.Flexed(1, drawFlexSpacer),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										if !gwOn {
											return drawPillButton(gtx, th, p, &iv.startGWBtn, "启动网关", rolePrimary, true)
										}
										return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawPillButton(gtx, th, p, &iv.restartGWBtn, "重启", roleQuiet, true)
											}),
											layout.Rigid(layout.Spacer{Width: 4}.Layout),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawPillButton(gtx, th, p, &iv.stopGWBtn, "停止", roleQuiet, true)
											}),
										)
									}),
								)
							}),
							layout.Rigid(layout.Spacer{Height: 10}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									fact("仅回环访问"),
									fact("拦截跨域 POST"),
									fact("查询前并发刷新远端"),
								)
							}),
						)
					})
				}),
			)
		})
	})

	// Card 2: CLI Tools
	cards = append(cards, func(gtx layout.Context) layout.Dimensions {
		cliRow := func(name, desc, path string, ok bool) layout.FlexChild {
			return layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							sz := image.Pt(gtx.Dp(26), gtx.Dp(26))
							fillRoundedRect(gtx, sz, 6, p.FillSecondary)
							gtx.Constraints.Min = sz
							gtx.Constraints.Max = sz
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawVecIcon(gtx, iconTerminal, 13, p.TextSecondary)
							})
						}),
						layout.Rigid(layout.Spacer{Width: 12}.Layout),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, name, 12.4, font.Medium, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, desc, 11.2, font.Normal, p.TextTertiary)
								}),
							)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if path == "" {
								return layout.Dimensions{}
							}
							return layout.Inset{Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineMono(gtx, th, abbreviateHomePath(path), 10.5, font.Normal, p.TextTertiary)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if ok {
								return drawBadgePill(gtx, th, p, "已安装", p.StatusSafeFill, p.StatusSafeText)
							}
							return drawBadgePill(gtx, th, p, "未安装", p.StatusNeutralFill, p.StatusNeutralText)
						}),
					)
				})
			})
		}
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawCardHead(gtx, th, p, "命令行工具", "零 MCP 常驻开销", func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, &iv.reinstallBtn, "全部重新安装", roleQuiet, true)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				cliRow("prism-sessions", "会话 digest / outline / excerpt / handoff", ts.SessionCLIPath, ts.SessionCLIInstalled),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				cliRow("prism-memory", "记忆 context / search / propose / lint / verify-vault", ts.MemoryCLIPath, ts.MemoryCLIInstalled),
			)
		})
	})

	// Card 3: Agent Skills per-dir status
	cards = append(cards, func(gtx layout.Context) layout.Dimensions {
		skillRow := func(name string, dirs []SkillDirStatus) layout.FlexChild {
			allFresh := len(dirs) > 0
			for _, d := range dirs {
				if !d.Installed || !d.UpToDate {
					allFresh = false
				}
			}
			var dirKids []layout.FlexChild
			for _, d := range dirs {
				d := d
				ic := iconCheck
				icCol := p.StatusSafeText
				txtCol := p.TextSecondary
				lbl := abbreviateHomePath(d.Dir)
				if !d.Installed {
					ic = iconAlert
					icCol = p.StatusCheckText
					txtCol = p.StatusCheckText
					lbl += " · 未安装"
				} else if !d.UpToDate {
					ic = iconAlert
					icCol = p.StatusCheckText
					txtCol = p.StatusCheckText
					lbl += " · 旧版本"
				}
				dirKids = append(dirKids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Right: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, ic, 11, icCol) }),
							layout.Rigid(layout.Spacer{Width: 4}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineMono(gtx, th, lbl, 10.6, font.Normal, txtCol)
							}),
						)
					})
				}))
			}
			if len(dirKids) == 0 {
				dirKids = append(dirKids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawSingleLineLabel(gtx, th, "尚未检测到 Skill 目录", 10.8, font.Normal, p.TextTertiary)
				}))
			}
			return layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							sz := image.Pt(gtx.Dp(26), gtx.Dp(26))
							fillRoundedRect(gtx, sz, 6, p.FillSecondary)
							gtx.Constraints.Min = sz
							gtx.Constraints.Max = sz
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawVecIcon(gtx, iconSparkles, 13, p.TextSecondary)
							})
						}),
						layout.Rigid(layout.Spacer{Width: 12}.Layout),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, name, 12.4, font.Medium, p.TextPrimary)
								}),
								layout.Rigid(layout.Spacer{Height: 2}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx, dirKids...)
								}),
							)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if allFresh {
								return drawBadgePill(gtx, th, p, "最新", p.StatusSafeFill, p.StatusSafeText)
							}
							return drawPillButton(gtx, th, p, &iv.updateSkillBtn, "安装 / 更新", roleSecondary, true)
						}),
					)
				})
			})
		}
		if iv.cfgWikiBtn.Clicked(gtx) {
			u.openSettingsSection(setSecRunner)
		}
		if iv.syncWikiBtn.Clicked(gtx) {
			go func() {
				res, err := app.MemorySyncWikiSkill()
				if err != nil {
					msg := "同步 Wiki Skill 失败：" + err.Error()
					u.mem.setWikiSkillError(msg)
					app.ShowErrorToast(msg)
					u.requestInvalidate()
					return
				}
				_ = app.UpdateConfig(func(c *config.NodeConfig) {
					if c.Memory.WikiSkillName != res.Name {
						c.Memory.WikiSkillName = res.Name
					}
				})
				u.mem.setWikiSkillStatus(app.MemoryWikiSkillStatus())
				app.ShowToast("已同步 Wiki Skill「" + res.Name + "」到 Vault")
				u.requestInvalidate()
			}()
		}
		wikiSt := snap.WikiSkill
		wikiTitle := "Wiki 整理 Skill（项目级）"
		wikiSub := fmt.Sprintf("来源：%s · 写入 <vault>/.agents/skills/", wikiSt.ConfiguredSource)
		wikiBadge := "未同步"
		wikiBg := p.StatusCheckFill
		wikiFg := p.StatusCheckText
		if wikiSt.ActiveSkill != nil {
			wikiTitle = wikiSt.ActiveSkill.Name
			if wikiSt.ActiveSkill.IsCustom {
				wikiSub = "自定义 · " + wikiSt.ActiveSkill.RelativePath
				wikiBadge = "自定义"
			} else {
				wikiSub = "Vault 项目级 · " + wikiSt.ActiveSkill.RelativePath
				wikiBadge = "已同步"
			}
			wikiBg = p.StatusSafeFill
			wikiFg = p.StatusSafeText
		}
		wikiRow := layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawCardHead(gtx, th, p, "Agent Skills", "会话 Skill 全局安装，Wiki Skill 按 Vault 项目级管理", nil)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				skillRow("ai-session-digest", ts.SessionSkillDirs),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return wikiRow.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								sz := image.Pt(gtx.Dp(26), gtx.Dp(26))
								fillRoundedRect(gtx, sz, 6, p.FillSecondary)
								gtx.Constraints.Min = sz
								gtx.Constraints.Max = sz
								return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawVecIcon(gtx, iconBook, 13, p.TextSecondary)
								})
							}),
							layout.Rigid(layout.Spacer{Width: 10}.Layout),
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, wikiTitle, 12.4, font.Medium, p.TextPrimary)
									}),
									layout.Rigid(layout.Spacer{Height: 2}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, wikiSub, 10.6, font.Normal, p.TextTertiary)
									}),
								)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBadgePill(gtx, th, p, wikiBadge, wikiBg, wikiFg)
							}),
							layout.Rigid(layout.Spacer{Width: 6}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawPillButton(gtx, th, p, &iv.syncWikiBtn, "同步", roleSecondary, true)
							}),
							layout.Rigid(layout.Spacer{Width: 4}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawPillButton(gtx, th, p, &iv.cfgWikiBtn, "配置 ›", roleQuiet, true)
							}),
						)
					})
				}),
			)
		})
	})

	// Card 4: Try-it commands
	tryCmds := [][2]string{
		{`prism-sessions digest "多主同步" --days 7 --json`, "L1 摘要"},
		{`prism-sessions handoff <global-id> --last-turns 6`, "L3 接力"},
		{`prism-memory context --project PrismKit --max-chars 6000`, "L0 上下文"},
		{`prism-memory propose --kind decision --title "…" --content "…"`, "投递收件箱"},
	}
	cards = append(cards, func(gtx layout.Context) layout.Dimensions {
		var kids []layout.FlexChild
		kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawCardHead(gtx, th, p, "试一试", "", nil)
		}))
		for _, pair := range tryCmds {
			cmd, desc := pair[0], pair[1]
			btn := u.getBtn(iv.cmdCopyBtns, cmd)
			if btn.Clicked(gtx) {
				u.copyText(gtx, app, cmd, "已复制命令")
			}
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(10), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineMono(gtx, th, cmd, 11.4, font.Normal, p.TextPrimary)
							}),
							layout.Rigid(layout.Spacer{Width: 10}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, desc, 11, font.Normal, p.TextTertiary)
							}),
							layout.Rigid(layout.Spacer{Width: 6}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawTinyIconBtn(gtx, p, btn, iconCopy, p.TextSecondary)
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

	_ = strings.TrimSpace
	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawPageHeader(gtx, th, p, "接入", "让 Agent 和脚本读取你的会话与记忆 · 只监听本机回环地址", nil)
		}),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return drawScrollList(gtx, th, p, &iv.list, len(cards), func(gtx layout.Context, i int) layout.Dimensions {
				bottom := unit.Dp(14)
				if i == len(cards)-1 {
					bottom = unit.Dp(28)
				}
				return layout.Inset{Left: unit.Dp(28), Right: unit.Dp(28), Bottom: bottom}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawCenteredMaxWidth(gtx, 860, cards[i])
				})
			})
		}),
	)
}
