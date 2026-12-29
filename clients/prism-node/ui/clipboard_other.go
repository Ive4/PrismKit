// SPDX-License-Identifier: MIT
//go:build !windows

package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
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

func readFromOSClipboard() string {
	var cmd *exec.Cmd
	switch runtime.GOOS {
	case "darwin":
		cmd = exec.Command("pbpaste")
	default:
		if _, err := exec.LookPath("wl-paste"); err == nil {
			cmd = exec.Command("wl-paste", "--no-newline")
		} else if _, err := exec.LookPath("xclip"); err == nil {
			cmd = exec.Command("xclip", "-selection", "clipboard", "-o")
		}
	}
	if cmd == nil {
		return ""
	}
	out, err := cmd.Output()
	if err != nil {
		return ""
	}
	return string(out)
}

func revealOSPath(target string) error {
	trimmed := strings.TrimSpace(target)
	if trimmed == "" {
		return os.ErrNotExist
	}
	cleaned := filepath.Clean(trimmed)
	info, err := os.Stat(cleaned)
	if err != nil {
		if os.IsNotExist(err) {
			return os.ErrNotExist
		}
		return err
	}
	switch runtime.GOOS {
	case "darwin":
		if info.IsDir() {
			return exec.Command("open", cleaned).Start()
		}
		return exec.Command("open", "-R", cleaned).Start()
	default:
		dir := cleaned
		if !info.IsDir() {
			dir = filepath.Dir(cleaned)
		}
		return exec.Command("xdg-open", dir).Start()
	}
}
