// SPDX-License-Identifier: MIT
package memory

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

func openTestSessionStore(t *testing.T) *store.Store {
	t.Helper()
	ss, err := store.Open(filepath.Join(t.TempDir(), "sessions.sqlite"))
	if err != nil {
		t.Fatalf("store.Open: %v", err)
	}
	t.Cleanup(func() { _ = ss.Close() })
	return ss
}

func upsertMeaningfulSession(t *testing.T, ss *store.Store, gid, tool, project, title string, updatedAtMs int64) {
	t.Helper()
	body := "Detailed engineering discussion with enough content to exceed the forty character meaningful threshold."
	if _, err := ss.UpsertSessions([]protocol.CanonicalSession{{
		GlobalID:    gid,
		NodeID:      "node-1",
		NodeName:    "MacBook Pro",
		Tool:        tool,
		ProjectName: project,
		Title:       title,
		StartedAtMs: updatedAtMs - 1000,
		UpdatedAtMs: updatedAtMs,
		TurnCount:   1,
		Models:      []string{"claude-sonnet-4"},
		Turns: []protocol.CanonicalTurn{
			{UserText: body, AssistantText: body, TimestampMs: updatedAtMs},
		},
	}}, "node-1"); err != nil {
		t.Fatalf("UpsertSessions(%s): %v", gid, err)
	}
}

func TestDistilledSessionsSchemaMigrationAndTracking(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "memory.sqlite")
	ms, err := OpenStore(dbPath)
	if err != nil {
		t.Fatalf("OpenStore: %v", err)
	}
	defer ms.Close()

	ss := openTestSessionStore(t)
	now := time.Now().Truncate(time.Second)
	oldMs := now.Add(-2 * time.Hour).UnixMilli()
	cursorMs := now.Add(-1 * time.Hour).UnixMilli()
	newMs := now.Add(-10 * time.Minute).UnixMilli()

	upsertMeaningfulSession(t, ss, "node-1:claude:old", "claude", "PrismKit", "Old session", oldMs)
	upsertMeaningfulSession(t, ss, "node-1:codex:new", "codex", "PrismKit", "New session", newMs)

	tracked, err := ms.HasDistilledSessionTracking()
	if err != nil || tracked {
		t.Fatalf("expected HasDistilledSessionTracking=false initially, got %v err=%v", tracked, err)
	}

	ms.SetLastDailyCursorMs(cursorMs)
	if err := ms.EnsureDistilledSessionsMigrated(ss); err != nil {
		t.Fatalf("EnsureDistilledSessionsMigrated: %v", err)
	}
	// Idempotent second call
	if err := ms.EnsureDistilledSessionsMigrated(ss); err != nil {
		t.Fatalf("EnsureDistilledSessionsMigrated second call: %v", err)
	}

	tracked, err = ms.HasDistilledSessionTracking()
	if err != nil || !tracked {
		t.Fatalf("expected HasDistilledSessionTracking=true after migration, got %v err=%v", tracked, err)
	}

	wm, err := ms.DistilledSessionWatermarks()
	if err != nil {
		t.Fatalf("DistilledSessionWatermarks: %v", err)
	}
	if wm["node-1:claude:old"] != oldMs {
		t.Fatalf("expected legacy session watermark %d, got %+v", oldMs, wm)
	}
	if _, exists := wm["node-1:codex:new"]; exists {
		t.Fatalf("did not expect post-cursor session in legacy migration: %+v", wm)
	}

	// Verify run_id = 'legacy-watermark'
	var runID string
	if err := ms.db.QueryRow(`SELECT run_id FROM distilled_sessions WHERE session_global_id = ?;`, "node-1:claude:old").Scan(&runID); err != nil {
		t.Fatalf("query legacy run_id: %v", err)
	}
	if runID != "legacy-watermark" {
		t.Fatalf("expected run_id='legacy-watermark', got %q", runID)
	}

	// RecordDistilledSessions uses MAX(existing, new) semantics
	if err := ms.RecordDistilledSessions([]DistilledSessionSnapshot{
		{GlobalID: "node-1:claude:old", UpdatedAtMs: oldMs - 5000},
		{GlobalID: "node-1:codex:new", UpdatedAtMs: newMs},
	}, "2026-12-29", "daily-2026-12-29"); err != nil {
		t.Fatalf("RecordDistilledSessions: %v", err)
	}
	wm, err = ms.DistilledSessionWatermarks()
	if err != nil {
		t.Fatalf("DistilledSessionWatermarks after record: %v", err)
	}
	if wm["node-1:claude:old"] != oldMs {
		t.Fatalf("expected MAX watermark preserved (%d), got %d", oldMs, wm["node-1:claude:old"])
	}
	if wm["node-1:codex:new"] != newMs {
		t.Fatalf("expected new watermark %d, got %d", newMs, wm["node-1:codex:new"])
	}

	// MarkInboxAppliedIDs across >400 items (chunking verification)
	ids := make([]string, 0, 425)
	for i := 0; i < 425; i++ {
		it, err := ms.Propose(ProposeRequest{
			Kind:    ProposalFact,
			Title:   fmt.Sprintf("Item %d", i),
			Content: "chunk test content",
		})
		if err != nil {
			t.Fatalf("Propose(%d): %v", i, err)
		}
		ids = append(ids, it.ID)
	}
	// Duplicate ID + empty string should be safely ignored
	withDupes := append(append([]string{"", ids[0]}, ids...), ids[1])
	applied, err := ms.MarkInboxAppliedIDs(withDupes)
	if err != nil {
		t.Fatalf("MarkInboxAppliedIDs: %v", err)
	}
	if applied != 425 {
		t.Fatalf("expected 425 applied across chunks, got %d", applied)
	}
	if remaining := ms.PendingInboxCount(); remaining != 0 {
		t.Fatalf("expected 0 pending inbox items, got %d", remaining)
	}

	// UpdateRunRecordCommit patches <dataDir>/runs/<runID>.json while preserving extra keys
	runsDir := filepath.Join(dir, "runs")
	if err := os.MkdirAll(runsDir, 0o700); err != nil {
		t.Fatalf("mkdir runsDir: %v", err)
	}
	runFile := filepath.Join(runsDir, "daily-test.json")
	if err := os.WriteFile(runFile, []byte(`{"id":"daily-test","kind":"daily","extra_field":"keep-me","applied_inbox_count":0}`), 0o600); err != nil {
		t.Fatalf("write runFile: %v", err)
	}
	if err := ms.UpdateRunRecordCommit("daily-test", "abc1234", 7); err != nil {
		t.Fatalf("UpdateRunRecordCommit: %v", err)
	}
	patchedRaw, err := os.ReadFile(runFile)
	if err != nil {
		t.Fatalf("read patched runFile: %v", err)
	}
	var patched map[string]any
	if err := json.Unmarshal(patchedRaw, &patched); err != nil {
		t.Fatalf("unmarshal patched runFile: %v", err)
	}
	if patched["commit_hash"] != "abc1234" || patched["applied_inbox_count"] != float64(7) || patched["extra_field"] != "keep-me" {
		t.Fatalf("unexpected patched run record: %+v", patched)
	}
}

