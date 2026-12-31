// SPDX-License-Identifier: MIT
package memory

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

const (
	metaLastAutoDailyDate = "last_auto_daily_date"
	metaLastAutoWeeklyKey = "last_auto_weekly_key"

	maxLiveLogBytes   = 120_000
	trimLiveLogBytes  = 100_000
	maxWorkerLogBytes = 40_000
	trimWorkerLog     = 32_000
)

// PendingDistillCommitContext tracks session watermarks and scoped inbox IDs between
// a distillation run finishing and the user (or auto-commit) committing the result.
type PendingDistillCommitContext struct {
	RunID            string
	TargetDate       string
	TargetWeek       string
	Weekly           bool
	SessionSnapshots []DistilledSessionSnapshot
	ScopedInboxIDs   []string
	HasScopedInbox   bool
}

// Service orchestrates the AI Memory VaultEngine, SQLite Store, AgentRunner, backfill queue,
// health repair tasks, model discovery, and run history.
type Service struct {
	store        *Store
	sessionStore *store.Store
	runsDir      string
	runner       *AgentRunner
	reranker     *Reranker

	mu                       sync.RWMutex
	cfg                      Config
	onChange                 func()
	onConfigUpdate           func(func(*config.MemoryConfig))
	distillRunning           bool
	distillKind              string
	activeAgentTask          AgentTaskKind
	lastAgentTask            AgentTaskKind
	activeDistillTargetDate  string
	awaitingCommitTargetDate string
	awaitingCommitTargetWeek string
	lastAwaitingRunID        string
	pendingCommitCtx         *PendingDistillCommitContext
	distillRunner            string
	distillLog               strings.Builder
	distillExit              int
	distillHasRes            bool
	distillOK                bool
	lastRunErrorSummary      string
	distillCancel            context.CancelFunc
	lastRun                  *RunRecord

	// Backfill queue state
	backfillQueue      BackfillQueueState
	backfillCancel     context.CancelFunc
	activeBatchRunners map[string]*AgentRunner

	// Runner model discovery & ACP connectivity state
	isTestingACP           bool
	acpTestResult          *ACPTestResult
	runnerCatalog          *RunnerCatalog
	runnerCatalogCache     map[string]RunnerCatalog
	isLoadingRunnerCatalog bool
	runnerCatalogInFlight  int
}

// NewService opens <dataDir>/memory.sqlite and constructs a Service backed by runsDir=<dataDir>/runs.
func NewService(dataDir string, cfg Config, sessionStore *store.Store, onChange func()) (*Service, error) {
	cfg.Normalize()
	dbPath := filepath.Join(dataDir, "memory.sqlite")
	ms, err := OpenStore(dbPath)
	if err != nil {
		return nil, err
	}
	runsDir := filepath.Join(dataDir, "runs")
	svc := &Service{
		store:              ms,
		sessionStore:       sessionStore,
		runsDir:            runsDir,
		runner:             NewAgentRunner(),
		reranker:           NewReranker(),
		cfg:                cfg,
		onChange:           onChange,
		activeBatchRunners: make(map[string]*AgentRunner),
		runnerCatalogCache: make(map[string]RunnerCatalog),
	}
	if runs := ListRuns(runsDir, 1); len(runs) > 0 {
		r := runs[0]
		svc.lastRun = &r
	}
	if sessionStore != nil {
		_ = ms.EnsureDistilledSessionsMigrated(sessionStore)
	}
	return svc, nil
}

// Close closes the underlying memory SQLite store and cancels any running agent or backfill job.
func (s *Service) Close() error {
	s.CancelBatchBackfill()
	s.StopDistill()
	if s.store != nil {
		return s.store.Close()
	}
	return nil
}

// Store returns the underlying SQLite memory store.
func (s *Service) Store() *Store { return s.store }

// RunsDir returns the directory holding distillation prompt, log, and JSON metadata files.
func (s *Service) RunsDir() string { return s.runsDir }

// Config returns a copy of the active MemoryConfig.
func (s *Service) Config() Config {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.cfg
}

// SetConfig updates the active MemoryConfig and invalidates runner discovery / ACP state when needed.
func (s *Service) SetConfig(cfg Config) {
	cfg.Normalize()
	s.mu.Lock()
	prev := s.cfg
	s.cfg = cfg
	if prev.AgentRunnerPreset != cfg.AgentRunnerPreset ||
		prev.NormalizedTransport() != cfg.NormalizedTransport() ||
		prev.CustomACPCommand != cfg.CustomACPCommand ||
		prev.CustomRunnerCommand != cfg.CustomRunnerCommand {
		s.acpTestResult = nil
	}
	if prev.CatalogCacheKey() != cfg.CatalogCacheKey() {
		if cached, ok := s.runnerCatalogCache[cfg.CatalogCacheKey()]; ok {
			cp := cached
			s.runnerCatalog = &cp
		} else {
			s.runnerCatalog = nil
		}
	}
	s.mu.Unlock()
	s.notify()
}

// SetSessionStore updates the linked AI sessions store and runs legacy watermark migration if needed.
func (s *Service) SetSessionStore(ss *store.Store) {
	s.mu.Lock()
	s.sessionStore = ss
	s.mu.Unlock()
	if ss != nil {
		_ = s.store.EnsureDistilledSessionsMigrated(ss)
	}
}

// SetOnChange registers a callback fired when memory state, inbox, or distillation log changes.
func (s *Service) SetOnChange(fn func()) {
	s.mu.Lock()
	s.onChange = fn
	s.mu.Unlock()
}

// SetOnConfigUpdate registers a callback used by Wiki Skill sync/import to persist config changes.
func (s *Service) SetOnConfigUpdate(fn func(func(*config.MemoryConfig))) {
	s.mu.Lock()
	s.onConfigUpdate = fn
	s.mu.Unlock()
}

func (s *Service) mutateConfig(fn func(*config.MemoryConfig)) {
	s.mu.Lock()
	fn(&s.cfg)
	s.cfg.Normalize()
	cb := s.onConfigUpdate
	s.mu.Unlock()
	if cb != nil {
		cb(fn)
	}
}

func (s *Service) notify() {
	s.mu.RLock()
	fn := s.onChange
	s.mu.RUnlock()
	if fn != nil {
		fn()
	}
}

func (s *Service) sessionStoreRef() *store.Store {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.sessionStore
}

func (s *Service) ensureMigrated() {
	if ss := s.sessionStoreRef(); ss != nil {
		_ = s.store.EnsureDistilledSessionsMigrated(ss)
	}
}

func todayLocalKey() string {
	return LocalDateKey(time.Now().UnixMilli(), time.Local)
}

func currentISOWeekKey() string {
	return ISOWeekKey(time.Now().In(time.Local))
}

// Status returns the current StatusSummary for the Vault, index, inbox, lint, and Git state.
func (s *Service) Status() StatusSummary {
	s.ensureMigrated()
	cfg := s.Config()
	vp := strings.TrimSpace(cfg.VaultPath)
	exists := VaultExists(vp)
	isGit := exists && IsGitRepository(vp)
	branch := ""
	dirty := 0
	hotLines := 0
	lintHealth := "ok"
	lintIssues := 0
	if exists {
		hotLines = HotLineCount(vp)
		if isGit {
			branch = GitBranch(vp)
			statusOut := RunGit(vp, []string{"status", "--porcelain=v1", "-z"}, 5*time.Second).Stdout
			dirty = len(parsePorcelainZ(statusOut))
		}
		lint := s.store.RunLint(vp, cfg.HotMaxLines)
		lintHealth = lint.HealthLevel
		lintIssues = len(lint.Issues)
	}
	layers := s.store.CountsByLayer()
	if layers == nil {
		layers = map[string]int{}
	}
	return StatusSummary{
		OK:                      true,
		Enabled:                 cfg.Enabled,
		VaultPath:               vp,
		VaultExists:             exists,
		IsGitRepo:               isGit,
		Branch:                  branch,
		TotalNotes:              s.store.TotalNoteCount(),
		CountsByLayer:           layers,
		PendingInboxCount:       s.store.PendingInboxCount(),
		UndistilledSessionCount: s.store.CountUndistilledSessions(s.sessionStoreRef(), nil),
		LastDailyCursorMs:       s.store.LastDailyCursorMs(),
		LastWeeklyCursorMs:      s.store.LastWeeklyCursorMs(),
		LastIndexedAtMs:         s.store.LastIndexedAtMs(),
		LintHealth:              lintHealth,
		LintIssueCount:          lintIssues,
		HotLineCount:            hotLines,
		HotMaxLines:             cfg.HotMaxLines,
		GitDirtyCount:           dirty,
	}
}

// Reindex re-indexes the configured Vault into memory.sqlite.
func (s *Service) Reindex(forceFull bool) (ReindexResult, error) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return ReindexResult{}, errors.New("vault directory not found")
	}
	s.ensureMigrated()
	res, err := s.store.ReindexVault(cfg.VaultPath, forceFull)
	s.notify()
	return res, err
}

// ReindexAsync triggers a non-blocking background reindex.
func (s *Service) ReindexAsync(forceFull bool) {
	go func() {
		_, _ = s.Reindex(forceFull)
	}()
}

// Context builds the L0 memory context preview.
func (s *Service) Context(project string, maxChars int) (ContextResponse, bool) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return ContextResponse{}, false
	}
	return s.store.BuildContext(cfg.VaultPath, cfg, project, maxChars), true
}

// Search searches indexed Vault notes, applying DefaultSearchHops when filter.Hops <= 0
// and optional Phase 3 external reranking with silent fallback to Phase 2 scores.
func (s *Service) Search(filter SearchFilter) SearchResponse {
	cfg := s.Config()
	effectiveHops := filter.Hops
	if effectiveHops <= 0 {
		effectiveHops = cfg.DefaultSearchHops
	}
	if effectiveHops >= 2 {
		effectiveHops = 2
	} else {
		effectiveHops = 1
	}
	filter.Hops = effectiveHops

	requestedMode := normalizeSearchMode(filter.Mode)
	limit := filter.Limit
	if limit <= 0 {
		limit = 20
	} else if limit > 500 {
		limit = 500
	}
	filter.Limit = limit

	if !shouldApplyRerank(filter.Rerank, filter.Query, cfg) {
		filter.Mode = requestedMode
		return s.store.SearchNotes(filter)
	}

	fetchLimit := limit
	if fetchLimit < sag2RerankTopK {
		fetchLimit = sag2RerankTopK
	}
	fetchFilter := filter
	fetchFilter.Mode = "hybrid"
	fetchFilter.Limit = fetchLimit

	// Release any store lock before issuing external HTTP rerank requests.
	baseResp := s.store.SearchNotes(fetchFilter)
	return applyRerankToSearchResponse(context.Background(), s.reranker, cfg, strings.TrimSpace(filter.Query), baseResp, requestedMode, limit)
}

