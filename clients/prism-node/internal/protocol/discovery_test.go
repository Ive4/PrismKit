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
