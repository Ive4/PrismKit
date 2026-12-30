// SPDX-License-Identifier: MIT
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"image"
	"image/color"
	"path/filepath"
	"strconv"
	"strings"

	"gioui.org/font"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

type settingsViewState struct {
	list           widget.List
	secBtns        [6]widget.Clickable
	openDataDirBtn widget.Clickable
	restartCoreBtn widget.Clickable

	editorsInited       bool
	lastCfgGWPort       int
	lastCfgWorkerPort   int
	lastCfgNodeName     string
	lastCfgHostOverride string
	lastCfgVaultPath    string
	lastCfgDeviceID     string
	lastCfgCustomCmd    string
	lastCfgCustomACP    string
	lastCfgModel        string
	lastCfgPreset       string
	lastCfgDailyTime    string
	lastCfgWeeklyTime   string
	lastCfgSkillSource  string
	lastCfgSkillName    string
	lastCfgSkillCustom  string
	catalogRequestedKey string

	// General
	memEnabledBtn  widget.Clickable
	landingDropBtn widget.Clickable
	trayBadgeBtn   widget.Clickable
	themeBtns      [3]widget.Clickable
	autoStartBtn   widget.Clickable
	autoServeBtn   widget.Clickable
	minimizeTrayBtn widget.Clickable

	// Sources & Privacy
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

	// Sync & Network (preserves FlClash/proxy inbound hint & bind interface!)
	syncModeTriggerBtn widget.Clickable
	autoSyncTriggerBtn widget.Clickable
	gwPortEd           widget.Editor
	gwPortWasFocused   bool
	workerPortEd       widget.Editor
	workerPortWasFocused bool
	allowLANBtn        widget.Clickable
	relaySwitchBtn     widget.Clickable
	refreshIfacesBtn   widget.Clickable
	ifaceBtns          map[string]*widget.Clickable
	copyFlClashPortBtn widget.Clickable
	recheckFlClashBtn  widget.Clickable
	hostOverrideEd     widget.Editor
	saveHostBtn        widget.Clickable
	manageDevicesBtn   widget.Clickable

	// Memory & Vault
	vaultPathEd           widget.Editor
	saveVaultBtn          widget.Clickable
	vaultDetectBtn        widget.Clickable
	vaultBrowseBtn        widget.Clickable
	vaultBrowsing         bool
	vaultBrowseHasPending bool
	vaultBrowsePending    string
	memRoleBtns           [2]widget.Clickable // primary / secondary
	deviceIDEd            widget.Editor
	saveDeviceIDBtn       widget.Clickable
	hotMinusBtn           widget.Clickable
	hotPlusBtn            widget.Clickable
	autoIndexBtn          widget.Clickable

	// Distill Runner
	runnerBtns          [4]widget.Clickable // claude / codex / agy / custom
	transportBtns       [2]widget.Clickable // acp / cli
	modelEd             widget.Editor
	modelSaveBtn        widget.Clickable
	modelClearBtn       widget.Clickable
	modelDropBtn        widget.Clickable
	modelRefreshBtn     widget.Clickable
	thinkingDropBtn     widget.Clickable
	customCmdEd         widget.Editor
	saveCustomCmdBtn    widget.Clickable
	customACPEd         widget.Editor
	saveCustomACPBtn    widget.Clickable
	testACPBtn          widget.Clickable
	concMinusBtn        widget.Clickable
	concPlusBtn         widget.Clickable
	concDropBtn         widget.Clickable
	scheduledDistillBtn widget.Clickable
	dailyTimeEd         widget.Editor
	dailyMinusBtn       widget.Clickable
	dailyPlusBtn        widget.Clickable
	dailyApplyBtn       widget.Clickable
	weeklyDayDropBtn    widget.Clickable
	weeklyTimeEd        widget.Editor
	weeklyMinusBtn      widget.Clickable
	weeklyPlusBtn       widget.Clickable
	weeklyApplyBtn      widget.Clickable
	switchRoleBtn       widget.Clickable
	autoCommitBtn       widget.Clickable
	autoPushBtn         widget.Clickable

	// Project-scoped Wiki Skill
	skillSourceEd         widget.Editor
	skillNameEd           widget.Editor
	skillPickDropBtn      widget.Clickable
	skillScanBtn          widget.Clickable
	skillSyncBtn          widget.Clickable
	skillCustomEd         widget.Editor
	skillBrowseBtn        widget.Clickable
	skillBrowsing         bool
	skillBrowseHasPending bool
	skillBrowsePending    string
	skillCustomApply      widget.Clickable
	skillCustomClear      widget.Clickable
	skillCustomImport     widget.Clickable
	skillOpenBtn          widget.Clickable
	wikiSkillBusy         bool

	// Reading & Export
	renderMdBtns      [2]widget.Clickable
	toolExpandBtns    [2]widget.Clickable
	handoffTriggerBtn widget.Clickable
	exportMetaBtn     widget.Clickable
	exportToolBtn     widget.Clickable
	nodeNameEd        widget.Editor
	saveNameBtn       widget.Clickable
}

