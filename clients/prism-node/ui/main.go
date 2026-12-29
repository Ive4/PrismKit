// SPDX-License-Identifier: MIT
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"gioui.org/app"
	"gioui.org/io/system"
	"gioui.org/op"
	"gioui.org/unit"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/instance"
)

type launchOpts struct {
	minimized         bool
	managedByPrismKit bool
	role              string
	gatewayPort       int
	workerPort        int
	dataDir           string
	homeDir           string
}

func resolveLaunchOverrides(opts launchOpts) (role string, gatewayPort int, workerPort int) {
	role = strings.TrimSpace(opts.role)
	if role == "" {
		role = strings.TrimSpace(os.Getenv("PRISMNODE_ROLE"))
	}
	gatewayPort = opts.gatewayPort
	if gatewayPort <= 0 {
		if raw := strings.TrimSpace(os.Getenv("PRISMNODE_GATEWAY_PORT")); raw != "" {
			if v, err := strconv.Atoi(raw); err == nil && v >= 1024 && v <= 65535 {
				gatewayPort = v
			}
		}
	}
	workerPort = opts.workerPort
	if workerPort <= 0 {
		if raw := strings.TrimSpace(os.Getenv("PRISMNODE_WORKER_PORT")); raw != "" {
			if v, err := strconv.Atoi(raw); err == nil && v >= 1024 && v <= 65535 {
				workerPort = v
			}
		}
	}
	return role, gatewayPort, workerPort
}

func applyLaunchOverrides(nodeApp *NodeApp, opts launchOpts) {
	role, gatewayPort, workerPort := resolveLaunchOverrides(opts)
	if role != "" || gatewayPort > 0 || workerPort > 0 {
		_ = nodeApp.UpdateConfig(func(c *config.NodeConfig) {
			if role != "" {
				c.RoleMode = config.NormalizeRoleMode(role)
			}
			if gatewayPort > 0 {
				c.GatewayPort = gatewayPort
				c.GatewayEnabled = true
			}
			if workerPort > 0 {
				c.Port = workerPort
			}
		})
	}
}

