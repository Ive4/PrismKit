// SPDX-License-Identifier: MIT
//go:build windows

package memory

import (
	"os/exec"
	"strconv"
	"strings"
	"syscall"
)

func hideWindow(cmd *exec.Cmd) {
	if cmd.SysProcAttr == nil {
		cmd.SysProcAttr = &syscall.SysProcAttr{}
	}
	cmd.SysProcAttr.HideWindow = true
	cmd.SysProcAttr.CreationFlags |= 0x08000000 // CREATE_NO_WINDOW
}

func setProcessGroup(cmd *exec.Cmd) {
	hideWindow(cmd)
}

func killProcessTree(cmd *exec.Cmd) {
	if cmd == nil || cmd.Process == nil {
		return
	}
	tk := exec.Command("taskkill", "/T", "/F", "/PID", strconv.Itoa(cmd.Process.Pid))
	hideWindow(tk)
	if err := tk.Run(); err != nil {
		_ = cmd.Process.Kill()
	}
}

func shellCommand(command string) (string, []string) {
	return "cmd.exe", []string{"/C", command}
}

func shellQuote(value string) string {
	return `"` + strings.ReplaceAll(value, `"`, `""`) + `"`
}
