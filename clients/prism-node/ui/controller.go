// SPDX-License-Identifier: MIT
package main

import (
	"image"
	"sort"
	"strings"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

// ToolStat aliases hub.ToolStat so UI and Hub share one definition.
type ToolStat = hub.ToolStat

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
	// Config & Identity
	Config() config.NodeConfig
	Identity() protocol.NodeIdentity
	UpdateConfig(fn func(*config.NodeConfig)) error
	SetRoleMode(role string) error
	SetSyncMode(mode string) error

	// Runtime Status & Services
	HubStatus() hub.StatusSnapshot
	StatusSnapshot() (running bool, port int, errMsg string, tsIP string, autoStart bool, stats protocol.ServerStats)
	BoundStatus() (boundIP string, bindInterface string)
	NetworkInterfaces() []protocol.NetworkInterfaceInfo
	RefreshNetworkInterfaces() []protocol.NetworkInterfaceInfo
	StartServer() error
	StopServer()
	StartGatewayServer() error
	StopGatewayServer()
	ToggleAutoStart(enable bool) error

	// Worker Pairing & Authorized Masters
	PairingSnapshot() (code, uri string, remainingSec int, qr image.Image)
	GeneratePairingTicket() (string, string, error)
	RevokePairingTicket()
	MasterCount() int
	Masters() []protocol.AuthorizedMaster
	RevokeMaster(masterID string) error
	RevokeAllMasters() error

	// Master / Multi-Master Sync & Paired Nodes
	SyncAllNodes(quickFlush, forceFullRescan bool) (int, error)
	SyncNode(nodeID string) (int, error)
	CheckNodesHealth(quickBudget bool)
	CheckNodesHealthIfStale(minAgeMs int64, forceBypassBackoff bool)
	SetUIVisible(visible bool)
	IsSyncing() bool
	PairedNodes() []config.PairedNode
	NodeStates() map[string]hub.NodeRuntimeState
	PairByURI(uriOrHost, code string) (*config.PairedNode, error)
	PairDiscoveredNode(node protocol.DiscoveredNode, code string) (*config.PairedNode, error)
	UnpairNode(nodeID string) error
	ToggleNodeEnabled(nodeID string, enabled bool) error

	// Opt-in Service Discovery
	IsDiscoveryScanning() bool
	SetDiscoveryScanning(enabled bool) error
	TriggerDiscoveryRescan()
	DiscoveredNodes() []protocol.DiscoveredNode

	// Sessions & Multi-Node Query
	ScanAsync(forceClear bool)
	IsScanning() bool
	SessionsVersion() uint64
	SessionCount() int
	SessionSummaries() []protocol.CanonicalSession
	SessionSummariesWithVersion() (uint64, []protocol.CanonicalSession)
	QuerySessions(filter store.QueryFilter) (store.QueryResult, error)
	CountsByNode() map[string]int
	DistinctProjects(nodeID string) []string
	LoadSessionDetail(globalID string) (*protocol.CanonicalSession, bool)
	ToolStats() []ToolStat

	// CLI & Skill Integration
	IsCLIInstalled() bool
	IsSkillInstalled() bool
	InstallCLIAndSkill() ([]string, []string, error)

	// AI Memory & LLM Wiki Hub
	MemoryStatus() memory.StatusSummary
	MemoryReindex() (*memory.ReindexResult, error)
	MemoryContext(project string, maxChars int) (*memory.ContextResponse, error)
	MemorySearch(filter memory.SearchFilter) (*memory.SearchResponse, error)
	MemorySearchUnified(query string, limit int) (memory.UnifiedSearchResult, error)
	MemoryGetNote(relPath string) (*memory.NoteRecord, error)
	MemoryGetLinks(relPath string) (*memory.LinksResponse, error)
	MemoryListInbox(status string) ([]memory.InboxItem, error)
	MemoryPropose(req memory.ProposeRequest) (*memory.InboxItem, error)
	MemoryUpdateInbox(req memory.InboxUpdateRequest) (*memory.InboxItem, error)
	MemoryUpdateInboxStatus(id, status string) error
	MemoryDeleteInboxItem(id string) bool
	MemoryLint() (*memory.LintReport, error)
	MemoryDiff() (*memory.DiffReport, error)
	MemoryVerify() (*memory.VerifyReport, error)
	MemoryCommit(req memory.CommitRequest) (*memory.CommitResponse, error)
	MemoryDiscardChanges() error
	MemoryListRuns(limit int) ([]memory.RunRecord, error)
	MemoryRecentActivity(limit int) []memory.ActivityItem
	MemorySessionLinks() map[string]memory.SessionMemoryLink
	MemoryStartDistill(weekly bool) error
	MemoryStartDistillWithOptions(opts memory.DistillStartOptions) error
	MemoryStopDistill()
	MemoryDistillSnapshot() memory.DistillSnapshot
	MemoryCopyablePrompt(weekly bool) string
	MemoryCopyablePromptForTarget(opts memory.DistillStartOptions) (string, error)
	MemoryCalendarMonth(year, month int) (memory.CalendarMonthSummary, error)
	MemoryCalendarDayEntries(dateKey string) ([]memory.CalendarDaySessionItem, error)
	MemoryRecentBacklogDays(days int) ([]memory.CalendarDaySummary, error)
	MemoryWeeklySummaries(weeks int) ([]memory.WeeklySummary, error)
	MemoryStartBackfill(opts memory.BackfillStartOptions) error
	MemoryCancelBackfill()
	MemoryResumeBackfill() error
	MemoryClearBackfill()
	MemorySelectBackfillLogDate(key string)
	MemoryBackfillSnapshot() memory.BackfillQueueState
	MemoryStartFixBrokenLinks(issues []memory.LintIssue) error
	MemoryStartFixGuardrails() error
	MemoryStartFixLintIssues(category memory.LintFixCategory, issues []memory.LintIssue) error
	MemoryStartFixAllHealthIssues() error
	MemoryStartFixHealthErrors() error
	MemoryRunnerCatalog(force bool) memory.RunnerCatalog
	MemoryCachedRunnerCatalog() (memory.RunnerCatalog, bool)
	MemoryActiveThinkingOptions() []memory.ThinkingOption
	MemoryTestACP() memory.ACPTestResult
	MemoryLastACPTestResult() *memory.ACPTestResult
	MemoryToolStatus() MemoryToolStatus
	MemoryInstallAllTools() error
	MemoryWikiSkillStatus() memory.WikiSkillStatus
	MemorySyncWikiSkill() (*memory.WikiSkillSummary, error)
	MemoryDiscoverRepoSkills(source string) ([]memory.WikiSkillSummary, error)
	MemoryImportCustomWikiSkill(localPath, preferredName string) (*memory.WikiSkillSummary, error)
	RestartCoreServices() error

	// Utilities
	ExportSessionMarkdown(sess *protocol.CanonicalSession) (string, error)
	OpenDataDir() error
	ShowToast(msg string)
	ShowErrorToast(msg string)
	ToastIsError() bool
	CurrentToast() string
	RequestQuit()
}

