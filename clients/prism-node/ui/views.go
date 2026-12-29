// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"io"
	"runtime"
	"strings"
	"sync"
	"time"

	"gioui.org/font"
	"gioui.org/io/clipboard"
	"gioui.org/io/event"
	"gioui.org/io/key"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/op/clip"
	"gioui.org/op/paint"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

type mainMode int

const (
	modeSessions mainMode = iota
	modeDevices
	modeSettings
)

type settingsTab int

const (
	tabSources settingsTab = iota
	tabGateway
	tabNetwork
	tabReading
)

type dropdownKind int

const (
	dropdownNone dropdownKind = iota
	dropdownProject
	dropdownSyncMode
	dropdownAutoSync
	dropdownHandoffTurns
)

type uiWidgets struct {
	mode              mainMode
	activeSettingsTab settingsTab
	activeDropdown    dropdownKind
	onInvalidate      func()

	// Child view states (shared contract with views_sessions.go, views_devices.go, views_settings.go)
	sessions sessionsViewState
	devices  devicesViewState
	settings settingsViewState

	// Sidebar navigation & filters
	sidebarList        widget.List
	daysBtns           [4]widget.Clickable
	nodeAllBtn         widget.Clickable
	nodeLocalBtn       widget.Clickable
	nodeFilterBtns     map[string]*widget.Clickable
	toolAllBtn         widget.Clickable
	toolFilterBtns     map[string]*widget.Clickable
	toolbarDevicesBtn  widget.Clickable
	toolbarSyncBtn     widget.Clickable
	toolbarSettingsBtn widget.Clickable

	// Status dot button & floating popover
	statusBtn             widget.Clickable
	statusScrimBtn        widget.Clickable
	statusCopyAddrBtn     widget.Clickable
	statusDevicesBtn      widget.Clickable
	statusSettingsBtn     widget.Clickable
	statusBtnHovered      bool
	statusCardHovered     bool
	statusCardDirectHover bool
	statusPinned          bool
	statusHoverVis        bool
	statusHoverTimer      *time.Timer
	statusCardTag         int
	statusCardClickTag    int

	// Global keyboard shortcut target
	rootKeyTag int

	// Root dropdown overlay
	dropdownScrimBtn widget.Clickable
	dropdownList     widget.List
	dropdownItemBtns []*widget.Clickable

	// Shared async flags (CLI / Skill install, pairing)
	asyncMu       sync.Mutex
	installingCLI bool
}

func newUIWidgets(onInvalidate func()) *uiWidgets {
	w := &uiWidgets{
		mode:           modeSessions,
		onInvalidate:   onInvalidate,
		nodeFilterBtns: make(map[string]*widget.Clickable),
		toolFilterBtns: make(map[string]*widget.Clickable),
	}
	w.sidebarList.Axis = layout.Vertical
	w.dropdownList.Axis = layout.Vertical
	w.sessions.init()
	w.devices.init()
	w.settings.init()
	return w
}

func (u *uiWidgets) setMode(m mainMode) {
	u.dismissStatusPopover()
	u.closeDropdown()
	u.mode = m
}

func (u *uiWidgets) openSettingsTab(t settingsTab) {
	u.dismissStatusPopover()
	u.closeDropdown()
	u.activeSettingsTab = t
	u.mode = modeSettings
}

func (u *uiWidgets) openDropdown(kind dropdownKind) {
	u.dismissStatusPopover()
	if u.activeDropdown == kind {
		u.activeDropdown = dropdownNone
		return
	}
	u.activeDropdown = kind
}

func (u *uiWidgets) closeDropdown() {
	u.activeDropdown = dropdownNone
}

func (u *uiWidgets) copyText(gtx layout.Context, app UIController, text, toast string) {
	gtx.Execute(clipboard.WriteCmd{Type: "application/text", Data: io.NopCloser(strings.NewReader(text))})
	copyToOSClipboard(text)
	app.ShowToast(toast)
}

func (u *uiWidgets) getBtn(m map[string]*widget.Clickable, key string) *widget.Clickable {
	btn, ok := m[key]
	if !ok {
		btn = &widget.Clickable{}
		m[key] = btn
	}
	return btn
}

func (u *uiWidgets) getEditor(m map[string]*widget.Editor, key string) *widget.Editor {
	ed, ok := m[key]
	if !ok {
		ed = &widget.Editor{SingleLine: true, Submit: true}
		m[key] = ed
	}
	return ed
}