func (s *settingsViewState) init() {
	s.list.Axis = layout.Vertical
	s.toolChipBtns = make(map[string]*widget.Clickable)
	s.customSourceToggleBtns = make(map[string]*widget.Clickable)
	s.customSourceRmBtns = make(map[string]*widget.Clickable)
	s.legacyCustomRmBtns = make(map[string]*widget.Clickable)
	s.exclPathRmBtns = make(map[string]*widget.Clickable)
	s.ifaceBtns = make(map[string]*widget.Clickable)
	for _, ed := range []*widget.Editor{
		&s.newCustomDirEd, &s.newExclPathEd, &s.gwPortEd, &s.workerPortEd,
		&s.hostOverrideEd, &s.nodeNameEd, &s.vaultPathEd, &s.deviceIDEd, &s.customCmdEd, &s.customACPEd, &s.modelEd,
		&s.dailyTimeEd, &s.weeklyTimeEd, &s.skillSourceEd, &s.skillNameEd, &s.skillCustomEd,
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
		s.vaultPathEd.SetText(cfg.Memory.VaultPath)
		s.deviceIDEd.SetText(cfg.Memory.DeviceID)
		s.customCmdEd.SetText(cfg.Memory.CustomRunnerCommand)
		s.customACPEd.SetText(cfg.Memory.CustomACPCommand)
		curModel := cfg.Memory.AgentModel(cfg.Memory.AgentRunnerPreset)
		s.modelEd.SetText(curModel)
		dailyStr := fmt.Sprintf("%02d:%02d", cfg.Memory.DailyDistillHour, cfg.Memory.DailyDistillMinute)
		weeklyStr := fmt.Sprintf("%02d:%02d", cfg.Memory.WeeklyDistillHour, cfg.Memory.WeeklyDistillMinute)
		s.dailyTimeEd.SetText(dailyStr)
		s.weeklyTimeEd.SetText(weeklyStr)
		s.skillSourceEd.SetText(cfg.Memory.WikiSkillSource)
		s.skillNameEd.SetText(cfg.Memory.WikiSkillName)
		s.skillCustomEd.SetText(cfg.Memory.WikiSkillCustomPath)
		s.lastCfgGWPort = cfg.GatewayPort
		s.lastCfgWorkerPort = cfg.Port
		s.lastCfgNodeName = cfg.NodeName
		s.lastCfgHostOverride = cfg.HostOverride
		s.lastCfgVaultPath = cfg.Memory.VaultPath
		s.lastCfgDeviceID = cfg.Memory.DeviceID
		s.lastCfgCustomCmd = cfg.Memory.CustomRunnerCommand
		s.lastCfgCustomACP = cfg.Memory.CustomACPCommand
		s.lastCfgModel = curModel
		s.lastCfgPreset = cfg.Memory.AgentRunnerPreset
		s.lastCfgDailyTime = dailyStr
		s.lastCfgWeeklyTime = weeklyStr
		s.lastCfgSkillSource = cfg.Memory.WikiSkillSource
		s.lastCfgSkillName = cfg.Memory.WikiSkillName
		s.lastCfgSkillCustom = cfg.Memory.WikiSkillCustomPath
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
	if cfg.Memory.VaultPath != s.lastCfgVaultPath {
		s.vaultPathEd.SetText(cfg.Memory.VaultPath)
		s.lastCfgVaultPath = cfg.Memory.VaultPath
	}
	if cfg.Memory.DeviceID != s.lastCfgDeviceID {
		s.deviceIDEd.SetText(cfg.Memory.DeviceID)
		s.lastCfgDeviceID = cfg.Memory.DeviceID
	}
	if cfg.Memory.CustomRunnerCommand != s.lastCfgCustomCmd {
		s.customCmdEd.SetText(cfg.Memory.CustomRunnerCommand)
		s.lastCfgCustomCmd = cfg.Memory.CustomRunnerCommand
	}
	if cfg.Memory.CustomACPCommand != s.lastCfgCustomACP {
		s.customACPEd.SetText(cfg.Memory.CustomACPCommand)
		s.lastCfgCustomACP = cfg.Memory.CustomACPCommand
	}
	curModel := cfg.Memory.AgentModel(cfg.Memory.AgentRunnerPreset)
	if curModel != s.lastCfgModel || cfg.Memory.AgentRunnerPreset != s.lastCfgPreset {
		s.modelEd.SetText(curModel)
		s.lastCfgModel = curModel
		s.lastCfgPreset = cfg.Memory.AgentRunnerPreset
	}
	dailyStr := fmt.Sprintf("%02d:%02d", cfg.Memory.DailyDistillHour, cfg.Memory.DailyDistillMinute)
	if dailyStr != s.lastCfgDailyTime {
		s.dailyTimeEd.SetText(dailyStr)
		s.lastCfgDailyTime = dailyStr
	}
	weeklyStr := fmt.Sprintf("%02d:%02d", cfg.Memory.WeeklyDistillHour, cfg.Memory.WeeklyDistillMinute)
	if weeklyStr != s.lastCfgWeeklyTime {
		s.weeklyTimeEd.SetText(weeklyStr)
		s.lastCfgWeeklyTime = weeklyStr
	}
	if cfg.Memory.WikiSkillSource != s.lastCfgSkillSource {
		s.skillSourceEd.SetText(cfg.Memory.WikiSkillSource)
		s.lastCfgSkillSource = cfg.Memory.WikiSkillSource
	}
	if cfg.Memory.WikiSkillName != s.lastCfgSkillName {
		s.skillNameEd.SetText(cfg.Memory.WikiSkillName)
		s.lastCfgSkillName = cfg.Memory.WikiSkillName
	}
	if cfg.Memory.WikiSkillCustomPath != s.lastCfgSkillCustom {
		s.skillCustomEd.SetText(cfg.Memory.WikiSkillCustomPath)
		s.lastCfgSkillCustom = cfg.Memory.WikiSkillCustomPath
	}
}

func (s *settingsViewState) commitGatewayPort(app UIController, cfg config.NodeConfig, showToast bool) {
	raw := strings.TrimSpace(filterDigitsMax(s.gwPortEd.Text(), 5))
	n, err := strconv.Atoi(raw)
	if err != nil {
		s.gwPortEd.SetText(strconv.Itoa(cfg.GatewayPort))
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
	return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				var lines []layout.FlexChild
				lines = append(lines, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawLabel(gtx, th, title, 12.8, font.Medium, p.TextPrimary)
				}))
				if subtitle != "" {
					lines = append(lines, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							if monoSub {
								return drawSingleLineMono(gtx, th, subtitle, 10.8, font.Normal, p.TextSecondary)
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
	return drawTinyIconBtn(gtx, p, btn, icon, p.TextSecondary)
}

func settingsToolName(id string) string {
	if name, ok := toolDisplayNames[id]; ok {
		return name
	}
	return id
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
	case 6:
		return "最近 6 轮（默认）"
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
	return "增量镜像"
}

func settingsAutoSyncLabel(mins int) string {
	if mins == 0 {
		return "手动"
	}
	return fmt.Sprintf("%d 分钟", mins)
}

func settingsLandingLabel(tab string) string {
	switch strings.ToLower(strings.TrimSpace(tab)) {
	case "sessions":
		return "全部会话"
	case "inbox":
		return "收件箱"
	case "last":
		return "上次所在页面"
	default:
		return "概览"
	}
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

// MARK: - 6-Section Settings Page

func (u *uiWidgets) layoutSettings(gtx layout.Context, th *material.Theme, p Palette, app UIController, snap MemorySnapshot) layout.Dimensions {
	s := &u.settings
	cfg := app.Config()
	hubSnap := app.HubStatus()

	gwFocused := gtx.Focused(&s.gwPortEd)
	workerFocused := gtx.Focused(&s.workerPortEd)
	s.syncEditorsFromConfig(cfg, gwFocused, workerFocused)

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

	secMeta := [6]struct {
		sec   settingsSection
		label string
		icon  vecIcon
	}{
		{setSecGeneral, "通用", iconGear},
		{setSecSources, "采集与隐私", iconRadar},
		{setSecSync, "同步与网络", iconWifi},
		{setSecMemory, "记忆与知识库", iconBook},
		{setSecRunner, "整理执行器", iconSparkles},
		{setSecReading, "阅读与导出", iconEye},
	}
	for i, m := range secMeta {
		if s.secBtns[i].Clicked(gtx) {
			u.activeSettings = m.sec
			s.list.Position = layout.Position{}
		}
	}
	if s.openDataDirBtn.Clicked(gtx) {
		if err := app.OpenDataDir(); err != nil {
			app.ShowErrorToast("打开数据目录失败: " + err.Error())
		}
	}
	if s.restartCoreBtn.Clicked(gtx) {
		go func() {
			if err := app.RestartCoreServices(); err != nil {
				app.ShowErrorToast("重启核心服务失败: " + err.Error())
			} else {
				app.ShowToast("核心服务已重启")
			}
			u.requestInvalidate()
		}()
	}

	var bodyCards []layout.Widget
	secTitle := secMeta[int(u.activeSettings)].label
	bodyCards = append(bodyCards, func(gtx layout.Context) layout.Dimensions {
		return drawSingleLineLabel(gtx, th, secTitle, 15, font.SemiBold, p.TextPrimary)
	})
	switch u.activeSettings {
	case setSecSources:
		bodyCards = append(bodyCards, u.settingsSourcesCards(gtx, th, p, app, cfg, hubSnap)...)
	case setSecSync:
		bodyCards = append(bodyCards, u.settingsSyncCards(gtx, th, p, app, cfg, hubSnap)...)
	case setSecMemory:
		bodyCards = append(bodyCards, u.settingsMemoryCards(gtx, th, p, app, cfg, snap)...)
	case setSecRunner:
		bodyCards = append(bodyCards, u.settingsRunnerCards(gtx, th, p, app, cfg)...)
	case setSecReading:
		bodyCards = append(bodyCards, u.settingsReadingCards(gtx, th, p, app, cfg)...)
	default:
		bodyCards = append(bodyCards, u.settingsGeneralCards(gtx, th, p, app, cfg, hubSnap)...)
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawPageHeader(gtx, th, p, "设置", "AI 记忆 · 会话、知识与设备共用一套设置", nil)
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
				// Sub-nav (190dp)
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					w := gtx.Dp(190)
					gtx.Constraints.Min.X = w
					gtx.Constraints.Max.X = w
					var navKids []layout.FlexChild
					for i, m := range secMeta {
						i, m := i, m
						navKids = append(navKids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawNavRow(gtx, th, p, &s.secBtns[i], m.icon, m.label, u.activeSettings == m.sec, nil)
							})
						}))
					}
					navKids = append(navKids,
						layout.Flexed(1, drawFlexSpacer),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(8), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawLinkButton(gtx, th, p, &s.openDataDirBtn, "打开数据目录")
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(8), Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawLinkButton(gtx, th, p, &s.restartCoreBtn, "重启核心服务")
							})
						}),
					)
					return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(12), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx, navKids...)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					sz := image.Pt(1, gtx.Constraints.Max.Y)
					fillRoundedRect(gtx, sz, 0, p.BorderSubtle)
					return layout.Dimensions{Size: sz}
				}),
				// Section content
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return drawScrollList(gtx, th, p, &s.list, len(bodyCards), func(gtx layout.Context, i int) layout.Dimensions {
						top := unit.Dp(0)
						if i == 0 {
							top = unit.Dp(18)
						}
						bottom := unit.Dp(14)
						if i == len(bodyCards)-1 {
							bottom = unit.Dp(32)
						}
						return layout.Inset{Left: unit.Dp(28), Right: unit.Dp(28), Top: top, Bottom: bottom}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							maxW := gtx.Dp(720)
							if gtx.Constraints.Max.X > maxW {
								gtx.Constraints.Max.X = maxW
							}
							return bodyCards[i](gtx)
						})
					})
				}),
			)
		}),
	)
}

// MARK: - Section 1: General

func (u *uiWidgets) settingsGeneralCards(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap hub.StatusSnapshot) []layout.Widget {
	s := &u.settings
	if s.memEnabledBtn.Clicked(gtx) {
		next := !cfg.Memory.Enabled
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.Enabled = next })
	}
	if s.landingDropBtn.Clicked(gtx) {
		u.openDropdown(dropdownLandingTab)
	}
	if s.trayBadgeBtn.Clicked(gtx) {
		next := !cfg.Memory.ShowTrayBadge
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.ShowTrayBadge = next })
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
		if err := app.ToggleAutoStart(!snap.AutoStart); err != nil {
			app.ShowErrorToast("自启配置失败: " + err.Error())
		}
	}
	if s.autoServeBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.AutoStartServer = !c.AutoStartServer })
	}
	if s.minimizeTrayBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.MinimizeToTray = !c.MinimizeToTray })
	}
	if s.saveNameBtn.Clicked(gtx) || uiEditorSubmitted(gtx, &s.nodeNameEd) {
		val := strings.TrimSpace(s.nodeNameEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.NodeName = val })
		s.lastCfgNodeName = val
		app.ShowToast("已保存设备名称")
	}

	return []layout.Widget{
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "启用 AI 记忆模块", "关闭后停止 Vault 索引与整理，会话检索不受影响", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.memEnabledBtn, cfg.Memory.Enabled)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "打开时显示", "", false, func(gtx layout.Context) layout.Dimensions {
							return drawDropdownTrigger(gtx, th, p, &s.landingDropBtn, iconNone, settingsLandingLabel(cfg.Memory.DefaultLandingTab))
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "托盘/状态栏显示待处理数", "收件箱待处理与待提交整理会以数字提示", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.trayBadgeBtn, cfg.Memory.ShowTrayBadge)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "外观主题", "Warm Graphite 浅色 / 深色 / 跟随系统", false, func(gtx layout.Context) layout.Dimensions {
							return drawCapsuleSegmented(gtx, th, p, themeBtnPtrs, themeLabels, activeThemeIdx, 28)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "节点显示名称", "在多设备列表与发现广播中展示", false, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									gtx.Constraints.Min.X = gtx.Dp(160)
									gtx.Constraints.Max.X = gtx.Dp(160)
									return drawTextInput(gtx, th, p, &s.nodeNameEd, "WORKSTATION")
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.saveNameBtn, "保存", roleSecondary, true)
								}),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "开机自启动", "登录时以托盘模式启动（--minimized）", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.autoStartBtn, snap.AutoStart)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "启动时自动开启节点服务", "", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.autoServeBtn, cfg.AutoStartServer)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "关闭窗口时最小化到托盘", "关闭窗口后释放 GPU/内存，保持后台同步", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.minimizeTrayBtn, cfg.MinimizeToTray)
						})
					}),
				)
			})
		},
	}
}

