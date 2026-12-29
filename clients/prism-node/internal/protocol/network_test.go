// SPDX-License-Identifier: MIT
package protocol

import (
	"net/netip"
	"strings"
	"testing"
)

func mustAddrSlice(ips ...string) []netip.Addr {
	out := make([]netip.Addr, 0, len(ips))
	for _, s := range ips {
		out = append(out, netip.MustParseAddr(s))
	}
	return out
}

func TestClassifyAndSortInterfaces(t *testing.T) {
	raws := []rawNetworkInterface{
		{Name: "lo0", IsUp: true, IsLoopback: true, IPv4Addrs: mustAddrSlice("127.0.0.1")},
		{Name: "empty-nic", IsUp: true, IPv4Addrs: nil},
		{Name: "Ethernet", IsUp: true, IPv4Addrs: mustAddrSlice("192.168.1.50")},
		{Name: "Tailscale", IsUp: true, IPv4Addrs: mustAddrSlice("169.254.12.34")},
		{Name: "Tailscale 2", IsUp: true, IPv4Addrs: mustAddrSlice("169.254.8.1", "100.64.2.9")},
		{Name: "FlClash", IsUp: true, IPv4Addrs: mustAddrSlice("198.18.0.1")},
		{Name: "wg0", IsUp: true, IPv4Addrs: mustAddrSlice("10.10.0.2")},
		{Name: "DownTS", IsUp: false, IPv4Addrs: mustAddrSlice("100.64.9.9")},
		{Name: "PublicNIC", IsUp: true, IPv4Addrs: mustAddrSlice("203.0.113.10")},
		{Name: "Wi-Fi", IsUp: true, IPv4Addrs: mustAddrSlice("172.16.5.2")},
		{Name: "tailscale-alt", IsUp: true, IPv4Addrs: mustAddrSlice("100.100.1.5")},
	}

	got := classifyInterfaces(raws)
	// Loopback and empty-nic should be skipped.
	if len(got) != 9 {
		t.Fatalf("expected 9 interfaces, got %d: %+v", len(got), got)
	}

	wantOrder := []string{
		"Tailscale 2",   // rank 0: routable tailscale
		"tailscale-alt", // rank 0: routable tailscale
		"FlClash",       // rank 1: vpn (198.18.0.0/15 + keyword)
		"wg0",           // rank 1: vpn (RFC1918 + wg keyword)
		"Ethernet",      // rank 2: lan
		"Wi-Fi",         // rank 2: lan
		"DownTS",        // rank 3: down
		"PublicNIC",     // rank 3: other
		"Tailscale",     // rank 3: link-local
	}
	for i, want := range wantOrder {
		if got[i].Name != want {
			t.Fatalf("index %d: want %q, got %q (full=%+v)", i, want, got[i].Name, got)
		}
	}

	// Verify Tailscale 2 picked 100.64.2.9 over 169.254.8.1 and retained both.
	ts2 := got[0]
	if ts2.IPv4 != "100.64.2.9" || ts2.Kind != "tailscale" || !ts2.IsTailscale || ts2.IsLinkLocal {
		t.Fatalf("unexpected Tailscale 2 info: %+v", ts2)
	}
	if len(ts2.IPv4Addrs) != 2 {
		t.Fatalf("expected 2 IPv4Addrs on Tailscale 2, got %v", ts2.IPv4Addrs)
	}

	// Verify FlClash and wg0 are classified as vpn.
	if got[2].Kind != "vpn" || got[3].Kind != "vpn" {
		t.Fatalf("expected vpn kind for FlClash and wg0, got %q and %q", got[2].Kind, got[3].Kind)
	}

	// Verify disconnected Tailscale with 169.254.x.x is marked link-local and tailscale.
	tsDisc := got[8]
	if !tsDisc.IsTailscale || !tsDisc.IsLinkLocal || tsDisc.Kind != "tailscale" {
		t.Fatalf("unexpected disconnected Tailscale info: %+v", tsDisc)
	}
}

func TestResolveFromList(t *testing.T) {
	list := classifyInterfaces([]rawNetworkInterface{
		{Name: "Tailscale", IsUp: true, IPv4Addrs: mustAddrSlice("169.254.12.34")},
		{Name: "Tailscale 2", IsUp: true, IPv4Addrs: mustAddrSlice("100.64.2.9")},
		{Name: "Ethernet", IsUp: true, IPv4Addrs: mustAddrSlice("192.168.1.50")},
		{Name: "FlClash", IsUp: true, IPv4Addrs: mustAddrSlice("198.18.0.1")},
		{Name: "DownNIC", IsUp: false, IPv4Addrs: mustAddrSlice("10.0.0.5")},
	})

	// Empty name => auto mode.
	ip, info, err := resolveFromList(list, "  ")
	if err != nil || ip != "" || info.Name != "" {
		t.Fatalf("auto mode unexpected: ip=%q info=%+v err=%v", ip, info, err)
	}

	// Exact match.
	ip, info, err = resolveFromList(list, "Tailscale 2")
	if err != nil || ip != "100.64.2.9" || info.Name != "Tailscale 2" {
		t.Fatalf("exact match failed: ip=%q info=%+v err=%v", ip, info, err)
	}

	// Case-insensitive match.
	ip, info, err = resolveFromList(list, "tailscale 2")
	if err != nil || ip != "100.64.2.9" || info.Name != "Tailscale 2" {
		t.Fatalf("case-insensitive match failed: ip=%q info=%+v err=%v", ip, info, err)
	}

	// Link-local only error explains 169.254.x.x / Tailscale.
	if _, _, err := resolveFromList(list, "Tailscale"); err == nil || !strings.Contains(err.Error(), "link-local") {
		t.Fatalf("expected link-local error, got: %v", err)
	}

	// Down interface error.
	if _, _, err := resolveFromList(list, "DownNIC"); err == nil || !strings.Contains(err.Error(), "down") {
		t.Fatalf("expected down error, got: %v", err)
	}

	// Missing interface error.
	if _, _, err := resolveFromList(list, "NoSuchNIC"); err == nil || !strings.Contains(err.Error(), "not found") {
		t.Fatalf("expected not found error, got: %v", err)
	}
}

func TestIPv4KindHelpers(t *testing.T) {
	if !IsTailscaleIPv4("100.64.0.1") || !IsTailscaleIPv4("100.127.255.254:37225") {
		t.Fatalf("expected Tailscale IPv4 to match")
	}
	if IsTailscaleIPv4("192.168.1.1") || IsTailscaleIPv4("not-an-ip") || IsTailscaleIPv4("fd7a:115c:a1e0::1") {
		t.Fatalf("unexpected Tailscale IPv4 match")
	}
	if !IsLANIPv4("10.0.0.1") || !IsLANIPv4("172.16.0.5:8080") || !IsLANIPv4("192.168.1.2") {
		t.Fatalf("expected LAN IPv4 to match")
	}
	if IsLANIPv4("100.64.1.2") || IsLANIPv4("198.18.0.1") || IsLANIPv4("169.254.1.1") {
		t.Fatalf("unexpected LAN IPv4 match")
	}
}
