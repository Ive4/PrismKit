// SPDX-License-Identifier: MIT
//go:build !windows

package protocol

import (
	"os"
	"path/filepath"
)

func platformTailscaleCLICandidates() []string {
	out := []string{
		"/Applications/Tailscale.app/Contents/MacOS/Tailscale",
		"/opt/homebrew/bin/tailscale",
		"/usr/local/bin/tailscale",
		"/usr/bin/tailscale",
	}
	if cfgDir, err := os.UserConfigDir(); err == nil && cfgDir != "" {
		out = append(out, filepath.Join(cfgDir, "com.follow", "clash", "bin", "tailscale"))
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		out = append(out, filepath.Join(home, ".local", "share", "com.follow", "clash", "bin", "tailscale"))
	}
	return out
}
