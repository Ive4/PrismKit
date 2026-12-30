// SPDX-License-Identifier: MIT
package store

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	_ "modernc.org/sqlite"
)

// QueryFilter controls full-text and structured filtering on Store.QuerySessions.
type QueryFilter struct {
	Query        string
	NodeID       string
	Tools        []string
	Project      string
	SinceMs      int64
	Limit        int
	Offset       int
	IncludeTurns bool
}

// QueryItem pairs a matched session with a search-context snippet.
type QueryItem struct {
	Session protocol.CanonicalSession `json:"session"`
	Snippet string                    `json:"snippet"`
}

// QueryResult is returned by Store.QuerySessions.
type QueryResult struct {
	TotalMatched int         `json:"total_matched"`
	Items        []QueryItem `json:"items"`
}

// ScanCursor tracks incremental local file scanning state in scan_cursors.
type ScanCursor struct {
	Path         string `json:"path"`
	MtimeMs      int64  `json:"mtime_ms"`
	SizeBytes    int64  `json:"size_bytes"`
	LastOffset   int64  `json:"last_offset"`
	UpdatedAtMs  int64  `json:"updated_at_ms"`
	WalMtimeMs   int64  `json:"wal_mtime_ms"`
	WalSizeBytes int64  `json:"wal_size_bytes"`
	FileInode    uint64 `json:"file_inode"`
}

// SessionSummary holds lightweight session metadata and LastTurnIndex without loading full turns.
type SessionSummary struct {
	Session       protocol.CanonicalSession `json:"session"`
	LastTurnIndex int                       `json:"last_turn_index"`
}

// SessionUpdateMeta carries metadata updates applied atomically during AppendSessionTurns.
type SessionUpdateMeta struct {
	UpdatedAtMs  int64
	Models       []string
	TouchedFiles []string
	Title        string
	GitBranch    string
	ProjectPath  string
	ProjectName  string
}

// NodeCursor tracks remote peer incremental sync progress in node_cursors.
type NodeCursor struct {
	NodeID             string `json:"node_id"`
	LastCursorMs       int64  `json:"last_cursor_ms"`
	LastSyncedAtMs     int64  `json:"last_synced_at_ms"`
	CachedSessionCount int    `json:"cached_session_count"`
}

// CalendarEntry is a lightweight session summary used for AI Memory calendar coverage and backfill.
type CalendarEntry struct {
	GlobalID    string `json:"global_id"`
	NodeID      string `json:"node_id"`
	NodeName    string `json:"node_name"`
	Tool        string `json:"tool"`
	ProjectName string `json:"project_name"`
	Title       string `json:"title"`
	StartedAtMs int64  `json:"started_at_ms"`
	UpdatedAtMs int64  `json:"updated_at_ms"`
	TurnCount   int    `json:"turn_count"`
	TurnRows    int    `json:"turn_rows"`
	TotalChars  int    `json:"total_chars"`
}

// IsMeaningful mirrors Swift AISessionCalendarEntry.isMeaningful.
func (e CalendarEntry) IsMeaningful() bool {
	effectiveTurns := e.TurnCount
	if e.TurnRows > effectiveTurns {
		effectiveTurns = e.TurnRows
	}
	if effectiveTurns < 1 {
		return false
	}
	if e.TurnRows > 0 && e.TotalChars < 40 {
		return false
	}
	return true
}

// Store is a pure-Go persistent SQLite (WAL + FTS5 + CJK bigram) session store.
type Store struct {
	mu             sync.Mutex
	db             *sql.DB
	dbPath         string
	nowFunc        func() int64
	lastSyncedAtMs int64
}

// Open opens or creates the SQLite database at dbPath, configures WAL + foreign_keys,
// and ensures the PrismKit AI Sessions Hub schema exists.
func Open(dbPath string) (*Store, error) {
	if strings.TrimSpace(dbPath) == "" {
		return nil, errors.New("empty dbPath")
	}
	if dbPath != ":memory:" && !strings.HasPrefix(dbPath, "file:") {
		if err := os.MkdirAll(filepath.Dir(dbPath), 0o700); err != nil {
			return nil, fmt.Errorf("create store directory: %w", err)
		}
	}

	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		return nil, fmt.Errorf("open sqlite: %w", err)
	}
	// Single connection guarantees connection-scoped PRAGMAs (foreign_keys, busy_timeout)
	// stay active for every statement and avoids SQLITE_BUSY under concurrent goroutines.
	db.SetMaxOpenConns(1)
	db.SetMaxIdleConns(1)

	s := &Store{
		db:      db,
		dbPath:  dbPath,
		nowFunc: func() int64 { return time.Now().UnixMilli() },
	}
	if err := s.initSchema(); err != nil {
		_ = db.Close()
		return nil, err
	}
	return s, nil
}

// Close closes the underlying SQLite database.
func (s *Store) Close() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil
	}
	err := s.db.Close()
	s.db = nil
	return err
}

// SetNowFunc overrides the wall clock (milliseconds) used for synced_at_ms (primarily for tests).
func (s *Store) SetNowFunc(fn func() int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if fn == nil {
		s.nowFunc = func() int64 { return time.Now().UnixMilli() }
	} else {
		s.nowFunc = fn
	}
}

func (s *Store) initSchema() error {
	const schemaSQL = `
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;
PRAGMA busy_timeout = 5000;

CREATE TABLE IF NOT EXISTS sessions (
	global_id TEXT PRIMARY KEY,
	raw_session_id TEXT NOT NULL,
	node_id TEXT NOT NULL,
	node_name TEXT NOT NULL,
	platform TEXT NOT NULL,
	tool TEXT NOT NULL,
	via_orchestrator TEXT,
	project_path TEXT NOT NULL,
	project_name TEXT NOT NULL,
	git_branch TEXT NOT NULL,
	title TEXT NOT NULL,
	models_json TEXT NOT NULL,
	touched_files_json TEXT NOT NULL,
	started_at_ms INTEGER NOT NULL,
	updated_at_ms INTEGER NOT NULL,
	turn_count INTEGER NOT NULL,
	synced_at_ms INTEGER NOT NULL DEFAULT 0,
	origin_via_node_id TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS session_turns (
	global_id TEXT NOT NULL,
	turn_index INTEGER NOT NULL,
	timestamp_ms INTEGER NOT NULL,
	user_text TEXT NOT NULL,
	assistant_text TEXT NOT NULL,
	tool_summary_json TEXT NOT NULL,
	PRIMARY KEY (global_id, turn_index),
	FOREIGN KEY (global_id) REFERENCES sessions(global_id) ON DELETE CASCADE
);

CREATE VIRTUAL TABLE IF NOT EXISTS sessions_fts USING fts5(
	global_id UNINDEXED,
	title,
	project_name,
	content,
	tokenize='unicode61'
);

CREATE TABLE IF NOT EXISTS scan_cursors (
	path TEXT PRIMARY KEY,
	mtime_ms INTEGER NOT NULL,
	size_bytes INTEGER NOT NULL,
	last_offset INTEGER NOT NULL,
	updated_at_ms INTEGER NOT NULL,
	wal_mtime_ms INTEGER NOT NULL DEFAULT 0,
	wal_size_bytes INTEGER NOT NULL DEFAULT 0,
	file_inode INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS node_cursors (
	node_id TEXT PRIMARY KEY,
	last_cursor_ms INTEGER NOT NULL,
	last_synced_at_ms INTEGER NOT NULL,
	cached_session_count INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS store_meta (
	key TEXT PRIMARY KEY,
	value TEXT NOT NULL
);
`
	if _, err := s.db.Exec(schemaSQL); err != nil {
		return fmt.Errorf("init schema: %w", err)
	}

	// Backward-compatible migration if opening an existing Mac hub.sqlite without relay columns.
	cols, err := s.tableColumns("sessions")
	if err != nil {
		return err
	}
	if !cols["synced_at_ms"] {
		if _, err := s.db.Exec(`ALTER TABLE sessions ADD COLUMN synced_at_ms INTEGER NOT NULL DEFAULT 0;`); err != nil {
			return fmt.Errorf("migrate synced_at_ms: %w", err)
		}
		if _, err := s.db.Exec(`UPDATE sessions SET synced_at_ms = updated_at_ms WHERE synced_at_ms = 0;`); err != nil {
			return fmt.Errorf("backfill synced_at_ms: %w", err)
		}
	}
	if !cols["origin_via_node_id"] {
		if _, err := s.db.Exec(`ALTER TABLE sessions ADD COLUMN origin_via_node_id TEXT NOT NULL DEFAULT '';`); err != nil {
			return fmt.Errorf("migrate origin_via_node_id: %w", err)
		}
	}

	cursorCols, err := s.tableColumns("scan_cursors")
	if err != nil {
		return err
	}
	if !cursorCols["wal_mtime_ms"] {
		if _, err := s.db.Exec(`ALTER TABLE scan_cursors ADD COLUMN wal_mtime_ms INTEGER NOT NULL DEFAULT 0;`); err != nil {
			return fmt.Errorf("migrate scan_cursors.wal_mtime_ms: %w", err)
		}
	}
	if !cursorCols["wal_size_bytes"] {
		if _, err := s.db.Exec(`ALTER TABLE scan_cursors ADD COLUMN wal_size_bytes INTEGER NOT NULL DEFAULT 0;`); err != nil {
			return fmt.Errorf("migrate scan_cursors.wal_size_bytes: %w", err)
		}
	}
	if !cursorCols["file_inode"] {
		if _, err := s.db.Exec(`ALTER TABLE scan_cursors ADD COLUMN file_inode INTEGER NOT NULL DEFAULT 0;`); err != nil {
			return fmt.Errorf("migrate scan_cursors.file_inode: %w", err)
		}
	}

	const indexSQL = `
CREATE INDEX IF NOT EXISTS idx_sessions_updated ON sessions(updated_at_ms DESC);
CREATE INDEX IF NOT EXISTS idx_sessions_synced ON sessions(synced_at_ms ASC, global_id ASC);
CREATE INDEX IF NOT EXISTS idx_sessions_node ON sessions(node_id, updated_at_ms DESC);
CREATE INDEX IF NOT EXISTS idx_sessions_tool ON sessions(tool, updated_at_ms DESC);
CREATE INDEX IF NOT EXISTS idx_sessions_project ON sessions(project_name, updated_at_ms DESC);
CREATE INDEX IF NOT EXISTS idx_sessions_raw_id ON sessions(raw_session_id);
`
	if _, err := s.db.Exec(indexSQL); err != nil {
		return fmt.Errorf("init indexes: %w", err)
	}

	var maxSynced int64
	if err := s.db.QueryRow(`SELECT COALESCE(MAX(synced_at_ms), 0) FROM sessions;`).Scan(&maxSynced); err != nil {
		return fmt.Errorf("load max synced_at_ms: %w", err)
	}
	s.lastSyncedAtMs = maxSynced
	return nil
}

