// SPDX-License-Identifier: MIT
package hub

import (
	"context"
	"strings"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/skill"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

// UnifiedSearchResult aggregates matches across AI sessions, Wiki/Memory notes, and Staging Inbox.
type UnifiedSearchResult struct {
	Query    string              `json:"query"`
	Sessions []store.QueryItem   `json:"sessions"`
	Notes    []memory.NoteRecord `json:"notes"`
	Inbox    []memory.InboxItem  `json:"inbox"`
}

// Memory returns the hosted AI Memory Service instance.
func (h *Hub) Memory() *memory.Service { return h.memory }

func (h *Hub) scheduleMemoryDistill() {
	h.mu.Lock()
	if h.schedMemCancel != nil {
		h.schedMemCancel()
	}
	ctx, cancel := context.WithCancel(context.Background())
	h.schedMemCancel = cancel
	h.mu.Unlock()

	go func() {
		ticker := time.NewTicker(1 * time.Minute)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case now := <-ticker.C:
				if h.memory != nil {
					h.memory.MaybeRunScheduledDistill(now)
				}
			}
		}
	}()
}

// Convenience AI Memory methods for the desktop UI.

func (h *Hub) MemoryStatus() memory.StatusSummary {
	if h.memory == nil {
		return memory.StatusSummary{}
	}
	return h.memory.Status()
}

func (h *Hub) MemoryReindex(forceFull bool) (memory.ReindexResult, error) {
	return h.memory.Reindex(forceFull)
}

func (h *Hub) MemoryReindexAsync(forceFull bool) {
	if h.memory != nil {
		h.memory.ReindexAsync(forceFull)
	}
}

func (h *Hub) MemoryContext(project string, maxChars int) (memory.ContextResponse, bool) {
	if h.memory == nil {
		return memory.ContextResponse{}, false
	}
	return h.memory.Context(project, maxChars)
}

func (h *Hub) MemorySearch(filter memory.SearchFilter) memory.SearchResponse {
	if h.memory == nil {
		return memory.SearchResponse{OK: true, Query: filter.Query, Items: []memory.NoteRecord{}}
	}
	return h.memory.Search(filter)
}

func (h *Hub) MemoryGetNote(ref string, maxChars int) (*memory.NoteRecord, bool) {
	if h.memory == nil {
		return nil, false
	}
	return h.memory.GetNote(ref, maxChars)
}

func (h *Hub) MemoryGetLinks(ref string) (*memory.LinksResponse, bool) {
	if h.memory == nil {
		return nil, false
	}
	return h.memory.GetLinks(ref)
}

func (h *Hub) MemoryPropose(req memory.ProposeRequest) (memory.InboxItem, error) {
	return h.memory.Propose(req)
}

func (h *Hub) MemoryListInbox(status string, limit int) []memory.InboxItem {
	if h.memory == nil {
		return []memory.InboxItem{}
	}
	return h.memory.ListInbox(status, limit)
}

func (h *Hub) MemoryUpdateInbox(req memory.InboxUpdateRequest) (memory.InboxItem, error) {
	return h.memory.UpdateInboxItem(req)
}

func (h *Hub) MemorySetInboxStatus(id, status string) bool {
	if h.memory == nil {
		return false
	}
	return h.memory.UpdateInboxStatus(id, status)
}

func (h *Hub) MemoryDeleteInbox(id string) bool {
	if h.memory == nil {
		return false
	}
	return h.memory.DeleteInboxItem(id)
}

func (h *Hub) MemoryDeleteInboxItem(id string) bool {
	return h.MemoryDeleteInbox(id)
}

func (h *Hub) MemoryMarkPendingInboxApplied() int {
	if h.memory == nil {
		return 0
	}
	return h.memory.MarkPendingInboxApplied()
}

func (h *Hub) MemoryLint() (memory.LintReport, bool) {
	if h.memory == nil {
		return memory.LintReport{}, false
	}
	return h.memory.Lint()
}

func (h *Hub) MemoryPrepareDaily(sinceCursorMs *int64, days *int, limit int) (memory.DailyBundle, bool) {
	if h.memory == nil {
		return memory.DailyBundle{}, false
	}
	return h.memory.PrepareDaily(sinceCursorMs, days, limit)
}

