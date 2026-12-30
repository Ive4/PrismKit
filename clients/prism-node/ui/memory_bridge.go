// SPDX-License-Identifier: MIT
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
)

// DetectedVaultInfo describes a discovered local Obsidian/Tolaria vault directory.
type DetectedVaultInfo struct {
	Path        string `json:"path"`
	HasAgentsMD bool   `json:"has_agents_md"`
	HasGit      bool   `json:"has_git"`
	Source      string `json:"source,omitempty"`
}

// SkillDirStatus describes per-directory installation status for an Agent Skill.
type SkillDirStatus struct {
	Dir       string `json:"dir"`
	Label     string `json:"label"`
	Installed bool   `json:"installed"`
	UpToDate  bool   `json:"up_to_date"`
}

// MemoryToolStatus reports install status for memory/session CLIs and Skills.
type MemoryToolStatus struct {
	SessionCLIInstalled bool             `json:"session_cli_installed"`
	SessionCLIPath      string           `json:"session_cli_path"`
	MemoryCLIInstalled  bool             `json:"memory_cli_installed"`
	MemoryCLIPath       string           `json:"memory_cli_path"`
	SessionSkillDirs    []SkillDirStatus `json:"session_skill_dirs"`
	MemorySkillDirs     []SkillDirStatus `json:"memory_skill_dirs"`
}

// MemorySnapshot caches the non-blocking AI Memory state refreshed off the Gio frame loop.
type MemorySnapshot struct {
	Status                 memory.StatusSummary
	Lint                   *memory.LintReport
	Context                *memory.ContextResponse
	Inbox                  []memory.InboxItem
	Notes                  []memory.NoteRecord
	NoteSearchTotal        int
	NoteSearchQuery        string
	NoteSearchLayer        string
	IsSearchingNotes       bool
	Runs                   []memory.RunRecord
	Activity               []memory.ActivityItem
	Distill                memory.DistillSnapshot
	Diff                   *memory.DiffReport
	VerifyReport           *memory.VerifyReport
	SessionLinks           map[string]memory.SessionMemoryLink
	ToolStatus             MemoryToolStatus
	WikiSkill              memory.WikiSkillStatus
	IsSyncingWikiSkill     bool
	DiscoveredSkills       []memory.WikiSkillSummary
	DetectedVaults         []string
	DetectedVaultInfos     []DetectedVaultInfo
	CalendarYear           int
	CalendarMonthNum       int
	CalendarMonth          memory.CalendarMonthSummary
	SelectedCalendarDate   string
	SelectedDayEntries     []memory.CalendarDaySessionItem
	RecentBacklogDays      []memory.CalendarDaySummary
	WeeklySummaries        []memory.WeeklySummary
	SelectedWeekKey        string
	BackfillQueue          memory.BackfillQueueState
	RunnerCatalog          *memory.RunnerCatalog
	IsLoadingRunnerCatalog bool
	ActiveThinkingOptions  []memory.ThinkingOption
	IsTestingACP           bool
	ACPTestResult          *memory.ACPTestResult
}

const memoryPassivePollInterval = 10 * time.Second

type memoryLinksKey struct {
	sessionsVer uint64
	indexedAtMs int64
	totalNotes  int
	inboxCount  int
	vaultPath   string
	vaultExists bool
}

// memoryViewCache coordinates async refreshes off the Gio UI goroutine.
type memoryViewCache struct {
	mu               sync.RWMutex
	snap             MemorySnapshot
	refreshing       bool
	initialized      bool
	lastRefresh      time.Time
	lastCtxProj      string
	lastSessionsVer  uint64
	lastLinksKey     memoryLinksKey
	hasLinksSnapshot bool
	pendingForce     bool
	pendingForceApp  UIController
	pendingForceInv  func()
	pendingForceProj string
	lastNotePath     string
	noteDetail       *memory.NoteRecord
	noteLinks        *memory.LinksResponse
	noteLoading      bool
	distillPoll      bool
	calReqSeq        uint64
	searchReqSeq     uint64
	catalogReqSeq    uint64
}

func (mc *memoryViewCache) ensureCalendarYM() (int, int) {
	now := time.Now().Local()
	y, m := mc.snap.CalendarYear, mc.snap.CalendarMonthNum
	if y <= 0 || m < 1 || m > 12 {
		y, m = now.Year(), int(now.Month())
		mc.snap.CalendarYear = y
		mc.snap.CalendarMonthNum = m
	}
	return y, m
}

func (mc *memoryViewCache) snapshot() MemorySnapshot {
	mc.mu.RLock()
	defer mc.mu.RUnlock()
	return mc.snap
}

func (mc *memoryViewCache) isInitialized() bool {
	mc.mu.RLock()
	defer mc.mu.RUnlock()
	return mc.initialized
}

func (mc *memoryViewCache) isRefreshing() bool {
	mc.mu.RLock()
	defer mc.mu.RUnlock()
	return mc.refreshing
}