func TestStoreSessionDistillStatesPriority(t *testing.T) {
	vault := t.TempDir()
	writeFile(t, vault, "10-Wiki/Concepts/Note.md", "---\ntype: concept\nsources:\n  - node-1:codex:both\n  - node-1:codex:note-only\n---\n# Note\n\nBody.\n")

	ms, err := OpenStore(filepath.Join(t.TempDir(), "memory.sqlite"))
	if err != nil {
		t.Fatalf("OpenStore: %v", err)
	}
	defer ms.Close()
	if _, err := ms.ReindexVault(vault, true); err != nil {
		t.Fatalf("ReindexVault: %v", err)
	}

	nowMs := time.Now().UnixMilli()
	if _, err := ms.Propose(ProposeRequest{
		Kind:            ProposalDecision,
		Title:           "Pending overrides distilled",
		Content:         "New insight from already-referenced session",
		SessionGlobalID: "node-1:codex:both",
	}); err != nil {
		t.Fatalf("Propose: %v", err)
	}
	if err := ms.RecordDistilledSessions([]DistilledSessionSnapshot{
		{GlobalID: "node-1:codex:tracked", UpdatedAtMs: nowMs},
		{GlobalID: "node-1:codex:updated", UpdatedAtMs: nowMs - 10_000},
	}, "2026-12-29", "daily-1"); err != nil {
		t.Fatalf("RecordDistilledSessions: %v", err)
	}

	states := ms.SessionDistillStates([]protocol.CanonicalSession{
		{GlobalID: "node-1:codex:both", UpdatedAtMs: nowMs},
		{GlobalID: "node-1:codex:note-only", UpdatedAtMs: nowMs},
		{GlobalID: "node-1:codex:tracked", UpdatedAtMs: nowMs},
		{GlobalID: "node-1:codex:updated", UpdatedAtMs: nowMs},
	})
	if states["node-1:codex:both"].Status != DistillProposed {
		t.Fatalf("expected proposed to take priority over distilled, got %+v", states["node-1:codex:both"])
	}
	if states["node-1:codex:note-only"].Status != DistillDistilled {
		t.Fatalf("expected note-only distilled, got %+v", states["node-1:codex:note-only"])
	}
	if states["node-1:codex:tracked"].Status != DistillDistilled {
		t.Fatalf("expected tracked distilled, got %+v", states["node-1:codex:tracked"])
	}
	if states["node-1:codex:updated"].Status != DistillPending {
		t.Fatalf("expected session updated after tracked watermark to be pending, got %+v", states["node-1:codex:updated"])
	}
}

