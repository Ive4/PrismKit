// SPDX-License-Identifier: MIT
//go:build !darwin

package main

import (
	"fmt"
	"runtime"
	"sync"

	"github.com/gogpu/systray"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
)

type traySnapKey struct {
	init          bool
	roleMode      string
	workerRunning bool
	workerPort    int
	gwRunning     bool
	gwPort        int
	syncing       bool
}

type TrayController struct {
	app      UIController
	onShow   func()
	onQuit   func()
	mu       sync.Mutex
	tray     *systray.SystemTray
	statusEl *systray.MenuItem
	syncEl   *systray.MenuItem
	pairEl   *systray.MenuItem
	toggleEl *systray.MenuItem
	last     traySnapKey
	closed   bool
}

func roleDisplayShort(role string) string {
	switch role {
	case config.RoleMaster:
		return "Master"
	case config.RoleMultiMaster:
		return "多 Master"
	default:
		return "Node"
	}
}

func startSystemTray(app UIController, onShow func(), onQuit func()) (*TrayController, error) {
	tc := &TrayController{
		app:    app,
		onShow: onShow,
		onQuit: onQuit,
	}
	ready := make(chan error, 1)
	go func() {
		// Windows Shell_NotifyIconW requires the HWND and GetMessageW loop on the same OS thread.
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()

		tray, err := systray.New(&systray.Options{ID: "prism-node"})
		if err != nil {
			ready <- err
			return
		}
		menu := systray.NewMenu()
		statusEl := menu.Add("PrismNode · 初始化中", nil)
		statusEl.SetDisabled(true)
		menu.AddSeparator()
		menu.Add("显示主窗口", func() {
			if tc.onShow != nil {
				tc.onShow()
			}
		})
		syncEl := menu.Add("立即同步全部节点", func() {
			go func() {
				cfg := tc.app.Config()
				if cfg.IsMaster() {
					tc.app.ShowToast("正在同步本地与远端节点会话…")
					n, err := tc.app.SyncAllNodes(false, false)
					if err != nil {
						tc.app.ShowToast("同步完成（部分异常）: " + err.Error())
					} else {
						tc.app.ShowToast(fmt.Sprintf("同步完成，更新 %d 条会话", n))
					}
				} else {
					tc.app.ScanAsync(false)
					tc.app.ShowToast("正在扫描本地 AI 会话…")
				}
				tc.Refresh()
			}()
		})
		pairEl := menu.Add("生成配对码并复制链接", func() {
			go func() {
				cfg := tc.app.Config()
				if cfg.RoleMode == config.RoleMaster {
					tc.app.ShowToast("当前为 Master 模式，请先切换为 Node 或多 Master")
					if tc.onShow != nil {
						tc.onShow()
					}
					return
				}
				if code, uri, err := tc.app.GeneratePairingTicket(); err == nil {
					copyToOSClipboard(uri)
					tc.app.ShowToast(fmt.Sprintf("已生成配对码 %s 并复制 URI", code))
				}
				if tc.onShow != nil {
					tc.onShow()
				}
			}()
		})
		toggleEl := menu.Add("停止节点服务", func() {
			go func() {
				cfg := tc.app.Config()
				if cfg.RoleMode == config.RoleMaster {
					snap := tc.app.HubStatus()
					if snap.GatewayRunning {
						tc.app.StopGatewayServer()
						tc.app.ShowToast("本机网关已停止")
					} else {
						if err := tc.app.StartGatewayServer(); err != nil {
							tc.app.ShowToast("网关启动失败: " + err.Error())
						} else {
							tc.app.ShowToast("本机网关已启动")
						}
					}
				} else {
					running, _, _, _, _, _ := tc.app.StatusSnapshot()
					if running {
						tc.app.StopServer()
						tc.app.ShowToast("节点服务已停止")
					} else {
						if err := tc.app.StartServer(); err != nil {
							tc.app.ShowToast("启动失败: " + err.Error())
						} else {
							tc.app.ShowToast("节点服务已启动")
						}
					}
				}
				tc.Refresh()
			}()
		})
		menu.Add("立即扫描本地会话", func() {
			tc.app.ScanAsync(false)
			tc.app.ShowToast("正在扫描本地 AI 会话…")
		})
		menu.AddSeparator()
		menu.Add("退出 PrismNode", func() {
			if tc.onQuit != nil {
				go tc.onQuit()
			}
		})

		tc.mu.Lock()
		tc.tray = tray
		tc.statusEl = statusEl
		tc.syncEl = syncEl
		tc.pairEl = pairEl
		tc.toggleEl = toggleEl
		tc.mu.Unlock()

		tray.SetIcon(platformTrayIcon()).
			SetTooltip("PrismNode · AI 会话工作台").
			SetMenu(menu).
			OnClick(func() {
				if tc.onShow != nil {
					tc.onShow()
				}
			}).
			OnMenuOpen(func() {
				tc.refreshMenuItems(true)
			}).
			Show()

		tc.Refresh()
		ready <- nil
		_ = tray.Run()
	}()

	if err := <-ready; err != nil {
		return nil, err
	}
	return tc, nil
}

