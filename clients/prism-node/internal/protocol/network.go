// SPDX-License-Identifier: MIT
package protocol

import (
	"fmt"
	"net"
	"net/netip"
	"sort"
	"strconv"
	"strings"
)

var (
	prefixLinkLocalV4 = netip.MustParsePrefix("169.254.0.0/16")
	prefixBenchmarkV4 = netip.MustParsePrefix("198.18.0.0/15")
	vpnNameKeywords   = []string{
		"wg", "utun", "tun", "tap", "clash", "mihomo",
		"zerotier", "wireguard", "easytier", "headscale",
		"sing-box", "v2ray", "zt",
	}
)

// NetworkInterfaceInfo describes a local non-loopback IPv4 network interface.
type NetworkInterfaceInfo struct {
	Name        string   `json:"name"`
	DisplayName string   `json:"display_name,omitempty"`
	IPv4        string   `json:"ipv4"`
	IPv4Addrs   []string `json:"ipv4_addrs"`
	Kind        string   `json:"kind"` // "tailscale" | "lan" | "vpn" | "other"
	IsUp        bool     `json:"is_up"`
	IsTailscale bool     `json:"is_tailscale"`
	IsLinkLocal bool     `json:"is_link_local"`
	IsUserspace bool     `json:"is_userspace,omitempty"`
}

// TitleLabel returns a user-facing label for the interface in GUI lists.
func (n NetworkInterfaceInfo) TitleLabel() string {
	if n.IsUserspace {
		disp := strings.TrimSpace(n.DisplayName)
		if disp != "" && disp != n.Name {
			return "Tailscale · " + disp
		}
		return "Tailscale"
	}
	return n.Name
}

type rawNetworkInterface struct {
	Name       string
	IsUp       bool
	IsLoopback bool
	IPv4Addrs  []netip.Addr
}

// IsTailscaleIPv4 reports whether ipStr is a Tailscale CGNAT IPv4 address (100.64.0.0/10).
func IsTailscaleIPv4(ipStr string) bool {
	addr, err := parseRemoteIP(ipStr)
	if err != nil {
		return false
	}
	addr = addr.Unmap()
	return addr.Is4() && prefixTailscaleV4.Contains(addr)
}

// IsLANIPv4 reports whether ipStr is an RFC1918 private IPv4 address.
func IsLANIPv4(ipStr string) bool {
	addr, err := parseRemoteIP(ipStr)
	if err != nil {
		return false
	}
	addr = addr.Unmap()
	if !addr.Is4() {
		return false
	}
	return prefixRFC1918A.Contains(addr) || prefixRFC1918B.Contains(addr) || prefixRFC1918C.Contains(addr)
}

// ListNetworkInterfaces enumerates non-loopback local interfaces that carry at
// least one IPv4 address (including cached CLI-backed userspace Tailscale),
// classified and sorted for UI display.
func ListNetworkInterfaces() []NetworkInterfaceInfo {
	return listNetworkInterfaces(true, false)
}

// ListNetworkInterfacesFresh behaves like ListNetworkInterfaces but forces a
// fresh Tailscale CLI status check instead of reusing the 5s cache.
func ListNetworkInterfacesFresh() []NetworkInterfaceInfo {
	return listNetworkInterfaces(true, true)
}

func listNetworkInterfaces(includeUserspaceTailscale, forceRefreshCLI bool) []NetworkInterfaceInfo {
	ifaces, err := net.Interfaces()
	if err != nil {
		if includeUserspaceTailscale {
			return mergeUserspaceTailscaleInterfaces(nil, detectUserspaceTailscaleInterfaces(forceRefreshCLI))
		}
		return []NetworkInterfaceInfo{}
	}
	raws := make([]rawNetworkInterface, 0, len(ifaces))
	for _, iface := range ifaces {
		isLoopback := iface.Flags&net.FlagLoopback != 0
		isUp := iface.Flags&net.FlagUp != 0
		var v4Addrs []netip.Addr
		if addrs, err := iface.Addrs(); err == nil {
			for _, a := range addrs {
				ipNet, ok := a.(*net.IPNet)
				if !ok || ipNet.IP == nil {
					continue
				}
				v4 := ipNet.IP.To4()
				if v4 == nil {
					continue
				}
				if addr, ok := netip.AddrFromSlice(v4); ok {
					v4Addrs = append(v4Addrs, addr)
				}
			}
		}
		raws = append(raws, rawNetworkInterface{
			Name:       iface.Name,
			IsUp:       isUp,
			IsLoopback: isLoopback,
			IPv4Addrs:  v4Addrs,
		})
	}
	kernel := classifyInterfaces(raws)
	if !includeUserspaceTailscale {
		return kernel
	}
	userspace := detectUserspaceTailscaleInterfaces(forceRefreshCLI)
	return mergeUserspaceTailscaleInterfaces(kernel, userspace)
}