// MARK: - Section 2: Sources & Privacy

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
	if s.dedupSwitchBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.DedupEnabled = !c.DedupEnabled })
		app.ScanAsync(true)
	}
	if s.redactSwitchBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.RedactSecrets = !c.RedactSecrets })
		app.ScanAsync(true)
	}
	if s.selectAllToolsBtn.Clicked(gtx) {
		allIDs := append([]string(nil), tools...)
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.EnabledTools = allIDs })
		app.ScanAsync(true)
	}
	if s.selectDetectedToolsBtn.Clicked(gtx) {
		var det []string
		for _, tid := range tools {
			if st, ok := statByID[tid]; ok && st.Detected {
				det = append(det, tid)
			}
		}
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.EnabledTools = det })
		app.ScanAsync(true)
	}
	for _, tid := range tools {
		tid := tid
		if u.getBtn(s.toolChipBtns, tid).Clicked(gtx) {
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				var out []string
				found := false
				for _, e := range c.EnabledTools {
					if strings.EqualFold(e, tid) {
						found = true
						continue
					}
					out = append(out, e)
				}
				if !found {
					out = append(out, tid)
				}
				c.EnabledTools = out
			})
			app.ScanAsync(true)
		}
	}
	if s.addCustomDirBtn.Clicked(gtx) || uiEditorSubmitted(gtx, &s.newCustomDirEd) {
		raw := strings.TrimSpace(s.newCustomDirEd.Text())
		if raw != "" {
			clean := filepath.Clean(raw)
			src := config.CustomSource{ID: settingsCustomSourceID(clean), Name: filepath.Base(clean), DirectoryPath: clean, Enabled: true}
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.CustomSources = append(c.CustomSources, src) })
			s.newCustomDirEd.SetText("")
			app.ScanAsync(true)
		}
	}
	for _, src := range cfg.CustomSources {
		src := src
		if u.getBtn(s.customSourceToggleBtns, src.ID).Clicked(gtx) {
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				for i := range c.CustomSources {
					if c.CustomSources[i].ID == src.ID {
						c.CustomSources[i].Enabled = !c.CustomSources[i].Enabled
					}
				}
			})
			app.ScanAsync(true)
		}
		if u.getBtn(s.customSourceRmBtns, src.ID).Clicked(gtx) {
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				var keep []config.CustomSource
				for _, e := range c.CustomSources {
					if e.ID != src.ID {
						keep = append(keep, e)
					}
				}
				c.CustomSources = keep
			})
			app.ScanAsync(true)
		}
	}
	if s.addExclPathBtn.Clicked(gtx) || uiEditorSubmitted(gtx, &s.newExclPathEd) {
		raw := strings.TrimSpace(s.newExclPathEd.Text())
		if raw != "" {
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.ExcludedPaths = append(c.ExcludedPaths, raw) })
			s.newExclPathEd.SetText("")
			app.ScanAsync(true)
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
		}
	}
	if s.openIndexDirBtn.Clicked(gtx) {
		_ = app.OpenDataDir()
	}
	if s.rebuildIndexBtn.Clicked(gtx) && !app.IsScanning() {
		app.ScanAsync(true)
		app.ShowToast("正在重建本地会话索引…")
	}

	return []layout.Widget{
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				var rows []layout.FlexChild
				rows = append(rows,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawCardHead(gtx, th, p, "采集的 AI 工具", "只读扫描，不修改任何工具的数据", func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.selectAllToolsBtn, "全选", roleQuiet, true)
								}),
								layout.Rigid(layout.Spacer{Width: 4}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.selectDetectedToolsBtn, "仅已检测", roleSecondary, true)
								}),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				)
				for i := 0; i < len(tools); i += 2 {
					t1 := tools[i]
					t2 := ""
					if i+1 < len(tools) {
						t2 = tools[i+1]
					}
					rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(4), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									st := statByID[t1]
									return drawToolChip(gtx, th, p, u.getBtn(s.toolChipBtns, t1), settingsToolName(t1), st.Detected, st.Count, enabledSet[t1])
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									if t2 == "" {
										return layout.Dimensions{}
									}
									st := statByID[t2]
									return drawToolChip(gtx, th, p, u.getBtn(s.toolChipBtns, t2), settingsToolName(t2), st.Detected, st.Count, enabledSet[t2])
								}),
							)
						})
					}))
				}
				rows = append(rows, layout.Rigid(layout.Spacer{Height: 6}.Layout))
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
				})
			})
		},
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "合并编排器会话", "T3 Code、Alma 包装的 Codex / Claude 会话合并为一条", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.dedupSwitchBtn, cfg.DedupEnabled)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "脱敏密钥与令牌", "索引和跨设备传输前替换 API Key、Token、Bearer 等敏感串", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.redactSwitchBtn, cfg.RedactSecrets)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						sub := fmt.Sprintf("%s · %d 条", formatByteSize(snap.DatabaseSizeBytes), snap.TotalSessionCount)
						return settingsRow(gtx, th, p, "本地 SQLite 索引", sub, true, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.openIndexDirBtn, "打开目录", roleQuiet, true)
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.rebuildIndexBtn, "重建索引", roleSecondary, true)
								}),
							)
						})
					}),
				)
			})
		},
		func(gtx layout.Context) layout.Dimensions {
			var kids []layout.FlexChild
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawCardHead(gtx, th, p, "自定义来源与排除路径", "", nil) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions { return drawMonoTextInput(gtx, th, p, &s.newCustomDirEd, "添加自定义会话目录绝对路径…") }),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawPillButton(gtx, th, p, &s.addCustomDirBtn, "添加目录", roleSecondary, true) }),
						)
					})
				}),
			)
			for _, src := range cfg.CustomSources {
				src := src
				kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSwitch(gtx, p, u.getBtn(s.customSourceToggleBtns, src.ID), src.Enabled) }),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions { return drawSingleLineMono(gtx, th, src.DirectoryPath, 11, font.Normal, p.TextSecondary) }),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return settingsSquareIconBtn(gtx, p, u.getBtn(s.customSourceRmBtns, src.ID), iconTrash) }),
						)
					})
				}))
			}
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions { return drawMonoTextInput(gtx, th, p, &s.newExclPathEd, "添加排除路径前缀…") }),
							layout.Rigid(layout.Spacer{Width: 8}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawPillButton(gtx, th, p, &s.addExclPathBtn, "添加排除", roleSecondary, true) }),
						)
					})
				}),
			)
			for _, prefix := range cfg.ExcludedPaths {
				prefix := prefix
				kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Bottom: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions { return drawSingleLineMono(gtx, th, prefix, 11, font.Normal, p.TextSecondary) }),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return settingsSquareIconBtn(gtx, p, u.getBtn(s.exclPathRmBtns, prefix), iconTrash) }),
						)
					})
				}))
			}
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
			})
		},
	}
}

// MARK: - Section 3: Sync & Network (preserves FlClash/proxy inbound hint & bind interface!)

