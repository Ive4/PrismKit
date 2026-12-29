// SPDX-License-Identifier: MIT
package store

import (
	"database/sql"
	"path/filepath"
	"testing"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	_ "modernc.org/sqlite"
)

func TestScanCursorsMigrationAndWALInodePersistence(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "legacy.sqlite")

	// Create a legacy scan_cursors table without wal_mtime_ms / wal_size_bytes / file_inode.
	rawDB, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatalf("open legacy sqlite: %v", err)
	}
	if _, err := rawDB.Exec(`
		CREATE TABLE scan_cursors (
			path TEXT PRIMARY KEY,
			mtime_ms INTEGER NOT NULL,
			size_bytes INTEGER NOT NULL,
			last_offset INTEGER NOT NULL,
			updated_at_ms INTEGER NOT NULL
		);
		INSERT INTO scan_cursors VALUES ('/legacy/a.jsonl', 1000, 250, 240, 1001);
	`); err != nil {
		_ = rawDB.Close()
		t.Fatalf("seed legacy schema: %v", err)
	}
	_ = rawDB.Close()

	st, err := Open(dbPath)
	if err != nil {
		t.Fatalf("Open migrated db failed: %v", err)
	}
	defer func() { _ = st.Close() }()

	legacy, ok, err := st.GetScanCursor("/legacy/a.jsonl")
	if err != nil || !ok || legacy == nil {
		t.Fatalf("expected legacy cursor readable, got cur=%+v ok=%v err=%v", legacy, ok, err)
	}
	if legacy.WalMtimeMs != 0 || legacy.WalSizeBytes != 0 || legacy.FileInode != 0 {
		t.Fatalf("expected migrated default zeros, got %+v", legacy)
	}

	want := ScanCursor{
		Path:         "/new/statev2.sqlite",
		MtimeMs:      2000,
		SizeBytes:    4096,
		LastOffset:   0,
		UpdatedAtMs:  2005,
		WalMtimeMs:   2004,
		WalSizeBytes: 8192,
		FileInode:    987654321,
	}
	if err := st.SaveScanCursors([]ScanCursor{want}); err != nil {
		t.Fatalf("SaveScanCursors failed: %v", err)
	}

	all, err := st.AllScanCursors()
	if err != nil {
		t.Fatalf("AllScanCursors failed: %v", err)
	}
	got, ok := all[want.Path]
	if !ok {
		t.Fatalf("missing saved cursor %s", want.Path)
	}
	if got != want {
		t.Fatalf("cursor mismatch:\n got=%+v\nwant=%+v", got, want)
	}
}

func TestGetSessionSummaryAndAppendSessionTurns(t *testing.T) {
	st := openTestStore(t)

	sess := makeSession("nodeA", protocol.ToolClaude, "c1", "Tail Test", "prismkit", 1000, []protocol.CanonicalTurn{
		{TurnIndex: 1, TimestampMs: 1000, UserText: "initial question", AssistantText: "initial answer"},
	})
	if n, err := st.UpsertSessions([]protocol.CanonicalSession{sess}, ""); err != nil || n != 1 {
		t.Fatalf("UpsertSessions = (%d, %v), want (1, nil)", n, err)
	}

	sum, ok, err := st.GetSessionSummary(sess.GlobalID)
	if err != nil || !ok || sum == nil {
		t.Fatalf("GetSessionSummary failed: ok=%v err=%v", ok, err)
	}
	if sum.LastTurnIndex != 1 {
		t.Fatalf("expected LastTurnIndex=1, got %d", sum.LastTurnIndex)
	}
	if len(sum.Session.Turns) != 0 {
		t.Fatalf("expected GetSessionSummary not to load full turns, got %d", len(sum.Session.Turns))
	}

	err = st.AppendSessionTurns(sess.GlobalID, []protocol.CanonicalTurn{
		{TurnIndex: 2, TimestampMs: 2000, UserText: "请排查增量尾追加机制", AssistantText: "已完成尾追加写入", ToolSummary: []string{"edit scanner.go"}},
	}, SessionUpdateMeta{
		UpdatedAtMs:  2000,
		Models:       []string{"claude-sonnet-4"},
		TouchedFiles: []string{"scanner.go"},
	})
	if err != nil {
		t.Fatalf("AppendSessionTurns failed: %v", err)
	}

	det, found, err := st.SessionDetail(sess.GlobalID)
	if err != nil || !found || det == nil {
		t.Fatalf("SessionDetail after append failed: found=%v err=%v", found, err)
	}
	if det.TurnCount != 2 || len(det.Turns) != 2 || det.UpdatedAtMs != 2000 {
		t.Fatalf("unexpected detail after append: turnCount=%d turns=%d updated=%d", det.TurnCount, len(det.Turns), det.UpdatedAtMs)
	}
	if len(det.Models) != 2 || len(det.TouchedFiles) != 2 {
		t.Fatalf("expected merged models/files, got models=%v files=%v", det.Models, det.TouchedFiles)
	}

	// Verify FTS index was updated with appended turn text.
	res, err := st.QuerySessions(QueryFilter{Query: "尾追加机制"})
	if err != nil {
		t.Fatalf("FTS query after append failed: %v", err)
	}
	if res.TotalMatched != 1 || res.Items[0].Session.GlobalID != sess.GlobalID {
		t.Fatalf("expected FTS hit for appended turn, got %+v", res)
	}
}
