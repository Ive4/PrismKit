// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"io"
	"strconv"
	"strings"

	"gioui.org/font"
	"gioui.org/io/clipboard"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/op/paint"
	"gioui.org/text"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
)

type pageID int

const (
	pageOverview pageID = iota
	pageSessions
	pageMasters
	pageSettings
)

type uiWidgets struct {
	page pageID

	navBtns [4]widget.Clickable

	podToggleBtn widget.Clickable
	podScanBtn   widget.Clickable

	// Overview
	genPairBtn    widget.Clickable
	copyCodeBtn   widget.Clickable
	copyURIBtn    widget.Clickable
	revokePairBtn widget.Clickable
	rescanBtn     widget.Clickable
	overviewList  widget.List
	qrOpURI       string
	qrOp          paint.ImageOp

	// Sessions
	searchEd         widget.Editor
	searchClearBtn   widget.Clickable
	sessScanBtn      widget.Clickable
	toolFilter       string
	toolFilterList   widget.List
	daysFilter       int
	daysBtns         [4]widget.Clickable
	renderMarkdown   bool
	renderModeBtns   [2]widget.Clickable
	toolChipBtns     map[string]*widget.Clickable
	sessionList      widget.List
	detailList       widget.List
	sessionBtns      map[string]*widget.Clickable
	codeCopyBtns     map[string]*widget.Clickable
	codeScrollLists  map[string]*widget.List
	toolExpandBtns   map[string]*widget.Clickable
	toolExpanded     map[string]bool
	selectedSessID   string
	copyMdBtn        widget.Clickable
	copyHandoffBtn   widget.Clickable
	openProjDirBtn   widget.Clickable
	filterCache      SessionFilterCache
	mdCache          *markdownCache

	// Masters
	revokeAllBtn widget.Clickable
	emptyPairBtn widget.Clickable
	revokeBtns   map[string]*widget.Clickable
	copyFPBtns   map[string]*widget.Clickable
	mastersList  widget.List

	// Settings
	settingsList        widget.List
	nodeNameEd          widget.Editor
	saveNameBtn         widget.Clickable
	portEd              widget.Editor
	savePortBtn         widget.Clickable
	refreshIfacesBtn    widget.Clickable
	ifaceBtns           map[string]*widget.Clickable
	hostOverrideEd      widget.Editor
	saveHostBtn         widget.Clickable
	autoStartBtn        widget.Clickable
	autoServeBtn        widget.Clickable
	minimizeTrayBtn     widget.Clickable
	allowLANBtn         widget.Clickable
	dedupBtn            widget.Clickable
	redactBtn           widget.Clickable
	themeBtns           [3]widget.Clickable
	ttlBtns             [3]widget.Clickable
	toolCheckBtns       map[string]*widget.Clickable
	newCustomDirEd      widget.Editor
	addCustomDirBtn     widget.Clickable
	rmCustomBtns        map[string]*widget.Clickable
	newExclPathEd       widget.Editor
	addExclPathBtn      widget.Clickable
	rmExclBtns          map[string]*widget.Clickable
	openDataDirBtn      widget.Clickable
	rebuildCacheBtn     widget.Clickable
	settingsInitialized bool
}

func newUIWidgets() *uiWidgets {
	w := &uiWidgets{
		toolFilter:      "all",
		renderMarkdown:  true,
		toolChipBtns:    make(map[string]*widget.Clickable),
		sessionBtns:     make(map[string]*widget.Clickable),
		codeCopyBtns:    make(map[string]*widget.Clickable),
		codeScrollLists: make(map[string]*widget.List),
		toolExpandBtns:  make(map[string]*widget.Clickable),
		toolExpanded:    make(map[string]bool),
		revokeBtns:      make(map[string]*widget.Clickable),
		copyFPBtns:      make(map[string]*widget.Clickable),
		ifaceBtns:       make(map[string]*widget.Clickable),
		toolCheckBtns:   make(map[string]*widget.Clickable),
		rmCustomBtns:    make(map[string]*widget.Clickable),
		rmExclBtns:      make(map[string]*widget.Clickable),
		mdCache:         newMarkdownCache(),
	}
	w.overviewList.Axis = layout.Vertical
	w.toolFilterList.Axis = layout.Horizontal
	w.sessionList.Axis = layout.Vertical
	w.detailList.Axis = layout.Vertical
	w.mastersList.Axis = layout.Vertical
	w.settingsList.Axis = layout.Vertical
	return w
}

