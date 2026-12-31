// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"strings"
	"sync"

	"gioui.org/font"
	"gioui.org/layout"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

type devicesViewState struct {
	list widget.List

	pairNewBtn         widget.Clickable
	syncAllBtn         widget.Clickable
	openNetSettingsBtn widget.Clickable
	roleBtns           [3]widget.Clickable // node, master, multi_master
	relaySwitchBtn     widget.Clickable

	workerGenPairBtn      widget.Clickable
	workerCopyURIBtn      widget.Clickable
	workerPairErr         string
	workerPairErrCloseBtn widget.Clickable

	discoverySwitchBtn  widget.Clickable
	discoveryRescanBtn  widget.Clickable
	discoveryPairBtns   map[string]*widget.Clickable
	nodeSyncBtns        map[string]*widget.Clickable
	nodeToggleBtns      map[string]*widget.Clickable
	nodeUnpairBtns      map[string]*widget.Clickable

	mu sync.Mutex
}

func (d *devicesViewState) init() {
	d.list.Axis = layout.Vertical
	d.discoveryPairBtns = make(map[string]*widget.Clickable)
	d.nodeSyncBtns = make(map[string]*widget.Clickable)
	d.nodeToggleBtns = make(map[string]*widget.Clickable)
	d.nodeUnpairBtns = make(map[string]*widget.Clickable)
}

func filterDigitsMax(raw string, maxLen int) string {
	var b strings.Builder
	b.Grow(len(raw))
	for _, r := range raw {
		if r >= '0' && r <= '9' {
			b.WriteRune(r)
			if maxLen > 0 && b.Len() >= maxLen {
				break
			}
		}
	}
	return b.String()
}

func syncDigitsEditor(ed *widget.Editor, maxLen int) (string, bool) {
	raw := ed.Text()
	clean := filterDigitsMax(raw, maxLen)
	if clean != raw {
		ed.SetText(clean)
		return clean, true
	}
	return clean, false
}

