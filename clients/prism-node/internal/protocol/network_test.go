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

func TestParseAndMergeUserspaceTailscaleStatusJSON(t *testing.T) {
	runningJSON := []byte(`{
		"Version": "1.104.7",
		"TUN": false,
		"BackendState": "Running",
		"CurrentTailnet": {"Name": "corp.ts.net"},
		"TailscaleIPs": ["100.125.1.62", "fd7a:115c:a1e0::1"],
		"Self": {"TailscaleIPs": ["100.125.1.62", "100.64.9.10"]}
	}`)
	parsed := parseTailscaleStatusInterfaces(runningJSON)
	if len(parsed) != 2 {
		t.Fatalf("expected 2 userspace Tailscale interfaces, got %d: %+v", len(parsed), parsed)
	}
	if parsed[0].Name != "tailscale-1" || parsed[0].IPv4 != "100.125.1.62" || !parsed[0].IsUp || !parsed[0].IsUserspace || !parsed[0].IsTailscale || parsed[0].DisplayName != "corp.ts.net" {
		t.Fatalf("unexpected first parsed interface: %+v", parsed[0])
	}
	if parsed[0].TitleLabel() != "Tailscale · corp.ts.net" {
		t.Fatalf("unexpected TitleLabel: %q", parsed[0].TitleLabel())
	}
	if parsed[1].Name != "tailscale-2" || parsed[1].IPv4 != "100.64.9.10" {
		t.Fatalf("unexpected second parsed interface: %+v", parsed[1])
	}

	// Single IP without tailnet name uses name "tailscale" and label "Tailscale".
	singleJSON := []byte(`{
		"BackendState": "Running",
		"TailscaleIPs": ["100.125.1.62"]
	}`)
	single := parseTailscaleStatusInterfaces(singleJSON)
	if len(single) != 1 || single[0].Name != "tailscale" || single[0].TitleLabel() != "Tailscale" {
		t.Fatalf("unexpected single parsed interface: %+v", single)
	}

	// Userspace Tailscale ranks ahead of LAN when absent from kernel interfaces.
	lan := NetworkInterfaceInfo{Name: "Ethernet", IPv4: "192.168.11.72", IPv4Addrs: []string{"192.168.11.72"}, Kind: "lan", IsUp: true}
	merged := mergeUserspaceTailscaleInterfaces([]NetworkInterfaceInfo{lan}, single)
	if len(merged) != 2 || merged[0].Name != "tailscale" || merged[1].Name != "Ethernet" {
		t.Fatalf("expected userspace Tailscale ahead of LAN, got %+v", merged)
	}
	if merged[1].TitleLabel() != "Ethernet" {
		t.Fatalf("unexpected LAN TitleLabel: %q", merged[1].TitleLabel())
	}

	// Deduplicated when a kernel interface already carries the same Tailscale IPv4.
	kernelTS := NetworkInterfaceInfo{Name: "utun6", IPv4: "100.125.1.62", IPv4Addrs: []string{"100.125.1.62"}, Kind: "tailscale", IsUp: true, IsTailscale: true}
	deduped := mergeUserspaceTailscaleInterfaces([]NetworkInterfaceInfo{lan, kernelTS}, single)
	if len(deduped) != 2 || deduped[0].Name != "utun6" || deduped[1].Name != "Ethernet" {
		t.Fatalf("expected deduplication against kernel interface, got %+v", deduped)
	}

	// Windows name collision: disconnected kernel "Tailscale" (169.254.x.x) coexists with active userspace Tailscale.
	winKernelTS := NetworkInterfaceInfo{Name: "Tailscale", IPv4: "169.254.12.34", IPv4Addrs: []string{"169.254.12.34"}, Kind: "tailscale", IsUp: true, IsTailscale: true, IsLinkLocal: true}
	collided := mergeUserspaceTailscaleInterfaces([]NetworkInterfaceInfo{lan, winKernelTS}, single)
	if len(collided) != 3 {
		t.Fatalf("expected 3 interfaces when kernel and userspace IPs differ, got %d: %+v", len(collided), collided)
	}
	if collided[0].Name != "tailscale-userspace" || !collided[0].IsUserspace || collided[0].IPv4 != "100.125.1.62" {
		t.Fatalf("expected renamed userspace interface at rank 0, got %+v", collided[0])
	}
	if _, resolved, err := resolveFromList(collided, "tailscale-userspace"); err != nil || resolved.IPv4 != "100.125.1.62" {
		t.Fatalf("expected tailscale-userspace to resolve cleanly: resolved=%+v err=%v", resolved, err)
	}
	if _, _, err := resolveFromList(collided, "Tailscale"); err == nil || !strings.Contains(err.Error(), "link-local") {
		t.Fatalf("expected kernel Tailscale to still resolve to link-local error, got %v", err)
	}

	// Stopped with no IPs yields empty list.
	stoppedEmpty := parseTailscaleStatusInterfaces([]byte(`{"BackendState":"Stopped","TailscaleIPs":null,"Self":null}`))
	if len(stoppedEmpty) != 0 {
		t.Fatalf("expected empty list for stopped Tailscale without IPs, got %+v", stoppedEmpty)
	}

	// Stopped with an IP marks IsUp=false and fails resolveFromList with "down".
	stoppedWithIP := parseTailscaleStatusInterfaces([]byte(`{"BackendState":"Stopped","TailscaleIPs":["100.125.1.62"]}`))
	if len(stoppedWithIP) != 1 || stoppedWithIP[0].IsUp {
		t.Fatalf("expected single down interface, got %+v", stoppedWithIP)
	}
	if _, _, err := resolveFromList(stoppedWithIP, "tailscale"); err == nil || !strings.Contains(err.Error(), "down") {
		t.Fatalf("expected down error for stopped userspace Tailscale, got %v", err)
	}
}

func TestExtractTailscaleCLIPathFromServiceImagePath(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{`"C:\Program Files\Tailscale\tailscaled.exe"`, `C:\Program Files\Tailscale\tailscale.exe`},
		{`"C:\Program Files\Tailscale\tailscaled.exe" --tun=userspace-networking`, `C:\Program Files\Tailscale\tailscale.exe`},
		{`"D:\Apps\Tailscale\tailscale.exe"`, `D:\Apps\Tailscale\tailscale.exe`},
		{`C:\Custom\Tailscale\tailscaled.exe /service`, `C:\Custom\Tailscale\tailscale.exe`},
		{`""`, ""},
		{"", ""},
		{`"C:\unterminated`, ""},
	}
	for _, tc := range cases {
		if got := extractTailscaleCLIPathFromServiceImagePath(tc.in); got != tc.want {
			t.Errorf("extractTailscaleCLIPathFromServiceImagePath(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}