func (u *uiWidgets) requestInvalidate() {
	if u.onInvalidate != nil {
		u.onInvalidate()
	}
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
			app.ShowErrorToast("安装失败: " + err.Error())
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

func (u *uiWidgets) triggerSyncAll(app UIController) {
	cfg := app.Config()
	if cfg.IsMaster() {
		if app.IsSyncing() {
			return
		}
		go func() {
			app.ShowToast("正在同步全部节点会话…")
			n, err := app.SyncAllNodes(false, false)
			if err != nil {
				app.ShowErrorToast("同步完成（含异常）: " + err.Error())
			} else {
				app.ShowToast(fmt.Sprintf("同步完成，更新 %d 条会话", n))
			}
			u.requestInvalidate()
		}()
		return
	}
	app.ScanAsync(false)
	app.ShowToast("正在扫描本地会话…")
}

func (u *uiWidgets) syncRenderDefaults(cfg config.NodeConfig) {
	if !u.sessions.renderDefaultsInit {
		u.sessions.renderDefaultsInit = true
		u.sessions.lastDefaultRenderMD = cfg.DefaultRenderMarkdown
		u.sessions.lastDefaultExpandTools = cfg.DefaultExpandToolSummary
		u.sessions.renderMarkdown = cfg.DefaultRenderMarkdown
		return
	}
	if cfg.DefaultRenderMarkdown != u.sessions.lastDefaultRenderMD {
		u.sessions.lastDefaultRenderMD = cfg.DefaultRenderMarkdown
		u.sessions.renderMarkdown = cfg.DefaultRenderMarkdown
	}
	if cfg.DefaultExpandToolSummary != u.sessions.lastDefaultExpandTools {
		u.sessions.lastDefaultExpandTools = cfg.DefaultExpandToolSummary
		clear(u.sessions.toolExpanded)
	}
}

func (u *uiWidgets) setStatusBtnHover(hover bool) {
	u.asyncMu.Lock()
	defer u.asyncMu.Unlock()
	if hover == u.statusBtnHovered {
		return
	}
	u.statusBtnHovered = hover
	u.updateStatusHoverLocked()
}

func (u *uiWidgets) setStatusCardHover(hover bool) {
	u.asyncMu.Lock()
	defer u.asyncMu.Unlock()
	if hover == u.statusCardHovered {
		return
	}
	u.statusCardHovered = hover
	u.updateStatusHoverLocked()
}

func (u *uiWidgets) updateStatusHoverLocked() {
	if u.statusBtnHovered || u.statusCardHovered {
		if u.statusHoverTimer != nil {
			u.statusHoverTimer.Stop()
			u.statusHoverTimer = nil
		}
		u.statusHoverVis = true
		return
	}
	if u.statusHoverTimer != nil {
		u.statusHoverTimer.Stop()
	}
	u.statusHoverTimer = time.AfterFunc(180*time.Millisecond, func() {
		u.asyncMu.Lock()
		stillIdle := !u.statusBtnHovered && !u.statusCardHovered
		if stillIdle {
			u.statusHoverVis = false
		}
		u.asyncMu.Unlock()
		if stillIdle {
			u.requestInvalidate()
		}
	})
}

func (u *uiWidgets) dismissStatusPopover() {
	u.asyncMu.Lock()
	if u.statusHoverTimer != nil {
		u.statusHoverTimer.Stop()
		u.statusHoverTimer = nil
	}
	u.statusPinned = false
	u.statusHoverVis = false
	u.statusBtnHovered = false
	u.statusCardHovered = false
	u.statusCardDirectHover = false
	u.asyncMu.Unlock()
}

func (u *uiWidgets) isStatusCardVisible() bool {
	u.asyncMu.Lock()
	vis := u.statusHoverVis
	pinned := u.statusPinned
	u.asyncMu.Unlock()
	return pinned || vis
}

func (u *uiWidgets) ensureDropdownBtns(count int) []*widget.Clickable {
	for len(u.dropdownItemBtns) < count {
		u.dropdownItemBtns = append(u.dropdownItemBtns, &widget.Clickable{})
	}
	return u.dropdownItemBtns[:count]
}

// MARK: - Shared package-level helpers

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

func roleBadgeInfo(role string, p Palette) (label string, bg, fg color.NRGBA) {
	switch config.NormalizeRoleMode(role) {
	case config.RoleMaster:
		return "主控中心", p.StatusInfoFill, p.StatusInfoText
	case config.RoleMultiMaster:
		return "多 Master", p.StatusSafeFill, p.StatusSafeText
	default:
		return "工作节点", p.StatusNeutralFill, p.StatusNeutralText
	}
}

func roleModeDescription(role string) string {
	switch config.NormalizeRoleMode(role) {
	case config.RoleMaster:
		return "主控汇聚模式：主动发现并同步其他设备的 AI 会话，开启本机 127.0.0.1 网关与 CLI / Skill 检索，不对外开放节点监听端口。"
	case config.RoleMultiMaster:
		return "多 Master 互通模式：同时开启主控汇聚与节点监听，支持多台主力设备双向同步与防环路中继，自动去重且零回声循环。"
	default:
		return "工作节点模式：仅作为被动只读节点开放监听端口与 UDP 发现信标，等待主控端完成 Ed25519 配对并拉取本机会话。"
	}
}

// MARK: - Root Layout

func (u *uiWidgets) handleGlobalShortcuts(gtx layout.Context, app UIController) {
	for {
		ev, ok := gtx.Event(
			key.Filter{Name: "F", Required: key.ModShortcut},
			key.Filter{Name: ",", Required: key.ModShortcut},
			key.Filter{Name: "R", Required: key.ModShortcut},
			key.Filter{Name: key.NameEscape},
		)
		if !ok {
			break
		}
		ke, ok := ev.(key.Event)
		if !ok || ke.State != key.Press {
			continue
		}
		if ke.Modifiers.Contain(key.ModShortcut) {
			switch ke.Name {
			case "F":
				u.setMode(modeSessions)
				gtx.Execute(key.FocusCmd{Tag: &u.sessions.searchEd})
			case ",":
				u.dismissStatusPopover()
				u.closeDropdown()
				if u.mode == modeSettings {
					u.mode = modeSessions
				} else {
					u.mode = modeSettings
				}
			case "R":
				u.triggerSyncAll(app)
			}
			continue
		}
		if ke.Name == key.NameEscape {
			u.dismissStatusPopover()
			u.closeDropdown()
		}
	}
}

func (u *uiWidgets) layoutRoot(gtx layout.Context, th *material.Theme, app UIController) layout.Dimensions {
	cfg := app.Config()
	u.syncRenderDefaults(cfg)

	p := resolvePalette(cfg.Theme)
	syncThemePalette(th, p)

	// Register global shortcut listener on root viewport.
	event.Op(gtx.Ops, &u.rootKeyTag)
	u.handleGlobalShortcuts(gtx, app)

	// Process click-outside dismiss scrims before painting children.
	if u.statusPinned && u.statusScrimBtn.Clicked(gtx) {
		u.dismissStatusPopover()
	}
	if u.activeDropdown != dropdownNone && u.dropdownScrimBtn.Clicked(gtx) {
		u.closeDropdown()
	}

	paint.Fill(gtx.Ops, p.SurfaceBase)

	return layout.Stack{Alignment: layout.SW}.Layout(gtx,
		// Main horizontal split: 232dp Sidebar | 1px divider | Active Mode Content
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return u.layoutSidebar(gtx, th, p, app, cfg)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					sz := image.Pt(1, gtx.Constraints.Max.Y)
					fillRoundedRect(gtx, sz, 0, p.BorderSubtle)
					return layout.Dimensions{Size: sz}
				}),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					switch u.mode {
					case modeDevices:
						return u.layoutDevices(gtx, th, p, app)
					case modeSettings:
						return u.layoutSettings(gtx, th, p, app)
					default:
						return u.layoutSessions(gtx, th, p, app)
					}
				}),
			)
		}),
		// Transparent click-outside scrim for pinned status popover
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			if !u.statusPinned {
				return layout.Dimensions{}
			}
			return u.statusScrimBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Dimensions{Size: gtx.Constraints.Max}
			})
		}),
		// Floating status popover (bottom-left inset Left:12, Bottom:50)
		layout.Stacked(func(gtx layout.Context) layout.Dimensions {
			if !u.isStatusCardVisible() {
				return layout.Dimensions{}
			}
			return layout.Inset{Left: unit.Dp(12), Bottom: unit.Dp(50)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return u.layoutStatusPopover(gtx, th, p, app, cfg)
			})
		}),
		// Floating toast (bottom-center capsule)
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			msg := app.CurrentToast()
			if msg == "" {
				return layout.Dimensions{}
			}
			isErr := app.ToastIsError()
			return layout.S.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(20), Right: unit.Dp(20), Bottom: unit.Dp(18)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawSurfaceBoxStroke(gtx, p.SurfaceRaised, p.BorderStrong, 1.0, 999, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(16), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										if isErr {
											return drawVecIcon(gtx, iconWarning, 13, p.StatusDangerText)
										}
										return drawDot(gtx, 7, p.StatusSafeText)
									})
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									maxLines := 1
									if isErr {
										maxLines = 2
									}
									return drawBodyLabel(gtx, th, msg, 12, font.Medium, p.TextPrimary, 1.25, maxLines)
								}),
							)
						})
					})
				})
			})
		}),
		// Root dropdown overlay (above all panes, with click-outside dismiss scrim)
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			if u.activeDropdown == dropdownNone {
				return layout.Dimensions{}
			}
			return u.layoutDropdownOverlay(gtx, th, p, app, cfg)
		}),
	)
}

