// SPDX-License-Identifier: MIT
//go:build !windows

package main

import (
	"bytes"
	"os/exec"
	"runtime"
)

func copyToOSClipboard(text string) {
	var cmd *exec.Cmd
	switch runtime.GOOS {
	case "darwin":
		cmd = exec.Command("pbcopy")
	default:
		if _, err := exec.LookPath("wl-copy"); err == nil {
			cmd = exec.Command("wl-copy")
		} else if _, err := exec.LookPath("xclip"); err == nil {
			cmd = exec.Command("xclip", "-selection", "clipboard")
		}
	}
	if cmd == nil {
		return
	}
	cmd.Stdin = bytes.NewBufferString(text)
	_ = cmd.Run()
}