func (mc *memoryViewCache) triggerRefresh(app UIController, invalidate func(), ctxProject string, force bool) {
	curSessVer := app.SessionsVersion()
	mc.mu.Lock()
	if mc.refreshing {
		if force {
			mc.pendingForce = true
			mc.pendingForceApp = app
			mc.pendingForceInv = invalidate
			mc.pendingForceProj = ctxProject
		}
		mc.mu.Unlock()
		return
	}
	if !force && mc.initialized && time.Since(mc.lastRefresh) < memoryPassivePollInterval && mc.lastCtxProj == ctxProject && mc.lastSessionsVer == curSessVer {
		mc.mu.Unlock()
		return
	}
	mc.refreshing = true
	prevCtxProj := mc.lastCtxProj
	prevLinksKey := mc.lastLinksKey
	hadLinks := mc.hasLinksSnapshot
	prevSnap := mc.snap
	mc.lastCtxProj = ctxProject
	calYear, calMonth := mc.ensureCalendarYM()
	selDate := mc.snap.SelectedCalendarDate
	searchQ := mc.snap.NoteSearchQuery
	searchL := mc.snap.NoteSearchLayer
	mc.mu.Unlock()

	go func() {
		var (
			nextLinksKey memoryLinksKey
			linksFetched bool
		)
		defer func() {
			var (
				chainForce bool
				chainApp   UIController
				chainInv   func()
				chainProj  string
			)
			mc.mu.Lock()
			mc.refreshing = false
			mc.initialized = true
			mc.lastRefresh = time.Now()
			mc.lastSessionsVer = curSessVer
			if linksFetched {
				mc.lastLinksKey = nextLinksKey
				mc.hasLinksSnapshot = true
			}
			if mc.pendingForce {
				chainForce = true
				chainApp = mc.pendingForceApp
				chainInv = mc.pendingForceInv
				chainProj = mc.pendingForceProj
				mc.pendingForce = false
				mc.pendingForceApp = nil
				mc.pendingForceInv = nil
				mc.pendingForceProj = ""
			}
			mc.mu.Unlock()
			if invalidate != nil {
				invalidate()
			}
			if chainForce && chainApp != nil {
				mc.triggerRefresh(chainApp, chainInv, chainProj, true)
			}
		}()
		st := app.MemoryStatus()
		distill := app.MemoryDistillSnapshot()
		backfill := app.MemoryBackfillSnapshot()
		nextLinksKey = memoryLinksKey{
			sessionsVer: curSessVer,
			indexedAtMs: st.LastIndexedAtMs,
			totalNotes:  st.TotalNotes,
			inboxCount:  st.PendingInboxCount,
			vaultPath:   st.VaultPath,
			vaultExists: st.VaultExists,
		}
		needLinks := force || !hadLinks || nextLinksKey != prevLinksKey
		statusChanged := force || !hadLinks ||
			nextLinksKey != prevLinksKey ||
			prevCtxProj != ctxProject ||
			prevSnap.Status.GitDirtyCount != st.GitDirtyCount ||
			prevSnap.Status.LintIssueCount != st.LintIssueCount ||
			prevSnap.Status.UndistilledSessionCount != st.UndistilledSessionCount ||
			prevSnap.Distill.Running != distill.Running ||
			prevSnap.BackfillQueue.IsRunning != backfill.IsRunning

		lint := prevSnap.Lint
		ctxResp := prevSnap.Context
		inbox := prevSnap.Inbox
		notes := prevSnap.Notes
		noteTotal := prevSnap.NoteSearchTotal
		runs := prevSnap.Runs
		activity := prevSnap.Activity
		diff := prevSnap.Diff
		verifyRep := prevSnap.VerifyReport
		calSummary := prevSnap.CalendarMonth
		dayEntries := prevSnap.SelectedDayEntries
		backlog := prevSnap.RecentBacklogDays
		weeklySums := prevSnap.WeeklySummaries
		if st.VaultExists && statusChanged {
			lint = nil
			ctxResp = nil
			inbox = nil
			notes = nil
			noteTotal = 0
			runs = nil
			activity = nil
			diff = nil
			verifyRep = nil
			calSummary = memory.CalendarMonthSummary{}
			dayEntries = nil
			backlog = nil
			weeklySums = nil
			if r, err := app.MemoryLint(); err == nil {
				lint = r
			}
			if r, err := app.MemoryContext(ctxProject, 6000); err == nil {
				ctxResp = r
			}
			if items, err := app.MemoryListInbox(""); err == nil {
				inbox = items
			}
			filter := memory.SearchFilter{Limit: 2000}
			if strings.TrimSpace(searchQ) != "" {
				filter.Query = strings.TrimSpace(searchQ)
			}
			if searchL != "" && searchL != "all" {
				filter.Layer = searchL
			}
			if res, err := app.MemorySearch(filter); err == nil {
				notes = res.Items
				noteTotal = res.TotalMatched
				if noteTotal == 0 {
					noteTotal = len(notes)
				}
			}
			if r, err := app.MemoryListRuns(20); err == nil {
				runs = r
			}
			activity = app.MemoryRecentActivity(8)
			if st.GitDirtyCount > 0 || distill.Running || distill.HasResult || distill.AwaitingCommitTargetDate != "" || distill.AwaitingCommitTargetWeek != "" {
				if v, err := app.MemoryVerify(); err == nil {
					verifyRep = v
				}
			}
			if st.GitDirtyCount > 0 {
				if d, err := app.MemoryDiff(); err == nil {
					diff = d
					if verifyRep == nil && d.VerifyReport.OK {
						vr := d.VerifyReport
						verifyRep = &vr
					}
				}
			}
			if cm, err := app.MemoryCalendarMonth(calYear, calMonth); err == nil {
				calSummary = cm
			}
			if bl, err := app.MemoryRecentBacklogDays(14); err == nil {
				backlog = bl
			}
			if ws, err := app.MemoryWeeklySummaries(12); err == nil {
				weeklySums = ws
			}
			if selDate != "" {
				if entries, err := app.MemoryCalendarDayEntries(selDate); err == nil {
					dayEntries = entries
				}
			}
		} else if !st.VaultExists {
			lint = nil
			ctxResp = nil
			inbox = nil
			notes = nil
			noteTotal = 0
			runs = nil
			activity = nil
			diff = nil
			verifyRep = nil
			calSummary = memory.CalendarMonthSummary{}
			dayEntries = nil
			backlog = nil
			weeklySums = nil
		}
		links := prevSnap.SessionLinks
		if needLinks {
			links = app.MemorySessionLinks()
			linksFetched = true
		}
		tools := prevSnap.ToolStatus
		wikiSkill := prevSnap.WikiSkill
		vaultInfos := prevSnap.DetectedVaultInfos
		vaults := prevSnap.DetectedVaults
		if statusChanged {
			tools = app.MemoryToolStatus()
			wikiSkill = app.MemoryWikiSkillStatus()
			vaultInfos = detectCandidateVaultInfos()
			vaults = make([]string, 0, len(vaultInfos))
			for _, vi := range vaultInfos {
				vaults = append(vaults, vi.Path)
			}
		}
		var cachedCat *memory.RunnerCatalog
		if cat, ok := app.MemoryCachedRunnerCatalog(); ok {
			c := cat
			cachedCat = &c
		}
		thinkingOpts := app.MemoryActiveThinkingOptions()
		lastACP := app.MemoryLastACPTestResult()

		mc.mu.Lock()
		prev := mc.snap
		finalCat := prev.RunnerCatalog
		if cachedCat != nil {
			finalCat = cachedCat
		}
		finalACP := prev.ACPTestResult
		if lastACP != nil {
			finalACP = lastACP
		}
		// Keep calendar state from concurrent month switches if the user changed it mid-refresh.
		finalYear, finalMonth := prev.CalendarYear, prev.CalendarMonthNum
		finalCal := prev.CalendarMonth
		if finalYear == calYear && finalMonth == calMonth {
			finalCal = calSummary
		}
		finalDayEntries := prev.SelectedDayEntries
		if prev.SelectedCalendarDate == selDate {
			finalDayEntries = dayEntries
		}
		finalNotes, finalTotal := notes, noteTotal
		if prev.IsSearchingNotes || prev.NoteSearchQuery != searchQ || prev.NoteSearchLayer != searchL {
			finalNotes = prev.Notes
			finalTotal = prev.NoteSearchTotal
		}
		mc.snap = MemorySnapshot{
			Status:                 st,
			Lint:                   lint,
			Context:                ctxResp,
			Inbox:                  inbox,
			Notes:                  finalNotes,
			NoteSearchTotal:        finalTotal,
			NoteSearchQuery:        prev.NoteSearchQuery,
			NoteSearchLayer:        prev.NoteSearchLayer,
			IsSearchingNotes:       prev.IsSearchingNotes,
			Runs:                   runs,
			Activity:               activity,
			Distill:                distill,
			Diff:                   diff,
			VerifyReport:           verifyRep,
			SessionLinks:           links,
			ToolStatus:             tools,
			WikiSkill:              wikiSkill,
			IsSyncingWikiSkill:     prev.IsSyncingWikiSkill,
			DiscoveredSkills:       prev.DiscoveredSkills,
			DetectedVaults:         vaults,
			DetectedVaultInfos:     vaultInfos,
			CalendarYear:           finalYear,
			CalendarMonthNum:       finalMonth,
			CalendarMonth:          finalCal,
			SelectedCalendarDate:   prev.SelectedCalendarDate,
			SelectedDayEntries:     finalDayEntries,
			RecentBacklogDays:      backlog,
			WeeklySummaries:        weeklySums,
			SelectedWeekKey:        prev.SelectedWeekKey,
			BackfillQueue:          backfill,
			RunnerCatalog:          finalCat,
			IsLoadingRunnerCatalog: prev.IsLoadingRunnerCatalog,
			ActiveThinkingOptions:  thinkingOpts,
			IsTestingACP:           prev.IsTestingACP,
			ACPTestResult:          finalACP,
		}
		needPoll := (distill.Running || backfill.IsRunning) && !mc.distillPoll
		if needPoll {
			mc.distillPoll = true
		}
		mc.mu.Unlock()
		if needPoll {
			go mc.pollDistillLoop(app, invalidate, ctxProject)
		}
	}()
}

