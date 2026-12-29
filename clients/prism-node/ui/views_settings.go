// SPDX-License-Identifier: MIT
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"image"
	"image/color"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"gioui.org/font"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/op/paint"
	"gioui.org/text"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

type settingsViewState struct {
	list    widget.List
	backBtn widget.Clickable
	tabBtns [4]widget.Clickable

	lastTab settingsTab

	editorsInited       bool
	lastCfgGWPort       int
	lastCfgWorkerPort   int
	lastCfgNodeName     string
	lastCfgHostOverride string

	// Tab 1: Sources & Privacy
	dedupSwitchBtn         widget.Clickable
	redactSwitchBtn        widget.Clickable
	selectAllToolsBtn      widget.Clickable
	selectDetectedToolsBtn widget.Clickable
	toolChipBtns           map[string]*widget.Clickable
	newCustomDirEd         widget.Editor
	addCustomDirBtn        widget.Clickable
	customSourceToggleBtns map[string]*widget.Clickable
	customSourceRmBtns     map[string]*widget.Clickable
	legacyCustomRmBtns     map[string]*widget.Clickable
	newExclPathEd          widget.Editor
	addExclPathBtn         widget.Clickable
	exclPathRmBtns         map[string]*widget.Clickable
	openIndexDirBtn        widget.Clickable
	rebuildIndexBtn        widget.Clickable

	// Tab 2: Gateway & CLI
	copyGWAddrBtn     widget.Clickable
	toggleGWBtn       widget.Clickable
	gwAutoStartBtn    widget.Clickable
	gwPortEd          widget.Editor
	gwPortWasFocused  bool
	deployCLIBtn      widget.Clickable
	cmdCopyBtns       map[string]*widget.Clickable
	deployErr         string
	deployErrCloseBtn widget.Clickable

	// Tab 3: Sync & Network
	roleCardBtns          [3]widget.Clickable // 0: master, 1: node, 2: multi_master
	workerPortEd          widget.Editor
	workerPortWasFocused  bool
	allowLANBtn           widget.Clickable
	ttlBtns               [3]widget.Clickable // 180, 300, 600
	genPairBtn            widget.Clickable
	copyURIBtn            widget.Clickable
	revokePairBtn         widget.Clickable
	workerPairErr         string
	workerPairErrCloseBtn widget.Clickable
	qrOpURI               string
	qrOp                  paint.ImageOp
	copyFPBtns            map[string]*widget.Clickable
	revokeMasterBtns      map[string]*widget.Clickable
	revokeAllMastersBtn   widget.Clickable
	syncModeTriggerBtn    widget.Clickable
	relaySwitchBtn        widget.Clickable
	autoSyncTriggerBtn    widget.Clickable
	manageDevicesBtn      widget.Clickable
	refreshIfacesBtn      widget.Clickable
	ifaceBtns             map[string]*widget.Clickable
	copyFlClashPortBtn    widget.Clickable
	recheckFlClashBtn     widget.Clickable
	hostOverrideEd        widget.Editor
	saveHostBtn           widget.Clickable

	// Tab 4: Reading & Export
	renderMdBtns      [2]widget.Clickable
	toolExpandBtns    [2]widget.Clickable
	handoffTriggerBtn widget.Clickable
	exportMetaBtn     widget.Clickable
	exportToolBtn     widget.Clickable
	nodeNameEd        widget.Editor
	saveNameBtn       widget.Clickable
	themeBtns         [3]widget.Clickable
	autoStartBtn      widget.Clickable
	autoServeBtn      widget.Clickable
	minimizeTrayBtn   widget.Clickable
}

func (s *settingsViewState) init() {
	s.list.Axis = layout.Vertical
	s.toolChipBtns = make(map[string]*widget.Clickable)
	s.customSourceToggleBtns = make(map[string]*widget.Clickable)
	s.customSourceRmBtns = make(map[string]*widget.Clickable)
	s.legacyCustomRmBtns = make(map[string]*widget.Clickable)
	s.exclPathRmBtns = make(map[string]*widget.Clickable)
	s.cmdCopyBtns = make(map[string]*widget.Clickable)
	s.copyFPBtns = make(map[string]*widget.Clickable)
	s.revokeMasterBtns = make(map[string]*widget.Clickable)
	s.ifaceBtns = make(map[string]*widget.Clickable)

	for _, ed := range []*widget.Editor{
		&s.newCustomDirEd,
		&s.newExclPathEd,
		&s.gwPortEd,
		&s.workerPortEd,
		&s.hostOverrideEd,
		&s.nodeNameEd,
	} {
		ed.SingleLine = true
		ed.Submit = true
	}
}

func (s *settingsViewState) syncEditorsFromConfig(cfg config.NodeConfig, gwFocused, workerFocused bool) {
	if !s.editorsInited {
		s.gwPortEd.SetText(strconv.Itoa(cfg.GatewayPort))
		s.workerPortEd.SetText(strconv.Itoa(cfg.Port))
		s.nodeNameEd.SetText(cfg.NodeName)
		s.hostOverrideEd.SetText(cfg.HostOverride)
		s.lastCfgGWPort = cfg.GatewayPort
		s.lastCfgWorkerPort = cfg.Port
		s.lastCfgNodeName = cfg.NodeName
		s.lastCfgHostOverride = cfg.HostOverride
		s.editorsInited = true
		return
	}
	if cfg.GatewayPort != s.lastCfgGWPort && !gwFocused {
		s.gwPortEd.SetText(strconv.Itoa(cfg.GatewayPort))
		s.lastCfgGWPort = cfg.GatewayPort
	}
	if cfg.Port != s.lastCfgWorkerPort && !workerFocused {
		s.workerPortEd.SetText(strconv.Itoa(cfg.Port))
		s.lastCfgWorkerPort = cfg.Port
	}
	if cfg.NodeName != s.lastCfgNodeName {
		s.nodeNameEd.SetText(cfg.NodeName)
		s.lastCfgNodeName = cfg.NodeName
	}
	if cfg.HostOverride != s.lastCfgHostOverride {
		s.hostOverrideEd.SetText(cfg.HostOverride)
		s.lastCfgHostOverride = cfg.HostOverride
	}
}

func (s *settingsViewState) commitGatewayPort(app UIController, cfg config.NodeConfig, showToast bool) {
	raw := strings.TrimSpace(filterDigitsMax(s.gwPortEd.Text(), 5))
	n, err := strconv.Atoi(raw)
	if err != nil {
		s.gwPortEd.SetText(strconv.Itoa(cfg.GatewayPort))
		if showToast {
			app.ShowErrorToast("端口范围需在 1024–65535 之间")
		}
		return
	}
	clamped := n
	if clamped < 1024 {
		clamped = 1024
	} else if clamped > 65535 {
		clamped = 65535
	}
	s.gwPortEd.SetText(strconv.Itoa(clamped))
	if clamped == cfg.GatewayPort {
		return
	}
	if err := app.UpdateConfig(func(c *config.NodeConfig) { c.GatewayPort = clamped }); err != nil {
		app.ShowErrorToast("网关端口应用失败: " + err.Error())
		return
	}
	s.lastCfgGWPort = clamped
	if showToast {
		app.ShowToast(fmt.Sprintf("网关端口已更新为 %d", clamped))
	}
}

func (s *settingsViewState) commitWorkerPort(app UIController, cfg config.NodeConfig, showToast bool) {
	raw := strings.TrimSpace(filterDigitsMax(s.workerPortEd.Text(), 5))
	n, err := strconv.Atoi(raw)
	if err != nil {
		s.workerPortEd.SetText(strconv.Itoa(cfg.Port))
		if showToast {
			app.ShowErrorToast("端口范围需在 1024–65535 之间")
		}
		return
	}
	clamped := n
	if clamped < 1024 {
		clamped = 1024
	} else if clamped > 65535 {
		clamped = 65535
	}
	s.workerPortEd.SetText(strconv.Itoa(clamped))
	if clamped == cfg.Port {
		return
	}
	if err := app.UpdateConfig(func(c *config.NodeConfig) { c.Port = clamped }); err != nil {
		app.ShowErrorToast("节点端口应用失败: " + err.Error())
		return
	}
	s.lastCfgWorkerPort = clamped
	if showToast {
		app.ShowToast(fmt.Sprintf("节点监听端口已更新为 %d", clamped))
	}
}

func settingsCardHeaderRow(gtx layout.Context, leading, trailing layout.Widget) layout.Dimensions {
	return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
			layout.Flexed(1, leading),
			layout.Rigid(layout.Spacer{Width: unit.Dp(12)}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min = image.Point{}
				return trailing(gtx)
			}),
		)
	})
}