func (h *Hub) MemoryPrepareDailyWithDate(opts memory.DailyBundleOptions) (memory.DailyBundle, error) {
	if h.memory == nil {
		return memory.DailyBundle{}, nil
	}
	return h.memory.PrepareDailyWithOptions(opts)
}

func (h *Hub) MemoryPrepareWeekly(days int) (memory.WeeklyBundle, bool) {
	if h.memory == nil {
		return memory.WeeklyBundle{}, false
	}
	return h.memory.PrepareWeekly(days)
}

func (h *Hub) MemoryPrepareWeeklyWithWeek(opts memory.WeeklyBundleOptions) (memory.WeeklyBundle, error) {
	if h.memory == nil {
		return memory.WeeklyBundle{}, nil
	}
	return h.memory.PrepareWeeklyWithOptions(opts)
}

func (h *Hub) MemoryVerifyVault() (memory.VerifyReport, bool) {
	if h.memory == nil {
		return memory.VerifyReport{}, false
	}
	return h.memory.Verify()
}

func (h *Hub) MemoryDiff() (memory.DiffReport, bool) {
	if h.memory == nil {
		return memory.DiffReport{}, false
	}
	return h.memory.Diff()
}

func (h *Hub) MemoryCommitDaily(req memory.CommitRequest) (memory.CommitResponse, error) {
	return h.memory.CommitDaily(req)
}

func (h *Hub) MemoryDiscardChanges() (string, error) {
	return h.memory.DiscardChanges()
}

func (h *Hub) MemoryStartDistill(weekly bool) error {
	return h.memory.StartDistill(weekly)
}

func (h *Hub) MemoryStartDistillWithOptions(opts memory.DistillStartOptions) error {
	return h.memory.StartDistillWithOptions(opts)
}

func (h *Hub) MemoryStopDistill() {
	if h.memory != nil {
		h.memory.StopDistill()
	}
}

func (h *Hub) MemoryDistillSnapshot() memory.DistillSnapshot {
	if h.memory == nil {
		return memory.DistillSnapshot{}
	}
	return h.memory.DistillSnapshot()
}

func (h *Hub) MemoryRuns(limit int) []memory.RunRecord {
	if h.memory == nil {
		return []memory.RunRecord{}
	}
	return h.memory.Runs(limit)
}

func (h *Hub) MemoryReadPromptFile(path string) (string, error) {
	if h.memory == nil {
		return "", nil
	}
	return h.memory.ReadPromptFile(path)
}

func (h *Hub) MemoryRecentActivity(limit int) []memory.ActivityItem {
	if h.memory == nil {
		return []memory.ActivityItem{}
	}
	return h.memory.RecentActivity(limit)
}

func (h *Hub) MemoryCopyablePrompt(weekly bool) string {
	if h.memory == nil {
		return ""
	}
	return h.memory.CopyablePrompt(weekly)
}

func (h *Hub) MemoryCopyablePromptForTarget(opts memory.DistillStartOptions) (string, error) {
	if h.memory == nil {
		return "", nil
	}
	return h.memory.CopyablePromptForTarget(opts)
}

// Calendar & Weekly Coverage

func (h *Hub) MemoryCalendarMonth(year, month int) (memory.CalendarMonthSummary, error) {
	if h.memory == nil {
		return memory.CalendarMonthSummary{}, nil
	}
	return h.memory.CalendarMonth(year, month)
}

func (h *Hub) MemoryRecentBacklogDays(days int) ([]memory.CalendarDaySummary, error) {
	if h.memory == nil {
		return []memory.CalendarDaySummary{}, nil
	}
	return h.memory.RecentBacklogDays(days)
}

func (h *Hub) MemoryCalendarDayEntries(dateKey string) ([]memory.CalendarDaySessionItem, error) {
	if h.memory == nil {
		return []memory.CalendarDaySessionItem{}, nil
	}
	return h.memory.CalendarEntriesForDate(dateKey)
}

