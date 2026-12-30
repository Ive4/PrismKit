// SPDX-License-Identifier: MIT
package main

import (
	"image"
	"image/color"
	"image/png"
	"math"
	"os"
	"path/filepath"
	"testing"
	"time"

	"gioui.org/font"
	"gioui.org/gpu/headless"
	"gioui.org/layout"
	"gioui.org/op"
	"gioui.org/op/clip"
	"gioui.org/op/paint"
	"gioui.org/text"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"
	"golang.org/x/image/math/fixed"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

type mockUIController struct {
	cfg           config.NodeConfig
	identity      protocol.NodeIdentity
	hubStatus     hub.StatusSnapshot
	pairedNodes   []config.PairedNode
	nodeStates    map[string]hub.NodeRuntimeState
	discovered    []protocol.DiscoveredNode
	tools         []ToolStat
	sessions      []protocol.CanonicalSession
	sessionDetail map[string]*protocol.CanonicalSession
	countsByNode  map[string]int
	projects      []string
	memSnap       MemorySnapshot
	pairCode      string
	pairURI       string
	pairRem       int
	toast         string
	toastErr      bool
	scanning      bool
	discScanning  bool
	syncing       bool
}

func (m *mockUIController) Config() config.NodeConfig { return m.cfg }
func (m *mockUIController) Identity() protocol.NodeIdentity {
	return m.identity
}
func (m *mockUIController) UpdateConfig(fn func(*config.NodeConfig)) error {
	if fn != nil {
		fn(&m.cfg)
	}
	return nil
}
func (m *mockUIController) SetRoleMode(role string) error { m.cfg.RoleMode = role; return nil }
func (m *mockUIController) SetSyncMode(mode string) error { m.cfg.SyncMode = mode; return nil }

func (m *mockUIController) HubStatus() hub.StatusSnapshot { return m.hubStatus }
func (m *mockUIController) StatusSnapshot() (bool, int, string, string, bool, protocol.ServerStats) {
	return m.hubStatus.WorkerRunning, m.hubStatus.WorkerPort, m.hubStatus.WorkerErr, "100.82.14.7", m.hubStatus.AutoStart, protocol.ServerStats{}
}
func (m *mockUIController) BoundStatus() (string, string) {
	return m.hubStatus.BoundIP, m.hubStatus.BindInterface
}
func (m *mockUIController) NetworkInterfaces() []protocol.NetworkInterfaceInfo {
	return []protocol.NetworkInterfaceInfo{
		{Name: "Tailscale", IPv4: "100.82.14.7", Kind: "tailscale"},
		{Name: "Ethernet", IPv4: "192.168.1.42", Kind: "lan"},
	}
}
func (m *mockUIController) RefreshNetworkInterfaces() []protocol.NetworkInterfaceInfo {
	return m.NetworkInterfaces()
}
func (m *mockUIController) StartServer() error              { return nil }
func (m *mockUIController) StopServer()                     {}
func (m *mockUIController) StartGatewayServer() error       { return nil }
func (m *mockUIController) StopGatewayServer()              {}
func (m *mockUIController) ToggleAutoStart(enable bool) error { m.hubStatus.AutoStart = enable; return nil }

func (m *mockUIController) PairingSnapshot() (string, string, int, image.Image) {
	return m.pairCode, m.pairURI, m.pairRem, nil
}
func (m *mockUIController) GeneratePairingTicket() (string, string, error) {
	return "482913", "prism-node://pair?host=100.82.14.7:37225&code=482913", nil
}
func (m *mockUIController) RevokePairingTicket()         {}
func (m *mockUIController) MasterCount() int             { return 1 }
func (m *mockUIController) Masters() []protocol.AuthorizedMaster {
	return []protocol.AuthorizedMaster{{MasterID: "m1", MasterName: "MacBook Pro"}}
}
func (m *mockUIController) RevokeMaster(string) error { return nil }
func (m *mockUIController) RevokeAllMasters() error   { return nil }

func (m *mockUIController) SyncAllNodes(bool, bool) (int, error)         { return 0, nil }
func (m *mockUIController) SyncNode(string) (int, error)                 { return 0, nil }
func (m *mockUIController) CheckNodesHealth(bool)                        {}
func (m *mockUIController) CheckNodesHealthIfStale(int64, bool)          {}
func (m *mockUIController) SetUIVisible(bool)                            {}
func (m *mockUIController) IsSyncing() bool                              { return m.syncing }
func (m *mockUIController) PairedNodes() []config.PairedNode             { return m.pairedNodes }
func (m *mockUIController) NodeStates() map[string]hub.NodeRuntimeState  { return m.nodeStates }
func (m *mockUIController) PairByURI(string, string) (*config.PairedNode, error) {
	return nil, nil
}
func (m *mockUIController) PairDiscoveredNode(protocol.DiscoveredNode, string) (*config.PairedNode, error) {
	return nil, nil
}
func (m *mockUIController) UnpairNode(string) error             { return nil }
func (m *mockUIController) ToggleNodeEnabled(string, bool) error { return nil }

func (m *mockUIController) IsDiscoveryScanning() bool          { return m.discScanning }
func (m *mockUIController) SetDiscoveryScanning(b bool) error  { m.discScanning = b; return nil }
func (m *mockUIController) TriggerDiscoveryRescan()            {}
func (m *mockUIController) DiscoveredNodes() []protocol.DiscoveredNode {
	return m.discovered
}

func (m *mockUIController) ScanAsync(bool) {}
func (m *mockUIController) IsScanning() bool { return m.scanning }
func (m *mockUIController) SessionsVersion() uint64 { return 1 }
func (m *mockUIController) SessionCount() int { return len(m.sessions) }
func (m *mockUIController) SessionSummaries() []protocol.CanonicalSession {
	return m.sessions
}
func (m *mockUIController) SessionSummariesWithVersion() (uint64, []protocol.CanonicalSession) {
	return 1, m.sessions
}
func (m *mockUIController) QuerySessions(store.QueryFilter) (store.QueryResult, error) {
	items := make([]store.QueryItem, 0, len(m.sessions))
	for _, s := range m.sessions {
		items = append(items, store.QueryItem{Session: s, Snippet: s.Title})
	}
	return store.QueryResult{Items: items, TotalMatched: len(items)}, nil
}
func (m *mockUIController) CountsByNode() map[string]int  { return m.countsByNode }
func (m *mockUIController) DistinctProjects(string) []string { return m.projects }
func (m *mockUIController) LoadSessionDetail(globalID string) (*protocol.CanonicalSession, bool) {
	if s, ok := m.sessionDetail[globalID]; ok {
		return s, true
	}
	if len(m.sessions) > 0 {
		return &m.sessions[0], true
	}
	return nil, false
}
func (m *mockUIController) ToolStats() []ToolStat { return m.tools }

func (m *mockUIController) IsCLIInstalled() bool                  { return true }
func (m *mockUIController) IsSkillInstalled() bool                { return true }
func (m *mockUIController) InstallCLIAndSkill() ([]string, []string, error) { return nil, nil, nil }

func (m *mockUIController) MemoryStatus() memory.StatusSummary { return m.memSnap.Status }
func (m *mockUIController) MemoryReindex() (*memory.ReindexResult, error) {
	return &memory.ReindexResult{OK: true}, nil
}
func (m *mockUIController) MemoryContext(string, int) (*memory.ContextResponse, error) {
	return m.memSnap.Context, nil
}
func (m *mockUIController) MemorySearch(memory.SearchFilter) (*memory.SearchResponse, error) {
	return &memory.SearchResponse{OK: true, TotalMatched: len(m.memSnap.Notes), Items: m.memSnap.Notes}, nil
}
func (m *mockUIController) MemorySearchUnified(string, int) (memory.UnifiedSearchResult, error) {
	return memory.UnifiedSearchResult{}, nil
}
func (m *mockUIController) MemoryGetNote(relPath string) (*memory.NoteRecord, error) {
	for i := range m.memSnap.Notes {
		if m.memSnap.Notes[i].Path == relPath {
			return &m.memSnap.Notes[i], nil
		}
	}
	return nil, os.ErrNotExist
}
func (m *mockUIController) MemoryGetLinks(string) (*memory.LinksResponse, error) {
	return &memory.LinksResponse{OK: true}, nil
}
func (m *mockUIController) MemoryListInbox(string) ([]memory.InboxItem, error) {
	return m.memSnap.Inbox, nil
}
func (m *mockUIController) MemoryPropose(memory.ProposeRequest) (*memory.InboxItem, error) {
	return nil, nil
}
func (m *mockUIController) MemoryUpdateInbox(memory.InboxUpdateRequest) (*memory.InboxItem, error) {
	return nil, nil
}
func (m *mockUIController) MemoryUpdateInboxStatus(string, string) error { return nil }
func (m *mockUIController) MemoryDeleteInboxItem(string) bool            { return true }
func (m *mockUIController) MemoryLint() (*memory.LintReport, error)      { return m.memSnap.Lint, nil }
func (m *mockUIController) MemoryDiff() (*memory.DiffReport, error)      { return m.memSnap.Diff, nil }
func (m *mockUIController) MemoryVerify() (*memory.VerifyReport, error)  { return m.memSnap.VerifyReport, nil }
func (m *mockUIController) MemoryCommit(memory.CommitRequest) (*memory.CommitResponse, error) {
	return nil, nil
}
func (m *mockUIController) MemoryDiscardChanges() error               { return nil }
func (m *mockUIController) MemoryListRuns(int) ([]memory.RunRecord, error) { return m.memSnap.Runs, nil }
func (m *mockUIController) MemoryRecentActivity(int) []memory.ActivityItem { return m.memSnap.Activity }
func (m *mockUIController) MemorySessionLinks() map[string]memory.SessionMemoryLink {
	return m.memSnap.SessionLinks
}
func (m *mockUIController) MemoryStartDistill(bool) error                      { return nil }
func (m *mockUIController) MemoryStartDistillWithOptions(memory.DistillStartOptions) error {
	return nil
}
func (m *mockUIController) MemoryStopDistill()                                {}
func (m *mockUIController) MemoryDistillSnapshot() memory.DistillSnapshot     { return m.memSnap.Distill }
func (m *mockUIController) MemoryCopyablePrompt(bool) string                  { return "prompt" }
func (m *mockUIController) MemoryCopyablePromptForTarget(memory.DistillStartOptions) (string, error) {
	return "prompt", nil
}
func (m *mockUIController) MemoryCalendarMonth(int, int) (memory.CalendarMonthSummary, error) {
	return m.memSnap.CalendarMonth, nil
}
func (m *mockUIController) MemoryCalendarDayEntries(string) ([]memory.CalendarDaySessionItem, error) {
	return m.memSnap.SelectedDayEntries, nil
}
func (m *mockUIController) MemoryRecentBacklogDays(int) ([]memory.CalendarDaySummary, error) {
	return m.memSnap.RecentBacklogDays, nil
}
func (m *mockUIController) MemoryWeeklySummaries(int) ([]memory.WeeklySummary, error) {
	return m.memSnap.WeeklySummaries, nil
}
func (m *mockUIController) MemoryStartBackfill(memory.BackfillStartOptions) error { return nil }
func (m *mockUIController) MemoryCancelBackfill()                                 {}
func (m *mockUIController) MemoryResumeBackfill() error                           { return nil }
func (m *mockUIController) MemoryClearBackfill()                                  {}
func (m *mockUIController) MemorySelectBackfillLogDate(string)                    {}
func (m *mockUIController) MemoryBackfillSnapshot() memory.BackfillQueueState     { return m.memSnap.BackfillQueue }
func (m *mockUIController) MemoryStartFixBrokenLinks([]memory.LintIssue) error    { return nil }
func (m *mockUIController) MemoryStartFixGuardrails() error                       { return nil }
func (m *mockUIController) MemoryStartFixLintIssues(memory.LintFixCategory, []memory.LintIssue) error {
	return nil
}
func (m *mockUIController) MemoryStartFixAllHealthIssues() error                  { return nil }
func (m *mockUIController) MemoryStartFixHealthErrors() error                     { return nil }
func (m *mockUIController) MemoryRunnerCatalog(bool) memory.RunnerCatalog {
	if m.memSnap.RunnerCatalog != nil {
		return *m.memSnap.RunnerCatalog
	}
	return memory.RunnerCatalog{}
}
func (m *mockUIController) MemoryCachedRunnerCatalog() (memory.RunnerCatalog, bool) {
	if m.memSnap.RunnerCatalog != nil {
		return *m.memSnap.RunnerCatalog, true
	}
	return memory.RunnerCatalog{}, false
}
func (m *mockUIController) MemoryActiveThinkingOptions() []memory.ThinkingOption {
	return m.memSnap.ActiveThinkingOptions
}
func (m *mockUIController) MemoryTestACP() memory.ACPTestResult { return memory.ACPTestResult{} }
func (m *mockUIController) MemoryLastACPTestResult() *memory.ACPTestResult {
	return m.memSnap.ACPTestResult
}
func (m *mockUIController) MemoryToolStatus() MemoryToolStatus     { return m.memSnap.ToolStatus }
func (m *mockUIController) MemoryInstallAllTools() error           { return nil }
func (m *mockUIController) MemoryWikiSkillStatus() memory.WikiSkillStatus {
	return m.memSnap.WikiSkill
}
func (m *mockUIController) MemorySyncWikiSkill() (*memory.WikiSkillSummary, error) { return nil, nil }
func (m *mockUIController) MemoryDiscoverRepoSkills(string) ([]memory.WikiSkillSummary, error) {
	return nil, nil
}
func (m *mockUIController) MemoryImportCustomWikiSkill(string, string) (*memory.WikiSkillSummary, error) {
	return nil, nil
}
func (m *mockUIController) RestartCoreServices() error              { return nil }
func (m *mockUIController) ExportSessionMarkdown(*protocol.CanonicalSession) (string, error) {
	return "# export", nil
}
func (m *mockUIController) OpenDataDir() error     { return nil }
func (m *mockUIController) ShowToast(msg string)   { m.toast = msg; m.toastErr = false }
func (m *mockUIController) ShowErrorToast(msg string) { m.toast = msg; m.toastErr = true }
func (m *mockUIController) ToastIsError() bool     { return m.toastErr }
func (m *mockUIController) CurrentToast() string   { return m.toast }
func (m *mockUIController) RequestQuit()           {}

func newMockUIFixture(theme string) (*mockUIController, *uiWidgets) {
	now := time.Now()
	nowMs := now.UnixMilli()

	cfg := config.DefaultConfig()
	cfg.Theme = theme
	cfg.RoleMode = config.RoleMultiMaster
	cfg.NodeName = "Win-Workstation"
	cfg.Port = 37225
	cfg.GatewayPort = 11436
	cfg.GatewayEnabled = true
	cfg.BindInterface = "Tailscale"
	cfg.RelayRemoteSessions = true
	cfg.AutoSyncIntervalMinutes = 15
	cfg.EnabledTools = []string{"claude", "codex", "antigravity", "gemini", "cursor"}
	cfg.Memory.Enabled = true
	cfg.Memory.VaultPath = `D:\Vaults\PrismMemory`
	cfg.Memory.DeviceRole = config.MemoryRolePrimary
	cfg.Memory.AgentRunnerPreset = config.MemoryRunnerCodex
	cfg.Memory.HotMaxLines = 50
	cfg.Memory.BatchConcurrency = 4
	cfg.Memory.WikiSkillName = "ai-memory-wiki"
	cfg.Memory.DefaultLandingTab = "overview"

	sess1 := protocol.CanonicalSession{
		GlobalID:     "node-win:antigravity:sess-001",
		RawSessionID: "sess-001",
		NodeID:       "node-win",
		NodeName:     "Win-Workstation",
		Platform:     "windows",
		Tool:         "antigravity",
		ProjectName:  "PrismKit",
		ProjectPath:  `D:\Projects\prismkit`,
		GitBranch:    "main",
		Title:        "修复 Windows Go 客户端字体行高与垂直居中对齐问题",
		TurnCount:    3,
		StartedAtMs:  nowMs - 3600_000,
		UpdatedAtMs:  nowMs - 120_000,
		TouchedFiles: []string{
			"clients/prism-node/ui/fonts.go",
			"clients/prism-node/ui/theme.go",
			"clients/prism-node/ui/views_sessions.go",
			"clients/prism-node/ui/views_overlays.go",
			"clients/prism-node/ui/markdown.go",
		},
		Turns: []protocol.CanonicalTurn{
			{
				TurnIndex:   1,
				TimestampMs: nowMs - 3500_000,
				UserText:    "Go 版本的 UI 存在多处文字行高不对、按钮和输入框里文字偏上的问题。请帮我定位根因并给出修复方案，确保中英文混排和数字都在容器里垂直居中。",
				AssistantText: "### 根因定位\n\n通过检查 Gio v0.10.3 的文本排版源码和 Windows 系统字体 OpenType 表，定位到三个核心原因：\n\n1. `gtx.Constraints.Min.Y` 泄漏到 `widget.Label` 与 `material.Editor`，导致文字被贴顶绘制；\n2. `seguisb.ttf` 的 family name 是 `Segoe UI Semibold`，导致 `font.SemiBold` 无法命中；\n3. `Segoe UI` 与 `Microsoft YaHei UI` 的 `hhea.Ascender` 分别达到 `1.079em` 和 `1.016em`，行框高度明显高于 `Cascadia Mono`。\n\n> 修复方案：在内存中归一化 `hhea` 与 `OS/2` 度量，并在所有文本绘制封装内重置 `Min.Y = 0`。\n\n| 字体 | 原始 boxH | 归一化 boxH | 12sp 偏移 |\n| --- | --- | --- | --- |\n| Segoe UI | 1.330em | 1.190em | -0.17px |\n| Microsoft YaHei UI | 1.270em | 1.190em | -0.07px |\n| Cascadia Mono | 1.162em | 1.162em | +0.00px |\n\n```go\npatchVerticalMetricsInPlace(data, 0.94, -0.25)\ngtx.Constraints.Min.Y = 0\n```",
				ToolSummary: []string{
					"read_file clients/prism-node/ui/fonts.go",
					"read_file clients/prism-node/ui/theme.go",
					"run_command go test -v -run TestFont .",
				},
			},
			{
				TurnIndex:   2,
				TimestampMs: nowMs - 1800_000,
				UserText:    "修复后能自己写一套自动化截图和像素居中校验测试吗？",
				AssistantText: "可以。本机支持 Gio 原生 Direct3D 11 `headless.Window`，无需触碰你正在运行的窗口就能逐个组件验证：\n\n- 校验每个固定高度控件的墨迹像素垂直中心误差 `<= ±2.5px`；\n- 校验所有多行文本行距严格大于字高，绝不发生上下重叠；\n- 渲染全部 9 个页面和 5 个浮层的浅色、深色与 150% DPI 截图。",
			},
		},
	}

	sessions := []protocol.CanonicalSession{sess1}
	extraTitles := []struct {
		id, node, nodeName, plat, tool, proj, title string
		agoMs                                       int64
	}{
		{"node-mac:claude:sess-002", "node-mac", "MacBook Pro", "darwin", "claude", "PrismKit", "优化 AI Memory Vault 红线校验与 Diff 预览", 2400_000},
		{"node-win:codex:sess-003", "node-win", "Win-Workstation", "windows", "codex", "gleaning-web", "Refactor release feed caching and ETag headers", 7200_000},
		{"node-linux:gemini:sess-004", "node-linux", "Home-Server", "linux", "gemini", "PrismKit", "排查 Tailscale 多网卡发现端口绑定超时", 18000_000},
		{"node-win:cursor:sess-005", "node-win", "Win-Workstation", "windows", "cursor", "prism-node", "SQLite FTS5 中文 bigram 检索性能基准测试", 90000_000},
		{"node-mac:claude:sess-006", "node-mac", "MacBook Pro", "darwin", "claude", "PrismKit", "完善收件箱与知识库双向链接跳转交互", 190000_000},
	}
	for _, et := range extraTitles {
		sessions = append(sessions, protocol.CanonicalSession{
			GlobalID:    et.id,
			NodeID:      et.node,
			NodeName:    et.nodeName,
			Platform:    et.plat,
			Tool:        et.tool,
			ProjectName: et.proj,
			Title:       et.title,
			TurnCount:   8,
			UpdatedAtMs: nowMs - et.agoMs,
		})
	}

	notes := []memory.NoteRecord{
		{
			Path:              "10-Wiki/gio-line-height.md",
			Title:             "Gio 文本行高与 Windows 字体度量归一化策略",
			Layer:             memory.LayerWiki,
			NoteType:          "troubleshooting",
			Confidence:        "high",
			Reviewed:          true,
			Updated:           now.Format("2006-01-02"),
			LineCount:         68,
			IncomingLinkCount: 3,
			OutgoingLinkCount: 2,
			Sources:           []string{sess1.GlobalID, "node-mac:claude:sess-002"},
			Snippet:           "Windows 下 Segoe UI 和 Microsoft YaHei UI 的 hhea.Ascender 膨胀导致文字偏下与行框过高，通过在内存中补丁归一化到 0.94/-0.25 即可统一。",
			Body: "## 背景\n\nGio v0.10.3 将 `LineBounds.Gap` 全部放在基线下方，而 Windows 字体自带较高的 `hhea.Ascender`。\n\n## 核心做法\n\n- 统一注册 `seguisb.ttf` 的 typeface 为 `Segoe UI`（SemiBold）；\n- 在 `drawLabel` / `drawSingleLineLabel` 内重置 `gtx.Constraints.Min.Y = 0`；\n- 将 `Segoe UI` 与 `Microsoft YaHei UI` 的 `hhea` 度量归一化到 `0.94 / -0.25`。\n\n> 实测 12sp 中英混排文字垂直偏移从 `+0.76px` 降至 `-0.05px`。\n\n| 指标 | 修复前 | 修复后 |\n| --- | --- | --- |\n| 12sp 行框高 | 16.00px | 14.28px |\n| 垂直偏移 | +0.76px | -0.05px |",
		},
		{
			Path:              "10-Wiki/multi-master-sync.md",
			Title:             "多主同步防环路中继与 Ed25519 签名校验",
			Layer:             memory.LayerWiki,
			NoteType:          "architecture",
			Confidence:        "low",
			Reviewed:          false,
			Updated:           now.AddDate(0, 0, -2).Format("2006-01-02"),
			LineCount:         94,
			IncomingLinkCount: 1,
			Sources:           []string{"node-linux:gemini:sess-004"},
			Snippet:           "节点间通过上一跳 hop 过滤杜绝回声循环，每次同步请求携带时间戳与 Ed25519 签名防止重放攻击。",
		},
		{
			Path:       "20-Memory/hot.md",
			Title:      "Hot Context",
			Layer:      memory.LayerMemory,
			NoteType:   "memory",
			Confidence: "high",
			Updated:    now.Format("2006-01-02"),
			LineCount:  54,
			Snippet:    "当前活跃优先级：完成 Go 客户端全量 UI 行高与对齐修复，构建并运行 headless 截图回归。",
		},
		{
			Path:       "30-Daily/2026-12-30.md",
			Title:      "2026-12-30 每日复盘",
			Layer:      memory.LayerMemory,
			NoteType:   "daily",
			Confidence: "high",
			Updated:    now.Format("2006-01-02"),
			LineCount:  42,
			Snippet:    "完成 Windows 字体度量归一化、Min.Y 泄漏修复与 headless UI 自动化测试搭建。",
		},
	}

	inbox := []memory.InboxItem{
		{
			ID:               "ib-001",
			Kind:             "decision",
			Title:            "Gio 控件封装必须重置 Min.Y = 0 以防 Flex 顶对齐",
			Content:          "在 Gio 的 layout.Flex 中，父容器的 Min.Y 会传递给所有子控件。widget.Label 会先从 y=0 画字再把 Dimensions.Size.Y 撑到 Min.Y，导致文字贴顶。所有文本辅助函数在调用 Layout 前必须清空 gtx.Constraints.Min.Y。",
			Why:              "防止按钮、芯片、下拉菜单、命令面板中出现文字偏上、图标居中的错位问题。",
			Project:          "PrismKit",
			TargetPath:       "10-Wiki/gio-line-height.md",
			SessionGlobalID:  sess1.GlobalID,
			Status:           memory.InboxPending,
			SimilarNotePath:  "10-Wiki/gio-line-height.md",
			SimilarNoteTitle: "Gio 文本行高与 Windows 字体度量归一化策略",
			CreatedAtMs:      nowMs - 900_000,
			UpdatedAtMs:      nowMs - 900_000,
		},
		{
			ID:          "ib-002",
			Kind:        "convention",
			Title:       "SQLite FTS5 中文查询统一使用 bigram 分词",
			Content:     "对于 CJK 连续字符，在写入与查询两侧都按二元组展开索引，保证 2 字以上的中文关键词都能精准命中。",
			Project:     "prism-node",
			Status:      memory.InboxPending,
			CreatedAtMs: nowMs - 7200_000,
		},
		{
			ID:          "ib-003",
			Kind:        "pitfall",
			Title:       "Windows TempDir 清理前需确保关闭 SQLite 句柄",
			Content:     "测试里创建 NodeApp 后必须 defer app.Close()，否则 Windows 下删除临时目录会报文件占用错误。",
			Project:     "PrismKit",
			TargetPath:  "10-Wiki/windows-testing.md",
			Status:      memory.InboxApplied,
			CreatedAtMs: nowMs - 86400_000,
		},
	}

	// Calendar days for current month covering all 5 states.
	year, month := now.Year(), int(now.Month())
	lastDay := time.Date(year, time.Month(month+1), 0, 0, 0, 0, 0, time.Local).Day()
	calDays := make([]memory.CalendarDaySummary, 0, lastDay)
	for d := 1; d <= lastDay; d++ {
		dateKey := time.Date(year, time.Month(month), d, 0, 0, 0, 0, time.Local).Format("2006-01-02")
		st := memory.DayStateEmpty
		tot, dist, und, late := 0, 0, 0, 0
		hasNote := false
		notePath := ""
		switch d % 5 {
		case 0:
			st = memory.DayStatePartial
			tot, dist, und, late, hasNote = 2, 1, 1, 0, true
			notePath = "30-Daily/" + dateKey + ".md"
		case 1:
			st = memory.DayStateDistilled
			tot, dist, hasNote = 5, 5, true
			notePath = "30-Daily/" + dateKey + ".md"
		case 2:
			st = memory.DayStatePartial
			tot, dist, und, late, hasNote = 6, 4, 2, 1, true
			notePath = "30-Daily/" + dateKey + ".md"
		case 3:
			st = memory.DayStateMissingDaily
			tot, dist = 3, 3
		case 4:
			st = memory.DayStatePending
			tot, und = 4, 4
		}
		isFuture := d > now.Day()
		if isFuture {
			st = memory.DayStateEmpty
			tot, dist, und, late, hasNote = 0, 0, 0, 0, false
		}
		calDays = append(calDays, memory.CalendarDaySummary{
			DateKey:             dateKey,
			TotalSessions:       tot,
			DistilledSessions:   dist,
			UndistilledSessions: und,
			LateSyncedSessions:  late,
			HasDailyNote:        hasNote,
			DailyNotePath:       notePath,
			DeviceBreakdown:     map[string]int{"Win-Workstation": maxInt(tot-1, 0), "MacBook Pro": minInt(tot, 1)},
			State:               st,
			IsToday:             d == now.Day(),
			IsFuture:            isFuture,
		})
	}
	todayKey := now.Format("2006-01-02")

	lint := &memory.LintReport{
		OK:           true,
		CheckedAtMs:  nowMs - 600_000,
		VaultPath:    cfg.Memory.VaultPath,
		NoteCount:    42,
		HotLineCount: 54,
		HotMaxLines:  50,
		HealthLevel:  "error",
		BrokenLinks: []memory.LintIssue{
			{ID: "brk-1", Category: string(memory.LintFixBrokenLink), Severity: "error", Path: "10-Wiki/gio-line-height.md", Message: "失效链接：[[missing-font-guide]]", Detail: "missing-font-guide"},
		},
		UnprocessedRaw: []string{"00-Raw/2026-12-29-notes.md"},
		OrphanNotes:    []string{"10-Wiki/orphan-tip.md"},
		UnindexedWiki:  []string{"10-Wiki/multi-master-sync.md"},
		LowConfidence:  []string{"10-Wiki/multi-master-sync.md"},
		MissingFrontmatter: []memory.LintIssue{
			{ID: "fm-1", Category: string(memory.LintFixMissingFrontmatter), Severity: "warning", Path: "10-Wiki/draft.md", Message: "缺少 updated 字段"},
		},
	}

	diffRep := &memory.DiffReport{
		OK:           true,
		VaultPath:    cfg.Memory.VaultPath,
		IsGitRepo:    true,
		Branch:       "main",
		ChangedFiles: []string{"10-Wiki/gio-line-height.md", "20-Memory/hot.md"},
		Files: []memory.DiffFileStat{
			{Path: "10-Wiki/gio-line-height.md", Status: "M", Additions: 18, Deletions: 4, Diff: "@@ -10,6 +10,12 @@\n-旧规则：LineHeightScale = 1.25\n+新规则：LineHeightScale >= 1.40，并且 Min.Y 重置为 0"},
			{Path: "20-Memory/hot.md", Status: "M", Additions: 6, Deletions: 2, IsNew: false},
		},
		VerifyReport: memory.VerifyReport{
			OK:           true,
			Passed:       false,
			HotLineCount: 54,
			HotMaxLines:  50,
			Violations: []memory.VerifyViolation{
				{Rule: memory.RuleHotLineLimit, Path: "20-Memory/hot.md", Message: "当前 54 行，超出上限 50 行；请精简已完成事项或移入归档。"},
			},
		},
	}

	memSnap := MemorySnapshot{
		Status: memory.StatusSummary{
			OK:                      true,
			Enabled:                 true,
			VaultPath:               cfg.Memory.VaultPath,
			VaultExists:             true,
			IsGitRepo:               true,
			Branch:                  "main",
			TotalNotes:              42,
			CountsByLayer:           map[string]int{memory.LayerWiki: 28, memory.LayerMemory: 12, memory.LayerRaw: 2},
			PendingInboxCount:       2,
			UndistilledSessionCount: 7,
			LastDailyCursorMs:       nowMs - 86400_000,
			LastIndexedAtMs:         nowMs - 300_000,
			LintHealth:              "error",
			LintIssueCount:          6,
			HotLineCount:            54,
			HotMaxLines:             50,
			GitDirtyCount:           2,
		},
		Lint: lint,
		Context: &memory.ContextResponse{
			OK:           true,
			VaultPath:    cfg.Memory.VaultPath,
			DeviceRole:   config.MemoryRolePrimary,
			HotLineCount: 54,
			HotMaxLines:  50,
			TotalChars:   4280,
			MaxChars:     6000,
			Markdown:     "# Context\n\n- 完成 Gio 行高与对齐修复",
			Sections: []memory.ContextSection{
				{Path: "20-Memory/profile.md", Title: "用户画像", CharCount: 920, Content: "偏好简洁、高精度排版，重视 Windows 与 macOS 双端一致性。\n\n- 编辑器：VS Code / Antigravity\n- 语言：中文优先，技术术语保留英文"},
				{Path: "20-Memory/hot.md", Title: "近期热点", CharCount: 1860, Truncated: true, Content: "## 当前任务\n\n1. 归一化 Windows 字体 `hhea.Ascender` / `Descender`；\n2. 清除所有 `Min.Y` 泄漏；\n3. 建立 `headless` 截图与像素回归测试。"},
				{Path: "10-Wiki/gio-line-height.md", Title: "项目决策", CharCount: 1500, Content: "统一使用 `drawSingleLineLabel` 处理所有单行按钮、徽章与标签；多行正文使用 `1.42`–`1.50` 行高缩放。"},
			},
		},
		Inbox: notesInboxCopy(inbox),
		Notes: notes,
		Runs: []memory.RunRecord{
			{ID: "run-1", StartedAtMs: nowMs - 86400_000, DurationSec: 38.4, Kind: "daily", Runner: "codex", ExitCode: 0, Succeeded: true, ChangedFileCount: 3, AppliedInboxCount: 2, CommitHash: "a1b2c3d"},
		},
		Activity: []memory.ActivityItem{
			{Timestamp: "10:15", Summary: "修复 Windows 字体行高与 Min.Y 泄漏，完成 30 张 UI 截图回归检查", Kind: "daily", CommitHash: "a1b2c3d"},
			{Timestamp: "昨天", Summary: "收件箱新增 2 条决策候选，已关联到 PrismKit 会话", Kind: "inbox"},
			{Timestamp: "2 天前", Summary: "同步 MacBook Pro 的 14 条会话，新增 2 个 Wiki 词条", Kind: "sync"},
		},
		Distill: memory.DistillSnapshot{
			Kind:             "daily",
			Runner:           "codex",
			Log:              "› prism-memory context --project PrismKit\n✓ Loaded 42 notes\n› Editing 10-Wiki/gio-line-height.md\nPASS verify-vault (4/5 rules)",
			HasResult:        true,
			Succeeded:        true,
			LastRunSucceeded: boolPtr(true),
		},
		Diff:         diffRep,
		VerifyReport: &diffRep.VerifyReport,
		SessionLinks: map[string]memory.SessionMemoryLink{
			sess1.GlobalID: {Status: memory.DistillProposed, InboxIDs: []string{"ib-001"}},
			"node-mac:claude:sess-002": {Status: memory.DistillDistilled, NotePaths: []string{"10-Wiki/gio-line-height.md"}, NoteTitles: []string{"Gio 行高归一化"}},
		},
		ToolStatus: MemoryToolStatus{
			SessionCLIInstalled: true,
			SessionCLIPath:      `C:\Users\L\.local\bin\prism-sessions.exe`,
			MemoryCLIInstalled:  true,
			MemoryCLIPath:       `C:\Users\L\.local\bin\prism-memory.exe`,
			SessionSkillDirs: []SkillDirStatus{
				{Dir: `C:\Users\L\.claude\skills`, Label: "Claude", Installed: true, UpToDate: true},
				{Dir: `C:\Users\L\.codex\skills`, Label: "Codex", Installed: true, UpToDate: false},
			},
		},
		WikiSkill: memory.WikiSkillStatus{
			VaultConfigured:  true,
			Installed:        true,
			ConfiguredSource: "builtin",
			ConfiguredName:   "ai-memory-wiki",
			ActiveSkill: &memory.WikiSkillSummary{
				Name:         "ai-memory-wiki",
				RelativePath: ".agents/skills/ai-memory-wiki",
				Source:       "builtin",
			},
		},
		CalendarYear:     year,
		CalendarMonthNum: month,
		CalendarMonth: memory.CalendarMonthSummary{
			Year:                  year,
			Month:                 month,
			Days:                  calDays,
			PendingDayKeys:        []string{todayKey},
			TotalSessionsInMonth:  48,
			TotalUndistilledInMon: 7,
			DistilledDayCount:     6,
		},
		SelectedCalendarDate: todayKey,
		SelectedDayEntries: []memory.CalendarDaySessionItem{
			{Entry: store.CalendarEntry{GlobalID: sess1.GlobalID, Tool: sess1.Tool, Title: sess1.Title, NodeName: sess1.NodeName}, Distilled: false},
			{Entry: store.CalendarEntry{GlobalID: "node-mac:claude:sess-002", Tool: "claude", Title: "优化 AI Memory Vault 红线校验", NodeName: "MacBook Pro"}, Distilled: true},
		},
		WeeklySummaries: []memory.WeeklySummary{
			{WeekKey: "2026-W53", StartDateKey: "2026-12-28", EndDateKey: "2027-01-03", DailyNoteCount: 3, TotalSessions: 14, UndistilledSessions: 3, State: memory.WeekStateReady, IsCurrentWeek: true},
			{WeekKey: "2026-W52", StartDateKey: "2026-12-21", EndDateKey: "2026-12-27", DailyNoteCount: 5, TotalSessions: 26, HasWeeklyNote: true, WeeklyNotePath: "30-Daily/2026-W52.md", State: memory.WeekStateCompleted},
			{WeekKey: "2026-W51", StartDateKey: "2026-12-14", EndDateKey: "2026-12-20", DailyNoteCount: 0, TotalSessions: 8, State: memory.WeekStateSessionsOnly},
		},
		RunnerCatalog: &memory.RunnerCatalog{
			Models: []memory.DiscoveredModel{{ID: "o4-mini", Title: "o4-mini"}, {ID: "gpt-5", Title: "gpt-5"}},
		},
		ActiveThinkingOptions: []memory.ThinkingOption{{ID: "medium", Title: "中"}, {ID: "high", Title: "高"}},
	}

	mock := &mockUIController{
		cfg:      *cfg,
		identity: protocol.NodeIdentity{NodeID: "node-win", NodeName: "Win-Workstation"},
		hubStatus: hub.StatusSnapshot{
			RoleMode:          config.RoleMultiMaster,
			SyncMode:          config.SyncIncrementalMirror,
			WorkerRunning:     true,
			WorkerPort:        37225,
			BoundIP:           "100.82.14.7",
			BindInterface:     "Tailscale",
			GatewayRunning:    true,
			GatewayPort:       11436,
			RelayEnabled:      true,
			TotalSessionCount: 194,
			LocalSessionCount: 128,
			LastSyncMs:        nowMs - 180_000,
		},
		pairedNodes: []config.PairedNode{
			{NodeID: "node-mac", NodeName: "MacBook Pro", Platform: "darwin", HostPort: "100.82.14.2:37225", Enabled: true, LastSyncedAtMs: nowMs - 180_000, CachedSessionCount: 46},
			{NodeID: "node-linux", NodeName: "Home-Server", Platform: "linux", HostPort: "100.82.14.9:37225", Enabled: true, LastSyncedAtMs: nowMs - 7200_000, CachedSessionCount: 20},
		},
		nodeStates: map[string]hub.NodeRuntimeState{
			"node-mac":   {Online: true, LastCheckedMs: nowMs - 60_000},
			"node-linux": {Online: false, LastCheckedMs: nowMs - 60_000},
		},
		discovered: []protocol.DiscoveredNode{
			{ID: "disc-1", NodeID: "node-dev", NodeName: "iPad-Mini-Lab", Platform: "darwin", HostPort: "192.168.1.88:37225", Source: protocol.DiscoverySourceLAN, PairingOpen: true},
		},
		discScanning: true,
		tools: []ToolStat{
			{ID: "antigravity", Name: "Antigravity", Count: 52, Detected: true, Enabled: true},
			{ID: "claude", Name: "Claude Code", Count: 64, Detected: true, Enabled: true},
			{ID: "codex", Name: "Codex", Count: 48, Detected: true, Enabled: true},
			{ID: "gemini", Name: "Gemini CLI", Count: 18, Detected: true, Enabled: true},
			{ID: "cursor", Name: "Cursor", Count: 12, Detected: true, Enabled: true},
		},
		sessions:      sessions,
		sessionDetail: map[string]*protocol.CanonicalSession{sess1.GlobalID: &sess1},
		countsByNode:  map[string]int{"node-mac": 46, "node-linux": 20},
		projects:      []string{"PrismKit", "gleaning-web", "prism-node"},
		memSnap:       memSnap,
		pairCode:      "482913",
		pairURI:       "prism-node://pair?host=100.82.14.7:37225&code=482913",
		pairRem:       245,
	}

	w := newUIWidgets(func() {})
	// Pre-populate cache so layoutRoot does not spawn background refresh goroutines.
	w.mem.mu.Lock()
	w.mem.initialized = true
	w.mem.lastRefresh = time.Now()
	w.mem.lastSessionsVer = mock.SessionsVersion()
	w.mem.snap = memSnap
	w.mem.lastNotePath = notes[0].Path
	w.mem.noteDetail = &notes[0]
	w.mem.noteLinks = &memory.LinksResponse{
		OK:    true,
		Path:  notes[0].Path,
		Title: notes[0].Title,
		Outgoing: []memory.LinkInfo{
			{Target: "multi-master-sync", RawTarget: "multi-master-sync", ResolvedPath: notes[1].Path, Exists: true},
			{Target: "missing-font-guide", RawTarget: "missing-font-guide", Exists: false},
		},
		Incoming: []memory.LinkInfo{
			{Target: "2026-12-30", RawTarget: "2026-12-30", ResolvedPath: notes[3].Path, Exists: true},
		},
	}
	w.mem.mu.Unlock()
	w.context.autoSelected = true
	w.context.project = "PrismKit"
	w.mem.mu.Lock()
	w.mem.lastCtxProj = "PrismKit"
	w.mem.mu.Unlock()
	w.sessions.selectedSessID = sess1.GlobalID
	w.sessions.renderMarkdown = true
	w.kb.selected = notes[0].Path
	w.kb.layer = memory.LayerWiki
	w.kb.openLint["broken_link"] = true
	w.inbox.selectedID = inbox[0].ID
	w.distill.openFile = diffRep.Files[0].Path
	w.distill.logFolded = false
	w.landingApplied = true

	return mock, w
}

func notesInboxCopy(in []memory.InboxItem) []memory.InboxItem {
	out := make([]memory.InboxItem, len(in))
	copy(out, in)
	return out
}

func boolPtr(b bool) *bool { return &b }

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func newTestTheme() *material.Theme {
	shaper, _ := loadShaper()
	th := material.NewTheme()
	th.Shaper = shaper
	th.Face = uiTypeface
	return th
}

func colorDist(a, b color.NRGBA) int {
	dr := int(a.R) - int(b.R)
	dg := int(a.G) - int(b.G)
	db := int(a.B) - int(b.B)
	if dr < 0 {
		dr = -dr
	}
	if dg < 0 {
		dg = -dg
	}
	if db < 0 {
		db = -db
	}
	return dr + dg + db
}

func renderWidgetAndMeasureInkY(t *testing.T, w *headless.Window, th *material.Theme, metric unit.Metric, canvasW, canvasH int, widgetFn func(layout.Context) layout.Dimensions, inkColor color.NRGBA) (dims layout.Dimensions, minY, maxY int, found bool) {
	t.Helper()
	var ops op.Ops
	bg := color.NRGBA{R: 0xFF, G: 0xFF, B: 0xFF, A: 0xFF}
	// Render widget centered horizontally at y=0, full max width canvasW.
	paint.Fill(&ops, bg)
	gtx := layout.Context{
		Ops: &ops,
		Constraints: layout.Constraints{
			Max: image.Pt(canvasW, canvasH),
		},
		Metric: metric,
		Now:    time.Now(),
	}
	dims = widgetFn(gtx)
	if err := w.Frame(&ops); err != nil {
		t.Fatalf("headless Frame failed: %v", err)
	}
	img := image.NewRGBA(image.Rect(0, 0, canvasW, canvasH))
	if err := w.Screenshot(img); err != nil {
		t.Fatalf("headless Screenshot failed: %v", err)
	}
	minY = canvasH
	maxY = -1
	for y := 0; y < dims.Size.Y && y < canvasH; y++ {
		for x := 0; x < dims.Size.X && x < canvasW; x++ {
			c := img.RGBAAt(x, y)
			nc := color.NRGBA{R: c.R, G: c.G, B: c.B, A: c.A}
			// Match pixels close to requested ink color (handles anti-aliasing).
			if colorDist(nc, inkColor) < 220 {
				if y < minY {
					minY = y
				}
				if y > maxY {
					maxY = y
				}
				found = true
			}
		}
	}
	return dims, minY, maxY, found
}

func TestUIWidgetVerticalCenteringAndBounds(t *testing.T) {
	th := newTestTheme()
	p := resolvePalette("light")
	syncThemePalette(th, p)
	p.TextPrimary = rgb(0x111111)
	p.TextSecondary = rgb(0x111111)
	p.TextTertiary = rgb(0x111111)
	p.ActionPrimary = rgb(0x111111)
	p.OnActionPrimary = rgb(0xFFFFFF)

	for _, scale := range []float32{1.0, 1.5} {
		canvasW := int(math.Ceil(float64(360 * scale)))
		canvasH := int(math.Ceil(float64(90 * scale)))
		win, err := headless.NewWindow(canvasW, canvasH)
		if err != nil {
			t.Fatalf("headless.NewWindow(%dx%d): %v", canvasW, canvasH, err)
		}
		metric := unit.Metric{PxPerDp: scale, PxPerSp: scale}
		// High-contrast ink color for reliable detection.
		ink := rgb(0xD9002B)
		pTest := p
		pTest.TextPrimary = ink
		pTest.TextSecondary = ink
		pTest.TextTertiary = ink
		pTest.BorderSubtle = color.NRGBA{}
		pTest.BorderStrong = color.NRGBA{}
		pTest.FillSecondary = rgb(0xFFFFFF)
		pTest.SurfaceCard = rgb(0xFFFFFF)
		pTest.SurfaceBase = rgb(0xFFFFFF)
		pTest.SurfaceRaised = rgb(0xFFFFFF)
		pTest.ActionPrimary = rgb(0x1A1A1A)
		pTest.OnActionPrimary = ink

		var btn widget.Clickable
		var segBtns [2]widget.Clickable
		var searchEd, textEd, portEd, palEd widget.Editor
		searchEd.SetText("中文 ABC 123")
		textEd.SetText("PrismKit 测试路径")
		portEd.SetText("11436")
		palEd.SetText("搜索命令 CmdK")
		var emptySearchEd, emptyTextEd widget.Editor

		cases := []struct {
			name      string
			expectHDp unit.Dp // 0 means check ink centering inside returned dims.Size.Y
			maxDelta  float64
			ink       color.NRGBA
			fn        func(layout.Context) layout.Dimensions
		}{
			{"navRow", 30, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawNavRow(gtx, th, pTest, &btn, iconNone, "全部会话 ABC", false, nil)
			}},
			{"sidebarFilterRow", 32, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawSidebarFilterRow(gtx, th, pTest, &btn, iconNone, "筛选条目 Test", false, nil)
			}},
			{"pillButton_normal", 32, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawPillButton(gtx, th, pTest, &btn, "立即同步 Sync", rolePrimary, false)
			}},
			{"pillButton_small", 26, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawPillButton(gtx, th, pTest, &btn, "提炼要点", rolePrimary, true)
			}},
			{"disabledIconPill_normal", 32, 2.5 * float64(scale), color.NRGBA{R: 0xEC, G: 0x80, B: 0x95, A: 0xFF}, func(gtx layout.Context) layout.Dimensions {
				return drawDisabledIconPillButton(gtx, th, pTest, iconNone, "不可用 Disabled", roleSecondary, false)
			}},
			{"disabledIconPill_small", 26, 2.5 * float64(scale), color.NRGBA{R: 0xEC, G: 0x80, B: 0x95, A: 0xFF}, func(gtx layout.Context) layout.Dimensions {
				return drawDisabledIconPillButton(gtx, th, pTest, iconNone, "补齐中 1/3", roleSecondary, true)
			}},
			{"segmentedControl", 28, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawSegmentedControl(gtx, th, pTest, []*widget.Clickable{&segBtns[0], &segBtns[1]}, []string{"对话", "大纲"}, 0)
			}},
			{"capsuleSegmented", 28, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawCapsuleSegmented(gtx, th, pTest, []*widget.Clickable{&segBtns[0], &segBtns[1]}, []string{"每日", "每周"}, 0, 28)
			}},
			{"searchField_hint", 32, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawSearchField(gtx, th, pTest, &emptySearchEd, nil, "搜索会话或项目…")
			}},
			{"searchField_filled", 32, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawSearchField(gtx, th, pTest, &searchEd, nil, "hint")
			}},
			{"textInput_hint", 30, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawTextInput(gtx, th, pTest, &emptyTextEd, "输入 Vault 目录路径")
			}},
			{"textInput_filled", 30, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawTextInput(gtx, th, pTest, &textEd, "hint")
			}},
			{"portInput", 30, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawPortInput(gtx, th, pTest, &portEd, "11436")
			}},
			{"dropdownTrigger", 28, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawDropdownTrigger(gtx, th, pTest, &btn, iconNone, "项目：PrismKit")
			}},
			{"filterChip", 24, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawFilterChip(gtx, th, pTest, &btn, iconNone, "Wiki 28", "", false, false)
			}},
			{"subChip", 22, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawSubChip(gtx, th, pTest, &btn, "architecture 4", false)
			}},
			{"linkChip", 22, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawLinkChip(gtx, th, pTest, &btn, iconNone, "双向链接", false)
			}},
			{"badgePill", 0, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawBadgePill(gtx, th, pTest, "已检测 OK", rgb(0xFFFFFF), ink)
			}},
			{"keycap", 18, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawKeycap(gtx, th, pTest, "esc")
			}},
			{"cardHead", 44, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				return drawCardHead(gtx, th, pTest, "字符预算", "6000", nil)
			}},
			{"commandPaletteHeader", 50, 2.5 * float64(scale), ink, func(gtx layout.Context) layout.Dimensions {
				hPx := gtx.Dp(50)
				gtx.Constraints.Min.Y = hPx
				gtx.Constraints.Max.Y = hPx
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						gtx.Constraints.Min.Y = 0
						palEd.SingleLine = true
						e := material.Editor(th, &palEd, "hint")
						e.Font.Typeface = uiTypeface
						e.Color = pTest.TextPrimary
						e.HintColor = pTest.TextTertiary
						e.TextSize = 14.5
						return e.Layout(gtx)
					}),
				)
			}},
		}

		for _, tc := range cases {
			dims, minY, maxY, found := renderWidgetAndMeasureInkY(t, win, th, metric, canvasW, canvasH, tc.fn, tc.ink)
			if tc.expectHDp > 0 {
				wantH := metric.Dp(tc.expectHDp)
				if absInt(dims.Size.Y-wantH) > 1 {
					t.Errorf("[%.1fx] %s height=%dpx, want %dpx", scale, tc.name, dims.Size.Y, wantH)
				}
			}
			if !found {
				t.Errorf("[%.1fx] %s rendered no detectable text ink pixels (dims=%v)", scale, tc.name, dims.Size)
				continue
			}
			inkMid := float64(minY+maxY) / 2.0
			boxMid := float64(dims.Size.Y-1) / 2.0
			delta := inkMid - boxMid
			if math.Abs(delta) > tc.maxDelta {
				t.Errorf("[%.1fx] %s vertical centering off: ink=[%d..%d] mid=%.2f boxH=%d boxMid=%.2f delta=%+.2fpx (max ±%.2fpx)",
					scale, tc.name, minY, maxY, inkMid, dims.Size.Y, boxMid, delta, tc.maxDelta)
			}
		}

		// Verify enabled vs disabled pill button heights match identically.
		var ops1, ops2 op.Ops
		gtx1 := layout.Context{Ops: &ops1, Constraints: layout.Constraints{Max: image.Pt(canvasW, canvasH)}, Metric: metric}
		gtx2 := layout.Context{Ops: &ops2, Constraints: layout.Constraints{Max: image.Pt(canvasW, canvasH)}, Metric: metric}
		hEn := drawIconPillButton(gtx1, th, pTest, &btn, iconSparkles, "AI 修复", roleSecondary, true).Size.Y
		hDis := drawDisabledIconPillButton(gtx2, th, pTest, iconSparkles, "AI 修复", roleSecondary, true).Size.Y
		if hEn != hDis {
			t.Errorf("[%.1fx] enabled vs disabled small icon pill height mismatch: %d vs %d", scale, hEn, hDis)
		}

		win.Release()
	}
}

