// SPDX-License-Identifier: MIT
package memory

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

// Service orchestrates the AI Memory VaultEngine, SQLite Store, AgentRunner, and run history.
type Service struct {
	store        *Store
	sessionStore *store.Store
	runsDir      string
	runner       *AgentRunner

	mu             sync.RWMutex
	cfg            Config
	onChange       func()
	distillRunning bool
	distillKind    string
	distillRunner  string
	distillLog     strings.Builder
	distillExit    int
	distillHasRes  bool
	distillOK      bool
	distillCancel  context.CancelFunc
	lastRun        *RunRecord
	lastSchedKey   string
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
		store:        ms,
		sessionStore: sessionStore,
		runsDir:      runsDir,
		runner:       NewAgentRunner(),
		cfg:          cfg,
		onChange:     onChange,
	}
	if runs := ListRuns(runsDir, 1); len(runs) > 0 {
		r := runs[0]
		svc.lastRun = &r
	}
	return svc, nil
}

// Close closes the underlying memory SQLite store and cancels any running distillation agent.
func (s *Service) Close() error {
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

// SetConfig updates the active MemoryConfig.
func (s *Service) SetConfig(cfg Config) {
	cfg.Normalize()
	s.mu.Lock()
	s.cfg = cfg
	s.mu.Unlock()
	s.notify()
}

// SetSessionStore updates the linked AI sessions store.
func (s *Service) SetSessionStore(ss *store.Store) {
	s.mu.Lock()
	s.sessionStore = ss
	s.mu.Unlock()
}

// SetOnChange registers a callback fired when memory state, inbox, or distillation log changes.
func (s *Service) SetOnChange(fn func()) {
	s.mu.Lock()
	s.onChange = fn
	s.mu.Unlock()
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

// Status returns the current StatusSummary for the Vault, index, inbox, lint, and Git state.
func (s *Service) Status() StatusSummary {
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

// Search searches indexed Vault notes.
func (s *Service) Search(filter SearchFilter) SearchResponse {
	return s.store.SearchNotes(filter)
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

// PrepareDaily constructs a daily distillation bundle.
func (s *Service) PrepareDaily(sinceCursorMs *int64, days *int, limit int) (DailyBundle, bool) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return DailyBundle{}, false
	}
	return s.store.BuildDailyBundle(cfg.VaultPath, cfg, s.sessionStoreRef(), sinceCursorMs, days, limit), true
}

// PrepareWeekly constructs a weekly synthesis bundle.
func (s *Service) PrepareWeekly(days int) (WeeklyBundle, bool) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return WeeklyBundle{}, false
	}
	return s.store.BuildWeeklyBundle(cfg.VaultPath, cfg, days), true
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

// CommitDaily verifies guardrails, commits Vault changes, optionally marks inbox applied and advances cursor.
func (s *Service) CommitDaily(req CommitRequest) (CommitResponse, error) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return CommitResponse{}, errors.New("vault directory not found")
	}
	output, hash, err := CommitChanges(cfg.VaultPath, req.Message, cfg.HotMaxLines, req.Push)
	if err != nil {
		return CommitResponse{OK: false, Error: err.Error()}, err
	}
	applied := 0
	if req.MarkInboxApplied {
		applied = s.store.MarkPendingInboxApplied()
	}
	cursor := req.CursorMs
	if cursor <= 0 {
		cursor = time.Now().UnixMilli()
	}
	if req.Weekly {
		s.store.SetLastWeeklyCursorMs(cursor)
	} else {
		s.store.SetLastDailyCursorMs(cursor)
	}
	// Trigger incremental reindex so UI reflects committed edits right away.
	_, _ = s.store.ReindexVault(cfg.VaultPath, false)
	s.notify()
	return CommitResponse{
		OK:           true,
		Output:       output,
		CommitHash:   hash,
		AppliedInbox: applied,
		CursorMs:     cursor,
	}, nil
}

// DiscardChanges restores tracked modified/deleted files outside 00-Raw/.
func (s *Service) DiscardChanges() (string, error) {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return "", errors.New("vault directory not found")
	}
	msg, err := DiscardTrackedChanges(cfg.VaultPath)
	if err == nil {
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
	cfg := s.Config()
	var active *WikiSkillSummary
	if VaultExists(cfg.VaultPath) {
		active = ResolveActiveWikiSkill(cfg.VaultPath, cfg)
	}
	return BuildCopyablePrompt(weekly, cfg.VaultPath, active)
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
		s.notify()
	}
	return res, err
}