func TestSimilarNoteTitleMatchAndLayerExclusion(t *testing.T) {
	vault := t.TempDir()
	writeFile(t, vault, "00-Raw/clip.md", "---\ntype: raw\n---\n# Raw Tailscale Setup\n\nShould be excluded.\n")
	writeFile(t, vault, "Templates/tpl.md", "---\ntype: template\n---\n# Template Tailscale Setup\n\nShould be excluded.\n")
	writeFile(t, vault, "Learning/guide.md", "---\ntype: learning\n---\n# Tailscale Mesh Networking Guide\n\nIncluded layer.\n")
	writeFile(t, vault, "10-Wiki/Concepts/SQLite-WAL.md", "---\ntype: concept\n---\n# SQLite WAL Mode Concurrency\n\nDetails.\n")

	ms, err := OpenStore(filepath.Join(t.TempDir(), "memory.sqlite"))
	if err != nil {
		t.Fatalf("OpenStore: %v", err)
	}
	defer ms.Close()
	if _, err := ms.ReindexVault(vault, true); err != nil {
		t.Fatalf("ReindexVault: %v", err)
	}

	// Raw/templates must NOT match
	itRaw, err := ms.Propose(ProposeRequest{Kind: ProposalFact, Title: "Raw Tailscale Setup", Content: "check"})
	if err != nil {
		t.Fatalf("Propose raw: %v", err)
	}
	if strings.HasPrefix(itRaw.SimilarNotePath, "00-Raw/") {
		t.Fatalf("expected 00-Raw excluded from similar note match, got %q", itRaw.SimilarNotePath)
	}

	// Direct substring match outside raw/templates (Learning/ IS included)
	itSub, err := ms.Propose(ProposeRequest{Kind: ProposalFact, Title: "Tailscale Mesh Networking", Content: "check"})
	if err != nil {
		t.Fatalf("Propose learning: %v", err)
	}
	if itSub.SimilarNotePath != "Learning/guide.md" {
		t.Fatalf("expected Learning/guide.md match, got %q (%q)", itSub.SimilarNotePath, itSub.SimilarNoteTitle)
	}

	// FTS5 title token overlap match (non-substring order)
	itFTS, err := ms.Propose(ProposeRequest{Kind: ProposalFact, Title: "Concurrency with WAL SQLite", Content: "check"})
	if err != nil {
		t.Fatalf("Propose fts: %v", err)
	}
	if itFTS.SimilarNotePath != "10-Wiki/Concepts/SQLite-WAL.md" {
		t.Fatalf("expected SQLite-WAL.md FTS title match, got %q (%q)", itFTS.SimilarNotePath, itFTS.SimilarNoteTitle)
	}
}

func TestStoreDateAndISOWeekHelpers(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	t1 := time.Date(2026, 12, 29, 23, 30, 0, 0, loc)
	if got := LocalDateKey(t1.UnixMilli(), loc); got != "2026-12-29" {
		t.Fatalf("LocalDateKey = %q, want 2026-12-29", got)
	}
	if got := LocalDateKey(-5, loc); got != "1970-01-01" {
		t.Fatalf("LocalDateKey(-5) = %q, want 1970-01-01", got)
	}

	startMs, endMs, ok := LocalDayBoundsMs("2026-12-29", loc)
	if !ok || endMs-startMs != 86_400_000 {
		t.Fatalf("LocalDayBoundsMs unexpected: start=%d end=%d ok=%v", startMs, endMs, ok)
	}
	if _, _, badOk := LocalDayBoundsMs("2026-02-30", loc); badOk {
		t.Fatal("expected 2026-02-30 to be rejected")
	}

	mStart, mEnd := LocalMonthBoundsMs(2026, 2, loc)
	if (mEnd-mStart)/86_400_000 != 28 {
		t.Fatalf("expected 28 days in Feb 2026, got %d", (mEnd-mStart)/86_400_000)
	}

	wk := ISOWeekKey(t1)
	if wk != "2026-W53" {
		t.Fatalf("expected 2026-12-29 to be ISO week 2026-W53, got %q", wk)
	}
	sDate, eDate, wsMs, weMs, wok := ISOWeekBounds("2026-W53", loc)
	if !wok || sDate != "2026-12-28" || eDate != "2027-01-03" || (weMs-wsMs)/86_400_000 != 7 {
		t.Fatalf("ISOWeekBounds(2026-W53) unexpected: %s..%s (%d..%d) ok=%v", sDate, eDate, wsMs, weMs, wok)
	}
	if _, _, _, _, badWeek := ISOWeekBounds("2025-W53", loc); badWeek {
		t.Fatal("expected 2025-W53 to be rejected (2025 has 52 ISO weeks)")
	}
}