func settingsRow(gtx layout.Context, th *material.Theme, p Palette, title, subtitle string, monoSub bool, control layout.Widget) layout.Dimensions {
	return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(13), Bottom: unit.Dp(13)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				var lines []layout.FlexChild
				lines = append(lines, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawLabel(gtx, th, title, 13, font.Medium, p.TextPrimary)
				}))
				if subtitle != "" {
					lines = append(lines, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							if monoSub {
								return drawSingleLineMono(gtx, th, subtitle, 11, font.Normal, p.TextSecondary)
							}
							return drawBodyLabel(gtx, th, subtitle, 11.2, font.Normal, p.TextSecondary, 1.35, 0)
						})
					}))
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, lines...)
			}),
			layout.Rigid(layout.Spacer{Width: unit.Dp(16)}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min = image.Point{}
				return control(gtx)
			}),
		)
	})
}

func settingsSquareIconBtn(gtx layout.Context, p Palette, btn *widget.Clickable, icon vecIcon) layout.Dimensions {
	szPx := gtx.Dp(24)
	gtx.Constraints.Min = image.Point{}
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		bg := color.NRGBA{}
		fg := p.TextSecondary
		if btn.Pressed() {
			bg = p.FillSecondaryPressed
			fg = p.TextPrimary
		} else if btn.Hovered() {
			bg = p.FillSecondaryHov
			fg = p.TextPrimary
		}
		sz := image.Pt(szPx, szPx)
		fillRoundedRect(gtx, sz, 12, bg)
		gtx.Constraints.Min = sz
		gtx.Constraints.Max = sz
		return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return drawVecIcon(gtx, icon, 12, fg)
		})
	})
}

func settingsAbbreviateHome(p string) string {
	if p == "" {
		return ""
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return p
	}
	if p == home {
		return "~"
	}
	prefix := home + string(filepath.Separator)
	if strings.HasPrefix(p, prefix) {
		return "~" + string(filepath.Separator) + strings.TrimPrefix(p, prefix)
	}
	return p
}

func settingsSourceTools() []string {
	out := make([]string, 0, len(protocol.AllTools))
	for _, t := range protocol.AllTools {
		if t == protocol.ToolCustom {
			continue
		}
		out = append(out, t)
	}
	return out
}

func settingsToolName(id string) string {
	if name, ok := toolDisplayNames[id]; ok {
		return name
	}
	return id
}

func settingsCustomSourceID(dir string) string {
	sum := sha256.Sum256([]byte(filepath.Clean(dir)))
	return "src-" + hex.EncodeToString(sum[:6])
}

func settingsFormatFlClashPorts(ports []int) string {
	if len(ports) == 0 {
		return "无"
	}
	parts := make([]string, len(ports))
	for i, port := range ports {
		parts[i] = strconv.Itoa(port)
	}
	return strings.Join(parts, ", ")
}

func settingsHandoffLabel(turns int) string {
	switch turns {
	case 0:
		return "全部回合"
	case 3:
		return "最近 3 轮"
	case 5:
		return "最近 5 轮（默认）"
	case 10:
		return "最近 10 轮"
	default:
		return fmt.Sprintf("最近 %d 轮", turns)
	}
}

func settingsSyncModeLabel(mode string) string {
	if mode == config.SyncLiveQueryOnly {
		return "仅实时查询"
	}
	return "增量镜像（推荐）"
}

func settingsAutoSyncLabel(mins int) string {
	if mins == 0 {
		return "仅手动"
	}
	return fmt.Sprintf("每 %d 分钟", mins)
}

func settingsInterfaceBadge(info protocol.NetworkInterfaceInfo) (text string, isSafe, isCheck, isInfo bool) {
	switch {
	case info.IsTailscale && (!info.IsUp || info.IsLinkLocal):
		return "Tailscale · 未连接", false, true, false
	case info.IsTailscale:
		return "Tailscale", true, false, false
	case !info.IsUp:
		return "当前离线", false, true, false
	case info.Kind == "lan":
		return "局域网", false, false, true
	case info.Kind == "vpn":
		return "VPN", false, false, false
	default:
		return "其他", false, false, false
	}
}

// MARK: - In-Window Settings Page (Mac AISessionInWindowSettingsView parity)

func (u *uiWidgets) layoutSettings(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	s := &u.settings
	cfg := app.Config()
	snap := app.HubStatus()

	gwFocused := gtx.Focused(&s.gwPortEd)
	workerFocused := gtx.Focused(&s.workerPortEd)
	s.syncEditorsFromConfig(cfg, gwFocused, workerFocused)

	// Commit pending ports on tab switch.
	if s.lastTab != u.activeSettingsTab {
		s.commitGatewayPort(app, cfg, true)
		s.commitWorkerPort(app, cfg, true)
		cfg = app.Config()
		s.lastTab = u.activeSettingsTab
		s.list.Position = layout.Position{}
	}

	// Commit ports on blur.
	if s.gwPortWasFocused && !gwFocused {
		s.commitGatewayPort(app, cfg, true)
		cfg = app.Config()
	}
	if s.workerPortWasFocused && !workerFocused {
		s.commitWorkerPort(app, cfg, true)
		cfg = app.Config()
	}
	s.gwPortWasFocused = gwFocused
	s.workerPortWasFocused = workerFocused

	// Handle back & tab switches.
	if s.backBtn.Clicked(gtx) {
		s.commitGatewayPort(app, cfg, false)
		s.commitWorkerPort(app, cfg, false)
		u.setMode(modeSessions)
	}
	tabOrder := []settingsTab{tabSources, tabGateway, tabNetwork, tabReading}
	tabLabels := []string{"采集与隐私", "网关与 CLI", "同步与网络", "阅读与导出"}
	tabBtnPtrs := []*widget.Clickable{&s.tabBtns[0], &s.tabBtns[1], &s.tabBtns[2], &s.tabBtns[3]}
	activeTabIdx := 0
	for i, t := range tabOrder {
		if s.tabBtns[i].Clicked(gtx) && u.activeSettingsTab != t {
			s.commitGatewayPort(app, cfg, true)
			s.commitWorkerPort(app, cfg, true)
			cfg = app.Config()
			u.openSettingsTab(t)
			s.lastTab = t
			s.list.Position = layout.Position{}
		}
		if u.activeSettingsTab == t {
			activeTabIdx = i
		}
	}

	sections := []layout.Widget{
		// Borderless Page Header
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Start}.Layout(gtx,
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, "AI 会话设置", 20, font.SemiBold, p.TextPrimary, 1.25, 1)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBodyLabel(gtx, th, "独立维护采集范围、检索网关、跨机网络与阅读导出偏好", 12, font.Normal, p.TextSecondary, 1.38, 0)
								})
							}),
						)
					}),
					layout.Rigid(layout.Spacer{Width: unit.Dp(12)}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconPillButton(gtx, th, p, &s.backBtn, iconChevronLeft, "返回会话", roleQuiet, false)
					}),
				)
			})
		},
		// 4-Tab Capsule Segmented Bar
		func(gtx layout.Context) layout.Dimensions {
			return drawCapsuleSegmented(gtx, th, p, tabBtnPtrs, tabLabels, activeTabIdx, unit.Dp(30))
		},
	}

	switch u.activeSettingsTab {
	case tabGateway:
		sections = append(sections, u.settingsGatewayCards(gtx, th, p, app, cfg, snap)...)
	case tabNetwork:
		sections = append(sections, u.settingsNetworkCards(gtx, th, p, app, cfg, snap)...)
	case tabReading:
		sections = append(sections, u.settingsReadingCards(gtx, th, p, app, cfg, snap)...)
	default:
		sections = append(sections, u.settingsSourcesCards(gtx, th, p, app, cfg, snap)...)
	}

	return drawScrollList(gtx, th, p, &s.list, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
		topPad := unit.Dp(0)
		if i == 0 {
			topPad = unit.Dp(24)
		}
		bottomPad := unit.Dp(16)
		if i == len(sections)-1 {
			bottomPad = unit.Dp(36)
		}
		return layout.Inset{Left: unit.Dp(32), Right: unit.Dp(32), Top: topPad, Bottom: bottomPad}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return drawCenteredMaxWidth(gtx, unit.Dp(720), sections[i])
		})
	})
}

// MARK: - Tab 1: Sources & Privacy

