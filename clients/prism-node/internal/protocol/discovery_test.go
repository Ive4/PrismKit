// SPDX-License-Identifier: MIT
package protocol

import (
	"encoding/json"
	"net"
	"testing"
	"time"
)

func TestDiscoveryResponderRepliesToProbe(t *testing.T) {
	r := NewDiscoveryResponder()
	err := r.Start(0, func() DiscoveryBeaconPacket {
		return DiscoveryBeaconPacket{
			NodeID:      "node-abc123",
			NodeName:    "DEV-BOX",
			Platform:    "linux",
			Port:        37225,
			Fingerprint: "deadbeef01020304",
			TailscaleIP: "100.64.1.9",
			AllowLAN:    true,
			PairingOpen: true,
		}
	})
	if err != nil {
		t.Fatalf("Start failed: %v", err)
	}
	defer r.Stop()

	client, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("client ListenPacket failed: %v", err)
	}
	defer client.Close()

	probe, _ := json.Marshal(DiscoveryProbePacket{Proto: ProtocolVersion, Type: ProbeType})
	port := r.LocalAddr().(*net.UDPAddr).Port
	target := &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: port}
	if _, err := client.WriteTo(probe, target); err != nil {
		t.Fatalf("WriteTo probe failed: %v", err)
	}

	_ = client.SetReadDeadline(time.Now().Add(2 * time.Second))
	buf := make([]byte, 2048)
	n, _, err := client.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom beacon failed: %v", err)
	}

	var pkt DiscoveryBeaconPacket
	if err := json.Unmarshal(buf[:n], &pkt); err != nil {
		t.Fatalf("unmarshal beacon failed: %v", err)
	}
	if pkt.Type != BeaconType || pkt.Proto != ProtocolVersion {
		t.Fatalf("unexpected header: %+v", pkt)
	}
	if pkt.NodeID != "node-abc123" || pkt.NodeName != "DEV-BOX" || pkt.Port != 37225 || !pkt.PairingOpen || !pkt.AllowLAN {
		t.Fatalf("unexpected beacon payload: %+v", pkt)
	}
}

func TestStartOnInterfaceAndBroadcastTargets(t *testing.T) {
	// Missing interface fails cleanly.
	r := NewDiscoveryResponder()
	if err := r.StartOnInterface(0, "__nonexistent_prism_iface__", nil); err == nil {
		r.Stop()
		t.Fatalf("expected error for missing interface")
	}

	// Verify broadcast target scoping.
	lanNet := &net.IPNet{IP: net.IPv4(192, 168, 1, 20), Mask: net.CIDRMask(24, 32)}
	tsNet := &net.IPNet{IP: net.IPv4(100, 64, 1, 9), Mask: net.CIDRMask(10, 32)}
	tsP2P := &net.IPNet{IP: net.IPv4(100, 64, 2, 5), Mask: net.CIDRMask(32, 32)}
	llNet := &net.IPNet{IP: net.IPv4(169, 254, 1, 2), Mask: net.CIDRMask(16, 32)}
	ifaces := []broadcastIface{
		{Name: "Ethernet", IsUp: true, Nets: []*net.IPNet{lanNet}},
		{Name: "Tailscale", IsUp: true, Nets: []*net.IPNet{tsNet, llNet}},
		{Name: "Tailscale-P2P", IsUp: true, Nets: []*net.IPNet{tsP2P}},
		{Name: "DownNIC", IsUp: false, Nets: []*net.IPNet{lanNet}},
	}

	// Auto mode includes all up interfaces + 255.255.255.255.
	autoTargets := ipv4BroadcastTargetsFrom(DiscoveryUDPPort, ifaces, "")
	autoSet := make(map[string]bool, len(autoTargets))
	for _, a := range autoTargets {
		autoSet[a.IP.String()] = true
	}
	for _, want := range []string{"192.168.1.255", "100.127.255.255", "255.255.255.255"} {
		if !autoSet[want] {
			t.Fatalf("auto targets missing %s: %v", want, autoTargets)
		}
	}

	// Scoped to Tailscale (case-insensitive): ONLY Tailscale directed broadcast, no LAN, no 255.255.255.255, no link-local.
	tsTargets := ipv4BroadcastTargetsFrom(DiscoveryUDPPort, ifaces, "tailscale")
	if len(tsTargets) != 1 || tsTargets[0].IP.String() != "100.127.255.255" || tsTargets[0].Port != DiscoveryUDPPort {
		t.Fatalf("unexpected Tailscale targets: %v", tsTargets)
	}

	// Point-to-point /32 interface does not self-broadcast.
	p2pTargets := ipv4BroadcastTargetsFrom(DiscoveryUDPPort, ifaces, "Tailscale-P2P")
	if len(p2pTargets) != 0 {
		t.Fatalf("expected no broadcast targets for /32 interface, got %v", p2pTargets)
	}

	// Down or unknown interface returns nil.
	if got := ipv4BroadcastTargetsFrom(DiscoveryUDPPort, ifaces, "DownNIC"); len(got) != 0 {
		t.Fatalf("expected no broadcast targets for down interface, got %v", got)
	}
	if got := ipv4BroadcastTargetsFrom(DiscoveryUDPPort, ifaces, "Missing"); len(got) != 0 {
		t.Fatalf("expected no broadcast targets for missing interface, got %v", got)
	}

	// If a live routable interface exists on this host, verify StartOnInterface binds strictly to its IPv4.
	var live *NetworkInterfaceInfo
	for _, info := range ListNetworkInterfaces() {
		if info.IsUp && !info.IsLinkLocal && !info.IsUserspace && info.IPv4 != "" {
			cp := info
			live = &cp
			break
		}
	}
	if live != nil {
		r2 := NewDiscoveryResponder()
		if err := r2.StartOnInterface(0, live.Name, func() DiscoveryBeaconPacket {
			return DiscoveryBeaconPacket{NodeID: "n1", Port: 37225}
		}); err != nil {
			t.Fatalf("StartOnInterface(%q) failed: %v", live.Name, err)
		}
		defer r2.Stop()
		gotAddr := r2.LocalAddr().(*net.UDPAddr)
		if gotAddr.IP.String() != live.IPv4 {
			t.Fatalf("expected bound IP %s, got %s", live.IPv4, gotAddr.IP.String())
		}
	}
}