func TestCalendarMonthBacklogEntriesAndWeeklySummaries(t *testing.T) {
	loc := time.Local
	vault := t.TempDir()
	now := time.Now().In(loc)
	today := time.Date(now.Year(), now.Month(), now.Day(), 12, 0, 0, 0, loc)
	d1 := today.AddDate(0, 0, -1) // yesterday: distilled + daily note
	d2 := today.AddDate(0, 0, -2) // -2d: distilled, NO daily note -> missingDaily
	d3 := today.AddDate(0, 0, -3) // -3d: 1 distilled + 1 pending -> partial
	d4 := today.AddDate(0, 0, -4) // -4d: pending only

	d1Key := localDateKeyFromTime(d1, loc)
	d2Key := localDateKeyFromTime(d2, loc)
	d3Key := localDateKeyFromTime(d3, loc)
	d4Key := localDateKeyFromTime(d4, loc)

	writeFile(t, vault, "20-Memory/daily/"+d1Key+".md", "---\ntype: daily\n---\n# "+d1Key+"\n")

	ms, err := OpenStore(filepath.Join(t.TempDir(), "memory.sqlite"))
	if err != nil {
		t.Fatalf("OpenStore: %v", err)
	}
	defer ms.Close()
	ss := openTestSessionStore(t)

	upsertMeaningfulSession(t, ss, "node-1:claude:d1", "claude", "PrismKit", "D1", d1.UnixMilli())
	upsertMeaningfulSession(t, ss, "node-1:claude:d2", "claude", "PrismKit", "D2", d2.UnixMilli())
	upsertMeaningfulSession(t, ss, "node-1:claude:d3a", "claude", "PrismKit", "D3a", d3.UnixMilli()-1000)
	upsertMeaningfulSession(t, ss, "node-1:codex:d3b", "codex", "PrismKit", "D3b", d3.UnixMilli())
	upsertMeaningfulSession(t, ss, "node-1:codex:d4", "codex", "PrismKit", "D4", d4.UnixMilli())

	if err := ms.RecordDistilledSessions([]DistilledSessionSnapshot{
		{GlobalID: "node-1:claude:d1", UpdatedAtMs: d1.UnixMilli()},
		{GlobalID: "node-1:claude:d2", UpdatedAtMs: d2.UnixMilli()},
		{GlobalID: "node-1:claude:d3a", UpdatedAtMs: d3.UnixMilli() - 1000},
	}, d1Key, "daily-seed"); err != nil {
		t.Fatalf("RecordDistilledSessions: %v", err)
	}

	// CountUndistilledSessionsTracked should see exactly 2 undistilled (d3b, d4)
	cnt, err := ms.CountUndistilledSessionsTracked(ss, nil)
	if err != nil || cnt != 2 {
		t.Fatalf("expected 2 undistilled sessions, got %d err=%v", cnt, err)
	}

	// Check calendar month(s) covering each test day
	dayState := func(d time.Time) CalendarDaySummary {
		t.Helper()
		cal, err := ms.BuildCalendarMonth(d.Year(), int(d.Month()), ss, vault, loc)
		if err != nil {
			t.Fatalf("BuildCalendarMonth(%d-%02d): %v", d.Year(), int(d.Month()), err)
		}
		key := localDateKeyFromTime(d, loc)
		for _, ds := range cal.Days {
			if ds.DateKey == key {
				return ds
			}
		}
		t.Fatalf("day %s not found in calendar month", key)
		return CalendarDaySummary{}
	}
	if s := dayState(d1); s.State != DayStateDistilled || !s.HasDailyNote {
		t.Fatalf("expected d1 distilled with daily note, got %+v", s)
	}
	if s := dayState(d2); s.State != DayStateMissingDaily {
		t.Fatalf("expected d2 missingDaily, got %+v", s)
	}
	if s := dayState(d3); s.State != DayStatePartial || s.DistilledSessions != 1 || s.UndistilledSessions != 1 {
		t.Fatalf("expected d3 partial (1/1), got %+v", s)
	}
	if s := dayState(d4); s.State != DayStatePending {
		t.Fatalf("expected d4 pending, got %+v", s)
	}

	// RecentBacklogDays should return d3 and d4 sorted ascending
	backlog, err := ms.RecentBacklogDays(14, ss, vault, loc)
	if err != nil {
		t.Fatalf("RecentBacklogDays: %v", err)
	}
	if len(backlog) != 2 || backlog[0].DateKey != d4Key || backlog[1].DateKey != d3Key {
		t.Fatalf("unexpected backlog days: %+v", backlog)
	}

	// CalendarEntriesForDate returns newest first with distilled flag
	items, err := ms.CalendarEntriesForDate(d3Key, ss, loc)
	if err != nil {
		t.Fatalf("CalendarEntriesForDate: %v", err)
	}
	if len(items) != 2 || items[0].Entry.GlobalID != "node-1:codex:d3b" || items[0].Distilled || !items[1].Distilled {
		t.Fatalf("unexpected day entries for %s: %+v", d3Key, items)
	}

	// BuildWeeklySummaries covers current week & marks ready/completed
	d1Week := ISOWeekKey(d1)
	weeks, err := ms.BuildWeeklySummaries(4, ss, vault, loc)
	if err != nil {
		t.Fatalf("BuildWeeklySummaries: %v", err)
	}
	if len(weeks) != 4 || !weeks[0].IsCurrentWeek {
		t.Fatalf("unexpected weekly summaries header: %+v", weeks)
	}
	foundD1Week := false
	for _, w := range weeks {
		if w.WeekKey == d1Week {
			foundD1Week = true
			if w.State != WeekStateReady || w.DailyNoteCount < 1 {
				t.Fatalf("expected week %s ready with daily note, got %+v", d1Week, w)
			}
		}
	}
	if !foundD1Week {
		t.Fatalf("did not find week %s in summaries", d1Week)
	}
	_ = d2Key
}

