// SPDX-License-Identifier: MIT
package protocol

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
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

const userspaceTailscaleCacheTTL = 5 * time.Second

var (
	userspaceTailscaleCacheMu   sync.Mutex
	userspaceTailscaleCacheList []NetworkInterfaceInfo
	userspaceTailscaleCacheTime time.Time

	// Package-internal hooks for deterministic unit tests.
	tailscaleCLICandidatesFn    = defaultTailscaleCLICandidates
	runTailscaleStatusFn        = defaultRunTailscaleStatusJSON
	userspaceTailscaleDetectFn  = defaultDetectUserspaceTailscaleInterfaces
)

func resetUserspaceTailscaleCache() {
	userspaceTailscaleCacheMu.Lock()
	userspaceTailscaleCacheList = nil
	userspaceTailscaleCacheTime = time.Time{}
	userspaceTailscaleCacheMu.Unlock()
}

// extractTailscaleCLIPathFromServiceImagePath derives a sibling tailscale.exe
// path from a Windows service ImagePath (e.g. `"C:\Program Files\Tailscale\tailscaled.exe" --flag`).
func extractTailscaleCLIPathFromServiceImagePath(imagePath string) string {
	s := strings.TrimSpace(imagePath)
	if s == "" {
		return ""
	}
	var exe string
	if strings.HasPrefix(s, `"`) {
		rest := s[1:]
		idx := strings.IndexByte(rest, '"')
		if idx <= 0 {
			return ""
		}
		exe = strings.TrimSpace(rest[:idx])
	} else {
		lower := strings.ToLower(s)
		if idx := strings.Index(lower, ".exe"); idx >= 0 {
			exe = strings.TrimSpace(s[:idx+4])
		} else {
			fields := strings.Fields(s)
			if len(fields) == 0 {
				return ""
			}
			exe = fields[0]
		}
	}
	if exe == "" {
		return ""
	}
	// Preserve Windows backslash path handling even when unit-tested on non-Windows hosts.
	if strings.Contains(exe, `\`) {
		idx := strings.LastIndexByte(exe, '\\')
		if idx <= 0 {
			return ""
		}
		dir := exe[:idx]
		base := strings.ToLower(exe[idx+1:])
		if base == "tailscale.exe" {
			return exe
		}
		if base == "tailscaled.exe" || base == "tailscale-ipn.exe" {
			return dir + `\tailscale.exe`
		}
		return dir + `\tailscale.exe`
	}
	dir := filepath.Dir(exe)
	if dir == "." || dir == "" {
		return ""
	}
	return filepath.Join(dir, "tailscale.exe")
}

func tailscaleCLICandidates() []string {
	if tailscaleCLICandidatesFn != nil {
		return tailscaleCLICandidatesFn()
	}
	return defaultTailscaleCLICandidates()
}

func defaultTailscaleCLICandidates() []string {
	var candidates []string
	seen := make(map[string]bool)
	addUnique := func(raw string) {
		p := strings.TrimSpace(raw)
		if p == "" {
			return
		}
		key := p
		if runtime.GOOS == "windows" {
			key = strings.ToLower(filepath.Clean(p))
		}
		if seen[key] {
			return
		}
		seen[key] = true
		candidates = append(candidates, p)
	}

	if p, err := exec.LookPath("tailscale"); err == nil && p != "" {
		addUnique(p)
	}
	for _, raw := range platformTailscaleCLICandidates() {
		p := strings.TrimSpace(raw)
		if p == "" {
			continue
		}
		if st, err := os.Stat(p); err == nil && !st.IsDir() {
			addUnique(p)
			continue
		}
		if resolved, err := exec.LookPath(p); err == nil && resolved != "" {
			addUnique(resolved)
		}
	}
	return candidates
}

func runTailscaleStatusJSON(ctx context.Context, binPath string, timeout time.Duration) ([]byte, error) {
	if runTailscaleStatusFn != nil {
		return runTailscaleStatusFn(ctx, binPath, timeout)
	}
	return defaultRunTailscaleStatusJSON(ctx, binPath, timeout)
}

func defaultRunTailscaleStatusJSON(ctx context.Context, binPath string, timeout time.Duration) ([]byte, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	if timeout <= 0 {
		timeout = 1500 * time.Millisecond
	}
	probeCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	cmd := exec.CommandContext(probeCtx, binPath, "status", "--json")
	hideWindow(cmd)
	out, err := cmd.Output()
	if err != nil {
		return nil, err
	}
	return out, nil
}

type tailscaleStatusInterfaceJSON struct {
	BackendState   string   `json:"BackendState"`
	TailscaleIPs   []string `json:"TailscaleIPs"`
	CurrentTailnet struct {
		Name string `json:"Name"`
	} `json:"CurrentTailnet"`
	Self struct {
		TailscaleIPs []string `json:"TailscaleIPs"`
		TailnetName  string   `json:"TailnetName"`
	} `json:"Self"`
}

func parseTailscaleStatusInterfaces(data []byte) []NetworkInterfaceInfo {
	if len(data) == 0 {
		return nil
	}
	var st tailscaleStatusInterfaceJSON
	if err := json.Unmarshal(data, &st); err != nil {
		return nil
	}
	isUp := strings.EqualFold(strings.TrimSpace(st.BackendState), "running")

	rawIPs := make([]string, 0, len(st.TailscaleIPs)+len(st.Self.TailscaleIPs))
	rawIPs = append(rawIPs, st.TailscaleIPs...)
	rawIPs = append(rawIPs, st.Self.TailscaleIPs...)

	seen := make(map[string]bool, len(rawIPs))
	ipv4List := make([]string, 0, len(rawIPs))
	for _, raw := range rawIPs {
		ip := strings.TrimSpace(raw)
		if !IsTailscaleIPv4(ip) || seen[ip] {
			continue
		}
		seen[ip] = true
		ipv4List = append(ipv4List, ip)
	}
	if len(ipv4List) == 0 {
		return nil
	}

	tailnetName := strings.TrimSpace(st.CurrentTailnet.Name)
	if tailnetName == "" {
		tailnetName = strings.TrimSpace(st.Self.TailnetName)
	}

	out := make([]NetworkInterfaceInfo, len(ipv4List))
	for i, ip := range ipv4List {
		name := "tailscale"
		if len(ipv4List) > 1 {
			name = "tailscale-" + strconv.Itoa(i+1)
		}
		out[i] = NetworkInterfaceInfo{
			Name:        name,
			DisplayName: tailnetName,
			IPv4:        ip,
			IPv4Addrs:   append([]string(nil), ipv4List...),
			Kind:        "tailscale",
			IsUp:        isUp,
			IsTailscale: true,
			IsLinkLocal: false,
			IsUserspace: true,
		}
	}
	return out
}

func detectUserspaceTailscaleInterfaces(forceRefresh bool) []NetworkInterfaceInfo {
	if userspaceTailscaleDetectFn != nil {
		return userspaceTailscaleDetectFn(forceRefresh)
	}
	return defaultDetectUserspaceTailscaleInterfaces(forceRefresh)
}

func defaultDetectUserspaceTailscaleInterfaces(forceRefresh bool) []NetworkInterfaceInfo {
	if !forceRefresh {
		userspaceTailscaleCacheMu.Lock()
		if !userspaceTailscaleCacheTime.IsZero() && time.Since(userspaceTailscaleCacheTime) < userspaceTailscaleCacheTTL {
			cached := cloneNetworkInterfaces(userspaceTailscaleCacheList)
			userspaceTailscaleCacheMu.Unlock()
			return cached
		}
		userspaceTailscaleCacheMu.Unlock()
	}

	var collected []NetworkInterfaceInfo
	seenIdx := make(map[string]int)
	for _, bin := range tailscaleCLICandidates() {
		data, err := runTailscaleStatusJSON(context.Background(), bin, 1500*time.Millisecond)
		if err != nil || len(data) == 0 {
			continue
		}
		parsed := parseTailscaleStatusInterfaces(data)
		for _, item := range parsed {
			if idx, exists := seenIdx[item.IPv4]; exists {
				if !collected[idx].IsUp && item.IsUp {
					collected[idx] = item
				}
				continue
			}
			seenIdx[item.IPv4] = len(collected)
			collected = append(collected, item)
		}
		hasUp := false
		for _, item := range collected {
			if item.IsUp {
				hasUp = true
				break
			}
		}
		if hasUp {
			break
		}
	}

	sort.Slice(collected, func(i, j int) bool {
		if collected[i].IsUp != collected[j].IsUp {
			return collected[i].IsUp && !collected[j].IsUp
		}
		return collected[i].IPv4 < collected[j].IPv4
	})
	if len(collected) > 1 {
		for i := range collected {
			collected[i].Name = "tailscale-" + strconv.Itoa(i+1)
		}
	}

	userspaceTailscaleCacheMu.Lock()
	userspaceTailscaleCacheList = cloneNetworkInterfaces(collected)
	userspaceTailscaleCacheTime = time.Now()
	userspaceTailscaleCacheMu.Unlock()

	return collected
}

func cloneNetworkInterfaces(src []NetworkInterfaceInfo) []NetworkInterfaceInfo {
	if len(src) == 0 {
		return nil
	}
	out := make([]NetworkInterfaceInfo, len(src))
	for i, item := range src {
		cp := item
		if item.IPv4Addrs != nil {
			cp.IPv4Addrs = append([]string(nil), item.IPv4Addrs...)
		}
		out[i] = cp
	}
	return out
}

// DetectTailscaleIPv4 discovers the node's Tailscale IPv4 address.
// Checks local interfaces for a CGNAT 100.64.0.0/10 address first, then checks
// cached/CLI-backed userspace Tailscale status, and finally falls back to
// running `tailscale ip -4` across all discovered CLI candidates.
func DetectTailscaleIPv4() string {
	if ip := detectTailscaleFromInterfaces(); ip != "" {
		return ip
	}
	for _, info := range detectUserspaceTailscaleInterfaces(false) {
		if info.IsUp && !info.IsLinkLocal && info.IPv4 != "" {
			return info.IPv4
		}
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
	for _, path := range tailscaleCLICandidates() {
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
