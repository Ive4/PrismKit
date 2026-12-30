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
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
)

type navPage int

const (
	pageOverview navPage = iota
	pageSessions
	pageInbox
	pageKnowledge
	pageDistill
	pageContext
	pageDevices
	pageIntegrations
	pageSettings
)

type settingsSection int

const (
	setSecGeneral settingsSection = iota
	setSecSources
	setSecSync
	setSecMemory
	setSecRunner
	setSecReading
)

type dropdownKind int

const (
	dropdownNone dropdownKind = iota
	dropdownSessDevice
	dropdownSessTool
	dropdownSessProject
	dropdownSessDistill
	dropdownSessHandoff
	dropdownKBSmart
	dropdownDistillRunner
	dropdownCtxProject
	dropdownSyncMode
	dropdownAutoSync
	dropdownHandoffTurns
	dropdownLandingTab
	dropdownRunnerPreset
	dropdownWeeklyWeekday
	dropdownWikiSkillPick
	dropdownMemoryModel
	dropdownMemoryThinking
	dropdownMemoryConcurrency
)

type uiWidgets struct {
	page           navPage
	activeSettings settingsSection
	activeDropdown dropdownKind
	pendingDevHealth bool
	onInvalidate   func()
	landingApplied bool

	// Non-blocking AI Memory cache
	mem memoryViewCache

	// Child view states
	overview     overviewViewState
	sessions     sessionsViewState
	inbox        inboxViewState
	kb           knowledgeViewState
	distill      distillViewState
	context      contextViewState
	devices      devicesViewState
	integrations integrationsViewState
	settings     settingsViewState
	overlays     overlaysState

	// Left navigation rail widgets
	sidebarList        widget.List
	sideSearchBtn      widget.Clickable
	navBtns            [8]widget.Clickable // Overview, Sessions, Inbox, Knowledge, Distill, Context, Devices, Integrations
	toolbarSyncBtn     widget.Clickable
	toolbarSettingsBtn widget.Clickable

	// Persistent status footer & popover
	statusBtn         widget.Clickable
	statusScrimBtn    widget.Clickable
	statusCopyAddrBtn widget.Clickable
	statusStartGWBtn  widget.Clickable
	statusDevicesBtn  widget.Clickable
	statusIntegBtn    widget.Clickable
	statusPinned      bool
	statusCardClickTag int

	// Global keyboard shortcut listener
	rootKeyTag int

	// Dropdown overlay
	dropdownScrimBtn widget.Clickable
	dropdownList     widget.List
	dropdownItemBtns []*widget.Clickable

	// Async coordination
	asyncMu       sync.Mutex
	installingCLI bool
}

func newUIWidgets(onInvalidate func()) *uiWidgets {
	w := &uiWidgets{
		page:           pageOverview,
		activeSettings: setSecGeneral,
		onInvalidate:   onInvalidate,
	}
	w.sidebarList.Axis = layout.Vertical
	w.dropdownList.Axis = layout.Vertical
	w.overview.init()
	w.sessions.init()
	w.inbox.init()
	w.kb.init()
	w.distill.init()
	w.context.init()
	w.devices.init()
	w.integrations.init()
	w.settings.init()
	w.overlays.init()
	return w
}

func (u *uiWidgets) setPage(p navPage) {
	u.dismissStatusPopover()
	u.closeDropdown()
	if p == pageDevices && u.page != pageDevices {
		u.pendingDevHealth = true
	}
	u.page = p
}

func (u *uiWidgets) openSettingsSection(sec settingsSection) {
	u.dismissStatusPopover()
	u.closeDropdown()
	u.activeSettings = sec
	u.page = pageSettings
}

func (u *uiWidgets) openSessionByID(globalID string) {
	if strings.TrimSpace(globalID) == "" {
		return
	}
	u.sessions.selectedSessID = globalID
	u.sessions.showAllFiles = false
	clear(u.sessions.toolExpanded)
	u.setPage(pageSessions)
}

func (u *uiWidgets) openNoteByPath(relPath string) {
	if strings.TrimSpace(relPath) == "" {
		return
	}
	u.kb.mode = "browse"
	u.kb.selected = relPath
	u.kb.smart = ""
	u.kb.folder = ""
	u.kb.searchEd.SetText("")
	u.setPage(pageKnowledge)
}

func (u *uiWidgets) openInboxByID(id, status string) {
	if strings.TrimSpace(id) == "" {
		return
	}
	if status != "" {
		u.inbox.filter = status
	}
	u.inbox.isDraft = false
	u.inbox.selectedID = id
	u.inbox.loadedID = ""
	u.setPage(pageInbox)
}