// MARK: - Left Sidebar (232dp)

func (u *uiWidgets) layoutSidebar(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig) layout.Dimensions {
	w := gtx.Dp(232)
	gtx.Constraints.Min.X = w
	gtx.Constraints.Max.X = w
	fillRoundedRect(gtx, image.Pt(w, gtx.Constraints.Max.Y), 0, p.SurfaceCard)

	snap := app.HubStatus()
	pairedNodes := app.PairedNodes()
	nodeStates := app.NodeStates()
	toolStats := app.ToolStats()
	discoveryOn := app.IsDiscoveryScanning()

	// Online enabled remote count
	onlineEnabled := 0
	for _, n := range pairedNodes {
		if n.Enabled && nodeStates[n.NodeID].Online {
			onlineEnabled++
		}
	}

	var subtitle string
	if len(pairedNodes) == 0 {
		subtitle = fmt.Sprintf("共 %d 条会话", snap.TotalSessionCount)
	} else {
		subtitle = fmt.Sprintf("%d 台设备在线 · %d 条会话", onlineEnabled+1, snap.TotalSessionCount)
	}

	// Build enabled tool lookup matching Mac sidebar filter.
	enabledTools := make(map[string]bool, len(cfg.EnabledTools))
	for _, id := range cfg.EnabledTools {
		enabledTools[strings.ToLower(strings.TrimSpace(id))] = true
	}
	visibleTools := make([]ToolStat, 0, len(toolStats))
	for _, ts := range toolStats {
		idLower := strings.ToLower(ts.ID)
		if (enabledTools[idLower] && (ts.Detected || ts.Count > 0)) || (idLower == protocol.ToolCustom && ts.Count > 0) {
			visibleTools = append(visibleTools, ts)
		}
	}

	// Handle sidebar filter clicks.
	dayOpts := []struct {
		days  int
		label string
	}{
		{0, "全部"},
		{1, "今日"},
		{7, "近 7 天"},
		{30, "近 30 天"},
	}
	for i, opt := range dayOpts {
		if u.daysBtns[i].Clicked(gtx) {
			u.sessions.daysFilter = opt.days
			u.setMode(modeSessions)
		}
	}
	if u.nodeAllBtn.Clicked(gtx) {
		u.sessions.nodeFilter = "all"
		u.setMode(modeSessions)
	}
	if u.nodeLocalBtn.Clicked(gtx) {
		u.sessions.nodeFilter = "local"
		u.setMode(modeSessions)
	}
	for _, n := range pairedNodes {
		if u.getBtn(u.nodeFilterBtns, n.NodeID).Clicked(gtx) {
			u.sessions.nodeFilter = n.NodeID
			u.setMode(modeSessions)
		}
	}
	if u.toolAllBtn.Clicked(gtx) {
		u.sessions.toolFilter = "all"
		u.setMode(modeSessions)
	}
	for _, ts := range visibleTools {
		if u.getBtn(u.toolFilterBtns, ts.ID).Clicked(gtx) {
			u.sessions.toolFilter = ts.ID
			u.setMode(modeSessions)
		}
	}

	// Handle bottom toolbar actions.
	if u.statusBtn.Clicked(gtx) {
		u.closeDropdown()
		u.asyncMu.Lock()
		u.statusPinned = !u.statusPinned
		if !u.statusPinned && !u.statusBtnHovered && !u.statusCardHovered {
			u.statusHoverVis = false
		}
		u.asyncMu.Unlock()
	}
	if u.toolbarDevicesBtn.Clicked(gtx) {
		u.dismissStatusPopover()
		u.closeDropdown()
		if u.mode == modeDevices {
			u.mode = modeSessions
		} else {
			u.mode = modeDevices
		}
	}
	if u.toolbarSyncBtn.Clicked(gtx) {
		u.triggerSyncAll(app)
	}
	if u.toolbarSettingsBtn.Clicked(gtx) {
		u.dismissStatusPopover()
		u.closeDropdown()
		if u.mode == modeSettings {
			u.mode = modeSessions
		} else {
			u.mode = modeSettings
		}
	}

	// Update status button hover state.
	u.setStatusBtnHover(u.statusBtn.Hovered())

	dotCol, haloCol, _ := sidebarStatusLevel(p, cfg, snap, pairedNodes, nodeStates)

	// Prepare scrollable sidebar sections.
	sections := []layout.Widget{
		// Section 1: Time Range (2x2 grid)
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: unit.Dp(16)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSidebarSectionLabel(gtx, th, p, "时间范围")
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return u.drawTimePill(gtx, th, p, &u.daysBtns[0], dayOpts[0].days, dayOpts[0].label)
							}),
							layout.Rigid(layout.Spacer{Width: 4}.Layout),
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return u.drawTimePill(gtx, th, p, &u.daysBtns[1], dayOpts[1].days, dayOpts[1].label)
							}),
						)
					}),
					layout.Rigid(layout.Spacer{Height: 4}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return u.drawTimePill(gtx, th, p, &u.daysBtns[2], dayOpts[2].days, dayOpts[2].label)
							}),
							layout.Rigid(layout.Spacer{Width: 4}.Layout),
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return u.drawTimePill(gtx, th, p, &u.daysBtns[3], dayOpts[3].days, dayOpts[3].label)
							}),
						)
					}),
				)
			})
		},
		// Section 2: Devices
		func(gtx layout.Context) layout.Dimensions {
			children := make([]layout.FlexChild, 0, len(pairedNodes)+3)
			children = append(children,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawSidebarSectionLabel(gtx, th, p, "设备")
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					selected := u.mode == modeSessions && u.sessions.nodeFilter == "all"
					return layout.Inset{Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSidebarFilterRow(gtx, th, p, &u.nodeAllBtn, iconLayers, "全部设备", selected, func(gtx layout.Context) layout.Dimensions {
							return drawCountPill(gtx, th, p, formatIntCompact(snap.TotalSessionCount))
						})
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					selected := u.mode == modeSessions && u.sessions.nodeFilter == "local"
					return layout.Inset{Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSidebarFilterRow(gtx, th, p, &u.nodeLocalBtn, iconLaptop, "本机", selected, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Right: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawDot(gtx, 6, p.StatusSafeText)
									})
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawCountPill(gtx, th, p, formatIntCompact(snap.LocalSessionCount))
								}),
							)
						})
					})
				}),
			)
			for _, n := range pairedNodes {
				n := n
				rt := nodeStates[n.NodeID]
				selected := u.mode == modeSessions && u.sessions.nodeFilter == n.NodeID
				dot := p.StatusCheckText
				if !n.Enabled {
					dot = p.TextTertiary
				} else if rt.Online {
					dot = p.StatusSafeText
				}
				btn := u.getBtn(u.nodeFilterBtns, n.NodeID)
				children = append(children, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSidebarFilterRow(gtx, th, p, btn, platformVecIcon(n.Platform), n.NodeName, selected, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									if rt.Syncing {
										return layout.Inset{Right: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawDot(gtx, 6, p.StatusInfoText)
										})
									}
									return layout.Inset{Right: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawDot(gtx, 6, dot)
									})
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									if n.CachedSessionCount <= 0 {
										return layout.Dimensions{}
									}
									return drawCountPill(gtx, th, p, formatIntCompact(n.CachedSessionCount))
								}),
							)
						})
					})
				}))
			}
			return layout.Inset{Bottom: unit.Dp(16)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, children...)
			})
		},
		// Section 3: AI Tools
		func(gtx layout.Context) layout.Dimensions {
			children := make([]layout.FlexChild, 0, len(visibleTools)+2)
			children = append(children,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawSidebarSectionLabel(gtx, th, p, "AI 工具")
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					selected := u.mode == modeSessions && u.sessions.toolFilter == "all"
					return layout.Inset{Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSidebarFilterRow(gtx, th, p, &u.toolAllBtn, iconSparkles, "全部工具", selected, func(gtx layout.Context) layout.Dimensions {
							return drawCountPill(gtx, th, p, formatIntCompact(snap.TotalSessionCount))
						})
					})
				}),
			)
			for _, ts := range visibleTools {
				ts := ts
				selected := u.mode == modeSessions && strings.EqualFold(u.sessions.toolFilter, ts.ID)
				btn := u.getBtn(u.toolFilterBtns, ts.ID)
				children = append(children, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSidebarFilterRow(gtx, th, p, btn, toolVecIcon(ts.ID), ts.Name, selected, func(gtx layout.Context) layout.Dimensions {
							return drawCountPill(gtx, th, p, formatIntCompact(ts.Count))
						})
					})
				}))
			}
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, children...)
		},
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		// Top Brand Mark
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(16), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawBrandBadge(gtx, p, 26)
						})
					}),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "AI 会话", 13.5, font.SemiBold, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: unit.Dp(1)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, subtitle, 11, font.Normal, p.TextTertiary)
								})
							}),
						)
					}),
				)
			})
		}),
		// Vertically scrollable filter body
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawScrollList(gtx, th, p, &u.sidebarList, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
					return sections[i](gtx)
				})
			})
		}),
		// 0.5dp top divider above bottom toolbar
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawDivider(gtx, p)
		}),
		// Bottom Toolbar (44dp height)
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			hPx := gtx.Dp(44)
			gtx.Constraints.Min.Y = hPx
			gtx.Constraints.Max.Y = hPx
			return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.drawStatusDotButton(gtx, p, dotCol, haloCol)
					}),
					layout.Flexed(1, drawFlexSpacer),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconSquareButton(gtx, p, &u.toolbarDevicesBtn, iconDevices, u.mode == modeDevices, discoveryOn)
					}),
					layout.Rigid(layout.Spacer{Width: 4}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconSquareButton(gtx, p, &u.toolbarSyncBtn, iconRefresh, snap.Syncing, false)
					}),
					layout.Rigid(layout.Spacer{Width: 4}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconSquareButton(gtx, p, &u.toolbarSettingsBtn, iconSettings, u.mode == modeSettings, false)
					}),
				)
			})
		}),
	)
}