func (s *Store) tableColumns(table string) (map[string]bool, error) {
	rows, err := s.db.Query(`PRAGMA table_info(` + table + `);`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	cols := make(map[string]bool)
	for rows.Next() {
		var cid int
		var name, colType string
		var notNull int
		var dflt sql.NullString
		var pk int
		if err := rows.Scan(&cid, &name, &colType, &notNull, &dflt, &pk); err != nil {
			return nil, err
		}
		cols[strings.ToLower(name)] = true
	}
	return cols, rows.Err()
}

func (s *Store) nextSyncedAtMsLocked() int64 {
	now := s.nowFunc()
	if now <= s.lastSyncedAtMs {
		now = s.lastSyncedAtMs + 1
	}
	s.lastSyncedAtMs = now
	return now
}

// UpsertSessions inserts or updates canonical sessions with monotonic freshness:
//   - Never overwrites a newer updated_at_ms or richer turn_count with stale data.
//   - Preserves existing turns if an incoming summary update has no turns.
//   - Updates synced_at_ms and origin_via_node_id ONLY when content actually changes,
//     guaranteeing multi-master relay convergence without infinite loops.
//
// Returns the count of sessions inserted or actually modified.
func (s *Store) UpsertSessions(sessions []protocol.CanonicalSession, viaNodeID string) (int, error) {
	if len(sessions) == 0 {
		return 0, nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return 0, errors.New("store closed")
	}

	viaNodeID = strings.TrimSpace(viaNodeID)

	tx, err := s.db.Begin()
	if err != nil {
		return 0, err
	}
	defer func() {
		if tx != nil {
			_ = tx.Rollback()
		}
	}()

	var batchSyncMs int64
	changed := 0

	for _, raw := range sessions {
		sess := normalizeIncomingSession(raw)
		if sess.GlobalID == "" {
			continue
		}

		existing, found, err := fetchSessionRowTx(tx, sess.GlobalID)
		if err != nil {
			return 0, err
		}

		var existingTurns []protocol.CanonicalTurn
		if found {
			existingTurns, err = fetchTurnsTx(tx, sess.GlobalID)
			if err != nil {
				return 0, err
			}
		}

		effectiveTurnCount := sess.TurnCount
		if len(sess.Turns) > effectiveTurnCount {
			effectiveTurnCount = len(sess.Turns)
		}

		var ftsTurns []protocol.CanonicalTurn
		writeTurns := len(sess.Turns) > 0

		if found {
			// Monotonic freshness checks: never regress updated_at_ms or turn richness.
			if sess.UpdatedAtMs < existing.UpdatedAtMs {
				continue
			}
			if effectiveTurnCount < existing.TurnCount {
				continue
			}
			if len(sess.Turns) > 0 && len(sess.Turns) < len(existingTurns) {
				continue
			}
			if !writeTurns {
				ftsTurns = existingTurns
				if len(existingTurns) > effectiveTurnCount {
					effectiveTurnCount = len(existingTurns)
				}
				if existing.TurnCount > effectiveTurnCount {
					effectiveTurnCount = existing.TurnCount
				}
			} else {
				ftsTurns = sess.Turns
			}
			sess.TurnCount = effectiveTurnCount

			if sessionsEqual(existing, existingTurns, sess, ftsTurns) {
				// Identical content: do NOT bump synced_at_ms so multi-master relay converges.
				continue
			}
		} else {
			sess.TurnCount = effectiveTurnCount
			ftsTurns = sess.Turns
		}

		if batchSyncMs == 0 {
			batchSyncMs = s.nextSyncedAtMsLocked()
		}

		modelsJSON, _ := json.Marshal(sess.Models)
		filesJSON, _ := json.Marshal(sess.TouchedFiles)
		var viaOrch sql.NullString
		if sess.ViaOrchestrator != "" {
			viaOrch = sql.NullString{String: sess.ViaOrchestrator, Valid: true}
		}

		_, err = tx.Exec(`
			INSERT INTO sessions (
				global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
				project_path, project_name, git_branch, title, models_json, touched_files_json,
				started_at_ms, updated_at_ms, turn_count, synced_at_ms, origin_via_node_id
			) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
			ON CONFLICT(global_id) DO UPDATE SET
				raw_session_id = excluded.raw_session_id,
				node_id = excluded.node_id,
				node_name = excluded.node_name,
				platform = excluded.platform,
				tool = excluded.tool,
				via_orchestrator = excluded.via_orchestrator,
				project_path = excluded.project_path,
				project_name = excluded.project_name,
				git_branch = excluded.git_branch,
				title = excluded.title,
				models_json = excluded.models_json,
				touched_files_json = excluded.touched_files_json,
				started_at_ms = excluded.started_at_ms,
				updated_at_ms = excluded.updated_at_ms,
				turn_count = excluded.turn_count,
				synced_at_ms = excluded.synced_at_ms,
				origin_via_node_id = excluded.origin_via_node_id;
		`,
			sess.GlobalID, sess.RawSessionID, sess.NodeID, sess.NodeName, sess.Platform, sess.Tool, viaOrch,
			sess.ProjectPath, sess.ProjectName, sess.GitBranch, sess.Title, string(modelsJSON), string(filesJSON),
			sess.StartedAtMs, sess.UpdatedAtMs, sess.TurnCount, batchSyncMs, viaNodeID,
		)
		if err != nil {
			return 0, fmt.Errorf("upsert session %s: %w", sess.GlobalID, err)
		}

		if writeTurns {
			if _, err := tx.Exec(`DELETE FROM session_turns WHERE global_id = ?;`, sess.GlobalID); err != nil {
				return 0, err
			}
			for _, turn := range sess.Turns {
				summary := turn.ToolSummary
				if summary == nil {
					summary = []string{}
				}
				summaryJSON, _ := json.Marshal(summary)
				if _, err := tx.Exec(`
					INSERT OR REPLACE INTO session_turns (
						global_id, turn_index, timestamp_ms, user_text, assistant_text, tool_summary_json
					) VALUES (?, ?, ?, ?, ?, ?);
				`, sess.GlobalID, turn.TurnIndex, turn.TimestampMs, turn.UserText, turn.AssistantText, string(summaryJSON)); err != nil {
					return 0, err
				}
			}
		}

		if _, err := tx.Exec(`DELETE FROM sessions_fts WHERE global_id = ?;`, sess.GlobalID); err != nil {
			return 0, err
		}
		fullContent := buildSessionFTSContent(sess, ftsTurns)
		if _, err := tx.Exec(
			`INSERT INTO sessions_fts (global_id, title, project_name, content) VALUES (?, ?, ?, ?);`,
			sess.GlobalID,
			TokenizeForFTS(sess.Title),
			TokenizeForFTS(sess.ProjectName),
			TokenizeForFTS(fullContent),
		); err != nil {
			return 0, err
		}

		changed++
	}

	if err := tx.Commit(); err != nil {
		return 0, err
	}
	tx = nil
	return changed, nil
}

// DeleteSessions removes the specified sessions, their turns, and FTS entries.
func (s *Store) DeleteSessions(globalIDs []string) error {
	if len(globalIDs) == 0 {
		return nil
	}
	seen := make(map[string]bool, len(globalIDs))
	unique := make([]string, 0, len(globalIDs))
	for _, id := range globalIDs {
		id = strings.TrimSpace(id)
		if id == "" || seen[id] {
			continue
		}
		seen[id] = true
		unique = append(unique, id)
	}
	if len(unique) == 0 {
		return nil
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return errors.New("store closed")
	}

	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer func() {
		if tx != nil {
			_ = tx.Rollback()
		}
	}()

	for _, gid := range unique {
		if _, err := tx.Exec(`DELETE FROM sessions_fts WHERE global_id = ?;`, gid); err != nil {
			return err
		}
		if _, err := tx.Exec(`DELETE FROM sessions WHERE global_id = ?;`, gid); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	tx = nil
	return nil
}

// DeleteNodeSessions deletes all sessions, turns, FTS rows, and cursor for nodeID.
func (s *Store) DeleteNodeSessions(nodeID string) error {
	nodeID = strings.TrimSpace(nodeID)
	if nodeID == "" {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return errors.New("store closed")
	}

	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer func() {
		if tx != nil {
			_ = tx.Rollback()
		}
	}()

	if _, err := tx.Exec(`DELETE FROM sessions_fts WHERE global_id IN (SELECT global_id FROM sessions WHERE node_id = ?);`, nodeID); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM sessions WHERE node_id = ?;`, nodeID); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM node_cursors WHERE node_id = ?;`, nodeID); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	tx = nil
	return nil
}

// PruneSessions deletes sessions belonging to localNodeID whose global_id is not in keepIDs.
func (s *Store) PruneSessions(keepIDs map[string]bool, localNodeID string) error {
	localNodeID = strings.TrimSpace(localNodeID)
	if localNodeID == "" {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return errors.New("store closed")
	}

	rows, err := s.db.Query(`SELECT global_id FROM sessions WHERE node_id = ?;`, localNodeID)
	if err != nil {
		return err
	}
	var stale []string
	for rows.Next() {
		var gid string
		if err := rows.Scan(&gid); err != nil {
			_ = rows.Close()
			return err
		}
		if !keepIDs[gid] {
			stale = append(stale, gid)
		}
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return err
	}
	_ = rows.Close()

	if len(stale) == 0 {
		return nil
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer func() {
		if tx != nil {
			_ = tx.Rollback()
		}
	}()
	for _, gid := range stale {
		if _, err := tx.Exec(`DELETE FROM sessions_fts WHERE global_id = ?;`, gid); err != nil {
			return err
		}
		if _, err := tx.Exec(`DELETE FROM sessions WHERE global_id = ?;`, gid); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	tx = nil
	return nil
}

// AllSessions returns session summaries ordered by updated_at_ms DESC, global_id ASC.
// Pass nodeID == "" or "all" to list across all nodes.
func (s *Store) AllSessions(nodeID string) ([]protocol.CanonicalSession, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, errors.New("store closed")
	}
	nodeID = strings.TrimSpace(nodeID)
	var rows *sql.Rows
	var err error
	if nodeID != "" && !strings.EqualFold(nodeID, "all") {
		rows, err = s.db.Query(`
			SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
			       project_path, project_name, git_branch, title, models_json, touched_files_json,
			       started_at_ms, updated_at_ms, turn_count
			FROM sessions WHERE node_id = ? ORDER BY updated_at_ms DESC, global_id ASC;
		`, nodeID)
	} else {
		rows, err = s.db.Query(`
			SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
			       project_path, project_name, git_branch, title, models_json, touched_files_json,
			       started_at_ms, updated_at_ms, turn_count
			FROM sessions ORDER BY updated_at_ms DESC, global_id ASC;
		`)
	}
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	out := []protocol.CanonicalSession{}
	for rows.Next() {
		sess, err := scanSessionRow(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, sess)
	}
	return out, rows.Err()
}

// SessionDetail returns the full session with hydrated turns for globalID (or raw_session_id fallback).
func (s *Store) SessionDetail(globalID string) (*protocol.CanonicalSession, bool, error) {
	gid := strings.TrimSpace(globalID)
	if gid == "" {
		return nil, false, nil
	}
	s.mu.Lock()
	if s.db == nil {
		s.mu.Unlock()
		return nil, false, errors.New("store closed")
	}

	sess, found, err := fetchSessionRowDB(s.db, gid)
	if err != nil {
		s.mu.Unlock()
		return nil, false, err
	}
	if !found {
		// Fallback lookup by raw_session_id for callers passing raw IDs.
		row := s.db.QueryRow(`
			SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
			       project_path, project_name, git_branch, title, models_json, touched_files_json,
			       started_at_ms, updated_at_ms, turn_count
			FROM sessions WHERE raw_session_id = ? ORDER BY updated_at_ms DESC LIMIT 1;
		`, gid)
		sess, found, err = scanSingleSessionRow(row)
		if err != nil || !found {
			s.mu.Unlock()
			return nil, false, err
		}
	}
	rawTurns, err := fetchRawTurnsDB(s.db, sess.GlobalID)
	s.mu.Unlock()
	if err != nil {
		return nil, false, err
	}
	// Decode tool_summary_json after releasing s.mu so concurrent readers/writers are not blocked.
	turns := decodeRawTurns(rawTurns)
	sess.Turns = turns
	if len(turns) > sess.TurnCount {
		sess.TurnCount = len(turns)
	}
	sess.NormalizeSlices()
	return &sess, true, nil
}

// QuerySessions runs FTS5 (with CJK bigram expansion + LIKE fallback) and structured filtering,
// returning total match count and items with generated snippets.
func (s *Store) QuerySessions(filter QueryFilter) (QueryResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return QueryResult{}, errors.New("store closed")
	}

	limit := filter.Limit
	if limit <= 0 {
		limit = 50
	}
	if limit > 500 {
		limit = 500
	}
	offset := filter.Offset
	if offset < 0 {
		offset = 0
	}

	trimmedQuery := strings.TrimSpace(filter.Query)
	ftsQuery := BuildFTSMatchQuery(trimmedQuery)
	forceLike := trimmedQuery != "" && ContainsSingleCharCJKToken(trimmedQuery)

	var matched []protocol.CanonicalSession
	var total int
	var err error

	switch {
	case trimmedQuery == "":
		matched, total, err = s.queryNoTextLocked(filter, limit, offset)
	case !forceLike && ftsQuery != "":
		matched, total, err = s.queryFTSLocked(filter, ftsQuery, limit, offset)
		if err == nil && total == 0 {
			matched, total, err = s.queryLikeLocked(filter, trimmedQuery, limit, offset)
		}
	default:
		matched, total, err = s.queryLikeLocked(filter, trimmedQuery, limit, offset)
	}
	if err != nil {
		return QueryResult{}, err
	}

	items := make([]QueryItem, 0, len(matched))
	for _, sess := range matched {
		turns, err := fetchTurnsDB(s.db, sess.GlobalID)
		if err != nil {
			return QueryResult{}, err
		}
		if len(turns) > sess.TurnCount {
			sess.TurnCount = len(turns)
		}
		snippet := ExtractSnippet(turns, trimmedQuery, sess.Title)
		if filter.IncludeTurns {
			sess.Turns = turns
		} else {
			sess.Turns = []protocol.CanonicalTurn{}
		}
		sess.NormalizeSlices()
		items = append(items, QueryItem{
			Session: sess,
			Snippet: snippet,
		})
	}
	if total < len(items) {
		total = len(items)
	}
	return QueryResult{
		TotalMatched: total,
		Items:        items,
	}, nil
}

func (s *Store) queryNoTextLocked(filter QueryFilter, limit, offset int) ([]protocol.CanonicalSession, int, error) {
	var where strings.Builder
	where.WriteString("WHERE 1=1")
	var args []any
	appendCommonFilters(&where, &args, filter)

	var total int
	if err := s.db.QueryRow("SELECT COUNT(*) FROM sessions s "+where.String()+";", args...).Scan(&total); err != nil {
		return nil, 0, err
	}

	qArgs := append(append([]any{}, args...), limit, offset)
	rows, err := s.db.Query(`
		SELECT s.global_id, s.raw_session_id, s.node_id, s.node_name, s.platform, s.tool, s.via_orchestrator,
		       s.project_path, s.project_name, s.git_branch, s.title, s.models_json, s.touched_files_json,
		       s.started_at_ms, s.updated_at_ms, s.turn_count
		FROM sessions s `+where.String()+`
		ORDER BY s.updated_at_ms DESC, s.global_id ASC
		LIMIT ? OFFSET ?;
	`, qArgs...)
	if err != nil {
		return nil, 0, err
	}
	defer rows.Close()

	var out []protocol.CanonicalSession
	for rows.Next() {
		sess, err := scanSessionRow(rows)
		if err != nil {
			return nil, 0, err
		}
		out = append(out, sess)
	}
	return out, total, rows.Err()
}

func (s *Store) queryFTSLocked(filter QueryFilter, ftsQuery string, limit, offset int) ([]protocol.CanonicalSession, int, error) {
	var where strings.Builder
	where.WriteString("WHERE sessions_fts MATCH ?")
	args := []any{ftsQuery}
	appendCommonFilters(&where, &args, filter)

	var total int
	if err := s.db.QueryRow(`
		SELECT COUNT(*)
		FROM sessions_fts f
		JOIN sessions s ON s.global_id = f.global_id
	`+where.String()+`;`, args...).Scan(&total); err != nil {
		return nil, 0, err
	}
	if total == 0 {
		return nil, 0, nil
	}

	qArgs := append(append([]any{}, args...), limit, offset)
	rows, err := s.db.Query(`
		SELECT s.global_id, s.raw_session_id, s.node_id, s.node_name, s.platform, s.tool, s.via_orchestrator,
		       s.project_path, s.project_name, s.git_branch, s.title, s.models_json, s.touched_files_json,
		       s.started_at_ms, s.updated_at_ms, s.turn_count
		FROM sessions_fts f
		JOIN sessions s ON s.global_id = f.global_id
	`+where.String()+`
		ORDER BY bm25(sessions_fts), s.updated_at_ms DESC, s.global_id ASC
		LIMIT ? OFFSET ?;
	`, qArgs...)
	if err != nil {
		return nil, 0, err
	}
	defer rows.Close()

	var out []protocol.CanonicalSession
	for rows.Next() {
		sess, err := scanSessionRow(rows)
		if err != nil {
			return nil, 0, err
		}
		out = append(out, sess)
	}
	return out, total, rows.Err()
}

func (s *Store) queryLikeLocked(filter QueryFilter, query string, limit, offset int) ([]protocol.CanonicalSession, int, error) {
	var where strings.Builder
	where.WriteString("WHERE 1=1")
	var args []any

	tokens := strings.Fields(query)
	if len(tokens) == 0 {
		tokens = []string{query}
	}
	if len(tokens) > 6 {
		tokens = tokens[:6]
	}
	for _, tok := range tokens {
		like := "%" + EscapeLikePattern(tok) + "%"
		where.WriteString(` AND (
			s.title LIKE ? ESCAPE '\' OR
			s.project_name LIKE ? ESCAPE '\' OR
			s.project_path LIKE ? ESCAPE '\' OR
			s.tool LIKE ? ESCAPE '\' OR
			s.touched_files_json LIKE ? ESCAPE '\' OR
			EXISTS (
				SELECT 1 FROM session_turns t
				WHERE t.global_id = s.global_id AND (
					t.user_text LIKE ? ESCAPE '\' OR
					t.assistant_text LIKE ? ESCAPE '\' OR
					t.tool_summary_json LIKE ? ESCAPE '\'
				)
			)
		)`)
		for i := 0; i < 8; i++ {
			args = append(args, like)
		}
	}
	appendCommonFilters(&where, &args, filter)

	var total int
	if err := s.db.QueryRow("SELECT COUNT(*) FROM sessions s "+where.String()+";", args...).Scan(&total); err != nil {
		return nil, 0, err
	}
	if total == 0 {
		return nil, 0, nil
	}

	qArgs := append(append([]any{}, args...), limit, offset)
	rows, err := s.db.Query(`
		SELECT s.global_id, s.raw_session_id, s.node_id, s.node_name, s.platform, s.tool, s.via_orchestrator,
		       s.project_path, s.project_name, s.git_branch, s.title, s.models_json, s.touched_files_json,
		       s.started_at_ms, s.updated_at_ms, s.turn_count
		FROM sessions s `+where.String()+`
		ORDER BY s.updated_at_ms DESC, s.global_id ASC
		LIMIT ? OFFSET ?;
	`, qArgs...)
	if err != nil {
		return nil, 0, err
	}
	defer rows.Close()

	var out []protocol.CanonicalSession
	for rows.Next() {
		sess, err := scanSessionRow(rows)
		if err != nil {
			return nil, 0, err
		}
		out = append(out, sess)
	}
	return out, total, rows.Err()
}

func appendCommonFilters(where *strings.Builder, args *[]any, filter QueryFilter) {
	nodeID := strings.TrimSpace(filter.NodeID)
	if nodeID != "" && !strings.EqualFold(nodeID, "all") {
		where.WriteString(" AND s.node_id = ?")
		*args = append(*args, nodeID)
	}

	var normTools []string
	for _, t := range filter.Tools {
		t = strings.ToLower(strings.TrimSpace(t))
		if t != "" && t != "all" {
			normTools = append(normTools, t)
		}
	}
	if len(normTools) > 0 {
		placeholders := strings.Repeat("?,", len(normTools))
		placeholders = placeholders[:len(placeholders)-1]
		where.WriteString(" AND (s.tool IN (" + placeholders + ") OR s.via_orchestrator IN (" + placeholders + "))")
		for _, t := range normTools {
			*args = append(*args, t)
		}
		for _, t := range normTools {
			*args = append(*args, t)
		}
	}

	proj := strings.TrimSpace(filter.Project)
	if proj != "" && !strings.EqualFold(proj, "all") {
		where.WriteString(` AND (s.project_name = ? OR s.project_path LIKE ? ESCAPE '\')`)
		*args = append(*args, proj, "%"+EscapeLikePattern(proj)+"%")
	}

	if filter.SinceMs > 0 {
		where.WriteString(" AND s.updated_at_ms >= ?")
		*args = append(*args, filter.SinceMs)
	}
}

// ChangedSessions returns incremental session batches with full turns hydrated.
//   - When includeRemote is false (worker-only mode): uses updated_at_ms as cursor
//     and filters to localNodeID (if non-empty).
//   - When includeRemote is true (multi-master relay mode): uses synced_at_ms as cursor
//     and includes local + remote sessions while excluding sessions where
//     node_id == excludeNodeID OR origin_via_node_id == excludeNodeID.
//
// Timestamp ties at the page boundary are always kept together in the same batch so
// cursor advancement never skips rows sharing the same millisecond.
func (s *Store) ChangedSessions(sinceMs int64, limit int, includeRemote bool, excludeNodeID string, localNodeID string) ([]protocol.CanonicalSession, int64, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, sinceMs, false, errors.New("store closed")
	}

	if limit <= 0 {
		limit = 50
	}
	if limit > 200 {
		limit = 200
	}
	if sinceMs < 0 {
		sinceMs = 0
	}
	excludeNodeID = strings.TrimSpace(excludeNodeID)
	localNodeID = strings.TrimSpace(localNodeID)

	cursorCol := "updated_at_ms"
	if includeRemote {
		cursorCol = "synced_at_ms"
	}

	buildScope := func() (string, []any) {
		var sb strings.Builder
		var a []any
		if includeRemote {
			if excludeNodeID != "" {
				sb.WriteString(" AND node_id != ? AND origin_via_node_id != ?")
				a = append(a, excludeNodeID, excludeNodeID)
			}
		} else {
			if localNodeID != "" {
				sb.WriteString(" AND node_id = ?")
				a = append(a, localNodeID)
			}
			if excludeNodeID != "" {
				sb.WriteString(" AND node_id != ?")
				a = append(a, excludeNodeID)
			}
		}
		return sb.String(), a
	}

	scopeSQL, scopeArgs := buildScope()

	var querySQL string
	var args []any
	if sinceMs > 0 {
		querySQL = `
			SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
			       project_path, project_name, git_branch, title, models_json, touched_files_json,
			       started_at_ms, updated_at_ms, turn_count, ` + cursorCol + `
			FROM sessions
			WHERE ` + cursorCol + ` > ?` + scopeSQL + `
			ORDER BY ` + cursorCol + ` ASC, global_id ASC
			LIMIT ?;
		`
		args = append(args, sinceMs)
		args = append(args, scopeArgs...)
		args = append(args, limit+1)
	} else {
		querySQL = `
			SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
			       project_path, project_name, git_branch, title, models_json, touched_files_json,
			       started_at_ms, updated_at_ms, turn_count, ` + cursorCol + `
			FROM sessions
			WHERE 1=1` + scopeSQL + `
			ORDER BY ` + cursorCol + ` ASC, global_id ASC
			LIMIT ?;
		`
		args = append(args, scopeArgs...)
		args = append(args, limit+1)
	}

	rows, err := s.db.Query(querySQL, args...)
	if err != nil {
		return nil, sinceMs, false, err
	}
	type rowWithCursor struct {
		sess   protocol.CanonicalSession
		cursor int64
	}
	var items []rowWithCursor
	for rows.Next() {
		sess, cur, err := scanSessionRowWithCursor(rows)
		if err != nil {
			_ = rows.Close()
			return nil, sinceMs, false, err
		}
		items = append(items, rowWithCursor{sess: sess, cursor: cur})
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return nil, sinceMs, false, err
	}
	_ = rows.Close()

	hasMore := len(items) > limit
	if hasMore {
		extra := items[limit]
		items = items[:limit]
		boundary := items[len(items)-1].cursor
		if extra.cursor == boundary {
			seen := make(map[string]bool, len(items))
			for _, it := range items {
				seen[it.sess.GlobalID] = true
			}
			tieArgs := append([]any{boundary}, scopeArgs...)
			tieRows, err := s.db.Query(`
				SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
				       project_path, project_name, git_branch, title, models_json, touched_files_json,
				       started_at_ms, updated_at_ms, turn_count, `+cursorCol+`
				FROM sessions
				WHERE `+cursorCol+` = ?`+scopeSQL+`
				ORDER BY global_id ASC;
			`, tieArgs...)
			if err != nil {
				return nil, sinceMs, false, err
			}
			for tieRows.Next() {
				sess, cur, err := scanSessionRowWithCursor(tieRows)
				if err != nil {
					_ = tieRows.Close()
					return nil, sinceMs, false, err
				}
				if !seen[sess.GlobalID] {
					seen[sess.GlobalID] = true
					items = append(items, rowWithCursor{sess: sess, cursor: cur})
				}
			}
			if err := tieRows.Err(); err != nil {
				_ = tieRows.Close()
				return nil, sinceMs, false, err
			}
			_ = tieRows.Close()

			moreArgs := append([]any{boundary}, scopeArgs...)
			var one int
			err = s.db.QueryRow(`SELECT 1 FROM sessions WHERE `+cursorCol+` > ?`+scopeSQL+` LIMIT 1;`, moreArgs...).Scan(&one)
			hasMore = err == nil
		}
	}

	out := make([]protocol.CanonicalSession, 0, len(items))
	nextCursor := sinceMs
	for _, it := range items {
		turns, err := fetchTurnsDB(s.db, it.sess.GlobalID)
		if err != nil {
			return nil, sinceMs, false, err
		}
		it.sess.Turns = turns
		if len(turns) > it.sess.TurnCount {
			it.sess.TurnCount = len(turns)
		}
		it.sess.NormalizeSlices()
		out = append(out, it.sess)
		if it.cursor > nextCursor {
			nextCursor = it.cursor
		}
	}
	return out, nextCursor, hasMore, nil
}