// SearchUnified searches sessions, Vault notes, and Staging Inbox proposals in one call.
func (s *Service) SearchUnified(query string, limit int) (UnifiedSearchResult, error) {
	if limit <= 0 {
		limit = 6
	} else if limit > 30 {
		limit = 30
	}
	trimmed := strings.TrimSpace(query)
	out := UnifiedSearchResult{
		Sessions:   []protocol.CanonicalSession{},
		Notes:      []NoteRecord{},
		InboxItems: []InboxItem{},
	}
	if ss := s.sessionStoreRef(); ss != nil {
		res, err := ss.QuerySessions(store.QueryFilter{Query: trimmed, Limit: limit})
		if err == nil && len(res.Items) > 0 {
			out.Sessions = make([]protocol.CanonicalSession, 0, len(res.Items))
			for _, it := range res.Items {
				out.Sessions = append(out.Sessions, it.Session)
			}
		}
	}
	sr := s.store.SearchNotes(SearchFilter{Query: trimmed, Limit: limit})
	if sr.Items != nil {
		out.Notes = sr.Items
	}
	if trimmed == "" {
		items := s.store.ListInbox(InboxPending, limit)
		if items != nil {
			out.InboxItems = items
		}
	} else {
		lower := strings.ToLower(trimmed)
		for _, it := range s.store.ListInbox("all", 100) {
			if strings.Contains(strings.ToLower(it.Title), lower) ||
				strings.Contains(strings.ToLower(it.Content), lower) ||
				strings.Contains(strings.ToLower(it.Why), lower) ||
				strings.Contains(strings.ToLower(it.Project), lower) {
				out.InboxItems = append(out.InboxItems, it)
				if len(out.InboxItems) >= limit {
					break
				}
			}
		}
	}
	return out, nil
}

// GetNote fetches a note by path, stem, or alias.
func (s *Service) GetNote(ref string, maxChars int) (*NoteRecord, bool) {
	return s.store.GetNote(ref, maxChars)
}

// GetLinks fetches outgoing, incoming, and broken wikilinks for a note.
func (s *Service) GetLinks(ref string) (*LinksResponse, bool) {
	return s.store.GetLinks(ref)
}

// Propose creates a new Staging Inbox proposal with similar-note detection.
func (s *Service) Propose(req ProposeRequest) (InboxItem, error) {
	it, err := s.store.Propose(req)
	if err == nil {
		s.notify()
	}
	return it, err
}

// ListInbox returns inbox proposals filtered by status.
func (s *Service) ListInbox(status string, limit int) []InboxItem {
	return s.store.ListInbox(status, limit)
}

// UpdateInboxItem updates editable fields of an inbox proposal.
func (s *Service) UpdateInboxItem(req InboxUpdateRequest) (InboxItem, error) {
	it, err := s.store.UpdateInboxItem(req)
	if err == nil {
		s.notify()
	}
	return it, err
}

// UpdateInboxStatus updates an inbox item's status.
func (s *Service) UpdateInboxStatus(id, status string) bool {
	ok := s.store.UpdateInboxStatus(id, status)
	if ok {
		s.notify()
	}
	return ok
}

// MarkPendingInboxApplied marks all pending proposals as applied.
func (s *Service) MarkPendingInboxApplied() int {
	c := s.store.MarkPendingInboxApplied()
	if c > 0 {
		s.notify()
	}
	return c
}

// DeleteInboxItem removes an inbox proposal.
func (s *Service) DeleteInboxItem(id string) bool {
	ok := s.store.DeleteInboxItem(id)
	if ok {
		s.notify()
	}
	return ok
}

// Lint runs deterministic Vault health checks.
func (s *Service) Lint() (LintReport, bool) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return LintReport{}, false
	}
	return s.store.RunLint(cfg.VaultPath, cfg.HotMaxLines), true
}

// PrepareDaily constructs a daily distillation bundle (legacy signature).
func (s *Service) PrepareDaily(sinceCursorMs *int64, days *int, limit int) (DailyBundle, bool) {
	bundle, err := s.PrepareDailyWithOptions(DailyBundleOptions{
		SinceCursorMs: sinceCursorMs,
		Days:          days,
		Limit:         limit,
	})
	if err != nil {
		return DailyBundle{}, false
	}
	return bundle, true
}

// PrepareDailyWithOptions constructs a daily distillation bundle for either incremental cursor or a specific date.
func (s *Service) PrepareDailyWithOptions(opts DailyBundleOptions) (DailyBundle, error) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return DailyBundle{}, errors.New("vault directory not found")
	}
	s.ensureMigrated()
	return s.store.BuildDailyBundleWithOptions(s.sessionStoreRef(), cfg, opts)
}

// PrepareWeekly constructs a weekly synthesis bundle (legacy signature).
func (s *Service) PrepareWeekly(days int) (WeeklyBundle, bool) {
	bundle, err := s.PrepareWeeklyWithOptions(WeeklyBundleOptions{Days: days})
	if err != nil {
		return WeeklyBundle{}, false
	}
	return bundle, true
}

// PrepareWeeklyWithOptions constructs a weekly synthesis bundle for a rolling window or specific ISO week.
func (s *Service) PrepareWeeklyWithOptions(opts WeeklyBundleOptions) (WeeklyBundle, error) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return WeeklyBundle{}, errors.New("vault directory not found")
	}
	s.ensureMigrated()
	return s.store.BuildWeeklyBundleWithOptions(s.sessionStoreRef(), cfg, opts)
}

// CalendarMonth returns daily distillation coverage across a calendar month.
func (s *Service) CalendarMonth(year, month int) (CalendarMonthSummary, error) {
	s.ensureMigrated()
	cfg := s.Config()
	vp := cfg.VaultPath
	if !VaultExists(vp) {
		vp = ""
	}
	return s.store.BuildCalendarMonth(year, month, s.sessionStoreRef(), vp, time.Local)
}

// RecentBacklogDays returns recent days with pending or missing-daily sessions.
func (s *Service) RecentBacklogDays(days int) ([]CalendarDaySummary, error) {
	s.ensureMigrated()
	cfg := s.Config()
	vp := cfg.VaultPath
	if !VaultExists(vp) {
		vp = ""
	}
	return s.store.RecentBacklogDays(days, s.sessionStoreRef(), vp, time.Local)
}

// CalendarEntriesForDate lists session calendar entries for a specific local date (YYYY-MM-DD).
func (s *Service) CalendarEntriesForDate(dateKey string) ([]CalendarDaySessionItem, error) {
	s.ensureMigrated()
	return s.store.CalendarEntriesForDate(dateKey, s.sessionStoreRef(), time.Local)
}

// WeeklySummaries returns weekly synthesis status across the last N ISO weeks.
func (s *Service) WeeklySummaries(weeks int) ([]WeeklySummary, error) {
	s.ensureMigrated()
	cfg := s.Config()
	vp := cfg.VaultPath
	if !VaultExists(vp) {
		vp = ""
	}
	return s.store.BuildWeeklySummaries(weeks, s.sessionStoreRef(), vp, time.Local)
}

// Verify runs all 5 hard guardrails against the Vault.
func (s *Service) Verify() (VerifyReport, bool) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return VerifyReport{}, false
	}
	return VerifyVault(cfg.VaultPath, cfg.HotMaxLines), true
}

// Diff returns Git status, per-file diffs, and guardrail verification.
func (s *Service) Diff() (DiffReport, bool) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return DiffReport{}, false
	}
	return BuildDiffReport(cfg.VaultPath, cfg.HotMaxLines), true
}

// CommitDaily verifies guardrails, commits Vault changes, records distilled_sessions from
// PendingDistillCommitContext (when present), marks inbox items applied, and patches the awaiting run record.
func (s *Service) CommitDaily(req CommitRequest) (CommitResponse, error) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return CommitResponse{}, errors.New("vault directory not found")
	}

	s.mu.RLock()
	pendingRunID := s.lastAwaitingRunID
	var commitCtx *PendingDistillCommitContext
	if s.pendingCommitCtx != nil {
		cp := *s.pendingCommitCtx
		cp.SessionSnapshots = append([]DistilledSessionSnapshot(nil), s.pendingCommitCtx.SessionSnapshots...)
		if s.pendingCommitCtx.ScopedInboxIDs != nil {
			cp.ScopedInboxIDs = append([]string(nil), s.pendingCommitCtx.ScopedInboxIDs...)
		}
		commitCtx = &cp
	}
	awaitingWeek := s.awaitingCommitTargetWeek
	lastTask := s.lastAgentTask
	s.mu.RUnlock()

	isWeeklyCommit := req.Weekly || awaitingWeek != "" || (commitCtx != nil && commitCtx.Weekly) || lastTask == TaskWeekly

	output, hash, err := CommitChanges(cfg.VaultPath, req.Message, cfg.HotMaxLines, req.Push)
	if err != nil {
		return CommitResponse{OK: false, Error: err.Error()}, err
	}

	nowMs := time.Now().UnixMilli()
	cursor := req.CursorMs
	if cursor <= 0 {
		cursor = nowMs
	}

	applied := 0
	if commitCtx != nil {
		targetDate := strings.TrimSpace(commitCtx.TargetDate)
		if targetDate == "" {
			targetDate = todayLocalKey()
		}
		if !commitCtx.Weekly && len(commitCtx.SessionSnapshots) > 0 {
			_ = s.store.RecordDistilledSessions(commitCtx.SessionSnapshots, targetDate, commitCtx.RunID)
			var maxTs int64
			for _, snap := range commitCtx.SessionSnapshots {
				if snap.UpdatedAtMs > maxTs {
					maxTs = snap.UpdatedAtMs
				}
			}
			if cur := s.store.LastDailyCursorMs(); maxTs > cur {
				s.store.SetLastDailyCursorMs(maxTs)
			}
		} else if !commitCtx.Weekly && strings.TrimSpace(commitCtx.TargetDate) == "" {
			if cur := s.store.LastDailyCursorMs(); cursor > cur {
				s.store.SetLastDailyCursorMs(cursor)
			}
		}
		if req.MarkInboxApplied {
			if commitCtx.HasScopedInbox {
				if len(commitCtx.ScopedInboxIDs) > 0 {
					applied, _ = s.store.MarkInboxAppliedIDs(commitCtx.ScopedInboxIDs)
				}
			} else {
				applied = s.store.MarkPendingInboxApplied()
			}
		}
	} else {
		if isWeeklyCommit {
			s.store.SetLastWeeklyCursorMs(cursor)
		} else if cur := s.store.LastDailyCursorMs(); cursor > cur {
			s.store.SetLastDailyCursorMs(cursor)
		}
		if req.MarkInboxApplied {
			applied = s.store.MarkPendingInboxApplied()
		}
	}
	if isWeeklyCommit {
		s.store.SetLastWeeklyCursorMs(nowMs)
	}

	if hash == "" {
		if shortHash, herr := HeadCommitShortHash(cfg.VaultPath); herr == nil {
			hash = shortHash
		}
	}
	if pendingRunID != "" {
		_ = UpdateRunRecordFileCommit(s.runsDir, pendingRunID, hash, applied)
	}

	s.mu.Lock()
	s.lastAwaitingRunID = ""
	s.pendingCommitCtx = nil
	s.awaitingCommitTargetDate = ""
	s.awaitingCommitTargetWeek = ""
	s.mu.Unlock()

	_, _ = s.store.ReindexVault(cfg.VaultPath, false)
	s.notify()
	return CommitResponse{
		OK:           true,
		Output:       output,
		Summary:      output,
		CommitHash:   hash,
		AppliedInbox: applied,
		CursorMs:     cursor,
	}, nil
}