func mergeUserspaceTailscaleInterfaces(kernel, userspace []NetworkInterfaceInfo) []NetworkInterfaceInfo {
	kernelIPs := make(map[string]bool, len(kernel)*2)
	usedNames := make(map[string]bool, len(kernel)+len(userspace))
	for _, info := range kernel {
		if info.IPv4 != "" {
			kernelIPs[info.IPv4] = true
		}
		for _, ip := range info.IPv4Addrs {
			if ip != "" {
				kernelIPs[ip] = true
			}
		}
		if info.Name != "" {
			usedNames[strings.ToLower(info.Name)] = true
		}
	}

	out := make([]NetworkInterfaceInfo, 0, len(kernel)+len(userspace))
	out = append(out, kernel...)

	for _, u := range userspace {
		if u.IPv4 != "" && kernelIPs[u.IPv4] {
			continue
		}
		item := u
		if item.Name == "" || usedNames[strings.ToLower(item.Name)] {
			base := "tailscale-userspace"
			candidate := base
			for suffix := 2; usedNames[strings.ToLower(candidate)]; suffix++ {
				candidate = base + "-" + strconv.Itoa(suffix)
			}
			item.Name = candidate
		}
		usedNames[strings.ToLower(item.Name)] = true
		out = append(out, item)
	}

	sort.Slice(out, func(i, j int) bool {
		ri, rj := interfaceSortRank(out[i]), interfaceSortRank(out[j])
		if ri != rj {
			return ri < rj
		}
		li, lj := strings.ToLower(out[i].Name), strings.ToLower(out[j].Name)
		if li != lj {
			return li < lj
		}
		return out[i].Name < out[j].Name
	})
	return out
}

// ResolveInterfaceIPv4 resolves a user-selected interface name to a routable
// non-link-local IPv4 address. An empty ifaceName selects auto mode and returns
// ("", NetworkInterfaceInfo{}, nil).
func ResolveInterfaceIPv4(ifaceName string) (string, NetworkInterfaceInfo, error) {
	return resolveFromList(ListNetworkInterfaces(), ifaceName)
}

// ResolveInterfaceIPv4From resolves a user-selected interface name against a
// pre-fetched interface snapshot.
func ResolveInterfaceIPv4From(list []NetworkInterfaceInfo, ifaceName string) (string, NetworkInterfaceInfo, error) {
	return resolveFromList(list, ifaceName)
}