func runWindowProcess() {
	addr := os.Getenv(envUIAddr)
	token := os.Getenv(envUIToken)
	managed := os.Getenv(envUIManaged) == "1"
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

	widgets := newUIWidgets(invalidate)
	go func() {
		w := &app.Window{}
		w.Option(
			app.Title("PrismKit · AI 中枢"),
			app.Size(unit.Dp(1180), unit.Dp(740)),
			app.MinSize(unit.Dp(980), unit.Dp(620)),
		)
		mu.Lock()
		activeW = w
		mu.Unlock()

		var ops op.Ops
		for {
			ev := w.Event()
			if hwnd, ok := extractWin32HWND(ev); ok {
				mu.Lock()
				winHWND = hwnd
				dark := resolvePalette(client.Config().Theme).IsDark
				needIcon := !appliedIcon && hwnd != 0
				if needIcon {
					appliedIcon = true
				}
				want := 0
				if dark {
					want = 1
				}
				needDark := hwnd != 0 && appliedDark != want
				if needDark {
					appliedDark = want
				}
				mu.Unlock()
				if needIcon || needDark {
					enqueueChrome(winChromeReq{hwnd: hwnd, dark: dark, setIcon: needIcon})
				}
				continue
			}
			switch e := ev.(type) {
			case app.DestroyEvent:
				mu.Lock()
				activeW = nil
				mu.Unlock()
				if !managed && !client.Config().MinimizeToTray {
					client.RequestQuit()
				}
				client.Close()
				// Exiting the --window process instantaneously releases 100% of
				// GPU VRAM, Gio caches, HICONs, and loaded CJK fonts to the OS kernel.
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

func runDaemonMode(opts launchOpts, guard *instance.Guard) {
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
			_ = nodeApp.Close()
		}
		if tray != nil {
			tray.Close()
		}
		guard.Release()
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
	nodeApp, err = NewNodeApp(opts.dataDir, opts.homeDir, onChange)
	if err != nil {
		fmt.Fprintf(os.Stderr, "PrismNode init failed: %v\n", err)
		os.Exit(1)
	}
	nodeApp.SetOnQuit(quit)
	applyLaunchOverrides(nodeApp, opts)

	ipc, err = startUIIPCServer(nodeApp, quit)
	if err != nil {
		fmt.Fprintf(os.Stderr, "PrismNode UI IPC init failed: %v\n", err)
		os.Exit(1)
	}
	childMgr = newWindowProcessManager(ipc, opts.managedByPrismKit)
	// A second launch of the app activates this instance instead of starting another one.
	if err := guard.ServeActivation(childMgr.showWindow); err != nil {
		fmt.Fprintf(os.Stderr, "PrismNode single-instance activation unavailable: %v\n", err)
	}

	showWindowFn := func() error {
		childMgr.showWindow()
		return nil
	}
	nodeApp.SetControlCallbacks(true, showWindowFn, quit)

	// Handle OS termination signals cleanly (important when hosted by macOS PrismKit.app).
	sigCh := make(chan os.Signal, 2)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	go func() {
		select {
		case <-sigCh:
			quit()
		case <-quitCh:
		}
	}()

	cfg := nodeApp.Config()
	if err := nodeApp.Start(context.Background()); err != nil {
		fmt.Fprintf(os.Stderr, "PrismNode start warning: %v\n", err)
	}
	if !cfg.AutoStartServer && (cfg.RoleMode == config.RoleNode || cfg.RoleMode == config.RoleMultiMaster) {
		nodeApp.StopServer()
	}
	// When hosted by macOS PrismKit.app, always ensure the loopback gateway is listening
	// so /v1/control/open-ui, /v1/control/health, and /v1/control/shutdown remain reachable.
	if opts.managedByPrismKit && !nodeApp.HubStatus().GatewayRunning {
		_ = nodeApp.StartGatewayServer()
	}

	nodeApp.ScanAsync(false)
	if cfg.IsMaster() {
		go nodeApp.CheckNodesHealth(true)
	}

	if !opts.managedByPrismKit {
		if tc, terr := startSystemTray(nodeApp, childMgr.showWindow, quit); terr == nil {
			tray = tc
		} else {
			fmt.Fprintf(os.Stderr, "tray unavailable (falling back to single-process window): %v\n", terr)
			ipc.Close()
			runSingleProcessFallback(nodeApp, opts.minimized, guard)
			return
		}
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
				flChanged := nodeApp.PollFlClashInboundChange()
				if rem > 0 || expired || flChanged {
					ipc.Broadcast("state")
				}
			}
		}
	}()

	if !opts.minimized && !opts.managedByPrismKit {
		childMgr.showWindow()
	}

	<-quitCh
}

func runSingleProcessFallback(nodeApp *NodeApp, minimized bool, guard *instance.Guard) {
	_ = minimized
	shaper, _ := loadShaper()
	th := material.NewTheme()
	th.Shaper = shaper
	th.Face = uiTypeface

	var (
		mu      sync.Mutex
		activeW *app.Window
	)
	invalidate := func() {
		mu.Lock()
		w := activeW
		mu.Unlock()
		if w != nil {
			w.Invalidate()
		}
	}

	nodeApp.SetOnChange(invalidate)
	raise := func() {
		mu.Lock()
		w := activeW
		mu.Unlock()
		if w != nil {
			w.Perform(system.ActionRaise)
			w.Invalidate()
		}
		focusProcessWindow(os.Getpid())
	}
	guard.SetOnActivate(raise)
	if err := guard.ServeActivation(raise); err != nil {
		fmt.Fprintf(os.Stderr, "PrismNode single-instance activation unavailable: %v\n", err)
	}
	nodeApp.SetControlCallbacks(true, func() error {
		raise()
		return nil
	}, func() {
		_ = nodeApp.Close()
		guard.Release()
		os.Exit(0)
	})

	go func() {
		ticker := time.NewTicker(time.Second)
		defer ticker.Stop()
		for range ticker.C {
			_, _, rem, _ := nodeApp.PairingSnapshot()
			flChanged := nodeApp.PollFlClashInboundChange()
			if rem > 0 || nodeApp.ConsumeExpiredToast() || nodeApp.CurrentToast() != "" || flChanged {
				invalidate()
			}
		}
	}()

	widgets := newUIWidgets(invalidate)
	go func() {
		w := &app.Window{}
		w.Option(
			app.Title("PrismKit · AI 中枢"),
			app.Size(unit.Dp(1180), unit.Dp(740)),
			app.MinSize(unit.Dp(980), unit.Dp(620)),
		)
		mu.Lock()
		activeW = w
		mu.Unlock()

		var ops op.Ops
		for {
			switch e := w.Event().(type) {
			case app.DestroyEvent:
				_ = nodeApp.Close()
				guard.Release()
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
	_ = flag.Bool("daemon", false, "run background daemon mode")
	managedByPrismKit := flag.Bool("managed-by-prismkit", false, "run daemon without system tray for PrismKit.app thin shell")
	role := flag.String("role", "", "override role mode (node, master, multi_master)")
	gatewayPort := flag.Int("gateway-port", 0, "override loopback gateway port")
	workerPort := flag.Int("port", 0, "override worker listen port")
	dataDir := flag.String("data-dir", "", "override state directory")
	homeDir := flag.String("home-dir", "", "override home directory for session scanning")
	flag.Parse()

	if *windowMode {
		runWindowProcess()
		return
	}

	opts := launchOpts{
		minimized:         *minimized,
		managedByPrismKit: *managedByPrismKit,
		role:              *role,
		gatewayPort:       *gatewayPort,
		workerPort:        *workerPort,
		dataDir:           *dataDir,
		homeDir:           *homeDir,
	}

	// Single instance per data directory: a second launch focuses the running
	// instance's window and exits instead of spawning another daemon/tray icon.
	guard, err := instance.Acquire(opts.dataDir, instance.KindUI)
	if errors.Is(err, instance.ErrAlreadyRunning) {
		os.Exit(handleSecondInstance(opts))
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "PrismNode single-instance lock unavailable: %v\n", err)
		guard = nil
	}

	// When --managed-by-prismkit is set (including on macOS!), run daemon mode without tray
	// so PrismKit.app owns the menu bar and opens Gio windows on demand via /v1/control/open-ui.
	if opts.managedByPrismKit {
		runDaemonMode(opts, guard)
		return
	}

	if runtime.GOOS == "darwin" {
		// Standalone macOS preview without PrismKit.app: run single-process window.
		nodeApp, err := NewNodeApp(opts.dataDir, opts.homeDir, nil)
		if err != nil {
			fmt.Fprintf(os.Stderr, "PrismNode init failed: %v\n", err)
			guard.Release()
			os.Exit(1)
		}
		applyLaunchOverrides(nodeApp, opts)
		cfg := nodeApp.Config()
		_ = nodeApp.Start(context.Background())
		if !cfg.AutoStartServer && (cfg.RoleMode == config.RoleNode || cfg.RoleMode == config.RoleMultiMaster) {
			nodeApp.StopServer()
		}
		nodeApp.ScanAsync(false)
		if cfg.IsMaster() {
			go nodeApp.CheckNodesHealth(true)
		}
		runSingleProcessFallback(nodeApp, opts.minimized, guard)
		return
	}

	runDaemonMode(opts, guard)
}

// handleSecondInstance runs when another prism-node process already owns the
// data directory. It asks that instance to show its window and returns the exit code.
func handleSecondInstance(opts launchOpts) int {
	if opts.managedByPrismKit {
		fmt.Fprintln(os.Stderr, "PrismNode is already running; managed launch skipped")
		return 0
	}
	// Let the running instance take the foreground (Windows foreground-lock rules).
	allowSetForegroundAny()
	info, err := instance.Activate(opts.dataDir, 3*time.Second)
	if err == nil {
		return 0
	}
	if errors.Is(err, instance.ErrNotActivatable) {
		fmt.Fprintf(os.Stderr, "PrismNode: prism-node %s (pid %d) is already running for this data directory\n", info.Kind, info.PID)
	} else {
		fmt.Fprintf(os.Stderr, "PrismNode is already running but could not be activated: %v\n", err)
	}
	return 1
}
