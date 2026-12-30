// SPDX-License-Identifier: MIT
package main

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
	"github.com/lingcore/prismkit/clients/prism-node/internal/skill"
)

func (a *NodeApp) MemoryStatus() memory.StatusSummary {
	return a.hub.MemoryStatus()
}

func (a *NodeApp) MemoryReindex() (*memory.ReindexResult, error) {
	res, err := a.hub.MemoryReindex(false)
	if err != nil {
		return nil, err
	}
	return &res, nil
}

func (a *NodeApp) MemoryContext(project string, maxChars int) (*memory.ContextResponse, error) {
	resp, ok := a.hub.MemoryContext(project, maxChars)
	if !ok {
		return nil, fmt.Errorf("vault not configured")
	}
	return &resp, nil
}

func (a *NodeApp) MemorySearch(filter memory.SearchFilter) (*memory.SearchResponse, error) {
	resp := a.hub.MemorySearch(filter)
	return &resp, nil
}

func (a *NodeApp) MemoryGetNote(relPath string) (*memory.NoteRecord, error) {
	note, ok := a.hub.MemoryGetNote(relPath, 24000)
	if !ok || note == nil {
		return nil, fmt.Errorf("note not found: %s", relPath)
	}
	return note, nil
}

func (a *NodeApp) MemoryGetLinks(relPath string) (*memory.LinksResponse, error) {
	links, ok := a.hub.MemoryGetLinks(relPath)
	if !ok || links == nil {
		return nil, fmt.Errorf("links not found: %s", relPath)
	}
	return links, nil
}

func (a *NodeApp) MemoryListInbox(status string) ([]memory.InboxItem, error) {
	return a.hub.MemoryListInbox(status, 200), nil
}

func (a *NodeApp) MemoryPropose(req memory.ProposeRequest) (*memory.InboxItem, error) {
	it, err := a.hub.MemoryPropose(req)
	if err != nil {
		return nil, err
	}
	return &it, nil
}

func (a *NodeApp) MemoryUpdateInbox(req memory.InboxUpdateRequest) (*memory.InboxItem, error) {
	it, err := a.hub.MemoryUpdateInbox(req)
	if err != nil {
		return nil, err
	}
	return &it, nil
}

func (a *NodeApp) MemoryUpdateInboxStatus(id, status string) error {
	if !a.hub.MemorySetInboxStatus(id, status) {
		return fmt.Errorf("inbox item not found: %s", id)
	}
	return nil
}

func (a *NodeApp) MemoryLint() (*memory.LintReport, error) {
	rep, ok := a.hub.MemoryLint()
	if !ok {
		return nil, fmt.Errorf("vault not configured")
	}
	return &rep, nil
}

func (a *NodeApp) MemoryDiff() (*memory.DiffReport, error) {
	rep, ok := a.hub.MemoryDiff()
	if !ok {
		return nil, fmt.Errorf("vault not configured")
	}
	return &rep, nil
}

func (a *NodeApp) MemoryVerify() (*memory.VerifyReport, error) {
	rep, ok := a.hub.MemoryVerifyVault()
	if !ok {
		return nil, fmt.Errorf("vault not configured")
	}
	return &rep, nil
}

func (a *NodeApp) MemoryCommit(req memory.CommitRequest) (*memory.CommitResponse, error) {
	resp, err := a.hub.MemoryCommitDaily(req)
	if err != nil {
		return nil, err
	}
	return &resp, nil
}

func (a *NodeApp) MemoryDiscardChanges() error {
	_, err := a.hub.MemoryDiscardChanges()
	return err
}

func (a *NodeApp) MemoryListRuns(limit int) ([]memory.RunRecord, error) {
	return a.hub.MemoryRuns(limit), nil
}

func (a *NodeApp) MemoryRecentActivity(limit int) []memory.ActivityItem {
	return a.hub.MemoryRecentActivity(limit)
}