func (u *uiWidgets) settingsSyncCards(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap hub.StatusSnapshot) []layout.Widget {
	s := &u.settings
	ifaces := app.NetworkInterfaces()

	if uiEditorSubmitted(gtx, &s.gwPortEd) {
		s.commitGatewayPort(app, cfg, true)
		cfg = app.Config()
	}
	if uiEditorSubmitted(gtx, &s.workerPortEd) {
		s.commitWorkerPort(app, cfg, true)
		cfg = app.Config()
	}
	_, _ = syncDigitsEditor(&s.gwPortEd, 5)
	_, _ = syncDigitsEditor(&s.workerPortEd, 5)

	if s.syncModeTriggerBtn.Clicked(gtx) {
		u.openDropdown(dropdownSyncMode)
	}
	if s.autoSyncTriggerBtn.Clicked(gtx) {
		u.openDropdown(dropdownAutoSync)
	}
	if s.allowLANBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.AllowLAN = !c.AllowLAN })
	}
	if s.relaySwitchBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.RelayRemoteSessions = !c.RelayRemoteSessions })
	}
	if s.manageDevicesBtn.Clicked(gtx) {
		u.setPage(pageDevices)
	}
	if s.refreshIfacesBtn.Clicked(gtx) {
		app.RefreshNetworkInterfaces()
		app.ShowToast("已刷新网卡列表")
	}
	if u.getBtn(s.ifaceBtns, "auto").Clicked(gtx) && cfg.BindInterface != "" {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.BindInterface = "" })
		app.ShowToast("已切换为自动监听全部网卡")
	}
	for _, info := range ifaces {
		info := info
		if u.getBtn(s.ifaceBtns, "iface:"+info.Name).Clicked(gtx) && !strings.EqualFold(cfg.BindInterface, info.Name) {
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.BindInterface = info.Name })
			app.ShowToast("已绑定网卡 " + info.Name)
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
				app.ShowErrorToast(fmt.Sprintf("FlClash 仍未放行 TCP %d", fresh.FlClashInbound.Port))
			}
		} else {
			app.ShowToast("已刷新网卡与入站状态")
		}
	}
	if s.saveHostBtn.Clicked(gtx) || uiEditorSubmitted(gtx, &s.hostOverrideEd) {
		val := strings.TrimSpace(s.hostOverrideEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.HostOverride = val })
		s.lastCfgHostOverride = val
		app.ShowToast("已保存配对地址覆盖")
	}

	return []layout.Widget{
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "同步模式", "增量镜像：远端会话缓存到本机；仅实时查询：检索时临时访问远端", false, func(gtx layout.Context) layout.Dimensions {
							return drawDropdownTrigger(gtx, th, p, &s.syncModeTriggerBtn, iconNone, settingsSyncModeLabel(cfg.SyncMode))
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "自动同步间隔", "", false, func(gtx layout.Context) layout.Dimensions {
							return drawDropdownTrigger(gtx, th, p, &s.autoSyncTriggerBtn, iconNone, settingsAutoSyncLabel(cfg.AutoSyncIntervalMinutes))
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "节点端口", "UDP 发现使用 +1 端口", false, func(gtx layout.Context) layout.Dimensions {
							return drawPortInput(gtx, th, p, &s.workerPortEd, strconv.Itoa(protocol.DefaultPort))
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "网关端口", "仅 127.0.0.1", false, func(gtx layout.Context) layout.Dimensions {
							return drawPortInput(gtx, th, p, &s.gwPortEd, strconv.Itoa(config.DefaultGatewayPort))
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "允许局域网 (RFC1918) 访问", "关闭时仅放行本机回环与 Tailscale 网段", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.allowLANBtn, cfg.AllowLAN)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "多主会话中继", "向其他主控转发已镜像的远端会话（按上一跳防回声）", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.relaySwitchBtn, cfg.RelayRemoteSessions)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "本机角色与已配对设备", "切换节点 / 主控 / 多主或管理配对请前往「设备」", false, func(gtx layout.Context) layout.Dimensions {
							return drawPillButton(gtx, th, p, &s.manageDevicesBtn, "打开设备 ›", roleSecondary, true)
						})
					}),
				)
			})
		},
		// Bind interface + FlClash proxy inbound detection card (preserved intact!)
		func(gtx layout.Context) layout.Dimensions {
			return u.settingsBindInterfaceCard(gtx, th, p, cfg, ifaces, snap)
		},
	}
}

func (u *uiWidgets) settingsBindInterfaceCard(gtx layout.Context, th *material.Theme, p Palette, cfg config.NodeConfig, ifaces []protocol.NetworkInterfaceInfo, snap hub.StatusSnapshot) layout.Dimensions {
	s := &u.settings
	trimmedBound := strings.TrimSpace(cfg.BindInterface)
	flClash := snap.FlClashInbound

	var rows []layout.FlexChild
	rows = append(rows,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawCardHead(gtx, th, p, "绑定网卡与 FlClash 入站检测", "", func(gtx layout.Context) layout.Dimensions {
				return drawIconPillButton(gtx, th, p, &s.refreshIfacesBtn, iconRefresh, "刷新网卡", roleQuiet, true)
			})
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				var optRows []layout.FlexChild
				optRows = append(optRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Bottom: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return u.settingsBindOptionRow(gtx, th, p, u.getBtn(s.ifaceBtns, "auto"), trimmedBound == "", "自动（全部网卡）", "优先 Tailscale", p.StatusNeutralFill, p.StatusNeutralText, "0.0.0.0")
					})
				}))
				for _, info := range ifaces {
					info := info
					bTxt, safe, check, isInfo := settingsInterfaceBadge(info)
					bg, fg := p.StatusNeutralFill, p.StatusNeutralText
					if safe {
						bg, fg = p.StatusSafeFill, p.StatusSafeText
					} else if check {
						bg, fg = p.StatusCheckFill, p.StatusCheckText
					} else if isInfo {
						bg, fg = p.StatusInfoFill, p.StatusInfoText
					}
					sel := trimmedBound != "" && strings.EqualFold(trimmedBound, info.Name)
					optRows = append(optRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Bottom: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return u.settingsBindOptionRow(gtx, th, p, u.getBtn(s.ifaceBtns, "iface:"+info.Name), sel, info.TitleLabel(), bTxt, bg, fg, info.IPv4)
						})
					}))
				}
				if flClash != nil && flClash.Detected {
					tailnet := condStr(strings.TrimSpace(flClash.TailnetID) != "", flClash.TailnetID, "default")
					if !flClash.TCPAllowed {
						msg := fmt.Sprintf("检测到当前 Tailscale 由 FlClash 用户态内核提供，账号「%s」尚未放行 TCP 端口 %d（已放行：%s）。请在 FlClash → Tailscale → %s → 入站端口 → TCP 填入 %d 并保存。", tailnet, flClash.Port, settingsFormatFlClashPorts(flClash.AllowedTCP), tailnet, flClash.Port)
						optRows = append(optRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawAssistBox(gtx, th, p, "check", iconAlert, "FlClash 入站端口未放行", msg, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawIconPillButton(gtx, th, p, &s.copyFlClashPortBtn, iconCopy, fmt.Sprintf("复制 %d", flClash.Port), roleSecondary, true)
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &s.recheckFlClashBtn, "重检", roleQuiet, true)
										}),
									)
								})
							})
						}))
					} else {
						optRows = append(optRows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawAssistBox(gtx, th, p, "safe", iconCheckCircle, "FlClash 入站已放行", fmt.Sprintf("账号「%s」已放行 TCP %d", tailnet, flClash.Port), nil)
							})
						}))
					}
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, optRows...)
			})
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return settingsRow(gtx, th, p, "配对地址覆盖（可选）", "留空自动检测 Tailscale 100.64.x.x", false, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						gtx.Constraints.Min.X = gtx.Dp(160)
						gtx.Constraints.Max.X = gtx.Dp(160)
						return drawMonoTextInput(gtx, th, p, &s.hostOverrideEd, "100.x.y.z")
					}),
					layout.Rigid(layout.Spacer{Width: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawPillButton(gtx, th, p, &s.saveHostBtn, "保存", roleSecondary, true) }),
				)
			})
		}),
	)
	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
	})
}

func (u *uiWidgets) settingsBindOptionRow(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, selected bool, title, badgeTxt string, badgeBg, badgeFg color.NRGBA, rightTxt string) layout.Dimensions {
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		bg, border := p.SurfaceBase, p.BorderSubtle
		if selected {
			bg, border = p.FillSecondary, p.BorderStrong
		} else if btn.Hovered() {
			bg = p.SurfaceCardHover
		}
		return drawSurfaceBoxStroke(gtx, bg, border, 0.5, 9, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawRadioDot(gtx, p, selected) }),
					layout.Rigid(layout.Spacer{Width: 10}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineLabel(gtx, th, title, 12.2, font.Medium, p.TextPrimary) }),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawBadgePill(gtx, th, p, badgeTxt, badgeBg, badgeFg) }),
					layout.Flexed(1, drawFlexSpacer),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSingleLineMono(gtx, th, rightTxt, 10.8, font.Normal, p.TextTertiary) }),
				)
			})
		})
	})
}

// MARK: - Section 4: Memory & Vault

