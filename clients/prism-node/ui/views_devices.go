// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"strings"
	"sync"

	"gioui.org/font"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/text"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

type devicesViewState struct {
	list widget.List

	backBtn            widget.Clickable
	syncAllBtn         widget.Clickable
	openNetSettingsBtn widget.Clickable

	workerGenPairBtn      widget.Clickable
	workerCopyURIBtn      widget.Clickable
	workerPairErr         string
	workerPairErrCloseBtn widget.Clickable
	lastRoleMode          string

	discoverySwitchBtn   widget.Clickable
	discoveryRescanBtn   widget.Clickable
	expandedDiscoveryID  string
	discoveryCodeEd      widget.Editor
	discoveryExpandBtns  map[string]*widget.Clickable
	discoveryConfirmBtn  widget.Clickable
	discoveryErr         string
	discoveryErrCloseBtn widget.Clickable

	isManualExpanded  bool
	manualToggleBtn   widget.Clickable
	manualURIEd       widget.Editor
	manualPasteBtn    widget.Clickable
	manualCodeEd      widget.Editor
	manualPairBtn     widget.Clickable
	manualErr         string
	manualErrCloseBtn widget.Clickable

	nodeSyncBtns   map[string]*widget.Clickable
	nodeToggleBtns map[string]*widget.Clickable
	nodeUnpairBtns map[string]*widget.Clickable

	mu                 sync.Mutex
	discoveryPairingID string
	manualPairing      bool
	pendingDiscSuccess bool
	pendingDiscErr     string
	pendingManualOK    bool
	pendingManualErr   string
}

func (d *devicesViewState) init() {
	d.list.Axis = layout.Vertical
	d.discoveryCodeEd.SingleLine = true
	d.discoveryCodeEd.Submit = true
	d.discoveryCodeEd.Alignment = text.Middle
	d.manualURIEd.SingleLine = true
	d.manualURIEd.Submit = true
	d.manualCodeEd.SingleLine = true
	d.manualCodeEd.Submit = true
	d.manualCodeEd.Alignment = text.Middle
	d.discoveryExpandBtns = make(map[string]*widget.Clickable)
	d.nodeSyncBtns = make(map[string]*widget.Clickable)
	d.nodeToggleBtns = make(map[string]*widget.Clickable)
	d.nodeUnpairBtns = make(map[string]*widget.Clickable)
}

func (d *devicesViewState) discPairingID() string {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.discoveryPairingID
}

func (d *devicesViewState) setDiscPairingID(id string) {
	d.mu.Lock()
	d.discoveryPairingID = id
	d.mu.Unlock()
}

func (d *devicesViewState) isManualPairing() bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.manualPairing
}

func (d *devicesViewState) setManualPairing(busy bool) {
	d.mu.Lock()
	d.manualPairing = busy
	d.mu.Unlock()
}

func (d *devicesViewState) drainAsyncResults() {
	d.mu.Lock()
	discOK := d.pendingDiscSuccess
	discErr := d.pendingDiscErr
	manOK := d.pendingManualOK
	manErr := d.pendingManualErr
	d.pendingDiscSuccess = false
	d.pendingDiscErr = ""
	d.pendingManualOK = false
	d.pendingManualErr = ""
	d.mu.Unlock()

	if discOK {
		d.expandedDiscoveryID = ""
		d.discoveryCodeEd.SetText("")
		d.discoveryErr = ""
	} else if discErr != "" {
		d.discoveryErr = discErr
	}

	if manOK {
		d.manualURIEd.SetText("")
		d.manualCodeEd.SetText("")
		d.manualErr = ""
		d.isManualExpanded = false
	} else if manErr != "" {
		d.manualErr = manErr
	}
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

func devCardHeaderRow(gtx layout.Context, leading, trailing layout.Widget) layout.Dimensions {
	return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				return leading(gtx)
			}),
			layout.Rigid(layout.Spacer{Width: unit.Dp(12)}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min = image.Point{}
				return trailing(gtx)
			}),
		)
	})
}