type indexedSession struct {
	summary      protocol.CanonicalSession
	titleLower   string
	projectLower string
	toolLower    string
	orchLower    string
	nodeLower    string
}

type sessionFilterKey struct {
	version          uint64
	nodeFilter       string
	selfNodeID       string
	query            string
	tool             string
	hasEnabledFilter bool
	enabledToolsKey  string
	project          string
	days             int
	dayBucket        int64
	hasEntries       bool
}

// SessionFilterCache memoizes filtered session summaries and pre-lowercased fields
// so hovering, mouse moves, and scrolling perform zero copying or filtering.
type SessionFilterCache struct {
	hasIndex       bool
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
			nodeLower:    strings.ToLower(s.NodeName),
		}
	}
	c.indexed = idx
	c.indexedVersion = version
	c.hasIndex = true
}

// Filter keeps backward compatibility for single-node summary filtering.
func (c *SessionFilterCache) Filter(version uint64, getSummaries func() []protocol.CanonicalSession, query, tool string, days int, now time.Time) []protocol.CanonicalSession {
	return c.FilterWithNode(version, getSummaries, "all", "", query, tool, days, now)
}

// FilterWithNode filters summaries by node ("all", "local", or specific nodeID), tool, query, and relative days.
func (c *SessionFilterCache) FilterWithNode(version uint64, getSummaries func() []protocol.CanonicalSession, nodeFilter, selfNodeID, query, tool string, days int, now time.Time) []protocol.CanonicalSession {
	return c.FilterFull(version, getSummaries, nodeFilter, selfNodeID, query, tool, nil, "", days, now)
}

