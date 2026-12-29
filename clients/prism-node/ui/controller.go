// SPDX-License-Identifier: MIT
package main

import (
	"image"
	"strings"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

// StatusSnapshotData is a JSON-serializable view of runtime node status.
type StatusSnapshotData struct {
	Running       bool                 `json:"running"`
	Port          int                  `json:"port"`
	ErrMsg        string               `json:"err_msg"`
	TailscaleIP   string               `json:"tailscale_ip"`
	BoundIP       string               `json:"bound_ip"`
	BindInterface string               `json:"bind_interface"`
	AutoStart     bool                 `json:"auto_start"`
	Stats         protocol.ServerStats `json:"stats"`
}

// UIController abstracts local (*NodeApp) and IPC-backed (*RemoteNodeClient) node control.
type UIController interface {
	Config() config.NodeConfig
	Identity() protocol.NodeIdentity
	StatusSnapshot() (running bool, port int, errMsg string, tsIP string, autoStart bool, stats protocol.ServerStats)
	BoundStatus() (boundIP string, bindInterface string)
	NetworkInterfaces() []protocol.NetworkInterfaceInfo
	RefreshNetworkInterfaces() []protocol.NetworkInterfaceInfo
	StartServer() error
	StopServer()
	UpdateConfig(fn func(*config.NodeConfig)) error
	ToggleAutoStart(enable bool) error
	PairingSnapshot() (code, uri string, remainingSec int, qr image.Image)
	GeneratePairingTicket() (string, string, error)
	RevokePairingTicket()
	ScanAsync(forceClear bool)
	IsScanning() bool
	SessionsVersion() uint64
	SessionCount() int
	MasterCount() int
	SessionSummaries() []protocol.CanonicalSession
	LoadSessionDetail(globalID string) (*protocol.CanonicalSession, bool)
	ToolStats() []ToolStat
	Masters() []protocol.AuthorizedMaster
	RevokeMaster(masterID string) error
	RevokeAllMasters() error
	OpenDataDir() error
	ShowToast(msg string)
	CurrentToast() string
	RequestQuit()
}

type indexedSession struct {
	summary      protocol.CanonicalSession
	titleLower   string
	projectLower string
	toolLower    string
	orchLower    string
}

type sessionFilterKey struct {
	version    uint64
	query      string
	tool       string
	days       int
	dayBucket  int64
	hasEntries bool
}

// SessionFilterCache memoizes filtered session summaries and pre-lowercased fields
// so hovering, mouse moves, and scrolling perform zero copying or filtering.
type SessionFilterCache struct {
	indexedVersion uint64
	indexed        []indexedSession
	lastKey        sessionFilterKey
	lastResult     []protocol.CanonicalSession
	hits           int
	misses         int
}

func (c *SessionFilterCache) rebuildIndex(version uint64, summaries []protocol.CanonicalSession) {
	idx := make([]indexedSession, len(summaries))
	for i, s := range summaries {
		idx[i] = indexedSession{
			summary:      s,
			titleLower:   strings.ToLower(s.Title),
			projectLower: strings.ToLower(s.ProjectName),
			toolLower:    strings.ToLower(s.Tool),
			orchLower:    strings.ToLower(s.ViaOrchestrator),
		}
	}
	c.indexed = idx
	c.indexedVersion = version
}

func (c *SessionFilterCache) Filter(version uint64, getSummaries func() []protocol.CanonicalSession, query, tool string, days int, now time.Time) []protocol.CanonicalSession {
	q := strings.ToLower(strings.TrimSpace(query))
	t := strings.ToLower(strings.TrimSpace(tool))
	if t == "" {
		t = "all"
	}
	var dayBucket int64
	if days > 0 {
		// Bucket to 5-minute windows so relative cutoffs refresh without invalidating every frame.
		dayBucket = now.Unix() / 300
	}
	key := sessionFilterKey{
		version:    version,
		query:      q,
		tool:       t,
		days:       days,
		dayBucket:  dayBucket,
		hasEntries: true,
	}
	if c.lastKey == key && c.indexedVersion == version {
		c.hits++
		return c.lastResult
	}
	c.misses++
	if c.indexedVersion != version || (c.indexed == nil && version == 0) {
		c.rebuildIndex(version, getSummaries())
	}

	var cutoff int64
	if days > 0 {
		cutoff = now.UnixMilli() - int64(days)*86_400_000
	}
	out := make([]protocol.CanonicalSession, 0, len(c.indexed))
	for _, item := range c.indexed {
		s := item.summary
		if cutoff > 0 && s.UpdatedAtMs < cutoff {
			continue
		}
		if t != "all" && item.toolLower != t && item.orchLower != t {
			continue
		}
		if q != "" {
			if !strings.Contains(item.titleLower, q) &&
				!strings.Contains(item.projectLower, q) &&
				!strings.Contains(item.toolLower, q) &&
				!strings.Contains(item.orchLower, q) {
				continue
			}
		}
		out = append(out, s)
	}
	c.lastKey = key
	c.lastResult = out
	return out
}