func drawSidebarSectionLabel(gtx layout.Context, th *material.Theme, p Palette, title string) layout.Dimensions {
	return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(8), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return drawSingleLineLabel(gtx, th, title, 11, font.SemiBold, p.TextTertiary)
	})
}

func (u *uiWidgets) drawTimePill(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, days int, title string) layout.Dimensions {
	selected := u.mode == modeSessions && u.sessions.daysFilter == days
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		bg := p.FillSecondary
		fg := p.TextSecondary
		wt := font.Medium
		if selected {
			bg = p.ActionPrimary
			fg = p.OnActionPrimary
			wt = font.SemiBold
		} else if btn.Hovered() {
			bg = p.FillSecondaryHov
			fg = p.TextPrimary
		}
		return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 6, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Top: unit.Dp(5), Bottom: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawSingleLineLabel(gtx, th, title, 11.5, wt, fg)
				})
			})
		})
	})
}

func (u *uiWidgets) drawStatusDotButton(gtx layout.Context, p Palette, dotCol, haloCol color.NRGBA) layout.Dimensions {
	szPx := gtx.Dp(28)
	gtx.Constraints.Min = image.Point{}
	return u.statusBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if u.statusBtn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		sz := image.Pt(szPx, szPx)
		if u.statusBtn.Hovered() || u.statusPinned {
			fillRoundedRect(gtx, sz, 8, p.FillSecondary)
		}
		gtx.Constraints.Min = sz
		gtx.Constraints.Max = sz
		return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return drawHaloDot(gtx, 9, 17, dotCol, haloCol)
		})
	})
}

