// SPDX-License-Identifier: MIT
package main

import (
	"flag"
	"fmt"
	"os"
	"runtime"
	"sync"
	"time"

	"gioui.org/app"
	"gioui.org/op"
	"gioui.org/unit"
	"gioui.org/widget/material"
)

func runWindowProcess() {
	addr := os.Getenv(envUIAddr)
	token := os.Getenv(envUIToken)
	if addr == "" || token == "" {
		fmt.Fprintln(os.Stderr, "PrismNode --window requires daemon IPC environment variables")
		os.Exit(1)
	}

	shaper, _ := loadShaper()
	th := material.NewTheme()
	th.Shaper = shaper
	th.Face = uiTypeface

	var (
		mu             sync.Mutex
		activeW        *app.Window
		winHWND        uintptr
		appliedDark    int = -1
		appliedIcon    bool
		lastToastAlive bool
	)

	type winChromeReq struct {
		hwnd    uintptr
		dark    bool
		setIcon bool
	}
	chromeCh := make(chan winChromeReq, 2)
	enqueueChrome := func(req winChromeReq) {
		select {
		case chromeCh <- req:
		default:
			// Keep the latest pending chrome request while preserving any pending icon update.
			select {
			case old := <-chromeCh:
				req.setIcon = req.setIcon || old.setIcon
			default:
			}
			select {
			case chromeCh <- req:
			default:
			}
		}
	}
	// Apply DWM attributes and WM_SETICON off Gio's Win32 event thread to avoid
	// deadlocking with synchronous Win32ViewEvent delivery.
	go func() {
		for req := range chromeCh {
			if req.hwnd == 0 {
				continue
			}
			if req.setIcon {
				applyWin32WindowIcon(req.hwnd)
			}
			applyWin32WindowChrome(req.hwnd, req.dark)
		}
	}()

	invalidate := func() {
		mu.Lock()
		w := activeW
		mu.Unlock()
		if w != nil {
			w.Invalidate()
		}
	}

	focusSelf := func() {
		mu.Lock()
		hwnd := winHWND
		w := activeW
		mu.Unlock()
		if hwnd != 0 {
			focusProcessWindow(os.Getpid())
		}
		if w != nil {
			w.Invalidate()
		}
	}

	client, err := NewRemoteNodeClient(addr, token, invalidate, focusSelf, func() {
		os.Exit(0)
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "PrismNode --window failed to connect to daemon: %v\n", err)
		os.Exit(1)
	}

	// Lightweight 1s ticker strictly for pairing countdown and toast auto-clear.
	go func() {
		ticker := time.NewTicker(time.Second)
		defer ticker.Stop()
		for range ticker.C {
			_, _, rem, _ := client.PairingSnapshot()
			toastAlive := client.CurrentToast() != ""
			if rem > 0 || toastAlive || lastToastAlive {
				lastToastAlive = toastAlive
				invalidate()
			}
		}
	}()

	widgets := newUIWidgets()
	go func() {
		w := &app.Window{}
		w.Option(
			app.Title("PrismNode · AI 会话同步节点"),
			app.Size(unit.Dp(1100), unit.Dp(720)),
			app.MinSize(unit.Dp(880), unit.Dp(580)),
		)
		mu.Lock()
		activeW = w
		mu.Unlock()

		var ops op.Ops
		for {
			switch e := w.Event().(type) {
			case app.Win32ViewEvent:
				if !e.Valid() {
					continue
				}
				mu.Lock()
				winHWND = e.HWND
				dark := resolvePalette(client.Config().Theme).IsDark
				needIcon := !appliedIcon && e.HWND != 0
				if needIcon {
					appliedIcon = true
				}
				want := 0
				if dark {
					want = 1
				}
				needDark := e.HWND != 0 && appliedDark != want
				if needDark {
					appliedDark = want
				}
				mu.Unlock()
				if needIcon || needDark {
					enqueueChrome(winChromeReq{hwnd: e.HWND, dark: dark, setIcon: needIcon})
				}
			case app.DestroyEvent:
				mu.Lock()
				activeW = nil
				mu.Unlock()
				minToTray := client.Config().MinimizeToTray
				if !minToTray {
					client.RequestQuit()
				}
				client.Close()
				// Exiting the --window process instantaneously releases 100% of
				// D3D11 VRAM, Gio caches, HICONs, and loaded CJK fonts to the OS kernel.
				os.Exit(0)
				return
			case app.FrameEvent:
				p := resolvePalette(client.Config().Theme)
				mu.Lock()
				hwnd := winHWND
				want := 0
				if p.IsDark {
					want = 1
				}
				needDark := hwnd != 0 && appliedDark != want
				if needDark {
					appliedDark = want
				}
				mu.Unlock()
				if needDark {
					enqueueChrome(winChromeReq{hwnd: hwnd, dark: p.IsDark, setIcon: false})
				}

				gtx := app.NewContext(&ops, e)
				widgets.layoutRoot(gtx, th, client)
				e.Frame(gtx.Ops)
			}
		}
	}()

	app.Main()
}