// DiscardChanges restores tracked modified/deleted files outside 00-Raw/ and clears awaiting commit state.
func (s *Service) DiscardChanges() (string, error) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return "", errors.New("vault directory not found")
	}
	msg, err := DiscardTrackedChanges(cfg.VaultPath)
	if err == nil {
		s.mu.Lock()
		s.lastAwaitingRunID = ""
		s.pendingCommitCtx = nil
		s.awaitingCommitTargetDate = ""
		s.awaitingCommitTargetWeek = ""
		s.lastRunErrorSummary = ""
		s.mu.Unlock()
		_, _ = s.store.ReindexVault(cfg.VaultPath, false)
		s.notify()
	}
	return msg, err
}

// Runs lists recent persisted distillation runs.
func (s *Service) Runs(limit int) []RunRecord {
	return ListRuns(s.runsDir, limit)
}

// RecentActivity returns recent entries parsed from <vault>/log.md.
func (s *Service) RecentActivity(limit int) []ActivityItem {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return []ActivityItem{}
	}
	return RecentLogActivity(cfg.VaultPath, limit)
}

// CopyablePrompt returns a manual agent prompt for daily or weekly distillation.
func (s *Service) CopyablePrompt(weekly bool) string {
	kind := TaskDaily
	if weekly {
		kind = TaskWeekly
	}
	prompt, _ := s.CopyablePromptForTarget(DistillStartOptions{Kind: kind})
	return prompt
}

// CopyablePromptForTarget returns a manual agent prompt optionally targeting a specific date or ISO week.
func (s *Service) CopyablePromptForTarget(opts DistillStartOptions) (string, error) {
	cfg := s.Config()
	weekly := opts.Kind == TaskWeekly
	var active *WikiSkillSummary
	if VaultExists(cfg.VaultPath) {
		active = ResolveActiveWikiSkill(cfg.VaultPath, cfg)
	}
	prompt := BuildCopyablePrompt(weekly, cfg.VaultPath, active)
	if weekly && strings.TrimSpace(opts.TargetWeek) != "" {
		prompt = strings.Replace(prompt, "prepare-weekly --json", "prepare-weekly --week "+strings.TrimSpace(opts.TargetWeek)+" --json", 1)
	} else if !weekly && strings.TrimSpace(opts.TargetDate) != "" {
		prompt = strings.Replace(prompt, "prepare-daily --json", "prepare-daily --date "+strings.TrimSpace(opts.TargetDate)+" --json", 1)
	}
	if !weekly && opts.IncludeAlreadyDistilled {
		prompt += "\n\n补充说明：本次为全量重蒸馏，请包含该范围内已蒸馏过的会话。"
	}
	return prompt, nil
}

// WikiSkillStatus returns the active project-scoped Wiki Skill status for the configured Vault.
func (s *Service) WikiSkillStatus() WikiSkillStatus {
	cfg := s.Config()
	return GetWikiSkillStatus(cfg.VaultPath, cfg)
}

// SyncWikiSkill clones the configured Wiki Skill repository and installs the selected skill into <vault>/.agents/skills/.
func (s *Service) SyncWikiSkill(ctx context.Context) (WikiSkillSummary, error) {
	cfg := s.Config()
	if ctx == nil {
		ctx = context.Background()
	}
	res, err := SyncWikiSkill(ctx, cfg.VaultPath, cfg.WikiSkillSource, cfg.WikiSkillName)
	if err == nil {
		if res.Name != "" && res.Name != cfg.WikiSkillName {
			name := res.Name
			s.mutateConfig(func(c *config.MemoryConfig) {
				c.WikiSkillName = name
			})
		}
		s.notify()
	}
	return res, err
}

// DiscoverRepoSkills lists SKILL.md entries discovered in a source repository.
func (s *Service) DiscoverRepoSkills(ctx context.Context, source string) ([]WikiSkillSummary, error) {
	if ctx == nil {
		ctx = context.Background()
	}
	if strings.TrimSpace(source) == "" {
		source = s.Config().WikiSkillSource
	}
	return DiscoverRepoSkills(ctx, source)
}

// ImportCustomWikiSkill imports a local SKILL.md or skill folder into <vault>/.agents/skills/.
func (s *Service) ImportCustomWikiSkill(localPath, preferredName string) (WikiSkillSummary, error) {
	cfg := s.Config()
	res, err := ImportCustomWikiSkill(cfg.VaultPath, localPath, preferredName)
	if err == nil {
		name := res.Name
		s.mutateConfig(func(c *config.MemoryConfig) {
			c.WikiSkillCustomPath = ""
			if name != "" {
				c.WikiSkillName = name
			}
		})
		s.notify()
	}
	return res, err
}

// SessionDistillStates returns the derived distillation link map for the provided sessions.
func (s *Service) SessionDistillStates(sessions []protocol.CanonicalSession) map[string]SessionMemoryLink {
	return s.store.SessionDistillStates(sessions)
}

// SessionMemoryLink returns the derived distillation link for a single session global ID.
func (s *Service) SessionMemoryLink(sessionGlobalID string) (SessionMemoryLink, error) {
	id := strings.TrimSpace(sessionGlobalID)
	if id == "" {
		return SessionMemoryLink{Status: DistillPending, InboxIDs: []string{}, NotePaths: []string{}, NoteTitles: []string{}}, nil
	}
	var sessions []protocol.CanonicalSession
	if ss := s.sessionStoreRef(); ss != nil {
		if found, err := ss.SessionsByGlobalIDs([]string{id}, false); err == nil && len(found) > 0 {
			sessions = found
		}
	}
	if len(sessions) == 0 {
		sessions = []protocol.CanonicalSession{{GlobalID: id}}
	}
	links := s.store.SessionDistillStates(sessions)
	if link, ok := links[id]; ok {
		return link, nil
	}
	return SessionMemoryLink{Status: DistillPending, InboxIDs: []string{}, NotePaths: []string{}, NoteTitles: []string{}}, nil
}

// DistillSnapshot returns a thread-safe snapshot of the current/last agent run.
func (s *Service) DistillSnapshot() DistillSnapshot {
	s.mu.RLock()
	defer s.mu.RUnlock()
	var last *RunRecord
	if s.lastRun != nil {
		cp := *s.lastRun
		last = &cp
	}
	var lastOK *bool
	var lastExit *int
	if s.distillHasRes {
		okVal := s.distillOK
		exitVal := s.distillExit
		lastOK = &okVal
		lastExit = &exitVal
	}
	return DistillSnapshot{
		Running:                  s.distillRunning,
		Kind:                     s.distillKind,
		ActiveAgentTask:          s.activeAgentTask,
		LastAgentTask:            s.lastAgentTask,
		ActiveTargetDate:         s.activeDistillTargetDate,
		AwaitingCommitTargetDate: s.awaitingCommitTargetDate,
		AwaitingCommitTargetWeek: s.awaitingCommitTargetWeek,
		Runner:                   s.distillRunner,
		Log:                      s.distillLog.String(),
		ExitCode:                 s.distillExit,
		HasResult:                s.distillHasRes,
		Succeeded:                s.distillOK,
		LastRunSucceeded:         lastOK,
		LastExitCode:             lastExit,
		ErrorSummary:             s.lastRunErrorSummary,
		LastRun:                  last,
	}
}

func appendCapped(b *strings.Builder, chunk string, capLen, trimTo int) {
	b.WriteString(chunk)
	if b.Len() > capLen {
		cur := b.String()
		b.Reset()
		b.WriteString(cur[len(cur)-trimTo:])
	}
}

func defaultGuardrailEval(exitCode int, recErr string, verify VerifyReport) (bool, string) {
	if exitCode != 0 {
		if strings.TrimSpace(recErr) != "" {
			return false, strings.TrimSpace(recErr)
		}
		return false, fmt.Sprintf("exit %d", exitCode)
	}
	if !verify.Passed {
		parts := make([]string, 0, len(verify.Violations))
		for _, v := range verify.Violations {
			parts = append(parts, fmt.Sprintf("[%s] %s", v.Rule, v.Message))
		}
		return false, strings.Join(parts, "; ")
	}
	return true, ""
}

type agentTaskSpec struct {
	taskKind        AgentTaskKind
	targetDate      string
	autoCommit      bool
	pushOnCommit    bool
	buildPrompt     func(vaultPath string, cfg Config) (prompt string, extraEnv map[string]string, commitCtx *PendingDistillCommitContext)
	evaluateSuccess func(exitCode int, recErr string, verify VerifyReport) (succeeded bool, errSummary string)
	onComplete      func(rec RunRecord, verify VerifyReport)
}