func sidebarStatusLevel(p Palette, cfg config.NodeConfig, snap hub.StatusSnapshot, paired []config.PairedNode, states map[string]hub.NodeRuntimeState) (dotCol, haloCol color.NRGBA, level string) {
	if cfg.IsMaster() {
		if !snap.GatewayRunning {
			return p.TextTertiary, p.FillSecondary, "stopped"
		}
		for _, n := range paired {
			if n.Enabled && !states[n.NodeID].Online {
				return p.StatusCheckText, p.StatusCheckFill, "partial"
			}
		}
		return p.StatusSafeText, p.StatusSafeFill, "ok"
	}
	if snap.WorkerRunning {
		return p.StatusSafeText, p.StatusSafeFill, "ok"
	}
	return p.TextTertiary, p.FillSecondary, "stopped"
}

// MARK: - Floating Status Popover (320dp)

func (u *uiWidgets) layoutStatusPopover(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig) layout.Dimensions {
	snap := app.HubStatus()
	pairedNodes := app.PairedNodes()
	nodeStates := app.NodeStates()
	boundIP, bindIface := app.BoundStatus()
	discoveryOn := app.IsDiscoveryScanning()
	discovered := app.DiscoveredNodes()

	dotCol, _, level := sidebarStatusLevel(p, cfg, snap, pairedNodes, nodeStates)
	isMaster := cfg.IsMaster()

	var title string
	if isMaster {
		switch level {
		case "ok":
			title = "本地检索网关 · 运行中"
		case "partial":
			title = "部分节点离线（使用本地缓存）"
		default:
			title = "本地检索网关 · 未开启"
		}
	} else {
		if snap.WorkerRunning {
			title = "工作节点服务 · 运行中"
		} else {
			title = "工作节点服务 · 未开启"
		}
	}

	addrLabel := "网关地址"
	addrVal := ""
	errText := ""
	if isMaster {
		port := snap.GatewayPort
		if port <= 0 {
			port = cfg.GatewayPort
		}
		addrVal = fmt.Sprintf("127.0.0.1:%d", port)
		if !snap.GatewayRunning && snap.GatewayErr != "" {
			errText = snap.GatewayErr
		}
	} else {
		addrLabel = "节点监听"
		port := snap.WorkerPort
		if port <= 0 {
			port = cfg.Port
		}
		host := boundIP
		if host == "" {
			host = "0.0.0.0"
		}
		addrVal = fmt.Sprintf("%s:%d", host, port)
		if !snap.WorkerRunning && snap.WorkerErr != "" {
			errText = snap.WorkerErr
		}
	}

	enabledCount := 0
	onlineCount := 0
	for _, n := range pairedNodes {
		if !n.Enabled {
			continue
		}
		enabledCount++
		if nodeStates[n.NodeID].Online {
			onlineCount++
		}
	}

	ifaceSummary := "自动（全部网卡）"
	ifaceMono := false
	trimmedIface := strings.TrimSpace(bindIface)
	if trimmedIface == "" {
		trimmedIface = strings.TrimSpace(cfg.BindInterface)
	}
	if trimmedIface != "" {
		ifaceMono = true
		if boundIP != "" && boundIP != "0.0.0.0" {
			ifaceSummary = trimmedIface + " · " + boundIP
		} else {
			ifaceSummary = trimmedIface + " · 当前离线"
		}
	}

	lastSync := "尚未同步"
	if snap.Syncing {
		lastSync = "同步中…"
	} else if snap.LastSyncMs > 0 {
		lastSync = formatRelativeMs(snap.LastSyncMs)
	}

	remoteCount := snap.TotalSessionCount - snap.LocalSessionCount
	if remoteCount < 0 {
		remoteCount = 0
	}

	discSummary := "已关闭 · 仅管理已注册"
	discCol := p.TextSecondary
	if discoveryOn {
		pairedByID := make(map[string]bool, len(pairedNodes))
		pairedByHost := make(map[string]bool, len(pairedNodes))
		for _, n := range pairedNodes {
			if n.NodeID != "" {
				pairedByID[n.NodeID] = true
			}
			if n.HostPort != "" {
				pairedByHost[n.HostPort] = true
			}
		}
		nearbyUnpaired := 0
		for _, d := range discovered {
			if (d.NodeID != "" && pairedByID[d.NodeID]) || (d.HostPort != "" && pairedByHost[d.HostPort]) {
				continue
			}
			nearbyUnpaired++
		}
		discSummary = fmt.Sprintf("扫描中 · 发现 %d 台附近节点", nearbyUnpaired)
		discCol = p.StatusSafeText
	}

	// Process card hover events and absorb clicks on empty card space so pinned popover does not dismiss.
	for {
		ev, ok := gtx.Event(pointer.Filter{
			Target: &u.statusCardTag,
			Kinds:  pointer.Enter | pointer.Leave | pointer.Cancel,
		})
		if !ok {
			break
		}
		if pe, ok := ev.(pointer.Event); ok {
			switch pe.Kind {
			case pointer.Enter:
				u.statusCardDirectHover = true
			case pointer.Leave, pointer.Cancel:
				u.statusCardDirectHover = false
			}
		}
	}
	for {
		if _, ok := gtx.Event(pointer.Filter{
			Target: &u.statusCardClickTag,
			Kinds:  pointer.Press | pointer.Release | pointer.Cancel,
		}); !ok {
			break
		}
	}

	// Handle popover actions.
	if u.statusCopyAddrBtn.Clicked(gtx) {
		msg := "已复制网关地址"
		if !isMaster {
			msg = "已复制节点监听地址"
		}
		u.copyText(gtx, app, addrVal, msg)
	}
	if u.statusDevicesBtn.Clicked(gtx) {
		u.setMode(modeDevices)
	}
	if u.statusSettingsBtn.Clicked(gtx) {
		u.setMode(modeSettings)
	}

	wPx := gtx.Dp(320)
	gtx.Constraints.Min.X = wPx
	gtx.Constraints.Max.X = wPx

	pinTag := "悬停预览"
	if u.statusPinned {
		pinTag = "已固定"
	}

	dims := drawSurfaceBoxStroke(gtx, p.SurfaceRaised, p.BorderStrong, 1.0, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Background{}.Layout(gtx,
			func(gtx layout.Context) layout.Dimensions {
				sz := gtx.Constraints.Min
				area := clip.Rect{Max: sz}.Push(gtx.Ops)
				event.Op(gtx.Ops, &u.statusCardClickTag)
				area.Pop()
				return layout.Dimensions{Size: sz}
			},
			func(gtx layout.Context) layout.Dimensions {
				return layout.UniformInset(unit.Dp(12)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						// Header
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Right: unit.Dp(7)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawDot(gtx, 8, dotCol)
										})
									}),
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, title, 12, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, pinTag, 10, font.Medium, p.TextTertiary)
										})
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawDivider(gtx, p)
						}),
						// Info rows
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								rows := []layout.FlexChild{
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawSingleLineLabel(gtx, th, addrLabel, 11.5, font.Medium, p.TextTertiary)
											}),
											layout.Flexed(1, drawFlexSpacer),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawSingleLineMono(gtx, th, addrVal, 11.5, font.Medium, p.TextPrimary)
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Left: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return u.statusCopyAddrBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														if u.statusCopyAddrBtn.Hovered() {
															pointer.CursorPointer.Add(gtx.Ops)
														}
														bg := color.NRGBA{}
														fg := p.TextSecondary
														if u.statusCopyAddrBtn.Hovered() {
															bg = p.FillSecondary
															fg = p.TextPrimary
														}
														sz := image.Pt(gtx.Dp(22), gtx.Dp(22))
														if bg.A > 0 {
															fillRoundedRect(gtx, sz, 6, bg)
														}
														gtx.Constraints.Min = sz
														gtx.Constraints.Max = sz
														return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawVecIcon(gtx, iconCopy, 11, fg)
														})
													})
												})
											}),
										)
									}),
								}
								if errText != "" {
									rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawBodyLabel(gtx, th, errText, 10.5, font.Normal, p.StatusDangerText, 1.3, 2)
										})
									}))
								}
								rows = append(rows,
									layout.Rigid(layout.Spacer{Height: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawStatusRow(gtx, th, p, "设备在线", fmt.Sprintf("%d / %d 远端在线", onlineCount, enabledCount), true)
									}),
									layout.Rigid(layout.Spacer{Height: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawStatusRow(gtx, th, p, "节点角色", roleDisplayTitle(cfg.RoleMode), false)
									}),
									layout.Rigid(layout.Spacer{Height: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawStatusRow(gtx, th, p, "绑定网卡", ifaceSummary, ifaceMono)
									}),
									layout.Rigid(layout.Spacer{Height: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawStatusRow(gtx, th, p, "上次同步", lastSync, false)
									}),
									layout.Rigid(layout.Spacer{Height: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawStatusRow(gtx, th, p, "会话索引", fmt.Sprintf("本机 %d · 远端 %d", snap.LocalSessionCount, remoteCount), true)
									}),
								)
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawDivider(gtx, p)
						}),
						// Footer: Discovery + Quick Nav buttons
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawSingleLineLabel(gtx, th, "服务发现", 11, font.Medium, p.TextTertiary)
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineLabel(gtx, th, discSummary, 11, font.Normal, discCol)
												})
											}),
										)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &u.statusDevicesBtn, "设备管理 ›", roleSecondary, true)
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &u.statusSettingsBtn, "设置 ›", roleQuiet, true)
										})
									}),
								)
							})
						}),
					)
				})
			},
		)
	})

	// Update hover state AFTER laying out child buttons so Hovered() reflects this frame.
	u.setStatusCardHover(u.statusCardDirectHover || u.statusCopyAddrBtn.Hovered() || u.statusDevicesBtn.Hovered() || u.statusSettingsBtn.Hovered())

	// Register non-blocking hover area covering the entire popover card.
	pass := pointer.PassOp{}.Push(gtx.Ops)
	area := clip.Rect{Max: dims.Size}.Push(gtx.Ops)
	event.Op(gtx.Ops, &u.statusCardTag)
	area.Pop()
	pass.Pop()

	return dims
}