func drawDevCodeInput(gtx layout.Context, th *material.Theme, p Palette, bg color.NRGBA, ed *widget.Editor, placeholder string) layout.Dimensions {
	ed.SingleLine = true
	ed.Submit = true
	ed.Alignment = text.Middle
	wPx := gtx.Dp(116)
	hPx := gtx.Dp(30)
	focused := gtx.Focused(ed)
	gtx.Constraints.Min = image.Pt(wPx, hPx)
	gtx.Constraints.Max = image.Pt(wPx, hPx)
	return layout.Background{}.Layout(gtx,
		func(gtx layout.Context) layout.Dimensions {
			sz := image.Pt(wPx, hPx)
			fillRoundedRect(gtx, sz, 7, bg)
			border := p.BorderStrong
			widthDp := float32(1.0)
			if focused {
				border = p.ActionPrimary
				widthDp = 1.25
			}
			strokeRoundedRect(gtx, sz, 7, border, widthDp)
			return layout.Dimensions{Size: sz}
		},
		func(gtx layout.Context) layout.Dimensions {
			gtx.Constraints.Min = image.Pt(wPx, hPx)
			gtx.Constraints.Max = image.Pt(wPx, hPx)
			return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				gtx.Constraints.Min.Y = 0
				return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					gtx.Constraints.Min.X = gtx.Constraints.Max.X
					e := material.Editor(th, ed, placeholder)
					e.Font.Typeface = monoTypeface
					e.Font.Weight = font.SemiBold
					e.Color = p.TextPrimary
					e.HintColor = p.TextTertiary
					e.SelectionColor = p.SelectionColor
					e.TextSize = 13
					e.LineHeightScale = 1.0
					return e.Layout(gtx)
				})
			})
		},
	)
}

func drawDevQuietDestructiveBtn(gtx layout.Context, th *material.Theme, p Palette, btn *widget.Clickable, label string) layout.Dimensions {
	return drawIconPillButtonH(gtx, th, p, btn, iconNone, label, roleQuietDestructive, true, unit.Dp(24))
}

// MARK: - Devices Management Page (Mac AISessionDeviceManagerView parity)

