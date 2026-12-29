// SPDX-License-Identifier: MIT
//go:build !darwin

package main

import (
	"fmt"
	"runtime"
	"sync"

	"github.com/gogpu/systray"
)

type TrayController struct {
	app         UIController
	onShow      func()
	onQuit      func()
	mu          sync.Mutex
	tray        *systray.SystemTray
	statusEl    *systray.MenuItem
	toggleEl    *systray.MenuItem
	lastInit    bool
	lastRunning bool
	lastPort    int
	closed      bool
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
		menu.Add("生成配对码并复制链接", func() {
			go func() {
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
		tc.toggleEl = toggleEl
		tc.mu.Unlock()

		tray.SetIcon(platformTrayIcon()).
			SetTooltip("PrismNode · AI 会话同步节点").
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

func (tc *TrayController) refreshMenuItems(force bool) {
	if tc == nil {
		return
	}
	running, port, _, _, _, _ := tc.app.StatusSnapshot()
	tc.mu.Lock()
	defer tc.mu.Unlock()
	if tc.closed {
		return
	}
	if !force && tc.lastInit && tc.lastRunning == running && tc.lastPort == port {
		return
	}
	if tc.statusEl != nil {
		if running {
			tc.statusEl.SetLabel(fmt.Sprintf("运行中 · :%d", port))
		} else {
			tc.statusEl.SetLabel("服务已停止")
		}
	}
	if tc.toggleEl != nil {
		if running {
			tc.toggleEl.SetLabel("停止节点服务")
		} else {
			tc.toggleEl.SetLabel("启动节点服务")
		}
	}
}

func (tc *TrayController) Refresh() {
	if tc == nil {
		return
	}
	running, port, _, _, _, _ := tc.app.StatusSnapshot()
	tc.mu.Lock()
	if tc.closed || (tc.lastInit && tc.lastRunning == running && tc.lastPort == port) {
		tc.mu.Unlock()
		return
	}
	tc.lastInit = true
	tc.lastRunning = running
	tc.lastPort = port
	tray := tc.tray
	statusEl := tc.statusEl
	toggleEl := tc.toggleEl
	tc.mu.Unlock()

	if statusEl != nil {
		if running {
			statusEl.SetLabel(fmt.Sprintf("运行中 · :%d", port))
		} else {
			statusEl.SetLabel("服务已停止")
		}
	}
	if toggleEl != nil {
		if running {
			toggleEl.SetLabel("停止节点服务")
		} else {
			toggleEl.SetLabel("启动节点服务")
		}
	}
	if tray != nil {
		if running {
			tray.SetTooltip(fmt.Sprintf("PrismNode · 运行中 :%d", port))
		} else {
			tray.SetTooltip("PrismNode · 已停止")
		}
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