func (u *uiWidgets) settingsSourcesCards(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap hub.StatusSnapshot) []layout.Widget {
	s := &u.settings
	tools := settingsSourceTools()
	toolStats := app.ToolStats()
	statByID := make(map[string]ToolStat, len(toolStats))
	for _, ts := range toolStats {
		statByID[ts.ID] = ts
	}

	enabledSet := make(map[string]bool, len(cfg.EnabledTools))
	for _, tid := range cfg.EnabledTools {
		enabledSet[strings.ToLower(strings.TrimSpace(tid))] = true
	}
	enabledCount := 0
	for _, tid := range tools {
		if enabledSet[tid] {
			enabledCount++
		}
	}

	// Events
	if s.dedupSwitchBtn.Clicked(gtx) {
		next := !cfg.DedupEnabled
		if err := app.UpdateConfig(func(c *config.NodeConfig) { c.DedupEnabled = next }); err == nil {
			app.ScanAsync(true)
			if next {
				app.ShowToast("已开启编排器会话自动去重")
			} else {
				app.ShowToast("已关闭编排器会话自动去重")
			}
		}
	}
	if s.redactSwitchBtn.Clicked(gtx) {
		next := !cfg.RedactSecrets
		if err := app.UpdateConfig(func(c *config.NodeConfig) { c.RedactSecrets = next }); err == nil {
			app.ScanAsync(true)
			if next {
				app.ShowToast("已开启 API Key 与密钥自动脱敏")
			} else {
				app.ShowErrorToast("已关闭自动脱敏，请留意隐私风险")
			}
		}
	}
	if s.selectAllToolsBtn.Clicked(gtx) {
		allIDs := append([]string(nil), tools...)
		if err := app.UpdateConfig(func(c *config.NodeConfig) { c.EnabledTools = allIDs }); err == nil {
			app.ScanAsync(true)
			app.ShowToast(fmt.Sprintf("已启用全部 %d 个 AI 编程工具", len(allIDs)))
		}
	}
	if s.selectDetectedToolsBtn.Clicked(gtx) {
		detectedIDs := []string{}
		for _, tid := range tools {
			if st, ok := statByID[tid]; ok && st.Detected {
				detectedIDs = append(detectedIDs, tid)
			}
		}
		if err := app.UpdateConfig(func(c *config.NodeConfig) { c.EnabledTools = detectedIDs }); err == nil {
			app.ScanAsync(true)
			app.ShowToast(fmt.Sprintf("已切换为仅启用本机检测到的 %d 个工具", len(detectedIDs)))
		}
	}
	for _, tid := range tools {
		tid := tid
		if u.getBtn(s.toolChipBtns, tid).Clicked(gtx) {
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				out := []string{}
				found := false
				for _, existing := range c.EnabledTools {
					if strings.EqualFold(existing, tid) {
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

	customSubmit := uiEditorSubmitted(gtx, &s.newCustomDirEd)
	if s.addCustomDirBtn.Clicked(gtx) || customSubmit {
		raw := strings.TrimSpace(s.newCustomDirEd.Text())
		if raw != "" {
			clean := filepath.Clean(raw)
			dup := false
			for _, existing := range cfg.CustomSources {
				if filepath.Clean(existing.DirectoryPath) == clean {
					dup = true
					break
				}
			}
			if dup {
				app.ShowErrorToast("该目录已在自定义列表中")
			} else {
				name := filepath.Base(clean)
				if name == "" || name == "." || name == string(filepath.Separator) {
					name = clean
				}
				src := config.CustomSource{
					ID:            settingsCustomSourceID(clean),
					Name:          name,
					DirectoryPath: clean,
					Enabled:       true,
				}
				_ = app.UpdateConfig(func(c *config.NodeConfig) {
					c.CustomSources = append(c.CustomSources, src)
				})
				s.newCustomDirEd.SetText("")
				app.ScanAsync(true)
				app.ShowToast("已添加自定义会话目录")
			}
		}
	}
	for _, src := range cfg.CustomSources {
		src := src
		if u.getBtn(s.customSourceToggleBtns, src.ID).Clicked(gtx) {
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				for i := range c.CustomSources {
					if c.CustomSources[i].ID == src.ID {
						c.CustomSources[i].Enabled = !c.CustomSources[i].Enabled
						break
					}
				}
			})
			app.ScanAsync(true)
		}
		if u.getBtn(s.customSourceRmBtns, src.ID).Clicked(gtx) {
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				var keep []config.CustomSource
				for _, existing := range c.CustomSources {
					if existing.ID != src.ID {
						keep = append(keep, existing)
					}
				}
				c.CustomSources = keep
			})
			app.ScanAsync(true)
			app.ShowToast("已移除自定义目录")
		}
	}
	for _, dir := range cfg.CustomDirs {
		dir := dir
		if u.getBtn(s.legacyCustomRmBtns, dir).Clicked(gtx) {
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				var keep []string
				for _, existing := range c.CustomDirs {
					if existing != dir {
						keep = append(keep, existing)
					}
				}
				c.CustomDirs = keep
			})
			app.ScanAsync(true)
			app.ShowToast("已移除自定义目录")
		}
	}

	exclSubmit := uiEditorSubmitted(gtx, &s.newExclPathEd)
	if s.addExclPathBtn.Clicked(gtx) || exclSubmit {
		raw := strings.TrimSpace(s.newExclPathEd.Text())
		if raw != "" {
			exists := false
			for _, x := range cfg.ExcludedPaths {
				if x == raw {
					exists = true
					break
				}
			}
			if exists {
				app.ShowErrorToast("该路径已在排除列表中")
			} else {
				_ = app.UpdateConfig(func(c *config.NodeConfig) {
					c.ExcludedPaths = append(c.ExcludedPaths, raw)
				})
				s.newExclPathEd.SetText("")
				app.ScanAsync(true)
				app.ShowToast("已添加排除路径前缀")
			}
		}
	}
	for _, prefix := range cfg.ExcludedPaths {
		prefix := prefix
		if u.getBtn(s.exclPathRmBtns, prefix).Clicked(gtx) {
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				var keep []string
				for _, x := range c.ExcludedPaths {
					if x != prefix {
						keep = append(keep, x)
					}
				}
				c.ExcludedPaths = keep
			})
			app.ScanAsync(true)
			app.ShowToast("已移除排除路径")
		}
	}

	if s.openIndexDirBtn.Clicked(gtx) {
		var err error
		if snap.DatabasePath != "" {
			err = revealOSPath(snap.DatabasePath)
		} else {
			err = app.OpenDataDir()
		}
		if err != nil {
			app.ShowErrorToast("无法打开索引目录: " + err.Error())
		}
	}
	if s.rebuildIndexBtn.Clicked(gtx) && !app.IsScanning() {
		app.ScanAsync(true)
		app.ShowToast("正在清空缓存并重建本地索引…")
	}

	return []layout.Widget{
		// Card 1: Dedup & Privacy
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "去重与隐私保护", 13, font.SemiBold, p.TextPrimary)
							},
							func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{} },
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"编排器会话自动去重",
							"自动合并 T3 Code / Alma 与底层 Codex / Claude 重复会话，保留更完整回合",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &s.dedupSwitchBtn, cfg.DedupEnabled)
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"自动脱敏 API Key 与密钥",
							"入库与同步前自动遮蔽 sk-、ghp_、AKIA、Bearer Token 与常见密码字段",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &s.redactSwitchBtn, cfg.RedactSecrets)
							},
						)
					}),
				)
			})
		},

		// Card 2: Enabled AI Coding Tools (2-column grid)
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "已启用的 AI 编程工具", 13, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawBadgePillMono(gtx, th, p, fmt.Sprintf("%d / %d", enabledCount, len(tools)), p.StatusNeutralFill, p.StatusNeutralText, true)
										})
									}),
								)
							},
							func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &s.selectAllToolsBtn, "全选", roleQuiet, true)
									}),
									layout.Rigid(layout.Spacer{Width: unit.Dp(6)}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &s.selectDetectedToolsBtn, "仅已检测", roleSecondary, true)
									}),
								)
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(13), Bottom: unit.Dp(13)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							var gridRows []layout.FlexChild
							for i := 0; i < len(tools); i += 2 {
								t1 := tools[i]
								hasT2 := i+1 < len(tools)
								t2 := ""
								if hasT2 {
									t2 = tools[i+1]
								}
								gridRows = append(gridRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Bottom: unit.Dp(7)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
											layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
												st := statByID[t1]
												return drawToolChip(gtx, th, p, u.getBtn(s.toolChipBtns, t1), settingsToolName(t1), st.Detected, st.Count, enabledSet[t1])
											}),
											layout.Rigid(layout.Spacer{Width: unit.Dp(7)}.Layout),
											layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
												if !hasT2 {
													return layout.Dimensions{}
												}
												st := statByID[t2]
												return drawToolChip(gtx, th, p, u.getBtn(s.toolChipBtns, t2), settingsToolName(t2), st.Detected, st.Count, enabledSet[t2])
											}),
										)
									})
								}))
							}
							gridRows = append(gridRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBodyLabel(gtx, th, "取消勾选后，该工具会话会立即从左侧工具栏与检索结果中隐藏。", 11, font.Normal, p.TextSecondary, 1.35, 0)
								})
							}))
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx, gridRows...)
						})
					}),
				)
			})
		},

		// Card 3: Directories & Local Index
		func(gtx layout.Context) layout.Dimensions {
			indexSub := fmt.Sprintf("%s · %s · %d 条", settingsAbbreviateHome(snap.DatabasePath), formatByteSize(snap.DatabaseSizeBytes), snap.TotalSessionCount)
			if snap.DatabasePath == "" {
				indexSub = fmt.Sprintf("%s · %d 条", formatByteSize(snap.DatabaseSizeBytes), snap.TotalSessionCount)
			}
			rebuildLbl := "重建本地索引"
			if app.IsScanning() {
				rebuildLbl = "重建中…"
			}
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "目录与本地索引", 13, font.SemiBold, p.TextPrimary)
							},
							func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{} },
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					// Custom session directories
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(13), Bottom: unit.Dp(13)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							var rows []layout.FlexChild
							rows = append(rows,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "自定义会话目录", 13, font.Medium, p.TextPrimary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawLabel(gtx, th, "补充扫描 Aider 等自定义位置的对话日志", 11, font.Normal, p.TextSecondary)
											})
										}),
									)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
											layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
												return drawMonoTextInput(gtx, th, p, &s.newCustomDirEd, "输入自定义会话目录的绝对路径…")
											}),
											layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawPillButton(gtx, th, p, &s.addCustomDirBtn, "添加", roleSecondary, true)
											}),
										)
									})
								}),
							)
							if len(cfg.CustomSources) == 0 && len(cfg.CustomDirs) == 0 {
								rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "尚未添加自定义目录", 11, font.Normal, p.TextTertiary)
									})
								}))
							} else {
								for _, src := range cfg.CustomSources {
									src := src
									rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(8), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return layout.Inset{Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawSwitch(gtx, p, u.getBtn(s.customSourceToggleBtns, src.ID), src.Enabled)
															})
														}),
														layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
															return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
																layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																	return drawSingleLineLabel(gtx, th, src.Name, 12, font.SemiBold, p.TextPrimary)
																}),
																layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																	return drawSingleLineMono(gtx, th, src.DirectoryPath, 11, font.Normal, p.TextSecondary)
																}),
															)
														}),
														layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return settingsSquareIconBtn(gtx, p, u.getBtn(s.customSourceRmBtns, src.ID), iconTrash)
														}),
													)
												})
											})
										})
									}))
								}
								for _, dir := range cfg.CustomDirs {
									dir := dir
									rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(8), Top: unit.Dp(6), Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return layout.Inset{Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																return drawVecIcon(gtx, iconFolder, 12, p.TextTertiary)
															})
														}),
														layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
															return drawSingleLineMono(gtx, th, dir, 11, font.Normal, p.TextSecondary)
														}),
														layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
														layout.Rigid(func(gtx layout.Context) layout.Dimensions {
															return settingsSquareIconBtn(gtx, p, u.getBtn(s.legacyCustomRmBtns, dir), iconTrash)
														}),
													)
												})
											})
										})
									}))
								}
							}
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					// Excluded path prefixes
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(13), Bottom: unit.Dp(13)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							var rows []layout.FlexChild
							rows = append(rows,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "排除路径前缀", 13, font.Medium, p.TextPrimary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawLabel(gtx, th, "命中前缀的项目目录不会入库或跨机同步", 11, font.Normal, p.TextSecondary)
											})
										}),
									)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
											layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
												return drawMonoTextInput(gtx, th, p, &s.newExclPathEd, "例如 /Users/name/private-repo 或 D:\\Private")
											}),
											layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawPillButton(gtx, th, p, &s.addExclPathBtn, "添加", roleSecondary, true)
											}),
										)
									})
								}),
							)
							for _, prefix := range cfg.ExcludedPaths {
								prefix := prefix
								rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(8), Top: unit.Dp(6), Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return layout.Inset{Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
															return drawVecIcon(gtx, iconNoSign, 11.5, p.TextTertiary)
														})
													}),
													layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
														return drawSingleLineMono(gtx, th, prefix, 11, font.Normal, p.TextSecondary)
													}),
													layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return settingsSquareIconBtn(gtx, p, u.getBtn(s.exclPathRmBtns, prefix), iconTrash)
													}),
												)
											})
										})
									})
								}))
							}
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					// Local SQLite index row
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "本地 SQLite 索引", indexSub, true, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.openIndexDirBtn, "打开目录", roleQuiet, true)
								}),
								layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.rebuildIndexBtn, rebuildLbl, roleSecondary, true)
								}),
							)
						})
					}),
				)
			})
		},
	}
}