func (u *uiWidgets) layoutDevices(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	d := &u.devices
	d.drainAsyncResults()

	cfg := app.Config()
	id := app.Identity()
	snap := app.HubStatus()
	pairedNodes := app.PairedNodes()
	nodeStates := app.NodeStates()
	countsByNode := app.CountsByNode()
	ifaces := app.NetworkInterfaces()
	discScanning := app.IsDiscoveryScanning()
	discoveredAll := app.DiscoveredNodes()
	syncing := app.IsSyncing()
	isMaster := cfg.IsMaster()
	isWorker := cfg.RoleMode == config.RoleNode || cfg.RoleMode == config.RoleMultiMaster
	pairCode, pairURI, pairRem, _ := app.PairingSnapshot()

	if d.lastRoleMode != cfg.RoleMode {
		d.lastRoleMode = cfg.RoleMode
		d.workerPairErr = ""
	}

	// Build already-paired lookup sets so Card 2 only shows nearby unpaired nodes.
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
	nearby := make([]protocol.DiscoveredNode, 0, len(discoveredAll))
	for _, node := range discoveredAll {
		if node.NodeID != "" && pairedByID[node.NodeID] {
			continue
		}
		if node.HostPort != "" && pairedByHost[strings.ToLower(strings.TrimSpace(node.HostPort))] {
			continue
		}
		nearby = append(nearby, node)
	}

	// Header actions.
	if d.backBtn.Clicked(gtx) {
		u.setMode(modeSessions)
	}
	if d.syncAllBtn.Clicked(gtx) && !syncing {
		u.triggerSyncAll(app)
	}
	if d.openNetSettingsBtn.Clicked(gtx) {
		u.openSettingsTab(tabNetwork)
	}

	// Inline worker strip actions.
	if d.workerPairErrCloseBtn.Clicked(gtx) {
		d.workerPairErr = ""
	}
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

	// Paired node row actions.
	for _, n := range pairedNodes {
		n := n
		if u.getBtn(d.nodeSyncBtns, n.NodeID).Clicked(gtx) {
			st := nodeStates[n.NodeID]
			if n.Enabled && !st.Syncing {
				go func() {
					app.ShowToast("正在同步节点 " + n.NodeName + "…")
					cnt, err := app.SyncNode(n.NodeID)
					if err != nil {
						app.ShowErrorToast(n.NodeName + " 同步失败: " + err.Error())
					} else {
						app.ShowToast(fmt.Sprintf("%s 同步完成，更新 %d 条会话", n.NodeName, cnt))
					}
					u.requestInvalidate()
				}()
			}
		}
		if u.getBtn(d.nodeToggleBtns, n.NodeID).Clicked(gtx) {
			next := !n.Enabled
			if err := app.ToggleNodeEnabled(n.NodeID, next); err != nil {
				app.ShowErrorToast("更新失败: " + err.Error())
			} else if next {
				app.ShowToast("已启用节点 " + n.NodeName)
			} else {
				app.ShowToast("已暂停同步节点 " + n.NodeName)
			}
		}
		if u.getBtn(d.nodeUnpairBtns, n.NodeID).Clicked(gtx) {
			if err := app.UnpairNode(n.NodeID); err != nil {
				app.ShowErrorToast("解除关联失败: " + err.Error())
			} else {
				app.ShowToast("已解除关联并清理缓存: " + n.NodeName)
			}
		}
	}

	// Discovery header actions.
	if d.discoveryRescanBtn.Clicked(gtx) && discScanning {
		app.TriggerDiscoveryRescan()
		app.ShowToast("已触发立即探测…")
	}
	if d.discoverySwitchBtn.Clicked(gtx) {
		next := !discScanning
		if next {
			if cfg.RoleMode == config.RoleNode {
				if err := app.SetRoleMode(config.RoleMultiMaster); err != nil {
					app.ShowErrorToast("自动切换多 Master 模式失败: " + err.Error())
					next = false
				}
			}
			if next {
				if err := app.SetDiscoveryScanning(true); err != nil {
					app.ShowErrorToast("开启服务发现失败: " + err.Error())
				} else {
					app.ShowToast("已开启局域网与 Tailscale 服务发现")
				}
			}
		} else {
			if err := app.SetDiscoveryScanning(false); err != nil {
				app.ShowErrorToast("关闭服务发现失败: " + err.Error())
			} else {
				d.expandedDiscoveryID = ""
				d.discoveryCodeEd.SetText("")
				d.discoveryErr = ""
				app.ShowToast("已关闭服务发现，停止后台探测")
			}
		}
	}
	if d.discoveryErrCloseBtn.Clicked(gtx) {
		d.discoveryErr = ""
	}

	// Discovered node expand & inline pairing actions.
	discCodeSubmit := uiEditorSubmitted(gtx, &d.discoveryCodeEd)
	discCodeText, discCodeChanged := syncDigitsEditor(&d.discoveryCodeEd, 6)
	if discCodeChanged {
		d.discoveryErr = ""
	}
	var expandedNode *protocol.DiscoveredNode
	for i := range nearby {
		node := nearby[i]
		key := node.ID
		if key == "" {
			key = node.HostPort
		}
		if d.expandedDiscoveryID == key {
			nCopy := node
			expandedNode = &nCopy
		}
		if u.getBtn(d.discoveryExpandBtns, key).Clicked(gtx) && d.discPairingID() == "" {
			if d.expandedDiscoveryID == key {
				d.expandedDiscoveryID = ""
				d.discoveryCodeEd.SetText("")
				d.discoveryErr = ""
			} else {
				d.expandedDiscoveryID = key
				d.discoveryCodeEd.SetText("")
				d.discoveryErr = ""
			}
		}
	}
	if expandedNode != nil && (d.discoveryConfirmBtn.Clicked(gtx) || discCodeSubmit) && d.discPairingID() == "" {
		code := strings.TrimSpace(discCodeText)
		if len(code) != 6 {
			d.discoveryErr = "请输入 6 位数字配对码"
		} else {
			target := *expandedNode
			targetKey := target.ID
			if targetKey == "" {
				targetKey = target.HostPort
			}
			d.setDiscPairingID(targetKey)
			d.discoveryErr = ""
			go func() {
				defer func() {
					d.setDiscPairingID("")
					u.requestInvalidate()
				}()
				paired, err := app.PairDiscoveredNode(target, code)
				d.mu.Lock()
				if err != nil {
					d.pendingDiscErr = err.Error()
				} else {
					d.pendingDiscSuccess = true
				}
				d.mu.Unlock()
				if err == nil {
					app.ShowToast("已成功关联节点 " + paired.NodeName)
				}
			}()
		}
	}

	// Manual pairing card actions.
	if d.manualToggleBtn.Clicked(gtx) {
		d.isManualExpanded = !d.isManualExpanded
	}
	if d.manualPasteBtn.Clicked(gtx) {
		if pasted := strings.TrimSpace(readFromOSClipboard()); pasted != "" {
			d.manualURIEd.SetText(pasted)
			d.manualErr = ""
		}
	}
	if d.manualErrCloseBtn.Clicked(gtx) {
		d.manualErr = ""
	}
	manualURISubmit := uiEditorSubmitted(gtx, &d.manualURIEd)
	manualCodeSubmit := uiEditorSubmitted(gtx, &d.manualCodeEd)
	manualCodeText, manualCodeChanged := syncDigitsEditor(&d.manualCodeEd, 6)
	if manualCodeChanged {
		d.manualErr = ""
	}
	if (d.manualPairBtn.Clicked(gtx) || manualURISubmit || manualCodeSubmit) && !d.isManualPairing() {
		uriOrHost := strings.TrimSpace(d.manualURIEd.Text())
		code := strings.TrimSpace(manualCodeText)
		if uriOrHost == "" {
			d.manualErr = "请输入 prism-node:// 配对 URI 或 host:port"
		} else {
			d.setManualPairing(true)
			d.manualErr = ""
			go func() {
				defer func() {
					d.setManualPairing(false)
					u.requestInvalidate()
				}()
				paired, err := app.PairByURI(uriOrHost, code)
				d.mu.Lock()
				if err != nil {
					d.pendingManualErr = err.Error()
				} else {
					d.pendingManualOK = true
				}
				d.mu.Unlock()
				if err == nil {
					app.ShowToast("已成功关联节点 " + paired.NodeName)
				}
			}()
		}
	}

	sections := []layout.Widget{
		// Borderless Page Header
		func(gtx layout.Context) layout.Dimensions {
			syncLbl := "同步全部"
			if syncing {
				syncLbl = "同步中…"
			}
			return layout.Inset{Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Start}.Layout(gtx,
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, "设备管理", 20, font.SemiBold, p.TextPrimary, 1.25, 1)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBodyLabel(gtx, th, "专注已注册节点与服务发现配对；节点角色与绑定网卡统一收口至「设置 → 同步与网络」", 12, font.Normal, p.TextSecondary, 1.38, 0)
								})
							}),
						)
					}),
					layout.Rigid(layout.Spacer{Width: unit.Dp(12)}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawIconPillButton(gtx, th, p, &d.backBtn, iconChevronLeft, "返回会话", roleQuiet, false)
							}),
							layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawIconPillButton(gtx, th, p, &d.syncAllBtn, iconRefresh, syncLbl, roleSecondary, false)
							}),
						)
					}),
				)
			})
		},

		// Card 1: Local & Registered Devices
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				var rows []layout.FlexChild
				rows = append(rows,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return devCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "本机与已注册设备", 13, font.SemiBold, p.TextPrimary)
							},
							func(gtx layout.Context) layout.Dimensions {
								return drawBadgePill(gtx, th, p, fmt.Sprintf("%d 台", len(pairedNodes)+1), p.StatusNeutralFill, p.StatusNeutralText)
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.devLocalDeviceRow(gtx, th, p, cfg, id, snap, ifaces, isMaster)
					}),
				)

				if isWorker {
					rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return u.devLocalWorkerStrip(gtx, th, p, cfg, snap, pairCode, pairURI, pairRem)
					}))
				}

				for _, n := range pairedNodes {
					n := n
					st := nodeStates[n.NodeID]
					cached := countsByNode[n.NodeID]
					if cached == 0 {
						cached = n.CachedSessionCount
					}
					rows = append(rows,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.devRegisteredNodeRow(gtx, th, p, n, st, cached)
						}),
					)
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
			})
		},

		// Card 2: Service Discovery
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				radarTint := p.TextSecondary
				statusLabel := "已关闭"
				statusColor := p.TextTertiary
				if discScanning {
					radarTint = p.StatusSafeText
					statusLabel = "正在扫描"
					statusColor = p.StatusSafeText
				}
				var rows []layout.FlexChild
				rows = append(rows,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return devCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawVecIcon(gtx, iconRadar, 14, radarTint)
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "服务发现", 13, font.SemiBold, p.TextPrimary)
									}),
								)
							},
							func(gtx layout.Context) layout.Dimensions {
								var trailing []layout.FlexChild
								if discScanning {
									trailing = append(trailing, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawIconPillButton(gtx, th, p, &d.discoveryRescanBtn, iconRefresh, "重新探测", roleQuiet, true)
										})
									}))
								}
								trailing = append(trailing,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Right: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, statusLabel, 11, font.Medium, statusColor)
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSwitch(gtx, p, &d.discoverySwitchBtn, discScanning)
									}),
								)
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx, trailing...)
							},
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
				)

				if !discScanning {
					rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(20), Bottom: unit.Dp(20)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Right: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawDeviceIconBox(gtx, p, iconRadar, p.TextTertiary)
									})
								}),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "已关闭服务发现，不进行任何后台探测", 13, font.Medium, p.TextPrimary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawBodyLabel(gtx, th, "仅管理上方已注册设备。开启右上角开关后，将自动扫描局域网（Bonjour / UDP :37226）与 Tailscale 在线节点。", 12, font.Normal, p.TextSecondary, 1.38, 0)
											})
										}),
									)
								}),
							)
						})
					}))
				} else if len(nearby) == 0 {
					rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(20), Bottom: unit.Dp(20)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Right: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawDeviceIconBox(gtx, p, iconRadar, p.TextSecondary)
									})
								}),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "正在探测附近节点，请确认目标设备已启动 PrismNode…", 12, font.Normal, p.TextSecondary)
								}),
							)
						})
					}))
				} else {
					for i, node := range nearby {
						node := node
						if i > 0 {
							rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }))
						}
						rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.devDiscoveredNodeRow(gtx, th, p, node)
						}))
					}
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
			})
		},

		// Card 3: Manual Pairing (Collapsed by Default)
		func(gtx layout.Context) layout.Dimensions {
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				chev := iconChevronRight
				if d.isManualExpanded {
					chev = iconChevronDown
				}
				var rows []layout.FlexChild
				rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return d.manualToggleBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						if d.manualToggleBtn.Hovered() {
							pointer.CursorPointer.Add(gtx.Ops)
						}
						return devCardHeaderRow(gtx,
							func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, "手动关联（通过配对 URI 或 IP 地址）", 13, font.SemiBold, p.TextPrimary)
							},
							func(gtx layout.Context) layout.Dimensions {
								return drawVecIcon(gtx, chev, 12, p.TextTertiary)
							},
						)
					})
				}))
				if d.isManualExpanded {
					rows = append(rows,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							busy := d.isManualPairing()
							pairBtnLbl := "关联并开始同步"
							if busy {
								pairBtnLbl = "关联中…"
							}
							return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(14), Bottom: unit.Dp(14)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								var body []layout.FlexChild
								body = append(body,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
											layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
												return drawMonoTextInput(gtx, th, p, &d.manualURIEd, "prism-node://pair?... 或 100.x.y.z:37225")
											}),
											layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
											layout.Rigid(func(gtx layout.Context) layout.Dimensions {
												return drawPillButton(gtx, th, p, &d.manualPasteBtn, "粘贴", roleSecondary, true)
											}),
										)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawLabel(gtx, th, "6 位配对码", 12, font.Normal, p.TextSecondary)
												}),
												layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawDevCodeInput(gtx, th, p, p.SurfaceBase, &d.manualCodeEd, "可留空")
												}),
												layout.Flexed(1, drawFlexSpacer),
												layout.Rigid(func(gtx layout.Context) layout.Dimensions {
													return drawPillButton(gtx, th, p, &d.manualPairBtn, pairBtnLbl, rolePrimary, false)
												}),
											)
										})
									}),
								)
								if d.manualErr != "" {
									body = append(body, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawWarningBanner(gtx, th, p, "配对失败", d.manualErr, &d.manualErrCloseBtn)
										})
									}))
								}
								return layout.Flex{Axis: layout.Vertical}.Layout(gtx, body...)
							})
						}),
					)
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
			})
		},
	}

	return drawScrollList(gtx, th, p, &d.list, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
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

func (u *uiWidgets) devLocalDeviceRow(gtx layout.Context, th *material.Theme, p Palette, cfg config.NodeConfig, id protocol.NodeIdentity, snap hub.StatusSnapshot, ifaces []protocol.NetworkInterfaceInfo, isMaster bool) layout.Dimensions {
	d := &u.devices
	name := strings.TrimSpace(cfg.NodeName)
	if name == "" {
		name = id.NodeName
	}
	if name == "" {
		name = "本机"
	}

	roleLbl, roleBg, roleFg := roleBadgeInfo(cfg.RoleMode, p)

	boundLbl := "自动（全部网卡）"
	boundBg, boundFg := p.StatusNeutralFill, p.StatusNeutralText
	boundMono := false
	trimmedBound := strings.TrimSpace(cfg.BindInterface)
	if trimmedBound != "" {
		var found *protocol.NetworkInterfaceInfo
		for i := range ifaces {
			if strings.EqualFold(ifaces[i].Name, trimmedBound) {
				found = &ifaces[i]
				break
			}
		}
		if found != nil {
			boundLbl = fmt.Sprintf("%s · %s", found.Name, found.IPv4)
			boundMono = true
			if !found.IsUp || found.IsLinkLocal {
				boundBg, boundFg = p.StatusCheckFill, p.StatusCheckText
			} else if found.IsTailscale {
				boundBg, boundFg = p.StatusSafeFill, p.StatusSafeText
			} else {
				boundBg, boundFg = p.StatusInfoFill, p.StatusInfoText
			}
		} else {
			boundLbl = fmt.Sprintf("%s · 当前离线", trimmedBound)
			boundBg, boundFg = p.StatusCheckFill, p.StatusCheckText
		}
	}

	var addrLine string
	if isMaster {
		gwPort := snap.GatewayPort
		if gwPort <= 0 {
			gwPort = cfg.GatewayPort
		}
		addrLine = fmt.Sprintf("127.0.0.1:%d · %d 条本机会话", gwPort, snap.LocalSessionCount)
	} else {
		wPort := snap.WorkerPort
		if wPort <= 0 {
			wPort = cfg.Port
		}
		addrLine = fmt.Sprintf(":%d · %d 条本机会话", wPort, snap.LocalSessionCount)
	}

	return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Right: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawDeviceIconBox(gtx, p, platformVecIcon(id.Platform), p.TextPrimary)
				})
			}),
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, name, 13, font.Medium, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, "本机", p.StatusNeutralFill, p.StatusNeutralText)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, roleLbl, roleBg, roleFg)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBadgePillMono(gtx, th, p, boundLbl, boundBg, boundFg, boundMono)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, syncIntervalShortLabel(cfg.AutoSyncIntervalMinutes), p.StatusNeutralFill, p.StatusNeutralText)
								})
							}),
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineMono(gtx, th, addrLine, 11, font.Normal, p.TextSecondary)
						})
					}),
				)
			}),
			layout.Rigid(layout.Spacer{Width: unit.Dp(12)}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawPillButton(gtx, th, p, &d.openNetSettingsBtn, "角色与网络 ›", roleQuiet, true)
			}),
		)
	})
}