// FilterFull filters summaries by node ("all", "local", or specific nodeID), tool, enabledTools (when non-nil),
// project (when non-empty and not "all"), query, and relative days.
func (c *SessionFilterCache) FilterFull(version uint64, getSummaries func() []protocol.CanonicalSession, nodeFilter, selfNodeID, query, tool string, enabledTools []string, project string, days int, now time.Time) []protocol.CanonicalSession {
	nf := strings.TrimSpace(nodeFilter)
	if nf == "" {
		nf = "all"
	}
	q := strings.ToLower(strings.TrimSpace(query))
	t := strings.ToLower(strings.TrimSpace(tool))
	if t == "" {
		t = "all"
	}
	proj := strings.ToLower(strings.TrimSpace(project))
	if proj == "all" {
		proj = ""
	}
	hasEnabledFilter := enabledTools != nil
	var enabledSet map[string]bool
	var enabledKey string
	if hasEnabledFilter {
		norm := make([]string, 0, len(enabledTools))
		enabledSet = make(map[string]bool, len(enabledTools))
		for _, id := range enabledTools {
			k := strings.ToLower(strings.TrimSpace(id))
			if k == "" || enabledSet[k] {
				continue
			}
			enabledSet[k] = true
			norm = append(norm, k)
		}
		sort.Strings(norm)
		enabledKey = strings.Join(norm, ",")
	}
	var dayBucket int64
	if days > 0 {
		// Bucket to 5-minute windows so relative cutoffs refresh without invalidating every frame.
		dayBucket = now.Unix() / 300
	}
	key := sessionFilterKey{
		version:          version,
		nodeFilter:       nf,
		selfNodeID:       selfNodeID,
		query:            q,
		tool:             t,
		hasEnabledFilter: hasEnabledFilter,
		enabledToolsKey:  enabledKey,
		project:          proj,
		days:             days,
		dayBucket:        dayBucket,
		hasEntries:       true,
	}
	emptyAtZero := version == 0 && len(c.indexed) == 0
	if c.lastKey == key && c.hasIndex && c.indexedVersion == version && !emptyAtZero {
		c.hits++
		return c.lastResult
	}
	c.misses++
	if !c.hasIndex || c.indexedVersion != version || emptyAtZero {
		c.rebuildIndex(version, getSummaries())
	}

	var cutoff int64
	if days > 0 {
		cutoff = now.UnixMilli() - int64(days)*86_400_000
	}
	targetNode := ""
	if nf != "all" {
		if nf == "local" {
			if selfNodeID == "" {
				c.lastKey = key
				c.lastResult = []protocol.CanonicalSession{}
				return c.lastResult
			}
			targetNode = selfNodeID
		} else {
			targetNode = nf
		}
	}

	out := make([]protocol.CanonicalSession, 0, len(c.indexed))
	for _, item := range c.indexed {
		s := item.summary
		if targetNode != "" && s.NodeID != targetNode {
			continue
		}
		if cutoff > 0 && s.UpdatedAtMs < cutoff {
			continue
		}
		if hasEnabledFilter && item.toolLower != protocol.ToolCustom {
			if !enabledSet[item.toolLower] && (item.orchLower == "" || !enabledSet[item.orchLower]) {
				continue
			}
		}
		if t != "all" && item.toolLower != t && item.orchLower != t {
			continue
		}
		if proj != "" && item.projectLower != proj {
			continue
		}
		if q != "" {
			if !strings.Contains(item.titleLower, q) &&
				!strings.Contains(item.projectLower, q) &&
				!strings.Contains(item.toolLower, q) &&
				!strings.Contains(item.orchLower, q) &&
				!strings.Contains(item.nodeLower, q) {
				continue
			}
		}
		out = append(out, s)
	}
	c.lastKey = key
	c.lastResult = out
	return out
}
