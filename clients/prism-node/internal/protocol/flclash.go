// SPDX-License-Identifier: MIT
package protocol

import (
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"
)

// FlClashInboundStatus reports whether the local host is running FlClash's
// userspace Tailscale (concord_tsnet) and whether the prism-node TCP port is
// listed in accepted.json's inbound.tcp for the resolved tailnet.
type FlClashInboundStatus struct {
	Detected   bool   `json:"detected"`
	TailnetID  string `json:"tailnet_id,omitempty"`
	Port       int    `json:"port,omitempty"`
	TCPAllowed bool   `json:"tcp_allowed"`
	AllowedTCP []int  `json:"allowed_tcp,omitempty"`
	ConfigPath string `json:"config_path,omitempty"`
	ParseErr   string `json:"parse_err,omitempty"`
}

const flClashInboundCacheTTL = time.Second

type flClashCacheKey struct {
	port        int
	tailnetName string
}

var (
	flClashCacheMu     sync.Mutex
	flClashCacheKeyVal flClashCacheKey
	flClashCacheStatus FlClashInboundStatus
	flClashCacheTime   time.Time

	// Package-internal hooks for deterministic unit tests.
	flClashDataDirsFn        = defaultFlClashDataDirs
	flClashTailnetEnvFn      = func() string { return os.Getenv("FLCLASH_TAILNET") }
	flClashShimEndpointEnvFn = func() string { return os.Getenv("FLCLASH_SHIM_ENDPOINT") }
)

func resetFlClashInboundCache() {
	flClashCacheMu.Lock()
	flClashCacheKeyVal = flClashCacheKey{}
	flClashCacheStatus = FlClashInboundStatus{}
	flClashCacheTime = time.Time{}
	flClashCacheMu.Unlock()
}

func cloneFlClashInboundStatus(st FlClashInboundStatus) FlClashInboundStatus {
	if st.AllowedTCP != nil {
		cp := make([]int, len(st.AllowedTCP))
		copy(cp, st.AllowedTCP)
		st.AllowedTCP = cp
	}
	return st
}

func defaultFlClashDataDirs() []string {
	var dirs []string
	seen := make(map[string]bool)
	addUnique := func(raw string) {
		p := strings.TrimSpace(raw)
		if p == "" {
			return
		}
		cleaned := filepath.Clean(p)
		key := cleaned
		if runtime.GOOS == "windows" {
			key = strings.ToLower(cleaned)
		}
		if seen[key] {
			return
		}
		seen[key] = true
		dirs = append(dirs, cleaned)
	}

	if ep := strings.TrimSpace(flClashShimEndpointEnvFn()); ep != "" {
		// e.g. .../com.follow/clash/tailscale-shim/endpoint -> .../com.follow/clash
		addUnique(filepath.Dir(filepath.Dir(ep)))
	}

	for _, c := range tailscaleCLICandidates() {
		binDir := filepath.Dir(c)
		if strings.EqualFold(filepath.Base(binDir), "bin") {
			candidateDir := filepath.Dir(binDir)
			if fileExists(filepath.Join(candidateDir, "accepted.json")) || pathExists(filepath.Join(candidateDir, "tailscale-shim")) {
				addUnique(candidateDir)
			}
		}
	}

	if runtime.GOOS == "windows" {
		if appData := strings.TrimSpace(os.Getenv("APPDATA")); appData != "" {
			addUnique(filepath.Join(appData, "com.follow", "clash"))
		}
		if cfgDir, err := os.UserConfigDir(); err == nil && strings.TrimSpace(cfgDir) != "" {
			addUnique(filepath.Join(cfgDir, "com.follow", "clash"))
		}
	} else {
		if cfgDir, err := os.UserConfigDir(); err == nil && strings.TrimSpace(cfgDir) != "" {
			addUnique(filepath.Join(cfgDir, "com.follow", "clash"))
		}
		if home, err := os.UserHomeDir(); err == nil && strings.TrimSpace(home) != "" {
			addUnique(filepath.Join(home, ".local", "share", "com.follow", "clash"))
		}
	}

	return dirs
}

func fileExists(path string) bool {
	st, err := os.Stat(path)
	return err == nil && !st.IsDir()
}

func pathExists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}