func (mc *memoryViewCache) ensurePolling(app UIController, invalidate func()) {
	mc.mu.Lock()
	if mc.distillPoll {
		mc.mu.Unlock()
		return
	}
	mc.distillPoll = true
	ctxProject := mc.lastCtxProj
	mc.mu.Unlock()
	go mc.pollDistillLoop(app, invalidate, ctxProject)
}

func (mc *memoryViewCache) pollDistillLoop(app UIController, invalidate func(), ctxProject string) {
	defer func() {
		mc.mu.Lock()
		mc.distillPoll = false
		mc.mu.Unlock()
	}()
	ticker := time.NewTicker(500 * time.Millisecond)
	defer ticker.Stop()
	for range ticker.C {
		d := app.MemoryDistillSnapshot()
		bf := app.MemoryBackfillSnapshot()
		mc.mu.Lock()
		mc.snap.Distill = d
		mc.snap.BackfillQueue = bf
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
		if !d.Running && !bf.IsRunning {
			mc.triggerRefresh(app, invalidate, ctxProject, true)
			mc.refreshCalendarAndBacklog(app, invalidate)
			return
		}
	}
}

func (mc *memoryViewCache) refreshCalendarAndBacklog(app UIController, invalidate func()) {
	mc.mu.Lock()
	y, m := mc.ensureCalendarYM()
	selDate := mc.snap.SelectedCalendarDate
	mc.calReqSeq++
	seq := mc.calReqSeq
	mc.mu.Unlock()

	go func() {
		cm, cmErr := app.MemoryCalendarMonth(y, m)
		bl, blErr := app.MemoryRecentBacklogDays(14)
		ws, wsErr := app.MemoryWeeklySummaries(12)
		var entries []memory.CalendarDaySessionItem
		var entriesErr error
		if selDate != "" {
			entries, entriesErr = app.MemoryCalendarDayEntries(selDate)
		}
		mc.mu.Lock()
		if mc.calReqSeq == seq {
			if cmErr == nil {
				mc.snap.CalendarMonth = cm
			}
			if blErr == nil {
				mc.snap.RecentBacklogDays = bl
			}
			if wsErr == nil {
				mc.snap.WeeklySummaries = ws
			}
			if selDate != "" && entriesErr == nil && mc.snap.SelectedCalendarDate == selDate {
				mc.snap.SelectedDayEntries = entries
			}
		}
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
	}()
}