func (u *uiWidgets) devLocalWorkerStrip(gtx layout.Context, th *material.Theme, p Palette, cfg config.NodeConfig, snap hub.StatusSnapshot, pairCode, pairURI string, pairRem int) layout.Dimensions {
	d := &u.devices
	wPort := snap.WorkerPort
	if wPort <= 0 {
		wPort = cfg.Port
	}
	return layout.Inset{Left: unit.Dp(62), Right: unit.Dp(16), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderStrong, 0.75, 10, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(9), Bottom: unit.Dp(9)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				var rows []layout.FlexChild
				rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					var actionChildren []layout.FlexChild
					actionChildren = append(actionChildren, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, &d.workerGenPairBtn, "生成 5 分钟配对码", rolePrimary, true)
					}))
					if pairURI != "" && pairRem > 0 {
						actionChildren = append(actionChildren,
							layout.Rigid(layout.Spacer{Width: unit.Dp(6)}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawPillButton(gtx, th, p, &d.workerCopyURIBtn, "复制 URI", roleSecondary, true)
							}),
						)
					}

					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, "工作节点模式已开启", 12, font.SemiBold, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, " · 监听端口 ", 12, font.Normal, p.TextSecondary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawMonoLabel(gtx, th, fmt.Sprintf(":%d", wPort), 11.5, font.Medium, p.TextSecondary)
								}),
							)
						}),
						layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx, actionChildren...)
						}),
					)
				}))

				if pairCode != "" && pairRem > 0 {
					rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						bg, fg := p.StatusSafeFill, p.StatusSafeText
						if pairRem < 60 {
							bg, fg = p.StatusCheckFill, p.StatusCheckText
						}
						return layout.Inset{Top: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "当前配对码 ", 11.5, font.Normal, p.TextSecondary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawMonoLabel(gtx, th, pairCode, 12.5, font.Bold, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawBadgePillMono(gtx, th, p, fmt.Sprintf("%02d:%02d", pairRem/60, pairRem%60), bg, fg, true)
									})
								}),
							)
						})
					}))
				}

				if d.workerPairErr != "" {
					rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawWarningBanner(gtx, th, p, "生成配对码失败", d.workerPairErr, &d.workerPairErrCloseBtn)
						})
					}))
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
			})
		})
	})
}