func (u *uiWidgets) layoutDevices(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	if u.pendingDevHealth {
		u.pendingDevHealth = false
		go app.CheckNodesHealthIfStale(10000, true)
	}
	d := &u.devices
	cfg := app.Config()
	id := app.Identity()
	snap := app.HubStatus()
	pairedNodes := app.PairedNodes()
	nodeStates := app.NodeStates()
	countsByNode := app.CountsByNode()
	discScanning := app.IsDiscoveryScanning()
	discoveredAll := app.DiscoveredNodes()
	syncing := app.IsSyncing()
	isWorker := cfg.RoleMode == config.RoleNode || cfg.RoleMode == config.RoleMultiMaster
	pairCode, pairURI, pairRem, _ := app.PairingSnapshot()

	// Header actions
	if d.pairNewBtn.Clicked(gtx) {
		u.openPairingSheet(nil)
	}
	if d.syncAllBtn.Clicked(gtx) && !syncing {
		u.triggerSyncAll(app)
	}
	if d.openNetSettingsBtn.Clicked(gtx) {
		u.openSettingsSection(setSecSync)
	}

	// 3-way local role selector
	roles := [3]struct {
		id    string
		title string
		sub   string
	}{
		{config.RoleNode, "节点", "只被主控拉取；不汇聚、不开本地网关"},
		{config.RoleMaster, "主控", "汇聚所有节点的会话，提供本地检索网关"},
		{config.RoleMultiMaster, "多主", "既被拉取也主动拉取，适合主力机互备"},
	}
	for i, r := range roles {
		if d.roleBtns[i].Clicked(gtx) && cfg.RoleMode != r.id {
			rid, rtitle := r.id, r.title
			go func() {
				if err := app.SetRoleMode(rid); err != nil {
					app.ShowErrorToast("切换角色失败: " + err.Error())
				} else {
					app.ShowToast(fmt.Sprintf("本机角色已切换为「%s」", rtitle))
				}
				u.requestInvalidate()
			}()
		}
	}
	if d.relaySwitchBtn.Clicked(gtx) {
		_ = app.UpdateConfig(func(c *config.NodeConfig) { c.RelayRemoteSessions = !c.RelayRemoteSessions })
	}

	// Worker pairing ticket strip
	if d.workerGenPairBtn.Clicked(gtx) {
		if c, _, err := app.GeneratePairingTicket(); err != nil {
			d.workerPairErr = err.Error()
		} else {
			d.workerPairErr = ""
			app.ShowToast("已生成一次性配对码 " + c)
		}
	}
	if d.workerCopyURIBtn.Clicked(gtx) && pairURI != "" {
		u.copyText(gtx, app, pairURI, "已复制配对 URI")
	}
	if d.workerPairErrCloseBtn.Clicked(gtx) {
		d.workerPairErr = ""
	}

	// Paired node actions
	for _, n := range pairedNodes {
		n := n
		if u.getBtn(d.nodeSyncBtns, n.NodeID).Clicked(gtx) && n.Enabled && !nodeStates[n.NodeID].Syncing {
			go func() {
				app.ShowToast("正在同步 " + n.NodeName + "…")
				cnt, err := app.SyncNode(n.NodeID)
				if err != nil {
					app.ShowErrorToast(n.NodeName + " 同步失败: " + err.Error())
				} else {
					app.ShowToast(fmt.Sprintf("%s 同步完成 · 更新 %d 条", n.NodeName, cnt))
				}
				u.requestInvalidate()
			}()
		}
		if u.getBtn(d.nodeToggleBtns, n.NodeID).Clicked(gtx) {
			_ = app.ToggleNodeEnabled(n.NodeID, !n.Enabled)
		}
		if u.getBtn(d.nodeUnpairBtns, n.NodeID).Clicked(gtx) {
			if err := app.UnpairNode(n.NodeID); err != nil {
				app.ShowErrorToast("解除关联失败: " + err.Error())
			} else {
				app.ShowToast("已解除关联: " + n.NodeName)
			}
		}
	}

	// Opt-in discovery switch
	if d.discoveryRescanBtn.Clicked(gtx) && discScanning {
		app.TriggerDiscoveryRescan()
	}
	if d.discoverySwitchBtn.Clicked(gtx) {
		next := !discScanning
		go func() {
			if err := app.SetDiscoveryScanning(next); err != nil {
				app.ShowErrorToast("切换扫描失败: " + err.Error())
			}
			u.requestInvalidate()
		}()
	}

	pairedByID := make(map[string]bool, len(pairedNodes))
	pairedByHost := make(map[string]bool, len(pairedNodes))
	for _, n := range pairedNodes {
		if n.NodeID != "" {
			pairedByID[n.NodeID] = true
		}
		if n.HostPort != "" {
			pairedByHost[strings.ToLower(strings.TrimSpace(n.HostPort))] = true
		}
	}
	var nearby []protocol.DiscoveredNode
	for _, nd := range discoveredAll {
		if (nd.NodeID != "" && pairedByID[nd.NodeID]) || (nd.HostPort != "" && pairedByHost[strings.ToLower(strings.TrimSpace(nd.HostPort))]) {
			continue
		}
		nearby = append(nearby, nd)
	}

	var sections []layout.Widget
	// Offline banner if any paired enabled node is confirmed offline (exclude checking nodes)
	offline := 0
	for _, n := range pairedNodes {
		if n.Enabled {
			st := nodeStates[n.NodeID]
			if st.LastCheckedMs > 0 && !st.Online {
				offline++
			}
		}
	}
	if offline > 0 {
		sections = append(sections, func(gtx layout.Context) layout.Dimensions {
			return drawBannerBox(gtx, th, p, "check", iconAlert,
				fmt.Sprintf("%d 台已配对设备离线", offline),
				"来自离线设备的会话显示为本地缓存，恢复连接后自动增量同步。", nil)
		})
	}

	// Card 1: Local Role (3-way radio cards) + Relay + Ports/Interface jump + Worker pairing strip
	sections = append(sections, func(gtx layout.Context) layout.Dimensions {
		selfName := condStr(strings.TrimSpace(cfg.NodeName) != "", cfg.NodeName, id.NodeName)
		fpShort := uiFormatGroupedFP(id.NodeID)
		if fpShort == "" {
			fpShort = "—"
		}
		wPort := snap.WorkerPort
		if wPort <= 0 {
			wPort = cfg.Port
		}
		gwPort := snap.GatewayPort
		if gwPort <= 0 {
			gwPort = cfg.GatewayPort
		}
		bindStr := condStr(strings.TrimSpace(cfg.BindInterface) != "", cfg.BindInterface, "自动（全部网卡）")

		kids := []layout.FlexChild{
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawCardHead(gtx, th, p, "本机角色", fmt.Sprintf("%s · 指纹 %s", selfName, fpShort), nil)
			}),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return drawRadioCard(gtx, th, p, &d.roleBtns[0], cfg.RoleMode == roles[0].id, roles[0].title, roles[0].sub)
						}),
						layout.Rigid(layout.Spacer{Width: 8}.Layout),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return drawRadioCard(gtx, th, p, &d.roleBtns[1], cfg.RoleMode == roles[1].id, roles[1].title, roles[1].sub)
						}),
						layout.Rigid(layout.Spacer{Width: 8}.Layout),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return drawRadioCard(gtx, th, p, &d.roleBtns[2], cfg.RoleMode == roles[2].id, roles[2].title, roles[2].sub)
						}),
					)
				})
			}),
		}
		if cfg.RoleMode == config.RoleMultiMaster {
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return settingsRow(gtx, th, p, "转发远端会话", "把从其他设备收到的会话再提供给对端；按上一跳过滤，不会回声", false, func(gtx layout.Context) layout.Dimensions {
						return drawSwitch(gtx, p, &d.relaySwitchBtn, cfg.RelayRemoteSessions)
					})
				}),
			)
		}
		kids = append(kids,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				portSummary := fmt.Sprintf("节点 :%d · 网关 127.0.0.1:%d · 绑定 %s", wPort, gwPort, bindStr)
				return settingsRow(gtx, th, p, "端口与网卡", portSummary, true, func(gtx layout.Context) layout.Dimensions {
					return drawPillButton(gtx, th, p, &d.openNetSettingsBtn, "更改 ›", roleQuiet, true)
				})
			}),
		)
		if isWorker {
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						var right []layout.FlexChild
						if pairURI != "" && pairRem > 0 {
							right = append(right,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineMono(gtx, th, fmt.Sprintf("%s  (%02d:%02d)", pairCode, pairRem/60, pairRem%60), 12, font.Bold, p.TextPrimary)
								}),
								layout.Rigid(layout.Spacer{Width: 8}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &d.workerCopyURIBtn, "复制 URI", roleSecondary, true)
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
							)
						}
						right = append(right, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawPillButton(gtx, th, p, &d.workerGenPairBtn, "生成 5 分钟配对码", roleSecondary, true)
						}))
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "本机允许配对", 12.2, font.Medium, p.TextPrimary)
							}),
							layout.Flexed(1, drawFlexSpacer),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx, right...)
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

	// Card 2: Paired Devices
	sections = append(sections, func(gtx layout.Context) layout.Dimensions {
		var kids []layout.FlexChild
		kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawCardHead(gtx, th, p, "已配对", fmt.Sprintf("%d 台 · 增量镜像，每 %d 分钟", len(pairedNodes), cfg.AutoSyncIntervalMinutes), func(gtx layout.Context) layout.Dimensions {
				return drawIconPillButton(gtx, th, p, &d.syncAllBtn, iconRefresh, condStr(syncing, "同步中…", "全部同步"), roleQuiet, true)
			})
		}))
		if len(pairedNodes) == 0 {
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawEmptyState(gtx, th, p, iconDevices, "尚未配对其他设备", "点击右上角「配对新设备」或开启下方附近设备扫描", nil)
				}),
			)
		}
		for _, n := range pairedNodes {
			n := n
			st := nodeStates[n.NodeID]
			cnt := countsByNode[n.NodeID]
			if cnt == 0 {
				cnt = n.CachedSessionCount
			}
			kids = append(kids,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return u.drawDevicePairedRow(gtx, th, p, n, st, cnt)
				}),
			)
		}
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
		})
	})

	// Card 3: Nearby Discovery (opt-in Bluetooth-style switch)
	sections = append(sections, func(gtx layout.Context) layout.Dimensions {
		sub := "扫描关闭时不打开 UDP 端口，也不探测 Tailscale"
		if discScanning {
			sub = "正在局域网广播并探测 Tailscale 节点…"
		}
		var kids []layout.FlexChild
		kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawCardHead(gtx, th, p, "附近设备", sub, func(gtx layout.Context) layout.Dimensions {
				var r []layout.FlexChild
				if discScanning {
					r = append(r,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawSmallSpinner(gtx, p, 12, false) }),
						layout.Rigid(layout.Spacer{Width: 8}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawPillButton(gtx, th, p, &d.discoveryRescanBtn, "重扫", roleQuiet, true)
						}),
						layout.Rigid(layout.Spacer{Width: 6}.Layout),
					)
				}
				r = append(r,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, "扫描", 11.8, font.Normal, p.TextSecondary)
					}),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSwitch(gtx, p, &d.discoverySwitchBtn, discScanning)
					}),
				)
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx, r...)
			})
		}))
		if discScanning {
			if len(nearby) == 0 {
				kids = append(kids,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(14), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, "正在探测附近节点，请确认目标设备已启动 PrismNode…", 12, font.Normal, p.TextSecondary)
						})
					}),
				)
			}
			for _, nd := range nearby {
				nd := nd
				key := condStr(nd.ID != "", nd.ID, nd.HostPort)
				pBtn := u.getBtn(d.discoveryPairBtns, key)
				if pBtn.Clicked(gtx) {
					nc := nd
					u.openPairingSheet(&nc)
				}
				src := "局域网"
				if nd.Source == protocol.DiscoverySourceTailscale {
					src = "Tailscale"
				}
				kids = append(kids,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(11), Bottom: unit.Dp(11)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawDeviceIconBox(gtx, p, platformVecIcon(nd.Platform), p.TextSecondary)
								}),
								layout.Rigid(layout.Spacer{Width: 12}.Layout),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineLabel(gtx, th, condStr(nd.NodeName != "", nd.NodeName, nd.HostPort), 12.8, font.Medium, p.TextPrimary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineMono(gtx, th, fmt.Sprintf("%s · %s", nd.HostPort, src), 11, font.Normal, p.TextTertiary)
										}),
									)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									if !nd.PairingOpen {
										return drawSingleLineLabel(gtx, th, "对方未开启配对", 11, font.Normal, p.TextTertiary)
									}
									return drawPillButton(gtx, th, p, pBtn, "配对", roleSecondary, true)
								}),
							)
						})
					}),
				)
			}
		}
		return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
		})
	})

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return drawPageHeader(gtx, th, p, "设备", "PrismSessionSync v1 · Ed25519 签名请求 · Tailscale / 局域网直连", func(gtx layout.Context) layout.Dimensions {
				return drawIconPillButton(gtx, th, p, &d.pairNewBtn, iconPlus, "配对新设备", rolePrimary, false)
			})
		}),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return drawScrollList(gtx, th, p, &d.list, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
				bottom := unit.Dp(14)
				if i == len(sections)-1 {
					bottom = unit.Dp(28)
				}
				return layout.Inset{Left: unit.Dp(28), Right: unit.Dp(28), Bottom: bottom}.Layout(gtx, sections[i])
			})
		}),
	)
}