func TestBundleDailyAndWeeklyWithOptions(t *testing.T) {
	loc := time.Local
	vault := t.TempDir()
	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = vault
	cfg.DeviceRole = DeviceRolePrimary

	target := time.Now().In(loc).AddDate(0, 0, -2)
	targetKey := localDateKeyFromTime(target, loc)
	targetWeek := ISOWeekKey(target)
	targetNoon := time.Date(target.Year(), target.Month(), target.Day(), 12, 0, 0, 0, loc)
	writeFile(t, vault, "20-Memory/weekly/"+targetWeek+".md", "---\ntype: weekly\n---\n# "+targetWeek+"\n")

	ms, err := OpenStore(filepath.Join(t.TempDir(), "memory.sqlite"))
	if err != nil {
		t.Fatalf("OpenStore: %v", err)
	}
	defer ms.Close()
	ss := openTestSessionStore(t)

	upsertMeaningfulSession(t, ss, "node-1:claude:t1", "claude", "PrismKit", "Target session 1", targetNoon.UnixMilli())
	upsertMeaningfulSession(t, ss, "node-1:claude:t2", "claude", "OtherProj", "Target session 2", targetNoon.UnixMilli()+1000)

	// Mark t1 already distilled
	if err := ms.RecordDistilledSessions([]DistilledSessionSnapshot{
		{GlobalID: "node-1:claude:t1", UpdatedAtMs: targetNoon.UnixMilli()},
	}, targetKey, "daily-prev"); err != nil {
		t.Fatalf("RecordDistilledSessions: %v", err)
	}

	// BuildDailyBundleWithOptions excludes already distilled by default and scopes pending inbox
	if _, err := ms.Propose(ProposeRequest{
		Kind:            ProposalFact,
		Title:           "Linked to target day",
		Content:         "Should appear",
		SessionGlobalID: "node-1:claude:t2",
	}); err != nil {
		t.Fatalf("Propose: %v", err)
	}
	if _, err := ms.Propose(ProposeRequest{
		Kind:            ProposalFact,
		Title:           "Unrelated today proposal",
		Content:         "Should be filtered out",
		SessionGlobalID: "node-1:claude:other-day",
	}); err != nil {
		t.Fatalf("Propose unrelated: %v", err)
	}

	b, err := ms.BuildDailyBundleWithOptions(ss, cfg, DailyBundleOptions{TargetDate: targetKey})
	if err != nil {
		t.Fatalf("BuildDailyBundleWithOptions: %v", err)
	}
	if b.TargetDate != targetKey || b.DailyNoteExists || b.TotalUndistilledForScope != 1 || b.SessionCount != 1 {
		t.Fatalf("unexpected targeted daily bundle: date=%s exists=%v total=%d count=%d", b.TargetDate, b.DailyNoteExists, b.TotalUndistilledForScope, b.SessionCount)
	}
	if len(b.InboxItems) != 1 || b.InboxItems[0].Title != "Linked to target day" {
		t.Fatalf("expected date-scoped pending inbox, got %+v", b.InboxItems)
	}

	// includeAlreadyDistilled = true (missing daily backfill)
	bAll, snaps, err := ms.BuildDailyBundleForDate(vault, cfg, ss, DailyBundleOptions{TargetDate: targetKey, Limit: 1}, true)
	if err != nil {
		t.Fatalf("BuildDailyBundleForDate: %v", err)
	}
	if bAll.TotalUndistilledForScope != 2 || bAll.SessionCount != 1 || len(snaps) != 1 {
		t.Fatalf("expected batch limit 1 of 2, got total=%d count=%d snaps=%d", bAll.TotalUndistilledForScope, bAll.SessionCount, len(snaps))
	}
	if !strings.Contains(bAll.MarkdownBrief, "Missing Daily Note Backfill") || !strings.Contains(bAll.MarkdownBrief, "Batch notice:") {
		t.Fatalf("expected backfill & batch notices in markdown brief:\n%s", bAll.MarkdownBrief)
	}

	// Existing daily note -> incremental merge notice
	writeFile(t, vault, "20-Memory/daily/"+targetKey+".md", "---\ntype: daily\n---\n# existing\n")
	bExists, err := ms.BuildDailyBundleWithOptions(ss, cfg, DailyBundleOptions{TargetDate: targetKey})
	if err != nil {
		t.Fatalf("BuildDailyBundleWithOptions(exists): %v", err)
	}
	if !bExists.DailyNoteExists || !strings.Contains(bExists.MarkdownBrief, "Incremental Merge Notice") {
		t.Fatalf("expected DailyNoteExists=true + merge notice, got exists=%v", bExists.DailyNoteExists)
	}

	// BuildWeeklyBundleWithOptions for target ISO week (daily note exists for targetKey, fallback empty for that day)
	wb, err := ms.BuildWeeklyBundleWithOptions(ss, cfg, WeeklyBundleOptions{TargetWeek: targetWeek})
	if err != nil {
		t.Fatalf("BuildWeeklyBundleWithOptions: %v", err)
	}
	if wb.TargetWeek != targetWeek || !wb.WeeklyNoteExists || !strings.Contains(wb.MarkdownBrief, "Incremental Update Notice") {
		t.Fatalf("unexpected weekly bundle: week=%s exists=%v", wb.TargetWeek, wb.WeeklyNoteExists)
	}
	if len(wb.FallbackSessions) != 0 {
		t.Fatalf("expected 0 fallback sessions when daily note covers day, got %d", len(wb.FallbackSessions))
	}
	// Add a session on another day in the same ISO week without a daily note -> appears in FallbackSessions
	sDate, eDate, wsMs, _, wok := ISOWeekBounds(targetWeek, loc)
	if !wok {
		t.Fatalf("ISOWeekBounds(%s) failed", targetWeek)
	}
	otherDayMs := wsMs + 12*3600_000
	if LocalDateKey(otherDayMs, loc) == targetKey {
		otherDayMs = wsMs + 36*3600_000
	}
	upsertMeaningfulSession(t, ss, "node-1:codex:fallback", "codex", "PrismKit", "Fallback week session", otherDayMs)
	wb2, err := ms.BuildWeeklyBundleWithOptions(ss, cfg, WeeklyBundleOptions{TargetWeek: targetWeek})
	if err != nil {
		t.Fatalf("BuildWeeklyBundleWithOptions(fallback): %v", err)
	}
	if wb2.StartDate != sDate || wb2.EndDate != eDate || len(wb2.FallbackSessions) != 1 || wb2.FallbackSessions[0].GlobalID != "node-1:codex:fallback" {
		t.Fatalf("expected fallback session for uncovered day, got %+v", wb2.FallbackSessions)
	}
}