func (u *uiWidgets) openVaultOnboarding() {
	u.setPage(pageInbox)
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

func (u *uiWidgets) dismissStatusPopover() {
	u.statusPinned = false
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
	app.ShowToast("正在安装 CLI 与 Agent Skills…")
	go func() {
		defer func() {
			u.asyncMu.Lock()
			u.installingCLI = false
			u.asyncMu.Unlock()
			u.requestInvalidate()
		}()
		if err := app.MemoryInstallAllTools(); err != nil {
			app.ShowErrorToast("安装失败: " + err.Error())
			return
		}
		app.ShowToast("已安装 CLI 与 Agent Skills")
		u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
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
			u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
		}()
		return
	}
	app.ScanAsync(false)
	app.ShowToast("正在扫描本地会话…")
	u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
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

func (u *uiWidgets) applyLandingTab(cfg config.NodeConfig) {
	if u.landingApplied {
		return
	}
	u.landingApplied = true
	switch strings.ToLower(strings.TrimSpace(cfg.Memory.DefaultLandingTab)) {
	case "sessions":
		u.page = pageSessions
	case "inbox":
		u.page = pageInbox
	default:
		u.page = pageOverview
	}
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
		return "多主", p.StatusSafeFill, p.StatusSafeText
	default:
		return "节点", p.StatusNeutralFill, p.StatusNeutralText
	}
}

func roleModeDescription(role string) string {
	switch config.NormalizeRoleMode(role) {
	case config.RoleMaster:
		return "主控汇聚模式：主动发现并同步其他设备的 AI 会话，开启本机 127.0.0.1 网关与 CLI / Skill 检索，不对外开放节点监听端口。"
	case config.RoleMultiMaster:
		return "多主互通模式：同时开启主控汇聚与节点监听，支持多台主力设备双向同步与防环路中继，自动去重且零回声循环。"
	default:
		return "工作节点模式：仅作为被动只读节点开放监听端口与 UDP 发现信标，等待主控端完成 Ed25519 配对并拉取本机会话。"
	}
}

// MARK: - Global Keyboard Shortcuts

func (u *uiWidgets) handleGlobalShortcuts(gtx layout.Context, app UIController) {
	for {
		ev, ok := gtx.Event(
			key.Filter{Name: "K", Required: key.ModShortcut},
			key.Filter{Name: "F", Required: key.ModShortcut},
			key.Filter{Name: ",", Required: key.ModShortcut},
			key.Filter{Name: "R", Required: key.ModShortcut},
			key.Filter{Name: "1", Required: key.ModShortcut},
			key.Filter{Name: "2", Required: key.ModShortcut},
			key.Filter{Name: "3", Required: key.ModShortcut},
			key.Filter{Name: "4", Required: key.ModShortcut},
			key.Filter{Name: "5", Required: key.ModShortcut},
			key.Filter{Name: "6", Required: key.ModShortcut},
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
			case "K":
				if u.overlays.paletteOpen {
					u.overlays.paletteOpen = false
				} else {
					u.openCommandPalette()
				}
			case "1":
				u.setPage(pageOverview)
			case "2":
				u.setPage(pageSessions)
			case "3":
				u.setPage(pageInbox)
			case "4":
				u.setPage(pageKnowledge)
			case "5":
				u.setPage(pageDistill)
			case "6":
				u.setPage(pageContext)
			case "F":
				if u.page == pageKnowledge {
					u.kb.mode = "browse"
					gtx.Execute(key.FocusCmd{Tag: &u.kb.searchEd})
				} else {
					u.setPage(pageSessions)
					gtx.Execute(key.FocusCmd{Tag: &u.sessions.searchEd})
				}
			case ",":
				u.dismissStatusPopover()
				u.closeDropdown()
				if u.page == pageSettings {
					u.page = pageOverview
				} else {
					u.page = pageSettings
				}
			case "R":
				u.triggerSyncAll(app)
			}
			continue
		}
		if ke.Name == key.NameEscape {
			if u.overlays.paletteOpen {
				u.overlays.paletteOpen = false
			} else if u.overlays.distillOpen {
				u.overlays.distillOpen = false
			} else if u.overlays.pairOpen {
				u.overlays.pairOpen = false
			} else if u.activeDropdown != dropdownNone {
				u.closeDropdown()
			} else if u.statusPinned {
				u.dismissStatusPopover()
			}
		}
	}
}

// MARK: - Root Shell