func (s *Service) startAgentTask(spec agentTaskSpec) error {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return errors.New("vault directory not found")
	}
	s.mu.Lock()
	if s.distillRunning {
		s.mu.Unlock()
		return errors.New("an agent run is already in progress")
	}
	ctx, cancel := context.WithCancel(context.Background())
	s.distillRunning = true
	s.distillKind = string(spec.taskKind)
	s.activeAgentTask = spec.taskKind
	s.lastAgentTask = spec.taskKind
	s.activeDistillTargetDate = spec.targetDate
	s.distillRunner = cfg.RunnerRecordName()
	s.distillLog.Reset()
	s.distillExit = 0
	s.distillHasRes = false
	s.distillOK = false
	s.lastRunErrorSummary = ""
	s.distillCancel = cancel
	s.mu.Unlock()
	s.notify()

	go func() {
		defer cancel()
		_, _ = s.store.ReindexVault(cfg.VaultPath, false)
		s.ensureMigrated()

		prompt, extraEnv, commitCtx := spec.buildPrompt(cfg.VaultPath, cfg)
		runID := MakeRunID(spec.taskKind, spec.targetDate, "")
		rec, _, _ := s.runner.RunTask(ctx, RunTaskOptions{
			Cfg:        cfg,
			RunsDir:    s.runsDir,
			TaskKind:   spec.taskKind,
			VaultPath:  cfg.VaultPath,
			Prompt:     prompt,
			TargetDate: spec.targetDate,
			RunID:      runID,
			ExtraEnv:   extraEnv,
			OnOutput: func(chunk string) {
				s.mu.Lock()
				appendCapped(&s.distillLog, chunk, maxLiveLogBytes, trimLiveLogBytes)
				s.mu.Unlock()
				s.notify()
			},
		})

		_, _ = s.store.ReindexVault(cfg.VaultPath, false)
		verify := VerifyVault(cfg.VaultPath, cfg.HotMaxLines)
		evalFn := spec.evaluateSuccess
		if evalFn == nil {
			evalFn = defaultGuardrailEval
		}
		succeeded, errSummary := evalFn(rec.ExitCode, rec.ErrorSummary, verify)
		rec.ChangedFileCount = len(verify.ChangedFiles)
		rec.Succeeded = succeeded
		rec.ErrorSummary = errSummary
		_ = SaveRunRecord(s.runsDir, rec)

		if commitCtx != nil {
			commitCtx.RunID = rec.ID
		}

		s.mu.Lock()
		s.distillRunning = false
		s.activeAgentTask = ""
		s.activeDistillTargetDate = ""
		s.distillExit = rec.ExitCode
		s.distillHasRes = true
		s.distillOK = succeeded
		s.lastRunErrorSummary = errSummary
		s.distillCancel = nil
		cp := rec
		s.lastRun = &cp
		if spec.taskKind.IsDistill() {
			if succeeded {
				s.lastAwaitingRunID = rec.ID
			} else {
				s.lastAwaitingRunID = ""
			}
		}
		if spec.taskKind == TaskWeekly {
			s.awaitingCommitTargetWeek = spec.targetDate
			s.awaitingCommitTargetDate = ""
			s.pendingCommitCtx = commitCtx
		} else if spec.taskKind == TaskDaily {
			s.pendingCommitCtx = commitCtx
			s.awaitingCommitTargetDate = spec.targetDate
			s.awaitingCommitTargetWeek = ""
		}
		s.mu.Unlock()

		if spec.autoCommit && succeeded && len(verify.ChangedFiles) > 0 {
			label := spec.targetDate
			if label == "" {
				if spec.taskKind == TaskWeekly {
					label = currentISOWeekKey()
				} else {
					label = todayLocalKey()
				}
			}
			msg := "daily: distill " + label
			if spec.taskKind == TaskWeekly {
				msg = "weekly: distill " + label
			}
			_, _ = s.CommitDaily(CommitRequest{
				Message:          msg,
				Push:             spec.pushOnCommit,
				MarkInboxApplied: true,
				Weekly:           spec.taskKind == TaskWeekly,
			})
			return
		}

		if spec.onComplete != nil {
			spec.onComplete(rec, verify)
		}
		s.notify()
	}()
	return nil
}

// StartDistill launches a background daily or weekly distillation run via the configured AgentRunner.
func (s *Service) StartDistill(weekly bool) error {
	kind := TaskDaily
	if weekly {
		kind = TaskWeekly
	}
	return s.StartDistillWithOptions(DistillStartOptions{Kind: kind})
}

// StartDistillWithOptions launches a targeted daily or weekly distillation run with optional overrides.
func (s *Service) StartDistillWithOptions(opts DistillStartOptions) error {
	taskKind := opts.Kind
	if taskKind == "" {
		taskKind = TaskDaily
	}
	weekly := taskKind == TaskWeekly
	cfg := s.Config()
	resolvedTarget := strings.TrimSpace(opts.TargetDate)
	if weekly {
		resolvedTarget = strings.TrimSpace(opts.TargetWeek)
	}
	autoCommit := cfg.AutoCommitOnPass
	if opts.AutoCommit != nil {
		autoCommit = *opts.AutoCommit
	}
	pushOnCommit := cfg.AutoPushOnCommit
	if opts.Push != nil {
		pushOnCommit = *opts.Push
	}
	todayKey := todayLocalKey()

	return s.startAgentTask(agentTaskSpec{
		taskKind:     taskKind,
		targetDate:   resolvedTarget,
		autoCommit:   autoCommit,
		pushOnCommit: pushOnCommit,
		buildPrompt: func(vaultPath string, c Config) (string, map[string]string, *PendingDistillCommitContext) {
			ss := s.sessionStoreRef()
			var bundleMD string
			var commitCtx *PendingDistillCommitContext
			if weekly {
				days := 7
				if opts.Days != nil && *opts.Days > 0 {
					days = *opts.Days
				}
				wb, _ := s.store.BuildWeeklyBundleWithOptions(ss, c, WeeklyBundleOptions{
					TargetWeek: resolvedTarget,
					Days:       days,
				})
				bundleMD = wb.MarkdownBrief
				commitCtx = &PendingDistillCommitContext{
					TargetWeek: resolvedTarget,
					Weekly:     true,
				}
			} else {
				db, snaps, _ := s.store.BuildDailyBundleForDate(vaultPath, c, ss, DailyBundleOptions{
					TargetDate:    resolvedTarget,
					SinceCursorMs: opts.SinceCursorMs,
					Days:          opts.Days,
					Limit:         opts.Limit,
				}, opts.IncludeAlreadyDistilled)
				bundleMD = db.MarkdownBrief
				hasScoped := resolvedTarget != "" && resolvedTarget != todayKey
				var scopedIDs []string
				if hasScoped {
					scopedIDs = make([]string, 0, len(db.InboxItems))
					for _, it := range db.InboxItems {
						scopedIDs = append(scopedIDs, it.ID)
					}
				}
				commitCtx = &PendingDistillCommitContext{
					TargetDate:       resolvedTarget,
					Weekly:           false,
					SessionSnapshots: snaps,
					ScopedInboxIDs:   scopedIDs,
					HasScopedInbox:   hasScoped,
				}
			}

			activeSkill := ResolveActiveWikiSkill(vaultPath, c)
			skillContent := ""
			extraEnv := map[string]string{}
			if activeSkill != nil {
				skillContent = ReadSkillContent(activeSkill, 24000)
				extraEnv["PRISM_MEMORY_SKILL_PATH"] = activeSkill.AbsolutePath
				extraEnv["PRISM_MEMORY_SKILL_NAME"] = activeSkill.Name
			}
			prompt := BuildPrompt(weekly, vaultPath, bundleMD, activeSkill, skillContent)
			if hint := strings.TrimSpace(opts.TaskHint); hint != "" {
				prompt += "\n\n## Additional Focus\n" + hint + "\n"
			}
			return prompt, extraEnv, commitCtx
		},
	})
}

// StopDistill cancels an active distillation or repair run if one is running.
func (s *Service) StopDistill() {
	s.mu.Lock()
	cancel := s.distillCancel
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	if s.runner != nil {
		s.runner.Cancel()
	}
}

// BackfillSnapshot returns a deep copy of the current batch backfill queue state.
func (s *Service) BackfillSnapshot() BackfillQueueState {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return cloneBackfillState(s.backfillQueue)
}

func cloneBackfillState(q BackfillQueueState) BackfillQueueState {
	cp := q
	if q.Dates != nil {
		cp.Dates = append([]string(nil), q.Dates...)
	}
	if q.ActiveDates != nil {
		cp.ActiveDates = append([]string(nil), q.ActiveDates...)
	}
	if q.CompletedDates != nil {
		cp.CompletedDates = append([]string(nil), q.CompletedDates...)
	}
	if q.SkippedDates != nil {
		cp.SkippedDates = append([]string(nil), q.SkippedDates...)
	}
	if q.FailedDates != nil {
		cp.FailedDates = make(map[string]string, len(q.FailedDates))
		for k, v := range q.FailedDates {
			cp.FailedDates[k] = v
		}
	}
	if q.WorkerLogs != nil {
		cp.WorkerLogs = make(map[string]string, len(q.WorkerLogs))
		for k, v := range q.WorkerLogs {
			cp.WorkerLogs[k] = v
		}
	}
	return cp
}