func (mc *memoryViewCache) shiftCalendarMonth(app UIController, invalidate func(), delta int) {
	mc.mu.Lock()
	y, m := mc.ensureCalendarYM()
	t := time.Date(y, time.Month(m)+time.Month(delta), 1, 0, 0, 0, 0, time.Local)
	mc.snap.CalendarYear = t.Year()
	mc.snap.CalendarMonthNum = int(t.Month())
	mc.mu.Unlock()
	if invalidate != nil {
		invalidate()
	}
	mc.refreshCalendarAndBacklog(app, invalidate)
}

func (mc *memoryViewCache) jumpCalendarToToday(app UIController, invalidate func()) {
	now := time.Now().Local()
	todayKey := now.Format("2006-01-02")
	mc.mu.Lock()
	mc.snap.CalendarYear = now.Year()
	mc.snap.CalendarMonthNum = int(now.Month())
	mc.snap.SelectedCalendarDate = todayKey
	mc.mu.Unlock()
	if invalidate != nil {
		invalidate()
	}
	mc.refreshCalendarAndBacklog(app, invalidate)
}

func (mc *memoryViewCache) selectCalendarDateAndMonth(app UIController, invalidate func(), dateKey string) {
	trimmed := strings.TrimSpace(dateKey)
	if trimmed == "" {
		mc.selectCalendarDate(app, invalidate, "")
		return
	}
	monthChanged := false
	if t, err := time.ParseInLocation("2006-01-02", trimmed, time.Local); err == nil {
		mc.mu.Lock()
		curY, curM := mc.ensureCalendarYM()
		if curY != t.Year() || curM != int(t.Month()) {
			mc.snap.CalendarYear = t.Year()
			mc.snap.CalendarMonthNum = int(t.Month())
			monthChanged = true
		}
		mc.snap.SelectedCalendarDate = trimmed
		mc.mu.Unlock()
	}
	if monthChanged {
		if invalidate != nil {
			invalidate()
		}
		mc.refreshCalendarAndBacklog(app, invalidate)
		return
	}
	mc.selectCalendarDate(app, invalidate, trimmed)
}

func (mc *memoryViewCache) selectCalendarDate(app UIController, invalidate func(), dateKey string) {
	trimmed := strings.TrimSpace(dateKey)
	mc.mu.Lock()
	mc.snap.SelectedCalendarDate = trimmed
	if trimmed == "" {
		mc.snap.SelectedDayEntries = nil
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
		return
	}
	mc.mu.Unlock()
	if invalidate != nil {
		invalidate()
	}
	go func(target string) {
		entries, err := app.MemoryCalendarDayEntries(target)
		if err != nil {
			return
		}
		mc.mu.Lock()
		if mc.snap.SelectedCalendarDate == target {
			mc.snap.SelectedDayEntries = entries
		}
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
	}(trimmed)
}

func (mc *memoryViewCache) selectWeekKey(weekKey string) {
	mc.mu.Lock()
	mc.snap.SelectedWeekKey = strings.TrimSpace(weekKey)
	mc.mu.Unlock()
}

func (mc *memoryViewCache) refreshRunnerCatalog(app UIController, invalidate func(), force bool) {
	mc.mu.Lock()
	mc.catalogReqSeq++
	seq := mc.catalogReqSeq
	mc.snap.IsLoadingRunnerCatalog = true
	mc.mu.Unlock()
	if invalidate != nil {
		invalidate()
	}
	go func() {
		cat := app.MemoryRunnerCatalog(force)
		thinking := app.MemoryActiveThinkingOptions()
		mc.mu.Lock()
		if mc.catalogReqSeq == seq {
			c := cat
			mc.snap.RunnerCatalog = &c
			mc.snap.ActiveThinkingOptions = thinking
			mc.snap.IsLoadingRunnerCatalog = false
		}
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
	}()
}

func (mc *memoryViewCache) testACPConnection(app UIController, invalidate func()) {
	mc.mu.Lock()
	if mc.snap.IsTestingACP {
		mc.mu.Unlock()
		return
	}
	mc.snap.IsTestingACP = true
	mc.mu.Unlock()
	if invalidate != nil {
		invalidate()
	}
	go func() {
		res := app.MemoryTestACP()
		mc.mu.Lock()
		r := res
		mc.snap.ACPTestResult = &r
		mc.snap.IsTestingACP = false
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
	}()
}

func (mc *memoryViewCache) searchNotesAsync(app UIController, invalidate func(), query, layer string) {
	q := strings.TrimSpace(query)
	l := strings.TrimSpace(layer)
	if l == "" {
		l = "all"
	}
	mc.mu.Lock()
	mc.searchReqSeq++
	seq := mc.searchReqSeq
	mc.snap.NoteSearchQuery = q
	mc.snap.NoteSearchLayer = l
	mc.snap.IsSearchingNotes = true
	mc.mu.Unlock()
	if invalidate != nil {
		invalidate()
	}
	go func() {
		filter := memory.SearchFilter{
			Query: q,
			Limit: 2000,
		}
		if l != "all" {
			filter.Layer = l
		}
		res, err := app.MemorySearch(filter)
		mc.mu.Lock()
		if mc.searchReqSeq == seq {
			mc.snap.IsSearchingNotes = false
			if err == nil && res != nil {
				mc.snap.Notes = res.Items
				total := res.TotalMatched
				if total == 0 {
					total = len(res.Items)
				}
				mc.snap.NoteSearchTotal = total
			}
		}
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
	}()
}