// MARK: - Tab 2: Gateway & CLI

func (u *uiWidgets) settingsGatewayCards(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap hub.StatusSnapshot) []layout.Widget {
	s := &u.settings
	running := snap.GatewayRunning
	effPort := snap.GatewayPort
	if effPort <= 0 {
		effPort = cfg.GatewayPort
	}
	gwAddr := fmt.Sprintf("http://127.0.0.1:%d", effPort)

	if uiEditorSubmitted(gtx, &s.gwPortEd) {
		s.commitGatewayPort(app, cfg, true)
		cfg = app.Config()
	}
	_, _ = syncDigitsEditor(&s.gwPortEd, 5)

	if s.copyGWAddrBtn.Clicked(gtx) {
		u.copyText(gtx, app, gwAddr, "已复制网关地址")
	}
	if s.toggleGWBtn.Clicked(gtx) {
		if running {
			app.StopGatewayServer()
			app.ShowToast("已停止本地检索网关")
		} else {
			if err := app.StartGatewayServer(); err != nil {
				app.ShowErrorToast("启动网关失败: " + err.Error())
			} else {
				app.ShowToast("已启动本地检索网关")
			}
		}
	}
	if s.gwAutoStartBtn.Clicked(gtx) {
		next := !cfg.GatewayEnabled
		if err := app.UpdateConfig(func(c *config.NodeConfig) { c.GatewayEnabled = next }); err != nil {
			app.ShowErrorToast("更新网关配置失败: " + err.Error())
		} else if next {
			app.ShowToast("已开启随 PrismNode 自动启动网关")
		} else {
			app.ShowToast("已关闭自动启动网关")
		}
	}
	if s.deployCLIBtn.Clicked(gtx) && !u.isInstallingCLI() {
		s.deployErr = ""
		u.triggerInstallCLISkill(app)
	}
	if s.deployErrCloseBtn.Clicked(gtx) {
		s.deployErr = ""
	}

	handoffArg := cfg.HandoffDefaultTurns
	if handoffArg == 0 {
		handoffArg = 5
	}
	commands := []string{
		"prism-sessions digest --days 7",
		"prism-sessions search \"SwiftUI\" --json",
		"prism-sessions outline <global_id>",
		fmt.Sprintf("prism-sessions handoff <global_id> --last-turns %d", handoffArg),
	}
	for _, cmd := range commands {
		cmd := cmd
		if u.getBtn(s.cmdCopyBtns, cmd).Clicked(gtx) {
			u.copyText(gtx, app, cmd, "已复制："+cmd)
		}
	}

	return []layout.Widget{
		// Card 1: Local Search Gateway
		func(gtx layout.Context) layout.Dimensions {
			statusTxt, statusBg, statusFg := "未启动", p.StatusNeutralFill, p.StatusNeutralText
			toggleLbl := "启动网关"
			toggleRole := rolePrimary
			if running {
				statusTxt, statusBg, statusFg = "运行中", p.StatusSafeFill, p.StatusSafeText
				toggleLbl = "停止网关"
				toggleRole = roleSecondary
			}
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "本地检索网关", 13, font.SemiBold, p.TextPrimary)
							},
							func(gtx layout.Context) layout.Dimensions {
								return drawBadgePill(gtx, th, p, statusTxt, statusBg, statusFg)
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(13), Bottom: unit.Dp(13)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							var body []layout.FlexChild
							body = append(body, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawLabel(gtx, th, "网关监听地址", 13, font.Medium, p.TextPrimary)
											}),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
													return drawMonoLabel(gtx, th, gwAddr+" · 仅监听回环地址，供本地 CLI 与 Agent 零开销检索", 11, font.Normal, p.TextSecondary)
												})
											}),
										)
									}),
									layout.Rigid(layout.Spacer{Width: unit.Dp(16)}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawPillButton(gtx, th, p, &s.copyGWAddrBtn, "复制地址", roleSecondary, true)
											}),
											layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawPillButton(gtx, th, p, &s.toggleGWBtn, toggleLbl, toggleRole, true)
											}),
										)
									}),
								)
							}))
							if snap.GatewayErr != "" {
								body = append(body, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Top: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawWarningBanner(gtx, th, p, "本地检索网关异常", snap.GatewayErr, nil)
									})
								}))
							}
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx, body...)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"随 PrismNode 自动启动本地网关",
							"开启后 CLI 与 AI Skill 可直接通过本地 HTTP 检索会话",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &s.gwAutoStartBtn, cfg.GatewayEnabled)
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"网关监听端口",
							fmt.Sprintf("默认 %d，合法范围 1024–65535", config.DefaultGatewayPort),
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawPortInput(gtx, th, p, &s.gwPortEd, strconv.Itoa(config.DefaultGatewayPort))
							},
						)
					}),
				)
			})
		},

		// Card 2: CLI & Agent Skill Deployment
		func(gtx layout.Context) layout.Dimensions {
			deployLbl := "一键部署 / 重新部署"
			if u.isInstallingCLI() {
				deployLbl = "部署中…"
			}
			cliBadgeTxt, cliBg, cliFg := "未安装", p.StatusCheckFill, p.StatusCheckText
			if snap.CLIInstalled {
				cliBadgeTxt, cliBg, cliFg = "已安装", p.StatusSafeFill, p.StatusSafeText
			}
			skBadgeTxt, skBg, skFg := "未安装", p.StatusCheckFill, p.StatusCheckText
			if snap.SkillInstalled {
				skBadgeTxt, skBg, skFg = "已安装", p.StatusSafeFill, p.StatusSafeText
			}
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				var rows []layout.FlexChild
				rows = append(rows,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "CLI 与 Agent Skill 部署", 13, font.SemiBold, p.TextPrimary)
							},
							func(gtx layout.Context) layout.Dimensions {
								return drawPillButton(gtx, th, p, &s.deployCLIBtn, deployLbl, rolePrimary, true)
							},
						)
					}),
				)
				if s.deployErr != "" {
					rows = append(rows,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawWarningBanner(gtx, th, p, "部署失败", s.deployErr, &s.deployErrCloseBtn)
							})
						}),
					)
				}
				rows = append(rows,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "prism-sessions CLI", "~/.local/bin/prism-sessions", true, func(gtx layout.Context) layout.Dimensions {
							return drawBadgePill(gtx, th, p, cliBadgeTxt, cliBg, cliFg)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "ai-session-digest Skill", "~/.gemini/config/skills/ai-session-digest/SKILL.md", true, func(gtx layout.Context) layout.Dimensions {
							return drawBadgePill(gtx, th, p, skBadgeTxt, skBg, skFg)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(13), Bottom: unit.Dp(13)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							var cmdRows []layout.FlexChild
							cmdRows = append(cmdRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "三层渐进式检索命令示例", 12, font.Medium, p.TextSecondary)
								})
							}))
							for idx, cmd := range commands {
								cmd := cmd
								bottom := unit.Dp(6)
								if idx == len(commands)-1 {
									bottom = 0
								}
								cmdRows = append(cmdRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Bottom: bottom}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(8), Top: unit.Dp(7), Bottom: unit.Dp(7)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
													layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
														return drawSingleLineMono(gtx, th, cmd, 11.5, font.Normal, p.TextPrimary)
													}),
													layout.Rigid(layout.Spacer{Width: unit.Dp(10)}.Layout),
													layout.Rigid(func(gtx layout.Context) layout.Dimensions {
														return settingsSquareIconBtn(gtx, p, u.getBtn(s.cmdCopyBtns, cmd), iconCopy)
													}),
												)
											})
										})
									})
								}))
							}
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx, cmdRows...)
						})
					}),
				)
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
			})
		},
	}
}