// SelectBackfillLogDate selects which worker log is mirrored into DistillSnapshot().Log.
func (s *Service) SelectBackfillLogDate(key string) {
	s.mu.Lock()
	trimmed := strings.TrimSpace(key)
	s.backfillQueue.SelectedLogDate = trimmed
	var logText string
	if trimmed != "" {
		logText = s.backfillQueue.WorkerLogs[trimmed]
	} else if len(s.backfillQueue.ActiveDates) > 0 {
		logText = s.backfillQueue.WorkerLogs[s.backfillQueue.ActiveDates[0]]
	} else if len(s.backfillQueue.FailedDates) > 0 {
		keys := make([]string, 0, len(s.backfillQueue.FailedDates))
		for k := range s.backfillQueue.FailedDates {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		logText = s.backfillQueue.WorkerLogs[keys[0]]
	}
	s.distillLog.Reset()
	s.distillLog.WriteString(logText)
	s.mu.Unlock()
	s.notify()
}

func (s *Service) appendBackfillWorkerLog(key, chunk string) {
	s.mu.Lock()
	if s.backfillQueue.WorkerLogs == nil {
		s.backfillQueue.WorkerLogs = make(map[string]string)
	}
	cur := s.backfillQueue.WorkerLogs[key] + chunk
	if len(cur) > maxWorkerLogBytes {
		cur = cur[len(cur)-trimWorkerLog:]
	}
	s.backfillQueue.WorkerLogs[key] = cur
	if s.backfillQueue.SelectedLogDate == key ||
		(s.backfillQueue.SelectedLogDate == "" && len(s.backfillQueue.ActiveDates) > 0 && s.backfillQueue.ActiveDates[0] == key) {
		s.distillLog.Reset()
		s.distillLog.WriteString(cur)
	}
	s.mu.Unlock()
	s.notify()
}

type batchWorkItem struct {
	key                   string
	bundleMarkdown        string
	sessionSnapshots      []DistilledSessionSnapshot
	scopedInboxIDs        []string
	hasScopedInbox        bool
	forceIncludeDistilled bool
}

func (s *Service) commitBatchWorkItem(
	vaultPath string,
	cfg Config,
	item batchWorkItem,
	isWeekly bool,
	currentWeekKey string,
	runID string,
) (string, int, error) {
	msg := "daily: distill " + item.key
	if isWeekly {
		msg = "weekly: distill " + item.key
	}
	markInbox := !isWeekly || item.key == currentWeekKey
	_, hash, err := CommitChanges(vaultPath, msg, cfg.HotMaxLines, false)
	if err != nil {
		return "", 0, err
	}
	applied := 0
	if isWeekly {
		s.store.SetLastWeeklyCursorMs(time.Now().UnixMilli())
		if markInbox {
			applied = s.store.MarkPendingInboxApplied()
		}
	} else {
		if len(item.sessionSnapshots) > 0 {
			_ = s.store.RecordDistilledSessions(item.sessionSnapshots, item.key, runID)
			var maxTs int64
			for _, snap := range item.sessionSnapshots {
				if snap.UpdatedAtMs > maxTs {
					maxTs = snap.UpdatedAtMs
				}
			}
			if cur := s.store.LastDailyCursorMs(); maxTs > cur {
				s.store.SetLastDailyCursorMs(maxTs)
			}
		}
		if markInbox {
			if item.hasScopedInbox {
				if len(item.scopedInboxIDs) > 0 {
					applied, _ = s.store.MarkInboxAppliedIDs(item.scopedInboxIDs)
				}
			} else {
				applied = s.store.MarkPendingInboxApplied()
			}
		}
	}
	if hash == "" {
		if shortHash, herr := HeadCommitShortHash(vaultPath); herr == nil {
			hash = shortHash
		}
	}
	if runID != "" {
		_ = UpdateRunRecordFileCommit(s.runsDir, runID, hash, applied)
	}
	return hash, applied, nil
}

// StartBatchBackfill launches a serial or parallel (Git worktree) batch backfill queue.
func (s *Service) StartBatchBackfill(opts BackfillStartOptions) error {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return errors.New("vault directory not found")
	}
	todayKey := todayLocalKey()
	seen := make(map[string]bool, len(opts.Keys))
	sortedKeys := make([]string, 0, len(opts.Keys))
	for _, raw := range opts.Keys {
		k := strings.TrimSpace(raw)
		if k == "" || (!opts.IsWeekly && k > todayKey) || seen[k] {
			continue
		}
		seen[k] = true
		sortedKeys = append(sortedKeys, k)
	}
	sort.Strings(sortedKeys)
	if len(sortedKeys) == 0 {
		if opts.IsWeekly {
			return errors.New("no weeks to backfill")
		}
		return errors.New("no dates to backfill")
	}

	s.mu.Lock()
	if s.distillRunning || s.backfillQueue.IsRunning {
		s.mu.Unlock()
		return errors.New("a distillation or backfill run is already in progress")
	}
	requestedConcurrency := opts.Concurrency
	if requestedConcurrency <= 0 {
		requestedConcurrency = cfg.BatchConcurrency
	}
	if requestedConcurrency < config.MinBatchConcurrency {
		requestedConcurrency = config.MinBatchConcurrency
	} else if requestedConcurrency > config.MaxBatchConcurrency {
		requestedConcurrency = config.MaxBatchConcurrency
	}

	ctx, cancel := context.WithCancel(context.Background())
	s.backfillCancel = cancel
	s.backfillQueue = BackfillQueueState{
		IsRunning:       true,
		IsWeekly:        opts.IsWeekly,
		Concurrency:     1,
		Dates:           sortedKeys,
		CurrentIndex:    0,
		CurrentDate:     sortedKeys[0],
		ActiveDates:     []string{},
		CompletedDates:  []string{},
		SkippedDates:    []string{},
		FailedDates:     map[string]string{},
		PushAtEnd:       opts.PushAtEnd,
		CancelRequested: false,
		WorkerLogs:      map[string]string{},
		SelectedLogDate: sortedKeys[0],
	}
	s.distillRunning = true
	taskKind := TaskDaily
	if opts.IsWeekly {
		taskKind = TaskWeekly
	}
	s.distillKind = string(taskKind)
	s.activeAgentTask = taskKind
	s.lastAgentTask = taskKind
	s.distillRunner = cfg.RunnerRecordName()
	s.distillLog.Reset()
	s.distillExit = 0
	s.distillHasRes = false
	s.distillOK = false
	s.lastRunErrorSummary = ""
	s.mu.Unlock()
	s.notify()

	go s.runBatchBackfillLoop(ctx, cfg, taskKind, sortedKeys, opts.IsWeekly, requestedConcurrency, opts.PushAtEnd)
	return nil
}

func (s *Service) finishBackfillWithError(msg string) {
	s.mu.Lock()
	s.backfillQueue.IsRunning = false
	s.backfillQueue.ActiveDates = []string{}
	s.backfillQueue.CurrentDate = ""
	s.backfillQueue.FailureReason = msg
	if s.backfillCancel != nil {
		s.backfillCancel()
		s.backfillCancel = nil
	}
	s.distillRunning = false
	s.activeAgentTask = ""
	s.activeDistillTargetDate = ""
	s.lastRunErrorSummary = msg
	s.distillHasRes = true
	s.distillOK = false
	s.mu.Unlock()
	s.notify()
}