func absInt(x int) int {
	if x < 0 {
		return -x
	}
	return x
}

func TestUIMultiLineNoOverlapAndBounds(t *testing.T) {
	shaper, _ := loadShaper()
	th := newTestTheme()

	samples := []struct {
		name  string
		tf    font.Typeface
		size  float32
		scale float32
		text  string
	}{
		{"heading-22", uiTypeface, 22, 1.32, "Gio 文本行高与 Windows 字体度量归一化策略分析\n第二行标题测试"},
		{"heading-18", uiTypeface, 18, 1.36, "修复 Windows Go 客户端字体行高与垂直居中对齐问题\nSecond Line Title"},
		{"body-13", uiTypeface, 13, 1.48, "第一行中文与 English 123 混排正文。\n第二行包含 gjpqy 下伸字母和汉字高度。\n第三行检验行间距舒适且不重叠。"},
		{"list-13", uiTypeface, 13, 1.46, "列表第一行说明文本与中英文混合。\n列表第二行说明文本检查垂直间距。"},
		{"table-cell-12", uiTypeface, 12, 1.42, "表格单元格第一行\n表格单元格第二行 gjpqy"},
		{"subtitle-11.2", uiTypeface, 11.2, 1.42, "说明文字第一行包含 English 字符\n说明文字第二行检验行距"},
		{"toast-12", uiTypeface, 12, 1.38, "同步完成，更新 194 条会话\n第二行错误详情提示"},
		{"code-11.5", monoTypeface, 11.5, 1.44, "func main() {\n    return nil\n}"},
		{"tool-line-10.6", monoTypeface, 10.6, 1.42, "read_file fonts.go\nrun_command go test ."},
	}

	for _, sc := range samples {
		px := fixed.Int26_6(math.Round(float64(sc.size) * 64))
		shaper.LayoutString(text.Parameters{
			Font:            font.Font{Typeface: sc.tf, Weight: font.Normal},
			PxPerEm:         px,
			LineHeightScale: sc.scale,
			MaxWidth:        2000,
		}, sc.text)
		var lineYs []int
		var maxAsc, maxDesc float64
		prevY := -1 << 30
		for {
			g, ok := shaper.NextGlyph()
			if !ok {
				break
			}
			if int(g.Y) != prevY {
				lineYs = append(lineYs, int(g.Y))
				prevY = int(g.Y)
			}
			if a := float64(g.Ascent) / 64.0; a > maxAsc {
				maxAsc = a
			}
			if d := float64(g.Descent) / 64.0; d > maxDesc {
				maxDesc = d
			}
		}
		if len(lineYs) < 2 {
			t.Fatalf("%s expected >=2 lines, got %d", sc.name, len(lineYs))
		}
		delta := lineYs[1] - lineYs[0]
		minNeeded := int(math.Ceil(maxAsc + maxDesc))
		if delta <= minNeeded {
			t.Errorf("%s overlap risk: baselineDelta=%dpx <= asc+desc=%dpx (asc=%.2f desc=%.2f scale=%.2f)",
				sc.name, delta, minNeeded, maxAsc, maxDesc, sc.scale)
		}
	}

	// Verify roleAvatarTextTopDp aligns 13sp line 1 center with 22dp avatar center.
	for _, scale := range []float32{1.0, 1.5} {
		var ops op.Ops
		gtx := layout.Context{Ops: &ops, Metric: unit.Metric{PxPerDp: scale, PxPerSp: scale}}
		topDp := roleAvatarTextTopDp(gtx, th, 13, 22)
		topPx := gtx.Dp(topDp)
		var scratch op.Ops
		lbl := material.Label(th, 13, "中Ag")
		lbl.Font.Typeface = uiTypeface
		lbl.MaxLines = 1
		boxH := lbl.Layout(layout.Context{
			Ops:         &scratch,
			Constraints: layout.Constraints{Max: image.Pt(2000, 2000)},
			Metric:      gtx.Metric,
		}).Size.Y
		avatarPx := gtx.Dp(22)
		lineCenter := float64(topPx) + float64(boxH)/2.0
		avatarCenter := float64(avatarPx) / 2.0
		if math.Abs(lineCenter-avatarCenter) > 1.5 {
			t.Errorf("[%.1fx] roleAvatarTextTopDp=%.2fdp misaligned: lineCenter=%.2f avatarCenter=%.2f (boxH=%d avatarPx=%d)",
				scale, topDp, lineCenter, avatarCenter, boxH, avatarPx)
		}
	}
}

