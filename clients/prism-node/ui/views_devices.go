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
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

func (u *uiWidgets) getEditor(m map[string]*widget.Editor, key string) *widget.Editor {
	ed, ok := m[key]
	if !ok {
		ed = &widget.Editor{SingleLine: true, Submit: true}
		m[key] = ed
	}
	return ed
}

func (u *uiWidgets) isPairingBusy() bool {
	u.asyncMu.Lock()
	defer u.asyncMu.Unlock()
	return u.pairingBusy
}

func (u *uiWidgets) setPairingBusy(v bool) {
	u.asyncMu.Lock()
	u.pairingBusy = v
	u.asyncMu.Unlock()
}

func platformDisplayLabel(platform string) string {
	switch strings.ToLower(strings.TrimSpace(platform)) {
	case "macos", "darwin":
		return "macOS"
	case "windows":
		return "Windows"
	case "linux":
		return "Linux"
	default:
		if platform == "" {
			return "Unknown"
		}
		return platform
	}
}

// MARK: - Devices Management Page (Discovery + Manual Pairing + Paired Nodes)

func (u *uiWidgets) layoutDevices(gtx layout.Context, th *material.Theme, p Palette, app UIController) layout.Dimensions {
	cfg := app.Config()
	pairedNodes := app.PairedNodes()
	nodeStates := app.NodeStates()
	countsByNode := app.CountsByNode()
	discScanning := app.IsDiscoveryScanning()
	discoveredAll := app.DiscoveredNodes()
	syncing := app.IsSyncing()

	// Build lookup maps to identify already-paired discovered nodes.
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

	// Handle top-level actions.
	if u.devSyncAllBtn.Clicked(gtx) {
		go func() {
			app.ShowToast("正在同步全部已配对节点…")
			n, err := app.SyncAllNodes(false, false)
			if err != nil {
				app.ShowToast("同步完成（含异常）: " + err.Error())
			} else {
				app.ShowToast(fmt.Sprintf("同步完成，更新 %d 条会话", n))
			}
			u.requestInvalidate()
		}()
	}
	if u.devHealthBtn.Clicked(gtx) {
		go func() {
			app.ShowToast("正在检测节点在线状态…")
			app.CheckNodesHealth(false)
			app.ShowToast("节点状态已刷新")
			u.requestInvalidate()
		}()
	}
	if u.discoverySwitchBtn.Clicked(gtx) {
		next := !discScanning
		if err := app.SetDiscoveryScanning(next); err != nil {
			app.ShowToast("切换服务发现失败: " + err.Error())
		} else if next {
			app.ShowToast("已开启局域网与 Tailscale 服务发现")
		} else {
			app.ShowToast("已关闭服务发现（零后台探测）")
		}
	}
	if u.discoveryRescanBtn.Clicked(gtx) {
		app.TriggerDiscoveryRescan()
		app.ShowToast("已触发立即探测…")
	}

	// Handle Manual Pairing submission.
	manualURISubmit := editorSubmitted(gtx, &u.manualURIEd)
	manualCodeSubmit := editorSubmitted(gtx, &u.manualCodeEd)
	if (u.manualPairBtn.Clicked(gtx) || manualURISubmit || manualCodeSubmit) && !u.isPairingBusy() {
		rawURI := strings.TrimSpace(u.manualURIEd.Text())
		rawCode := strings.TrimSpace(u.manualCodeEd.Text())
		if rawURI == "" {
			app.ShowToast("请输入 prism-node:// 配对 URI 或 host:port")
		} else {
			u.setPairingBusy(true)
			app.ShowToast("正在连接并验证 Ed25519 配对…")
			go func() {
				defer func() {
					u.setPairingBusy(false)
					u.requestInvalidate()
				}()
				paired, err := app.PairByURI(rawURI, rawCode)
				if err != nil {
					app.ShowToast("配对失败: " + err.Error())
					return
				}
				u.manualURIEd.SetText("")
				u.manualCodeEd.SetText("")
				app.ShowToast("已成功配对节点 " + paired.NodeName)
			}()
		}
	}

	// Handle Discovered Node inline pairing events.
	for _, d := range discoveredAll {
		d := d
		key := d.ID
		if key == "" {
			key = d.HostPort
		}
		codeEd := u.getEditor(u.discCodeEds, key)
		pairBtn := u.getBtn(u.discPairBtns, key)
		submitted := editorSubmitted(gtx, codeEd)
		if (pairBtn.Clicked(gtx) || submitted) && !u.isPairingBusy() {
			code := strings.TrimSpace(codeEd.Text())
			if code == "" {
				app.ShowToast("请输入该节点的 6 位配对码")
				continue
			}
			u.setPairingBusy(true)
			app.ShowToast("正在配对 " + d.NodeName + "…")
			go func() {
				defer func() {
					u.setPairingBusy(false)
					u.requestInvalidate()
				}()
				paired, err := app.PairDiscoveredNode(d, code)
				if err != nil {
					app.ShowToast("配对失败: " + err.Error())
					return
				}
				codeEd.SetText("")
				app.ShowToast("已成功配对节点 " + paired.NodeName)
			}()
		}
	}

	// Handle Paired Nodes row actions.
	for _, n := range pairedNodes {
		n := n
		if u.getBtn(u.nodeToggleBtns, n.NodeID).Clicked(gtx) {
			next := !n.Enabled
			if err := app.ToggleNodeEnabled(n.NodeID, next); err != nil {
				app.ShowToast("更新失败: " + err.Error())
			} else if next {
				app.ShowToast("已启用节点 " + n.NodeName)
			} else {
				app.ShowToast("已暂停同步节点 " + n.NodeName)
			}
		}
		if u.getBtn(u.nodeSyncBtns, n.NodeID).Clicked(gtx) {
			go func() {
				app.ShowToast("正在同步节点 " + n.NodeName + "…")
				cnt, err := app.SyncNode(n.NodeID)
				if err != nil {
					app.ShowToast(n.NodeName + " 同步失败: " + err.Error())
				} else {
					app.ShowToast(fmt.Sprintf("%s 同步完成，更新 %d 条会话", n.NodeName, cnt))
				}
				u.requestInvalidate()
			}()
		}
		if u.getBtn(u.nodeUnpairBtns, n.NodeID).Clicked(gtx) {
			if err := app.UnpairNode(n.NodeID); err != nil {
				app.ShowToast("解除配对失败: " + err.Error())
			} else {
				app.ShowToast("已解除配对并清理缓存: " + n.NodeName)
			}
		}
	}

	sections := []layout.Widget{
		// Page Header
		func(gtx layout.Context) layout.Dimensions {
			syncLbl := "立即同步全部"
			if syncing {
				syncLbl = "同步中…"
			}
			return layout.Inset{Bottom: 18}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, "设备管理", 20, font.SemiBold, p.TextPrimary, 1.25, 1)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBodyLabel(gtx, th, "通过局域网或 Tailscale 发现并配对其他设备，集中同步与检索跨机 AI 会话", 12, font.Normal, p.TextSecondary, 1.38, 0)
								})
							}),
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, &u.devHealthBtn, "检测在线", roleSecondary, true)
					}),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawIconPillButton(gtx, th, p, &u.devSyncAllBtn, iconRefresh, syncLbl, rolePrimary, true)
					}),
				)
			})
		},
		// Card 1: Opt-in Service Discovery
		func(gtx layout.Context) layout.Dimensions {
			statusTxt, statusBg, statusFg := "已关闭", p.StatusNeutralFill, p.StatusNeutralText
			if discScanning {
				statusTxt, statusBg, statusFg = "扫描中", p.StatusSafeFill, p.StatusSafeText
			}
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					var rows []layout.FlexChild
					rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 16, Right: 16, Top: 11, Bottom: 11}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawVecIcon(gtx, iconRadar, 15, p.TextSecondary)
									})
								}),
								layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
									return drawLabel(gtx, th, "服务发现（局域网 & Tailscale）", 13, font.SemiBold, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Right: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawBadgePill(gtx, th, p, statusTxt, statusBg, statusFg)
									})
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSwitch(gtx, p, &u.discoverySwitchBtn, discScanning)
								}),
							)
						})
					}))
					rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawDivider(gtx, p)
					}))
					if !discScanning {
						rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 14, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawBodyLabel(gtx, th, "默认关闭以保持零后台网络探测；开启开关后自动探测局域网 UDP :37226 信标与 Tailscale 在线节点。", 12, font.Normal, p.TextSecondary, 1.38, 0)
							})
						}))
					} else {
						rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 10, Bottom: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, fmt.Sprintf("已发现 %d 台附近设备（支持输入 6 位配对码直接配对）", len(discoveredAll)), 11.5, font.Normal, p.TextSecondary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawIconPillButton(gtx, th, p, &u.discoveryRescanBtn, iconRefresh, "重新探测", roleQuiet, true)
									}),
								)
							})
						}))
						if len(discoveredAll) == 0 {
							rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: 16, Right: 16, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Left: 14, Right: 14, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "暂未发现其他节点，请确认目标设备已启动节点服务（Node 或多 Master 模式）", 12, font.Normal, p.TextTertiary)
										})
									})
								})
							}))
						} else {
							for idx, d := range discoveredAll {
								d := d
								alreadyPaired := (d.NodeID != "" && pairedByID[d.NodeID]) || (d.HostPort != "" && pairedByHost[d.HostPort])
								key := d.ID
								if key == "" {
									key = d.HostPort
								}
								bottomGap := unit.Dp(8)
								if idx == len(discoveredAll)-1 {
									bottomGap = unit.Dp(14)
								}
								rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: 16, Right: 16, Bottom: bottomGap}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return u.discoveredNodeRow(gtx, th, p, d, key, alreadyPaired)
									})
								}))
							}
						}
					}
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
				})
			})
		},
		// Card 2: Manual Pairing
		func(gtx layout.Context) layout.Dimensions {
			pairBtnLbl := "连接并配对"
			if u.isPairingBusy() {
				pairBtnLbl = "配对中…"
			}
			return layout.Inset{Bottom: 16}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 11, Bottom: 11}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawVecIcon(gtx, iconLink, 15, p.TextSecondary)
										})
									}),
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "手动配对节点", 13, font.SemiBold, p.TextPrimary)
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawMonoLabel(gtx, th, "prism-node://pair?… 或 host:port", 10.5, font.Normal, p.TextTertiary)
									}),
								)
							})
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 16, Right: 16, Top: 14, Bottom: 14}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
										return drawMonoTextInput(gtx, th, p, &u.manualURIEd, "prism-node://pair?... 或 100.x.y.z:37225")
									}),
									layout.Rigid(layout.Spacer{Width: 8}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										gtx.Constraints.Min.X = gtx.Dp(116)
										gtx.Constraints.Max.X = gtx.Dp(116)
										return drawMonoTextInput(gtx, th, p, &u.manualCodeEd, "6 位配对码")
									}),
									layout.Rigid(layout.Spacer{Width: 8}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawPillButton(gtx, th, p, &u.manualPairBtn, pairBtnLbl, rolePrimary, true)
									}),
								)
							})
						}),
					)
				})
			})
		},
		// Card 3: Paired Nodes List
		func(gtx layout.Context) layout.Dimensions {
			syncBadge := "增量镜像"
			if cfg.SyncMode == config.SyncLiveQueryOnly {
				syncBadge = "仅实时查询"
			}
			return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
				var rows []layout.FlexChild
				rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Left: 16, Right: 16, Top: 11, Bottom: 11}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawVecIcon(gtx, iconDevices, 15, p.TextSecondary)
								})
							}),
							layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
								return drawLabel(gtx, th, fmt.Sprintf("已配对节点（%d 台）", len(pairedNodes)), 13, font.SemiBold, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawBadgePill(gtx, th, p, syncBadge, p.StatusInfoFill, p.StatusInfoText)
							}),
						)
					})
				}))
				rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }))

				if len(pairedNodes) == 0 {
					rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: 20, Right: 20, Top: 28, Bottom: 28}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Axis: layout.Vertical, Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, 12, func(gtx layout.Context) layout.Dimensions {
											return layout.UniformInset(12).Layout(gtx, func(gtx layout.Context) layout.Dimensions {
												return drawVecIcon(gtx, iconDevices, 20, p.TextTertiary)
											})
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return layout.Inset{Top: 10, Bottom: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
											return drawLabel(gtx, th, "尚未配对任何远端节点", 13.5, font.SemiBold, p.TextPrimary)
										})
									}),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawLabel(gtx, th, "开启上方「服务发现」或粘贴目标设备的配对 URI 完成首次配对", 12, font.Normal, p.TextSecondary)
									}),
								)
							})
						})
					}))
				} else {
					for i, n := range pairedNodes {
						n := n
						st := nodeStates[n.NodeID]
						cached := countsByNode[n.NodeID]
						if cached == 0 {
							cached = n.CachedSessionCount
						}
						rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return u.pairedNodeRow(gtx, th, p, n, st, cached)
						}))
						if i < len(pairedNodes)-1 {
							rows = append(rows, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawInsetDivider(gtx, p, 16)
							}))
						}
					}
				}
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, rows...)
			})
		},
	}

	return drawScrollList(gtx, th, p, &u.devicesList, len(sections), func(gtx layout.Context, i int) layout.Dimensions {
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
			return drawCenteredMaxWidth(gtx, 860, sections[i])
		})
	})
}