func (h *Hub) MemoryWeeklySummaries(weeks int) ([]memory.WeeklySummary, error) {
	if h.memory == nil {
		return []memory.WeeklySummary{}, nil
	}
	return h.memory.WeeklySummaries(weeks)
}

// Batch Backfill Queue

func (h *Hub) MemoryStartBackfill(opts memory.BackfillStartOptions) error {
	return h.memory.StartBatchBackfill(opts)
}

func (h *Hub) MemoryCancelBackfill() {
	if h.memory != nil {
		h.memory.CancelBatchBackfill()
	}
}

func (h *Hub) MemoryResumeBackfill() error {
	return h.memory.ResumeBatchBackfillFromFailure()
}

func (h *Hub) MemoryClearBackfill() {
	if h.memory != nil {
		h.memory.ClearBackfillQueueStatus()
	}
}

func (h *Hub) MemorySelectBackfillLogDate(key string) {
	if h.memory != nil {
		h.memory.SelectBackfillLogDate(key)
	}
}

func (h *Hub) MemoryBackfillSnapshot() memory.BackfillQueueState {
	if h.memory == nil {
		return memory.BackfillQueueState{}
	}
	return h.memory.BackfillSnapshot()
}

// Health AI Fix Workflows

func (h *Hub) MemoryStartFixBrokenLinks(issues []memory.LintIssue) error {
	return h.memory.StartFixBrokenLinks(issues)
}

func (h *Hub) MemoryStartFixGuardrails() error {
	return h.memory.StartFixGuardrails()
}

func (h *Hub) MemoryStartFixLintIssues(category memory.LintFixCategory, issues []memory.LintIssue) error {
	return h.memory.StartFixLintIssues(category, issues)
}

func (h *Hub) MemoryStartFixAllHealthIssues() error {
	return h.memory.StartFixAllHealthIssues()
}

func (h *Hub) MemoryStartFixHealthErrors() error {
	return h.memory.StartFixHealthErrors()
}

// Runner Model Discovery & ACP Connectivity

func (h *Hub) MemoryRunnerCatalog(ctx context.Context, force bool) memory.RunnerCatalog {
	if h.memory == nil {
		return memory.RunnerCatalog{}
	}
	return h.memory.RunnerCatalog(ctx, force)
}

func (h *Hub) MemoryCachedRunnerCatalog() (memory.RunnerCatalog, bool) {
	if h.memory == nil {
		return memory.RunnerCatalog{}, false
	}
	return h.memory.CachedRunnerCatalog()
}

func (h *Hub) MemoryActiveThinkingOptions() []memory.ThinkingOption {
	if h.memory == nil {
		return []memory.ThinkingOption{}
	}
	return h.memory.ActiveThinkingOptions()
}

func (h *Hub) MemoryTestACP(ctx context.Context) memory.ACPTestResult {
	if h.memory == nil {
		return memory.ACPTestResult{OK: false, Error: "memory service unavailable"}
	}
	return h.memory.TestACPConnection(ctx)
}

func (h *Hub) MemoryLastACPTestResult() *memory.ACPTestResult {
	if h.memory == nil {
		return nil
	}
	return h.memory.LastACPTestResult()
}

// MemorySearchUnified delegates to memory.Service.SearchUnified.
func (h *Hub) MemorySearchUnified(query string, limit int) (memory.UnifiedSearchResult, error) {
	if h.memory == nil {
		return memory.UnifiedSearchResult{
			Sessions:   []protocol.CanonicalSession{},
			Notes:      []memory.NoteRecord{},
			InboxItems: []memory.InboxItem{},
		}, nil
	}
	return h.memory.SearchUnified(query, limit)
}

func (h *Hub) MemorySessionLinks(sessions []protocol.CanonicalSession) map[string]memory.SessionMemoryLink {
	if h.memory == nil {
		return map[string]memory.SessionMemoryLink{}
	}
	return h.memory.SessionDistillStates(sessions)
}