func (u *uiWidgets) devRegisteredNodeRow(gtx layout.Context, th *material.Theme, p Palette, n config.PairedNode, st hub.NodeRuntimeState, cachedCount int) layout.Dimensions {
	d := &u.devices
	statusText, statusBg, statusFg := "离线缓存", p.StatusCheckFill, p.StatusCheckText
	switch {
	case !n.Enabled:
		statusText, statusBg, statusFg = "已暂停", p.StatusNeutralFill, p.StatusNeutralText
	case st.Syncing:
		statusText, statusBg, statusFg = "同步中", p.StatusInfoFill, p.StatusInfoText
	case st.Online:
		statusText, statusBg, statusFg = "在线", p.StatusSafeFill, p.StatusSafeText
	}

	syncLbl := "同步"
	if st.Syncing {
		syncLbl = "同步中…"
	}
	meta := fmt.Sprintf("%s · %d 条缓存 · 上次同步 %s", n.HostPort, cachedCount, formatRelativeMs(n.LastSyncedAtMs))

	return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Right: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawDeviceIconBox(gtx, p, platformVecIcon(n.Platform), p.TextPrimary)
				})
			}),
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				var lines []layout.FlexChild
				lines = append(lines,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						var badges []layout.FlexChild
						badges = append(badges,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, n.NodeName, 13, font.Medium, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, statusText, statusBg, statusFg)
								})
							}),
						)
						if n.RoleMode != "" {
							rLbl, rBg, rFg := roleBadgeInfo(n.RoleMode, p)
							badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, rLbl, rBg, rFg)
								})
							}))
						}
						if n.RelayEnabled {
							badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, "中继", p.StatusInfoFill, p.StatusInfoText)
								})
							}))
						}
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx, badges...)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineMono(gtx, th, meta, 11, font.Normal, p.TextSecondary)
						})
					}),
				)
				if st.LastError != "" {
					lines = append(lines, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, st.LastError, 10.5, font.Normal, p.StatusDangerText)
						})
					}))
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, lines...)
			}),
			layout.Rigid(layout.Spacer{Width: unit.Dp(12)}.Layout),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, u.getBtn(d.nodeSyncBtns, n.NodeID), syncLbl, roleSecondary, true)
					}),
					layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSwitch(gtx, p, u.getBtn(d.nodeToggleBtns, n.NodeID), n.Enabled)
					}),
					layout.Rigid(layout.Spacer{Width: unit.Dp(8)}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawDevQuietDestructiveBtn(gtx, th, p, u.getBtn(d.nodeUnpairBtns, n.NodeID), "解除关联")
					}),
				)
			}),
		)
	})
}