// MARK: - Tab 3: Sync & Network

func (u *uiWidgets) settingsNetworkCards(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap hub.StatusSnapshot) []layout.Widget {
	s := &u.settings
	isWorker := cfg.RoleMode == config.RoleNode || cfg.RoleMode == config.RoleMultiMaster
	pairCode, pairURI, pairRem, qrImg := app.PairingSnapshot()
	masters := app.Masters()
	ifaces := app.NetworkInterfaces()

	// Role radio card clicks.
	roleOrder := []string{config.RoleMaster, config.RoleNode, config.RoleMultiMaster}
	for i, r := range roleOrder {
		if s.roleCardBtns[i].Clicked(gtx) && cfg.RoleMode != r {
			r := r
			s.workerPairErr = ""
			if err := app.SetRoleMode(r); err != nil {
				app.ShowErrorToast("切换角色失败: " + err.Error())
			} else {
				app.ShowToast("已切换至 " + roleDisplayTitle(r) + " 模式")
			}
			cfg = app.Config()
			isWorker = cfg.RoleMode == config.RoleNode || cfg.RoleMode == config.RoleMultiMaster
		}
	}

	if uiEditorSubmitted(gtx, &s.workerPortEd) {
		s.commitWorkerPort(app, cfg, true)
		cfg = app.Config()
	}
	_, _ = syncDigitsEditor(&s.workerPortEd, 5)

	if s.allowLANBtn.Clicked(gtx) {
		next := !cfg.AllowLAN
		if err := app.UpdateConfig(func(c *config.NodeConfig) { c.AllowLAN = next }); err == nil {
			app.ShowToast("已实时更新局域网访问策略")
		}
	}

	ttls := []int{180, 300, 600}
	ttlLabels := []string{"3 分钟", "5 分钟", "10 分钟"}
	ttlBtnPtrs := []*widget.Clickable{&s.ttlBtns[0], &s.ttlBtns[1], &s.ttlBtns[2]}
	activeTTLIdx := 1
	for i, sec := range ttls {
		if s.ttlBtns[i].Clicked(gtx) && cfg.PairTTLSeconds != sec {
			sec := sec
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.PairTTLSeconds = sec })
			app.ShowToast("已更新配对有效期")
		}
		if cfg.PairTTLSeconds == sec {
			activeTTLIdx = i
		}
	}

	if s.genPairBtn.Clicked(gtx) {
		s.commitWorkerPort(app, cfg, false)
		if c, _, err := app.GeneratePairingTicket(); err != nil {
			s.workerPairErr = err.Error()
		} else {
			s.workerPairErr = ""
			app.ShowToast("已生成一次性配对码 " + c)
		}
	}
	if s.copyURIBtn.Clicked(gtx) && pairURI != "" {
		u.copyText(gtx, app, pairURI, "已复制配对 URI")
	}
	if s.revokePairBtn.Clicked(gtx) {
		app.RevokePairingTicket()
		app.ShowToast("已吊销当前配对票据")
	}
	if s.workerPairErrCloseBtn.Clicked(gtx) {
		s.workerPairErr = ""
	}

	for _, m := range masters {
		m := m
		if u.getBtn(s.copyFPBtns, m.MasterID).Clicked(gtx) {
			u.copyText(gtx, app, m.Fingerprint, "已复制公钥指纹")
		}
		if u.getBtn(s.revokeMasterBtns, m.MasterID).Clicked(gtx) {
			if err := app.RevokeMaster(m.MasterID); err != nil {
				app.ShowErrorToast("吊销失败: " + err.Error())
			} else {
				app.ShowToast("已吊销主机 " + m.MasterName)
			}
		}
	}
	if s.revokeAllMastersBtn.Clicked(gtx) {
		if err := app.RevokeAllMasters(); err != nil {
			app.ShowErrorToast("吊销全部失败: " + err.Error())
		} else {
			app.ShowToast("已吊销全部授权主控端")
		}
	}

	// Sync policy dropdown triggers.
	if s.syncModeTriggerBtn.Clicked(gtx) {
		u.openDropdown(dropdownSyncMode)
	}
	if s.relaySwitchBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.RelayRemoteSessions = !c.RelayRemoteSessions })
		app.ShowToast("已更新多 Master 会话中继策略")
	}
	if s.autoSyncTriggerBtn.Clicked(gtx) {
		u.openDropdown(dropdownAutoSync)
	}
	if s.manageDevicesBtn.Clicked(gtx) {
		u.setMode(modeDevices)
	}

	// Bind interface events.
	if s.refreshIfacesBtn.Clicked(gtx) {
		app.RefreshNetworkInterfaces()
		app.ShowToast("已刷新本机网卡列表")
	}
	if u.getBtn(s.ifaceBtns, "auto").Clicked(gtx) && cfg.BindInterface != "" {
		if err := app.UpdateConfig(func(c *config.NodeConfig) { c.BindInterface = "" }); err != nil {
			app.ShowErrorToast("切换网卡失败: " + err.Error())
		} else {
			app.ShowToast("已切换为自动监听全部网卡 (0.0.0.0)")
		}
	}
	for _, info := range ifaces {
		info := info
		if u.getBtn(s.ifaceBtns, "iface:"+info.Name).Clicked(gtx) && !strings.EqualFold(cfg.BindInterface, info.Name) {
			if err := app.UpdateConfig(func(c *config.NodeConfig) { c.BindInterface = info.Name }); err != nil {
				app.ShowErrorToast("绑定网卡失败: " + err.Error())
			} else if info.IPv4 != "" && !info.IsLinkLocal {
				app.ShowToast(fmt.Sprintf("已绑定网卡 %s (%s)", info.Name, info.IPv4))
			} else {
				app.ShowToast("已绑定网卡 " + info.Name)
			}
		}
	}
	if s.copyFlClashPortBtn.Clicked(gtx) && snap.FlClashInbound != nil && snap.FlClashInbound.Port > 0 {
		u.copyText(gtx, app, strconv.Itoa(snap.FlClashInbound.Port), fmt.Sprintf("已复制端口 %d", snap.FlClashInbound.Port))
	}
	if s.recheckFlClashBtn.Clicked(gtx) {
		app.RefreshNetworkInterfaces()
		fresh := app.HubStatus()
		if fresh.FlClashInbound != nil && fresh.FlClashInbound.Detected {
			if fresh.FlClashInbound.TCPAllowed {
				app.ShowToast(fmt.Sprintf("检测通过：FlClash 已放行 TCP %d", fresh.FlClashInbound.Port))
			} else {
				app.ShowErrorToast(fmt.Sprintf("FlClash 仍未放行 TCP %d，请确认已在 FlClash 中保存", fresh.FlClashInbound.Port))
			}
		} else {
			app.ShowToast("已刷新网卡与入站状态")
		}
	}
	hostSubmit := uiEditorSubmitted(gtx, &s.hostOverrideEd)
	if s.saveHostBtn.Clicked(gtx) || hostSubmit {
		val := strings.TrimSpace(s.hostOverrideEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.HostOverride = val })
		s.lastCfgHostOverride = val
		app.ShowToast("已保存配对地址覆盖")
	}

	return []layout.Widget{
		// Card 1: Node Role
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				var rows []layout.FlexChild
				rows = append(rows,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "本机节点角色", 13, font.SemiBold, p.TextPrimary)
							},
							func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{} },
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(13), Bottom: unit.Dp(13)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawRadioCard(gtx, th, p, &s.roleCardBtns[0], cfg.RoleMode == config.RoleMaster, "主控中心", "汇聚多设备会话，提供本地 FTS5 检索与 Skill 网关")
								}),
								layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawRadioCard(gtx, th, p, &s.roleCardBtns[1], cfg.RoleMode == config.RoleNode, "工作节点", "向主控端提供 Ed25519 加密的只读会话同步")
								}),
								layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawRadioCard(gtx, th, p, &s.roleCardBtns[2], cfg.RoleMode == config.RoleMultiMaster, "多 Master", "主控与节点并行，支持多设备双向同步与中继")
								}),
							)
						})
					}),
				)

				if isWorker {
					genLbl := "生成 5 分钟配对码"
					if pairCode != "" && pairRem > 0 {
						genLbl = "重新生成"
					}
					rows = append(rows,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return settingsRow(gtx, th, p,
								"子节点监听端口",
								fmt.Sprintf("默认 %d，供主控端配对与拉取增量会话", protocol.DefaultPort),
								false,
								func(gtx layout.Context) layout.Dimensions {
									return drawPortInput(gtx, th, p, &s.workerPortEd, strconv.Itoa(protocol.DefaultPort))
								},
							)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return settingsRow(gtx, th, p,
								"允许局域网 (RFC1918) 访问",
								"关闭时仅放行本机回环与 Tailscale 网段",
								false,
								func(gtx layout.Context) layout.Dimensions {
									return drawSwitch(gtx, p, &s.allowLANBtn, cfg.AllowLAN)
								},
							)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return settingsRow(gtx, th, p,
								"配对码有效期",
								"单次有效，连续错 5 次自动作废",
								false,
								func(gtx layout.Context) layout.Dimensions {
									return drawCapsuleSegmented(gtx, th, p, ttlBtnPtrs, ttlLabels, activeTTLIdx, unit.Dp(28))
								},
							)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						// One-time Pairing Ticket
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(13), Bottom: unit.Dp(13)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								var ticketRows []layout.FlexChild
								ticketRows = append(ticketRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawLabel(gtx, th, "一次性配对票据", 13, font.Medium, p.TextPrimary)
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawLabel(gtx, th, "生成 5 分钟有效的 6 位配对码与 Ed25519 配对链接", 11, font.Normal, p.TextSecondary)
													})
												}),
											)
										}),
										layout.Rigid(layout.Spacer{Width: unit.Dp(12)}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &s.genPairBtn, genLbl, rolePrimary, true)
										}),
									)
								}))

								if s.workerPairErr != "" {
									ticketRows = append(ticketRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawWarningBanner(gtx, th, p, "生成配对码失败", s.workerPairErr, &s.workerPairErrCloseBtn)
										})
									}))
								}

								if pairCode != "" && pairRem > 0 {
									ticketRows = append(ticketRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return u.settingsPairCodeBox(gtx, th, p, pairCode, pairURI, pairRem, qrImg)
										})
									}))
								}
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx, ticketRows...)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						// Authorized Masters subsection
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(13), Bottom: unit.Dp(13)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								var mRows []layout.FlexChild
								mRows = append(mRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawLabel(gtx, th, "已授权主控端", 13, font.Medium, p.TextPrimary)
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Left: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return drawBadgePillMono(gtx, th, p, fmt.Sprintf("%d 台", len(masters)), p.StatusNeutralFill, p.StatusNeutralText, true)
													})
												}),
											)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											if len(masters) == 0 {
												return layout.Dimensions{}
											}
											return drawPillButton(gtx, th, p, &s.revokeAllMastersBtn, "吊销全部", roleQuietDestructive, true)
										}),
									)
								}))
								if len(masters) == 0 {
									mRows = append(mRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "暂无已授权主控端", 11, font.Normal, p.TextTertiary)
										})
									}))
								} else {
									for _, m := range masters {
										m := m
										ts := time.UnixMilli(m.PairedAtMs).Format("2006-01-02 15:04")
										mRows = append(mRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Top: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(10), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
															layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
																return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
																			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																				return drawSingleLineLabel(gtx, th, m.MasterName, 12.5, font.SemiBold, p.TextPrimary)
																			}),
																			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																				return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																					return drawBadgePill(gtx, th, p, "Ed25519", p.StatusSafeFill, p.StatusSafeText)
																				})
																			}),
																		)
																	}),
																	layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																		return layout.Inset{Top: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
																			return drawSingleLineMono(gtx, th, fmt.Sprintf("%s · %s", uiFormatGroupedFP(m.Fingerprint), ts), 10.5, font.Normal, p.TextSecondary)
																		})
																	}),
																)
															}),
															layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return drawPillButton(gtx, th, p, u.getBtn(s.copyFPBtns, m.MasterID), "复制指纹", roleQuiet, true)
															}),
															layout.Rigid(layout.Spacer{Width: unit.Dp(4)}.Layout),
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return drawPillButton(gtx, th, p, u.getBtn(s.revokeMasterBtns, m.MasterID), "吊销权限", roleQuietDestructive, true)
															}),
														)
													})
												})
											})
										}))
									}
								}
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx, mRows...)
							})
						}),
					)
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
			})
		},

		// Card 2: Sync Policy & Paired Devices
		func(gtx layout.Context) layout.Dimensions {
			syncSub := "增量镜像：远端离线时仍可检索本地缓存"
			if cfg.SyncMode == config.SyncLiveQueryOnly {
				syncSub = "实时查询：按需向在线节点拉取摘要"
			}
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				var rows []layout.FlexChild
				rows = append(rows,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "同步策略与关联设备", 13, font.SemiBold, p.TextPrimary)
							},
							func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{} },
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "多节点同步策略", syncSub, false, func(gtx layout.Context) layout.Dimensions {
							return drawDropdownTrigger(gtx, th, p, &s.syncModeTriggerBtn, iconNone, settingsSyncModeLabel(cfg.SyncMode))
						})
					}),
				)
				if cfg.RoleMode == config.RoleMultiMaster {
					rows = append(rows,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return settingsRow(gtx, th, p,
								"转发已镜像远端会话（多 Master 中继）",
								"向其他 Master 转发本机已同步的第三方节点会话，内置来源防环路",
								false,
								func(gtx layout.Context) layout.Dimensions {
									return drawSwitch(gtx, p, &s.relaySwitchBtn, cfg.RelayRemoteSessions)
								},
							)
						}),
					)
				}
				rows = append(rows,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "自动同步间隔", "控制后台定时拉取远端增量会话的频率", false, func(gtx layout.Context) layout.Dimensions {
							return drawDropdownTrigger(gtx, th, p, &s.autoSyncTriggerBtn, iconNone, settingsAutoSyncLabel(cfg.AutoSyncIntervalMinutes))
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"已关联远程设备",
							fmt.Sprintf("当前已关联 %d 台设备；配对、服务发现与启停请前往「设备管理」", len(cfg.PairedNodes)),
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawPillButton(gtx, th, p, &s.manageDevicesBtn, "管理设备 ›", roleSecondary, true)
							},
						)
					}),
				)
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
			})
		},

		// Card 3: Bind Interface + HostOverride + FlClash detection
		func(gtx layout.Context) layout.Dimensions {
			return u.settingsBindInterfaceCard(gtx, th, p, cfg, ifaces, snap)
		},
	}
}