func runDaemonMode(minimized bool, dataDir, homeDir string) {
	var (
		mu       sync.Mutex
		quitting bool
		ipc      *uiIPCServer
		tray     *TrayController
		childMgr *windowProcessManager
		nodeApp  *NodeApp
	)
	quitCh := make(chan struct{})

	quit := func() {
		mu.Lock()
		if quitting {
			mu.Unlock()
			return
		}
		quitting = true
		mu.Unlock()
		if childMgr != nil {
			childMgr.terminate()
		}
		if ipc != nil {
			ipc.Close()
		}
		if nodeApp != nil {
			nodeApp.StopServer()
		}
		if tray != nil {
			tray.Close()
		}
		close(quitCh)
		os.Exit(0)
	}

	onChange := func() {
		if ipc != nil {
			ipc.Broadcast("state")
		}
		if tray != nil {
			tray.Refresh()
		}
	}

	var err error
	nodeApp, err = NewNodeApp(dataDir, homeDir, onChange)
	if err != nil {
		fmt.Fprintf(os.Stderr, "PrismNode init failed: %v\n", err)
		os.Exit(1)
	}
	nodeApp.SetOnQuit(quit)

	ipc, err = startUIIPCServer(nodeApp, quit)
	if err != nil {
		fmt.Fprintf(os.Stderr, "PrismNode UI IPC init failed: %v\n", err)
		os.Exit(1)
	}
	childMgr = newWindowProcessManager(ipc)

	if nodeApp.Config().AutoStartServer {
		_ = nodeApp.StartServer()
	}
	nodeApp.ScanAsync(false)

	if tc, terr := startSystemTray(nodeApp, childMgr.showWindow, quit); terr == nil {
		tray = tc
	} else {
		fmt.Fprintf(os.Stderr, "tray unavailable (falling back to single-process window): %v\n", terr)
		ipc.Close()
		runSingleProcessFallback(nodeApp, minimized)
		return
	}

	// Only broadcast state changes on toast expiry or active pairing countdown.
	// Tray tooltip updates are deduplicated inside TrayController.Refresh().
	go func() {
		ticker := time.NewTicker(time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-quitCh:
				return
			case <-ticker.C:
				_, _, rem, _ := nodeApp.PairingSnapshot()
				expired := nodeApp.ConsumeExpiredToast()
				if rem > 0 || expired {
					ipc.Broadcast("state")
				}
			}
		}
	}()

	if !minimized {
		childMgr.showWindow()
	}

	<-quitCh
}

func runSingleProcessFallback(nodeApp *NodeApp, minimized bool) {
	_ = minimized
	shaper, _ := loadShaper()
	th := material.NewTheme()
	th.Shaper = shaper
	th.Face = uiTypeface

	var (
		mu      sync.Mutex
		activeW *app.Window
	)
	prevChange := nodeApp.onChange
	nodeApp.onChange = func() {
		if prevChange != nil {
			prevChange()
		}
		mu.Lock()
		w := activeW
		mu.Unlock()
		if w != nil {
			w.Invalidate()
		}
	}

	go func() {
		ticker := time.NewTicker(time.Second)
		defer ticker.Stop()
		for range ticker.C {
			_, _, rem, _ := nodeApp.PairingSnapshot()
			if rem > 0 || nodeApp.ConsumeExpiredToast() || nodeApp.CurrentToast() != "" {
				mu.Lock()
				w := activeW
				mu.Unlock()
				if w != nil {
					w.Invalidate()
				}
			}
		}
	}()

	widgets := newUIWidgets()
	go func() {
		w := &app.Window{}
		w.Option(
			app.Title("PrismNode · AI 会话同步节点"),
			app.Size(unit.Dp(1100), unit.Dp(720)),
			app.MinSize(unit.Dp(880), unit.Dp(580)),
		)
		mu.Lock()
		activeW = w
		mu.Unlock()

		var ops op.Ops
		for {
			switch e := w.Event().(type) {
			case app.DestroyEvent:
				nodeApp.StopServer()
				os.Exit(0)
				return
			case app.FrameEvent:
				gtx := app.NewContext(&ops, e)
				widgets.layoutRoot(gtx, th, nodeApp)
				e.Frame(gtx.Ops)
			}
		}
	}()

	app.Main()
}

func main() {
	windowMode := flag.Bool("window", false, "run UI window subprocess")
	minimized := flag.Bool("minimized", false, "start hidden in system tray")
	dataDir := flag.String("data-dir", "", "override state directory")
	homeDir := flag.String("home-dir", "", "override home directory for session scanning")
	flag.Parse()

	if *windowMode {
		runWindowProcess()
		return
	}

	if runtime.GOOS == "darwin" {
		// On macOS, gogpu/systray conflicts with Gio's NSApplication loop; run single-process window.
		nodeApp, err := NewNodeApp(*dataDir, *homeDir, nil)
		if err != nil {
			fmt.Fprintf(os.Stderr, "PrismNode init failed: %v\n", err)
			os.Exit(1)
		}
		if nodeApp.Config().AutoStartServer {
			_ = nodeApp.StartServer()
		}
		nodeApp.ScanAsync(false)
		runSingleProcessFallback(nodeApp, *minimized)
		return
	}

	runDaemonMode(*minimized, *dataDir, *homeDir)
}