type flClashInboundPorts struct {
	TCP []int `json:"tcp"`
	UDP []int `json:"udp"`
}

type flClashPatchOp struct {
	Op    string          `json:"op"`
	Path  string          `json:"path"`
	Value json.RawMessage `json:"value"`
}

type flClashMeshValue struct {
	Tailnets []flClashMeshTailnet `json:"tailnets"`
}

type flClashMeshTailnet struct {
	ID         string `json:"id"`
	Enable     bool   `json:"enable"`
	ControlURL string `json:"control-url"`
}

type flClashAcceptedJSON struct {
	Inbound  flClashInboundPorts            `json:"inbound"`
	Inbounds map[string]flClashInboundPorts `json:"inbounds"`
	Recipe   struct {
		Patch []flClashPatchOp `json:"patch"`
	} `json:"recipe"`
}

func parseFlClashAcceptedJSON(data []byte, port int, tailnetName, envTailnet string) (FlClashInboundStatus, error) {
	var parsed flClashAcceptedJSON
	if err := json.Unmarshal(data, &parsed); err != nil {
		return FlClashInboundStatus{}, err
	}

	var enabledTailnets []flClashMeshTailnet
	for _, op := range parsed.Recipe.Patch {
		if strings.TrimSpace(op.Path) != "/mesh" || len(op.Value) == 0 {
			continue
		}
		var mesh flClashMeshValue
		if err := json.Unmarshal(op.Value, &mesh); err != nil {
			continue
		}
		for _, tn := range mesh.Tailnets {
			if tn.Enable && strings.TrimSpace(tn.ID) != "" {
				enabledTailnets = append(enabledTailnets, tn)
			}
		}
	}

	tailnetID := resolveFlClashTailnetID(tailnetName, envTailnet, parsed.Inbounds, enabledTailnets)
	rawTCP := resolveFlClashTCPPorts(tailnetID, parsed.Inbound, parsed.Inbounds)

	seen := make(map[int]bool, len(rawTCP))
	allowedTCP := make([]int, 0, len(rawTCP))
	allowed := false
	for _, p := range rawTCP {
		if p < 1 || p > 65535 || seen[p] {
			continue
		}
		seen[p] = true
		allowedTCP = append(allowedTCP, p)
		if p == port {
			allowed = true
		}
	}
	sort.Ints(allowedTCP)
	if len(allowedTCP) == 0 {
		allowedTCP = nil
	}

	return FlClashInboundStatus{
		Detected:   true,
		TailnetID:  tailnetID,
		Port:       port,
		TCPAllowed: allowed,
		AllowedTCP: allowedTCP,
	}, nil
}

func resolveFlClashTailnetID(tailnetName, envTailnet string, inbounds map[string]flClashInboundPorts, enabledTailnets []flClashMeshTailnet) string {
	if env := strings.TrimSpace(envTailnet); env != "" {
		return env
	}

	if tn := strings.TrimSpace(tailnetName); tn != "" {
		for _, item := range enabledTailnets {
			id := strings.TrimSpace(item.ID)
			if strings.EqualFold(id, tn) {
				return id
			}
			if cu := strings.TrimSpace(item.ControlURL); cu != "" {
				if u, err := url.Parse(cu); err == nil {
					if host := strings.TrimSpace(u.Hostname()); host != "" && strings.EqualFold(host, tn) {
						return id
					}
				}
			}
		}
	}

	for key := range inbounds {
		if strings.EqualFold(strings.TrimSpace(key), "default") {
			return strings.TrimSpace(key)
		}
	}
	for _, item := range enabledTailnets {
		if strings.EqualFold(strings.TrimSpace(item.ID), "default") {
			return strings.TrimSpace(item.ID)
		}
	}
	for _, item := range enabledTailnets {
		if strings.TrimSpace(item.ControlURL) == "" {
			return strings.TrimSpace(item.ID)
		}
	}
	if len(enabledTailnets) > 0 {
		return strings.TrimSpace(enabledTailnets[0].ID)
	}
	return "default"
}

func resolveFlClashTCPPorts(tailnetID string, topLevel flClashInboundPorts, inbounds map[string]flClashInboundPorts) []int {
	if len(inbounds) > 0 {
		if entry, ok := inbounds[tailnetID]; ok {
			return entry.TCP
		}
		for k, entry := range inbounds {
			if strings.EqualFold(strings.TrimSpace(k), tailnetID) {
				return entry.TCP
			}
		}
	}
	if strings.EqualFold(tailnetID, "default") || len(inbounds) == 0 {
		return topLevel.TCP
	}
	return nil
}

