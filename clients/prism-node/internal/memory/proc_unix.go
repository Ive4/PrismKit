// SPDX-License-Identifier: MIT
//go:build !windows

package memory

import (
	"os/exec"
	"syscall"
)

func hideWindow(_ *exec.Cmd) {}

func setProcessGroup(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
}

func killProcessTree(cmd *exec.Cmd) {
	if cmd == nil || cmd.Process == nil {
		return
	}
	if err := syscall.Kill(-cmd.Process.Pid, syscall.SIGTERM); err != nil {
		_ = cmd.Process.Kill()
	}
}

func shellCommand(command string) (string, []string) {
	return "/bin/sh", []string{"-c", command}
}

func shellQuote(value string) string {
	out := "'"
	for i := 0; i < len(value); i++ {
		if value[i] == '\'' {
			out += `'\''`
		} else {
			out += string(value[i])
		}
	}
	return out + "'"
}