func (u *uiWidgets) settingsPairCodeBox(gtx layout.Context, th *material.Theme, p Palette, code, uri string, rem int, qrImg image.Image) layout.Dimensions {
	s := &u.settings
	badgeBg, badgeFg := p.StatusSafeFill, p.StatusSafeText
	if rem < 60 {
		badgeBg, badgeFg = p.StatusCheckFill, p.StatusCheckText
	}
	return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderStrong, 0.75, 10, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(13), Right: unit.Dp(13), Top: unit.Dp(11), Bottom: unit.Dp(11)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					if qrImg == nil {
						return layout.Dimensions{}
					}
					if s.qrOpURI != uri || s.qrOp.Size().X == 0 {
						s.qrOp = paint.NewImageOp(qrImg)
						s.qrOpURI = uri
					}
					return layout.Inset{Right: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawSurfaceBoxStroke(gtx, rgb(0xFFFFFF), p.BorderSubtle, 0.75, 8, func(gtx layout.Context) layout.Dimensions {
							return layout.UniformInset(unit.Dp(5)).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								sz := gtx.Dp(84)
								gtx.Constraints.Min = image.Pt(sz, sz)
								gtx.Constraints.Max = image.Pt(sz, sz)
								img := widget.Image{Src: s.qrOp, Fit: widget.Contain}
								return img.Layout(gtx)
							})
						})
					})
				}),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					spaced := strings.Join(strings.Split(code, ""), " ")
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "配对码", 11.5, font.SemiBold, p.TextSecondary)
								}),
								layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, 7, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(3), Bottom: unit.Dp(3)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawMonoLabel(gtx, th, spaced, 17, font.Bold, p.TextPrimary)
										})
									})
								}),
								layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawBadgePillMono(gtx, th, p, fmt.Sprintf("%02d:%02d 有效", rem/60, rem%60), badgeBg, badgeFg, true)
								}),
								layout.Flexed(1, drawFlexSpacer),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.copyURIBtn, "复制配对 URI", roleSecondary, true)
								}),
								layout.Rigid(layout.Spacer{Width: unit.Dp(6)}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.revokePairBtn, "吊销", roleQuietDestructive, true)
								}),
							)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								lbl := material.Label(th, 11, uri)
								lbl.Color = p.TextSecondary
								lbl.Font.Typeface = monoTypeface
								lbl.WrapPolicy = text.WrapGraphemes
								lbl.MaxLines = 3
								lbl.Truncator = "…"
								return lbl.Layout(gtx)
							})
						}),
					)
				}),
			)
		})
	})
}