func (u *uiWidgets) settingsMemoryCards(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig, snap MemorySnapshot) []layout.Widget {
	s := &u.settings
	u.asyncMu.Lock()
	if s.vaultBrowseHasPending {
		s.vaultBrowseHasPending = false
		picked := s.vaultBrowsePending
		s.vaultBrowsePending = ""
		u.asyncMu.Unlock()
		if picked != "" {
			s.vaultPathEd.SetText(picked)
			s.lastCfgVaultPath = picked
			go func(val string) {
				_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.VaultPath = val })
				_, _ = app.MemoryReindex()
				app.ShowToast("已更新 Vault 路径并刷新索引")
				u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
			}(picked)
		}
	} else {
		u.asyncMu.Unlock()
	}
	u.asyncMu.Lock()
	vaultBrowsing := s.vaultBrowsing
	u.asyncMu.Unlock()

	if s.vaultDetectBtn.Clicked(gtx) {
		infos := detectCandidateVaultInfos()
		detected := ""
		if len(infos) > 0 {
			detected = infos[0].Path
		}
		if detected != "" {
			s.vaultPathEd.SetText(detected)
			s.lastCfgVaultPath = detected
			go func(val string) {
				_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.VaultPath = val })
				_, _ = app.MemoryReindex()
				app.ShowToast("已定位 Vault 目录并刷新索引")
				u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
			}(detected)
		} else {
			app.ShowErrorToast("未找到默认 Vault 目录")
		}
	}
	if s.vaultBrowseBtn.Clicked(gtx) && !vaultBrowsing {
		initDir := strings.TrimSpace(s.vaultPathEd.Text())
		u.asyncMu.Lock()
		s.vaultBrowsing = true
		u.asyncMu.Unlock()
		go func() {
			chosen, ok := pickDirectoryDialog("选择 Vault", initDir)
			u.asyncMu.Lock()
			s.vaultBrowsing = false
			if ok && chosen != "" {
				s.vaultBrowsePending = chosen
				s.vaultBrowseHasPending = true
			}
			u.asyncMu.Unlock()
			u.requestInvalidate()
		}()
	}
	if s.saveVaultBtn.Clicked(gtx) || uiEditorSubmitted(gtx, &s.vaultPathEd) {
		val := strings.TrimSpace(s.vaultPathEd.Text())
		s.lastCfgVaultPath = val
		go func() {
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.VaultPath = val })
			_, _ = app.MemoryReindex()
			app.ShowToast("已更新 Vault 路径并刷新索引")
			u.mem.triggerRefresh(app, u.requestInvalidate, u.context.project, true)
		}()
	}
	if s.memRoleBtns[0].Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.DeviceRole = config.MemoryRolePrimary })
	}
	if s.memRoleBtns[1].Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.DeviceRole = config.MemoryRoleSecondary })
	}
	if s.saveDeviceIDBtn.Clicked(gtx) || uiEditorSubmitted(gtx, &s.deviceIDEd) {
		val := strings.TrimSpace(s.deviceIDEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.DeviceID = val })
		s.lastCfgDeviceID = val
		app.ShowToast("已保存设备 ID")
	}
	if s.hotMinusBtn.Clicked(gtx) {
		next := cfg.Memory.HotMaxLines - 5
		if next < 10 {
			next = 10
		}
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.HotMaxLines = next })
	}
	if s.hotPlusBtn.Clicked(gtx) {
		next := cfg.Memory.HotMaxLines + 5
		if next > 500 {
			next = 500
		}
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.HotMaxLines = next })
	}
	if s.autoIndexBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.AutoIndexOnLaunch = !c.Memory.AutoIndexOnLaunch })
	}

	roleIdx := 0
	if cfg.Memory.DeviceRole == config.MemoryRoleSecondary {
		roleIdx = 1
	}
	rolePtrs := []*widget.Clickable{&s.memRoleBtns[0], &s.memRoleBtns[1]}
	sub := condStr(snap.Status.VaultExists, fmt.Sprintf("%d 个词条 · %s", snap.Status.TotalNotes, condStr(snap.Status.Branch != "", "Git "+snap.Status.Branch, "未检测到 Git")), "未连接 Vault")

	return []layout.Widget{
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "LLM Wiki Vault", sub, false, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									gtx.Constraints.Min.X = gtx.Dp(210)
									gtx.Constraints.Max.X = gtx.Dp(210)
									return drawMonoTextInput(gtx, th, p, &s.vaultPathEd, "/path/to/Vault")
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.vaultDetectBtn, "自动探测", roleQuiet, true)
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.vaultBrowseBtn, condStr(vaultBrowsing, "选择中…", "更改…"), roleSecondary, true)
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.saveVaultBtn, "保存", roleSecondary, true)
								}),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "本机身份", "主力机负责每日与每周整理；辅助机只维护当日 daily", false, func(gtx layout.Context) layout.Dimensions {
							return drawCapsuleSegmented(gtx, th, p, rolePtrs, []string{"主力机", "辅助机"}, roleIdx, 28)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "设备 ID", "写入 daily 的 device_id", false, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									gtx.Constraints.Min.X = gtx.Dp(150)
									gtx.Constraints.Max.X = gtx.Dp(150)
									return drawMonoTextInput(gtx, th, p, &s.deviceIDEd, "mbp-m4pro")
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.saveDeviceIDBtn, "保存", roleSecondary, true)
								}),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "hot.md 行数上限", "超过上限时红线校验失败", false, func(gtx layout.Context) layout.Dimensions {
							return drawCompactStepper(gtx, th, p, &s.hotMinusBtn, &s.hotPlusBtn, maxInt(cfg.Memory.HotMaxLines, 50))
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "启动时自动刷新索引", "", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.autoIndexBtn, cfg.Memory.AutoIndexOnLaunch)
						})
					}),
				)
			})
		},
	}
}

// MARK: - Section 5: Distill Runner