// CheckFlClashInboundPort checks whether the given TCP port is allowed by
// FlClash's userspace Tailscale accepted.json configuration.
func CheckFlClashInboundPort(port int, tailnetName string, forceRefresh bool) FlClashInboundStatus {
	if port <= 0 {
		return FlClashInboundStatus{}
	}
	key := flClashCacheKey{
		port:        port,
		tailnetName: strings.TrimSpace(tailnetName),
	}

	if !forceRefresh {
		flClashCacheMu.Lock()
		if !flClashCacheTime.IsZero() && flClashCacheKeyVal == key && time.Since(flClashCacheTime) < flClashInboundCacheTTL {
			cached := cloneFlClashInboundStatus(flClashCacheStatus)
			flClashCacheMu.Unlock()
			return cached
		}
		flClashCacheMu.Unlock()
	}

	st := detectFlClashInboundStatus(port, key.tailnetName)

	flClashCacheMu.Lock()
	flClashCacheKeyVal = key
	flClashCacheStatus = cloneFlClashInboundStatus(st)
	flClashCacheTime = time.Now()
	flClashCacheMu.Unlock()

	return st
}

func detectFlClashInboundStatus(port int, tailnetName string) FlClashInboundStatus {
	dirs := defaultFlClashDataDirs()
	if flClashDataDirsFn != nil {
		dirs = flClashDataDirsFn()
	}
	envTailnet := ""
	if flClashTailnetEnvFn != nil {
		envTailnet = flClashTailnetEnvFn()
	}

	var shimDir string
	for _, dir := range dirs {
		if strings.TrimSpace(dir) == "" {
			continue
		}
		acceptedPath := filepath.Join(dir, "accepted.json")
		if fileExists(acceptedPath) {
			data, err := os.ReadFile(acceptedPath)
			if err != nil {
				return FlClashInboundStatus{
					Detected:   true,
					TailnetID:  "default",
					Port:       port,
					TCPAllowed: false,
					ConfigPath: acceptedPath,
					ParseErr:   err.Error(),
				}
			}
			parsed, err := parseFlClashAcceptedJSON(data, port, tailnetName, envTailnet)
			if err != nil {
				return FlClashInboundStatus{
					Detected:   true,
					TailnetID:  "default",
					Port:       port,
					TCPAllowed: false,
					ConfigPath: acceptedPath,
					ParseErr:   err.Error(),
				}
			}
			parsed.ConfigPath = acceptedPath
			return parsed
		}
		if shimDir == "" && fileExists(filepath.Join(dir, "tailscale-shim", "endpoint")) {
			shimDir = dir
		}
	}

	if shimDir != "" {
		return FlClashInboundStatus{
			Detected:   true,
			TailnetID:  "default",
			Port:       port,
			TCPAllowed: false,
			ConfigPath: filepath.Join(shimDir, "accepted.json"),
		}
	}
	return FlClashInboundStatus{}
}

// FlClashAcceptedFingerprint performs a lightweight stat-only check of
// FlClash's accepted.json so callers can detect config reloads cheaply.
func FlClashAcceptedFingerprint() (path string, modTimeNano int64, size int64, ok bool) {
	flClashCacheMu.Lock()
	cachedPath := flClashCacheStatus.ConfigPath
	flClashCacheMu.Unlock()

	if cachedPath != "" {
		if st, err := os.Stat(cachedPath); err == nil && !st.IsDir() {
			return cachedPath, st.ModTime().UnixNano(), st.Size(), true
		}
	}

	dirs := defaultFlClashDataDirs()
	if flClashDataDirsFn != nil {
		dirs = flClashDataDirsFn()
	}
	for _, dir := range dirs {
		if strings.TrimSpace(dir) == "" {
			continue
		}
		acceptedPath := filepath.Join(dir, "accepted.json")
		if st, err := os.Stat(acceptedPath); err == nil && !st.IsDir() {
			return acceptedPath, st.ModTime().UnixNano(), st.Size(), true
		}
	}
	return "", 0, 0, false
}