func (u *uiWidgets) settingsBindInterfaceCard(gtx layout.Context, th *material.Theme, p Palette, cfg config.NodeConfig, ifaces []protocol.NetworkInterfaceInfo, snap hub.StatusSnapshot) layout.Dimensions {
	s := &u.settings
	trimmedBound := strings.TrimSpace(cfg.BindInterface)
	var selectedInfo *protocol.NetworkInterfaceInfo
	for i := range ifaces {
		if strings.EqualFold(ifaces[i].Name, trimmedBound) {
			selectedInfo = &ifaces[i]
			break
		}
	}
	foundConfigured := trimmedBound == "" || selectedInfo != nil
	warningDetail := ""
	if (cfg.RoleMode == config.RoleNode || cfg.RoleMode == config.RoleMultiMaster) && snap.WorkerErr != "" && trimmedBound != "" {
		warningDetail = snap.WorkerErr
	} else if selectedInfo != nil {
		if !selectedInfo.IsUp {
			warningDetail = fmt.Sprintf("网卡 %s 当前处于离线状态", selectedInfo.Name)
		} else if selectedInfo.IsLinkLocal {
			warningDetail = fmt.Sprintf("网卡 %s 仅获取到链路本地地址 (%s)", selectedInfo.Name, selectedInfo.IPv4)
		}
	} else if trimmedBound != "" {
		warningDetail = fmt.Sprintf("未检测到已配置的网卡 %s，请检查网络或刷新网卡列表", trimmedBound)
	}
	showLANHint := trimmedBound != "" && !cfg.AllowLAN && selectedInfo != nil && !selectedInfo.IsLinkLocal && protocol.IsLANIPv4(selectedInfo.IPv4)
	flClash := snap.FlClashInbound
	showFlClashHint := flClash != nil && flClash.Detected

	netTint := p.TextSecondary
	if warningDetail != "" {
		netTint = p.StatusCheckText
	}

	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return settingsCardHeaderRow(gtx,
					func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawVecIcon(gtx, iconNetwork, 14, netTint)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "绑定网卡", 13, font.SemiBold, p.TextPrimary)
							}),
						)
					},
					func(gtx layout.Context) layout.Dimensions {
						return drawIconPillButton(gtx, th, p, &s.refreshIfacesBtn, iconRefresh, "刷新网卡", roleQuiet, true)
					},
				)
			}),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					var rows []layout.FlexChild
					rows = append(rows,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, "指定监听、配对与服务发现使用的网卡（支持多张 Tailscale / 局域网网卡间手动选择）", 11, font.Normal, p.TextSecondary, 1.35, 0)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return u.settingsBindOptionRow(gtx, th, p, u.getBtn(s.ifaceBtns, "auto"), trimmedBound == "", "自动（全部网卡）", "0.0.0.0", p.StatusNeutralFill, p.StatusNeutralText, true, "优先 Tailscale", false)
							})
						}),
					)
					for _, info := range ifaces {
						info := info
						badgeTxt, isSafe, isCheck, isInfo := settingsInterfaceBadge(info)
						badgeBg, badgeFg := p.StatusNeutralFill, p.StatusNeutralText
						if isSafe {
							badgeBg, badgeFg = p.StatusSafeFill, p.StatusSafeText
						} else if isCheck {
							badgeBg, badgeFg = p.StatusCheckFill, p.StatusCheckText
						} else if isInfo {
							badgeBg, badgeFg = p.StatusInfoFill, p.StatusInfoText
						}
						selected := trimmedBound != "" && strings.EqualFold(trimmedBound, info.Name)
						rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return u.settingsBindOptionRow(gtx, th, p, u.getBtn(s.ifaceBtns, "iface:"+info.Name), selected, info.TitleLabel(), badgeTxt, badgeBg, badgeFg, false, info.IPv4, true)
							})
						}))
					}
					if !foundConfigured {
						rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return u.settingsBindOptionRow(gtx, th, p, u.getBtn(s.ifaceBtns, "iface:"+trimmedBound), true, trimmedBound, "当前离线", p.StatusCheckFill, p.StatusCheckText, false, "未检测到", false)
							})
						}))
					}
					if warningDetail != "" {
						rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawWarningBanner(gtx, th, p, "当前绑定网卡未就绪", warningDetail, nil)
							})
						}))
					}
					if showLANHint {
						rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawWarningBanner(gtx, th, p, "", "当前绑定了局域网网卡，如需同网段设备连接请开启上方「允许局域网 (RFC1918) 访问」。", nil)
							})
						}))
					}
					if showFlClashHint {
						tailnet := strings.TrimSpace(flClash.TailnetID)
						if tailnet == "" {
							tailnet = "default"
						}
						if !flClash.TCPAllowed {
							var msg string
							if flClash.ParseErr != "" {
								msg = fmt.Sprintf("检测到当前 Tailscale 由 FlClash 用户态内核提供，但无法解析 accepted.json，请确认账号「%s」的入站端口 → TCP 已包含 %d。", tailnet, flClash.Port)
							} else {
								msg = fmt.Sprintf("当前 Tailscale 由 FlClash 用户态内核提供，账号「%s」尚未放行 TCP 端口 %d（当前已放行：%s）。请在 FlClash → Tailscale → %s → 入站端口 → TCP 中填入 %d 并保存。", tailnet, flClash.Port, settingsFormatFlClashPorts(flClash.AllowedTCP), tailnet, flClash.Port)
							}
							rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawSurfaceBoxStroke(gtx, p.StatusCheckFill, withAlpha(p.StatusCheckText, 0x45), 0.75, 10, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawBodyLabel(gtx, th, msg, 11.2, font.Medium, p.StatusCheckText, 1.35, 0)
												}),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return layout.Inset{Top: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
														return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return drawIconPillButton(gtx, th, p, &s.copyFlClashPortBtn, iconCopy, fmt.Sprintf("复制端口 %d", flClash.Port), roleSecondary, true)
															}),
															layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
															layout.Rigid(func(gtx layout.Context) layout.Dimensions {
																return drawIconPillButton(gtx, th, p, &s.recheckFlClashBtn, iconRefresh, "重新检测", roleQuiet, true)
															}),
														)
													})
												}),
											)
										})
									})
								})
							}))
						} else {
							msg := fmt.Sprintf("FlClash 入站已放行：账号「%s」的 TCP 入站端口已包含 %d，其他 Tailscale 设备可直接访问本机节点。", tailnet, flClash.Port)
							rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawSurfaceBoxStroke(gtx, p.StatusSafeFill, withAlpha(p.StatusSafeText, 0x38), 0.75, 10, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawBodyLabel(gtx, th, msg, 11.2, font.Medium, p.StatusSafeText, 1.35, 0)
										})
									})
								})
							}))
						}
					}
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
				})
			}),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			// HostOverride row
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return settingsRow(gtx, th, p,
					"配对地址覆盖（可选）",
					"留空自动检测 Tailscale 100.64.x.x",
					false,
					func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								gtx.Constraints.Min.X = gtx.Dp(168)
								gtx.Constraints.Max.X = gtx.Dp(168)
								return drawMonoTextInput(gtx, th, p, &s.hostOverrideEd, "100.x.y.z")
							}),
							layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawPillButton(gtx, th, p, &s.saveHostBtn, "保存", roleSecondary, true)
							}),
						)
					},
				)
			}),
		)
	})
}