func (u *uiWidgets) syncEditorsFromConfig(cfg config.NodeConfig) {
	if u.settingsInitialized {
		return
	}
	u.nodeNameEd.SetText(cfg.NodeName)
	u.portEd.SetText(strconv.Itoa(cfg.Port))
	u.hostOverrideEd.SetText(cfg.HostOverride)
	u.settingsInitialized = true
}

func (u *uiWidgets) copyText(gtx layout.Context, app UIController, text, toast string) {
	gtx.Execute(clipboard.WriteCmd{Type: "application/text", Data: io.NopCloser(strings.NewReader(text))})
	copyToOSClipboard(text)
	app.ShowToast(toast)
}

func drawCenteredMaxWidth(gtx layout.Context, maxWidthDp unit.Dp, content layout.Widget) layout.Dimensions {
	maxW := gtx.Dp(maxWidthDp)
	return layout.N.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if gtx.Constraints.Max.X > maxW {
			gtx.Constraints.Max.X = maxW
		}
		gtx.Constraints.Min.X = gtx.Constraints.Max.X
		return content(gtx)
	})
}

func (u *uiWidgets) layoutRoot(gtx layout.Context, th *material.Theme, app UIController) layout.Dimensions {
	cfg := app.Config()
	u.syncEditorsFromConfig(cfg)
	p := resolvePalette(cfg.Theme)
	syncThemePalette(th, p)

	paint.Fill(gtx.Ops, p.SurfaceBase)

	return layout.Stack{Alignment: layout.S}.Layout(gtx,
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return u.layoutSidebar(gtx, th, p, app)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					sz := image.Pt(1, gtx.Constraints.Max.Y)
					fillRoundedRect(gtx, sz, 0, p.BorderSubtle)
					return layout.Dimensions{Size: sz}
				}),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					switch u.page {
					case pageSessions:
						return u.layoutSessions(gtx, th, p, app)
					case pageMasters:
						return u.layoutMasters(gtx, th, p, app)
					case pageSettings:
						return u.layoutSettings(gtx, th, p, app)
					default:
						return u.layoutOverview(gtx, th, p, app)
					}
				}),
			)
		}),
		layout.Stacked(func(gtx layout.Context) layout.Dimensions {
			msg := app.CurrentToast()
			if msg == "" {
				return layout.Dimensions{}
			}
			return layout.Inset{Bottom: unit.Dp(20)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawSurfaceBoxStroke(gtx, p.SurfaceRaised, p.BorderStrong, 0.5, 999, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: 12, Right: 16, Top: 8, Bottom: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawDot(gtx, 7, p.StatusSafeText)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, msg, 12, font.Medium, p.TextPrimary)
							}),
						)
					})
				})
			})
		}),
	)
}