func (a *NodeApp) MemorySessionLinks() map[string]memory.SessionMemoryLink {
	return a.hub.MemorySessionLinks(a.hub.SessionSummaries())
}

func (a *NodeApp) MemoryStartDistill(weekly bool) error {
	return a.hub.MemoryStartDistill(weekly)
}

func (a *NodeApp) MemoryStopDistill() {
	a.hub.MemoryStopDistill()
}

func (a *NodeApp) MemoryDistillSnapshot() memory.DistillSnapshot {
	return a.hub.MemoryDistillSnapshot()
}

func (a *NodeApp) MemoryCopyablePrompt(weekly bool) string {
	return a.hub.MemoryCopyablePrompt(weekly)
}

func (a *NodeApp) MemoryCopyablePromptForTarget(opts memory.DistillStartOptions) (string, error) {
	return a.hub.MemoryCopyablePromptForTarget(opts)
}

func (a *NodeApp) MemorySearchUnified(query string, limit int) (memory.UnifiedSearchResult, error) {
	return a.hub.MemorySearchUnified(query, limit)
}

func (a *NodeApp) MemoryDeleteInboxItem(id string) bool {
	return a.hub.MemoryDeleteInboxItem(id)
}

func (a *NodeApp) MemoryStartDistillWithOptions(opts memory.DistillStartOptions) error {
	return a.hub.MemoryStartDistillWithOptions(opts)
}

func (a *NodeApp) MemoryCalendarMonth(year, month int) (memory.CalendarMonthSummary, error) {
	return a.hub.MemoryCalendarMonth(year, month)
}

func (a *NodeApp) MemoryCalendarDayEntries(dateKey string) ([]memory.CalendarDaySessionItem, error) {
	return a.hub.MemoryCalendarDayEntries(dateKey)
}

func (a *NodeApp) MemoryRecentBacklogDays(days int) ([]memory.CalendarDaySummary, error) {
	return a.hub.MemoryRecentBacklogDays(days)
}

func (a *NodeApp) MemoryWeeklySummaries(weeks int) ([]memory.WeeklySummary, error) {
	return a.hub.MemoryWeeklySummaries(weeks)
}

func (a *NodeApp) MemoryStartBackfill(opts memory.BackfillStartOptions) error {
	return a.hub.MemoryStartBackfill(opts)
}

func (a *NodeApp) MemoryCancelBackfill() {
	a.hub.MemoryCancelBackfill()
}

func (a *NodeApp) MemoryResumeBackfill() error {
	return a.hub.MemoryResumeBackfill()
}

func (a *NodeApp) MemoryClearBackfill() {
	a.hub.MemoryClearBackfill()
}

func (a *NodeApp) MemorySelectBackfillLogDate(key string) {
	a.hub.MemorySelectBackfillLogDate(key)
}

func (a *NodeApp) MemoryBackfillSnapshot() memory.BackfillQueueState {
	return a.hub.MemoryBackfillSnapshot()
}

func (a *NodeApp) MemoryStartFixBrokenLinks(issues []memory.LintIssue) error {
	return a.hub.MemoryStartFixBrokenLinks(issues)
}

func (a *NodeApp) MemoryStartFixGuardrails() error {
	return a.hub.MemoryStartFixGuardrails()
}

func (a *NodeApp) MemoryStartFixLintIssues(category memory.LintFixCategory, issues []memory.LintIssue) error {
	return a.hub.MemoryStartFixLintIssues(category, issues)
}

func (a *NodeApp) MemoryStartFixAllHealthIssues() error {
	return a.hub.MemoryStartFixAllHealthIssues()
}

func (a *NodeApp) MemoryStartFixHealthErrors() error {
	return a.hub.MemoryStartFixHealthErrors()
}

func (a *NodeApp) MemoryRunnerCatalog(force bool) memory.RunnerCatalog {
	ctx, cancel := context.WithTimeout(context.Background(), 18*time.Second)
	defer cancel()
	return a.hub.MemoryRunnerCatalog(ctx, force)
}