func savePNG(t *testing.T, path string, img *image.RGBA) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", path, err)
	}
	f, err := os.Create(path)
	if err != nil {
		t.Fatalf("create %s: %v", path, err)
	}
	defer f.Close()
	if err := png.Encode(f, img); err != nil {
		t.Fatalf("encode %s: %v", path, err)
	}
}

func hasPixelVariance(img *image.RGBA) bool {
	b := img.Bounds()
	first := img.RGBAAt(b.Min.X, b.Min.Y)
	stepX := maxInt(b.Dx()/24, 1)
	stepY := maxInt(b.Dy()/24, 1)
	for y := b.Min.Y; y < b.Max.Y; y += stepY {
		for x := b.Min.X; x < b.Max.X; x += stepX {
			if img.RGBAAt(x, y) != first {
				return true
			}
		}
	}
	return false
}

func TestUIFullPagesRenderAndSnapshots(t *testing.T) {
	shotDir := os.Getenv("PRISM_UI_SNAPSHOT_DIR")
	th := newTestTheme()

	type shotSpec struct {
		name  string
		theme string
		wDp   int
		hDp   int
		scale float32
		setup func(*mockUIController, *uiWidgets)
	}

	shots := []shotSpec{
		{"01_overview_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageOverview)
		}},
		{"02_sessions_chat_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageSessions)
			u.sessions.viewMode = "chat"
		}},
		{"03_sessions_outline_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageSessions)
			u.sessions.viewMode = "outline"
		}},
		{"04_inbox_item_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageInbox)
			u.inbox.isDraft = false
		}},
		{"05_inbox_draft_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageInbox)
			u.inbox.startNewDraft("PrismKit")
		}},
		{"06_knowledge_browse_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageKnowledge)
			u.kb.mode = "browse"
		}},
		{"07_knowledge_health_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageKnowledge)
			u.kb.mode = "health"
		}},
		{"08_distill_daily_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageDistill)
			u.distill.weekly = false
			u.distill.logFolded = true
			u.mem.mu.Lock()
			u.mem.snap.Diff = nil
			u.mem.snap.VerifyReport = nil
			u.mem.snap.Distill.HasResult = false
			u.mem.mu.Unlock()
		}},
		{"09_distill_calendar_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageDistill)
			u.distill.weekly = false
			u.mem.mu.Lock()
			u.mem.snap.Diff = nil
			u.mem.snap.VerifyReport = nil
			u.mem.snap.Distill.HasResult = false
			u.mem.mu.Unlock()
		}},
		{"10_distill_weekly_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageDistill)
			u.distill.weekly = true
			u.mem.mu.Lock()
			u.mem.snap.Diff = nil
			u.mem.snap.VerifyReport = nil
			u.mem.snap.Distill.HasResult = false
			u.mem.mu.Unlock()
		}},
		{"11_distill_review_guardrails_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageDistill)
			u.distill.weekly = false
			u.distill.logFolded = false
			u.distill.list.Position.First = 2
		}},
		{"12_context_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageContext)
		}},
		{"13_devices_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageDevices)
		}},
		{"14_integrations_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageIntegrations)
		}},
		{"15_settings_general_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.openSettingsSection(setSecGeneral)
		}},
		{"16_settings_sources_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.openSettingsSection(setSecSources)
		}},
		{"17_settings_sync_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.openSettingsSection(setSecSync)
		}},
		{"18_settings_memory_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.openSettingsSection(setSecMemory)
		}},
		{"19_settings_runner_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.openSettingsSection(setSecRunner)
		}},
		{"20_settings_reading_light", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.openSettingsSection(setSecReading)
		}},
		{"21_overlay_command_palette", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageOverview)
			u.openCommandPalette()
			u.overlays.paletteEd.SetText("行高")
		}},
		{"22_overlay_distill_sheet", "light", 1180, 740, 1.0, func(m *mockUIController, u *uiWidgets) {
			u.setPage(pageSessions)
			u.openDistillSheet(m.sessions[0], &m.sessions[0].Turns[0])
		}},
		{"23_overlay_pairing_sheet", "light", 1180, 740, 1.0, func(m *mockUIController, u *uiWidgets) {
			u.setPage(pageDevices)
			nd := m.discovered[0]
			u.openPairingSheet(&nd)
			u.overlays.pairCodeEd.SetText("4829")
		}},
		{"24_overlay_status_popover_toast", "light", 1180, 740, 1.0, func(m *mockUIController, u *uiWidgets) {
			u.setPage(pageOverview)
			u.statusPinned = true
			m.ShowToast("同步完成，更新 194 条会话")
		}},
		{"25_overlay_dropdown", "light", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageSessions)
			u.activeDropdown = dropdownSessTool
		}},
		{"26_overview_dark", "dark", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageOverview)
		}},
		{"27_sessions_chat_dark", "dark", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageSessions)
			u.sessions.viewMode = "chat"
		}},
		{"28_settings_general_dark", "dark", 1180, 740, 1.0, func(_ *mockUIController, u *uiWidgets) {
			u.openSettingsSection(setSecGeneral)
		}},
		{"29_sessions_980x620_150pct", "light", 980, 620, 1.5, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageSessions)
			u.sessions.viewMode = "chat"
		}},
		{"30_distill_calendar_980x620_150pct", "light", 980, 620, 1.5, func(_ *mockUIController, u *uiWidgets) {
			u.setPage(pageDistill)
			u.distill.weekly = false
			u.mem.mu.Lock()
			u.mem.snap.Diff = nil
			u.mem.snap.VerifyReport = nil
			u.mem.snap.Distill.HasResult = false
			u.mem.mu.Unlock()
		}},
	}

	// Cache headless windows by pixel size to keep D3D11 creation minimal.
	windows := map[image.Point]*headless.Window{}
	defer func() {
		for _, w := range windows {
			w.Release()
		}
	}()

	for _, sc := range shots {
		pxW := int(math.Round(float64(sc.wDp) * float64(sc.scale)))
		pxH := int(math.Round(float64(sc.hDp) * float64(sc.scale)))
		sz := image.Pt(pxW, pxH)
		win := windows[sz]
		if win == nil {
			var err error
			win, err = headless.NewWindow(pxW, pxH)
			if err != nil {
				t.Fatalf("headless.NewWindow(%dx%d): %v", pxW, pxH, err)
			}
			windows[sz] = win
		}

		mock, u := newMockUIFixture(sc.theme)
		if sc.setup != nil {
			sc.setup(mock, u)
		}

		var ops op.Ops
		metric := unit.Metric{PxPerDp: sc.scale, PxPerSp: sc.scale}
		var dims layout.Dimensions
		// Render 2 frames so lists/caches/editors settle to steady state.
		for frame := 0; frame < 2; frame++ {
			ops.Reset()
			gtx := layout.Context{
				Ops:         &ops,
				Constraints: layout.Exact(sz),
				Metric:      metric,
				Now:         time.Now(),
			}
			dims = u.layoutRoot(gtx, th, mock)
			if err := win.Frame(&ops); err != nil {
				t.Fatalf("shot %s frame %d failed: %v", sc.name, frame, err)
			}
		}
		if dims.Size != sz {
			t.Errorf("shot %s root dims=%v, want %v", sc.name, dims.Size, sz)
		}
		img := image.NewRGBA(image.Rectangle{Max: sz})
		if err := win.Screenshot(img); err != nil {
			t.Fatalf("shot %s screenshot failed: %v", sc.name, err)
		}
		if !hasPixelVariance(img) {
			t.Errorf("shot %s appears blank (uniform color)", sc.name)
		}
		if shotDir != "" {
			savePNG(t, filepath.Join(shotDir, sc.name+".png"), img)
		}
	}
	_ = clip.Rect{}
}