func (u *uiWidgets) settingsRunnerCards(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig) []layout.Widget {
	s := &u.settings
	snap := u.mem.snapshot()
	catalogKey := cfg.Memory.CatalogCacheKey()
	if s.catalogRequestedKey != catalogKey && !snap.IsLoadingRunnerCatalog {
		s.catalogRequestedKey = catalogKey
		u.mem.refreshRunnerCatalog(app, u.requestInvalidate, false)
	}

	u.asyncMu.Lock()
	if s.skillBrowseHasPending {
		s.skillBrowseHasPending = false
		picked := s.skillBrowsePending
		s.skillBrowsePending = ""
		u.asyncMu.Unlock()
		if picked != "" {
			s.skillCustomEd.SetText(picked)
			s.lastCfgSkillCustom = picked
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.WikiSkillCustomPath = picked })
			go func() {
				u.mem.setWikiSkillStatus(app.MemoryWikiSkillStatus())
				u.requestInvalidate()
			}()
			app.ShowToast("已选择自定义 Skill 目录")
		}
	} else {
		u.asyncMu.Unlock()
	}
	u.asyncMu.Lock()
	skillBrowsing := s.skillBrowsing
	u.asyncMu.Unlock()

	presets := []string{config.MemoryRunnerClaude, config.MemoryRunnerCodex, config.MemoryRunnerAGY, config.MemoryRunnerCustom}
	labels := []string{"Claude Code", "Codex", "Antigravity (agy)", "自定义"}
	activeIdx := 0
	for i, pr := range presets {
		if s.runnerBtns[i].Clicked(gtx) {
			pr := pr
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.AgentRunnerPreset = pr })
			s.catalogRequestedKey = ""
		}
		if strings.EqualFold(cfg.Memory.AgentRunnerPreset, pr) {
			activeIdx = i
		}
	}
	transport := cfg.Memory.NormalizedTransport()
	transportIdx := 0
	if transport == config.MemoryTransportCLI {
		transportIdx = 1
	}
	if s.transportBtns[0].Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.AgentRunnerTransport = config.MemoryTransportACP })
		s.catalogRequestedKey = ""
	}
	if s.transportBtns[1].Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.AgentRunnerTransport = config.MemoryTransportCLI })
		s.catalogRequestedKey = ""
	}
	if s.modelSaveBtn.Clicked(gtx) || uiEditorSubmitted(gtx, &s.modelEd) {
		val := strings.TrimSpace(s.modelEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) {
			c.Memory.SetAgentModel(c.Memory.AgentRunnerPreset, val)
		})
		s.lastCfgModel = val
		if val == "" {
			app.ShowToast("已恢复默认模型")
		} else {
			app.ShowToast("已保存模型：" + val)
		}
	}
	if s.modelClearBtn.Clicked(gtx) {
		s.modelEd.SetText("")
		s.lastCfgModel = ""
		_ = app.UpdateConfig(func(c *config.NodeConfig) {
			c.Memory.SetAgentModel(c.Memory.AgentRunnerPreset, "")
		})
		app.ShowToast("已恢复默认模型")
	}
	if s.modelDropBtn.Clicked(gtx) {
		u.openDropdown(dropdownMemoryModel)
	}
	if s.modelRefreshBtn.Clicked(gtx) && !snap.IsLoadingRunnerCatalog {
		u.mem.refreshRunnerCatalog(app, u.requestInvalidate, true)
	}
	if s.thinkingDropBtn.Clicked(gtx) {
		u.openDropdown(dropdownMemoryThinking)
	}
	if s.saveCustomCmdBtn.Clicked(gtx) || uiEditorSubmitted(gtx, &s.customCmdEd) {
		val := strings.TrimSpace(s.customCmdEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.CustomRunnerCommand = val })
		s.lastCfgCustomCmd = val
		app.ShowToast("已保存自定义 CLI 执行命令")
	}
	if s.saveCustomACPBtn.Clicked(gtx) || uiEditorSubmitted(gtx, &s.customACPEd) {
		val := strings.TrimSpace(s.customACPEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.CustomACPCommand = val })
		s.lastCfgCustomACP = val
		s.catalogRequestedKey = ""
		app.ShowToast("已保存自定义 ACP 启动命令")
	}
	if s.testACPBtn.Clicked(gtx) && !snap.IsTestingACP {
		u.mem.testACPConnection(app, u.requestInvalidate)
	}
	if s.concMinusBtn.Clicked(gtx) {
		next := cfg.Memory.BatchConcurrency - 1
		if next < config.MinBatchConcurrency {
			next = config.MinBatchConcurrency
		}
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.BatchConcurrency = next })
	}
	if s.concPlusBtn.Clicked(gtx) {
		next := cfg.Memory.BatchConcurrency + 1
		if next > config.MaxBatchConcurrency {
			next = config.MaxBatchConcurrency
		}
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.BatchConcurrency = next })
	}
	if s.concDropBtn.Clicked(gtx) {
		u.openDropdown(dropdownMemoryConcurrency)
	}
	if s.scheduledDistillBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.ScheduledDistillEnabled = !c.Memory.ScheduledDistillEnabled })
	}
	if s.dailyMinusBtn.Clicked(gtx) {
		h, m := stepClockMinutes(cfg.Memory.DailyDistillHour, cfg.Memory.DailyDistillMinute, -15)
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.DailyDistillHour = h; c.Memory.DailyDistillMinute = m })
	}
	if s.dailyPlusBtn.Clicked(gtx) {
		h, m := stepClockMinutes(cfg.Memory.DailyDistillHour, cfg.Memory.DailyDistillMinute, 15)
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.DailyDistillHour = h; c.Memory.DailyDistillMinute = m })
	}
	if s.dailyApplyBtn.Clicked(gtx) || uiEditorSubmitted(gtx, &s.dailyTimeEd) {
		if h, m, ok := parseClockHHMM(s.dailyTimeEd.Text()); ok {
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.DailyDistillHour = h; c.Memory.DailyDistillMinute = m })
			app.ShowToast(fmt.Sprintf("已更新每日整理时间：%02d:%02d", h, m))
		} else {
			s.dailyTimeEd.SetText(fmt.Sprintf("%02d:%02d", cfg.Memory.DailyDistillHour, cfg.Memory.DailyDistillMinute))
			app.ShowErrorToast("请输入 HH:mm 格式时间（如 22:30）")
		}
	}
	if s.weeklyDayDropBtn.Clicked(gtx) {
		u.openDropdown(dropdownWeeklyWeekday)
	}
	if s.weeklyMinusBtn.Clicked(gtx) {
		h, m := stepClockMinutes(cfg.Memory.WeeklyDistillHour, cfg.Memory.WeeklyDistillMinute, -15)
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.WeeklyDistillHour = h; c.Memory.WeeklyDistillMinute = m })
	}
	if s.weeklyPlusBtn.Clicked(gtx) {
		h, m := stepClockMinutes(cfg.Memory.WeeklyDistillHour, cfg.Memory.WeeklyDistillMinute, 15)
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.WeeklyDistillHour = h; c.Memory.WeeklyDistillMinute = m })
	}
	if s.weeklyApplyBtn.Clicked(gtx) || uiEditorSubmitted(gtx, &s.weeklyTimeEd) {
		if h, m, ok := parseClockHHMM(s.weeklyTimeEd.Text()); ok {
			_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.WeeklyDistillHour = h; c.Memory.WeeklyDistillMinute = m })
			app.ShowToast(fmt.Sprintf("已更新每周升维时间：%02d:%02d", h, m))
		} else {
			s.weeklyTimeEd.SetText(fmt.Sprintf("%02d:%02d", cfg.Memory.WeeklyDistillHour, cfg.Memory.WeeklyDistillMinute))
			app.ShowErrorToast("请输入 HH:mm 格式时间（如 21:00）")
		}
	}
	if s.switchRoleBtn.Clicked(gtx) {
		u.openSettingsSection(setSecMemory)
	}
	if s.autoCommitBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.AutoCommitOnPass = !c.Memory.AutoCommitOnPass })
	}
	if s.autoPushBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.AutoPushOnCommit = !c.Memory.AutoPushOnCommit })
	}

	skillSt := snap.WikiSkill
	u.asyncMu.Lock()
	skillBusy := s.wikiSkillBusy
	u.asyncMu.Unlock()

	persistSkillFields := func() {
		src := strings.TrimSpace(s.skillSourceEd.Text())
		name := strings.TrimSpace(s.skillNameEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) {
			c.Memory.WikiSkillSource = src
			c.Memory.WikiSkillName = name
		})
		s.lastCfgSkillSource = src
		s.lastCfgSkillName = name
	}
	if s.skillPickDropBtn.Clicked(gtx) {
		u.openDropdown(dropdownWikiSkillPick)
	}
	if s.skillScanBtn.Clicked(gtx) && !skillBusy {
		persistSkillFields()
		src := strings.TrimSpace(s.skillSourceEd.Text())
		if src == "" {
			src = config.DefaultWikiSkillSource
		}
		u.asyncMu.Lock()
		s.wikiSkillBusy = true
		u.asyncMu.Unlock()
		go func(target string) {
			defer func() {
				u.asyncMu.Lock()
				s.wikiSkillBusy = false
				u.asyncMu.Unlock()
				u.requestInvalidate()
			}()
			list, err := app.MemoryDiscoverRepoSkills(target)
			if err != nil {
				msg := "扫描仓库失败：" + err.Error()
				u.mem.setWikiSkillError(msg)
				app.ShowErrorToast(msg)
				return
			}
			u.mem.setWikiSkillError("")
			u.mem.setDiscoveredSkills(list)
			if len(list) == 0 {
				app.ShowToast("未在仓库中发现 SKILL.md")
			} else {
				app.ShowToast(fmt.Sprintf("扫描完成 · 发现 %d 个 Skill", len(list)))
			}
		}(src)
	}
	if s.skillSyncBtn.Clicked(gtx) && !skillBusy {
		persistSkillFields()
		u.asyncMu.Lock()
		s.wikiSkillBusy = true
		u.asyncMu.Unlock()
		go func() {
			defer func() {
				u.asyncMu.Lock()
				s.wikiSkillBusy = false
				u.asyncMu.Unlock()
				u.requestInvalidate()
			}()
			synced, err := app.MemorySyncWikiSkill()
			if err != nil {
				msg := "同步 Skill 失败：" + err.Error()
				u.mem.setWikiSkillError(msg)
				app.ShowErrorToast(msg)
				return
			}
			_ = app.UpdateConfig(func(c *config.NodeConfig) {
				if c.Memory.WikiSkillName != synced.Name {
					c.Memory.WikiSkillName = synced.Name
				}
			})
			u.mem.setWikiSkillStatus(app.MemoryWikiSkillStatus())
			app.ShowToast("已同步 Wiki Skill「" + synced.Name + "」到 Vault")
		}()
	}
	if s.skillCustomApply.Clicked(gtx) || uiEditorSubmitted(gtx, &s.skillCustomEd) {
		val := strings.TrimSpace(s.skillCustomEd.Text())
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.WikiSkillCustomPath = val })
		s.lastCfgSkillCustom = val
		go func() {
			u.mem.setWikiSkillStatus(app.MemoryWikiSkillStatus())
			u.requestInvalidate()
		}()
		app.ShowToast("已保存自定义 Skill 路径")
	}
	if s.skillCustomClear.Clicked(gtx) {
		s.skillCustomEd.SetText("")
		s.lastCfgSkillCustom = ""
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.Memory.WikiSkillCustomPath = "" })
		go func() {
			u.mem.setWikiSkillStatus(app.MemoryWikiSkillStatus())
			u.requestInvalidate()
		}()
	}
	if s.skillCustomImport.Clicked(gtx) && !skillBusy {
		val := strings.TrimSpace(s.skillCustomEd.Text())
		if val == "" {
			app.ShowErrorToast("请先填写本地 SKILL.md 或目录路径")
		} else {
			u.asyncMu.Lock()
			s.wikiSkillBusy = true
			u.asyncMu.Unlock()
			go func(p string) {
				defer func() {
					u.asyncMu.Lock()
					s.wikiSkillBusy = false
					u.asyncMu.Unlock()
					u.requestInvalidate()
				}()
				imported, err := app.MemoryImportCustomWikiSkill(p, "")
				if err != nil {
					msg := "导入 Skill 失败：" + err.Error()
					u.mem.setWikiSkillError(msg)
					app.ShowErrorToast(msg)
					return
				}
				_ = app.UpdateConfig(func(c *config.NodeConfig) {
					c.Memory.WikiSkillCustomPath = ""
					c.Memory.WikiSkillName = imported.Name
				})
				u.mem.setWikiSkillStatus(app.MemoryWikiSkillStatus())
				app.ShowToast("已导入自定义 Skill「" + imported.Name + "」到 Vault")
			}(val)
		}
	}
	if s.skillBrowseBtn.Clicked(gtx) && !skillBrowsing {
		initDir := strings.TrimSpace(s.skillCustomEd.Text())
		u.asyncMu.Lock()
		s.skillBrowsing = true
		u.asyncMu.Unlock()
		go func() {
			chosen, ok := pickDirectoryDialog("选择本地 Wiki Skill 目录", initDir)
			u.asyncMu.Lock()
			s.skillBrowsing = false
			if ok && chosen != "" {
				s.skillBrowsePending = chosen
				s.skillBrowseHasPending = true
			}
			u.asyncMu.Unlock()
			u.requestInvalidate()
		}()
	}
	if s.skillOpenBtn.Clicked(gtx) && skillSt.ActiveSkill != nil {
		_ = openOSPath(skillSt.ActiveSkill.AbsolutePath)
	}
	rPtrs := []*widget.Clickable{&s.runnerBtns[0], &s.runnerBtns[1], &s.runnerBtns[2], &s.runnerBtns[3]}
	tPtrs := []*widget.Clickable{&s.transportBtns[0], &s.transportBtns[1]}
	curModel := cfg.Memory.AgentModel(cfg.Memory.AgentRunnerPreset)
	thinkingLbl := settingsThinkingLabel(cfg.Memory, snap)
	modelSub := "留空使用执行器默认模型，按执行器分别记忆"
	if snap.RunnerCatalog != nil && snap.RunnerCatalog.SourceLabel != "" {
		modelSub = fmt.Sprintf("发现来源：%s · %d 个模型", snap.RunnerCatalog.SourceLabel, len(snap.RunnerCatalog.Models))
	}

	return []layout.Widget{
		func(gtx layout.Context) layout.Dimensions {
			var kids []layout.FlexChild
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawCardHead(gtx, th, p, "执行器与定时整理", "", nil)
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "执行器", 12.8, font.Medium, p.TextPrimary)
							}),
							layout.Rigid(layout.Spacer{Height: 2}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "复用本机已登录的 CLI，PrismKit 不内置任何模型 API", 11.2, font.Normal, p.TextTertiary)
							}),
							layout.Rigid(layout.Spacer{Height: 10}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawCapsuleSegmented(gtx, th, p, rPtrs, labels, activeIdx, 28)
							}),
						)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return settingsRow(gtx, th, p, "接入协议", "支持 CLI 与 ACP (Agent Client Protocol) 协议接入本机 Agent，零内置 API 费用", false, func(gtx layout.Context) layout.Dimensions {
						return drawCapsuleSegmented(gtx, th, p, tPtrs, []string{"ACP", "CLI"}, transportIdx, 28)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return settingsRow(gtx, th, p, "模型", modelSub, false, func(gtx layout.Context) layout.Dimensions {
						mk := []layout.FlexChild{
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								gtx.Constraints.Min.X = gtx.Dp(170)
								gtx.Constraints.Max.X = gtx.Dp(170)
								return drawMonoTextInput(gtx, th, p, &s.modelEd, "默认（跟随执行器）")
							}),
							layout.Rigid(layout.Spacer{Width: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawPillButton(gtx, th, p, &s.modelSaveBtn, "应用", roleSecondary, true)
							}),
						}
						if curModel != "" || strings.TrimSpace(s.modelEd.Text()) != "" {
							mk = append(mk,
								layout.Rigid(layout.Spacer{Width: 4}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &s.modelClearBtn, "清除", roleQuiet, true)
								}),
							)
						}
						if snap.RunnerCatalog != nil && len(snap.RunnerCatalog.Models) > 0 {
							mk = append(mk,
								layout.Rigid(layout.Spacer{Width: 5}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawDropdownTrigger(gtx, th, p, &s.modelDropBtn, iconNone, "选择")
								}),
							)
						}
						mk = append(mk,
							layout.Rigid(layout.Spacer{Width: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawIconPillButton(gtx, th, p, &s.modelRefreshBtn, iconRefresh, condStr(snap.IsLoadingRunnerCatalog, "刷新中…", "刷新"), roleQuiet, true)
							}),
						)
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx, mk...)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return settingsRow(gtx, th, p, "思考等级", "按当前执行器分别记忆推理深度", false, func(gtx layout.Context) layout.Dimensions {
						return drawDropdownTrigger(gtx, th, p, &s.thinkingDropBtn, iconNone, thinkingLbl)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(11), Bottom: unit.Dp(11)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "实际命令预览", 11.2, font.Medium, p.TextSecondary)
							}),
							layout.Rigid(layout.Spacer{Height: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(7), Bottom: unit.Dp(7)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineMono(gtx, th, memoryRunnerCommandPreview(cfg.Memory), 11.2, font.Normal, p.TextPrimary)
									})
								})
							}),
						)
					})
				}),
			)
			if cfg.Memory.AgentRunnerPreset == config.MemoryRunnerCustom {
				if transport == config.MemoryTransportACP {
					kids = append(kids,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return settingsRow(gtx, th, p, "自定义 ACP 启动命令", "支持 {vault_path}、{model}、{thinking_level} 占位符", false, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.X = gtx.Dp(260)
										gtx.Constraints.Max.X = gtx.Dp(260)
										return drawMonoTextInput(gtx, th, p, &s.customACPEd, "my-agent-acp --cwd {vault_path}")
									}),
									layout.Rigid(layout.Spacer{Width: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawPillButton(gtx, th, p, &s.saveCustomACPBtn, "保存", roleSecondary, true) }),
								)
							})
						}),
					)
				} else {
					kids = append(kids,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return settingsRow(gtx, th, p, "自定义命令模板", "支持 {prompt_file}、{vault_path}、{model}、{thinking_level} 占位符", false, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.X = gtx.Dp(260)
										gtx.Constraints.Max.X = gtx.Dp(260)
										return drawMonoTextInput(gtx, th, p, &s.customCmdEd, "my-agent --prompt {prompt_file}")
									}),
									layout.Rigid(layout.Spacer{Width: 6}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawPillButton(gtx, th, p, &s.saveCustomCmdBtn, "保存", roleSecondary, true) }),
								)
							})
						}),
					)
				}
			}
			if transport == config.MemoryTransportACP {
				acpSub := "验证本地 Agent 是否响应 ACP initialize 握手"
				acpBadge := ""
				acpBg, acpFg := p.StatusNeutralFill, p.StatusNeutralText
				if res := snap.ACPTestResult; res != nil {
					if res.OK {
						name := strings.TrimSpace(res.AgentName)
						if res.AgentVersion != "" {
							name = strings.TrimSpace(name + " " + res.AgentVersion)
						}
						if name == "" {
							name = "已连接"
						}
						if res.ProtocolVersion > 0 {
							acpBadge = fmt.Sprintf("%s · v%d", name, res.ProtocolVersion)
						} else {
							acpBadge = name
						}
						acpBg, acpFg = p.StatusSafeFill, p.StatusSafeText
						if res.Summary != "" {
							acpSub = res.Summary
						}
					} else {
						acpBadge = "连接失败"
						acpBg, acpFg = p.StatusDangerFill, p.StatusDangerText
						if res.Error != "" {
							acpSub = res.Error
						}
					}
				}
				kids = append(kids,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "ACP 握手测试", acpSub, false, func(gtx layout.Context) layout.Dimensions {
							tk := []layout.FlexChild{}
							if acpBadge != "" {
								tk = append(tk,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawBadgePill(gtx, th, p, acpBadge, acpBg, acpFg)
									}),
									layout.Rigid(layout.Spacer{Width: 8}.Layout),
								)
							}
							tk = append(tk, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawPillButton(gtx, th, p, &s.testACPBtn, condStr(snap.IsTestingACP, "测试中…", "测试 ACP 连接"), roleSecondary, true)
							}))
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx, tk...)
						})
					}),
				)
			}
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return settingsRow(gtx, th, p, "批量并发线程数", "多日/多周补齐时使用独立 Git Worktree 并行处理（默认 4，1 为串行）", false, func(gtx layout.Context) layout.Dimensions {
						conc := cfg.Memory.BatchConcurrency
						if conc < config.MinBatchConcurrency {
							conc = config.DefaultBatchConcurrency
						}
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawCompactStepper(gtx, th, p, &s.concMinusBtn, &s.concPlusBtn, conc)
							}),
							layout.Rigid(layout.Spacer{Width: 6}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawDropdownTrigger(gtx, th, p, &s.concDropBtn, iconNone, fmt.Sprintf("%d 并发", conc))
							}),
						)
					})
				}),
			)
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return settingsRow(gtx, th, p, "定时整理", memoryScheduleSettingsSubtitle(cfg.Memory), false, func(gtx layout.Context) layout.Dimensions {
						return drawSwitch(gtx, p, &s.scheduledDistillBtn, cfg.Memory.ScheduledDistillEnabled)
					})
				}),
			)
			if cfg.Memory.ScheduledDistillEnabled {
				clockControl := func(minusBtn, plusBtn, applyBtn *widget.Clickable, ed *widget.Editor, hint string) layout.Widget {
					return func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawPillButton(gtx, th, p, minusBtn, "−", roleSecondary, true) }),
							layout.Rigid(layout.Spacer{Width: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								gtx.Constraints.Min.X = gtx.Dp(68)
								gtx.Constraints.Max.X = gtx.Dp(68)
								return drawMonoTextInput(gtx, th, p, ed, hint)
							}),
							layout.Rigid(layout.Spacer{Width: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawPillButton(gtx, th, p, plusBtn, "+", roleSecondary, true) }),
							layout.Rigid(layout.Spacer{Width: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawPillButton(gtx, th, p, applyBtn, "应用", roleQuiet, true) }),
						)
					}
				}
				kids = append(kids,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "每日整理时间", "到达设定时间后 5 分钟窗口内触发一次", false, clockControl(&s.dailyMinusBtn, &s.dailyPlusBtn, &s.dailyApplyBtn, &s.dailyTimeEd, "22:30"))
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "每周升维时间", "选择执行星期与时间", false, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawDropdownTrigger(gtx, th, p, &s.weeklyDayDropBtn, iconCalendar, memoryWeekdayLabel(cfg.Memory.WeeklyDistillWeekday))
								}),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Rigid(clockControl(&s.weeklyMinusBtn, &s.weeklyPlusBtn, &s.weeklyApplyBtn, &s.weeklyTimeEd, "21:00")),
							)
						})
					}),
				)
				if cfg.Memory.DeviceRole != config.MemoryRolePrimary {
					kids = append(kids,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(12), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, "当前为辅助机身份，定时整理仅在主力机运行", 11.4, font.Normal, p.StatusCheckText)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &s.switchRoleBtn, "切换身份 ›", roleQuiet, true)
										}),
									)
								})
							})
						}),
					)
				}
			}
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return settingsRow(gtx, th, p, "整理后自动提交", "红线通过后自动提交；关闭时停在「审阅并提交」等待确认", false, func(gtx layout.Context) layout.Dimensions {
						return drawSwitch(gtx, p, &s.autoCommitBtn, cfg.Memory.AutoCommitOnPass)
					})
				}),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return settingsRow(gtx, th, p, "提交后推送到远端", "", false, func(gtx layout.Context) layout.Dimensions {
						return drawSwitch(gtx, p, &s.autoPushBtn, cfg.Memory.AutoPushOnCommit)
					})
				}),
			)
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
			})
		},
		// Card 2: Project-scoped Wiki Skill
		func(gtx layout.Context) layout.Dimensions {
			activeTitle := "未启用项目 Skill"
			activeSub := "整理时将回退到 Vault 根目录 AGENTS.md"
			badgeTxt := "未同步"
			badgeBg := p.StatusCheckFill
			badgeFg := p.StatusCheckText
			if !skillSt.VaultConfigured {
				badgeTxt = "未配置 Vault"
			}
			if skillSt.ActiveSkill != nil {
				activeTitle = skillSt.ActiveSkill.Name
				activeSub = skillSt.ActiveSkill.RelativePath
				badgeBg = p.StatusSafeFill
				badgeFg = p.StatusSafeText
				if skillSt.ActiveSkill.IsCustom {
					badgeTxt = "自定义"
				} else {
					badgeTxt = "已同步"
				}
			}
			syncLabel := "同步到 Vault"
			if skillBusy {
				syncLabel = "同步中…"
			}
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				var skillKids []layout.FlexChild
				skillKids = append(skillKids,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawCardHead(gtx, th, p, "Wiki 整理 Skill（Vault 项目级）", "同步到当前 Vault 的 .agents/skills/，不会写入全局 Skill 目录", nil)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, activeTitle, activeSub, skillSt.ActiveSkill != nil, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, badgeTxt, badgeBg, badgeFg)
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									if skillSt.ActiveSkill == nil {
										return layout.Dimensions{}
									}
									return drawPillButton(gtx, th, p, &s.skillOpenBtn, "打开", roleQuiet, true)
								}),
							)
						})
					}),
				)
				if skillSt.ErrorMessage != "" {
					errMsg := skillSt.ErrorMessage
					skillKids = append(skillKids,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSurfaceBoxStroke(gtx, p.StatusDangerFill, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Start}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Top: unit.Dp(1), Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawVecIcon(gtx, iconWarning, 13, p.StatusDangerText)
											})
										}),
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawBodyLabel(gtx, th, errMsg, 11.4, font.Normal, p.StatusDangerText, 1.35, 0)
										}),
									)
								})
							})
						}),
					)
				}
				skillKids = append(skillKids,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, "Skill 仓库来源", 11.2, font.Medium, p.TextSecondary)
								}),
								layout.Rigid(layout.Spacer{Height: 5}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawMonoTextInput(gtx, th, p, &s.skillSourceEd, config.DefaultWikiSkillSource)
								}),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, "Skill 名称", 11.2, font.Medium, p.TextSecondary)
								}),
								layout.Rigid(layout.Spacer{Height: 5}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawMonoTextInput(gtx, th, p, &s.skillNameEd, "留空则自动选择")
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											if len(wikiSkillNames(snap)) == 0 {
												return layout.Dimensions{}
											}
											return drawDropdownTrigger(gtx, th, p, &s.skillPickDropBtn, iconNone, "选择")
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &s.skillScanBtn, "扫描仓库", roleSecondary, true)
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &s.skillSyncBtn, syncLabel, rolePrimary, true)
										}),
									)
								}),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, "自定义本地 Wiki Skill", 11.2, font.Medium, p.TextSecondary)
								}),
								layout.Rigid(layout.Spacer{Height: 5}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawMonoTextInput(gtx, th, p, &s.skillCustomEd, "输入本地 SKILL.md 或目录路径")
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &s.skillBrowseBtn, condStr(skillBrowsing, "选择中…", "选择…"), roleSecondary, true)
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawPillButton(gtx, th, p, &s.skillCustomApply, "应用", roleSecondary, true)
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											if strings.TrimSpace(cfg.Memory.WikiSkillCustomPath) == "" && strings.TrimSpace(s.skillCustomEd.Text()) == "" {
												return layout.Dimensions{}
											}
											return drawPillButton(gtx, th, p, &s.skillCustomClear, "清除", roleQuiet, true)
										}),
										layout.Rigid(layout.Spacer{Width: 6}.Layout),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											if strings.TrimSpace(s.skillCustomEd.Text()) == "" {
												return layout.Dimensions{}
											}
											return drawPillButton(gtx, th, p, &s.skillCustomImport, "导入", roleSecondary, true)
										}),
									)
								}),
							)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "PrismKit 不内置具体编译 SOP；整理时会自动注入当前启用的项目 Skill。", 10.8, font.Normal, p.TextTertiary)
							})
						})
					}),
				)
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, skillKids...)
			})
		},
	}
}

