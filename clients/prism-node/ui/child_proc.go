// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"os"
	"os/exec"
	"sync"
	"time"
)

type windowProcessManager struct {
	ipc     *uiIPCServer
	managed bool

	mu   sync.Mutex
	cmd  *exec.Cmd
	done chan struct{}
}

func newWindowProcessManager(ipc *uiIPCServer, managed bool) *windowProcessManager {
	return &windowProcessManager{ipc: ipc, managed: managed}
}

func (pm *windowProcessManager) showWindow() {
	pm.mu.Lock()
	if pm.cmd != nil && pm.cmd.Process != nil {
		pid := pm.cmd.Process.Pid
		pm.mu.Unlock()
		if pm.ipc != nil {
			pm.ipc.Broadcast("focus")
		}
		focusProcessWindow(pid)
		return
	}
	exe, err := os.Executable()
	if err != nil {
		pm.mu.Unlock()
		fmt.Fprintf(os.Stderr, "resolve executable failed: %v\n", err)
		return
	}
	cmd := exec.Command(exe, "--window")
	env := append(os.Environ(),
		envUIAddr+"="+pm.ipc.Addr(),
		envUIToken+"="+pm.ipc.Token(),
	)
	if pm.managed {
		env = append(env, envUIManaged+"=1")
	}
	cmd.Env = env
	if err := cmd.Start(); err != nil {
		pm.mu.Unlock()
		fmt.Fprintf(os.Stderr, "launch window process failed: %v\n", err)
		return
	}
	done := make(chan struct{})
	pm.cmd = cmd
	pm.done = done
	pm.mu.Unlock()

	go func() {
		_ = cmd.Wait()
		pm.mu.Lock()
		if pm.cmd == cmd {
			pm.cmd = nil
			pm.done = nil
		}
		pm.mu.Unlock()
		close(done)
	}()
}

func (pm *windowProcessManager) terminate() {
	pm.mu.Lock()
	cmd := pm.cmd
	done := pm.done
	pm.mu.Unlock()
	if cmd == nil || cmd.Process == nil {
		return
	}
	if pm.ipc != nil {
		pm.ipc.Broadcast("quit")
	}
	select {
	case <-done:
		return
	case <-time.After(600 * time.Millisecond):
	}
	_ = cmd.Process.Kill()
	select {
	case <-done:
	case <-time.After(500 * time.Millisecond):
	}
}