func TestWorktreeLifecycleAndDeterministicMerge(t *testing.T) {
	vault := t.TempDir()
	initTestGitRepo(t, vault)
	// Seed a multi-line file for 3-way merge & a binary file for RunGitRawData
	writeFile(t, vault, "10-Wiki/shared.md", "line 1\nline 2\nline 3\nline 4\nline 5\n")
	writeFile(t, vault, "10-Wiki/to-delete.md", "remove me\n")
	binContent := []byte{0x00, 0x01, 0x02, 0xff, 0xfe, 'P', 'R', 'I', 'S', 'M'}
	if err := os.WriteFile(filepath.Join(vault, "10-Wiki", "blob.bin"), binContent, 0o644); err != nil {
		t.Fatalf("write blob.bin: %v", err)
	}
	RunGit(vault, []string{"add", "-A"}, 10*time.Second)
	RunGit(vault, []string{"commit", "-m", "seed worktree test"}, 10*time.Second)

	baseFull, err := HeadCommitFullHash(vault)
	if err != nil || len(baseFull) < 40 {
		t.Fatalf("HeadCommitFullHash = %q err=%v", baseFull, err)
	}
	baseShort, err := HeadCommitShortHash(vault)
	if err != nil || !strings.HasPrefix(baseFull, baseShort) {
		t.Fatalf("HeadCommitShortHash = %q err=%v", baseShort, err)
	}
	gotBin, err := RunGitRawData(vault, "show", baseFull+":10-Wiki/blob.bin")
	if err != nil || !bytes.Equal(gotBin, binContent) {
		t.Fatalf("RunGitRawData binary mismatch: len=%d err=%v", len(gotBin), err)
	}

	wtDir := filepath.Join(t.TempDir(), "wt-1")
	if err := CreateDetachedWorktree(vault, baseFull, wtDir); err != nil {
		t.Fatalf("CreateDetachedWorktree: %v", err)
	}
	defer func() { _ = RemoveWorktree(vault, wtDir) }()

	// Edits inside worktree: add, modify shared (bottom), append log.md, edit hot.md, delete, and attempt forbidden 00-Raw edit
	writeFile(t, wtDir, "10-Wiki/new-note.md", "# New Note\n")
	writeFile(t, wtDir, "10-Wiki/shared.md", "line 1\nline 2\nline 3\nline 4\nline 5 from worktree\n")
	writeFile(t, wtDir, "log.md", "- [2026-12-01] init\n- [2026-12-29] from worktree\n")
	writeFile(t, wtDir, "20-Memory/hot.md", "line 1\nline 2\nline 3 from wt\n")
	_ = os.Remove(filepath.Join(wtDir, "10-Wiki", "to-delete.md"))
	writeFile(t, wtDir, "00-Raw/clip.md", "TAMPERED RAW\n")

	// Main vault makes non-overlapping edits on shared.md (top) & appends its own line to log.md
	writeFile(t, vault, "10-Wiki/shared.md", "line 1 from main\nline 2\nline 3\nline 4\nline 5\n")
	writeFile(t, vault, "log.md", "- [2026-12-01] init\n- [2026-12-29] from main\n")

	delta, err := ExtractWorktreeDelta(wtDir, baseFull)
	if err != nil {
		t.Fatalf("ExtractWorktreeDelta: %v", err)
	}
	if delta.IsEmpty() {
		t.Fatal("expected non-empty delta")
	}
	// Verify 00-Raw/ modification was guarded out
	for _, m := range delta.ModifiedFiles {
		if strings.HasPrefix(m.Path, "00-Raw/") {
			t.Fatalf("00-Raw/ edit should have been ignored by ExtractWorktreeDelta: %+v", delta.ModifiedFiles)
		}
	}

	// Merge with allowHotUpdate=false
	res, err := MergeWorktreeDelta(vault, delta, false)
	if err != nil || !res.Merged() {
		t.Fatalf("expected clean merge, got res=%+v err=%v", res, err)
	}
	wantApplied := []string{"10-Wiki/new-note.md", "10-Wiki/shared.md", "10-Wiki/to-delete.md", "log.md"}
	sort.Strings(wantApplied)
	if !reflect.DeepEqual(res.AppliedPaths, wantApplied) {
		t.Fatalf("AppliedPaths = %v, want %v", res.AppliedPaths, wantApplied)
	}
	// hot.md must NOT have been updated
	hotAfter, _ := os.ReadFile(filepath.Join(vault, "20-Memory", "hot.md"))
	if string(hotAfter) != "line 1\nline 2\n" {
		t.Fatalf("hot.md should be gated when allowHotUpdate=false, got %q", string(hotAfter))
	}
	// shared.md 3-way merged cleanly
	sharedAfter, _ := os.ReadFile(filepath.Join(vault, "10-Wiki", "shared.md"))
	if !strings.Contains(string(sharedAfter), "line 1 from main") || !strings.Contains(string(sharedAfter), "line 5 from worktree") {
		t.Fatalf("unexpected 3-way merged shared.md: %q", string(sharedAfter))
	}
	// log.md appended deterministically without losing main entry
	logAfter, _ := os.ReadFile(filepath.Join(vault, "log.md"))
	if !strings.Contains(string(logAfter), "from main") || !strings.Contains(string(logAfter), "from worktree") {
		t.Fatalf("unexpected merged log.md: %q", string(logAfter))
	}
	// 00-Raw/ untouched
	rawAfter, _ := os.ReadFile(filepath.Join(vault, "00-Raw", "clip.md"))
	if string(rawAfter) != "original raw\n" {
		t.Fatalf("00-Raw/clip.md was modified: %q", string(rawAfter))
	}
	// Re-merging log.md delta should be idempotent (no duplicate trailing lines)
	if _, err := MergeWorktreeDelta(vault, delta, false); err != nil {
		t.Fatalf("second merge failed: %v", err)
	}
	logAfter2, _ := os.ReadFile(filepath.Join(vault, "log.md"))
	if string(logAfter2) != string(logAfter) {
		t.Fatalf("expected append-only log.md dedupe on re-merge, got:\n%s", string(logAfter2))
	}

	// Conflict detection + atomic rollback
	writeFile(t, vault, "10-Wiki/shared.md", "line 1 CONFLICT main\nline 2\nline 3\nline 4\nline 5\n")
	conflictDelta := WorktreeDelta{
		BaseCommit: baseFull,
		AddedFiles: []WorktreeFileChange{
			{Path: "10-Wiki/rollback-me.md", Data: []byte("should be removed on rollback\n")},
		},
		ModifiedFiles: []WorktreeFileChange{
			{
				Path:     "10-Wiki/shared.md",
				Data:     []byte("line 1 CONFLICT wt\nline 2\nline 3\nline 4\nline 5\n"),
				BaseData: []byte("line 1\nline 2\nline 3\nline 4\nline 5\n"),
				HasBase:  true,
			},
		},
	}
	cRes, cErr := MergeWorktreeDelta(vault, conflictDelta, true)
	if cErr != nil || !cRes.HasConflict() || !reflect.DeepEqual(cRes.ConflictPaths, []string{"10-Wiki/shared.md"}) {
		t.Fatalf("expected conflict on 10-Wiki/shared.md, got res=%+v err=%v", cRes, cErr)
	}
	if _, err := os.Stat(filepath.Join(vault, "10-Wiki", "rollback-me.md")); !os.IsNotExist(err) {
		t.Fatal("expected newly created file to be rolled back on conflict")
	}
	sharedRolledBack, _ := os.ReadFile(filepath.Join(vault, "10-Wiki", "shared.md"))
	if string(sharedRolledBack) != "line 1 CONFLICT main\nline 2\nline 3\nline 4\nline 5\n" {
		t.Fatalf("expected shared.md restored on rollback, got %q", string(sharedRolledBack))
	}

	if err := RemoveWorktree(vault, wtDir); err != nil {
		t.Fatalf("RemoveWorktree: %v", err)
	}
	if err := PruneStaleWorktrees(vault); err != nil {
		t.Fatalf("PruneStaleWorktrees: %v", err)
	}
}

