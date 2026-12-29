// SPDX-License-Identifier: MIT
package main

import (
	"flag"
	"fmt"
	"os"
	"sync"
	"time"

	"gioui.org/app"
	"gioui.org/op"
	"gioui.org/unit"
	"gioui.org/widget/material"
)

type windowManager struct {
	nodeApp  *NodeApp
	shaper   *material.Theme
	tray     *TrayController
	mu       sync.Mutex
	activeW  *app.Window
	openCh   chan struct{}
	quitting bool
}

func (wm *windowManager) requestOpen() {
	select {
	case wm.openCh <- struct{}{}:
	default:
	}
	wm.mu.Lock()
	w := wm.activeW
	wm.mu.Unlock()
	if w != nil {
		w.Invalidate()
	}
}

func (wm *windowManager) invalidate() {
	wm.mu.Lock()
	w := wm.activeW
	wm.mu.Unlock()
	if w != nil {
		w.Invalidate()
	}
	if wm.tray != nil {
		wm.tray.Refresh()
	}
}

func (wm *windowManager) quit() {
	wm.mu.Lock()
	if wm.quitting {
		wm.mu.Unlock()
		return
	}
	wm.quitting = true
	wm.mu.Unlock()
	wm.nodeApp.StopServer()
	if wm.tray != nil {
		wm.tray.Close()
	}
	os.Exit(0)
}

func (wm *windowManager) runWindowLoop() {
	widgets := newUIWidgets()
	for {
		w := &app.Window{}
		w.Option(
			app.Title("PrismNode · AI 会话同步节点"),
			app.Size(unit.Dp(980), unit.Dp(660)),
			app.MinSize(unit.Dp(820), unit.Dp(540)),
		)
		wm.mu.Lock()
		wm.activeW = w
		wm.mu.Unlock()

		var ops op.Ops
		for {
			switch e := w.Event().(type) {
			case app.DestroyEvent:
				wm.mu.Lock()
				wm.activeW = nil
				wm.mu.Unlock()
				if !wm.nodeApp.Config().MinimizeToTray || wm.tray == nil {
					wm.quit()
					return
				}
				// Wait until tray asks to reopen the window.
				<-wm.openCh
				goto nextWindow
			case app.FrameEvent:
				gtx := app.NewContext(&ops, e)
				widgets.layoutRoot(gtx, wm.shaper, wm.nodeApp)
				e.Frame(gtx.Ops)
			}
		}
	nextWindow:
	}
}

func main() {
	minimized := flag.Bool("minimized", false, "start hidden in system tray")
	dataDir := flag.String("data-dir", "", "override state directory")
	homeDir := flag.String("home-dir", "", "override home directory for session scanning")
	flag.Parse()

	shaper, _ := loadShaper()
	th := material.NewTheme()
	th.Shaper = shaper

	wm := &windowManager{
		shaper: th,
		openCh: make(chan struct{}, 1),
	}

	nodeApp, err := NewNodeApp(*dataDir, *homeDir, func() {
		wm.invalidate()
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "PrismNode init failed: %v\n", err)
		os.Exit(1)
	}
	wm.nodeApp = nodeApp

	if nodeApp.Config().AutoStartServer {
		_ = nodeApp.StartServer()
	}
	nodeApp.ScanAsync(false)

	// Start system tray (non-blocking; gracefully degrades on headless Linux).
	if tc, err := startSystemTray(nodeApp, wm.requestOpen, wm.quit); err == nil {
		wm.tray = tc
	} else {
		fmt.Fprintf(os.Stderr, "tray unavailable (continuing with window): %v\n", err)
	}

	// 1s ticker to update pairing countdown & auto-clear toast.
	go func() {
		ticker := time.NewTicker(time.Second)
		defer ticker.Stop()
		for range ticker.C {
			_, _, rem, _ := nodeApp.PairingSnapshot()
			if rem > 0 || nodeApp.CurrentToast() != "" {
				wm.invalidate()
			}
		}
	}()

	go func() {
		if *minimized && wm.tray != nil {
			<-wm.openCh
		}
		wm.runWindowLoop()
	}()

	app.Main()
}