func (mc *memoryViewCache) startBackfill(app UIController, invalidate func(), opts memory.BackfillStartOptions) {
	go func() {
		if err := app.MemoryStartBackfill(opts); err != nil {
			app.ShowErrorToast("启动批量补齐失败：" + err.Error())
			if invalidate != nil {
				invalidate()
			}
			return
		}
		bf := app.MemoryBackfillSnapshot()
		mc.mu.Lock()
		mc.snap.BackfillQueue = bf
		mc.mu.Unlock()
		mc.ensurePolling(app, invalidate)
		if invalidate != nil {
			invalidate()
		}
	}()
}

func (mc *memoryViewCache) cancelBackfill(app UIController, invalidate func()) {
	go func() {
		app.MemoryCancelBackfill()
		bf := app.MemoryBackfillSnapshot()
		mc.mu.Lock()
		mc.snap.BackfillQueue = bf
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
	}()
}

func (mc *memoryViewCache) resumeBackfill(app UIController, invalidate func()) {
	go func() {
		if err := app.MemoryResumeBackfill(); err != nil {
			app.ShowErrorToast("续跑批量补齐失败：" + err.Error())
			if invalidate != nil {
				invalidate()
			}
			return
		}
		bf := app.MemoryBackfillSnapshot()
		mc.mu.Lock()
		mc.snap.BackfillQueue = bf
		mc.mu.Unlock()
		mc.ensurePolling(app, invalidate)
		if invalidate != nil {
			invalidate()
		}
	}()
}

func (mc *memoryViewCache) clearBackfill(app UIController, invalidate func()) {
	go func() {
		app.MemoryClearBackfill()
		bf := app.MemoryBackfillSnapshot()
		mc.mu.Lock()
		mc.snap.BackfillQueue = bf
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
	}()
}

func (mc *memoryViewCache) selectBackfillLogDate(app UIController, invalidate func(), key string) {
	mc.mu.Lock()
	mc.snap.BackfillQueue.SelectedLogDate = key
	mc.mu.Unlock()
	if invalidate != nil {
		invalidate()
	}
	go func() {
		app.MemorySelectBackfillLogDate(key)
		bf := app.MemoryBackfillSnapshot()
		mc.mu.Lock()
		mc.snap.BackfillQueue = bf
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
	}()
}

func (mc *memoryViewCache) launchDistillTask(app UIController, invalidate func(), errLabel string, fn func() error) {
	go func() {
		if err := fn(); err != nil {
			app.ShowErrorToast(errLabel + "：" + err.Error())
			if invalidate != nil {
				invalidate()
			}
			return
		}
		d := app.MemoryDistillSnapshot()
		mc.updateDistill(d)
		mc.ensurePolling(app, invalidate)
		if invalidate != nil {
			invalidate()
		}
	}()
}

func (mc *memoryViewCache) startDistillWithOptions(app UIController, invalidate func(), opts memory.DistillStartOptions) {
	mc.launchDistillTask(app, invalidate, "启动整理失败", func() error {
		return app.MemoryStartDistillWithOptions(opts)
	})
}

func (mc *memoryViewCache) startFixBrokenLinks(app UIController, invalidate func(), issues []memory.LintIssue) {
	mc.launchDistillTask(app, invalidate, "启动断链修复失败", func() error {
		return app.MemoryStartFixBrokenLinks(issues)
	})
}

func (mc *memoryViewCache) startFixGuardrails(app UIController, invalidate func()) {
	mc.launchDistillTask(app, invalidate, "启动红线修复失败", func() error {
		return app.MemoryStartFixGuardrails()
	})
}

func (mc *memoryViewCache) startFixLintIssues(app UIController, invalidate func(), cat memory.LintFixCategory, issues []memory.LintIssue) {
	mc.launchDistillTask(app, invalidate, "启动体检修复失败", func() error {
		return app.MemoryStartFixLintIssues(cat, issues)
	})
}

func (mc *memoryViewCache) startFixAllHealthIssues(app UIController, invalidate func()) {
	mc.launchDistillTask(app, invalidate, "启动全量体检修复失败", func() error {
		return app.MemoryStartFixAllHealthIssues()
	})
}

func (mc *memoryViewCache) startFixHealthErrors(app UIController, invalidate func()) {
	mc.launchDistillTask(app, invalidate, "启动错误修复失败", func() error {
		return app.MemoryStartFixHealthErrors()
	})
}

func (mc *memoryViewCache) setSyncingWikiSkill(v bool) {
	mc.mu.Lock()
	mc.snap.IsSyncingWikiSkill = v
	mc.mu.Unlock()
}

func (mc *memoryViewCache) loadNote(app UIController, invalidate func(), relPath string, force bool) (*memory.NoteRecord, *memory.LinksResponse, bool) {
	if strings.TrimSpace(relPath) == "" {
		return nil, nil, false
	}
	mc.mu.Lock()
	if !force && mc.lastNotePath == relPath && (mc.noteDetail != nil || mc.noteLoading) {
		n, l, loading := mc.noteDetail, mc.noteLinks, mc.noteLoading
		mc.mu.Unlock()
		return n, l, loading
	}
	mc.lastNotePath = relPath
	mc.noteLoading = true
	mc.noteDetail = nil
	mc.noteLinks = nil
	mc.mu.Unlock()

	go func(target string) {
		n, _ := app.MemoryGetNote(target)
		l, _ := app.MemoryGetLinks(target)
		mc.mu.Lock()
		if mc.lastNotePath == target {
			mc.noteDetail = n
			mc.noteLinks = l
			mc.noteLoading = false
		}
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
	}(relPath)

	return nil, nil, true
}