func TestRecentLogActivityBoldAndID(t *testing.T) {
	vault := t.TempDir()
	writeFile(t, vault, "log.md", `# Log

- **2026-12-28** | **daily**: committed a41c9e2
- [2026-12-29 10:15] **weekly**: synthesized **3 notes**
`)
	act := RecentLogActivity(vault, 10)
	if len(act) != 2 {
		t.Fatalf("expected 2 activity items, got %+v", act)
	}
	if act[0].ID == "" || act[0].Timestamp != "2026-12-29 10:15" || strings.Contains(act[0].Summary, "**") {
		t.Fatalf("unexpected newest activity item: %+v", act[0])
	}
	if act[1].ID == "" || act[1].Timestamp != "2026-12-28" || act[1].CommitHash != "a41c9e2" || strings.Contains(act[1].Summary, "**") {
		t.Fatalf("unexpected older activity item: %+v", act[1])
	}
}

func TestWikiSkillParseFileURLAndDiscover(t *testing.T) {
	repoDir := t.TempDir()
	writeFile(t, repoDir, "skills/my-wiki/SKILL.md", "---\nname: my-wiki\ndescription: Test wiki skill\n---\n# Body\n")
	u := url.URL{Scheme: "file", Path: filepath.ToSlash(repoDir)}
	parsed, err := ParseSkillSource(u.String())
	if err != nil {
		t.Fatalf("ParseSkillSource(file://): %v", err)
	}
	if !parsed.IsLocal || strings.HasPrefix(strings.ToLower(parsed.CloneURL), "file://") {
		t.Fatalf("expected decoded local CloneURL, got %+v", parsed)
	}
	skills, err := DiscoverRepoSkills(context.Background(), u.String())
	if err != nil || len(skills) != 1 || skills[0].Name != "my-wiki" {
		t.Fatalf("DiscoverRepoSkills(file://) failed: skills=%+v err=%v", skills, err)
	}
}