func (u *uiWidgets) discoveredNodeRow(gtx layout.Context, th *material.Theme, p Palette, d protocol.DiscoveredNode, key string, alreadyPaired bool) layout.Dimensions {
	srcLabel, srcBg, srcFg := "LAN", p.StatusInfoFill, p.StatusInfoText
	if d.Source == protocol.DiscoverySourceTailscale {
		srcLabel, srcBg, srcFg = "Tailscale", p.StatusSafeFill, p.StatusSafeText
	}
	name := d.NodeName
	if name == "" {
		name = d.HostPort
	}
	return drawSurfaceBoxStroke(gtx, p.SurfaceBase, p.BorderSubtle, 0.5, 10, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: 12, Right: 12, Top: 10, Bottom: 10}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
				layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							var tags []layout.FlexChild
							tags = append(tags, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, name, 13, font.SemiBold, p.TextPrimary)
							}))
							tags = append(tags, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, srcLabel, srcBg, srcFg)
								})
							}))
							if d.Platform != "" {
								tags = append(tags, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawBadgePill(gtx, th, p, platformDisplayLabel(d.Platform), p.StatusNeutralFill, p.StatusNeutralText)
									})
								}))
							}
							if d.RoleMode != "" {
								rTxt, rBg, rFg := roleBadgeInfo(d.RoleMode, p)
								tags = append(tags, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawBadgePill(gtx, th, p, rTxt, rBg, rFg)
									})
								}))
							}
							if d.PairingOpen {
								tags = append(tags, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Inset{Left: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
										return drawBadgePill(gtx, th, p, "配对已开放", p.StatusSafeFill, p.StatusSafeText)
									})
								}))
							}
							return layout.Flex{Alignment: layout.Middle}.Layout(gtx, tags...)
						}),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							sub := d.HostPort
							if d.Fingerprint != "" {
								sub += "  ·  " + formatGroupedFP(d.Fingerprint)
							}
							return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineMono(gtx, th, sub, 10.5, font.Normal, p.TextSecondary)
							})
						}),
					)
				}),
				layout.Rigid(layout.Spacer{Width: 10}.Layout),
				layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					if alreadyPaired {
						return drawBadgePill(gtx, th, p, "已配对", p.StatusSafeFill, p.StatusSafeText)
					}
					codeEd := u.getEditor(u.discCodeEds, key)
					pairBtn := u.getBtn(u.discPairBtns, key)
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							gtx.Constraints.Min.X = gtx.Dp(104)
							gtx.Constraints.Max.X = gtx.Dp(104)
							return drawMonoTextInput(gtx, th, p, codeEd, "6 位配对码")
						}),
						layout.Rigid(layout.Spacer{Width: 6}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawPillButton(gtx, th, p, pairBtn, "配对", rolePrimary, true)
						}),
					)
				}),
			)
		})
	})
}