func (mc *memoryViewCache) refreshDiff(app UIController, invalidate func()) {
	go func() {
		d, dErr := app.MemoryDiff()
		v, vErr := app.MemoryVerify()
		mc.mu.Lock()
		if dErr == nil {
			mc.snap.Diff = d
		}
		if vErr == nil {
			mc.snap.VerifyReport = v
		} else if dErr == nil && d != nil && d.VerifyReport.OK {
			vr := d.VerifyReport
			mc.snap.VerifyReport = &vr
		}
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
	}()
}

func (mc *memoryViewCache) updateDistill(d memory.DistillSnapshot) {
	mc.mu.Lock()
	mc.snap.Distill = d
	mc.mu.Unlock()
}

func (mc *memoryViewCache) setDiscoveredSkills(list []memory.WikiSkillSummary) {
	mc.mu.Lock()
	mc.snap.DiscoveredSkills = list
	mc.mu.Unlock()
}

func (mc *memoryViewCache) setWikiSkillStatus(st memory.WikiSkillStatus) {
	mc.mu.Lock()
	mc.snap.WikiSkill = st
	mc.mu.Unlock()
}

func (mc *memoryViewCache) setWikiSkillError(msg string) {
	mc.mu.Lock()
	mc.snap.WikiSkill.ErrorMessage = msg
	mc.mu.Unlock()
}

func memoryWeekdayLabel(wd int) string {
	return (config.MemoryConfig{}).WeekdayTitle(wd)
}

func memoryScheduleSummary(cfg config.MemoryConfig) string {
	return cfg.ScheduleSummaryText()
}

func memoryScheduleSettingsSubtitle(cfg config.MemoryConfig) string {
	return cfg.ScheduleSettingsSubtitle()
}

func parseClockHHMM(raw string) (hour, minute int, ok bool) {
	s := strings.TrimSpace(strings.ReplaceAll(raw, "：", ":"))
	parts := strings.Split(s, ":")
	if len(parts) != 2 {
		return 0, 0, false
	}
	var h, m int
	if _, err := fmt.Sscanf(strings.TrimSpace(parts[0]), "%d", &h); err != nil || h < 0 || h > 23 {
		return 0, 0, false
	}
	if _, err := fmt.Sscanf(strings.TrimSpace(parts[1]), "%d", &m); err != nil || m < 0 || m > 59 {
		return 0, 0, false
	}
	return h, m, true
}

func stepClockMinutes(hour, minute, delta int) (int, int) {
	total := (hour*60 + minute + delta) % 1440
	if total < 0 {
		total += 1440
	}
	return total / 60, total % 60
}

// MARK: - Formatting helpers

func shortcutModLabel(key string) string {
	if runtime.GOOS == "darwin" {
		return "⌘" + key
	}
	return "Ctrl+" + key
}

func memoryKindLabel(kind string) string {
	switch strings.ToLower(strings.TrimSpace(kind)) {
	case memory.ProposalFact:
		return "事实/偏好"
	case memory.ProposalDecision:
		return "架构决策"
	case memory.ProposalTroubleshooting:
		return "踩坑排障"
	case memory.ProposalIdea:
		return "灵感"
	case memory.ProposalConcept:
		return "概念原理"
	case memory.ProposalEntity:
		return "工具/实体"
	default:
		if kind == "" {
			return "事实/偏好"
		}
		return kind
	}
}

var memoryKindsOrder = []string{
	memory.ProposalFact,
	memory.ProposalDecision,
	memory.ProposalTroubleshooting,
	memory.ProposalIdea,
	memory.ProposalConcept,
	memory.ProposalEntity,
}

func memoryLayerLabel(layer string) string {
	switch strings.ToLower(strings.TrimSpace(layer)) {
	case memory.LayerWiki:
		return "Wiki"
	case memory.LayerMemory:
		return "Memory"
	case memory.LayerLearning:
		return "Learning"
	case memory.LayerRaw:
		return "Raw"
	case memory.LayerTemplates:
		return "Templates"
	default:
		return "Root"
	}
}

func memoryLayerDir(layer string) string {
	switch strings.ToLower(strings.TrimSpace(layer)) {
	case memory.LayerWiki:
		return "10-Wiki"
	case memory.LayerMemory:
		return "20-Memory"
	case memory.LayerLearning:
		return "Learning"
	case memory.LayerRaw:
		return "00-Raw"
	case memory.LayerTemplates:
		return "90-Templates"
	default:
		return ""
	}
}

func memoryLayerGuard(layer string) string {
	switch strings.ToLower(strings.TrimSpace(layer)) {
	case memory.LayerLearning:
		return "受保护"
	case memory.LayerRaw:
		return "只读"
	default:
		return ""
	}
}

func memoryLayerIcon(layer string) vecIcon {
	switch strings.ToLower(strings.TrimSpace(layer)) {
	case memory.LayerWiki:
		return iconBook
	case memory.LayerMemory:
		return iconUser
	case memory.LayerLearning:
		return iconCalendar
	case memory.LayerRaw:
		return iconArchive
	case memory.LayerTemplates:
		return iconDoc
	default:
		return iconNote
	}
}

func memoryRunnerLabel(preset string) string {
	switch strings.ToLower(strings.TrimSpace(preset)) {
	case config.MemoryRunnerClaude:
		return "Claude Code"
	case config.MemoryRunnerCodex:
		return "Codex"
	case config.MemoryRunnerAGY:
		return "Antigravity (agy)"
	case config.MemoryRunnerCustom:
		return "自定义命令"
	default:
		return "Claude Code"
	}
}

func memoryRunnerCommandPreview(cfg config.MemoryConfig) string {
	vault := abbreviateHomePath(cfg.VaultPath)
	if vault == "" {
		vault = "<vault>"
	}
	return cfg.CommandPreview(vault)
}