func (u *uiWidgets) drawDevicePairedRow(gtx layout.Context, th *material.Theme, p Palette, n config.PairedNode, st hub.NodeRuntimeState, cachedCount int) layout.Dimensions {
	d := &u.devices
	statusTxt, sBg, sFg := "离线", p.StatusNeutralFill, p.StatusNeutralText
	if !n.Enabled {
		statusTxt = "已暂停"
	} else if st.Syncing {
		sBg, sFg = p.StatusInfoFill, p.StatusInfoText
		switch st.SyncPhase {
		case "summaries":
			if st.SyncedCount > 0 {
				statusTxt = fmt.Sprintf("同步索引 (%d)…", st.SyncedCount)
			} else {
				statusTxt = "同步索引…"
			}
		case "turns":
			if st.PendingTurns > 0 {
				statusTxt = fmt.Sprintf("补全内容 (剩 %d)…", st.PendingTurns)
			} else {
				statusTxt = "补全内容…"
			}
		default:
			statusTxt = "同步中"
		}
	} else if st.Online {
		statusTxt, sBg, sFg = "在线", p.StatusSafeFill, p.StatusSafeText
	} else if st.LastCheckedMs == 0 {
		statusTxt, sBg, sFg = "检测中…", p.StatusNeutralFill, p.StatusNeutralText
	}
	return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(11), Bottom: unit.Dp(11)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawDeviceIconBox(gtx, p, platformVecIcon(n.Platform), p.TextSecondary)
			}),
			layout.Rigid(layout.Spacer{Width: 12}.Layout),
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				kids := []layout.FlexChild{
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, n.NodeName, 13, font.SemiBold, p.TextPrimary)
							}),
							layout.Rigid(layout.Spacer{Width: 7}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBadgePill(gtx, th, p, statusTxt, sBg, sFg)
							}),
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineMono(gtx, th, fmt.Sprintf("%s · %s", uiPlatformDisplayLabel(n.Platform), n.HostPort), 11, font.Normal, p.TextTertiary)
					}),
				}
				if errMsg := strings.TrimSpace(st.LastError); n.Enabled && !st.Syncing && errMsg != "" {
					kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, errMsg, 10.5, font.Normal, p.StatusDangerText)
					}))
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
			}),
			layout.Rigid(layout.Spacer{Width: 10}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical, Alignment: layout.End}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineMono(gtx, th, formatIntCompact(cachedCount), 12.2, font.SemiBold, p.TextPrimary)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, "条会话", 10.2, font.Normal, p.TextTertiary)
					}),
				)
			}),
			layout.Rigid(layout.Spacer{Width: 14}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical, Alignment: layout.End}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, formatRelativeMs(n.LastSyncedAtMs), 12, font.Medium, p.TextPrimary)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, "上次同步", 10.2, font.Normal, p.TextTertiary)
					}),
				)
			}),
			layout.Rigid(layout.Spacer{Width: 14}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawSwitch(gtx, p, u.getBtn(d.nodeToggleBtns, n.NodeID), n.Enabled)
			}),
			layout.Rigid(layout.Spacer{Width: 8}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawTinyIconBtn(gtx, p, u.getBtn(d.nodeSyncBtns, n.NodeID), iconRefresh, p.TextSecondary)
			}),
			layout.Rigid(layout.Spacer{Width: 2}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawTinyIconBtn(gtx, p, u.getBtn(d.nodeUnpairBtns, n.NodeID), iconTrash, p.StatusDangerText)
			}),
		)
	})
}

var _ = image.Pt
