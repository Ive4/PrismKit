// SPDX-License-Identifier: MIT
package protocol

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"os/exec"
	"strings"
	"time"
)

var (
	prefixLoopbackV4  = netip.MustParsePrefix("127.0.0.0/8")
	prefixLoopbackV6  = netip.MustParsePrefix("::1/128")
	prefixTailscaleV4 = netip.MustParsePrefix("100.64.0.0/10")
	prefixTailscaleV6 = netip.MustParsePrefix("fd7a:115c:a1e0::/48")
	prefixRFC1918A    = netip.MustParsePrefix("10.0.0.0/8")
	prefixRFC1918B    = netip.MustParsePrefix("172.16.0.0/12")
	prefixRFC1918C    = netip.MustParsePrefix("192.168.0.0/16")
)

// IsAllowedSourceIP checks whether remoteAddr is permitted to access prism-node.
// Always allows loopback (127.0.0.0/8, ::1) and Tailscale (100.64.0.0/10, fd7a:115c:a1e0::/48).
// Allows RFC1918 private networks only when allowLAN is true.
func IsAllowedSourceIP(remoteAddr string, allowLAN bool) bool {
	addr, err := parseRemoteIP(remoteAddr)
	if err != nil {
		return false
	}
	addr = addr.Unmap()
	if prefixLoopbackV4.Contains(addr) || prefixLoopbackV6.Contains(addr) {
		return true
	}
	if prefixTailscaleV4.Contains(addr) || prefixTailscaleV6.Contains(addr) {
		return true
	}
	if allowLAN {
		if prefixRFC1918A.Contains(addr) || prefixRFC1918B.Contains(addr) || prefixRFC1918C.Contains(addr) {
			return true
		}
	}
	return false
}

func parseRemoteIP(remoteAddr string) (netip.Addr, error) {
	host := strings.TrimSpace(remoteAddr)
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	if addr, err := netip.ParseAddr(host); err == nil {
		return addr, nil
	}
	return netip.Addr{}, errors.New("invalid remote ip")
}

// DetectTailscaleIPv4 discovers the node's Tailscale IPv4 address.
// Checks local interfaces for a CGNAT 100.64.0.0/10 address first, then falls back
// to running `tailscale ip -4` with a short timeout.
func DetectTailscaleIPv4() string {
	if ip := detectTailscaleFromInterfaces(); ip != "" {
		return ip
	}
	return detectTailscaleFromCLI()
}

func detectTailscaleFromInterfaces() string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return ""
	}
	var fallback string
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		lowerName := strings.ToLower(iface.Name)
		isTSName := strings.Contains(lowerName, "tailscale") || strings.Contains(lowerName, "utun") || strings.Contains(lowerName, "wg")
		for _, a := range addrs {
			ipNet, ok := a.(*net.IPNet)
			if !ok || ipNet.IP == nil {
				continue
			}
			v4 := ipNet.IP.To4()
			if v4 == nil {
				continue
			}
			addr, ok := netip.AddrFromSlice(v4)
			if !ok || !prefixTailscaleV4.Contains(addr) {
				continue
			}
			if isTSName {
				return addr.String()
			}
			if fallback == "" {
				fallback = addr.String()
			}
		}
	}
	return fallback
}

func detectTailscaleFromCLI() string {
	candidates := []string{
		"tailscale",
		"/Applications/Tailscale.app/Contents/MacOS/Tailscale",
		"/usr/local/bin/tailscale",
		"/opt/homebrew/bin/tailscale",
	}
	for _, bin := range candidates {
		path, err := exec.LookPath(bin)
		if err != nil {
			continue
		}
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		cmd := exec.CommandContext(ctx, path, "ip", "-4")
		hideWindow(cmd)
		out, err := cmd.Output()
		cancel()
		if err != nil {
			continue
		}
		for _, line := range strings.Split(string(out), "\n") {
			line = strings.TrimSpace(line)
			if addr, err := netip.ParseAddr(line); err == nil && addr.Is4() && prefixTailscaleV4.Contains(addr) {
				return addr.String()
			}
		}
	}
	return ""
}