func (u *uiWidgets) layoutSidebar(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	w := gtx.Dp(232)
	gtx.Constraints.Min.X = w
	gtx.Constraints.Max.X = w
	fillRoundedRect(gtx, image.Pt(w, gtx.Constraints.Max.Y), 0, p.SurfaceCard)

	id := app.Identity()
	cfg := app.Config()
	running, port, _, tsIP, _, _ := app.StatusSnapshot()
	boundIP, bindIface := app.BoundStatus()
	sessCount := app.SessionCount()
	masterCount := app.MasterCount()

	if u.podToggleBtn.Clicked(gtx) {
		if running {
			app.StopServer()
			app.ShowToast("节点服务已停止")
		} else {
			if err := app.StartServer(); err != nil {
				app.ShowToast("启动失败: " + err.Error())
			} else {
				app.ShowToast("节点服务已启动")
			}
		}
	}
	if u.podScanBtn.Clicked(gtx) {
		app.ScanAsync(false)
		app.ShowToast("正在扫描本地会话…")
	}

	navItems := []struct {
		idx   pageID
		icon  vecIcon
		title string
		badge string
	}{
		{pageOverview, iconOverview, "概览与配对", ""},
		{pageSessions, iconSessions, "本地会话", strconv.Itoa(sessCount)},
		{pageMasters, iconMasters, "已授权主机", strconv.Itoa(masterCount)},
		{pageSettings, iconSettings, "常规设置", ""},
	}
	for i := range navItems {
		if u.navBtns[i].Clicked(gtx) {
			u.page = navItems[i].idx
		}
	}

	return layout.Inset{Left: 12, Right: 12, Top: 16, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
			// Brand Mark (28x28, 7dp radius)
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: 4, Right: 4, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Right: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawBrandBadge(gtx, p, 28)
							})
						}),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, "PrismNode", 14.5, font.SemiBold, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, id.NodeName, 11, font.Normal, p.TextTertiary)
								}),
							)
						}),
					)
				})
			}),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawDivider(gtx, p)
				})
			}),
			// Navigation Rows (Mac PrismSidebarRow: 8dp radius, 34dp height, no border)
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				children := make([]layout.FlexChild, 0, len(navItems))
				rowH := gtx.Dp(34)
				for i, item := range navItems {
					i, item := i, item
					selected := u.page == item.idx
					children = append(children, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Bottom: 3}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return u.navBtns[i].Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								if u.navBtns[i].Hovered() {
									pointer.CursorPointer.Add(gtx.Ops)
								}
								bg := color.NRGBA{}
								fg := p.TextSecondary
								ic := p.TextTertiary
								wt := font.Medium
								pillBg := p.FillSecondary
								if selected {
									bg = p.FillSecondary
									fg = p.TextPrimary
									ic = p.TextPrimary
									wt = font.SemiBold
									pillBg = p.SurfaceCard
								} else if u.navBtns[i].Hovered() {
									bg = p.SurfaceCardHover
									fg = p.TextPrimary
									ic = p.TextSecondary
								}
								return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 8, func(gtx layout.Context) layout.Dimensions {
									gtx.Constraints.Min.Y = rowH
									return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: 8, Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Right: 9}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawVecIcon(gtx, item.icon, 15, ic)
													})
												}),
												layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineLabel(gtx, th, item.title, 13, wt, fg)
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													if item.badge == "" {
														return layout.Dimensions{}
													}
													return drawSurfaceBoxStroke(gtx, pillBg, color.NRGBA{}, 0, 999, func(gtx layout.Context) layout.Dimensions {
														return layout.Inset{Left: 7, Right: 7, Top: 1.5, Bottom: 1.5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawLabel(gtx, th, item.badge, 10.5, font.SemiBold, p.TextSecondary)
														})
													})
												}),
											)
										})
									})
								})
							})
						})
					}))
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, children...)
			}),
			// Bottom Status Pod
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 12, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: 12, Right: 12, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						dotCol := p.TextTertiary
						haloCol := p.FillSecondary
						statusText := "已停止"
						toggleLabel := "启动"
						if running {
							dotCol = p.StatusSafeText
							haloCol = p.StatusSafeFill
							statusText = "运行中"
							toggleLabel = "停止"
						}
						sub := "全部网卡 · 0.0.0.0"
						if bindIface != "" && boundIP != "" && boundIP != "0.0.0.0" {
							sub = bindIface + " · " + boundIP
						} else if bindIface != "" {
							sub = bindIface + " · 未连接"
						} else if tsIP != "" {
							sub = "TS " + tsIP
						}
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Right: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawHaloDot(gtx, 7, 14, dotCol, haloCol)
										})
									}),
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, statusText, 12, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawMonoLabel(gtx, th, fmt.Sprintf(":%d", port), 11, font.Medium, p.TextSecondary)
									}),
								)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: 4, Bottom: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineMono(gtx, th, sub, 10.5, font.Normal, p.TextTertiary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											if !cfg.AllowLAN {
												return layout.Dimensions{}
											}
											return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawBadgePill(gtx, th, p, "LAN", p.StatusInfoFill, p.StatusInfoText)
											})
										}),
									)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Spacing: layout.SpaceBetween}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &u.podToggleBtn, toggleLabel, roleSecondary, true)
									}),
									layout.Rigid(layout.Spacer{Width: 6}.Layout),
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &u.podScanBtn, "扫描", roleSoft, true)
									}),
								)
							}),
						)
					})
				})
			}),
		)
	})
}

