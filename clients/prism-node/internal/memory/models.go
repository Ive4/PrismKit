// SPDX-License-Identifier: MIT
package memory

import "github.com/lingcore/prismkit/clients/prism-node/internal/config"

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

// NoteRecord represents an indexed Markdown note in the Vault.
type NoteRecord struct {
	Path              string   `json:"path"`
	Title             string   `json:"title"`
	Layer             string   `json:"layer"`
	NoteType          string   `json:"note_type"`
	Tags              []string `json:"tags"`
	Aliases           []string `json:"aliases"`
	Confidence        string   `json:"confidence"`
	Reviewed          bool     `json:"reviewed"`
	Created           string   `json:"created"`
	Updated           string   `json:"updated"`
	Sources           []string `json:"sources"`
	LineCount         int      `json:"line_count"`
	MtimeMs           int64    `json:"mtime_ms"`
	SizeBytes         int64    `json:"size_bytes"`
	Snippet           string   `json:"snippet"`
	IncomingLinkCount int      `json:"incoming_link_count"`
	OutgoingLinkCount int      `json:"outgoing_link_count"`
	Body              string   `json:"body,omitempty"`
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
}

// SearchResponse is returned by SearchNotes and GET /v1/memory/search.
type SearchResponse struct {
	OK           bool         `json:"ok"`
	Query        string       `json:"query"`
	TotalMatched int          `json:"total_matched"`
	Items        []NoteRecord `json:"items"`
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
	OK                 bool                `json:"ok"`
	VaultPath          string              `json:"vault_path"`
	DeviceRole         string              `json:"device_role"`
	DeviceID           string              `json:"device_id"`
	SinceCursorMs      int64               `json:"since_cursor_ms"`
	NextCursorMs       int64               `json:"next_cursor_ms"`
	SessionCount       int                 `json:"session_count"`
	Sessions           []SessionDigestItem `json:"sessions"`
	InboxItems         []InboxItem         `json:"inbox_items"`
	UnprocessedRaw     []string            `json:"unprocessed_raw"`
	LintSummary        LintReport          `json:"lint_summary"`
	HotLineCount       int                 `json:"hot_line_count"`
	HotMaxLines        int                 `json:"hot_max_lines"`
	SuggestedDailyPath string              `json:"suggested_daily_path"`
	MarkdownBrief      string              `json:"markdown_brief"`
}

// WeeklyBundle contains deterministic synthesis material for a weekly run.
type WeeklyBundle struct {
	OK             bool             `json:"ok"`
	VaultPath      string           `json:"vault_path"`
	Days           int              `json:"days"`
	DailyNotes     []ContextSection `json:"daily_notes"`
	SeedIdeas      []string         `json:"seed_ideas"`
	RecentLogLines []string         `json:"recent_log_lines"`
	InboxItems     []InboxItem      `json:"inbox_items"`
	LintReport     LintReport       `json:"lint_report"`
	MarkdownBrief  string           `json:"markdown_brief"`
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
	InboxIDs   []string `json:"inbox_ids"`
	NotePaths  []string `json:"note_paths"`
	NoteTitles []string `json:"note_titles"`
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
	Running   bool       `json:"running"`
	Kind      string     `json:"kind"` // "daily" | "weekly" | ""
	Runner    string     `json:"runner"`
	Log       string     `json:"log"`
	ExitCode  int        `json:"exit_code"`
	HasResult bool       `json:"has_result"`
	Succeeded bool       `json:"succeeded"`
	LastRun   *RunRecord `json:"last_run,omitempty"`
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
