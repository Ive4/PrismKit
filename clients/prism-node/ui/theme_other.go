// SPDX-License-Identifier: MIT
//go:build !windows

package main

import (
	"os/exec"
	"runtime"
	"strings"
)

func detectSystemDarkModeUncached() bool {
	switch runtime.GOOS {
	case "darwin":
		out, err := exec.Command("defaults", "read", "-g", "AppleInterfaceStyle").Output()
		return err == nil && strings.Contains(strings.ToLower(string(out)), "dark")
	default:
		out, err := exec.Command("gsettings", "get", "org.gnome.desktop.interface", "color-scheme").Output()
		return err == nil && strings.Contains(strings.ToLower(string(out)), "dark")
	}
}

func isFastSystemDarkMode() bool {
	return false
}

func extractWin32HWND(_ any) (uintptr, bool) {
	return 0, false
}

func applyWin32WindowChrome(_ uintptr, _ bool) {}

func applyWin32WindowIcon(_ uintptr) {}

func destroyWin32WindowIcons() {}

func focusProcessWindow(_ int) bool { return false }

func allowSetForegroundAny() {}