func classifyInterfaces(raws []rawNetworkInterface) []NetworkInterfaceInfo {
	out := make([]NetworkInterfaceInfo, 0, len(raws))
	for _, raw := range raws {
		if raw.IsLoopback || len(raw.IPv4Addrs) == 0 {
			continue
		}
		seen := make(map[string]bool, len(raw.IPv4Addrs))
		addrStrs := make([]string, 0, len(raw.IPv4Addrs))
		uniqueAddrs := make([]netip.Addr, 0, len(raw.IPv4Addrs))
		for _, a := range raw.IPv4Addrs {
			a = a.Unmap()
			if !a.Is4() {
				continue
			}
			s := a.String()
			if seen[s] {
				continue
			}
			seen[s] = true
			addrStrs = append(addrStrs, s)
			uniqueAddrs = append(uniqueAddrs, a)
		}
		if len(uniqueAddrs) == 0 {
			continue
		}

		primary := pickPrimaryIPv4(uniqueAddrs)
		isLinkLocal := prefixLinkLocalV4.Contains(primary)
		lowerName := strings.ToLower(raw.Name)
		isTailscale := prefixTailscaleV4.Contains(primary) || strings.Contains(lowerName, "tailscale")
		isVPNName := matchesVPNKeyword(lowerName)

		kind := "other"
		switch {
		case isTailscale:
			kind = "tailscale"
		case isRFC1918(primary) && !isVPNName:
			kind = "lan"
		case isVPNName || prefixBenchmarkV4.Contains(primary):
			kind = "vpn"
		}

		out = append(out, NetworkInterfaceInfo{
			Name:        raw.Name,
			IPv4:        primary.String(),
			IPv4Addrs:   addrStrs,
			Kind:        kind,
			IsUp:        raw.IsUp,
			IsTailscale: isTailscale,
			IsLinkLocal: isLinkLocal,
		})
	}

	sort.Slice(out, func(i, j int) bool {
		ri, rj := interfaceSortRank(out[i]), interfaceSortRank(out[j])
		if ri != rj {
			return ri < rj
		}
		li, lj := strings.ToLower(out[i].Name), strings.ToLower(out[j].Name)
		if li != lj {
			return li < lj
		}
		return out[i].Name < out[j].Name
	})
	return out
}

func resolveFromList(list []NetworkInterfaceInfo, ifaceName string) (string, NetworkInterfaceInfo, error) {
	target := strings.TrimSpace(ifaceName)
	if target == "" {
		return "", NetworkInterfaceInfo{}, nil
	}

	var matched *NetworkInterfaceInfo
	for i := range list {
		if list[i].Name == target {
			matched = &list[i]
			break
		}
	}
	if matched == nil {
		for i := range list {
			if strings.EqualFold(list[i].Name, target) {
				matched = &list[i]
				break
			}
		}
	}
	if matched == nil {
		return "", NetworkInterfaceInfo{}, fmt.Errorf("network interface %q not found (or has no IPv4 address)", target)
	}
	if !matched.IsUp {
		return "", *matched, fmt.Errorf("network interface %q is down", matched.Name)
	}

	ip := strings.TrimSpace(matched.IPv4)
	if ip == "" {
		return "", *matched, fmt.Errorf("network interface %q has no IPv4 address", matched.Name)
	}
	addr, err := netip.ParseAddr(ip)
	if err != nil || !addr.Is4() {
		return "", *matched, fmt.Errorf("network interface %q has invalid IPv4 address %q", matched.Name, ip)
	}
	if matched.IsLinkLocal || prefixLinkLocalV4.Contains(addr) {
		return "", *matched, fmt.Errorf("network interface %q only has link-local IPv4 address %s (169.254.x.x); check whether Tailscale or DHCP is connected", matched.Name, ip)
	}
	return ip, *matched, nil
}

func pickPrimaryIPv4(addrs []netip.Addr) netip.Addr {
	var nonLinkLocal netip.Addr
	var first netip.Addr
	for _, a := range addrs {
		if !first.IsValid() {
			first = a
		}
		if prefixTailscaleV4.Contains(a) {
			return a
		}
		if !nonLinkLocal.IsValid() && !prefixLinkLocalV4.Contains(a) {
			nonLinkLocal = a
		}
	}
	if nonLinkLocal.IsValid() {
		return nonLinkLocal
	}
	return first
}

func matchesVPNKeyword(lowerName string) bool {
	for _, kw := range vpnNameKeywords {
		if strings.Contains(lowerName, kw) {
			return true
		}
	}
	return false
}

func isRFC1918(addr netip.Addr) bool {
	return prefixRFC1918A.Contains(addr) || prefixRFC1918B.Contains(addr) || prefixRFC1918C.Contains(addr)
}

func interfaceSortRank(info NetworkInterfaceInfo) int {
	if info.IsUp && !info.IsLinkLocal {
		if info.IsTailscale {
			return 0
		}
		if info.Kind == "vpn" {
			return 1
		}
		if info.Kind == "lan" {
			return 2
		}
	}
	return 3
}