// TotalSessionCount returns the total number of sessions stored across all nodes.
func (s *Store) TotalSessionCount() (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return 0, errors.New("store closed")
	}
	var count int
	if err := s.db.QueryRow(`SELECT COUNT(*) FROM sessions;`).Scan(&count); err != nil {
		return 0, err
	}
	return count, nil
}

// CountsByNode returns a map of node_id -> session count.
func (s *Store) CountsByNode() (map[string]int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, errors.New("store closed")
	}
	rows, err := s.db.Query(`SELECT node_id, COUNT(*) FROM sessions GROUP BY node_id;`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make(map[string]int)
	for rows.Next() {
		var nid string
		var cnt int
		if err := rows.Scan(&nid, &cnt); err != nil {
			return nil, err
		}
		out[nid] = cnt
	}
	return out, rows.Err()
}

// CountsByTool returns a map of tool -> session count, optionally scoped to nodeID.
func (s *Store) CountsByTool(nodeID string) (map[string]int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, errors.New("store closed")
	}
	nodeID = strings.TrimSpace(nodeID)
	var rows *sql.Rows
	var err error
	if nodeID != "" && !strings.EqualFold(nodeID, "all") {
		rows, err = s.db.Query(`SELECT tool, COUNT(*) FROM sessions WHERE node_id = ? GROUP BY tool;`, nodeID)
	} else {
		rows, err = s.db.Query(`SELECT tool, COUNT(*) FROM sessions GROUP BY tool;`)
	}
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make(map[string]int)
	for rows.Next() {
		var tool string
		var cnt int
		if err := rows.Scan(&tool, &cnt); err != nil {
			return nil, err
		}
		out[tool] = cnt
	}
	return out, rows.Err()
}