func (s *Service) runBatchBackfillLoop(
	ctx context.Context,
	cfg Config,
	taskKind AgentTaskKind,
	sortedKeys []string,
	isWeekly bool,
	requestedConcurrency int,
	pushAtEnd bool,
) {
	defer func() {
		s.mu.Lock()
		if s.backfillCancel != nil {
			s.backfillCancel()
			s.backfillCancel = nil
		}
		s.distillRunning = false
		s.activeAgentTask = ""
		s.activeDistillTargetDate = ""
		s.mu.Unlock()
		s.notify()
	}()

	vaultPath := cfg.VaultPath
	todayKey := todayLocalKey()
	currentWeekKey := currentISOWeekKey()
	isGit := IsGitRepository(vaultPath)
	if isGit {
		if v := VerifyVault(vaultPath, cfg.HotMaxLines); len(v.ChangedFiles) > 0 {
			s.finishBackfillWithError("uncommitted changes present in vault; commit or discard before backfill")
			return
		}
	}

	_, _ = s.store.ReindexVault(vaultPath, false)
	s.ensureMigrated()

	headCommit := ""
	if isGit {
		if h, err := HeadCommitFullHash(vaultPath); err == nil {
			headCommit = h
		}
	}
	activeSkill := ResolveActiveWikiSkill(vaultPath, cfg)
	skillContent := ""
	extraEnv := map[string]string{}
	if activeSkill != nil {
		skillContent = ReadSkillContent(activeSkill, 24000)
		extraEnv["PRISM_MEMORY_SKILL_PATH"] = activeSkill.AbsolutePath
		extraEnv["PRISM_MEMORY_SKILL_NAME"] = activeSkill.Name
	}

	ss := s.sessionStoreRef()
	items := make([]batchWorkItem, 0, len(sortedKeys))
	skipped := make([]string, 0)
	for _, key := range sortedKeys {
		if isWeekly {
			wb, _ := s.store.BuildWeeklyBundleWithOptions(ss, cfg, WeeklyBundleOptions{TargetWeek: key, Days: 7})
			if len(wb.DailyNotes) == 0 && len(wb.FallbackSessions) == 0 && len(wb.InboxItems) == 0 {
				skipped = append(skipped, key)
			} else {
				items = append(items, batchWorkItem{key: key, bundleMarkdown: wb.MarkdownBrief})
			}
		} else {
			forceInclude := false
			db, snaps, _ := s.store.BuildDailyBundleForDate(vaultPath, cfg, ss, DailyBundleOptions{TargetDate: key}, false)
			if db.SessionCount == 0 && len(db.InboxItems) == 0 && !db.DailyNoteExists {
				if entries, err := s.store.CalendarEntriesForDate(key, ss, time.Local); err == nil && len(entries) > 0 {
					db, snaps, _ = s.store.BuildDailyBundleForDate(vaultPath, cfg, ss, DailyBundleOptions{TargetDate: key}, true)
					forceInclude = true
				}
			}
			if db.SessionCount == 0 && len(db.InboxItems) == 0 {
				skipped = append(skipped, key)
			} else {
				hasScoped := key != todayKey
				var scopedIDs []string
				if hasScoped {
					scopedIDs = make([]string, 0, len(db.InboxItems))
					for _, it := range db.InboxItems {
						scopedIDs = append(scopedIDs, it.ID)
					}
				}
				items = append(items, batchWorkItem{
					key:                   key,
					bundleMarkdown:        db.MarkdownBrief,
					sessionSnapshots:      snaps,
					scopedInboxIDs:        scopedIDs,
					hasScopedInbox:        hasScoped,
					forceIncludeDistilled: forceInclude,
				})
			}
		}
	}

	s.mu.Lock()
	s.backfillQueue.SkippedDates = skipped
	s.mu.Unlock()

	if len(items) == 0 {
		s.mu.Lock()
		s.backfillQueue.IsRunning = false
		s.backfillQueue.ActiveDates = []string{}
		s.backfillQueue.CurrentDate = ""
		s.distillHasRes = true
		s.distillOK = true
		s.mu.Unlock()
		return
	}

	effectiveConcurrency := 1
	if isGit && headCommit != "" && !isWeekly && requestedConcurrency > 1 && len(items) > 1 {
		effectiveConcurrency = requestedConcurrency
		if effectiveConcurrency > len(items) {
			effectiveConcurrency = len(items)
		}
	}
	s.mu.Lock()
	s.backfillQueue.Concurrency = effectiveConcurrency
	s.mu.Unlock()
	s.notify()

	runSerialItem := func(idx int, item batchWorkItem, rebuildBundle bool, stopOnFail bool) bool {
		s.mu.Lock()
		cancelled := s.backfillQueue.CancelRequested || ctx.Err() != nil
		if !cancelled {
			s.backfillQueue.CurrentIndex = idx
			s.backfillQueue.CurrentDate = item.key
			s.backfillQueue.ActiveDates = []string{item.key}
			s.backfillQueue.SelectedLogDate = item.key
			s.activeDistillTargetDate = item.key
			if !rebuildBundle {
				s.distillLog.Reset()
			}
		}
		s.mu.Unlock()
		if cancelled {
			return false
		}
		s.notify()

		bundleMD := item.bundleMarkdown
		if rebuildBundle {
			s.appendBackfillWorkerLog(item.key, "\n[retry] Re-running "+item.key+" serially against latest Vault HEAD...\n")
			if isWeekly {
				wb, _ := s.store.BuildWeeklyBundleWithOptions(s.sessionStoreRef(), cfg, WeeklyBundleOptions{TargetWeek: item.key, Days: 7})
				bundleMD = wb.MarkdownBrief
			} else {
				db, snaps, _ := s.store.BuildDailyBundleForDate(vaultPath, cfg, s.sessionStoreRef(), DailyBundleOptions{TargetDate: item.key}, item.forceIncludeDistilled)
				bundleMD = db.MarkdownBrief
				item.sessionSnapshots = snaps
			}
		}

		var beforeUntracked map[string]bool
		if !stopOnFail {
			beforeUntracked = UntrackedVaultFiles(vaultPath)
		}

		prompt := BuildPrompt(isWeekly, vaultPath, bundleMD, activeSkill, skillContent)
		runID := MakeRunID(taskKind, item.key, "")
		rec, _, _ := s.runner.RunTask(ctx, RunTaskOptions{
			Cfg:        cfg,
			RunsDir:    s.runsDir,
			TaskKind:   taskKind,
			VaultPath:  vaultPath,
			Prompt:     prompt,
			TargetDate: item.key,
			RunID:      runID,
			ExtraEnv:   extraEnv,
			OnOutput: func(chunk string) {
				s.appendBackfillWorkerLog(item.key, chunk)
			},
		})
		_, _ = s.store.ReindexVault(vaultPath, false)
		verify := VerifyVault(vaultPath, cfg.HotMaxLines)
		succeeded, errSummary := defaultGuardrailEval(rec.ExitCode, rec.ErrorSummary, verify)
		rec.ChangedFileCount = len(verify.ChangedFiles)
		rec.Succeeded = succeeded
		rec.ErrorSummary = errSummary
		_ = SaveRunRecord(s.runsDir, rec)

		s.mu.Lock()
		s.backfillQueue.ActiveDates = []string{}
		cp := rec
		s.lastRun = &cp
		s.distillExit = rec.ExitCode
		s.distillHasRes = true
		s.distillOK = succeeded
		cancelledNow := s.backfillQueue.CancelRequested || ctx.Err() != nil
		s.mu.Unlock()
		if cancelledNow {
			return false
		}

		if !succeeded {
			if errSummary == "" {
				errSummary = fmt.Sprintf("exit %d", rec.ExitCode)
			}
			s.mu.Lock()
			s.backfillQueue.FailedDates[item.key] = errSummary
			if stopOnFail {
				s.backfillQueue.FailedDate = item.key
				s.backfillQueue.FailureReason = errSummary
				if isWeekly {
					s.awaitingCommitTargetWeek = item.key
				} else {
					s.awaitingCommitTargetDate = item.key
					s.pendingCommitCtx = &PendingDistillCommitContext{
						RunID:            rec.ID,
						TargetDate:       item.key,
						Weekly:           false,
						SessionSnapshots: item.sessionSnapshots,
						ScopedInboxIDs:   item.scopedInboxIDs,
						HasScopedInbox:   item.hasScopedInbox,
					}
				}
			}
			s.mu.Unlock()
			return !stopOnFail
		}
		if len(verify.ChangedFiles) == 0 {
			reason := "agent made no changes to vault files"
			s.mu.Lock()
			s.backfillQueue.FailedDates[item.key] = reason
			if stopOnFail {
				s.backfillQueue.FailedDate = item.key
				s.backfillQueue.FailureReason = reason
			}
			s.mu.Unlock()
			return !stopOnFail
		}

		_, _, cerr := s.commitBatchWorkItem(vaultPath, cfg, item, isWeekly, currentWeekKey, rec.ID)
		if cerr != nil {
			if !stopOnFail {
				rollbackFailedBatchItem(vaultPath, beforeUntracked, nil)
			}
			s.mu.Lock()
			s.backfillQueue.FailedDates[item.key] = cerr.Error()
			if stopOnFail {
				s.backfillQueue.FailedDate = item.key
				s.backfillQueue.FailureReason = cerr.Error()
			}
			s.mu.Unlock()
			return !stopOnFail
		}

		_, _ = s.store.ReindexVault(vaultPath, false)
		s.mu.Lock()
		s.backfillQueue.CompletedDates = append(s.backfillQueue.CompletedDates, item.key)
		delete(s.backfillQueue.FailedDates, item.key)
		s.mu.Unlock()
		s.notify()
		return true
	}

	if effectiveConcurrency == 1 {
		for idx, item := range items {
			if !runSerialItem(idx, item, false, true) {
				break
			}
		}
	} else {
		// Parallel worktree wave
		_ = PruneStaleWorktrees(vaultPath)
		worktreesRoot := filepath.Join(os.TempDir(), "PrismKit-MemoryWorktrees", sanitizeRunIDSegment(MakeRunID(taskKind, "", "batch")))
		defer func() {
			_ = os.RemoveAll(worktreesRoot)
			_ = PruneStaleWorktrees(vaultPath)
		}()

		latestKey := items[len(items)-1].key
		var mergeMu sync.Mutex
		var retryMu sync.Mutex
		var conflictRetryItems []batchWorkItem

		sem := make(chan struct{}, effectiveConcurrency)
		var wg sync.WaitGroup

		for _, item := range items {
			s.mu.RLock()
			cancelled := s.backfillQueue.CancelRequested || ctx.Err() != nil
			s.mu.RUnlock()
			if cancelled {
				break
			}

			wg.Add(1)
			sem <- struct{}{}
			go func(it batchWorkItem) {
				defer wg.Done()
				defer func() { <-sem }()

				s.mu.RLock()
				if s.backfillQueue.CancelRequested || ctx.Err() != nil {
					s.mu.RUnlock()
					return
				}
				s.mu.RUnlock()

				key := it.key
				worktreePath := filepath.Join(worktreesRoot, sanitizeRunIDSegment(key))
				runID := MakeRunID(taskKind, key, "wt")
				allowHot := key == latestKey

				s.mu.Lock()
				s.backfillQueue.ActiveDates = append(s.backfillQueue.ActiveDates, key)
				sort.Strings(s.backfillQueue.ActiveDates)
				s.backfillQueue.CurrentDate = s.backfillQueue.ActiveDates[0]
				s.mu.Unlock()
				s.notify()

				removeActive := func() {
					s.mu.Lock()
					filtered := s.backfillQueue.ActiveDates[:0]
					for _, d := range s.backfillQueue.ActiveDates {
						if d != key {
							filtered = append(filtered, d)
						}
					}
					s.backfillQueue.ActiveDates = append([]string(nil), filtered...)
					if len(s.backfillQueue.ActiveDates) > 0 {
						s.backfillQueue.CurrentDate = s.backfillQueue.ActiveDates[0]
					} else {
						s.backfillQueue.CurrentDate = ""
					}
					s.backfillQueue.CurrentIndex = s.backfillQueue.FinishedCount()
					s.mu.Unlock()
					s.notify()
				}
				defer removeActive()

				if err := CreateDetachedWorktree(vaultPath, headCommit, worktreePath); err != nil {
					s.mu.Lock()
					s.backfillQueue.FailedDates[key] = err.Error()
					s.mu.Unlock()
					return
				}
				defer func() { _ = RemoveWorktree(vaultPath, worktreePath) }()

				workerRunner := NewAgentRunner()
				s.mu.Lock()
				s.activeBatchRunners[key] = workerRunner
				s.mu.Unlock()
				defer func() {
					s.mu.Lock()
					delete(s.activeBatchRunners, key)
					s.mu.Unlock()
				}()

				rewrittenBundle := strings.ReplaceAll(it.bundleMarkdown, vaultPath, worktreePath)
				prompt := BuildPrompt(isWeekly, worktreePath, rewrittenBundle, activeSkill, skillContent) +
					BuildParallelWorkerAddendum(key, allowHot)

				workerEnv := make(map[string]string, len(extraEnv)+1)
				for k, v := range extraEnv {
					workerEnv[k] = v
				}
				workerEnv["PRISM_MEMORY_VAULT"] = worktreePath

				rec, _, _ := workerRunner.RunTask(ctx, RunTaskOptions{
					Cfg:             cfg,
					RunsDir:         s.runsDir,
					TaskKind:        taskKind,
					VaultPath:       worktreePath,
					WorkDirOverride: worktreePath,
					Prompt:          prompt,
					TargetDate:      key,
					RunID:           runID,
					ExtraEnv:        workerEnv,
					OnOutput: func(chunk string) {
						s.appendBackfillWorkerLog(key, chunk)
					},
				})

				verify := VerifyVault(worktreePath, cfg.HotMaxLines)
				succeeded, errSummary := defaultGuardrailEval(rec.ExitCode, rec.ErrorSummary, verify)
				rec.ChangedFileCount = len(verify.ChangedFiles)
				rec.Succeeded = succeeded && len(verify.ChangedFiles) > 0
				rec.ErrorSummary = errSummary
				_ = SaveRunRecord(s.runsDir, rec)

				s.mu.RLock()
				wasCancelled := s.backfillQueue.CancelRequested || ctx.Err() != nil
				s.mu.RUnlock()
				if wasCancelled {
					return
				}

				if !succeeded {
					if errSummary == "" {
						errSummary = fmt.Sprintf("exit %d", rec.ExitCode)
					}
					s.mu.Lock()
					s.backfillQueue.FailedDates[key] = errSummary
					s.mu.Unlock()
					return
				}
				if len(verify.ChangedFiles) == 0 {
					s.mu.Lock()
					s.backfillQueue.FailedDates[key] = "agent made no changes to vault files"
					s.mu.Unlock()
					return
				}

				delta, derr := ExtractWorktreeDelta(worktreePath, headCommit)
				if derr != nil || delta.IsEmpty() {
					reason := "no mergeable vault changes"
					if derr != nil {
						reason = derr.Error()
					}
					s.mu.Lock()
					s.backfillQueue.FailedDates[key] = reason
					s.mu.Unlock()
					return
				}

				mergeMu.Lock()
				mergeRes, merr := MergeWorktreeDelta(vaultPath, delta, allowHot)
				if merr != nil {
					mergeMu.Unlock()
					s.mu.Lock()
					s.backfillQueue.FailedDates[key] = merr.Error()
					s.mu.Unlock()
					return
				}
				if mergeRes.HasConflict() || len(mergeRes.AppliedPaths) == 0 {
					mergeMu.Unlock()
					s.appendBackfillWorkerLog(key, "\n[merge] Conflict detected; queued for automatic serial retry.\n")
					retryMu.Lock()
					conflictRetryItems = append(conflictRetryItems, it)
					retryMu.Unlock()
					return
				}
				_, _, cerr := s.commitBatchWorkItem(vaultPath, cfg, it, isWeekly, currentWeekKey, rec.ID)
				if cerr != nil {
					rollbackFailedBatchItem(vaultPath, nil, mergeRes.CreatedPaths)
					mergeMu.Unlock()
					s.appendBackfillWorkerLog(key, "\n[merge] Commit failed ("+cerr.Error()+"); queued for serial retry.\n")
					retryMu.Lock()
					conflictRetryItems = append(conflictRetryItems, it)
					retryMu.Unlock()
					return
				}
				_, _ = s.store.ReindexVault(vaultPath, false)
				mergeMu.Unlock()

				s.appendBackfillWorkerLog(key, fmt.Sprintf("\n[merge] Merged & committed %s (%d file(s))\n", key, len(mergeRes.AppliedPaths)))
				s.mu.Lock()
				s.backfillQueue.CompletedDates = append(s.backfillQueue.CompletedDates, key)
				s.mu.Unlock()
			}(item)
		}
		wg.Wait()

		// Automatic serial retry for conflicted items after parallel wave completes.
		s.mu.RLock()
		cancelled := s.backfillQueue.CancelRequested || ctx.Err() != nil
		s.mu.RUnlock()
		if !cancelled && len(conflictRetryItems) > 0 {
			sort.Slice(conflictRetryItems, func(i, j int) bool { return conflictRetryItems[i].key < conflictRetryItems[j].key })
			for idx, it := range conflictRetryItems {
				if !runSerialItem(idx, it, true, false) {
					break
				}
			}
		}
	}

	s.mu.RLock()
	wasCancelled := s.backfillQueue.CancelRequested || ctx.Err() != nil
	completedCount := len(s.backfillQueue.CompletedDates)
	failedKeys := make([]string, 0, len(s.backfillQueue.FailedDates))
	for k := range s.backfillQueue.FailedDates {
		failedKeys = append(failedKeys, k)
	}
	sort.Strings(failedKeys)
	s.mu.RUnlock()

	if !wasCancelled && pushAtEnd && completedCount > 0 && isGit {
		pushRes := RunGit(vaultPath, []string{"push"}, 30*time.Second)
		if pushRes.ExitCode != 0 {
			s.mu.Lock()
			s.lastRunErrorSummary = strings.TrimSpace(pushRes.Stderr)
			s.mu.Unlock()
		}
	}

	s.mu.Lock()
	s.backfillQueue.IsRunning = false
	s.backfillQueue.ActiveDates = []string{}
	s.backfillQueue.CurrentDate = ""
	if len(failedKeys) > 0 {
		first := failedKeys[0]
		s.backfillQueue.FailedDate = first
		s.backfillQueue.FailureReason = s.backfillQueue.FailedDates[first]
		s.lastRunErrorSummary = s.backfillQueue.FailureReason
		s.distillHasRes = true
		s.distillOK = false
	} else {
		s.backfillQueue.FailedDate = ""
		s.backfillQueue.FailureReason = ""
		s.distillHasRes = true
		s.distillOK = !wasCancelled
	}
	s.mu.Unlock()
	_, _ = s.store.ReindexVault(vaultPath, false)
	s.notify()
}