func TestIsRawGuardrailPathCaseInsensitive(t *testing.T) {
	for _, p := range []string{"00-Raw", "00-Raw/a.md", "00-raw", "00-raw/note.md", "00-RAW/sub/item.md", "00-RaW/x.md"} {
		if !isRawGuardrailPath(p) {
			t.Errorf("expected isRawGuardrailPath(%q) = true", p)
		}
	}
	for _, p := range []string{"10-Wiki/00-raw.md", "20-Memory/raw/note.md", "00-RawNotes/a.md"} {
		if isRawGuardrailPath(p) {
			t.Errorf("expected isRawGuardrailPath(%q) = false", p)
		}
	}

	vault := t.TempDir()
	initTestGitRepo(t, vault)
	delta := WorktreeDelta{
		AddedFiles: []WorktreeFileChange{
			{Path: "00-raw/sneaky.md", Data: []byte("blocked\n")},
			{Path: "00-RAW/sneaky2.md", Data: []byte("blocked\n")},
			{Path: "10-Wiki/allowed.md", Data: []byte("ok\n")},
		},
	}
	res, err := MergeWorktreeDelta(vault, delta, false)
	if err != nil {
		t.Fatalf("MergeWorktreeDelta failed: %v", err)
	}
	if !reflect.DeepEqual(res.AppliedPaths, []string{"10-Wiki/allowed.md"}) {
		t.Fatalf("expected only 10-Wiki/allowed.md applied, got %+v", res)
	}
	for _, blocked := range []string{"00-raw/sneaky.md", "00-RAW/sneaky2.md"} {
		if _, err := os.Stat(filepath.Join(vault, filepath.FromSlash(blocked))); !os.IsNotExist(err) {
			t.Fatalf("expected %s to be blocked from worktree merge", blocked)
		}
	}
}

func TestRollbackCreatedVaultFilesPreservesPreExistingUntracked(t *testing.T) {
	vault := t.TempDir()
	initTestGitRepo(t, vault)
	writeFile(t, vault, "10-Wiki/tracked.md", "original\n")
	if out, _, err := CommitChanges(vault, "seed tracked", 50, false); err != nil {
		t.Fatalf("seed commit failed: %s %v", out, err)
	}
	// Pre-existing user untracked file must survive rollback.
	writeFile(t, vault, "user-draft.md", "keep me\n")

	baseFull, err := HeadCommitFullHash(vault)
	if err != nil {
		t.Fatal(err)
	}
	delta := WorktreeDelta{
		BaseCommit: baseFull,
		AddedFiles: []WorktreeFileChange{
			{Path: "10-Wiki/new-failed.md", Data: []byte("remove me\n")},
		},
		ModifiedFiles: []WorktreeFileChange{
			{
				Path:     "10-Wiki/tracked.md",
				Data:     []byte("modified\n"),
				BaseData: []byte("original\n"),
				HasBase:  true,
			},
		},
	}
	res, merr := MergeWorktreeDelta(vault, delta, false)
	if merr != nil || !res.Merged() {
		t.Fatalf("MergeWorktreeDelta failed: res=%+v err=%v", res, merr)
	}
	if !reflect.DeepEqual(res.CreatedPaths, []string{"10-Wiki/new-failed.md"}) {
		t.Fatalf("expected CreatedPaths=[10-Wiki/new-failed.md], got %+v", res.CreatedPaths)
	}

	// Simulate commit failure AFTER git add -A (newly created file is staged 'A ').
	if addRes := RunGit(vault, []string{"add", "-A", "--", "10-Wiki/new-failed.md", "10-Wiki/tracked.md"}, 5*time.Second); addRes.ExitCode != 0 {
		t.Fatalf("git add failed: %s", addRes.Stderr)
	}
	rollbackFailedBatchItem(vault, nil, res.CreatedPaths)

	if _, err := os.Stat(filepath.Join(vault, "10-Wiki/new-failed.md")); !os.IsNotExist(err) {
		t.Fatal("expected newly created file to be deleted on rollback")
	}
	tracked, _ := os.ReadFile(filepath.Join(vault, "10-Wiki/tracked.md"))
	if string(tracked) != "original\n" {
		t.Fatalf("expected tracked.md restored, got %q", string(tracked))
	}
	draft, err := os.ReadFile(filepath.Join(vault, "user-draft.md"))
	if err != nil || string(draft) != "keep me\n" {
		t.Fatalf("expected pre-existing untracked user-draft.md preserved, got %q err=%v", string(draft), err)
	}
}