func abbreviateHomePath(p string) string {
	p = strings.TrimSpace(p)
	if p == "" {
		return ""
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		normP := filepath.ToSlash(p)
		normH := filepath.ToSlash(home)
		if strings.HasPrefix(normP, normH) {
			return "~" + normP[len(normH):]
		}
	}
	return p
}

func formatCharsCompact(n int) string {
	if n >= 1000 {
		return fmt.Sprintf("%.1fk", float64(n)/1000.0)
	}
	return formatIntCompact(n)
}

func formatCommaInt(n int) string {
	s := formatIntCompact(n)
	if len(s) <= 3 {
		return s
	}
	var out []byte
	rem := len(s) % 3
	if rem > 0 {
		out = append(out, s[:rem]...)
		out = append(out, ',')
	}
	for i := rem; i < len(s); i += 3 {
		if i > rem {
			out = append(out, ',')
		}
		out = append(out, s[i:i+3]...)
	}
	return string(out)
}

func formatDurationSec(sec float64) string {
	if sec < 0 {
		sec = 0
	}
	total := int(sec + 0.5)
	m := total / 60
	s := total % 60
	if m > 0 {
		return fmt.Sprintf("%dm%02ds", m, s)
	}
	return fmt.Sprintf("%ds", s)
}

func formatClockDuration(d time.Duration) string {
	if d < 0 {
		d = 0
	}
	total := int(d.Seconds())
	return fmt.Sprintf("%d:%02d", total/60, total%60)
}

func sessionDayLabel(ms int64, now time.Time) string {
	if ms <= 0 {
		return "更早"
	}
	t := time.UnixMilli(ms).Local()
	n := now.Local()
	today := time.Date(n.Year(), n.Month(), n.Day(), 0, 0, 0, 0, n.Location())
	tDay := time.Date(t.Year(), t.Month(), t.Day(), 0, 0, 0, 0, n.Location())
	diffDays := int(today.Sub(tDay).Hours() / 24)
	switch diffDays {
	case 0:
		return "今天"
	case 1:
		return "昨天"
	default:
		if diffDays > 1 && diffDays < 7 {
			weekdays := [...]string{"周日", "周一", "周二", "周三", "周四", "周五", "周六"}
			return fmt.Sprintf("%s %02d-%02d", weekdays[t.Weekday()], t.Month(), t.Day())
		}
		return t.Format("01-02")
	}
}

func formatShortTime(ms int64) string {
	if ms <= 0 {
		return "—"
	}
	return time.UnixMilli(ms).Local().Format("15:04")
}

func formatTodayHeaderDate(now time.Time) string {
	weekdays := [...]string{"周日", "周一", "周二", "周三", "周四", "周五", "周六"}
	n := now.Local()
	return fmt.Sprintf("%d 月 %d 日 %s", n.Month(), n.Day(), weekdays[n.Weekday()])
}

func extractWikiSubfolder(relPath string) string {
	p := filepath.ToSlash(relPath)
	if !strings.HasPrefix(p, "10-Wiki/") {
		return ""
	}
	rest := strings.TrimPrefix(p, "10-Wiki/")
	if idx := strings.IndexByte(rest, '/'); idx > 0 {
		return rest[:idx]
	}
	return ""
}

func countPendingInbox(items []memory.InboxItem) int {
	n := 0
	for _, it := range items {
		if it.Status == memory.InboxPending {
			n++
		}
	}
	return n
}

func countLintErrorsAndWarnings(lint *memory.LintReport) (errs, warns, lowConf int) {
	if lint == nil {
		return 0, 0, 0
	}
	errs = len(lint.BrokenLinks)
	warns = len(lint.UnprocessedRaw) + len(lint.OrphanNotes) + len(lint.UnindexedWiki) + len(lint.MissingFrontmatter)
	lowConf = len(lint.LowConfidence)
	if lint.HotLineCount > lint.HotMaxLines && lint.HotMaxLines > 0 {
		errs++
	}
	return errs, warns, lowConf
}

func parseAllTolariaVaultPaths(data []byte) []string {
	var raw any
	if err := json.Unmarshal(data, &raw); err != nil {
		return nil
	}
	var out []string
	seen := make(map[string]bool)
	add := func(p string) {
		p = strings.TrimSpace(p)
		if p == "" || seen[p] {
			return
		}
		seen[p] = true
		out = append(out, p)
	}
	if active := config.ParseTolariaVaultPath(data); active != "" {
		add(active)
	}
	if obj, ok := raw.(map[string]any); ok {
		if list, ok := obj["vaults"].([]any); ok {
			for _, item := range list {
				if m, ok := item.(map[string]any); ok {
					if p, ok := m["path"].(string); ok {
						add(p)
					}
				} else if s, ok := item.(string); ok {
					add(s)
				}
			}
		}
	}
	if arr, ok := raw.([]any); ok {
		for _, item := range arr {
			if m, ok := item.(map[string]any); ok {
				if p, ok := m["path"].(string); ok {
					add(p)
				}
			} else if s, ok := item.(string); ok {
				add(s)
			}
		}
	}
	return out
}

func inspectVaultInfo(cand, source string) DetectedVaultInfo {
	_, agentsErr := os.Stat(filepath.Join(cand, "AGENTS.md"))
	_, gitErr := os.Stat(filepath.Join(cand, ".git"))
	return DetectedVaultInfo{
		Path:        cand,
		HasAgentsMD: agentsErr == nil,
		HasGit:      gitErr == nil,
		Source:      source,
	}
}