// DistinctProjects returns sorted non-empty project names, optionally scoped to nodeID.
func (s *Store) DistinctProjects(nodeID string) ([]string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, errors.New("store closed")
	}
	nodeID = strings.TrimSpace(nodeID)
	var rows *sql.Rows
	var err error
	if nodeID != "" && !strings.EqualFold(nodeID, "all") {
		rows, err = s.db.Query(`
			SELECT DISTINCT project_name FROM sessions
			WHERE node_id = ? AND project_name != ''
			ORDER BY project_name COLLATE NOCASE ASC;
		`, nodeID)
	} else {
		rows, err = s.db.Query(`
			SELECT DISTINCT project_name FROM sessions
			WHERE project_name != ''
			ORDER BY project_name COLLATE NOCASE ASC;
		`)
	}
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []string{}
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			return nil, err
		}
		out = append(out, name)
	}
	return out, rows.Err()
}

// DistinctModels returns distinct non-empty model names seen in recent sessions for tools,
// preserving first-seen casing while deduplicating case-insensitively.
func (s *Store) DistinctModels(tools []string, limit int) ([]string, error) {
	cleanedTools := make([]string, 0, len(tools))
	for _, t := range tools {
		t = strings.TrimSpace(t)
		if t != "" {
			cleanedTools = append(cleanedTools, t)
		}
	}
	if len(cleanedTools) == 0 || limit <= 0 {
		return []string{}, nil
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, errors.New("store closed")
	}

	placeholders := strings.Repeat("?,", len(cleanedTools))
	placeholders = placeholders[:len(placeholders)-1]
	args := make([]any, len(cleanedTools))
	for i, t := range cleanedTools {
		args[i] = t
	}
	rows, err := s.db.Query(
		`SELECT models_json FROM sessions WHERE tool IN (`+placeholders+`) AND models_json != '[]' ORDER BY updated_at_ms DESC LIMIT 200;`,
		args...,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	results := make([]string, 0, limit)
	seen := make(map[string]bool)
	for rows.Next() {
		var raw string
		if err := rows.Scan(&raw); err != nil {
			return nil, err
		}
		var list []string
		if err := json.Unmarshal([]byte(raw), &list); err != nil {
			continue
		}
		for _, item := range list {
			trimmed := strings.TrimSpace(item)
			if trimmed == "" {
				continue
			}
			key := strings.ToLower(trimmed)
			if seen[key] {
				continue
			}
			seen[key] = true
			results = append(results, trimmed)
			if len(results) >= limit {
				return results, nil
			}
		}
	}
	return results, rows.Err()
}

// CalendarEntries returns lightweight session entries with updated_at_ms in [fromMs, toMs).
func (s *Store) CalendarEntries(fromMs, toMs int64) ([]CalendarEntry, error) {
	if toMs <= fromMs {
		return []CalendarEntry{}, nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, errors.New("store closed")
	}
	rows, err := s.db.Query(`
		SELECT s.global_id, s.node_id, s.node_name, s.tool, s.project_name, s.title,
		       s.started_at_ms, s.updated_at_ms, s.turn_count,
		       (SELECT COUNT(*) FROM session_turns t WHERE t.global_id = s.global_id) AS turn_rows,
		       (SELECT COALESCE(SUM(LENGTH(t.user_text) + LENGTH(t.assistant_text)), 0) FROM session_turns t WHERE t.global_id = s.global_id) AS total_chars
		FROM sessions s
		WHERE s.updated_at_ms >= ? AND s.updated_at_ms < ?
		ORDER BY s.updated_at_ms ASC, s.global_id ASC;
	`, fromMs, toMs)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return scanCalendarEntries(rows)
}

// AllCalendarEntries returns lightweight session entries with 0 <= updated_at_ms <= upToMs.
func (s *Store) AllCalendarEntries(upToMs int64) ([]CalendarEntry, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, errors.New("store closed")
	}
	rows, err := s.db.Query(`
		SELECT s.global_id, s.node_id, s.node_name, s.tool, s.project_name, s.title,
		       s.started_at_ms, s.updated_at_ms, s.turn_count,
		       (SELECT COUNT(*) FROM session_turns t WHERE t.global_id = s.global_id) AS turn_rows,
		       (SELECT COALESCE(SUM(LENGTH(t.user_text) + LENGTH(t.assistant_text)), 0) FROM session_turns t WHERE t.global_id = s.global_id) AS total_chars
		FROM sessions s
		WHERE s.updated_at_ms >= 0 AND s.updated_at_ms <= ?
		ORDER BY s.updated_at_ms ASC, s.global_id ASC;
	`, upToMs)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return scanCalendarEntries(rows)
}

