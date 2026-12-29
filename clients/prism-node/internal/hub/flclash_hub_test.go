// SPDX-License-Identifier: MIT
package hub

import (
	"testing"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

func TestFlClashUserspaceTailnet(t *testing.T) {
	userspaceTS := protocol.NetworkInterfaceInfo{
		Name:        "tailscale-1",
		DisplayName: "yyg0504@gmail.com",
		IPv4:        "100.108.14.127",
		Kind:        "tailscale",
		IsUp:        true,
		IsTailscale: true,
		IsUserspace: true,
	}
	kernelTS := protocol.NetworkInterfaceInfo{
		Name:        "utun6",
		IPv4:        "100.125.1.62",
		Kind:        "tailscale",
		IsUp:        true,
		IsTailscale: true,
		IsUserspace: false,
	}
	lan := protocol.NetworkInterfaceInfo{
		Name: "Ethernet",
		IPv4: "192.168.1.10",
		Kind: "lan",
		IsUp: true,
	}

	if tn, ok := flClashUserspaceTailnet("TAILSCALE-1", []protocol.NetworkInterfaceInfo{lan, userspaceTS}); !ok || tn != "yyg0504@gmail.com" {
		t.Fatalf("explicit userspace bind: got (%q, %v), want (%q, true)", tn, ok, "yyg0504@gmail.com")
	}
	if _, ok := flClashUserspaceTailnet("Ethernet", []protocol.NetworkInterfaceInfo{lan, userspaceTS}); ok {
		t.Fatalf("explicit LAN bind should not be relevant")
	}
	if tn, ok := flClashUserspaceTailnet("", []protocol.NetworkInterfaceInfo{lan, userspaceTS}); !ok || tn != "yyg0504@gmail.com" {
		t.Fatalf("auto mode with userspace only: got (%q, %v), want (%q, true)", tn, ok, "yyg0504@gmail.com")
	}
	if _, ok := flClashUserspaceTailnet("", []protocol.NetworkInterfaceInfo{lan, kernelTS, userspaceTS}); ok {
		t.Fatalf("auto mode with native kernel Tailscale should not be relevant")
	}
}
