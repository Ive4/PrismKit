// SPDX-License-Identifier: MIT
package memory

import (
	"sort"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

// Config aliases config.MemoryConfig for convenience across internal/memory callers.
type Config = config.MemoryConfig

// Device roles.
const (
	DeviceRolePrimary   = config.MemoryRolePrimary
	DeviceRoleSecondary = config.MemoryRoleSecondary
)

// Agent runner presets.
const (
	RunnerClaude = config.MemoryRunnerClaude
	RunnerCodex  = config.MemoryRunnerCodex
	RunnerAGY    = config.MemoryRunnerAGY
	RunnerCustom = config.MemoryRunnerCustom
)

// RunnerTransport selects how an agent runner executes (ACP JSON-RPC or CLI subprocess).
type RunnerTransport string

const (
	TransportACP RunnerTransport = config.MemoryTransportACP
	TransportCLI RunnerTransport = config.MemoryTransportCLI
)

// AgentTaskKind identifies the task type executed by an AI Memory agent run.
type AgentTaskKind string

const (
	TaskDaily          AgentTaskKind = "daily"
	TaskWeekly         AgentTaskKind = "weekly"
	TaskFixBrokenLinks AgentTaskKind = "fix_broken_links"
	TaskFixGuardrails  AgentTaskKind = "fix_guardrails"
	TaskFixLintIssues  AgentTaskKind = "fix_lint_issues"
)

// DisplayTitle returns the localized badge title matching Swift AIMemoryAgentTaskKind.badgeTitle.
func (k AgentTaskKind) DisplayTitle() string {
	switch k {
	case TaskDaily:
		return "每日"
	case TaskWeekly:
		return "每周"
	case TaskFixBrokenLinks:
		return "修断链"
	case TaskFixGuardrails:
		return "修红线"
	case TaskFixLintIssues:
		return "修体检"
	default:
		return string(k)
	}
}

// IsDistill reports whether the task is a daily or weekly distillation run.
func (k AgentTaskKind) IsDistill() bool {
	return k == TaskDaily || k == TaskWeekly
}

// IsHealthFixTask reports whether the task is one of the automated Vault repair tasks.
func (k AgentTaskKind) IsHealthFixTask() bool {
	return k == TaskFixBrokenLinks || k == TaskFixGuardrails || k == TaskFixLintIssues
}

// RunIDPrefix returns the run ID prefix for this task kind.
func (k AgentTaskKind) RunIDPrefix() string {
	switch k {
	case TaskDaily, TaskWeekly, TaskFixBrokenLinks, TaskFixGuardrails, TaskFixLintIssues:
		return string(k)
	default:
		return "run"
	}
}

// LintFixCategory enumerates repairable Vault lint categories matching Swift AIMemoryLintFixCategory.
type LintFixCategory string

const (
	LintFixBrokenLink         LintFixCategory = "broken_link"
	LintFixHotOverLimit       LintFixCategory = "hot_over_limit"
	LintFixUnprocessedRaw     LintFixCategory = "unprocessed_raw"
	LintFixUnindexedWiki      LintFixCategory = "unindexed_wiki"
	LintFixOrphanNote         LintFixCategory = "orphan_note"
	LintFixMissingFrontmatter LintFixCategory = "missing_frontmatter"
	LintFixLowConfidence      LintFixCategory = "low_confidence"
)

// ThinkingOption describes a selectable reasoning/thinking depth option.
type ThinkingOption struct {
	ID          string `json:"id"`
	Title       string `json:"title"`
	Description string `json:"description"`
}

// DiscoveredModel describes a model advertised by ACP or a local runner CLI.
type DiscoveredModel struct {
	ID                      string           `json:"id"`
	Title                   string           `json:"title"`
	Description             string           `json:"description"`
	DefaultThinkingLevel    string           `json:"default_thinking_level"`
	SupportedThinkingLevels []ThinkingOption `json:"supported_thinking_levels"`
}

// RunnerCatalog caches discovered models and thinking options for a runner preset + transport.
type RunnerCatalog struct {
	CacheKey              string            `json:"cache_key"`
	Models                []DiscoveredModel `json:"models"`
	DefaultThinkingLevels []ThinkingOption  `json:"default_thinking_levels"`
	SourceLabel           string            `json:"source_label"`
	ErrorMessage          string            `json:"error_message,omitempty"`
	FetchedAtMs           int64             `json:"fetched_at_ms"`
}

// ACPTestResult summarizes an ACP handshake connectivity check.
type ACPTestResult struct {
	OK              bool   `json:"ok"`
	ProtocolVersion int    `json:"protocol_version,omitempty"`
	AgentName       string `json:"agent_name,omitempty"`
	AgentVersion    string `json:"agent_version,omitempty"`
	DisplayCommand  string `json:"display_command,omitempty"`
	Summary         string `json:"summary,omitempty"`
	Error           string `json:"error,omitempty"`
}

// DayDistillState matches Swift AIMemoryDayDistillState raw values.
type DayDistillState string

const (
	DayStateEmpty        DayDistillState = "empty"
	DayStateDistilled    DayDistillState = "distilled"
	DayStatePartial      DayDistillState = "partial"
	DayStatePending      DayDistillState = "pending"
	DayStateMissingDaily DayDistillState = "missingDaily"
)

// CalendarDaySummary summarizes session and daily-note distillation coverage for one calendar day.
type CalendarDaySummary struct {
	DateKey             string          `json:"date_key"`
	TotalSessions       int             `json:"total_sessions"`
	DistilledSessions   int             `json:"distilled_sessions"`
	UndistilledSessions int             `json:"undistilled_sessions"`
	LateSyncedSessions  int             `json:"late_synced_sessions"`
	HasDailyNote        bool            `json:"has_daily_note"`
	DailyNotePath       string          `json:"daily_note_path,omitempty"`
	DeviceBreakdown     map[string]int  `json:"device_breakdown"`
	ToolBreakdown       map[string]int  `json:"tool_breakdown"`
	State               DayDistillState `json:"state"`
	IsToday             bool            `json:"is_today"`
	IsFuture            bool            `json:"is_future"`
}

// CalendarMonthSummary aggregates calendar day summaries for a single month.
type CalendarMonthSummary struct {
	Year                  int                  `json:"year"`
	Month                 int                  `json:"month"`
	Days                  []CalendarDaySummary `json:"days"`
	PendingDayKeys        []string             `json:"pending_day_keys"`
	MissingDailyDayKeys   []string             `json:"missing_daily_day_keys"`
	TotalSessionsInMonth  int                  `json:"total_sessions_in_month"`
	TotalUndistilledInMon int                  `json:"total_undistilled_in_month"`
	DistilledDayCount     int                  `json:"distilled_day_count"`
}

// BackfillableDayKeys returns the sorted union of pending and missing-daily day keys.
func (m CalendarMonthSummary) BackfillableDayKeys() []string {
	seen := make(map[string]bool, len(m.PendingDayKeys)+len(m.MissingDailyDayKeys))
	out := make([]string, 0, len(m.PendingDayKeys)+len(m.MissingDailyDayKeys))
	for _, k := range m.PendingDayKeys {
		if k != "" && !seen[k] {
			seen[k] = true
			out = append(out, k)
		}
	}
	for _, k := range m.MissingDailyDayKeys {
		if k != "" && !seen[k] {
			seen[k] = true
			out = append(out, k)
		}
	}
	sort.Strings(out)
	return out
}

// WeekDistillState matches Swift AIMemoryWeekDistillState raw values.
type WeekDistillState string

const (
	WeekStateEmpty        WeekDistillState = "empty"
	WeekStateCompleted    WeekDistillState = "completed"
	WeekStateReady        WeekDistillState = "ready"
	WeekStateSessionsOnly WeekDistillState = "sessionsOnly"
)

// WeeklySummary summarizes daily notes, sessions, and weekly synthesis status for one ISO week.
type WeeklySummary struct {
	WeekKey             string           `json:"week_key"`
	StartDateKey        string           `json:"start_date_key"`
	EndDateKey          string           `json:"end_date_key"`
	DailyNoteCount      int              `json:"daily_note_count"`
	DailyNotePaths      []string         `json:"daily_note_paths"`
	TotalSessions       int              `json:"total_sessions"`
	UndistilledSessions int              `json:"undistilled_sessions"`
	HasWeeklyNote       bool             `json:"has_weekly_note"`
	WeeklyNotePath      string           `json:"weekly_note_path,omitempty"`
	State               WeekDistillState `json:"state"`
	IsCurrentWeek       bool             `json:"is_current_week"`
}

// CalendarDaySessionItem pairs a session calendar entry with its per-session distilled flag.
type CalendarDaySessionItem struct {
	Entry     store.CalendarEntry `json:"entry"`
	Distilled bool                `json:"distilled"`
}

// BackfillQueueState tracks serial or parallel batch backfill progress.
type BackfillQueueState struct {
	IsRunning       bool              `json:"is_running"`
	IsWeekly        bool              `json:"is_weekly"`
	Concurrency     int               `json:"concurrency"`
	Dates           []string          `json:"dates"`
	CurrentIndex    int               `json:"current_index"`
	CurrentDate     string            `json:"current_date,omitempty"`
	ActiveDates     []string          `json:"active_dates"`
	CompletedDates  []string          `json:"completed_dates"`
	SkippedDates    []string          `json:"skipped_dates"`
	FailedDate      string            `json:"failed_date,omitempty"`
	FailedDates     map[string]string `json:"failed_dates"`
	FailureReason   string            `json:"failure_reason,omitempty"`
	PushAtEnd       bool              `json:"push_at_end"`
	CancelRequested bool              `json:"cancel_requested"`
	WorkerLogs      map[string]string `json:"worker_logs"`
	SelectedLogDate string            `json:"selected_log_date,omitempty"`
}

// TotalCount returns the total number of queued dates/weeks.
func (q BackfillQueueState) TotalCount() int {
	return len(q.Dates)
}

// FinishedCount returns the count of completed and skipped items.
func (q BackfillQueueState) FinishedCount() int {
	return len(q.CompletedDates) + len(q.SkippedDates)
}

// FailedCount returns the count of failed items.
func (q BackfillQueueState) FailedCount() int {
	if len(q.FailedDates) > 0 {
		return len(q.FailedDates)
	}
	if q.FailedDate != "" {
		return 1
	}
	return 0
}

// CurrentKey returns the active key being processed (CurrentDate or first ActiveDate).
func (q BackfillQueueState) CurrentKey() string {
	if q.CurrentDate != "" {
		return q.CurrentDate
	}
	if len(q.ActiveDates) > 0 {
		return q.ActiveDates[0]
	}
	return ""
}

// IsDateActive reports whether dateKey is currently executing.
func (q BackfillQueueState) IsDateActive(dateKey string) bool {
	if !q.IsRunning || dateKey == "" {
		return false
	}
	if q.CurrentDate == dateKey {
		return true
	}
	for _, d := range q.ActiveDates {
		if d == dateKey {
			return true
		}
	}
	return false
}

// IsDateFailed reports whether dateKey failed.
func (q BackfillQueueState) IsDateFailed(dateKey string) bool {
	if dateKey == "" {
		return false
	}
	if _, ok := q.FailedDates[dateKey]; ok {
		return true
	}
	return q.FailedDate == dateKey
}

// RemainingDates returns queued dates not yet completed or skipped.
func (q BackfillQueueState) RemainingDates() []string {
	done := make(map[string]bool, len(q.CompletedDates)+len(q.SkippedDates))
	for _, d := range q.CompletedDates {
		done[d] = true
	}
	for _, d := range q.SkippedDates {
		done[d] = true
	}
	out := make([]string, 0, len(q.Dates))
	for _, d := range q.Dates {
		if !done[d] {
			out = append(out, d)
		}
	}
	return out
}

// UnifiedSearchResult aggregates matches across sessions, Vault notes, and Staging Inbox items.
type UnifiedSearchResult struct {
	Sessions   []protocol.CanonicalSession `json:"sessions"`
	Notes      []NoteRecord                `json:"notes"`
	InboxItems []InboxItem                 `json:"inbox_items"`
}

// DistilledSessionSnapshot records a session's updated_at_ms watermark when marked distilled.
type DistilledSessionSnapshot struct {
	GlobalID    string `json:"global_id"`
	UpdatedAtMs int64  `json:"updated_at_ms"`
}

// DailyBundleOptions configures daily bundle generation for either incremental cursor or a specific date.
type DailyBundleOptions struct {
	TargetDate    string `json:"target_date,omitempty"`
	SinceCursorMs *int64 `json:"since_cursor_ms,omitempty"`
	Days          *int   `json:"days,omitempty"`
	Limit         int    `json:"limit,omitempty"`
	ProjectFilter string `json:"project_filter,omitempty"`
}

// WeeklyBundleOptions configures weekly synthesis bundle generation for a rolling window or ISO week.
type WeeklyBundleOptions struct {
	TargetWeek string `json:"target_week,omitempty"`
	Days       int    `json:"days,omitempty"`
}

// DistillStartOptions configures a single daily or weekly distillation run.
type DistillStartOptions struct {
	Kind                    AgentTaskKind `json:"kind,omitempty"`
	TargetDate              string        `json:"target_date,omitempty"`
	TargetWeek              string        `json:"target_week,omitempty"`
	SinceCursorMs           *int64        `json:"since_cursor_ms,omitempty"`
	Days                    *int          `json:"days,omitempty"`
	Limit                   int           `json:"limit,omitempty"`
	AutoCommit              *bool         `json:"auto_commit,omitempty"`
	Push                    *bool         `json:"push,omitempty"`
	TaskHint                string        `json:"task_hint,omitempty"`
	IncludeAlreadyDistilled bool          `json:"include_already_distilled,omitempty"`
}

// BackfillStartOptions configures a batch daily/weekly backfill queue run.
type BackfillStartOptions struct {
	Keys        []string `json:"keys"`
	IsWeekly    bool     `json:"is_weekly"`
	Concurrency int      `json:"concurrency,omitempty"`
	PushAtEnd   bool     `json:"push_at_end"`
}

// HealthFixRequest configures an automated Vault health repair task.
type HealthFixRequest struct {
	TaskKind   AgentTaskKind     `json:"task_kind"`
	Categories []LintFixCategory `json:"categories,omitempty"`
	NotePaths  []string          `json:"note_paths,omitempty"`
	AutoCommit bool              `json:"auto_commit"`
}

// Vault knowledge layers.
const (
	LayerWiki      = "wiki"
	LayerMemory    = "memory"
	LayerLearning  = "learning"
	LayerRaw       = "raw"
	LayerTemplates = "templates"
	LayerRoot      = "root"
)

// Inbox proposal kinds.
const (
	ProposalFact            = "fact"
	ProposalDecision        = "decision"
	ProposalTroubleshooting = "troubleshooting"
	ProposalIdea            = "idea"
	ProposalConcept         = "concept"
	ProposalEntity          = "entity"
)

// Inbox item statuses.
const (
	InboxPending   = "pending"
	InboxApplied   = "applied"
	InboxDiscarded = "discarded"
)

// Session distillation states.
const (
	DistillPending   = "pending"
	DistillProposed  = "proposed"
	DistillDistilled = "distilled"
)

// Guardrail rule identifiers enforced by VerifyVault.
const (
	RuleRawReadOnly        = "raw_readonly"
	RuleLearningProtected  = "learning_protected"
	RuleReviewedAppendOnly = "reviewed_append_only"
	RuleHotLineLimit       = "hot_line_limit"
	RuleLogAppendOnly      = "log_append_only"
)

// NoteChunk represents a heading-aware, line-anchored chunk of a Markdown note.
type NoteChunk struct {
	ChunkID     string `json:"chunk_id"`
	Path        string `json:"path"`
	Ordinal     int    `json:"ordinal"`
	HeadingPath string `json:"heading_path"`
	StartLine   int    `json:"start_line"`
	EndLine     int    `json:"end_line"`
	Content     string `json:"content"`
	CharCount   int    `json:"char_count"`
}

// MatchedChunk represents a ranked chunk hit returned inside search results.
type MatchedChunk struct {
	ChunkID     string   `json:"chunk_id"`
	Path        string   `json:"path"`
	HeadingPath string   `json:"heading_path"`
	StartLine   int      `json:"start_line"`
	EndLine     int      `json:"end_line"`
	Snippet     string   `json:"snippet"`
	Score       float64  `json:"score"`
	Hop         int      `json:"hop"`
	ViaTerms    []string `json:"via_terms,omitempty"`
}

// NoteRecord represents an indexed Markdown note in the Vault.
type NoteRecord struct {
	Path              string         `json:"path"`
	Title             string         `json:"title"`
	Layer             string         `json:"layer"`
	NoteType          string         `json:"note_type"`
	Tags              []string       `json:"tags"`
	Aliases           []string       `json:"aliases"`
	Confidence        string         `json:"confidence"`
	Reviewed          bool           `json:"reviewed"`
	Created           string         `json:"created"`
	Updated           string         `json:"updated"`
	Sources           []string       `json:"sources"`
	LineCount         int            `json:"line_count"`
	MtimeMs           int64          `json:"mtime_ms"`
	SizeBytes         int64          `json:"size_bytes"`
	Snippet           string         `json:"snippet"`
	IncomingLinkCount int            `json:"incoming_link_count"`
	OutgoingLinkCount int            `json:"outgoing_link_count"`
	Body              string         `json:"body,omitempty"`
	MatchedChunks     []MatchedChunk `json:"matched_chunks,omitempty"`
}

// LinkInfo describes a resolved or broken wikilink edge.
type LinkInfo struct {
	Target       string `json:"target"`
	RawTarget    string `json:"raw_target"`
	ResolvedPath string `json:"resolved_path,omitempty"`
	Exists       bool   `json:"exists"`
	Alias        string `json:"alias,omitempty"`
}

// LinksResponse is returned by GetLinks and GET /v1/memory/links.
type LinksResponse struct {
	OK       bool       `json:"ok"`
	Path     string     `json:"path"`
	Title    string     `json:"title"`
	Outgoing []LinkInfo `json:"outgoing"`
	Incoming []LinkInfo `json:"incoming"`
	Broken   []LinkInfo `json:"broken"`
}

// InboxItem represents a Staging Inbox proposal awaiting triage or distillation.
type InboxItem struct {
	ID               string   `json:"id"`
	Kind             string   `json:"kind"`
	Title            string   `json:"title"`
	Content          string   `json:"content"`
	Why              string   `json:"why"`
	Project          string   `json:"project"`
	TargetPath       string   `json:"target_path"`
	SessionGlobalID  string   `json:"session_global_id"`
	Tags             []string `json:"tags"`
	Status           string   `json:"status"`
	SimilarNotePath  string   `json:"similar_note_path,omitempty"`
	SimilarNoteTitle string   `json:"similar_note_title,omitempty"`
	CreatedAtMs      int64    `json:"created_at_ms"`
	UpdatedAtMs      int64    `json:"updated_at_ms"`
}

// LintIssue represents a single deterministic Vault lint finding.
type LintIssue struct {
	ID       string `json:"id"`
	Category string `json:"category"`
	Severity string `json:"severity"`
	Path     string `json:"path"`
	Message  string `json:"message"`
	Detail   string `json:"detail"`
}

// LintReport aggregates all deterministic zero-LLM Vault checks.
type LintReport struct {
	OK                 bool        `json:"ok"`
	CheckedAtMs        int64       `json:"checked_at_ms"`
	VaultPath          string      `json:"vault_path"`
	NoteCount          int         `json:"note_count"`
	HotLineCount       int         `json:"hot_line_count"`
	HotMaxLines        int         `json:"hot_max_lines"`
	UnprocessedRaw     []string    `json:"unprocessed_raw"`
	BrokenLinks        []LintIssue `json:"broken_links"`
	OrphanNotes        []string    `json:"orphan_notes"`
	UnindexedWiki      []string    `json:"unindexed_wiki"`
	MissingFrontmatter []LintIssue `json:"missing_frontmatter"`
	LowConfidence      []string    `json:"low_confidence"`
	Issues             []LintIssue `json:"issues"`
	HealthLevel        string      `json:"health_level"`
}

// VerifyViolation describes a hard guardrail failure.
type VerifyViolation struct {
	Rule    string `json:"rule"`
	Path    string `json:"path"`
	Message string `json:"message"`
}

// VerifyReport is returned by VerifyVault and GET /v1/memory/verify.
type VerifyReport struct {
	OK           bool              `json:"ok"`
	Passed       bool              `json:"passed"`
	VaultPath    string            `json:"vault_path"`
	HotLineCount int               `json:"hot_line_count"`
	HotMaxLines  int               `json:"hot_max_lines"`
	ChangedFiles []string          `json:"changed_files"`
	Violations   []VerifyViolation `json:"violations"`
}

// ContextSection represents one slice of L0 assembled memory context.
type ContextSection struct {
	Path      string `json:"path"`
	Title     string `json:"title"`
	Content   string `json:"content"`
	CharCount int    `json:"char_count"`
	Truncated bool   `json:"truncated"`
}

// ContextResponse is returned by BuildContext and GET /v1/memory/context.
type ContextResponse struct {
	OK           bool             `json:"ok"`
	VaultPath    string           `json:"vault_path"`
	DeviceRole   string           `json:"device_role"`
	HotLineCount int              `json:"hot_line_count"`
	HotMaxLines  int              `json:"hot_max_lines"`
	TotalChars   int              `json:"total_chars"`
	MaxChars     int              `json:"max_chars"`
	Sections     []ContextSection `json:"sections"`
	Markdown     string           `json:"markdown"`
	Truncated    bool             `json:"truncated"`
}

// SearchFilter controls structured and full-text note searches.
type SearchFilter struct {
	Query    string
	Layer    string
	NoteType string
	Tag      string
	Reviewed *bool
	Smart    string // "unreviewed" | "low_confidence" | "from_session" | "updated_7d"
	Limit    int
	Hops     int    // 1 (default) or 2 (dual-track multi-hop)
	Mode     string // "notes" (default) | "passages" | "hybrid"
	Rerank   string // "auto" | "off" (reserved for Phase 3)
}

// SearchResponse is returned by SearchNotes and GET /v1/memory/search.
type SearchResponse struct {
	OK             bool           `json:"ok"`
	Query          string         `json:"query"`
	TotalMatched   int            `json:"total_matched"`
	Items          []NoteRecord   `json:"items"`
	Hops           int            `json:"hops,omitempty"`
	Mode           string         `json:"mode,omitempty"`
	ActivatedTerms []string       `json:"activated_terms,omitempty"`
	Passages       []MatchedChunk `json:"passages,omitempty"`
}

// SessionDigestItem summarizes a session inside a daily distillation bundle.
type SessionDigestItem struct {
	GlobalID        string   `json:"global_id"`
	NodeID          string   `json:"node_id"`
	NodeName        string   `json:"node_name"`
	Tool            string   `json:"tool"`
	ViaOrchestrator string   `json:"via_orchestrator,omitempty"`
	ProjectName     string   `json:"project_name"`
	ProjectPath     string   `json:"project_path"`
	Title           string   `json:"title"`
	TurnCount       int      `json:"turn_count"`
	UpdatedAtMs     int64    `json:"updated_at_ms"`
	Models          []string `json:"models"`
	Snippet         string   `json:"snippet"`
}

// DailyBundle contains deterministic incremental material for a daily distillation run.
type DailyBundle struct {
	OK                       bool                `json:"ok"`
	VaultPath                string              `json:"vault_path"`
	DeviceRole               string              `json:"device_role"`
	DeviceID                 string              `json:"device_id"`
	SinceCursorMs            int64               `json:"since_cursor_ms"`
	NextCursorMs             int64               `json:"next_cursor_ms"`
	SessionCount             int                 `json:"session_count"`
	Sessions                 []SessionDigestItem `json:"sessions"`
	InboxItems               []InboxItem         `json:"inbox_items"`
	UnprocessedRaw           []string            `json:"unprocessed_raw"`
	LintSummary              LintReport          `json:"lint_summary"`
	HotLineCount             int                 `json:"hot_line_count"`
	HotMaxLines              int                 `json:"hot_max_lines"`
	SuggestedDailyPath       string              `json:"suggested_daily_path"`
	MarkdownBrief            string              `json:"markdown_brief"`
	TargetDate               string              `json:"target_date,omitempty"`
	DailyNoteExists          bool                `json:"daily_note_exists"`
	TotalUndistilledForScope int                 `json:"total_undistilled_for_scope"`
}

// WeeklyBundle contains deterministic synthesis material for a weekly run.
type WeeklyBundle struct {
	OK                  bool                `json:"ok"`
	VaultPath           string              `json:"vault_path"`
	Days                int                 `json:"days"`
	DailyNotes          []ContextSection    `json:"daily_notes"`
	SeedIdeas           []string            `json:"seed_ideas"`
	RecentLogLines      []string            `json:"recent_log_lines"`
	InboxItems          []InboxItem         `json:"inbox_items"`
	LintReport          LintReport          `json:"lint_report"`
	MarkdownBrief       string              `json:"markdown_brief"`
	TargetWeek          string              `json:"target_week,omitempty"`
	StartDate           string              `json:"start_date,omitempty"`
	EndDate             string              `json:"end_date,omitempty"`
	SuggestedWeeklyPath string              `json:"suggested_weekly_path,omitempty"`
	WeeklyNoteExists    bool                `json:"weekly_note_exists"`
	FallbackSessions    []SessionDigestItem `json:"fallback_sessions,omitempty"`
}

// DiffFileStat summarizes changes for a single file inside DiffReport.
type DiffFileStat struct {
	Path      string `json:"path"`
	Status    string `json:"status"` // "M", "A", "D", "R", "??"
	Additions int    `json:"additions"`
	Deletions int    `json:"deletions"`
	IsNew     bool   `json:"is_new"`
	Diff      string `json:"diff,omitempty"`
}

// DiffReport contains Git status, unified diff, per-file stats, and guardrail verification.
type DiffReport struct {
	OK           bool           `json:"ok"`
	VaultPath    string         `json:"vault_path"`
	IsGitRepo    bool           `json:"is_git_repo"`
	Branch       string         `json:"branch"`
	StatusShort  string         `json:"status_short"`
	ChangedFiles []string       `json:"changed_files"`
	Files        []DiffFileStat `json:"files"`
	UnifiedDiff  string         `json:"unified_diff"`
	VerifyReport VerifyReport   `json:"verify_report"`
}

// StatusSummary reports overall AI Memory index, inbox, lint, and Git health.
type StatusSummary struct {
	OK                      bool           `json:"ok"`
	Enabled                 bool           `json:"enabled"`
	VaultPath               string         `json:"vault_path"`
	VaultExists             bool           `json:"vault_exists"`
	IsGitRepo               bool           `json:"is_git_repo"`
	Branch                  string         `json:"branch,omitempty"`
	TotalNotes              int            `json:"total_notes"`
	CountsByLayer           map[string]int `json:"counts_by_layer"`
	PendingInboxCount       int            `json:"pending_inbox_count"`
	UndistilledSessionCount int            `json:"undistilled_session_count"`
	LastDailyCursorMs       int64          `json:"last_daily_cursor_ms"`
	LastWeeklyCursorMs      int64          `json:"last_weekly_cursor_ms"`
	LastIndexedAtMs         int64          `json:"last_indexed_at_ms"`
	LintHealth              string         `json:"lint_health"`
	LintIssueCount          int            `json:"lint_issue_count"`
	HotLineCount            int            `json:"hot_line_count"`
	HotMaxLines             int            `json:"hot_max_lines"`
	GitDirtyCount           int            `json:"git_dirty_count"`
}

// SessionMemoryLink tracks how a session maps to Staging Inbox proposals and Vault notes.
type SessionMemoryLink struct {
	Status     string   `json:"status"` // "pending" | "proposed" | "distilled"
	InboxIDs   []string `json:"inbox_item_ids"`
	NotePaths  []string `json:"linked_note_paths"`
	NoteTitles []string `json:"linked_note_titles"`
}

// RunRecord persists metadata for a single daily/weekly distillation run in runs/*.json.
type RunRecord struct {
	ID                string  `json:"id"`
	StartedAtMs       int64   `json:"started_at_ms"`
	FinishedAtMs      int64   `json:"finished_at_ms"`
	DurationSec       float64 `json:"duration_sec"`
	Kind              string  `json:"kind"` // "daily" | "weekly"
	Runner            string  `json:"runner"`
	ExitCode          int     `json:"exit_code"`
	Succeeded         bool    `json:"succeeded"`
	ChangedFileCount  int     `json:"changed_file_count"`
	AppliedInboxCount int     `json:"applied_inbox_count"`
	CommitHash        string  `json:"commit_hash,omitempty"`
	ErrorSummary      string  `json:"error_summary,omitempty"`
	LogPath           string  `json:"log_path,omitempty"`
	PromptPath        string  `json:"prompt_path,omitempty"`
}

// ActivityItem represents a recent entry parsed from <vault>/log.md or run history.
type ActivityItem struct {
	ID         string `json:"id,omitempty"`
	Timestamp  string `json:"timestamp"`
	Summary    string `json:"summary"`
	Kind       string `json:"kind,omitempty"`
	CommitHash string `json:"commit_hash,omitempty"`
}

// ReindexResult summarizes a Vault reindex operation.
type ReindexResult struct {
	OK      bool `json:"ok"`
	Indexed int  `json:"indexed"`
	Removed int  `json:"removed"`
	Total   int  `json:"total"`
}

// ProposeRequest is the payload for proposing a new Staging Inbox item.
type ProposeRequest struct {
	Kind            string   `json:"kind"`
	Title           string   `json:"title"`
	Content         string   `json:"content"`
	Why             string   `json:"why"`
	Project         string   `json:"project"`
	TargetPath      string   `json:"target_path"`
	SessionGlobalID string   `json:"session_global_id"`
	Tags            []string `json:"tags"`
}

// InboxUpdateRequest updates an existing Staging Inbox proposal.
type InboxUpdateRequest struct {
	ID         string   `json:"id"`
	Kind       *string  `json:"kind,omitempty"`
	Title      *string  `json:"title,omitempty"`
	Content    *string  `json:"content,omitempty"`
	Why        *string  `json:"why,omitempty"`
	Project    *string  `json:"project,omitempty"`
	TargetPath *string  `json:"target_path,omitempty"`
	Tags       []string `json:"tags,omitempty"`
}

// InboxStatusRequest updates the status of an inbox item.
type InboxStatusRequest struct {
	ID     string `json:"id"`
	Status string `json:"status"`
}

// CommitRequest controls Vault commit and watermark advancement.
type CommitRequest struct {
	Message          string `json:"message"`
	Push             bool   `json:"push"`
	MarkInboxApplied bool   `json:"mark_inbox_applied"`
	CursorMs         int64  `json:"cursor_ms"`
	Weekly           bool   `json:"weekly"`
}

// CommitResponse reports the result of a commit-daily operation.
type CommitResponse struct {
	OK           bool   `json:"ok"`
	Output       string `json:"output"`
	Summary      string `json:"summary,omitempty"`
	CommitHash   string `json:"commit_hash,omitempty"`
	AppliedInbox int    `json:"applied_inbox"`
	CursorMs     int64  `json:"cursor_ms"`
	Error        string `json:"error,omitempty"`
}

// PrepareDailyRequest configures a daily distillation bundle.
type PrepareDailyRequest struct {
	SinceCursorMs *int64 `json:"since_cursor_ms,omitempty"`
	Days          *int   `json:"days,omitempty"`
	Limit         int    `json:"limit,omitempty"`
}

// PrepareWeeklyRequest configures a weekly synthesis bundle.
type PrepareWeeklyRequest struct {
	Days int `json:"days,omitempty"`
}

// RunsResponse wraps recent distillation run records.
type RunsResponse struct {
	OK   bool        `json:"ok"`
	Runs []RunRecord `json:"runs"`
}

// DistillSnapshot captures live agent runner progress for the desktop UI.
type DistillSnapshot struct {
	Running                  bool          `json:"running"`
	Kind                     string        `json:"kind"` // "daily" | "weekly" | ""
	ActiveAgentTask          AgentTaskKind `json:"active_agent_task,omitempty"`
	LastAgentTask            AgentTaskKind `json:"last_agent_task,omitempty"`
	ActiveTargetDate         string        `json:"active_target_date,omitempty"`
	AwaitingCommitTargetDate string        `json:"awaiting_commit_target_date,omitempty"`
	AwaitingCommitTargetWeek string        `json:"awaiting_commit_target_week,omitempty"`
	Runner                   string        `json:"runner"`
	Log                      string        `json:"log"`
	ExitCode                 int           `json:"exit_code"`
	HasResult                bool          `json:"has_result"`
	Succeeded                bool          `json:"succeeded"`
	LastRunSucceeded         *bool         `json:"last_run_succeeded,omitempty"`
	LastExitCode             *int          `json:"last_exit_code,omitempty"`
	ErrorSummary             string        `json:"error_summary,omitempty"`
	LastRun                  *RunRecord    `json:"last_run,omitempty"`
}

// WikiSkillSummary describes a discovered, synced, or custom project-scoped Wiki Skill.
type WikiSkillSummary struct {
	Name         string `json:"name"`
	Description  string `json:"description"`
	RelativePath string `json:"relative_path"`
	AbsolutePath string `json:"absolute_path"`
	Source       string `json:"source"`
	CommitHash   string `json:"commit_hash"`
	IsCustom     bool   `json:"is_custom"`
	UpdatedAtMs  int64  `json:"updated_at_ms"`
}

// WikiSkillStatus reports the active project-scoped Wiki Skill status for a Vault.
type WikiSkillStatus struct {
	VaultConfigured  bool               `json:"vault_configured"`
	Installed        bool               `json:"installed"`
	ActiveSkill      *WikiSkillSummary  `json:"active_skill,omitempty"`
	VaultSkills      []WikiSkillSummary `json:"vault_skills"`
	ConfiguredSource string             `json:"configured_source"`
	ConfiguredName   string             `json:"configured_name"`
	CustomPath       string             `json:"custom_path"`
	ErrorMessage     string             `json:"error_message,omitempty"`
}