func drawStatusRow(gtx layout.Context, th *material.Theme, p Palette, label, value string, mono bool) layout.Dimensions {
	return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawSingleLineLabel(gtx, th, label, 11.5, font.Medium, p.TextTertiary)
		}),
		layout.Flexed(1, drawFlexSpacer),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			if mono {
				return drawSingleLineMono(gtx, th, value, 11.5, font.Medium, p.TextPrimary)
			}
			return drawSingleLineLabel(gtx, th, value, 11.5, font.Medium, p.TextPrimary)
		}),
	)
}

// MARK: - Root Dropdown Overlay

func (u *uiWidgets) layoutDropdownOverlay(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig) layout.Dimensions {
	var (
		items       []string
		selectedIdx = -1
		onSelect    func(idx int)
		insetTop    = unit.Dp(82)
		insetLeft   = unit.Dp(244)
		centered    = false
	)

	switch u.activeDropdown {
	case dropdownProject:
		projects := app.DistinctProjects("")
		items = make([]string, 0, len(projects)+1)
		items = append(items, "全部项目")
		selectedIdx = 0
		for _, proj := range projects {
			if proj == "" {
				continue
			}
			items = append(items, proj)
			if strings.EqualFold(u.sessions.projectFilter, proj) {
				selectedIdx = len(items) - 1
			}
		}
		onSelect = func(idx int) {
			if idx == 0 {
				u.sessions.projectFilter = "all"
			} else if idx > 0 && idx < len(items) {
				u.sessions.projectFilter = items[idx]
			}
		}

	case dropdownSyncMode:
		centered = true
		items = []string{"增量镜像（推荐）", "仅实时查询"}
		selectedIdx = 0
		if cfg.SyncMode == config.SyncLiveQueryOnly {
			selectedIdx = 1
		}
		onSelect = func(idx int) {
			mode := config.SyncIncrementalMirror
			if idx == 1 {
				mode = config.SyncLiveQueryOnly
			}
			if err := app.SetSyncMode(mode); err != nil {
				app.ShowErrorToast("切换同步模式失败: " + err.Error())
			} else {
				app.ShowToast("已更新多节点同步策略")
			}
		}

	case dropdownAutoSync:
		centered = true
		vals := []int{5, 15, 30, 60, 0}
		items = []string{"每 5 分钟", "每 15 分钟", "每 30 分钟", "每 60 分钟", "仅手动"}
		for i, v := range vals {
			if cfg.AutoSyncIntervalMinutes == v {
				selectedIdx = i
				break
			}
		}
		onSelect = func(idx int) {
			if idx < 0 || idx >= len(vals) {
				return
			}
			v := vals[idx]
			if err := app.UpdateConfig(func(c *config.NodeConfig) {
				c.AutoSyncIntervalMinutes = v
			}); err != nil {
				app.ShowErrorToast("保存失败: " + err.Error())
			} else {
				app.ShowToast("已更新自动同步间隔：" + items[idx])
			}
		}

	case dropdownHandoffTurns:
		centered = true
		vals := []int{3, 5, 10, 0}
		items = []string{"最近 3 轮", "最近 5 轮（默认）", "最近 10 轮", "全部回合"}
		for i, v := range vals {
			if cfg.HandoffDefaultTurns == v {
				selectedIdx = i
				break
			}
		}
		onSelect = func(idx int) {
			if idx < 0 || idx >= len(vals) {
				return
			}
			v := vals[idx]
			if err := app.UpdateConfig(func(c *config.NodeConfig) {
				c.HandoffDefaultTurns = v
			}); err != nil {
				app.ShowErrorToast("保存失败: " + err.Error())
			} else {
				app.ShowToast("已更新跨机接力默认轮次：" + items[idx])
			}
		}
	default:
		return layout.Dimensions{}
	}

	btns := u.ensureDropdownBtns(len(items))
	for i, b := range btns {
		if b.Clicked(gtx) {
			if onSelect != nil {
				onSelect(i)
			}
			u.closeDropdown()
			break
		}
	}

	scrimCol := color.NRGBA{}
	if centered {
		scrimCol = rgba(0x000000, 0x26)
	}

	return layout.Stack{Alignment: layout.NW}.Layout(gtx,
		// Click-outside dismiss scrim
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			return u.dropdownScrimBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				sz := gtx.Constraints.Max
				if scrimCol.A > 0 {
					paint.FillShape(gtx.Ops, scrimCol, clip.Rect{Max: sz}.Op())
				}
				return layout.Dimensions{Size: sz}
			})
		}),
		// Anchored or centered popup card
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			popup := func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min = image.Point{}
				maxW := gtx.Dp(280)
				if gtx.Constraints.Max.X > maxW {
					gtx.Constraints.Max.X = maxW
				}
				maxH := gtx.Dp(320)
				if len(items) > 9 && gtx.Constraints.Max.Y > maxH {
					gtx.Constraints.Max.Y = maxH
				}
				if len(items) > 9 && gtx.Constraints.Max.Y > 0 {
					return drawSurfaceBoxStroke(gtx, p.SurfaceRaised, p.BorderStrong, 1.0, 10, func(gtx layout.Context) layout.Dimensions {
						return layout.UniformInset(unit.Dp(5)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							minW := gtx.Dp(200)
							if minW > gtx.Constraints.Max.X {
								minW = gtx.Constraints.Max.X
							}
							return drawScrollList(gtx, th, p, &u.dropdownList, len(items), func(gtx layout.Context, i int) layout.Dimensions {
								b := btns[i]
								sel := i == selectedIdx
								return b.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									if b.Hovered() {
										pointer.CursorPointer.Add(gtx.Ops)
									}
									bg := color.NRGBA{}
									wt := font.Normal
									if b.Hovered() {
										bg = p.FillSecondary
									}
									if sel {
										wt = font.SemiBold
									}
									gtx.Constraints.Min.X = minW
									return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 6, func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.Y = gtx.Dp(28)
										return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													slot := gtx.Dp(16)
													return layout.Inset{Right: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														gtx.Constraints.Min = image.Pt(slot, slot)
														gtx.Constraints.Max = image.Pt(slot, slot)
														if !sel {
															return layout.Dimensions{Size: image.Pt(slot, slot)}
														}
														return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawVecIcon(gtx, iconCheck, 11.5, p.TextPrimary)
														})
													})
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineLabel(gtx, th, items[i], 12, wt, p.TextPrimary)
												}),
											)
										})
									})
								})
							})
						})
					})
				}
				return drawDropdownPopup(gtx, th, p, items, selectedIdx, btns)
			}

			if centered {
				return layout.Center.Layout(gtx, popup)
			}
			// Clamp horizontal anchor if window is narrow.
			if runtime.GOOS == "darwin" {
				insetTop = unit.Dp(84)
			}
			return layout.Inset{Left: insetLeft, Top: insetTop, Right: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, popup)
		}),
	)
}