func detectCandidateVaultInfos() []DetectedVaultInfo {
	home, _ := os.UserHomeDir()
	var out []DetectedVaultInfo
	seen := make(map[string]bool)
	add := func(cand, source string) {
		cand = strings.TrimSpace(cand)
		if cand == "" {
			return
		}
		if fi, err := os.Stat(cand); err != nil || !fi.IsDir() {
			return
		}
		if seen[cand] {
			return
		}
		seen[cand] = true
		out = append(out, inspectVaultInfo(cand, source))
	}

	var tolariaFiles []string
	if home != "" {
		tolariaFiles = append(tolariaFiles,
			filepath.Join(home, ".config", "com.tolaria.app", "vaults.json"),
			filepath.Join(home, "AppData", "Roaming", "com.tolaria.app", "vaults.json"),
		)
	}
	if appData := strings.TrimSpace(os.Getenv("APPDATA")); appData != "" {
		tolariaFiles = append(tolariaFiles, filepath.Join(appData, "com.tolaria.app", "vaults.json"))
	}
	for _, tf := range tolariaFiles {
		data, err := os.ReadFile(tf)
		if err != nil {
			continue
		}
		for _, p := range parseAllTolariaVaultPaths(data) {
			add(p, "tolaria")
		}
	}
	if home != "" {
		add(config.DetectDefaultVaultPath(home), "default")
		for _, sub := range []string{"Documents/Ive4-Vualt", "Documents/LLM-Wiki", "Documents/Obsidian", "Notes"} {
			add(filepath.Join(home, sub), "default")
		}
	}
	return out
}

func detectCandidateVaults() []string {
	infos := detectCandidateVaultInfos()
	out := make([]string, 0, len(infos))
	for _, vi := range infos {
		out = append(out, vi.Path)
	}
	return out
}

func escapeAppleScriptString(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	return s
}

func escapePowerShellSingleQuoted(s string) string {
	return strings.ReplaceAll(s, "'", "''")
}

// pickDirectoryDialog opens a native OS folder selection dialog off the UI frame loop.
// Returns (selectedPath, true) when confirmed, or ("", false) when cancelled or unavailable.
func pickDirectoryDialog(title, initialDir string) (string, bool) {
	if strings.TrimSpace(title) == "" {
		title = "选择目录"
	}
	initialDir = strings.TrimSpace(initialDir)
	if initialDir != "" {
		if fi, err := os.Stat(initialDir); err != nil || !fi.IsDir() {
			initialDir = ""
		}
	}
	switch runtime.GOOS {
	case "darwin":
		script := fmt.Sprintf(`POSIX path of (choose folder with prompt "%s"`, escapeAppleScriptString(title))
		if initialDir != "" {
			script += fmt.Sprintf(` default location POSIX file "%s"`, escapeAppleScriptString(initialDir))
		}
		script += ")"
		out, err := exec.Command("osascript", "-e", script).Output()
		if err != nil {
			return "", false
		}
		chosen := strings.TrimSpace(string(out))
		if chosen == "" {
			return "", false
		}
		return filepath.Clean(chosen), true
	case "windows":
		ps := `Add-Type -AssemblyName System.Windows.Forms; $f = New-Object System.Windows.Forms.FolderBrowserDialog; `
		ps += fmt.Sprintf(`$f.Description = '%s'; `, escapePowerShellSingleQuoted(title))
		if initialDir != "" {
			ps += fmt.Sprintf(`$f.SelectedPath = '%s'; `, escapePowerShellSingleQuoted(initialDir))
		}
		ps += `if ($f.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { Write-Output $f.SelectedPath }`
		out, err := exec.Command("powershell", "-NoProfile", "-Sta", "-Command", ps).Output()
		if err != nil {
			return "", false
		}
		chosen := strings.TrimSpace(string(out))
		if chosen == "" {
			return "", false
		}
		return filepath.Clean(chosen), true
	default:
		if _, err := exec.LookPath("zenity"); err == nil {
			args := []string{"--file-selection", "--directory", "--title=" + title}
			if initialDir != "" {
				args = append(args, "--filename="+initialDir+string(os.PathSeparator))
			}
			out, err := exec.Command("zenity", args...).Output()
			if err != nil {
				return "", false
			}
			chosen := strings.TrimSpace(string(out))
			if chosen == "" {
				return "", false
			}
			return filepath.Clean(chosen), true
		}
		if _, err := exec.LookPath("kdialog"); err == nil {
			start := initialDir
			if start == "" {
				start, _ = os.UserHomeDir()
			}
			out, err := exec.Command("kdialog", "--getexistingdirectory", start, "--title", title).Output()
			if err != nil {
				return "", false
			}
			chosen := strings.TrimSpace(string(out))
			if chosen == "" {
				return "", false
			}
			return filepath.Clean(chosen), true
		}
		return "", false
	}
}

func countPendingSessionsByLink(links map[string]memory.SessionMemoryLink) int {
	n := 0
	for _, l := range links {
		if l.Status == memory.DistillPending {
			n++
		}
	}
	return n
}

func openNoteInObsidianOrOS(vaultPath, relPath string) error {
	if strings.TrimSpace(vaultPath) == "" || strings.TrimSpace(relPath) == "" {
		return fmt.Errorf("vault path or note path empty")
	}
	full := filepath.Join(vaultPath, filepath.FromSlash(relPath))
	return openOSPath(full)
}

func stripMarkdownSummary(s string) string {
	s = strings.ReplaceAll(s, "```", "")
	s = strings.ReplaceAll(s, "`", "")
	s = strings.ReplaceAll(s, "**", "")
	s = strings.ReplaceAll(s, "##", "")
	s = strings.ReplaceAll(s, "#", "")
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.TrimSpace(s)
}

func splitLinesDiff(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	raw = strings.ReplaceAll(raw, "\r\n", "\n")
	return strings.Split(raw, "\n")
}