func settingsThinkingLabel(cfg config.MemoryConfig, snap MemorySnapshot) string {
	cur := cfg.AgentThinkingLevel(cfg.AgentRunnerPreset)
	if cur == "" {
		return "默认（自动）"
	}
	for _, opt := range snap.ActiveThinkingOptions {
		if strings.EqualFold(opt.ID, cur) && strings.TrimSpace(opt.Title) != "" {
			return opt.Title
		}
	}
	return cur
}

func wikiSkillNames(snap MemorySnapshot) []string {
	seen := make(map[string]bool)
	var out []string
	for _, it := range snap.WikiSkill.VaultSkills {
		if it.Name != "" && !seen[it.Name] {
			seen[it.Name] = true
			out = append(out, it.Name)
		}
	}
	for _, it := range snap.DiscoveredSkills {
		if it.Name != "" && !seen[it.Name] {
			seen[it.Name] = true
			out = append(out, it.Name)
		}
	}
	return out
}

// MARK: - Section 6: Reading & Export

func (u *uiWidgets) settingsReadingCards(gtx layout.Context, th *material.Theme, p Palette, app UIController, cfg config.NodeConfig) []layout.Widget {
	s := &u.settings
	rPtrs := []*widget.Clickable{&s.renderMdBtns[0], &s.renderMdBtns[1]}
	rIdx := 0
	if !cfg.DefaultRenderMarkdown {
		rIdx = 1
	}
	if s.renderMdBtns[0].Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.DefaultRenderMarkdown = true })
	}
	if s.renderMdBtns[1].Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.DefaultRenderMarkdown = false })
	}
	ePtrs := []*widget.Clickable{&s.toolExpandBtns[0], &s.toolExpandBtns[1]}
	eIdx := 0
	if cfg.DefaultExpandToolSummary {
		eIdx = 1
	}
	if s.toolExpandBtns[0].Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.DefaultExpandToolSummary = false })
	}
	if s.toolExpandBtns[1].Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.DefaultExpandToolSummary = true })
	}
	if s.handoffTriggerBtn.Clicked(gtx) {
		u.openDropdown(dropdownHandoffTurns)
	}
	if s.exportMetaBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.ExportIncludeMetadataHeader = !c.ExportIncludeMetadataHeader })
	}
	if s.exportToolBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.ExportIncludeToolSummary = !c.ExportIncludeToolSummary })
	}

	return []layout.Widget{
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "默认渲染 Markdown", "关闭则显示原文", false, func(gtx layout.Context) layout.Dimensions {
							return drawCapsuleSegmented(gtx, th, p, rPtrs, []string{"Markdown", "原文"}, rIdx, 28)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "默认展开工具调用", "", false, func(gtx layout.Context) layout.Dimensions {
							return drawCapsuleSegmented(gtx, th, p, ePtrs, []string{"折叠", "展开"}, eIdx, 28)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "接力 Prompt 默认轮数", "「接力」菜单的默认范围", false, func(gtx layout.Context) layout.Dimensions {
							return drawDropdownTrigger(gtx, th, p, &s.handoffTriggerBtn, iconNone, settingsHandoffLabel(cfg.HandoffDefaultTurns))
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "导出 Markdown 包含元数据头", "", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.exportMetaBtn, cfg.ExportIncludeMetadataHeader)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return settingsRow(gtx, th, p, "Markdown 导出包含工具摘要", "", false, func(gtx layout.Context) layout.Dimensions {
							return drawSwitch(gtx, p, &s.exportToolBtn, cfg.ExportIncludeToolSummary)
						})
					}),
				)
			})
		},
	}
}
