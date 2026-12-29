// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"io"
	"strconv"
	"strings"
	"sync"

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
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

type pageID int

const (
	pageOverview pageID = iota
	pageSessions
	pageDevices
	pageMasters
	pageSettings
)

type uiWidgets struct {
	page         pageID
	onInvalidate func()

	navBtns [5]widget.Clickable

	podToggleBtn widget.Clickable
	podScanBtn   widget.Clickable
	podSyncBtn   widget.Clickable

	// Overview
	roleBtns           [3]widget.Clickable
	overviewWorkerBtn  widget.Clickable
	overviewSyncBtn    widget.Clickable
	genPairBtn         widget.Clickable
	copyCodeBtn        widget.Clickable
	copyURIBtn         widget.Clickable
	revokePairBtn      widget.Clickable
	rescanBtn          widget.Clickable
	installCLISkillBtn widget.Clickable
	copyDigestCmdBtn   widget.Clickable
	overviewList       widget.List
	qrOpURI            string
	qrOp               paint.ImageOp

	// Sessions
	searchEd          widget.Editor
	searchClearBtn    widget.Clickable
	sessSyncBtn       widget.Clickable
	nodeFilter        string
	nodeFilterList    widget.List
	nodeChipBtns      map[string]*widget.Clickable
	toolFilter        string
	toolFilterList    widget.List
	daysFilter        int
	daysBtns          [4]widget.Clickable
	renderMarkdown    bool
	renderModeBtns    [2]widget.Clickable
	toolChipBtns      map[string]*widget.Clickable
	sessionList       widget.List
	detailList        widget.List
	sessionBtns       map[string]*widget.Clickable
	codeCopyBtns      map[string]*widget.Clickable
	codeScrollLists   map[string]*widget.List
	toolExpandBtns    map[string]*widget.Clickable
	toolExpanded      map[string]bool
	selectedSessID    string
	copyMdBtn         widget.Clickable
	exportMdBtn       widget.Clickable
	copyHandoffBtn    widget.Clickable
	copyOutlineCmdBtn widget.Clickable
	openProjDirBtn    widget.Clickable
	filterCache       SessionFilterCache
	mdCache           *markdownCache

	// Async background UI state (FTS5 / live remote query, pairing, CLI install)
	asyncMu       sync.Mutex
	queryKey      string
	queryItems    []store.QueryItem
	queryTotal    int
	queryLoading  bool
	queryErr      string
	querySnippets map[string]string
	pairingBusy   bool
	installingCLI bool

	// Devices (Master / Multi-Master)
	devicesList        widget.List
	devSyncAllBtn      widget.Clickable
	devHealthBtn       widget.Clickable
	discoverySwitchBtn widget.Clickable
	discoveryRescanBtn widget.Clickable
	discCodeEds        map[string]*widget.Editor
	discPairBtns       map[string]*widget.Clickable
	manualURIEd        widget.Editor
	manualCodeEd       widget.Editor
	manualPairBtn      widget.Clickable
	nodeToggleBtns     map[string]*widget.Clickable
	nodeSyncBtns       map[string]*widget.Clickable
	nodeUnpairBtns     map[string]*widget.Clickable

	// Masters (Worker / Multi-Master)
	revokeAllBtn widget.Clickable
	emptyPairBtn widget.Clickable
	revokeBtns   map[string]*widget.Clickable
	copyFPBtns   map[string]*widget.Clickable
	mastersList  widget.List

	// Settings
	settingsList        widget.List
	settingsRoleBtns    [3]widget.Clickable
	syncModeBtns        [2]widget.Clickable
	relaySwitchBtn      widget.Clickable
	autoSyncBtns        [5]widget.Clickable
	gwEnabledBtn        widget.Clickable
	gwPortEd            widget.Editor
	saveGWPortBtn       widget.Clickable
	settingsCLISkillBtn widget.Clickable
	nodeNameEd          widget.Editor
	saveNameBtn         widget.Clickable
	portEd              widget.Editor
	savePortBtn         widget.Clickable
	refreshIfacesBtn    widget.Clickable
	copyFlClashPortBtn  widget.Clickable
	recheckFlClashBtn   widget.Clickable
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

func newUIWidgets(onInvalidate func()) *uiWidgets {
	w := &uiWidgets{
		onInvalidate:    onInvalidate,
		nodeFilter:      "all",
		toolFilter:      "all",
		renderMarkdown:  true,
		nodeChipBtns:    make(map[string]*widget.Clickable),
		toolChipBtns:    make(map[string]*widget.Clickable),
		sessionBtns:     make(map[string]*widget.Clickable),
		codeCopyBtns:    make(map[string]*widget.Clickable),
		codeScrollLists: make(map[string]*widget.List),
		toolExpandBtns:  make(map[string]*widget.Clickable),
		toolExpanded:    make(map[string]bool),
		querySnippets:   make(map[string]string),
		discCodeEds:     make(map[string]*widget.Editor),
		discPairBtns:    make(map[string]*widget.Clickable),
		nodeToggleBtns:  make(map[string]*widget.Clickable),
		nodeSyncBtns:    make(map[string]*widget.Clickable),
		nodeUnpairBtns:  make(map[string]*widget.Clickable),
		revokeBtns:      make(map[string]*widget.Clickable),
		copyFPBtns:      make(map[string]*widget.Clickable),
		ifaceBtns:       make(map[string]*widget.Clickable),
		toolCheckBtns:   make(map[string]*widget.Clickable),
		rmCustomBtns:    make(map[string]*widget.Clickable),
		rmExclBtns:      make(map[string]*widget.Clickable),
		mdCache:         newMarkdownCache(),
	}
	w.overviewList.Axis = layout.Vertical
	w.nodeFilterList.Axis = layout.Horizontal
	w.toolFilterList.Axis = layout.Horizontal
	w.sessionList.Axis = layout.Vertical
	w.detailList.Axis = layout.Vertical
	w.devicesList.Axis = layout.Vertical
	w.mastersList.Axis = layout.Vertical
	w.settingsList.Axis = layout.Vertical
	return w
}

func (u *uiWidgets) requestInvalidate() {
	if u.onInvalidate != nil {
		u.onInvalidate()
	}
}

func (u *uiWidgets) syncEditorsFromConfig(cfg config.NodeConfig) {
	if u.settingsInitialized {
		return
	}
	u.nodeNameEd.SetText(cfg.NodeName)
	u.portEd.SetText(strconv.Itoa(cfg.Port))
	u.gwPortEd.SetText(strconv.Itoa(cfg.GatewayPort))
	u.hostOverrideEd.SetText(cfg.HostOverride)
	u.settingsInitialized = true
}

func (u *uiWidgets) copyText(gtx layout.Context, app UIController, text, toast string) {
	gtx.Execute(clipboard.WriteCmd{Type: "application/text", Data: io.NopCloser(strings.NewReader(text))})
	copyToOSClipboard(text)
	app.ShowToast(toast)
}

func (u *uiWidgets) triggerInstallCLISkill(app UIController) {
	u.asyncMu.Lock()
	if u.installingCLI {
		u.asyncMu.Unlock()
		return
	}
	u.installingCLI = true
	u.asyncMu.Unlock()
	app.ShowToast("正在安装 prism-sessions CLI 与 ai-session-digest Skill…")
	go func() {
		defer func() {
			u.asyncMu.Lock()
			u.installingCLI = false
			u.asyncMu.Unlock()
			u.requestInvalidate()
		}()
		cliPaths, skillPaths, err := app.InstallCLIAndSkill()
		if err != nil {
			app.ShowToast("安装失败: " + err.Error())
			return
		}
		app.ShowToast(fmt.Sprintf("已安装 CLI (%d) 与 Skill (%d)", len(cliPaths), len(skillPaths)))
	}()
}

func (u *uiWidgets) isInstallingCLI() bool {
	u.asyncMu.Lock()
	defer u.asyncMu.Unlock()
	return u.installingCLI
}

func roleBadgeInfo(role string, p Palette) (label string, bg, fg color.NRGBA) {
	switch role {
	case config.RoleMaster:
		return "Master", p.StatusInfoFill, p.StatusInfoText
	case config.RoleMultiMaster:
		return "多 Master", p.StatusSafeFill, p.StatusSafeText
	default:
		return "Node", p.StatusNeutralFill, p.StatusNeutralText
	}
}

func roleIndex(role string) int {
	switch role {
	case config.RoleMaster:
		return 1
	case config.RoleMultiMaster:
		return 2
	default:
		return 0
	}
}

func roleModeDescription(role string) string {
	switch role {
	case config.RoleMaster:
		return "主控汇聚模式：主动发现并同步其他设备的 AI 会话，开启本机 127.0.0.1 网关与 CLI / Skill 检索，不对外开放节点监听端口。"
	case config.RoleMultiMaster:
		return "多 Master 互通模式：同时开启主控汇聚与节点监听，支持多台主力设备双向同步与防环路中继，自动去重且零回声循环。"
	default:
		return "节点采集模式：仅作为被动只读节点开放 :37225 与 UDP 发现信标，等待主控端完成 Ed25519 配对并拉取本机会话。"
	}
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

	// Guard against landing on a role-hidden page after switching role modes.
	if u.page == pageDevices && !cfg.IsMaster() {
		u.page = pageOverview
	}
	if u.page == pageMasters && cfg.RoleMode == config.RoleMaster {
		u.page = pageOverview
	}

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
					case pageDevices:
						return u.layoutDevices(gtx, th, p, app)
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
	w := gtx.Dp(236)
	gtx.Constraints.Min.X = w
	gtx.Constraints.Max.X = w
	fillRoundedRect(gtx, image.Pt(w, gtx.Constraints.Max.Y), 0, p.SurfaceCard)

	id := app.Identity()
	cfg := app.Config()
	snap := app.HubStatus()
	boundIP, bindIface := app.BoundStatus()
	masterCount := app.MasterCount()
	isMaster := cfg.IsMaster()
	isWorker := cfg.RoleMode == config.RoleNode || cfg.RoleMode == config.RoleMultiMaster

	if u.podToggleBtn.Clicked(gtx) {
		if snap.WorkerRunning {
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
	if u.podSyncBtn.Clicked(gtx) {
		go func() {
			app.ShowToast("正在同步全部节点会话…")
			n, err := app.SyncAllNodes(false, false)
			if err != nil {
				app.ShowToast("同步完成（含异常）: " + err.Error())
			} else {
				app.ShowToast(fmt.Sprintf("同步完成，更新 %d 条会话", n))
			}
			u.requestInvalidate()
		}()
	}

	type navItem struct {
		idx   pageID
		btn   *widget.Clickable
		icon  vecIcon
		title string
		badge string
	}
	navItems := []navItem{
		{pageOverview, &u.navBtns[0], iconOverview, "概览", ""},
		{pageSessions, &u.navBtns[1], iconSessions, "会话工作台", strconv.Itoa(snap.TotalSessionCount)},
	}
	if isMaster {
		navItems = append(navItems, navItem{pageDevices, &u.navBtns[2], iconDevices, "设备管理", strconv.Itoa(snap.PairedNodeCount)})
	}
	if isWorker {
		navItems = append(navItems, navItem{pageMasters, &u.navBtns[3], iconMasters, "已授权主机", strconv.Itoa(masterCount)})
	}
	navItems = append(navItems, navItem{pageSettings, &u.navBtns[4], iconSettings, "设置", ""})

	for _, item := range navItems {
		if item.btn.Clicked(gtx) {
			u.page = item.idx
		}
	}

	modeText, modeBg, modeFg := roleBadgeInfo(cfg.RoleMode, p)

	return layout.Inset{Left: 12, Right: 12, Top: 16, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
			// Brand Mark + Mode Badge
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
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, "PrismNode", 14, font.SemiBold, p.TextPrimary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawBadgePill(gtx, th, p, modeText, modeBg, modeFg)
											})
										}),
									)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: 1}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, id.NodeName, 11, font.Normal, p.TextTertiary)
									})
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
			// Dynamic Navigation Rows
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				children := make([]layout.FlexChild, 0, len(navItems))
				rowH := gtx.Dp(34)
				for _, item := range navItems {
					item := item
					selected := u.page == item.idx
					children = append(children, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Bottom: 3}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return item.btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								if item.btn.Hovered() {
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
								} else if item.btn.Hovered() {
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
			// Bottom Status Pod (adapts to RoleMode)
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 12, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: 12, Right: 12, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						dotCol := p.TextTertiary
						haloCol := p.FillSecondary
						statusText := "已停止"
						portText := ""
						sub := ""

						if cfg.RoleMode == config.RoleMaster {
							if snap.GatewayRunning {
								dotCol = p.StatusSafeText
								haloCol = p.StatusSafeFill
								statusText = "主控网关"
								portText = fmt.Sprintf(":%d", snap.GatewayPort)
							} else {
								statusText = "网关已停用"
								portText = fmt.Sprintf(":%d", cfg.GatewayPort)
							}
							sub = fmt.Sprintf("127.0.0.1 · %d 节点", snap.PairedNodeCount)
						} else {
							if snap.WorkerRunning {
								dotCol = p.StatusSafeText
								haloCol = p.StatusSafeFill
								statusText = "节点运行中"
							}
							portText = fmt.Sprintf(":%d", snap.WorkerPort)
							if cfg.RoleMode == config.RoleMultiMaster && snap.GatewayRunning {
								sub = fmt.Sprintf("网关 :%d · %d 节点", snap.GatewayPort, snap.PairedNodeCount)
							} else if bindIface != "" && boundIP != "" && boundIP != "0.0.0.0" {
								sub = bindIface + " · " + boundIP
							} else if bindIface != "" {
								sub = bindIface + " · 未连接"
							} else if snap.TailscaleIP != "" {
								sub = "TS " + snap.TailscaleIP
							} else {
								sub = "全部网卡 · 0.0.0.0"
							}
						}

						toggleLabel := "启动"
						if snap.WorkerRunning {
							toggleLabel = "停止"
						}
						syncLabel := "同步"
						if snap.Syncing {
							syncLabel = "同步中…"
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
										return drawSingleLineLabel(gtx, th, statusText, 12, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawMonoLabel(gtx, th, portText, 11, font.Medium, p.TextSecondary)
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
											if !isWorker || !cfg.AllowLAN {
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
								if cfg.RoleMode == config.RoleMaster {
									return layout.Flex{Spacing: layout.SpaceBetween}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &u.podSyncBtn, syncLabel, rolePrimary, true)
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &u.podScanBtn, "扫描", roleSoft, true)
										}),
									)
								}
								if cfg.RoleMode == config.RoleMultiMaster {
									return layout.Flex{Spacing: layout.SpaceBetween}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &u.podToggleBtn, toggleLabel, roleSecondary, true)
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &u.podSyncBtn, syncLabel, roleSoft, true)
										}),
									)
								}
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
	snap := app.HubStatus()
	boundIP, bindIface := app.BoundStatus()
	code, uri, rem, qrImg := app.PairingSnapshot()
	toolStats := app.ToolStats()
	masterCount := app.MasterCount()
	isMaster := cfg.IsMaster()
	isWorker := cfg.RoleMode == config.RoleNode || cfg.RoleMode == config.RoleMultiMaster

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
	remoteCount := snap.TotalSessionCount - snap.LocalSessionCount
	if remoteCount < 0 {
		remoteCount = 0
	}

	// Role mode 3-way switcher events
	roles := []string{config.RoleNode, config.RoleMaster, config.RoleMultiMaster}
	roleLabels := []string{"Node 节点", "Master 主控", "多 Master 互通"}
	roleBtnsPtr := []*widget.Clickable{&u.roleBtns[0], &u.roleBtns[1], &u.roleBtns[2]}
	for i, r := range roles {
		if u.roleBtns[i].Clicked(gtx) && cfg.RoleMode != r {
			r := r
			if err := app.SetRoleMode(r); err != nil {
				app.ShowToast("切换角色失败: " + err.Error())
			} else {
				lbl, _, _ := roleBadgeInfo(r, p)
				app.ShowToast("已切换至 " + lbl + " 模式")
			}
		}
	}

	if u.overviewWorkerBtn.Clicked(gtx) {
		if snap.WorkerRunning {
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
	if u.overviewSyncBtn.Clicked(gtx) {
		go func() {
			app.ShowToast("正在同步本地与已配对节点…")
			n, err := app.SyncAllNodes(false, false)
			if err != nil {
				app.ShowToast("同步完成（含异常）: " + err.Error())
			} else {
				app.ShowToast(fmt.Sprintf("同步完成，更新 %d 条会话", n))
			}
			u.requestInvalidate()
		}()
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
	if u.installCLISkillBtn.Clicked(gtx) {
		u.triggerInstallCLISkill(app)
	}
	if u.copyDigestCmdBtn.Clicked(gtx) {
		u.copyText(gtx, app, "prism-sessions digest --days 7", "已复制 CLI 摘要命令")
	}

	sections := []layout.Widget{
		// Borderless Page Header
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						sub := "跨设备 AI 编程会话同步节点与主控汇聚工作台"
						if cfg.RoleMode == config.RoleNode {
							sub = "支持局域网 UDP 自动发现与 Tailscale 配对，向主控端提供本机只读会话"
						} else if cfg.RoleMode == config.RoleMaster {
							sub = "汇聚多台设备 AI 会话至本地 SQLite FTS5，提供本机网关与 CLI / Skill 检索"
						}
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, "概览", 20, font.SemiBold, p.TextPrimary, 1.25, 1)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBodyLabel(gtx, th, sub, 12, font.Normal, p.TextSecondary, 1.38, 0)
								})
							}),
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if isWorker {
							label := "生成配对码"
							if code != "" {
								label = "刷新配对码"
							}
							return drawIconPillButton(gtx, th, p, &u.genPairBtn, iconKey, label, rolePrimary, false)
						}
						syncLabel := "立即同步"
						if snap.Syncing {
							syncLabel = "同步中…"
						}
						return drawIconPillButton(gtx, th, p, &u.overviewSyncBtn, iconRefresh, syncLabel, rolePrimary, false)
					}),
				)
			})
		},
		// Role Mode 3-Way Switcher Card
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: 16, Right: 16, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "节点运行角色", 13, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSegmentedControl(gtx, th, p, roleBtnsPtr, roleLabels, roleIndex(cfg.RoleMode))
									}),
								)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBodyLabel(gtx, th, roleModeDescription(cfg.RoleMode), 11.5, font.Normal, p.TextSecondary, 1.38, 0)
								})
							}),
						)
					})
				})
			})
		},
		// Error Banner(s)
		func(gtx layout.Context) layout.Dimensions {
			var errParts []string
			if isWorker && snap.WorkerErr != "" {
				errParts = append(errParts, "节点服务异常: "+snap.WorkerErr)
			}
			if isMaster && snap.GatewayErr != "" {
				errParts = append(errParts, "本机网关异常: "+snap.GatewayErr)
			}
			if len(errParts) == 0 {
				return layout.Dimensions{}
			}
			return layout.Inset{Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawSurfaceBoxStroke(gtx, p.StatusDangerFill, withAlpha(p.StatusDangerText, 0x38), 0.5, 10, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: 12, Right: 12, Top: 9, Bottom: 9}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawBodyLabel(gtx, th, strings.Join(errParts, "  |  "), 12, font.Medium, p.StatusDangerText, 1.38, 0)
					})
				})
			})
		},
		// Service Status & Telemetry Cards
		func(gtx layout.Context) layout.Dimensions {
			var topCards []layout.FlexChild
			if isWorker {
				stateText := "已停止"
				dotCol := p.TextTertiary
				haloCol := p.FillSecondary
				btnLabel := "启动"
				if snap.WorkerRunning {
					stateText = "运行中"
					dotCol = p.StatusSafeText
					haloCol = p.StatusSafeFill
					btnLabel = "停止"
				}
				displayIP := boundIP
				if displayIP == "" {
					displayIP = "0.0.0.0"
				}
				endpointSub := fmt.Sprintf("%s:%d · %d req", displayIP, snap.WorkerPort, snap.Stats.RequestsServed)
				if bindIface != "" {
					if boundIP != "" && boundIP != "0.0.0.0" {
						endpointSub = fmt.Sprintf("%s · %s:%d", bindIface, boundIP, snap.WorkerPort)
					} else {
						endpointSub = fmt.Sprintf("%s · 未绑定", bindIface)
					}
				}
				topCards = append(topCards, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 16, Right: 14, Top: 14, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "节点服务 (Worker)", 11, font.Medium, p.TextTertiary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &u.overviewWorkerBtn, btnLabel, roleSecondary, true)
										}),
									)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: 6, Bottom: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawHaloDot(gtx, 8, 16, dotCol, haloCol)
												})
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawLabel(gtx, th, stateText, 18, font.SemiBold, p.TextPrimary)
											}),
										)
									})
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, endpointSub, 10.5, font.Normal, p.TextSecondary)
								}),
							)
						})
					})
				}))
			}

			if isMaster {
				if len(topCards) > 0 {
					topCards = append(topCards, layout.Rigid(layout.Spacer{Width: 12}.Layout))
				}
				gwState := "已停用"
				dotCol := p.TextTertiary
				haloCol := p.FillSecondary
				if snap.GatewayRunning {
					gwState = "运行中"
					dotCol = p.StatusSafeText
					haloCol = p.StatusSafeFill
				}
				syncModeLabel := "增量镜像"
				if cfg.SyncMode == config.SyncLiveQueryOnly {
					syncModeLabel = "仅实时查询"
				}
				syncBtnLabel := "立即同步"
				if snap.Syncing {
					syncBtnLabel = "同步中…"
				}
				gwSub := fmt.Sprintf("127.0.0.1:%d · %s", snap.GatewayPort, syncModeLabel)
				topCards = append(topCards, layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 16, Right: 14, Top: 14, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "本机网关 (Gateway)", 11, font.Medium, p.TextTertiary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawIconPillButton(gtx, th, p, &u.overviewSyncBtn, iconRefresh, syncBtnLabel, roleSecondary, true)
										}),
									)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: 6, Bottom: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawHaloDot(gtx, 8, 16, dotCol, haloCol)
												})
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawLabel(gtx, th, gwState, 18, font.SemiBold, p.TextPrimary)
											}),
										)
									})
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, gwSub, 10.5, font.Normal, p.TextSecondary)
								}),
							)
						})
					})
				}))
			}

			sessHint := fmt.Sprintf("%d / %d 个工具检测到记录", detected, len(toolStats))
			if isMaster {
				sessHint = fmt.Sprintf("本机 %d · 远端 %d", snap.LocalSessionCount, remoteCount)
			}

			peerTitle := "已授权主机"
			peerVal := strconv.Itoa(masterCount)
			peerHint := "Ed25519 双向验签"
			if cfg.RoleMode == config.RoleMaster {
				peerTitle = "已配对节点"
				peerVal = strconv.Itoa(snap.PairedNodeCount)
				peerHint = "点击左侧「设备管理」添加"
			} else if cfg.RoleMode == config.RoleMultiMaster {
				peerTitle = "配对 / 授权"
				peerVal = fmt.Sprintf("%d / %d", snap.PairedNodeCount, masterCount)
				if snap.RelayEnabled {
					peerHint = "已开启防环路中继"
				} else {
					peerHint = "仅同步，未开启中继"
				}
			}

			bottomCards := []layout.FlexChild{
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return u.metricCard(gtx, th, p, "已索引会话", strconv.Itoa(snap.TotalSessionCount), sessHint)
				}),
				layout.Rigid(layout.Spacer{Width: 12}.Layout),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return u.metricCard(gtx, th, p, peerTitle, peerVal, peerHint)
				}),
			}

			if len(topCards) == 1 {
				// 3-column single row in pure Node or pure Master mode
				row := append(topCards, layout.Rigid(layout.Spacer{Width: 12}.Layout))
				row = append(row, bottomCards...)
				return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Horizontal}.Layout(gtx, row...)
				})
			}

			// 2x2 grid in Multi-Master mode
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Horizontal}.Layout(gtx, topCards...)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Horizontal}.Layout(gtx, bottomCards...)
					}),
				)
			})
		},
		// Hero Pairing Pass Card (visible in Node & Multi-Master)
		func(gtx layout.Context) layout.Dimensions {
			if !isWorker {
				return layout.Dimensions{}
			}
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
													return drawLabel(gtx, th, "在主控端打开「服务发现」即可自动找到本节点", 13, font.Medium, p.TextPrimary)
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Top: 3}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawBodyLabel(gtx, th, "点击右上角生成一次性 6 位配对码后，其他 Master 或多 Master 设备输入配对码或粘贴 URI 即可完成双向授权", 12, font.Normal, p.TextSecondary, 1.38, 0)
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
		// CLI (`prism-sessions`) & Skill (`ai-session-digest`) Card (visible in Master & Multi-Master)
		func(gtx layout.Context) layout.Dimensions {
			if !isMaster {
				return layout.Dimensions{}
			}
			cliInstalled := snap.CLIInstalled
			skillInstalled := snap.SkillInstalled
			cliBg, cliFg, cliTxt := p.StatusNeutralFill, p.StatusNeutralText, "CLI 未安装"
			if cliInstalled {
				cliBg, cliFg, cliTxt = p.StatusSafeFill, p.StatusSafeText, "prism-sessions 已安装"
			}
			skBg, skFg, skTxt := p.StatusNeutralFill, p.StatusNeutralText, "Skill 未安装"
			if skillInstalled {
				skBg, skFg, skTxt = p.StatusSafeFill, p.StatusSafeText, "ai-session-digest 已安装"
			}
			installLbl := "一键安装 CLI 与 Skill"
			if cliInstalled && skillInstalled {
				installLbl = "重新安装 CLI 与 Skill"
			}
			if u.isInstallingCLI() {
				installLbl = "正在安装…"
			}
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 11, Bottom: 11}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawVecIcon(gtx, iconTerminal, 15, p.TextSecondary)
										})
									}),
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "AI Agent CLI 与 Skill 集成", 13, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawBadgePill(gtx, th, p, cliTxt, cliBg, cliFg)
									}),
									layout.Rigid(layout.Spacer{Width: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawBadgePill(gtx, th, p, skTxt, skBg, skFg)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 12, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawBodyLabel(gtx, th, "安装 prism-sessions 命令行与 ai-session-digest Skill 后，Claude Code、Codex、Antigravity 等 AI 助手可通过本机网关渐进式检索跨设备历史会话。", 12, font.Normal, p.TextSecondary, 1.38, 0)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawIconPillButton(gtx, th, p, &u.installCLISkillBtn, iconDownload, installLbl, rolePrimary, true)
												}),
												layout.Rigid(layout.Spacer{Width: 8}.Layout),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawIconPillButton(gtx, th, p, &u.copyDigestCmdBtn, iconCopy, "复制摘要命令", roleSecondary, true)
												}),
												layout.Flexed(1, drawFlexSpacer),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineMono(gtx, th, "prism-sessions digest --days 7", 10.5, font.Normal, p.TextTertiary)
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
		},
		// Local AI Tools Activity Grid
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 16, Right: 12, Top: 10, Bottom: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "AI 编程工具索引状态", 13, font.SemiBold, p.TextPrimary)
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