func (u *uiWidgets) settingsBindOptionRow(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, selected bool, title, badgeText string, badgeBg, badgeFg color.NRGBA, badgeMono bool, rightText string, rightMono bool) layout.Dimensions {
	minH := gtx.Dp(40)
	gtx.Constraints.Min.Y = 0
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		bg := p.SurfaceBase
		border := p.BorderSubtle
		titleWt := font.Medium
		rightCol := p.TextTertiary
		if selected {
			bg = p.FillSecondary
			border = p.BorderStrong
			titleWt = font.SemiBold
			rightCol = p.TextPrimary
		} else if btn.Hovered() {
			bg = p.SurfaceCardHover
		}
		return drawSurfaceBoxStroke(gtx, bg, border, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
			gtx.Constraints.Min.Y = minH
			return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min = image.Point{}
				return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawRadioDot(gtx, p, selected)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, title, 12.5, titleWt, p.TextPrimary)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if badgeText == "" {
								return layout.Dimensions{}
							}
							return layout.Inset{Left: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawBadgePillMono(gtx, th, p, badgeText, badgeBg, badgeFg, badgeMono)
							})
						}),
						layout.Flexed(1, drawFlexSpacer),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							if rightText == "" {
								return layout.Dimensions{}
							}
							return layout.Inset{Left: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								if rightMono {
									return drawSingleLineMono(gtx, th, rightText, 11, font.Normal, rightCol)
								}
								return drawSingleLineLabel(gtx, th, rightText, 11, font.Normal, p.TextTertiary)
							})
						}),
					)
				})
			})
		})
	})
}

// MARK: - Tab 4: Reading & Export

func (u *uiWidgets) settingsReadingCards(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap hub.StatusSnapshot) []layout.Widget {
	s := &u.settings

	// Card 1 events
	renderBtnPtrs := []*widget.Clickable{&s.renderMdBtns[0], &s.renderMdBtns[1]}
	activeRenderIdx := 0
	if !cfg.DefaultRenderMarkdown {
		activeRenderIdx = 1
	}
	if s.renderMdBtns[0].Clicked(gtx) && !cfg.DefaultRenderMarkdown {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.DefaultRenderMarkdown = true })
		app.ShowToast("默认渲染：Markdown")
	}
	if s.renderMdBtns[1].Clicked(gtx) && cfg.DefaultRenderMarkdown {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.DefaultRenderMarkdown = false })
		app.ShowToast("默认渲染：纯文本原文")
	}

	expandBtnPtrs := []*widget.Clickable{&s.toolExpandBtns[0], &s.toolExpandBtns[1]}
	activeExpandIdx := 0
	if cfg.DefaultExpandToolSummary {
		activeExpandIdx = 1
	}
	if s.toolExpandBtns[0].Clicked(gtx) && cfg.DefaultExpandToolSummary {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.DefaultExpandToolSummary = false })
		app.ShowToast("工具摘要将默认折叠")
	}
	if s.toolExpandBtns[1].Clicked(gtx) && !cfg.DefaultExpandToolSummary {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.DefaultExpandToolSummary = true })
		app.ShowToast("工具摘要将默认展开")
	}

	// Card 2 events
	if s.handoffTriggerBtn.Clicked(gtx) {
		u.openDropdown(dropdownHandoffTurns)
	}
	if s.exportMetaBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.ExportIncludeMetadataHeader = !c.ExportIncludeMetadataHeader })
	}
	if s.exportToolBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.ExportIncludeToolSummary = !c.ExportIncludeToolSummary })
	}

	// Card 3 events
	nameSubmit := uiEditorSubmitted(gtx, &s.nodeNameEd)
	if s.saveNameBtn.Clicked(gtx) || nameSubmit {
		val := strings.TrimSpace(s.nodeNameEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.NodeName = val })
		s.lastCfgNodeName = val
		app.ShowToast("已保存节点显示名称")
	}
	themeOrder := []string{"system", "light", "dark"}
	themeLabels := []string{"跟随系统", "浅色", "深色"}
	themeBtnPtrs := []*widget.Clickable{&s.themeBtns[0], &s.themeBtns[1], &s.themeBtns[2]}
	activeThemeIdx := 0
	for i, tm := range themeOrder {
		if s.themeBtns[i].Clicked(gtx) && cfg.Theme != tm {
			tm := tm
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Theme = tm })
		}
		if cfg.Theme == tm {
			activeThemeIdx = i
		}
	}
	if s.autoStartBtn.Clicked(gtx) {
		next := !snap.AutoStart
		if err := app.ToggleAutoStart(next); err != nil {
			app.ShowErrorToast("自启配置失败: " + err.Error())
		} else if next {
			app.ShowToast("已开启开机自启动")
		} else {
			app.ShowToast("已关闭开机自启动")
		}
	}
	if s.autoServeBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.AutoStartServer = !c.AutoStartServer })
		app.ShowToast("已保存启动服务设置")
	}
	if s.minimizeTrayBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.MinimizeToTray = !c.MinimizeToTray })
		app.ShowToast("已保存托盘行为设置")
	}

	return []layout.Widget{
		// Card 1: Reading Experience
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "会话阅读体验", 13, font.SemiBold, p.TextPrimary)
							},
							func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{} },
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"默认对话渲染格式",
							"切换后实时同步「会话」详情区，仍可在详情栏临时切换",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawCapsuleSegmented(gtx, th, p, renderBtnPtrs, []string{"Markdown 渲染", "纯文本原文"}, activeRenderIdx, unit.Dp(28))
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"工具调用摘要默认状态",
							"进入会话时工具调用列表是默认折叠还是直接展开",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawCapsuleSegmented(gtx, th, p, expandBtnPtrs, []string{"默认折叠", "默认展开"}, activeExpandIdx, unit.Dp(28))
							},
						)
					}),
				)
			})
		},

		// Card 2: Export & Cross-Device Handoff
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "导出与跨机接力", 13, font.SemiBold, p.TextPrimary)
							},
							func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{} },
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"跨机接力 Prompt 默认轮次",
							"同步更新「会话」详情按钮文案与默认截取轮数",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawDropdownTrigger(gtx, th, p, &s.handoffTriggerBtn, iconNone, settingsHandoffLabel(cfg.HandoffDefaultTurns))
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"导出 Markdown 包含元数据头",
							"在顶部附加工具、项目路径、分支、设备名与更新时间",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &s.exportMetaBtn, cfg.ExportIncludeMetadataHeader)
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"导出 Markdown 包含工具调用摘要",
							"在每轮对话末尾附带该轮执行过的工具调用清单",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &s.exportToolBtn, cfg.ExportIncludeToolSummary)
							},
						)
					}),
				)
			})
		},

		// Card 3: Desktop App & System Integration
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "桌面应用与系统集成", 13, font.SemiBold, p.TextPrimary)
							},
							func(gtx layout.Context) layout.Dimensions { return layout.Dimensions{} },
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"节点显示名称",
							"在各设备工作台与服务发现列表中展示",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.X = gtx.Dp(176)
										gtx.Constraints.Max.X = gtx.Dp(176)
										return drawTextInput(gtx, th, p, &s.nodeNameEd, "WORKSTATION-PC")
									}),
									layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &s.saveNameBtn, "保存", roleSecondary, true)
									}),
								)
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"外观主题",
							"Warm Graphite 浅色 / 深色 / 跟随系统",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawCapsuleSegmented(gtx, th, p, themeBtnPtrs, themeLabels, activeThemeIdx, unit.Dp(28))
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"开机自启动",
							"注册登录时自动以托盘模式启动（--minimized）",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &s.autoStartBtn, snap.AutoStart)
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"启动时自动开启节点服务",
							"在工作节点或多 Master 模式下启动时自动监听端口与发现信标",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &s.autoServeBtn, cfg.AutoStartServer)
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p,
							"关闭窗口时最小化到托盘",
							"关闭窗口后释放窗口资源，保持后台同步运行",
							false,
							func(gtx layout.Context) layout.Dimensions {
								return drawSwitch(gtx, p, &s.minimizeTrayBtn, cfg.MinimizeToTray)
							},
						)
					}),
				)
			})
		},
	}
}