func (u *uiWidgets) layoutRoot(gtx layout.Context, th *material.Theme, app UIController) layout.Dimensions {
	cfg := app.Config()
	u.syncRenderDefaults(cfg)
	u.applyLandingTab(cfg)

	// Non-blocking periodic background refresh for AI Memory snapshot.
	u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, false)
	memSnap := u.mem.snapshot()

	p := resolvePalette(cfg.Theme)
	syncThemePalette(th, p)

	event.Op(gtx.Ops, &u.rootKeyTag)
	u.handleGlobalShortcuts(gtx, app)

	if u.statusPinned && u.statusScrimBtn.Clicked(gtx) {
		u.dismissStatusPopover()
	}
	if u.activeDropdown != dropdownNone && u.dropdownScrimBtn.Clicked(gtx) {
		u.closeDropdown()
	}

	paint.Fill(gtx.Ops, p.SurfaceBase)

	return layout.Stack{Alignment: layout.SW}.Layout(gtx,
		// Main Shell: 232dp Sidebar | 1px divider | Active Page
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return u.layoutSidebar(gtx, th, p, app, cfg, memSnap)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					sz := image.Pt(1, gtx.Constraints.Max.Y)
					fillRoundedRect(gtx, sz, 0, p.BorderSubtle)
					return layout.Dimensions{Size: sz}
				}),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					switch u.page {
					case pageSessions:
						return u.layoutSessions(gtx, th, p, app, memSnap)
					case pageInbox:
						return u.layoutInbox(gtx, th, p, app, cfg, memSnap)
					case pageKnowledge:
						return u.layoutKnowledge(gtx, th, p, app, cfg, memSnap)
					case pageDistill:
						return u.layoutDistill(gtx, th, p, app, cfg, memSnap)
					case pageContext:
						return u.layoutContext(gtx, th, p, app, cfg, memSnap)
					case pageDevices:
						return u.layoutDevices(gtx, th, p, app)
					case pageIntegrations:
						return u.layoutIntegrations(gtx, th, p, app, cfg, memSnap)
					case pageSettings:
						return u.layoutSettings(gtx, th, p, app, memSnap)
					default:
						return u.layoutOverview(gtx, th, p, app, cfg, memSnap)
					}
				}),
			)
		}),
		// Status popover scrim
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			if !u.statusPinned {
				return layout.Dimensions{}
			}
			return u.statusScrimBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Dimensions{Size: gtx.Constraints.Max}
			})
		}),
		// Status popover
		layout.Stacked(func(gtx layout.Context) layout.Dimensions {
			if !u.statusPinned {
				return layout.Dimensions{}
			}
			return layout.Inset{Left: unit.Dp(10), Bottom: unit.Dp(54)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return u.layoutStatusPopover(gtx, th, p, app, cfg)
			})
		}),
		// Dropdown overlay
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			if u.activeDropdown == dropdownNone {
				return layout.Dimensions{}
			}
			return u.layoutDropdownOverlay(gtx, th, p, app, cfg, memSnap)
		}),
		// Command Palette overlay
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			if !u.overlays.paletteOpen {
				return layout.Dimensions{}
			}
			return u.layoutCommandPalette(gtx, th, p, app, memSnap)
		}),
		// Distill-to-Memory Sheet
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			if !u.overlays.distillOpen {
				return layout.Dimensions{}
			}
			return u.layoutDistillSheet(gtx, th, p, app)
		}),
		// 6-Digit Pairing Sheet
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			if !u.overlays.pairOpen {
				return layout.Dimensions{}
			}
			return u.layoutPairingSheet(gtx, th, p, app)
		}),
		// Floating toast capsule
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
											return drawVecIcon(gtx, iconXCircle, 14, p.StatusDangerText)
										}
										return drawVecIcon(gtx, iconCheckCircle, 14, p.StatusSafeText)
									})
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawBodyLabel(gtx, th, msg, 12, font.Medium, p.TextPrimary, 1.25, 2)
								}),
							)
						})
					})
				})
			})
		}),
	)
}

// MARK: - Left Navigation Rail (232dp)