func (u *uiWidgets) devDiscoveredNodeRow(gtx layout.Context, th *material.Theme, p Palette, node protocol.DiscoveredNode) layout.Dimensions {
	d := &u.devices
	key := node.ID
	if key == "" {
		key = node.HostPort
	}
	isExpanded := d.expandedDiscoveryID == key
	isPairingThis := d.discPairingID() == key

	srcLabel := "局域网"
	if node.Source == protocol.DiscoverySourceTailscale {
		srcLabel = "Tailscale"
	}
	name := strings.TrimSpace(node.NodeName)
	if name == "" {
		name = node.HostPort
	}
	plat := uiPlatformDisplayLabel(node.Platform)
	btnLbl := "配对"
	btnRole := rolePrimary
	if isExpanded {
		btnLbl = "收起"
		btnRole = roleSecondary
	}

	var outer []layout.FlexChild
	outer = append(outer, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(12), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Right: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawDeviceIconBox(gtx, p, platformVecIcon(node.Platform), p.TextPrimary)
					})
				}),
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							var badges []layout.FlexChild
							badges = append(badges,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, name, 13, font.Medium, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawBadgePill(gtx, th, p, srcLabel, p.StatusNeutralFill, p.StatusNeutralText)
									})
								}),
							)
							if node.PairingOpen {
								badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawBadgePill(gtx, th, p, "等待配对", p.StatusSafeFill, p.StatusSafeText)
									})
								}))
							}
							if node.Source == protocol.DiscoverySourceLAN && !node.AllowLAN {
								badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: unit.Dp(6)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawBadgePill(gtx, th, p, "需开启局域网访问", p.StatusCheckFill, p.StatusCheckText)
									})
								}))
							}
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx, badges...)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Top: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineMono(gtx, th, fmt.Sprintf("%s · %s", node.HostPort, plat), 11, font.Normal, p.TextSecondary)
							})
						}),
					)
				}),
				layout.Rigid(layout.Spacer{Width: unit.Dp(12)}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawPillButton(gtx, th, p, u.getBtn(d.discoveryExpandBtns, key), btnLbl, btnRole, true)
				}),
			)
		})
	}))

	if isExpanded {
		confirmLbl := "确认配对"
		if isPairingThis {
			confirmLbl = "配对中…"
		}
		outer = append(outer, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(62), Right: unit.Dp(16), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderStrong, 0.75, 10, func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						var drawer []layout.FlexChild
						drawer = append(drawer, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "输入目标设备显示的 6 位配对码", 12, font.Medium, p.TextSecondary)
								}),
								layout.Rigid(layout.Spacer{Width: unit.Dp(10)}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawDevCodeInput(gtx, th, p, p.SurfaceCard, &d.discoveryCodeEd, "000000")
								}),
								layout.Rigid(layout.Spacer{Width: unit.Dp(10)}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawPillButton(gtx, th, p, &d.discoveryConfirmBtn, confirmLbl, rolePrimary, true)
								}),
								layout.Flexed(1, drawFlexSpacer),
							)
						}))
						if d.discoveryErr != "" {
							drawer = append(drawer, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawWarningBanner(gtx, th, p, "配对失败", d.discoveryErr, &d.discoveryErrCloseBtn)
								})
							}))
						}
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx, drawer...)
					})
				})
			})
		}))
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx, outer...)
}