// SessionDistillStates returns the derived distillation link map for the provided sessions.
func (s *Service) SessionDistillStates(sessions []protocol.CanonicalSession) map[string]SessionMemoryLink {
	return s.store.SessionDistillStates(sessions)
}

// DistillSnapshot returns a thread-safe snapshot of the current/last distillation run.
func (s *Service) DistillSnapshot() DistillSnapshot {
	s.mu.RLock()
	defer s.mu.RUnlock()
	var last *RunRecord
	if s.lastRun != nil {
		cp := *s.lastRun
		last = &cp
	}
	return DistillSnapshot{
		Running:   s.distillRunning,
		Kind:      s.distillKind,
		Runner:    s.distillRunner,
		Log:       s.distillLog.String(),
		ExitCode:  s.distillExit,
		HasResult: s.distillHasRes,
		Succeeded: s.distillOK,
		LastRun:   last,
	}
}

// StartDistill launches a background daily or weekly distillation run via the configured AgentRunner.
func (s *Service) StartDistill(weekly bool) error {
	cfg := s.Config()
	if !VaultExists(cfg.VaultPath) {
		return errors.New("vault directory not found")
	}
	s.mu.Lock()
	if s.distillRunning {
		s.mu.Unlock()
		return errors.New("a distillation run is already in progress")
	}
	kind := "daily"
	if weekly {
		kind = "weekly"
	}
	ctx, cancel := context.WithCancel(context.Background())
	s.distillRunning = true
	s.distillKind = kind
	s.distillRunner = cfg.AgentRunnerPreset
	s.distillLog.Reset()
	s.distillExit = 0
	s.distillHasRes = false
	s.distillOK = false
	s.distillCancel = cancel
	s.mu.Unlock()
	s.notify()

	go func() {
		defer cancel()
		var bundleMD string
		if weekly {
			bundleMD = s.store.BuildWeeklyBundle(cfg.VaultPath, cfg, 7).MarkdownBrief
		} else {
			bundleMD = s.store.BuildDailyBundle(cfg.VaultPath, cfg, s.sessionStoreRef(), nil, nil, 50).MarkdownBrief
		}
		rec := s.runner.Run(ctx, cfg, s.runsDir, weekly, cfg.VaultPath, bundleMD, func(chunk string) {
			s.mu.Lock()
			s.distillLog.WriteString(chunk)
			s.mu.Unlock()
			s.notify()
		})

		// Update changed file count and optionally auto-commit when guardrails pass.
		verify := VerifyVault(cfg.VaultPath, cfg.HotMaxLines)
		rec.ChangedFileCount = len(verify.ChangedFiles)
		if rec.Succeeded && cfg.AutoCommitOnPass && verify.Passed && len(verify.ChangedFiles) > 0 {
			label := "daily: distill " + time.Now().Format("2006-01-02")
			if weekly {
				label = "weekly: synthesize " + time.Now().Format("2006-01-02")
			}
			if resp, err := s.CommitDaily(CommitRequest{
				Message:          label,
				Push:             cfg.AutoPushOnCommit,
				MarkInboxApplied: true,
				Weekly:           weekly,
			}); err == nil {
				rec.AppliedInboxCount = resp.AppliedInbox
				rec.CommitHash = resp.CommitHash
			}
		} else if rec.Succeeded {
			_, _ = s.store.ReindexVault(cfg.VaultPath, false)
		}
		_ = SaveRunRecord(s.runsDir, rec)

		s.mu.Lock()
		s.distillRunning = false
		s.distillExit = rec.ExitCode
		s.distillHasRes = true
		s.distillOK = rec.Succeeded
		s.distillCancel = nil
		cp := rec
		s.lastRun = &cp
		s.mu.Unlock()
		s.notify()
	}()
	return nil
}

// StopDistill cancels an active distillation run if one is running.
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

// MaybeRunScheduledDistill checks the clock against scheduled_distill_* settings (primary device only).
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
	lastKey := s.lastSchedKey
	s.mu.RUnlock()
	if running {
		return false
	}
	key := ""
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
	if int(now.Weekday()) == cfg.WeeklyDistillWeekday && nowMin >= weeklyTarget && nowMin <= weeklyEnd {
		key = now.Format("2006-01-02") + ":weekly"
		weekly = true
	} else if nowMin >= dailyTarget && nowMin <= dailyEnd {
		key = now.Format("2006-01-02") + ":daily"
		weekly = false
	}
	if key == "" || key == lastKey {
		return false
	}
	s.mu.Lock()
	s.lastSchedKey = key
	s.mu.Unlock()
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