func (u *uiWidgets) layoutSidebar(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, memSnap MemorySnapshot) layout.Dimensions {
	w := gtx.Dp(232)
	gtx.Constraints.Min.X = w
	gtx.Constraints.Max.X = w
	fillRoundedRect(gtx, image.Pt(w, gtx.Constraints.Max.Y), 0, p.SurfaceCard)

	hubSnap := app.HubStatus()
	pairedNodes := app.PairedNodes()
	nodeStates := app.NodeStates()

	if u.sideSearchBtn.Clicked(gtx) {
		u.openCommandPalette()
	}
	navPages := [8]navPage{pageOverview, pageSessions, pageInbox, pageKnowledge, pageDistill, pageContext, pageDevices, pageIntegrations}
	for i, pg := range navPages {
		if u.navBtns[i].Clicked(gtx) {
			u.setPage(pg)
		}
	}
	if u.statusBtn.Clicked(gtx) {
		u.closeDropdown()
		u.statusPinned = !u.statusPinned
	}
	if u.toolbarSyncBtn.Clicked(gtx) {
		u.triggerSyncAll(app)
	}
	if u.toolbarSettingsBtn.Clicked(gtx) {
		u.setPage(pageSettings)
	}

	pendingInbox := countPendingInbox(memSnap.Inbox)
	if memSnap.Status.PendingInboxCount > pendingInbox {
		pendingInbox = memSnap.Status.PendingInboxCount
	}
	errs, warns, _ := countLintErrorsAndWarnings(memSnap.Lint)
	hasLint := (errs + warns) > 0
	offlineNodes := 0
	for _, n := range pairedNodes {
		if n.Enabled {
			st := nodeStates[n.NodeID]
			if st.LastCheckedMs > 0 && !st.Online {
				offlineNodes++
			}
		}
	}
	dotCol, haloCol, level := sidebarStatusLevel(p, cfg, hubSnap, pairedNodes, nodeStates)
	statusTitle := "网关运行中"
	statusSub := fmt.Sprintf("%d/%d 在线 · %s", len(pairedNodes)-offlineNodes+1, len(pairedNodes)+1, formatRelativeMs(hubSnap.LastSyncMs))
	if hubSnap.Syncing {
		statusSub = "同步中…"
	}
	if cfg.IsMaster() {
		if level == "stopped" {
			statusTitle = "检索网关未开启"
			statusSub = "CLI 将回退为直接读库"
		} else if level == "partial" {
			statusTitle = fmt.Sprintf("%d 台设备离线", offlineNodes)
			statusSub = "离线设备使用本地缓存"
		}
	} else {
		if hubSnap.WorkerRunning {
			statusTitle = "工作节点在线"
			statusSub = fmt.Sprintf("监听 :%d", hubSnap.WorkerPort)
		} else {
			statusTitle = "工作节点未启动"
			statusSub = "等待开启服务"
		}
	}

	groupLabel := func(txt string) layout.Widget {
		return func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(8), Top: unit.Dp(12), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawSingleLineLabel(gtx, th, txt, 11, font.Medium, p.TextTertiary)
			})
		}
	}

	navRow := func(idx int, ic vecIcon, label string, trail layout.Widget) layout.Widget {
		pg := navPages[idx]
		btn := &u.navBtns[idx]
		return func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: unit.Dp(1)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawNavRow(gtx, th, p, btn, ic, label, u.page == pg, trail)
			})
		}
	}

	vr := memSnap.Status.VaultExists
	rows := []layout.Widget{
		navRow(0, iconOverview, "概览", nil),
		groupLabel("会话"),
		navRow(1, iconChat, "全部会话", func(gtx layout.Context) layout.Dimensions {
			if hubSnap.TotalSessionCount <= 0 {
				return layout.Dimensions{}
			}
			return drawSingleLineLabel(gtx, th, formatIntCompact(hubSnap.TotalSessionCount), 11, font.Medium, p.TextTertiary)
		}),
		groupLabel("记忆"),
		navRow(2, iconInbox, "收件箱", func(gtx layout.Context) layout.Dimensions {
			if !vr || pendingInbox <= 0 {
				return layout.Dimensions{}
			}
			return drawCountPillColored(gtx, th, formatIntCompact(pendingInbox), p.StatusCheckFill, p.StatusCheckText)
		}),
		navRow(3, iconBook, "知识库", func(gtx layout.Context) layout.Dimensions {
			if !vr || !hasLint {
				return layout.Dimensions{}
			}
			return drawDot(gtx, 7, p.StatusCheckText)
		}),
		navRow(4, iconSparkles, "整理", func(gtx layout.Context) layout.Dimensions {
			if !vr {
				return layout.Dimensions{}
			}
			if memSnap.Distill.Running {
				return drawSmallSpinner(gtx, p, 12, false)
			}
			if memSnap.Diff != nil && len(memSnap.Diff.ChangedFiles) > 0 {
				return drawCountPillColored(gtx, th, "待提交", p.StatusInfoFill, p.StatusInfoText)
			}
			if memSnap.Status.UndistilledSessionCount > 0 {
				return drawSingleLineLabel(gtx, th, formatIntCompact(memSnap.Status.UndistilledSessionCount), 11, font.Medium, p.TextTertiary)
			}
			return layout.Dimensions{}
		}),
		navRow(5, iconLayers, "上下文", nil),
		groupLabel("连接"),
		navRow(6, iconDevices, "设备", func(gtx layout.Context) layout.Dimensions {
			if offlineNodes <= 0 {
				return layout.Dimensions{}
			}
			return drawDot(gtx, 7, p.StatusCheckText)
		}),
		navRow(7, iconPlug, "接入", func(gtx layout.Context) layout.Dimensions {
			if hubSnap.GatewayRunning || !cfg.IsMaster() {
				return layout.Dimensions{}
			}
			return drawDot(gtx, 7, p.TextTertiary)
		}),
	}

	topPad := unit.Dp(16)
	if runtime.GOOS == "darwin" {
		topPad = unit.Dp(26)
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		// Brand mark
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(14), Right: unit.Dp(14), Top: topPad, Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawBrandBadge(gtx, p, 32)
					}),
					layout.Rigid(layout.Spacer{Width: 10}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "AI 记忆", 13.5, font.SemiBold, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "会话 · 知识 · 设备", 10.8, font.Normal, p.TextTertiary)
							}),
						)
					}),
				)
			})
		}),
		// Global Search / Command Palette trigger
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return u.sideSearchBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					bg := p.FillSecondary
					if u.sideSearchBtn.Hovered() {
						pointer.CursorPointer.Add(gtx.Ops)
						bg = p.FillSecondaryHov
					}
					hPx := gtx.Dp(28)
					return drawSurfaceBoxStroke(gtx, bg, p.BorderSubtle, 0.5, 14, func(gtx layout.Context) layout.Dimensions {
						gtx.Constraints.Min.Y = hPx
						gtx.Constraints.Min.X = gtx.Constraints.Max.X
						return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconSearch, 12.5, p.TextTertiary) }),
								layout.Rigid(layout.Spacer{Width: 7}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, "搜索或执行命令", 11.8, font.Normal, p.TextTertiary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawKeycap(gtx, th, p, shortcutModLabel("K"))
								}),
							)
						})
					})
				})
			})
		}),
		// Grouped nav
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawScrollList(gtx, th, p, &u.sidebarList, len(rows), func(gtx layout.Context, i int) layout.Dimensions {
					return rows[i](gtx)
				})
			})
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
		// Persistent bottom status footer
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(8), Top: unit.Dp(7), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return u.statusBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							bg := color.NRGBA{}
							if u.statusBtn.Hovered() || u.statusPinned {
								bg = p.SurfaceCardHover
							}
							if u.statusBtn.Hovered() {
								pointer.CursorPointer.Add(gtx.Ops)
							}
							return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 8, func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(6), Top: unit.Dp(5), Bottom: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawHaloDot(gtx, 7.5, 13.5, dotCol, haloCol)
										}),
										layout.Rigid(layout.Spacer{Width: 8}.Layout),
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineLabel(gtx, th, statusTitle, 11.8, font.SemiBold, p.TextPrimary)
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawSingleLineLabel(gtx, th, statusSub, 10.2, font.Normal, p.TextTertiary)
												}),
											)
										}),
									)
								})
							})
						})
					}),
					layout.Rigid(layout.Spacer{Width: 2}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconSquareButton(gtx, p, &u.toolbarSyncBtn, iconRefresh, hubSnap.Syncing, false)
					}),
					layout.Rigid(layout.Spacer{Width: 2}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconSquareButton(gtx, p, &u.toolbarSettingsBtn, iconSettings, u.page == pageSettings, false)
					}),
				)
			})
		}),
	)
}