// CancelBatchBackfill requests cancellation of the active batch backfill queue and all active workers.
func (s *Service) CancelBatchBackfill() {
	s.mu.Lock()
	s.backfillQueue.CancelRequested = true
	cancel := s.backfillCancel
	runners := make([]*AgentRunner, 0, len(s.activeBatchRunners))
	for _, r := range s.activeBatchRunners {
		runners = append(runners, r)
	}
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	if s.runner != nil {
		s.runner.Cancel()
	}
	for _, r := range runners {
		r.Cancel()
	}
}

// ResumeBatchBackfillFromFailure resumes remaining dates/weeks from the last backfill queue state.
func (s *Service) ResumeBatchBackfillFromFailure() error {
	q := s.BackfillSnapshot()
	remaining := q.RemainingDates()
	if len(remaining) == 0 {
		s.ClearBackfillQueueStatus()
		return nil
	}
	return s.StartBatchBackfill(BackfillStartOptions{
		Keys:        remaining,
		IsWeekly:    q.IsWeekly,
		Concurrency: q.Concurrency,
		PushAtEnd:   q.PushAtEnd,
	})
}

// ClearBackfillQueueStatus clears completed/failed backfill queue status when idle.
func (s *Service) ClearBackfillQueueStatus() {
	s.mu.Lock()
	if !s.backfillQueue.IsRunning {
		s.backfillQueue = BackfillQueueState{}
	}
	s.mu.Unlock()
	s.notify()
}

// Health AI Fix Workflows

func (s *Service) activeWikiSkillContent(vaultPath string, cfg Config) string {
	if active := ResolveActiveWikiSkill(vaultPath, cfg); active != nil {
		return ReadSkillContent(active, 24000)
	}
	return ""
}

// StartFixBrokenLinks launches an AI repair run for broken wikilinks.
func (s *Service) StartFixBrokenLinks(issues []LintIssue) error {
	return s.startFixBrokenLinks(issues, false)
}

func (s *Service) startFixBrokenLinks(issues []LintIssue, includeHotOverLimit bool) error {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return errors.New("vault directory not found")
	}
	target := issues
	hotLines := 0
	if len(target) == 0 || includeHotOverLimit {
		lint := s.store.RunLint(cfg.VaultPath, cfg.HotMaxLines)
		if len(target) == 0 {
			target = lint.BrokenLinks
		}
		if includeHotOverLimit && lint.HotLineCount > cfg.HotMaxLines {
			hotLines = lint.HotLineCount
		}
	}
	if len(target) == 0 && hotLines == 0 {
		return errors.New("no broken links to fix")
	}
	return s.startAgentTask(agentTaskSpec{
		taskKind: TaskFixBrokenLinks,
		buildPrompt: func(vaultPath string, c Config) (string, map[string]string, *PendingDistillCommitContext) {
			notes := s.store.AllNotes(false)
			prompt := BuildBrokenLinksFixPrompt(vaultPath, target, notes, s.activeWikiSkillContent(vaultPath, c))
			if includeHotOverLimit && hotLines > c.HotMaxLines {
				prompt = appendHotOverLimitSection(prompt, hotLines, c.HotMaxLines)
			}
			return prompt, map[string]string{}, nil
		},
		evaluateSuccess: func(exitCode int, recErr string, verify VerifyReport) (bool, string) {
			if ok, msg := defaultGuardrailEval(exitCode, recErr, verify); !ok {
				return false, msg
			}
			rem := len(s.store.RunLint(cfg.VaultPath, cfg.HotMaxLines).BrokenLinks)
			if rem > 0 {
				return false, fmt.Sprintf("%d broken link(s) remaining", rem)
			}
			return true, ""
		},
	})
}

func appendHotOverLimitSection(prompt string, hotLines, hotMaxLines int) string {
	hotSection := fmt.Sprintf("\n## Hot Memory Line Limit\n\n`20-Memory/hot.md` currently has **%d lines**, exceeding the limit of **%d lines**.\nTrim `20-Memory/hot.md` down to `<= %d` lines by archiving completed or stale entries into `10-Wiki/` or `20-Memory/decisions.md` without losing knowledge.\n", hotLines, hotMaxLines, hotMaxLines)
	const marker = "\n## Strict Repair Rules\n"
	if idx := strings.Index(prompt, marker); idx >= 0 {
		return prompt[:idx] + hotSection + prompt[idx:]
	}
	return prompt + hotSection
}

func rollbackFailedBatchItem(vaultPath string, beforeUntracked map[string]bool, createdPaths []string) {
	_, _ = DiscardTrackedChanges(vaultPath)
	if len(createdPaths) > 0 {
		RemoveCreatedVaultFiles(vaultPath, createdPaths)
		return
	}
	if beforeUntracked != nil {
		afterUntracked := UntrackedVaultFiles(vaultPath)
		var added []string
		for rel := range afterUntracked {
			if !beforeUntracked[rel] {
				added = append(added, rel)
			}
		}
		RemoveCreatedVaultFiles(vaultPath, added)
	}
}

// StartFixGuardrails launches an AI repair run for active guardrail violations.
func (s *Service) StartFixGuardrails() error {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return errors.New("vault directory not found")
	}
	diff := BuildDiffReport(cfg.VaultPath, cfg.HotMaxLines)
	if len(diff.VerifyReport.Violations) == 0 {
		return errors.New("no guardrail violations to fix")
	}
	return s.startAgentTask(agentTaskSpec{
		taskKind: TaskFixGuardrails,
		buildPrompt: func(vaultPath string, c Config) (string, map[string]string, *PendingDistillCommitContext) {
			prompt := BuildGuardrailFixPromptWithDiff(vaultPath, diff.VerifyReport, diff.StatusShort, diff.UnifiedDiff, s.activeWikiSkillContent(vaultPath, c))
			return prompt, map[string]string{}, nil
		},
	})
}