func (u *uiWidgets) layoutOverview(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	cfg := app.Config()
	running, port, errMsg, _, _, stats := app.StatusSnapshot()
	boundIP, bindIface := app.BoundStatus()
	code, uri, rem, qrImg := app.PairingSnapshot()
	toolStats := app.ToolStats()
	total := app.SessionCount()
	detected := 0
	maxCount := 1
	for _, ts := range toolStats {
		if ts.Count > 0 {
			detected++
			if ts.Count > maxCount {
				maxCount = ts.Count
			}
		}
	}

	if u.genPairBtn.Clicked(gtx) {
		if c, _, err := app.GeneratePairingTicket(); err != nil {
			app.ShowToast("生成失败: " + err.Error())
		} else {
			app.ShowToast("已生成一次性配对码 " + c)
		}
	}
	if u.copyCodeBtn.Clicked(gtx) && code != "" {
		u.copyText(gtx, app, code, "已复制 6 位配对码")
	}
	if u.copyURIBtn.Clicked(gtx) && uri != "" {
		u.copyText(gtx, app, uri, "已复制 prism-node:// 配对 URI")
	}
	if u.revokePairBtn.Clicked(gtx) {
		app.RevokePairingTicket()
		app.ShowToast("已关闭当前配对窗口")
	}
	if u.rescanBtn.Clicked(gtx) {
		app.ScanAsync(true)
		app.ShowToast("正在重新扫描本地 AI 工具…")
	}

	sections := []layout.Widget{
		// Borderless Page Header
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 20}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, "概览与配对", 20, font.SemiBold, p.TextPrimary, 1.25, 1)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBodyLabel(gtx, th, "支持局域网 UDP 自动发现与 Tailscale 配对，无需手动输入命令行", 12, font.Normal, p.TextSecondary, 1.38, 0)
								})
							}),
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						label := "生成配对码"
						if code != "" {
							label = "刷新配对码"
						}
						return drawIconPillButton(gtx, th, p, &u.genPairBtn, iconKey, label, rolePrimary, false)
					}),
				)
			})
		},
		// Error banner if port/interface bind failed
		func(gtx layout.Context) layout.Dimensions {
			if errMsg == "" {
				return layout.Dimensions{}
			}
			return layout.Inset{Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawSurfaceBoxStroke(gtx, p.StatusDangerFill, withAlpha(p.StatusDangerText, 0x38), 0.5, 10, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: 12, Right: 12, Top: 9, Bottom: 9}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawBodyLabel(gtx, th, "服务异常: "+errMsg, 12, font.Medium, p.StatusDangerText, 1.38, 0)
					})
				})
			})
		},
		// 3-Column Telemetry Strip
		func(gtx layout.Context) layout.Dimensions {
			stateText := "已停止"
			dotCol := p.TextTertiary
			haloCol := p.FillSecondary
			if running {
				stateText = "运行中"
				dotCol = p.StatusSafeText
				haloCol = p.StatusSafeFill
			}
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 14, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "节点服务", 11, font.Medium, p.TextTertiary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: 7, Bottom: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawHaloDot(gtx, 8, 16, dotCol, haloCol)
													})
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawLabel(gtx, th, stateText, 19, font.SemiBold, p.TextPrimary)
												}),
											)
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										displayIP := boundIP
										if displayIP == "" {
											displayIP = "0.0.0.0"
										}
										endpointSub := fmt.Sprintf("%s:%d · %d req", displayIP, port, stats.RequestsServed)
										if bindIface != "" {
											if boundIP != "" && boundIP != "0.0.0.0" {
												endpointSub = fmt.Sprintf("%s · %s:%d · %d req", bindIface, boundIP, port, stats.RequestsServed)
											} else {
												endpointSub = fmt.Sprintf("%s · 未绑定 · %d req", bindIface, stats.RequestsServed)
											}
										}
										return drawSingleLineMono(gtx, th, endpointSub, 10.5, font.Normal, p.TextSecondary)
									}),
								)
							})
						})
					}),
					layout.Rigid(layout.Spacer{Width: 12}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return u.metricCard(gtx, th, p, "已索引会话", strconv.Itoa(total), fmt.Sprintf("%d / %d 个工具检测到记录", detected, len(toolStats)))
					}),
					layout.Rigid(layout.Spacer{Width: 12}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return u.metricCard(gtx, th, p, "已授权主机", strconv.Itoa(stats.ActiveMasters), "Ed25519 双向验签")
					}),
				)
			})
		},
		// Hero Pairing Pass Card
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 11, Bottom: 11}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawVecIcon(gtx, iconKey, 15, p.TextSecondary)
										})
									}),
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "配对二维码与一次性票据", 13, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										if code != "" {
											bg, fg := p.StatusSafeFill, p.StatusSafeText
											if rem < 60 {
												bg, fg = p.StatusCheckFill, p.StatusCheckText
											}
											return drawBadgePill(gtx, th, p, fmt.Sprintf("有效期 %02d:%02d", rem/60, rem%60), bg, fg)
										}
										return drawBadgePill(gtx, th, p, "当前未开放配对", p.StatusNeutralFill, p.StatusNeutralText)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 20, Right: 20, Top: 18, Bottom: 18}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								if code == "" {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Right: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, 12, func(gtx layout.Context) layout.Dimensions {
													return layout.UniformInset(12).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawVecIcon(gtx, iconKey, 20, p.TextTertiary)
													})
												})
											})
										}),
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawLabel(gtx, th, "在 Mac 端打开「服务发现」即可自动找到本节点", 13, font.Medium, p.TextPrimary)
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Top: 3}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawBodyLabel(gtx, th, "生成一次性 6 位配对码后，Mac 端只需输入配对码或扫描 / 粘贴 URI 即可完成双向授权", 12, font.Normal, p.TextSecondary, 1.38, 0)
													})
												}),
											)
										}),
									)
								}
								ttlMax := cfg.PairTTLSeconds
								if ttlMax <= 0 {
									ttlMax = 300
								}
								frac := float32(rem) / float32(ttlMax)
								barCol := p.StatusSafeText
								if rem < 60 {
									barCol = p.StatusCheckText
								}
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									// Framed QR Pass (128x128 cached ImageOp)
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										if qrImg == nil {
											return layout.Dimensions{}
										}
										return layout.Inset{Right: 20}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawSurfaceBoxStroke(gtx, rgb(0xFFFFFF), p.BorderStrong, 1.0, 12, func(gtx layout.Context) layout.Dimensions {
												return layout.UniformInset(8).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													sz := gtx.Dp(128)
													if u.qrOpURI != uri || u.qrOp.Size().X == 0 {
														u.qrOp = paint.NewImageOp(qrImg)
														u.qrOpURI = uri
													}
													img := widget.Image{Src: u.qrOp, Fit: widget.Contain}
													gtx.Constraints.Max = image.Pt(sz, sz)
													gtx.Constraints.Min = image.Pt(sz, sz)
													return img.Layout(gtx)
												})
											})
										})
									}),
									// 6 Digit Keycaps + TTL Bar + Actions + URI
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												digits := make([]layout.FlexChild, 0, len(code)+1)
												for idx, ch := range code {
													ch := string(ch)
													if idx == 3 {
														digits = append(digits, layout.Rigid(layout.Spacer{Width: 12}.Layout))
													} else if idx > 0 {
														digits = append(digits, layout.Rigid(layout.Spacer{Width: 6}.Layout))
													}
													digits = append(digits, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														dw, dh := gtx.Dp(38), gtx.Dp(44)
														gtx.Constraints.Min = image.Pt(dw, dh)
														gtx.Constraints.Max = image.Pt(dw, dh)
														return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderStrong, 1.0, 8, func(gtx layout.Context) layout.Dimensions {
															return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawLabel(gtx, th, ch, 21, font.SemiBold, p.TextPrimary)
															})
														})
													}))
												}
												return layout.Flex{Axis: layout.Horizontal, Alignment: layout.Middle}.Layout(gtx, digits...)
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Top: 12, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawProgressBar(gtx, p, frac, 4, barCol)
												})
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawIconPillButton(gtx, th, p, &u.copyURIBtn, iconCopy, "复制配对 URI", rolePrimary, true)
														})
													}),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawPillButton(gtx, th, p, &u.copyCodeBtn, "复制配对码", roleSecondary, true)
														})
													}),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return drawPillButton(gtx, th, p, &u.revokePairBtn, "关闭配对", roleQuietDestructive, true)
													}),
												)
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Top: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
														return layout.Inset{Left: 10, Right: 10, Top: 7, Bottom: 7}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															lbl := material.Label(th, 10.5, uri)
															lbl.Color = p.TextSecondary
															lbl.Font.Typeface = monoTypeface
															lbl.MaxLines = 2
															lbl.Truncator = "…"
															lbl.WrapPolicy = text.WrapGraphemes
															return lbl.Layout(gtx)
														})
													})
												})
											}),
										)
									}),
								)
							})
						}),
					)
				})
			})
		},
		// Local AI Tools Activity Grid
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 16, Right: 12, Top: 10, Bottom: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "本地 AI 工具采集状态", 13, font.SemiBold, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, fmt.Sprintf("%d / %d 已检测", detected, len(toolStats)), 11, font.Medium, p.TextTertiary)
									})
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									label := "重新扫描"
									if app.IsScanning() {
										label = "扫描中…"
									}
									return drawIconPillButton(gtx, th, p, &u.rescanBtn, iconRefresh, label, roleQuiet, true)
								}),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.UniformInset(16).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							var rows []layout.FlexChild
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
											cells = append(cells, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
												bg := p.SurfaceBase
												border := color.NRGBA{}
												dotCol := p.BorderStrong
												nameCol := p.TextSecondary
												cntCol := p.TextTertiary
												cntText := "0"
												frac := float32(0)
												if !ts.Enabled {
													bg = p.FillSecondary
													nameCol = p.TextTertiary
													cntText = "已停用"
												} else if ts.Count > 0 {
													border = p.BorderSubtle
													dotCol = p.StatusSafeText
													nameCol = p.TextPrimary
													cntCol = p.TextPrimary
													cntText = strconv.Itoa(ts.Count)
													frac = float32(ts.Count) / float32(maxCount)
												}
												return drawSurfaceBoxStroke(gtx, bg, border, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Left: 12, Right: 12, Top: 9, Bottom: 9}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return layout.Inset{Right: 7}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																			return drawDot(gtx, 6, dotCol)
																		})
																	}),
																	layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
																		return drawSingleLineLabel(gtx, th, ts.Name, 12, font.Medium, nameCol)
																	}),
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return drawLabel(gtx, th, cntText, 11, font.SemiBold, cntCol)
																	}),
																)
															}),
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return layout.Inset{Top: 7}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																	barCol := p.ActivityBar
																	if ts.Enabled && ts.Count > 0 {
																		barCol = p.StatusSafeText
																	}
																	return drawProgressBar(gtx, p, frac, 3, barCol)
																})
															}),
														)
													})
												})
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
				)
			})
		},
	}

	return drawScrollList(gtx, th, p, &u.overviewList, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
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
			return drawCenteredMaxWidth(gtx, 880, sections[i])
		})
	})
}

func (u *uiWidgets) metricCard(gtx layout.Context, th *material.Theme, p Palette, title, value, hint string) layout.Dimensions {
	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: 16, Right: 16, Top: 14, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawLabel(gtx, th, title, 11, font.Medium, p.TextTertiary)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Top: 5, Bottom: 3}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawLabel(gtx, th, value, 24, font.SemiBold, p.TextPrimary)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawSingleLineLabel(gtx, th, hint, 11, font.Normal, p.TextSecondary)
				}),
			)
		})
	})
}