func sidebarStatusLevel(p Palette, cfg config.NodeConfig, snap hub.StatusSnapshot, paired []config.PairedNode, states map[string]hub.NodeRuntimeState) (dotCol, haloCol color.NRGBA, level string) {
	if cfg.IsMaster() {
		if !snap.GatewayRunning {
			return p.TextTertiary, p.FillSecondary, "stopped"
		}
		for _, n := range paired {
			if n.Enabled {
				st := states[n.NodeID]
				if st.LastCheckedMs > 0 && !st.Online {
					return p.StatusCheckText, p.StatusCheckFill, "partial"
				}
			}
		}
		return p.StatusSafeText, p.StatusSafeFill, "ok"
	}
	if snap.WorkerRunning {
		return p.StatusSafeText, p.StatusSafeFill, "ok"
	}
	return p.TextTertiary, p.FillSecondary, "stopped"
}

// MARK: - Status Popover

func (u *uiWidgets) layoutStatusPopover(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig) layout.Dimensions {
	snap := app.HubStatus()
	paired := app.PairedNodes()
	states := app.NodeStates()
	dotCol, haloCol, level := sidebarStatusLevel(p, cfg, snap, paired, states)
	online := 0
	offline := 0
	total := 0
	for _, n := range paired {
		if n.Enabled {
			total++
			st := states[n.NodeID]
			if st.Online {
				online++
			} else if st.LastCheckedMs > 0 {
				offline++
			}
		}
	}
	title := "网关运行中"
	if cfg.IsMaster() && level == "stopped" {
		title = "检索网关未开启"
	} else if cfg.IsMaster() && level == "partial" {
		title = fmt.Sprintf("%d 台设备离线", offline)
	} else if !cfg.IsMaster() {
		title = condStr(snap.WorkerRunning, "工作节点运行中", "工作节点未启动")
	}

	gwPort := snap.GatewayPort
	if gwPort <= 0 {
		gwPort = cfg.GatewayPort
	}
	addr := fmt.Sprintf("127.0.0.1:%d", gwPort)
	remote := snap.TotalSessionCount - snap.LocalSessionCount
	if remote < 0 {
		remote = 0
	}

	if u.statusStartGWBtn.Clicked(gtx) {
		go func() {
			_ = app.StartGatewayServer()
			u.requestInvalidate()
		}()
	}
	if u.statusCopyAddrBtn.Clicked(gtx) {
		u.copyText(gtx, app, addr, "已复制网关地址")
	}
	if u.statusDevicesBtn.Clicked(gtx) {
		u.setPage(pageDevices)
	}
	if u.statusIntegBtn.Clicked(gtx) {
		u.setPage(pageIntegrations)
	}

	wPx := gtx.Dp(296)
	gtx.Constraints.Min.X = wPx
	gtx.Constraints.Max.X = wPx
	return drawSurfaceBoxStroke(gtx, p.SurfaceRaised, p.BorderStrong, 1.0, 12, func(gtx layout.Context) layout.Dimensions {
		return layout.Background{}.Layout(gtx,
			func(gtx layout.Context) layout.Dimensions {
				sz := gtx.Constraints.Min
				area := clip.Rect{Max: sz}.Push(gtx.Ops)
				event.Op(gtx.Ops, &u.statusCardClickTag)
				area.Pop()
				return layout.Dimensions{Size: sz}
			},
			func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(14), Right: unit.Dp(14), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					var foot []layout.FlexChild
					if cfg.IsMaster() && !snap.GatewayRunning {
						foot = append(foot, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawPillButton(gtx, th, p, &u.statusStartGWBtn, "启动网关", rolePrimary, true)
						}), layout.Rigid(layout.Spacer{Width: 6}.Layout))
					}
					foot = append(foot,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawPillButton(gtx, th, p, &u.statusDevicesBtn, "设备", roleQuiet, true)
						}),
						layout.Rigid(layout.Spacer{Width: 4}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawPillButton(gtx, th, p, &u.statusIntegBtn, "接入", roleQuiet, true)
						}),
					)
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawHaloDot(gtx, 8, 14, dotCol, haloCol) }),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, title, 12.8, font.SemiBold, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawTinyIconBtn(gtx, p, &u.statusCopyAddrBtn, iconCopy, p.TextSecondary)
								}),
							)
						}),
						layout.Rigid(layout.Spacer{Height: 10}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawStatusRow(gtx, th, p, "检索网关", condStr(snap.GatewayRunning, addr, "未开启"), true)
						}),
						layout.Rigid(layout.Spacer{Height: 5}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawStatusRow(gtx, th, p, "本机角色", roleDisplayTitle(cfg.RoleMode), false)
						}),
						layout.Rigid(layout.Spacer{Height: 5}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawStatusRow(gtx, th, p, "设备", fmt.Sprintf("%d / %d 在线", online+1, total+1), true)
						}),
						layout.Rigid(layout.Spacer{Height: 5}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawStatusRow(gtx, th, p, "会话索引", fmt.Sprintf("本机 %d · 远端 %d", snap.LocalSessionCount, remote), true)
						}),
						layout.Rigid(layout.Spacer{Height: 5}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawStatusRow(gtx, th, p, "上次同步", condStr(snap.Syncing, "同步中…", formatRelativeMs(snap.LastSyncMs)), false)
						}),
						layout.Rigid(layout.Spacer{Height: 10}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(layout.Spacer{Height: 10}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx, foot...)
						}),
					)
				})
			},
		)
	})
}