func scanCalendarEntries(rows *sql.Rows) ([]CalendarEntry, error) {
	out := []CalendarEntry{}
	for rows.Next() {
		var e CalendarEntry
		if err := rows.Scan(
			&e.GlobalID, &e.NodeID, &e.NodeName, &e.Tool, &e.ProjectName, &e.Title,
			&e.StartedAtMs, &e.UpdatedAtMs, &e.TurnCount, &e.TurnRows, &e.TotalChars,
		); err != nil {
			return nil, err
		}
		out = append(out, e)
	}
	return out, rows.Err()
}

// SessionsByGlobalIDs fetches sessions matching ids in chunks of 400.
// When includeTurns is true, each session's turns are hydrated and TurnCount is raised to at least len(Turns).
func (s *Store) SessionsByGlobalIDs(ids []string, includeTurns bool) ([]protocol.CanonicalSession, error) {
	seen := make(map[string]bool, len(ids))
	unique := make([]string, 0, len(ids))
	for _, raw := range ids {
		gid := strings.TrimSpace(raw)
		if gid == "" || seen[gid] {
			continue
		}
		seen[gid] = true
		unique = append(unique, gid)
	}
	if len(unique) == 0 {
		return []protocol.CanonicalSession{}, nil
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, errors.New("store closed")
	}

	out := make([]protocol.CanonicalSession, 0, len(unique))
	const chunkSize = 400
	for offset := 0; offset < len(unique); offset += chunkSize {
		end := offset + chunkSize
		if end > len(unique) {
			end = len(unique)
		}
		chunk := unique[offset:end]
		placeholders := strings.Repeat("?,", len(chunk))
		placeholders = placeholders[:len(placeholders)-1]
		args := make([]any, len(chunk))
		for i, gid := range chunk {
			args[i] = gid
		}
		rows, err := s.db.Query(`
			SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
			       project_path, project_name, git_branch, title, models_json, touched_files_json,
			       started_at_ms, updated_at_ms, turn_count
			FROM sessions
			WHERE global_id IN (`+placeholders+`);
		`, args...)
		if err != nil {
			return nil, err
		}
		for rows.Next() {
			sess, err := scanSessionRow(rows)
			if err != nil {
				_ = rows.Close()
				return nil, err
			}
			out = append(out, sess)
		}
		if err := rows.Err(); err != nil {
			_ = rows.Close()
			return nil, err
		}
		_ = rows.Close()
	}

	if includeTurns {
		for i := range out {
			turns, err := fetchTurnsDB(s.db, out[i].GlobalID)
			if err != nil {
				return nil, err
			}
			out[i].Turns = turns
			if len(turns) > out[i].TurnCount {
				out[i].TurnCount = len(turns)
			}
			out[i].NormalizeSlices()
		}
	}
	return out, nil
}

