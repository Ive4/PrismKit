// SPDX-License-Identifier: MIT
//go:build !windows

package protocol

func platformTailscaleCLICandidates() []string {
	return []string{
		"/Applications/Tailscale.app/Contents/MacOS/Tailscale",
		"/opt/homebrew/bin/tailscale",
		"/usr/local/bin/tailscale",
		"/usr/bin/tailscale",
	}
}
