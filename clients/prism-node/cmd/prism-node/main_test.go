// SPDX-License-Identifier: MIT
package main

import "testing"

func TestBeaconTailscaleIP(t *testing.T) {
	detectCalled := false
	detect := func() string {
		detectCalled = true
		return "100.64.1.1"
	}

	// Bound to Tailscale 2: uses bound IP and never calls detect.
	if got := beaconTailscaleIP("Tailscale 2", "100.64.2.9", detect); got != "100.64.2.9" {
		t.Fatalf("Tailscale 2: want 100.64.2.9, got %q", got)
	}
	if detectCalled {
		t.Fatalf("detect must not be called when bindIface is set")
	}

	// Bound to LAN: must not leak unrelated Tailscale IP.
	if got := beaconTailscaleIP("以太网", "192.168.11.123", detect); got != "" {
		t.Fatalf("LAN: want empty TailscaleIP, got %q", got)
	}
	if detectCalled {
		t.Fatalf("detect must not be called when bound to LAN")
	}

	// Bound to VPN (198.18.0.1): must not leak unrelated Tailscale IP.
	if got := beaconTailscaleIP("FlClash", "198.18.0.1", detect); got != "" {
		t.Fatalf("VPN: want empty TailscaleIP, got %q", got)
	}

	// Auto mode (empty bindIface): delegates to detect.
	if got := beaconTailscaleIP("", "0.0.0.0", detect); got != "100.64.1.1" {
		t.Fatalf("auto mode: want 100.64.1.1, got %q", got)
	}
	if !detectCalled {
		t.Fatalf("expected detect to be called in auto mode")
	}

	// Auto mode with nil detect returns empty.
	if got := beaconTailscaleIP("   ", "0.0.0.0", nil); got != "" {
		t.Fatalf("auto mode nil detect: want empty, got %q", got)
	}
}