func (u *uiWidgets) pairedNodeRow(gtx layout.Context, th *material.Theme, p Palette, n config.PairedNode, st hub.NodeRuntimeState, cachedCount int) layout.Dimensions {
	dotCol := p.TextTertiary
	haloCol := p.FillSecondary
	stateText := "未检测"
	stateBg, stateFg := p.StatusNeutralFill, p.StatusNeutralText
	switch {
	case !n.Enabled:
		stateText = "已停用"
	case st.Syncing:
		dotCol, haloCol = p.StatusInfoText, p.StatusInfoFill
		stateText = "同步中"
		stateBg, stateFg = p.StatusInfoFill, p.StatusInfoText
	case st.Online:
		dotCol, haloCol = p.StatusSafeText, p.StatusSafeFill
		stateText = "在线"
		stateBg, stateFg = p.StatusSafeFill, p.StatusSafeText
	case st.LastCheckedMs > 0:
		dotCol, haloCol = p.StatusDangerText, p.StatusDangerFill
		stateText = "离线"
		stateBg, stateFg = p.StatusDangerFill, p.StatusDangerText
	}

	return layout.Inset{Left: 16, Right: 16, Top: 12, Bottom: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				boxSz := gtx.Dp(34)
				return layout.Inset{Right: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					gtx.Constraints.Min = image.Pt(boxSz, boxSz)
					gtx.Constraints.Max = image.Pt(boxSz, boxSz)
					return drawSurfaceBoxStroke(gtx, p.FillSecondary, p.BorderSubtle, 0.5, 8, func(gtx layout.Context) layout.Dimensions {
						return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawHaloDot(gtx, 8, 18, dotCol, haloCol)
						})
					})
				})
			}),
			layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						var badges []layout.FlexChild
						badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, n.NodeName, 13, font.SemiBold, p.TextPrimary)
						}))
						badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return drawBadgePill(gtx, th, p, stateText, stateBg, stateFg)
							})
						}))
						if n.Platform != "" {
							badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, platformDisplayLabel(n.Platform), p.StatusNeutralFill, p.StatusNeutralText)
								})
							}))
						}
						if n.RoleMode != "" {
							rTxt, rBg, rFg := roleBadgeInfo(n.RoleMode, p)
							badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, rTxt, rBg, rFg)
								})
							}))
						}
						if n.RelayEnabled {
							badges = append(badges, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: 5}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return drawBadgePill(gtx, th, p, "中继", p.StatusInfoFill, p.StatusInfoText)
								})
							}))
						}
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx, badges...)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						meta := fmt.Sprintf("%s  ·  已缓存 %d 条  ·  上次同步 %s", n.HostPort, cachedCount, formatRelativeMs(n.LastSyncedAtMs))
						return layout.Inset{Top: 4}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineMono(gtx, th, meta, 10.5, font.Normal, p.TextSecondary)
						})
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						if st.LastError == "" {
							return layout.Dimensions{}
						}
						return layout.Inset{Top: 3}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, "最近异常: "+st.LastError, 10.5, font.Normal, p.StatusDangerText)
						})
					}),
				)
			}),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: 10, Right: 8}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawSwitch(gtx, p, u.getBtn(u.nodeToggleBtns, n.NodeID), n.Enabled)
				})
			}),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				lbl := "同步"
				if st.Syncing {
					lbl = "同步中…"
				}
				return layout.Inset{Right: 6}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawIconPillButton(gtx, th, p, u.getBtn(u.nodeSyncBtns, n.NodeID), iconRefresh, lbl, roleSecondary, true)
				})
			}),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return drawPillButton(gtx, th, p, u.getBtn(u.nodeUnpairBtns, n.NodeID), "解除配对", roleQuietDestructive, true)
			}),
		)
	})
}