func (a *NodeApp) MemoryCachedRunnerCatalog() (memory.RunnerCatalog, bool) {
	return a.hub.MemoryCachedRunnerCatalog()
}

func (a *NodeApp) MemoryActiveThinkingOptions() []memory.ThinkingOption {
	return a.hub.MemoryActiveThinkingOptions()
}

func (a *NodeApp) MemoryTestACP() memory.ACPTestResult {
	ctx, cancel := context.WithTimeout(context.Background(), 18*time.Second)
	defer cancel()
	return a.hub.MemoryTestACP(ctx)
}

func (a *NodeApp) MemoryLastACPTestResult() *memory.ACPTestResult {
	return a.hub.MemoryLastACPTestResult()
}

func convertSkillStatuses(in []skill.DirStatus) []SkillDirStatus {
	out := make([]SkillDirStatus, 0, len(in))
	for _, s := range in {
		out = append(out, SkillDirStatus{
			Dir:       s.Dir,
			Label:     s.Path,
			Installed: s.Installed,
			UpToDate:  s.UpToDate,
		})
	}
	return out
}

func detectCLIPath(name string) string {
	home, _ := os.UserHomeDir()
	if home == "" {
		return ""
	}
	var cands []string
	if runtime.GOOS == "windows" {
		if la := os.Getenv("LOCALAPPDATA"); la != "" {
			cands = append(cands, filepath.Join(la, "PrismNode", "bin", name+".cmd"))
			cands = append(cands, filepath.Join(la, "PrismNode", "bin", name+".exe"))
		}
		cands = append(cands, filepath.Join(home, ".local", "bin", name+".cmd"))
	} else {
		cands = append(cands, filepath.Join(home, ".local", "bin", name))
	}
	for _, c := range cands {
		if _, err := os.Stat(c); err == nil {
			return c
		}
	}
	return ""
}

func (a *NodeApp) MemoryToolStatus() MemoryToolStatus {
	return MemoryToolStatus{
		SessionCLIInstalled: a.hub.IsCLIInstalled(),
		SessionCLIPath:      detectCLIPath("prism-sessions"),
		MemoryCLIInstalled:  a.hub.IsMemoryCLIInstalled(),
		MemoryCLIPath:       detectCLIPath("prism-memory"),
		SessionSkillDirs:    convertSkillStatuses(a.hub.SessionsSkillStatuses()),
		MemorySkillDirs:     convertSkillStatuses(a.hub.MemorySkillStatuses()),
	}
}

func (a *NodeApp) MemoryInstallAllTools() error {
	var firstErr error
	if _, _, err := a.hub.InstallCLIAndSkill(); err != nil && firstErr == nil {
		firstErr = err
	}
	if _, _, err := a.hub.InstallMemoryCLIAndSkill(); err != nil && firstErr == nil {
		firstErr = err
	}
	return firstErr
}

func (a *NodeApp) MemoryWikiSkillStatus() memory.WikiSkillStatus {
	return a.hub.MemoryWikiSkillStatus()
}

func (a *NodeApp) MemorySyncWikiSkill() (*memory.WikiSkillSummary, error) {
	res, err := a.hub.MemorySyncWikiSkill(context.Background())
	if err != nil {
		return nil, err
	}
	return &res, nil
}

func (a *NodeApp) MemoryDiscoverRepoSkills(source string) ([]memory.WikiSkillSummary, error) {
	return a.hub.MemoryDiscoverRepoSkills(context.Background(), source)
}

func (a *NodeApp) MemoryImportCustomWikiSkill(localPath, preferredName string) (*memory.WikiSkillSummary, error) {
	res, err := a.hub.MemoryImportCustomWikiSkill(localPath, preferredName)
	if err != nil {
		return nil, err
	}
	return &res, nil
}

func (a *NodeApp) RestartCoreServices() error {
	ctx := context.Background()
	if err := a.hub.Stop(ctx); err != nil {
		return err
	}
	return a.hub.Start(ctx)
}