func (tc *TrayController) buildStatusAndTooltip(k traySnapKey) (statusLabel, syncLabel, toggleLabel, tooltip string, pairDisabled bool) {
	roleLabel := roleDisplayShort(k.roleMode)
	isMaster := k.roleMode == config.RoleMaster || k.roleMode == config.RoleMultiMaster
	isWorker := k.roleMode == config.RoleNode || k.roleMode == config.RoleMultiMaster

	switch k.roleMode {
	case config.RoleMaster:
		if k.gwRunning {
			statusLabel = fmt.Sprintf("%s · 网关 :%d", roleLabel, k.gwPort)
			tooltip = fmt.Sprintf("PrismNode · %s (网关 :%d)", roleLabel, k.gwPort)
			toggleLabel = "停止本机网关"
		} else {
			statusLabel = fmt.Sprintf("%s · 网关已停止", roleLabel)
			tooltip = fmt.Sprintf("PrismNode · %s (网关已停止)", roleLabel)
			toggleLabel = "启动本机网关"
		}
		pairDisabled = true
	case config.RoleMultiMaster:
		var parts []string
		if k.workerRunning {
			parts = append(parts, fmt.Sprintf("节点 :%d", k.workerPort))
		} else {
			parts = append(parts, "节点停用")
		}
		if k.gwRunning {
			parts = append(parts, fmt.Sprintf("网关 :%d", k.gwPort))
		}
		statusLabel = fmt.Sprintf("%s · %s", roleLabel, fmt.Sprintf("%s", joinSlash(parts)))
		tooltip = "PrismNode · " + statusLabel
		if k.workerRunning {
			toggleLabel = "停止节点服务"
		} else {
			toggleLabel = "启动节点服务"
		}
	default:
		if k.workerRunning {
			statusLabel = fmt.Sprintf("%s · 运行中 :%d", roleLabel, k.workerPort)
			tooltip = fmt.Sprintf("PrismNode · %s :%d", roleLabel, k.workerPort)
			toggleLabel = "停止节点服务"
		} else {
			statusLabel = fmt.Sprintf("%s · 服务已停止", roleLabel)
			tooltip = "PrismNode · 已停止"
			toggleLabel = "启动节点服务"
		}
	}

	if isMaster {
		if k.syncing {
			syncLabel = "正在同步全部节点…"
		} else {
			syncLabel = "立即同步全部节点"
		}
	} else {
		syncLabel = "刷新本地会话索引"
	}
	if !isWorker {
		pairDisabled = true
	}
	return
}

func joinSlash(parts []string) string {
	if len(parts) == 0 {
		return ""
	}
	out := parts[0]
	for i := 1; i < len(parts); i++ {
		out += " / " + parts[i]
	}
	return out
}

func (tc *TrayController) currentSnapKey() traySnapKey {
	snap := tc.app.HubStatus()
	return traySnapKey{
		init:          true,
		roleMode:      snap.RoleMode,
		workerRunning: snap.WorkerRunning,
		workerPort:    snap.WorkerPort,
		gwRunning:     snap.GatewayRunning,
		gwPort:        snap.GatewayPort,
		syncing:       snap.Syncing,
	}
}

func (tc *TrayController) refreshMenuItems(force bool) {
	if tc == nil {
		return
	}
	next := tc.currentSnapKey()
	tc.mu.Lock()
	if tc.closed || (!force && tc.last == next) {
		tc.mu.Unlock()
		return
	}
	tc.last = next
	statusEl := tc.statusEl
	syncEl := tc.syncEl
	pairEl := tc.pairEl
	toggleEl := tc.toggleEl
	tc.mu.Unlock()

	statusLabel, syncLabel, toggleLabel, _, pairDisabled := tc.buildStatusAndTooltip(next)
	if statusEl != nil {
		statusEl.SetLabel(statusLabel)
	}
	if syncEl != nil {
		syncEl.SetLabel(syncLabel)
	}
	if pairEl != nil {
		pairEl.SetDisabled(pairDisabled)
	}
	if toggleEl != nil {
		toggleEl.SetLabel(toggleLabel)
	}
}

func (tc *TrayController) Refresh() {
	if tc == nil {
		return
	}
	next := tc.currentSnapKey()
	tc.mu.Lock()
	if tc.closed || tc.last == next {
		tc.mu.Unlock()
		return
	}
	tc.last = next
	tray := tc.tray
	statusEl := tc.statusEl
	syncEl := tc.syncEl
	pairEl := tc.pairEl
	toggleEl := tc.toggleEl
	tc.mu.Unlock()

	statusLabel, syncLabel, toggleLabel, tooltip, pairDisabled := tc.buildStatusAndTooltip(next)
	if statusEl != nil {
		statusEl.SetLabel(statusLabel)
	}
	if syncEl != nil {
		syncEl.SetLabel(syncLabel)
	}
	if pairEl != nil {
		pairEl.SetDisabled(pairDisabled)
	}
	if toggleEl != nil {
		toggleEl.SetLabel(toggleLabel)
	}
	if tray != nil {
		tray.SetTooltip(tooltip)
	}
}

func (tc *TrayController) Close() {
	if tc == nil {
		return
	}
	tc.mu.Lock()
	if tc.closed {
		tc.mu.Unlock()
		return
	}
	tc.closed = true
	tray := tc.tray
	tc.mu.Unlock()
	if tray != nil {
		tray.Remove()
	}
}