// GetSessionSummary returns lightweight session metadata plus the highest stored turn_index
// without loading full turn bodies (used for Layer 3 JSONL tail-append).
func (s *Store) GetSessionSummary(globalID string) (*SessionSummary, bool, error) {
	gid := strings.TrimSpace(globalID)
	if gid == "" {
		return nil, false, nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, false, errors.New("store closed")
	}
	sess, found, err := fetchSessionRowDB(s.db, gid)
	if err != nil || !found {
		return nil, false, err
	}
	var lastIdx int
	if err := s.db.QueryRow(`SELECT COALESCE(MAX(turn_index), 0) FROM session_turns WHERE global_id = ?;`, gid).Scan(&lastIdx); err != nil {
		return nil, false, err
	}
	sess.Turns = nil
	sess.NormalizeSlices()
	return &SessionSummary{
		Session:       sess,
		LastTurnIndex: lastIdx,
	}, true, nil
}

// AppendSessionTurns atomically appends new turns to an existing session and updates
// its sessions row and sessions_fts entry.
func (s *Store) AppendSessionTurns(globalID string, newTurns []protocol.CanonicalTurn, meta SessionUpdateMeta) error {
	gid := strings.TrimSpace(globalID)
	if gid == "" {
		return errors.New("empty globalID")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return errors.New("store closed")
	}

	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer func() {
		if tx != nil {
			_ = tx.Rollback()
		}
	}()

	existing, found, err := fetchSessionRowTx(tx, gid)
	if err != nil {
		return err
	}
	if !found {
		return sql.ErrNoRows
	}

	var maxIdx int
	if err := tx.QueryRow(`SELECT COALESCE(MAX(turn_index), 0) FROM session_turns WHERE global_id = ?;`, gid).Scan(&maxIdx); err != nil {
		return err
	}

	nextIdx := maxIdx
	for _, turn := range newTurns {
		idx := turn.TurnIndex
		if idx <= nextIdx {
			nextIdx++
			idx = nextIdx
		} else {
			nextIdx = idx
		}
		summary := turn.ToolSummary
		if summary == nil {
			summary = []string{}
		}
		summaryJSON, _ := json.Marshal(summary)
		if _, err := tx.Exec(`
			INSERT OR REPLACE INTO session_turns (
				global_id, turn_index, timestamp_ms, user_text, assistant_text, tool_summary_json
			) VALUES (?, ?, ?, ?, ?, ?);
		`, gid, idx, turn.TimestampMs, turn.UserText, turn.AssistantText, string(summaryJSON)); err != nil {
			return err
		}
	}

	updated := existing
	if meta.UpdatedAtMs > updated.UpdatedAtMs {
		updated.UpdatedAtMs = meta.UpdatedAtMs
	}
	if strings.TrimSpace(updated.Title) == "" && strings.TrimSpace(meta.Title) != "" {
		updated.Title = strings.TrimSpace(meta.Title)
	}
	if strings.TrimSpace(updated.GitBranch) == "" && strings.TrimSpace(meta.GitBranch) != "" {
		updated.GitBranch = strings.TrimSpace(meta.GitBranch)
	}
	if strings.TrimSpace(updated.ProjectPath) == "" && strings.TrimSpace(meta.ProjectPath) != "" {
		updated.ProjectPath = strings.TrimSpace(meta.ProjectPath)
	}
	if strings.TrimSpace(updated.ProjectName) == "" {
		if strings.TrimSpace(meta.ProjectName) != "" {
			updated.ProjectName = strings.TrimSpace(meta.ProjectName)
		} else if updated.ProjectPath != "" {
			updated.ProjectName = inferProjectName(updated.ProjectPath)
		}
	}
	updated.Models = mergeStringSliceUnique(updated.Models, meta.Models)
	updated.TouchedFiles = mergeStringSliceUnique(updated.TouchedFiles, meta.TouchedFiles)

	allTurns, err := fetchTurnsTx(tx, gid)
	if err != nil {
		return err
	}
	if len(allTurns) > updated.TurnCount {
		updated.TurnCount = len(allTurns)
	}
	if nextIdx > updated.TurnCount {
		updated.TurnCount = nextIdx
	}

	syncMs := s.nextSyncedAtMsLocked()
	modelsJSON, _ := json.Marshal(updated.Models)
	filesJSON, _ := json.Marshal(updated.TouchedFiles)
	if _, err := tx.Exec(`
		UPDATE sessions SET
			project_path = ?,
			project_name = ?,
			git_branch = ?,
			title = ?,
			models_json = ?,
			touched_files_json = ?,
			updated_at_ms = ?,
			turn_count = ?,
			synced_at_ms = ?,
			origin_via_node_id = ''
		WHERE global_id = ?;
	`, updated.ProjectPath, updated.ProjectName, updated.GitBranch, updated.Title,
		string(modelsJSON), string(filesJSON), updated.UpdatedAtMs, updated.TurnCount, syncMs, gid); err != nil {
		return err
	}

	if _, err := tx.Exec(`DELETE FROM sessions_fts WHERE global_id = ?;`, gid); err != nil {
		return err
	}
	fullContent := buildSessionFTSContent(updated, allTurns)
	if _, err := tx.Exec(
		`INSERT INTO sessions_fts (global_id, title, project_name, content) VALUES (?, ?, ?, ?);`,
		gid,
		TokenizeForFTS(updated.Title),
		TokenizeForFTS(updated.ProjectName),
		TokenizeForFTS(fullContent),
	); err != nil {
		return err
	}

	if err := tx.Commit(); err != nil {
		return err
	}
	tx = nil
	return nil
}