func drawStatusRow(gtx layout.Context, th *material.Theme, p Palette, label, value string, mono bool) layout.Dimensions {
	return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawSingleLineLabel(gtx, th, label, 11.5, font.Normal, p.TextTertiary)
		}),
		layout.Flexed(1, drawFlexSpacer),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			if mono {
				return drawSingleLineMono(gtx, th, value, 11.2, font.Medium, p.TextPrimary)
			}
			return drawSingleLineLabel(gtx, th, value, 11.5, font.Medium, p.TextPrimary)
		}),
	)
}

// MARK: - Root Dropdown Overlay

func (u *uiWidgets) layoutDropdownOverlay(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot) layout.Dimensions {
	var (
		items       []string
		selectedIdx = -1
		onSelect    func(idx int)
	)

	switch u.activeDropdown {
	case dropdownSessDevice:
		items = []string{"全部设备", "本机"}
		selectedIdx = 0
		if u.sessions.nodeFilter == "local" {
			selectedIdx = 1
		}
		paired := app.PairedNodes()
		for _, n := range paired {
			items = append(items, n.NodeName)
			if u.sessions.nodeFilter == n.NodeID {
				selectedIdx = len(items) - 1
			}
		}
		onSelect = func(idx int) {
			if idx == 0 {
				u.sessions.nodeFilter = "all"
			} else if idx == 1 {
				u.sessions.nodeFilter = "local"
			} else if idx-2 < len(paired) {
				u.sessions.nodeFilter = paired[idx-2].NodeID
			}
		}

	case dropdownSessTool:
		items = []string{"全部工具"}
		selectedIdx = 0
		var toolIDs []string
		for _, ts := range app.ToolStats() {
			if ts.Count > 0 {
				items = append(items, fmt.Sprintf("%s (%d)", ts.Name, ts.Count))
				toolIDs = append(toolIDs, ts.ID)
				if strings.EqualFold(u.sessions.toolFilter, ts.ID) {
					selectedIdx = len(items) - 1
				}
			}
		}
		onSelect = func(idx int) {
			if idx == 0 {
				u.sessions.toolFilter = "all"
			} else if idx-1 < len(toolIDs) {
				u.sessions.toolFilter = toolIDs[idx-1]
			}
		}

	case dropdownSessProject:
		projects := app.DistinctProjects("")
		items = []string{"全部项目"}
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

	case dropdownSessDistill:
		vals := []string{"all", memory.DistillPending, memory.DistillProposed, memory.DistillDistilled}
		items = []string{"全部状态", "未整理", "已提炼到收件箱", "已整理进知识库"}
		selectedIdx = 0
		for i, v := range vals {
			if u.sessions.distillFilter == v {
				selectedIdx = i
			}
		}
		onSelect = func(idx int) {
			if idx >= 0 && idx < len(vals) {
				u.sessions.distillFilter = vals[idx]
			}
		}

	case dropdownSessHandoff:
		items = []string{"复制接力 Prompt（近 6 轮）", "复制接力 Prompt（全部回合）", "复制整理版 Markdown"}
		selectedIdx = -1
		onSelect = func(idx int) {
			if u.sessions.selectedSessID == "" {
				return
			}
			if det, ok := app.LoadSessionDetail(u.sessions.selectedSessID); ok && det != nil {
				switch idx {
				case 0:
					u.copyText(gtx, app, formatHandoffMarkdown(*det, 6), "已复制接力 Prompt · 近 6 轮")
				case 1:
					u.copyText(gtx, app, formatHandoffMarkdown(*det, 0), "已复制接力 Prompt · 全部回合")
				case 2:
					u.copyText(gtx, app, formatSessionMarkdownWithConfig(*det, cfg), "已复制整理版 Markdown")
				}
			}
		}

	case dropdownKBSmart:
		vals := []string{"", "unreviewed", "low_confidence", "from_session", "updated_7d"}
		items = []string{"不筛选", "未审校", "低置信度", "来自会话", "本周更新"}
		selectedIdx = 0
		for i, v := range vals {
			if u.kb.smart == v {
				selectedIdx = i
			}
		}
		onSelect = func(idx int) {
			if idx >= 0 && idx < len(vals) {
				u.kb.smart = vals[idx]
				u.kb.searchEd.SetText("")
			}
		}

	case dropdownDistillRunner, dropdownRunnerPreset:
		vals := []string{config.MemoryRunnerClaude, config.MemoryRunnerCodex, config.MemoryRunnerAGY, config.MemoryRunnerCustom}
		items = []string{"Claude Code", "Codex", "Antigravity (agy)", "自定义命令"}
		selectedIdx = 0
		for i, v := range vals {
			if strings.EqualFold(cfg.Memory.AgentRunnerPreset, v) {
				selectedIdx = i
			}
		}
		onSelect = func(idx int) {
			if idx >= 0 && idx < len(vals) {
				v := vals[idx]
				_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.AgentRunnerPreset = v })
				app.ShowToast("已切换整理执行器：" + items[idx])
			}
		}

	case dropdownCtxProject:
		projects := app.DistinctProjects("")
		items = []string{"不指定项目"}
		selectedIdx = 0
		for _, proj := range projects {
			if proj == "" {
				continue
			}
			items = append(items, proj)
			if strings.EqualFold(u.context.project, proj) {
				selectedIdx = len(items) - 1
			}
		}
		onSelect = func(idx int) {
			if idx == 0 {
				u.context.project = ""
			} else if idx > 0 && idx < len(items) {
				u.context.project = items[idx]
			}
			u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
		}

	case dropdownSyncMode:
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
		vals := []int{5, 15, 30, 60, 0}
		items = []string{"每 5 分钟", "每 15 分钟", "每 30 分钟", "每 60 分钟", "仅手动"}
		for i, v := range vals {
			if cfg.AutoSyncIntervalMinutes == v {
				selectedIdx = i
				break
			}
		}
		onSelect = func(idx int) {
			if idx >= 0 && idx < len(vals) {
				v := vals[idx]
				_ = app.UpdateConfig(func(c *config.NodeConfig) { c.AutoSyncIntervalMinutes = v })
				app.ShowToast("已更新自动同步间隔：" + items[idx])
			}
		}

	case dropdownHandoffTurns:
		vals := []int{3, 6, 10, 0}
		items = []string{"最近 3 轮", "最近 6 轮（默认）", "最近 10 轮", "全部回合"}
		for i, v := range vals {
			if cfg.HandoffDefaultTurns == v {
				selectedIdx = i
				break
			}
		}
		onSelect = func(idx int) {
			if idx >= 0 && idx < len(vals) {
				v := vals[idx]
				_ = app.UpdateConfig(func(c *config.NodeConfig) { c.HandoffDefaultTurns = v })
				app.ShowToast("已更新接力默认轮数：" + items[idx])
			}
		}

	case dropdownLandingTab:
		vals := []string{"overview", "sessions", "inbox", "last"}
		items = []string{"概览", "全部会话", "收件箱", "上次所在页面"}
		selectedIdx = 0
		for i, v := range vals {
			if strings.EqualFold(cfg.Memory.DefaultLandingTab, v) {
				selectedIdx = i
			}
		}
		onSelect = func(idx int) {
			if idx >= 0 && idx < len(vals) {
				v := vals[idx]
				_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.DefaultLandingTab = v })
				app.ShowToast("已设置打开时显示：" + items[idx])
			}
		}

	case dropdownWeeklyWeekday:
		items = []string{"周日", "周一", "周二", "周三", "周四", "周五", "周六"}
		selectedIdx = cfg.Memory.WeeklyDistillWeekday - 1
		if selectedIdx < 0 || selectedIdx > 6 {
			selectedIdx = 0
		}
		onSelect = func(idx int) {
			if idx >= 0 && idx <= 6 {
				weekday := idx + 1
				_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.WeeklyDistillWeekday = weekday })
				app.ShowToast("已设置每周升维日：" + items[idx])
			}
		}

	case dropdownMemoryModel:
		preset := cfg.Memory.AgentRunnerPreset
		currentModel := cfg.Memory.AgentModel(preset)
		vals := []string{""}
		items = []string{"自动（默认）"}
		selectedIdx = 0
		seen := map[string]bool{"": true}
		if snap.RunnerCatalog != nil {
			for _, m := range snap.RunnerCatalog.Models {
				id := strings.TrimSpace(m.ID)
				if id == "" || seen[id] {
					continue
				}
				seen[id] = true
				label := strings.TrimSpace(m.Title)
				if label == "" {
					label = id
				}
				vals = append(vals, id)
				items = append(items, label)
				if id == currentModel {
					selectedIdx = len(items) - 1
				}
			}
		}
		if currentModel != "" && !seen[currentModel] {
			vals = append(vals, currentModel)
			items = append(items, currentModel+"（当前）")
			selectedIdx = len(items) - 1
		}
		onSelect = func(idx int) {
			if idx >= 0 && idx < len(vals) {
				chosen := vals[idx]
				_ = app.UpdateConfig(func(c *config.NodeConfig) {
					c.Memory.SetAgentModel(c.Memory.AgentRunnerPreset, chosen)
				})
				if chosen == "" {
					app.ShowToast("已恢复默认模型")
				} else {
					app.ShowToast("已切换模型：" + items[idx])
				}
				if cfg.Memory.NormalizedTransport() == config.MemoryTransportACP {
					u.mem.refreshRunnerCatalog(app, u.requestInvalidate, true)
				}
			}
		}

	case dropdownMemoryThinking:
		preset := cfg.Memory.AgentRunnerPreset
		currentThinking := cfg.Memory.AgentThinkingLevel(preset)
		vals := []string{""}
		items = []string{"默认（自动）"}
		selectedIdx = 0
		seen := map[string]bool{"": true, "auto": true}
		for _, opt := range snap.ActiveThinkingOptions {
			id := strings.ToLower(strings.TrimSpace(opt.ID))
			if id == "" || seen[id] {
				continue
			}
			seen[id] = true
			label := strings.TrimSpace(opt.Title)
			if label == "" {
				label = id
			}
			vals = append(vals, id)
			items = append(items, label)
			if id == currentThinking {
				selectedIdx = len(items) - 1
			}
		}
		if currentThinking != "" && !seen[currentThinking] {
			vals = append(vals, currentThinking)
			items = append(items, currentThinking)
			selectedIdx = len(items) - 1
		}
		onSelect = func(idx int) {
			if idx >= 0 && idx < len(vals) {
				chosen := vals[idx]
				_ = app.UpdateConfig(func(c *config.NodeConfig) {
					c.Memory.SetAgentThinkingLevel(c.Memory.AgentRunnerPreset, chosen)
				})
				if chosen == "" {
					app.ShowToast("已恢复默认思考深度")
				} else {
					app.ShowToast("已切换思考深度：" + items[idx])
				}
			}
		}

	case dropdownMemoryConcurrency:
		vals := []int{1, 2, 4, 6, 8}
		items = []string{"1 并发（串行）", "2 并发", "4 并发（推荐）", "6 并发", "8 并发"}
		for i, v := range vals {
			if cfg.Memory.BatchConcurrency == v {
				selectedIdx = i
				break
			}
		}
		onSelect = func(idx int) {
			if idx >= 0 && idx < len(vals) {
				v := vals[idx]
				_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.BatchConcurrency = v })
				app.ShowToast(fmt.Sprintf("已设置批量补齐并发度：%d", v))
			}
		}

	case dropdownWikiSkillPick:
		names := wikiSkillNames(snap)
		items = names
		selectedIdx = -1
		for i, n := range names {
			if strings.EqualFold(cfg.Memory.WikiSkillName, n) {
				selectedIdx = i
				break
			}
		}
		onSelect = func(idx int) {
			if idx >= 0 && idx < len(names) {
				chosen := names[idx]
				_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.WikiSkillName = chosen })
				app.ShowToast("已选择 Wiki Skill：" + chosen)
			}
		}
	default:
		return layout.Dimensions{}
	}

	_ = snap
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

	return layout.Stack{Alignment: layout.Center}.Layout(gtx,
		layout.Expanded(func(gtx layout.Context) layout.Dimensions {
			return u.dropdownScrimBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawFullWidthOverlayScrim(gtx, p, true)
			})
		}),
		layout.Stacked(func(gtx layout.Context) layout.Dimensions {
			gtx.Constraints.Min = image.Point{}
			maxW := gtx.Dp(300)
			if gtx.Constraints.Max.X > maxW {
				gtx.Constraints.Max.X = maxW
			}
			return drawDropdownPopup(gtx, th, p, items, selectedIdx, btns)
		}),
	)
}