// StartFixLintIssues launches an AI repair run for a specific lint category (or all issues if category is empty).
func (s *Service) StartFixLintIssues(category LintFixCategory, issues []LintIssue) error {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return errors.New("vault directory not found")
	}
	target := issues
	if len(target) == 0 {
		lint := s.store.RunLint(cfg.VaultPath, cfg.HotMaxLines)
		if category == "" {
			target = lint.Issues
		} else {
			for _, iss := range lint.Issues {
				if iss.Category == string(category) {
					target = append(target, iss)
				}
			}
		}
	}
	if len(target) == 0 {
		return errors.New("no lint issues to fix")
	}
	taskKind := TaskFixLintIssues
	if category == LintFixBrokenLink {
		taskKind = TaskFixBrokenLinks
	}
	return s.startAgentTask(agentTaskSpec{
		taskKind: taskKind,
		buildPrompt: func(vaultPath string, c Config) (string, map[string]string, *PendingDistillCommitContext) {
			notes := s.store.AllNotes(false)
			prompt := BuildLintIssuesFixPromptWithNotes(vaultPath, string(category), target, notes, c.HotMaxLines, s.activeWikiSkillContent(vaultPath, c))
			return prompt, map[string]string{}, nil
		},
		evaluateSuccess: func(exitCode int, recErr string, verify VerifyReport) (bool, string) {
			if ok, msg := defaultGuardrailEval(exitCode, recErr, verify); !ok {
				return false, msg
			}
			latest := s.store.RunLint(cfg.VaultPath, cfg.HotMaxLines).Issues
			rem := 0
			if category == "" {
				rem = len(latest)
			} else {
				for _, iss := range latest {
					if iss.Category == string(category) {
						rem++
					}
				}
			}
			if rem > 0 {
				return false, fmt.Sprintf("%d lint issue(s) remaining", rem)
			}
			return true, ""
		},
	})
}

// StartFixAllHealthIssues launches an AI repair run covering all lint issues.
func (s *Service) StartFixAllHealthIssues() error {
	return s.StartFixLintIssues("", nil)
}

// StartFixHealthErrors launches an AI repair run targeting broken links or guardrail violations.
func (s *Service) StartFixHealthErrors() error {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return errors.New("vault directory not found")
	}
	lint := s.store.RunLint(cfg.VaultPath, cfg.HotMaxLines)
	if len(lint.BrokenLinks) > 0 {
		return s.startFixBrokenLinks(lint.BrokenLinks, lint.HotLineCount > cfg.HotMaxLines)
	}
	if lint.HotLineCount > cfg.HotMaxLines {
		return s.StartFixGuardrails()
	}
	return errors.New("no health errors to fix")
}

// Model Discovery & ACP Connectivity

// RunnerCatalog discovers (or returns cached) models and thinking options for the active runner config.
func (s *Service) RunnerCatalog(ctx context.Context, force bool) RunnerCatalog {
	if ctx == nil {
		ctx = context.Background()
	}
	cfg := s.Config()
	key := cfg.CatalogCacheKey()
	if !force {
		s.mu.RLock()
		cached, ok := s.runnerCatalogCache[key]
		s.mu.RUnlock()
		if ok {
			s.mu.Lock()
			cp := cached
			s.runnerCatalog = &cp
			s.mu.Unlock()
			return cached
		}
	}

	s.mu.Lock()
	s.runnerCatalogInFlight++
	s.isLoadingRunnerCatalog = true
	s.mu.Unlock()
	s.notify()

	catalogDone := false
	defer func() {
		if catalogDone {
			return
		}
		s.mu.Lock()
		if s.runnerCatalogInFlight > 0 {
			s.runnerCatalogInFlight--
		}
		s.isLoadingRunnerCatalog = s.runnerCatalogInFlight > 0
		s.mu.Unlock()
		s.notify()
	}()

	vaultPath := cfg.VaultPath
	if strings.TrimSpace(vaultPath) == "" {
		if home, err := os.UserHomeDir(); err == nil {
			vaultPath = home
		}
	}
	var sessionModels []string
	if cfg.AgentRunnerPreset == RunnerClaude && cfg.NormalizedTransport() == config.MemoryTransportCLI {
		if ss := s.sessionStoreRef(); ss != nil {
			if models, err := ss.DistinctModels([]string{"claude", "claude-code"}, 30); err == nil {
				sessionModels = models
			}
		}
	}

	catalog := DiscoverRunnerCatalog(ctx, cfg, vaultPath, sessionModels)

	s.mu.Lock()
	s.runnerCatalogCache[key] = catalog
	if s.cfg.CatalogCacheKey() == key {
		cp := catalog
		s.runnerCatalog = &cp
	}
	if s.runnerCatalogInFlight > 0 {
		s.runnerCatalogInFlight--
	}
	s.isLoadingRunnerCatalog = s.runnerCatalogInFlight > 0
	catalogDone = true
	s.mu.Unlock()
	s.notify()
	return catalog
}

// CachedRunnerCatalog returns the cached catalog matching the active runner config, if available.
func (s *Service) CachedRunnerCatalog() (RunnerCatalog, bool) {
	cfg := s.Config()
	key := cfg.CatalogCacheKey()
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.runnerCatalog != nil && s.runnerCatalog.CacheKey == key {
		return *s.runnerCatalog, true
	}
	if cached, ok := s.runnerCatalogCache[key]; ok {
		return cached, true
	}
	return RunnerCatalog{}, false
}

// IsLoadingRunnerCatalog reports whether model discovery is currently running.
func (s *Service) IsLoadingRunnerCatalog() bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.isLoadingRunnerCatalog
}

// ActiveThinkingOptions returns selectable thinking levels for the active runner config and cached catalog.
func (s *Service) ActiveThinkingOptions() []ThinkingOption {
	cfg := s.Config()
	var cat *RunnerCatalog
	if cached, ok := s.CachedRunnerCatalog(); ok {
		cat = &cached
	}
	return ActiveThinkingOptions(cfg, cat)
}

// TestACPConnection executes a lightweight ACP handshake check against the active config.
func (s *Service) TestACPConnection(ctx context.Context) ACPTestResult {
	if ctx == nil {
		ctx = context.Background()
	}
	cfg := s.Config()
	vaultPath := cfg.VaultPath
	if strings.TrimSpace(vaultPath) == "" {
		if home, err := os.UserHomeDir(); err == nil {
			vaultPath = home
		}
	}
	s.mu.Lock()
	s.isTestingACP = true
	s.acpTestResult = nil
	s.mu.Unlock()
	s.notify()

	res := TestACPConnection(ctx, cfg, vaultPath)

	s.mu.Lock()
	s.isTestingACP = false
	cp := res
	s.acpTestResult = &cp
	s.mu.Unlock()
	s.notify()
	return res
}

// LastACPTestResult returns the most recent ACP connectivity check result, if any.
func (s *Service) LastACPTestResult() *ACPTestResult {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.acpTestResult == nil {
		return nil
	}
	cp := *s.acpTestResult
	return &cp
}

// IsTestingACP reports whether an ACP connectivity check is running.
func (s *Service) IsTestingACP() bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.isTestingACP
}

// InvalidateRunnerDiscovery clears cached runner model catalogs and ACP test state.
func (s *Service) InvalidateRunnerDiscovery() {
	s.mu.Lock()
	s.runnerCatalog = nil
	s.runnerCatalogCache = make(map[string]RunnerCatalog)
	s.acpTestResult = nil
	s.mu.Unlock()
	s.notify()
}

// MaybeRunScheduledDistill checks the clock against scheduled_distill_* settings (primary device only).
// Deduplication persists in SQLite memory_meta keys last_auto_daily_date and last_auto_weekly_key.
// WeeklyDistillWeekday follows Swift's 1..7 numbering (1=Sunday .. 7=Saturday).
func (s *Service) MaybeRunScheduledDistill(now time.Time) bool {
	cfg := s.Config()
	if !cfg.Enabled || !cfg.ScheduledDistillEnabled || cfg.DeviceRole != DeviceRolePrimary {
		return false
	}
	if !VaultExists(cfg.VaultPath) {
		return false
	}
	s.mu.RLock()
	running := s.distillRunning
	s.mu.RUnlock()
	if running {
		return false
	}

	metaKey := ""
	dedupVal := ""
	weekly := false

	nowMin := now.Hour()*60 + now.Minute()
	weeklyTarget := cfg.WeeklyDistillHour*60 + cfg.WeeklyDistillMinute
	weeklyEnd := weeklyTarget + 5
	if weeklyEnd > 1439 {
		weeklyEnd = 1439
	}
	dailyTarget := cfg.DailyDistillHour*60 + cfg.DailyDistillMinute
	dailyEnd := dailyTarget + 5
	if dailyEnd > 1439 {
		dailyEnd = 1439
	}

	if int(now.Weekday())+1 == cfg.WeeklyDistillWeekday && nowMin >= weeklyTarget && nowMin <= weeklyEnd {
		metaKey = metaLastAutoWeeklyKey
		dedupVal = ISOWeekKey(now)
		weekly = true
	} else if nowMin >= dailyTarget && nowMin <= dailyEnd {
		metaKey = metaLastAutoDailyDate
		dedupVal = now.Format("2006-01-02")
		weekly = false
	}
	if metaKey == "" || s.store.GetMeta(metaKey) == dedupVal {
		return false
	}
	s.store.SetMeta(metaKey, dedupVal)
	if err := s.StartDistill(weekly); err != nil {
		return false
	}
	return true
}

// ReadPromptFile reads a saved run prompt file if it resides under RunsDir.
func (s *Service) ReadPromptFile(promptPath string) (string, error) {
	if strings.TrimSpace(promptPath) == "" {
		return "", errors.New("empty prompt path")
	}
	clean := filepath.Clean(promptPath)
	base := filepath.Clean(s.runsDir)
	if !strings.HasPrefix(clean, base+string(os.PathSeparator)) {
		return "", errors.New("path outside runs directory")
	}
	b, err := os.ReadFile(clean)
	if err != nil {
		return "", err
	}
	return string(b), nil
}

// DecodeJSON helper for gateway route handlers.
func DecodeJSON(data []byte, dst any) error {
	if len(data) == 0 {
		return nil
	}
	if err := json.Unmarshal(data, dst); err != nil {
		return fmt.Errorf("invalid json: %w", err)
	}
	return nil
}