func mergeStringSliceUnique(base, add []string) []string {
	seen := make(map[string]bool, len(base)+len(add))
	out := make([]string, 0, len(base)+len(add))
	for _, s := range base {
		s = strings.TrimSpace(s)
		if s == "" || seen[s] {
			continue
		}
		seen[s] = true
		out = append(out, s)
	}
	for _, s := range add {
		s = strings.TrimSpace(s)
		if s == "" || seen[s] {
			continue
		}
		seen[s] = true
		out = append(out, s)
	}
	return out
}

// GetScanCursor fetches a single file scan cursor by path.
func (s *Store) GetScanCursor(path string) (*ScanCursor, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, false, errors.New("store closed")
	}
	var c ScanCursor
	var inode int64
	err := s.db.QueryRow(`
		SELECT path, mtime_ms, size_bytes, last_offset, updated_at_ms, wal_mtime_ms, wal_size_bytes, file_inode
		FROM scan_cursors WHERE path = ?;
	`, path).Scan(&c.Path, &c.MtimeMs, &c.SizeBytes, &c.LastOffset, &c.UpdatedAtMs, &c.WalMtimeMs, &c.WalSizeBytes, &inode)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, err
	}
	if inode > 0 {
		c.FileInode = uint64(inode)
	}
	return &c, true, nil
}

// AllScanCursors loads all file scan cursors keyed by path.
func (s *Store) AllScanCursors() (map[string]ScanCursor, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, errors.New("store closed")
	}
	rows, err := s.db.Query(`SELECT path, mtime_ms, size_bytes, last_offset, updated_at_ms, wal_mtime_ms, wal_size_bytes, file_inode FROM scan_cursors;`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make(map[string]ScanCursor)
	for rows.Next() {
		var c ScanCursor
		var inode int64
		if err := rows.Scan(&c.Path, &c.MtimeMs, &c.SizeBytes, &c.LastOffset, &c.UpdatedAtMs, &c.WalMtimeMs, &c.WalSizeBytes, &inode); err != nil {
			return nil, err
		}
		if inode > 0 {
			c.FileInode = uint64(inode)
		}
		out[c.Path] = c
	}
	return out, rows.Err()
}

// SaveScanCursors upserts a batch of scan cursors atomically.
func (s *Store) SaveScanCursors(cursors []ScanCursor) error {
	if len(cursors) == 0 {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return errors.New("store closed")
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer func() {
		if tx != nil {
			_ = tx.Rollback()
		}
	}()
	for _, c := range cursors {
		if strings.TrimSpace(c.Path) == "" {
			continue
		}
		if _, err := tx.Exec(`
			INSERT INTO scan_cursors (path, mtime_ms, size_bytes, last_offset, updated_at_ms, wal_mtime_ms, wal_size_bytes, file_inode)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?)
			ON CONFLICT(path) DO UPDATE SET
				mtime_ms = excluded.mtime_ms,
				size_bytes = excluded.size_bytes,
				last_offset = excluded.last_offset,
				updated_at_ms = excluded.updated_at_ms,
				wal_mtime_ms = excluded.wal_mtime_ms,
				wal_size_bytes = excluded.wal_size_bytes,
				file_inode = excluded.file_inode;
		`, c.Path, c.MtimeMs, c.SizeBytes, c.LastOffset, c.UpdatedAtMs, c.WalMtimeMs, c.WalSizeBytes, int64(c.FileInode)); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	tx = nil
	return nil
}

// ClearScanCursors deletes all rows from scan_cursors.
func (s *Store) ClearScanCursors() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return errors.New("store closed")
	}
	_, err := s.db.Exec(`DELETE FROM scan_cursors;`)
	return err
}

// GetNodeCursor loads the sync checkpoint for nodeID.
func (s *Store) GetNodeCursor(nodeID string) (*NodeCursor, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, false, errors.New("store closed")
	}
	var c NodeCursor
	err := s.db.QueryRow(`
		SELECT node_id, last_cursor_ms, last_synced_at_ms, cached_session_count
		FROM node_cursors WHERE node_id = ?;
	`, strings.TrimSpace(nodeID)).Scan(&c.NodeID, &c.LastCursorMs, &c.LastSyncedAtMs, &c.CachedSessionCount)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, err
	}
	return &c, true, nil
}

// SaveNodeCursor upserts the sync checkpoint for a remote node.
func (s *Store) SaveNodeCursor(cursor NodeCursor) error {
	cursor.NodeID = strings.TrimSpace(cursor.NodeID)
	if cursor.NodeID == "" {
		return errors.New("empty node_id")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return errors.New("store closed")
	}
	_, err := s.db.Exec(`
		INSERT INTO node_cursors (node_id, last_cursor_ms, last_synced_at_ms, cached_session_count)
		VALUES (?, ?, ?, ?)
		ON CONFLICT(node_id) DO UPDATE SET
			last_cursor_ms = excluded.last_cursor_ms,
			last_synced_at_ms = excluded.last_synced_at_ms,
			cached_session_count = excluded.cached_session_count;
	`, cursor.NodeID, cursor.LastCursorMs, cursor.LastSyncedAtMs, cursor.CachedSessionCount)
	return err
}

// GetMeta retrieves a string value from store_meta.
func (s *Store) GetMeta(key string) (string, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return "", false, errors.New("store closed")
	}
	var val string
	err := s.db.QueryRow(`SELECT value FROM store_meta WHERE key = ? LIMIT 1;`, key).Scan(&val)
	if errors.Is(err, sql.ErrNoRows) {
		return "", false, nil
	}
	if err != nil {
		return "", false, err
	}
	return val, true, nil
}

// SetMeta upserts a key/value pair into store_meta.
func (s *Store) SetMeta(key, value string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return errors.New("store closed")
	}
	_, err := s.db.Exec(`
		INSERT INTO store_meta (key, value) VALUES (?, ?)
		ON CONFLICT(key) DO UPDATE SET value = excluded.value;
	`, key, value)
	return err
}

// --- Internal helpers ---

func normalizeIncomingSession(s protocol.CanonicalSession) protocol.CanonicalSession {
	s.GlobalID = strings.TrimSpace(s.GlobalID)
	s.RawSessionID = strings.TrimSpace(s.RawSessionID)
	s.NodeID = strings.TrimSpace(s.NodeID)
	s.NodeName = strings.TrimSpace(s.NodeName)
	s.Platform = strings.ToLower(strings.TrimSpace(s.Platform))
	s.Tool = strings.ToLower(strings.TrimSpace(s.Tool))
	s.ViaOrchestrator = strings.ToLower(strings.TrimSpace(s.ViaOrchestrator))
	if s.ProjectName == "" && s.ProjectPath != "" {
		s.ProjectName = inferProjectName(s.ProjectPath)
	}
	s.NormalizeSlices()
	return s
}