// SearchUnified searches sessions, memory notes, and inbox items in one call for the Command Palette.
func (h *Hub) SearchUnified(ctx context.Context, query string, limit int) UnifiedSearchResult {
	if limit <= 0 {
		limit = 8
	}
	res := UnifiedSearchResult{
		Query:    query,
		Sessions: []store.QueryItem{},
		Notes:    []memory.NoteRecord{},
		Inbox:    []memory.InboxItem{},
	}
	if sr, err := h.QuerySessions(ctx, store.QueryFilter{Query: query, Limit: limit}); err == nil && sr.Items != nil {
		res.Sessions = sr.Items
	}
	if h.memory != nil {
		nr := h.memory.Search(memory.SearchFilter{Query: query, Limit: limit})
		if nr.Items != nil {
			res.Notes = nr.Items
		}
		allInbox := h.memory.ListInbox("all", 200)
		qLow := strings.ToLower(strings.TrimSpace(query))
		for _, it := range allInbox {
			if qLow == "" ||
				strings.Contains(strings.ToLower(it.Title), qLow) ||
				strings.Contains(strings.ToLower(it.Content), qLow) ||
				strings.Contains(strings.ToLower(it.Project), qLow) {
				res.Inbox = append(res.Inbox, it)
				if len(res.Inbox) >= limit {
					break
				}
			}
		}
	}
	return res
}

// Memory CLI & project-scoped Wiki Skill management.

func (h *Hub) IsMemoryCLIInstalled() bool {
	return skill.IsMemoryCLIInstalled(h.homeDir, h.localAppData)
}

func (h *Hub) IsMemorySkillInstalled() bool {
	if h.memory == nil {
		return false
	}
	return h.memory.WikiSkillStatus().Installed
}

func (h *Hub) InstallMemoryCLI() ([]string, error) {
	paths, err := skill.InstallMemoryCLI("", h.homeDir, h.localAppData)
	h.notify()
	return paths, err
}

func (h *Hub) InstallMemorySkill() ([]string, error) {
	if h.memory == nil {
		return nil, nil
	}
	res, err := h.memory.SyncWikiSkill(context.Background())
	if err != nil {
		return nil, err
	}
	h.notify()
	return []string{res.AbsolutePath}, nil
}

func (h *Hub) InstallMemoryCLIAndSkill() ([]string, []string, error) {
	cliPaths, err := skill.InstallMemoryCLI("", h.homeDir, h.localAppData)
	h.notify()
	return cliPaths, nil, err
}

// SessionsSkillStatuses returns per-directory install/freshness status for ai-session-digest.
func (h *Hub) SessionsSkillStatuses() []skill.DirStatus {
	return skill.SessionsSkillStatuses(h.homeDir)
}

// MemorySkillStatuses returns empty slice (Wiki Skills are now project-scoped inside the Vault).
func (h *Hub) MemorySkillStatuses() []skill.DirStatus {
	return []skill.DirStatus{}
}

// MemoryWikiSkillStatus returns the active project-scoped Wiki Skill status for the configured Vault.
func (h *Hub) MemoryWikiSkillStatus() memory.WikiSkillStatus {
	if h.memory == nil {
		return memory.WikiSkillStatus{VaultSkills: []memory.WikiSkillSummary{}}
	}
	return h.memory.WikiSkillStatus()
}

// MemorySyncWikiSkill clones the configured repo and installs the selected Wiki Skill into <vault>/.agents/skills/.
func (h *Hub) MemorySyncWikiSkill(ctx context.Context) (memory.WikiSkillSummary, error) {
	res, err := h.memory.SyncWikiSkill(ctx)
	if err == nil {
		h.notify()
	}
	return res, err
}

// MemoryDiscoverRepoSkills scans a source repository for SKILL.md entries.
func (h *Hub) MemoryDiscoverRepoSkills(ctx context.Context, source string) ([]memory.WikiSkillSummary, error) {
	return h.memory.DiscoverRepoSkills(ctx, source)
}

// MemoryImportCustomWikiSkill imports a local SKILL.md or skill folder into <vault>/.agents/skills/.
func (h *Hub) MemoryImportCustomWikiSkill(localPath, preferredName string) (memory.WikiSkillSummary, error) {
	res, err := h.memory.ImportCustomWikiSkill(localPath, preferredName)
	if err == nil {
		h.notify()
	}
	return res, err
}