func inferProjectName(projectPath string) string {
	trimmed := strings.TrimRight(strings.TrimSpace(projectPath), `/\`)
	if trimmed == "" {
		return ""
	}
	idx := strings.LastIndexAny(trimmed, `/\`)
	if idx >= 0 && idx+1 < len(trimmed) {
		return trimmed[idx+1:]
	}
	return trimmed
}

func sessionsEqual(a protocol.CanonicalSession, aTurns []protocol.CanonicalTurn, b protocol.CanonicalSession, bTurns []protocol.CanonicalTurn) bool {
	if a.GlobalID != b.GlobalID ||
		a.RawSessionID != b.RawSessionID ||
		a.NodeID != b.NodeID ||
		a.NodeName != b.NodeName ||
		a.Platform != b.Platform ||
		a.Tool != b.Tool ||
		a.ViaOrchestrator != b.ViaOrchestrator ||
		a.ProjectPath != b.ProjectPath ||
		a.ProjectName != b.ProjectName ||
		a.GitBranch != b.GitBranch ||
		a.Title != b.Title ||
		a.StartedAtMs != b.StartedAtMs ||
		a.UpdatedAtMs != b.UpdatedAtMs ||
		a.TurnCount != b.TurnCount {
		return false
	}
	if !stringSliceEqual(a.Models, b.Models) || !stringSliceEqual(a.TouchedFiles, b.TouchedFiles) {
		return false
	}
	return turnsEqual(aTurns, bTurns)
}

func stringSliceEqual(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func turnsEqual(a, b []protocol.CanonicalTurn) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i].TurnIndex != b[i].TurnIndex ||
			a[i].TimestampMs != b[i].TimestampMs ||
			a[i].UserText != b[i].UserText ||
			a[i].AssistantText != b[i].AssistantText ||
			!reflect.DeepEqual(a[i].ToolSummary, b[i].ToolSummary) {
			return false
		}
	}
	return true
}

func buildSessionFTSContent(sess protocol.CanonicalSession, turns []protocol.CanonicalTurn) string {
	var parts []string
	for _, t := range turns {
		var turnParts []string
		if t.UserText != "" {
			turnParts = append(turnParts, t.UserText)
		}
		if t.AssistantText != "" {
			turnParts = append(turnParts, t.AssistantText)
		}
		if len(t.ToolSummary) > 0 {
			turnParts = append(turnParts, strings.Join(t.ToolSummary, " "))
		}
		if len(turnParts) > 0 {
			parts = append(parts, strings.Join(turnParts, "\n"))
		}
	}
	if len(sess.TouchedFiles) > 0 {
		parts = append(parts, strings.Join(sess.TouchedFiles, " "))
	}
	if sess.ProjectPath != "" {
		parts = append(parts, sess.ProjectPath)
	}
	if sess.Tool != "" {
		parts = append(parts, sess.Tool)
	}
	if sess.ViaOrchestrator != "" {
		parts = append(parts, sess.ViaOrchestrator)
	}
	return strings.Join(parts, "\n")
}

type rowScanner interface {
	Scan(dest ...any) error
}

func scanSessionRow(sc rowScanner) (protocol.CanonicalSession, error) {
	var s protocol.CanonicalSession
	var viaOrch sql.NullString
	var modelsJSON, filesJSON string
	err := sc.Scan(
		&s.GlobalID, &s.RawSessionID, &s.NodeID, &s.NodeName, &s.Platform, &s.Tool, &viaOrch,
		&s.ProjectPath, &s.ProjectName, &s.GitBranch, &s.Title, &modelsJSON, &filesJSON,
		&s.StartedAtMs, &s.UpdatedAtMs, &s.TurnCount,
	)
	if err != nil {
		return protocol.CanonicalSession{}, err
	}
	if viaOrch.Valid {
		s.ViaOrchestrator = viaOrch.String
	}
	_ = json.Unmarshal([]byte(modelsJSON), &s.Models)
	_ = json.Unmarshal([]byte(filesJSON), &s.TouchedFiles)
	s.Turns = []protocol.CanonicalTurn{}
	s.NormalizeSlices()
	return s, nil
}

func scanSessionRowWithCursor(sc rowScanner) (protocol.CanonicalSession, int64, error) {
	var s protocol.CanonicalSession
	var viaOrch sql.NullString
	var modelsJSON, filesJSON string
	var cursor int64
	err := sc.Scan(
		&s.GlobalID, &s.RawSessionID, &s.NodeID, &s.NodeName, &s.Platform, &s.Tool, &viaOrch,
		&s.ProjectPath, &s.ProjectName, &s.GitBranch, &s.Title, &modelsJSON, &filesJSON,
		&s.StartedAtMs, &s.UpdatedAtMs, &s.TurnCount, &cursor,
	)
	if err != nil {
		return protocol.CanonicalSession{}, 0, err
	}
	if viaOrch.Valid {
		s.ViaOrchestrator = viaOrch.String
	}
	_ = json.Unmarshal([]byte(modelsJSON), &s.Models)
	_ = json.Unmarshal([]byte(filesJSON), &s.TouchedFiles)
	s.Turns = []protocol.CanonicalTurn{}
	s.NormalizeSlices()
	return s, cursor, nil
}

func scanSingleSessionRow(row *sql.Row) (protocol.CanonicalSession, bool, error) {
	sess, err := scanSessionRow(row)
	if errors.Is(err, sql.ErrNoRows) {
		return protocol.CanonicalSession{}, false, nil
	}
	if err != nil {
		return protocol.CanonicalSession{}, false, err
	}
	return sess, true, nil
}

const selectSessionByIDSQL = `
SELECT global_id, raw_session_id, node_id, node_name, platform, tool, via_orchestrator,
       project_path, project_name, git_branch, title, models_json, touched_files_json,
       started_at_ms, updated_at_ms, turn_count
FROM sessions WHERE global_id = ? LIMIT 1;
`

func fetchSessionRowTx(tx *sql.Tx, globalID string) (protocol.CanonicalSession, bool, error) {
	return scanSingleSessionRow(tx.QueryRow(selectSessionByIDSQL, globalID))
}

func fetchSessionRowDB(db *sql.DB, globalID string) (protocol.CanonicalSession, bool, error) {
	return scanSingleSessionRow(db.QueryRow(selectSessionByIDSQL, globalID))
}

const selectTurnsSQL = `
SELECT turn_index, timestamp_ms, user_text, assistant_text, tool_summary_json
FROM session_turns WHERE global_id = ? ORDER BY turn_index ASC;
`

func fetchTurnsTx(tx *sql.Tx, globalID string) ([]protocol.CanonicalTurn, error) {
	rows, err := tx.Query(selectTurnsSQL, globalID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return scanTurns(rows)
}

type rawTurnRow struct {
	turnIndex     int
	timestampMs   int64
	userText      string
	assistantText string
	summaryJSON   string
}

func fetchRawTurnsDB(db *sql.DB, globalID string) ([]rawTurnRow, error) {
	rows, err := db.Query(selectTurnsSQL, globalID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []rawTurnRow{}
	for rows.Next() {
		var r rawTurnRow
		if err := rows.Scan(&r.turnIndex, &r.timestampMs, &r.userText, &r.assistantText, &r.summaryJSON); err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

func decodeRawTurns(raw []rawTurnRow) []protocol.CanonicalTurn {
	out := make([]protocol.CanonicalTurn, len(raw))
	for i, r := range raw {
		t := protocol.CanonicalTurn{
			TurnIndex:     r.turnIndex,
			TimestampMs:   r.timestampMs,
			UserText:      r.userText,
			AssistantText: r.assistantText,
		}
		_ = json.Unmarshal([]byte(r.summaryJSON), &t.ToolSummary)
		if t.ToolSummary == nil {
			t.ToolSummary = []string{}
		}
		out[i] = t
	}
	return out
}

func fetchTurnsDB(db *sql.DB, globalID string) ([]protocol.CanonicalTurn, error) {
	raw, err := fetchRawTurnsDB(db, globalID)
	if err != nil {
		return nil, err
	}
	return decodeRawTurns(raw), nil
}

func scanTurns(rows *sql.Rows) ([]protocol.CanonicalTurn, error) {
	out := []protocol.CanonicalTurn{}
	for rows.Next() {
		var t protocol.CanonicalTurn
		var summaryJSON string
		if err := rows.Scan(&t.TurnIndex, &t.TimestampMs, &t.UserText, &t.AssistantText, &summaryJSON); err != nil {
			return nil, err
		}
		_ = json.Unmarshal([]byte(summaryJSON), &t.ToolSummary)
		if t.ToolSummary == nil {
			t.ToolSummary = []string{}
		}
		out = append(out, t)
	}
	return out, rows.Err()
}
